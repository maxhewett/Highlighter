import AVFoundation
import Foundation
import SharedModels
import SoundAnalysis

/// On-device sound recognition on the same first audio track used by the exporter.
public enum VoiceReactionAnalyzer {
    private static let sampleRate = 48_000
    private static let bucketSize = sampleRate / 20
    private static let windowSeconds = 1.5

    struct Observation: Sendable {
        let start: Double
        let speech: Double
        let laughter: Double
        let raised: Double
        let competing: Double
    }

    private final class Observer: NSObject, SNResultsObserving, @unchecked Sendable {
        let finished = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var observations: [Observation] = []
        private var failure: String?

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            func confidence(_ names: Set<String>) -> Double {
                result.classifications.first { names.contains($0.identifier) }?.confidence ?? 0
            }
            let observation = Observation(start: result.timeRange.start.seconds,
                speech: confidence(["speech"]),
                laughter: confidence(["laughter", "belly_laugh", "chuckle_chortle"]),
                raised: confidence(["shout", "yell", "screaming"]),
                competing: confidence(["music", "crowd", "cheering", "gunshot_gunfire", "explosion", "artillery_fire"]))
            lock.withLock { observations.append(observation) }
        }

        func request(_ request: SNRequest, didFailWithError error: Error) {
            lock.withLock { failure = error.localizedDescription }
            finished.signal()
        }

        func requestDidComplete(_ request: SNRequest) { finished.signal() }

        func results() throws -> [Observation] {
            try lock.withLock {
                if let failure { throw PlatformError.media(failure) }
                return observations.sorted { $0.start < $1.start }
            }
        }
    }

    public static func analyze(source: URL, within range: ScanRange) async throws -> [VoiceReaction] {
        guard range.duration >= windowSeconds else { return [] }
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let description = try await track.load(.formatDescriptions).first
        let channels = description.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame } ?? 1
        let task = Task.detached(priority: .utility) {
            try read(asset: asset, track: track, range: range, channels: min(2, max(1, channels)))
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private static func read(asset: AVAsset, track: AVAssetTrack, range: ScanRange, channels: UInt32) throws -> [VoiceReaction] {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: channels) else {
            throw PlatformError.media("Unable to prepare audio for reaction detection.")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: true,
            AVLinearPCMIsBigEndianKey: false,
        ])
        guard reader.canAdd(output) else { throw PlatformError.media("Unable to read the original audio track.") }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: range.start, preferredTimescale: 60_000),
                                       end: CMTime(seconds: range.end, preferredTimescale: 60_000))
        let analyzer = SNAudioStreamAnalyzer(format: format)
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTime(seconds: windowSeconds, preferredTimescale: 16_000)
        request.overlapFactor = 2.0 / 3.0
        let observer = Observer()
        try analyzer.add(request, withObserver: observer)
        defer { reader.cancelReading(); analyzer.removeAllRequests() }
        guard reader.startReading() else { throw reader.error ?? PlatformError.media("Audio analysis could not start.") }
        var energy: [Double] = []
        var sum = 0.0, position: Int64 = 0
        var origin: Double?
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let count = CMSampleBufferGetNumSamples(sample)
            guard count > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                  let data = buffer.floatChannelData else { continue }
            buffer.frameLength = AVAudioFrameCount(count)
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count),
                                                               into: buffer.mutableAudioBufferList) == noErr else {
                throw PlatformError.media("Could not decode reaction audio.")
            }
            let timestamp = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard timestamp.isFinite else { continue }
            if origin == nil { origin = timestamp }
            if let origin, abs(timestamp - origin - Double(position) / Double(sampleRate)) > 0.1 {
                throw PlatformError.media("The audio track has a timing discontinuity.")
            }
            analyzer.analyze(buffer, atAudioFramePosition: position)
            for index in 0..<count {
                let left = Double(data[0][index])
                let right = channels == 2 ? Double(data[1][index]) : left
                sum += (left * left + right * right) / 2
                position += 1
                if position.isMultiple(of: Int64(bucketSize)) {
                    energy.append(sum / Double(bucketSize))
                    sum = 0
                }
            }
        }
        guard reader.status == .completed else { throw reader.error ?? PlatformError.media("Audio analysis stopped early.") }
        guard let origin else { return [] }
        analyzer.completeAnalysis()
        let deadline = Date().addingTimeInterval(30)
        while observer.finished.wait(timeout: .now() + 0.2) == .timedOut {
            try Task.checkCancellation()
            guard Date() < deadline else { throw PlatformError.media("Sound classification did not finish.") }
        }
        return detect(try observer.results(), energy: energy, origin: origin)
    }

    /// Compare speech with recent quieter speech, never with silence or gunfire.
    static func detect(_ observations: [Observation], energy: [Double], origin: Double) -> [VoiceReaction] {
        var recentSpeech: [(time: Double, db: Double)] = []
        var reactions: [VoiceReaction] = []
        let buckets = Int(windowSeconds * Double(sampleRate) / Double(bucketSize))
        for item in observations {
            guard item.start.isFinite, item.start >= 0 else { continue }
            let first = Int((item.start * Double(sampleRate) / Double(bucketSize)).rounded())
            guard first + buckets <= energy.count else { continue }
            let samples = energy[first..<(first + buckets)]
            let mean = samples.reduce(0, +) / Double(buckets)
            guard mean.isFinite, mean > 0.000_01 else { continue }
            let db = 10 * log10(mean)
            recentSpeech.removeAll { item.start - $0.time > 30 }
            let baseline = recentSpeech.map(\.db).sorted()
            let rise = baseline.count >= 4 ? db - baseline[baseline.count / 2] : 0
            if item.speech >= 0.7, item.competing < 0.45, item.raised < 0.4, item.laughter < 0.4 {
                recentSpeech.append((item.start, db))
            }
            let kind: VoiceReaction.Kind
            let strength: Double
            if item.competing < 0.45, item.laughter >= 0.58 || (item.laughter >= 0.45 && item.speech >= 0.6) {
                kind = .laughter; strength = item.laughter
            } else if item.raised >= 0.65, item.competing < 0.45 {
                kind = .raisedVoice; strength = item.raised
            } else if item.speech >= 0.8, item.competing < 0.35, rise >= 7, db >= -28 {
                kind = .raisedVoice; strength = min(0.9, 0.55 + (rise - 7) / 20)
            } else { continue }
            let peak = samples.max() ?? mean
            let waveform = samples.map { UInt8((255 * sqrt(max(0, $0) / peak)).rounded()) }
            let candidate = VoiceReaction(time: origin + item.start + windowSeconds / 2, kind: kind,
                                          strength: strength, waveform: waveform)
            if let previous = reactions.last, candidate.time - previous.time < 3 {
                if candidate.strength > previous.strength { reactions[reactions.count - 1] = candidate }
            } else {
                reactions.append(candidate)
            }
        }
        return reactions
    }
}
