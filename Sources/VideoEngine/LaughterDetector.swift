import AVFoundation
import SharedModels
import SoundAnalysis

/// Finds laughter with the sound classifier built into macOS. Audio stays on this Mac.
///
/// Only the first audio track is read, because that is the track Highlighter plays and exports. The classifier
/// reports that laughter was heard. It cannot tell who laughed or how many people did.
public enum LaughterDetector {
    static let labels: Set<String> = ["laughter", "giggling", "snicker", "belly_laugh", "chuckle_chortle"]

    public static func laughs(source: URL, within range: ScanRange) async throws -> [HUDCue] {
        HUDCue.laughter(in: try await windows(source: source, within: range))
            .filter { $0.firstSeen >= range.start && $0.firstSeen < range.end }
    }

    /// Every classifier window with its strongest laughter confidence. A recording without audio has none.
    public static func windows(source: URL, within range: ScanRange) async throws -> [LaughterWindow] {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        // Read at the recorded rate and let the classifier convert it. AVAssetReader converts each buffer separately,
        // and buffer sizes vary between runs, so asking it for another rate gives different scores every time.
        let recordedRate = try await track.load(.formatDescriptions).first?.audioStreamBasicDescription?.mSampleRate ?? 0
        let sampleRate = recordedRate > 0 ? recordedRate : 48_000
        let task = Task.detached(priority: .utility) {
            try classify(asset: asset, track: track, sampleRate: sampleRate, range: range)
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private static func classify(asset: AVAsset, track: AVAssetTrack, sampleRate: Double, range: ScanRange) throws -> [LaughterWindow] {
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTime(seconds: LaughterWindow.duration, preferredTimescale: 60_000)
        request.overlapFactor = 1 - LaughterWindow.spacing / LaughterWindow.duration
        let known = labels.intersection(request.knownClassifications)
        guard !known.isEmpty, let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                                         channels: 1, interleaved: false) else {
            throw PlatformError.media("This Mac's sound classifier does not recognize laughter.")
        }
        let observer = LaughterObserver(labels: known)
        let analyzer = SNAudioStreamAnalyzer(format: format)
        try analyzer.add(request, withObserver: observer)
        defer { analyzer.removeAllRequests() }

        let reader = try AVAssetReader(asset: asset)
        let audio = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        audio.alwaysCopiesSampleData = false
        guard reader.canAdd(audio) else { throw PlatformError.media("Cannot read the recording's audio track.") }
        reader.add(audio)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: range.start, preferredTimescale: 60_000),
                                       end: CMTime(seconds: range.end, preferredTimescale: 60_000))
        guard reader.startReading() else { throw reader.error ?? PlatformError.media("The audio reader did not start.") }
        defer { reader.cancelReading() }

        var position: AVAudioFramePosition = 0
        while let sample = audio.copyNextSampleBuffer() {
            try Task.checkCancellation()
            try autoreleasepool {
                let count = CMSampleBufferGetNumSamples(sample)
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                guard count > 0, time.isFinite,
                      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return }
                buffer.frameLength = AVAudioFrameCount(count)
                guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count),
                                                                   into: buffer.mutableAudioBufferList) == noErr else {
                    throw PlatformError.media("Cannot read decoded audio near \(Int(time))s.")
                }
                // Keep rounding differences contiguous, and follow the recording's clock across real gaps.
                let expected = AVAudioFramePosition(((time - range.start) * sampleRate).rounded())
                if expected - position > AVAudioFramePosition(sampleRate / 20) { position = expected }
                analyzer.analyze(buffer, atAudioFramePosition: position)
                position += AVAudioFramePosition(count)
            }
        }
        analyzer.completeAnalysis()
        try Task.checkCancellation()
        guard reader.status == .completed else {
            throw reader.error ?? PlatformError.media("The audio reader did not finish.")
        }
        return try observer.windows(offset: range.start)
    }
}

/// SoundAnalysis can report from its own queue, so the lock guards everything it writes.
private final class LaughterObserver: NSObject, SNResultsObserving, @unchecked Sendable {
    private let labels: Set<String>
    private let lock = NSLock()
    private var found: [LaughterWindow] = []
    private var failure: (any Error)?

    init(labels: Set<String>) { self.labels = labels }

    func request(_ request: any SNRequest, didProduce result: any SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        let confidence = result.classifications.filter { labels.contains($0.identifier) }.map(\.confidence).max() ?? 0
        let window = LaughterWindow(start: result.timeRange.start.seconds, end: result.timeRange.end.seconds, confidence: confidence)
        lock.withLock { found.append(window) }
    }

    func request(_ request: any SNRequest, didFailWithError error: any Error) {
        lock.withLock { failure = error }
    }

    func windows(offset: Double) throws -> [LaughterWindow] {
        try lock.withLock {
            if let failure { throw failure }
            return found.map { LaughterWindow(start: $0.start + offset, end: $0.end + offset, confidence: $0.confidence) }
                .sorted { $0.start < $1.start }
        }
    }
}
