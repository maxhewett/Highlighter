import AVFoundation
import SharedModels

/// The first audio track of a recording, which is the track Highlighter plays and exports.
struct RecordingAudio: Sendable {
    private let asset: AVURLAsset
    /// Only read after it has loaded, by one reader at a time.
    nonisolated(unsafe) private let track: AVAssetTrack
    private let sampleRate: Double

    /// Nil when the recording has no audio.
    init?(source: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        self.asset = asset
        self.track = track
        // Read at the recorded rate and let the listener convert it. AVAssetReader converts each buffer separately,
        // and buffer sizes vary between runs, so asking it for another rate gives different results every time.
        let recordedRate = try await track.load(.formatDescriptions).first?.audioStreamBasicDescription?.mSampleRate ?? 0
        sampleRate = recordedRate > 0 ? recordedRate : 48_000
    }

    func format() throws -> AVAudioFormat {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                         channels: 1, interleaved: false) else {
            throw PlatformError.media("Cannot read the recording's audio format.")
        }
        return format
    }

    /// Converts the whole range to `target` as one stream. Positions count target frames from the start of the range.
    func read(_ range: ScanRange, as target: AVAudioFormat,
              _ body: (AVAudioPCMBuffer, AVAudioFramePosition) throws -> Void) throws {
        let source = try format()
        guard let converter = AVAudioConverter(from: source, to: target) else {
            throw PlatformError.media("Cannot convert the recording's audio.")
        }
        var nextInput: AVAudioFramePosition = 0
        var written: AVAudioFramePosition = 0
        func convert(_ buffer: AVAudioPCMBuffer?) throws {
            let frames = Double(buffer?.frameLength ?? 0) * target.sampleRate / source.sampleRate
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(frames) + 4_096) else { return }
            nonisolated(unsafe) var pending = buffer
            var failure: NSError?
            converter.convert(to: output, error: &failure) { _, status in
                defer { pending = nil }
                status.pointee = pending != nil ? .haveData : buffer == nil ? .endOfStream : .noDataNow
                return pending
            }
            if let failure { throw failure }
            guard output.frameLength > 0 else { return }
            try body(output, written)
            written += AVAudioFramePosition(output.frameLength)
        }
        try read(range) { buffer, position in
            if position > nextInput {
                written += AVAudioFramePosition((Double(position - nextInput) * target.sampleRate / source.sampleRate).rounded())
            }
            nextInput = position + AVAudioFramePosition(buffer.frameLength)
            try convert(buffer)
        }
        try convert(nil)
    }

    /// Calls `body` with each buffer and its frame position from the start of the range.
    func read(_ range: ScanRange, _ body: (AVAudioPCMBuffer, AVAudioFramePosition) throws -> Void) throws {
        let format = try format()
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
                try body(buffer, position)
                position += AVAudioFramePosition(count)
            }
        }
        try Task.checkCancellation()
        guard reader.status == .completed else {
            throw reader.error ?? PlatformError.media("The audio reader did not finish.")
        }
    }
}
