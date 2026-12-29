import AVFoundation
import SharedModels
import Speech

/// Finds frustrated moments from what was said, using the speech model built into macOS. Audio and words stay on this
/// Mac, and the words are not saved. The model is loaded for one recording and released afterwards.
public enum VoiceTranscriber {
    public static func frustration(source: URL, within range: ScanRange) async throws -> [HUDCue] {
        HUDCue.frustration(in: try await phrases(source: source, within: range))
            .filter { $0.firstSeen >= range.start && $0.firstSeen < range.end }
    }

    /// Everything said in the first audio track, including the game's announcer. A recording without audio has nothing.
    public static func phrases(source: URL, within range: ScanRange) async throws -> [SpokenPhrase] {
        guard let audio = try await RecordingAudio(source: source) else { return [] }
        guard #available(macOS 26, *) else {
            throw PlatformError.media("Finding frustrated moments needs macOS 26 or later.")
        }
        return try await transcribe(audio, within: range)
    }

    @available(macOS 26, *)
    private static func transcribe(_ audio: RecordingAudio, within range: ScanRange) async throws -> [SpokenPhrase] {
        let english = await SpeechTranscriber.installedLocales.filter { $0.language.languageCode == .english }
        guard let locale = english.first(where: { $0.identifier(.bcp47) == "en-US" }) ?? english.first else {
            throw PlatformError.media("English speech recognition is not installed on this Mac.")
        }
        _ = try await AssetInventory.reserve(locale: locale)
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange, .transcriptionConfidence])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw PlatformError.media("The speech model does not accept this Mac's audio format.")
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .utility, modelRetention: .whileInUse))
        let (input, feed) = AsyncStream<AnalyzerInput>.makeStream()
        let sampleRate = format.sampleRate
        let commonFormat = format.commonFormat
        let reading = Task.detached(priority: .utility) {
            defer { feed.finish() }
            guard let target = AVAudioFormat(commonFormat: commonFormat, sampleRate: sampleRate, channels: 1,
                                             interleaved: true) else {
                throw PlatformError.media("Cannot prepare audio for speech recognition.")
            }
            let source = try audio.format()
            guard let converter = AVAudioConverter(from: source, to: target) else {
                throw PlatformError.media("Cannot prepare audio for speech recognition.")
            }
            var nextInput: AVAudioFramePosition = 0
            var written = AVAudioFramePosition((range.start * sampleRate).rounded())
            func send(_ buffer: AVAudioPCMBuffer?) throws {
                let frames = Double(buffer?.frameLength ?? 0) * sampleRate / source.sampleRate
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
                feed.yield(AnalyzerInput(buffer: output, bufferStartTime: CMTime(value: written, timescale: CMTimeScale(sampleRate))))
                written += AVAudioFramePosition(output.frameLength)
            }
            try audio.read(range) { buffer, position in
                if position > nextInput {
                    written += AVAudioFramePosition((Double(position - nextInput) * sampleRate / source.sampleRate).rounded())
                }
                nextInput = position + AVAudioFramePosition(buffer.frameLength)
                try send(buffer)
            }
            try send(nil)
        }
        let listening = Task {
            var phrases: [SpokenPhrase] = []
            for try await result in transcriber.results {
                let scores = result.text.runs.compactMap(\.transcriptionConfidence)
                phrases.append(SpokenPhrase(
                    start: result.range.start.seconds, end: result.range.end.seconds,
                    text: String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines),
                    confidence: scores.isEmpty ? 0 : scores.reduce(0, +) / Double(scores.count)))
            }
            return phrases
        }
        return try await withTaskCancellationHandler {
            do {
                let last = try await analyzer.analyzeSequence(input)
                try await reading.value
                if let last { try await analyzer.finalizeAndFinish(through: last) } else { await analyzer.cancelAndFinishNow() }
                return try await listening.value
            } catch {
                reading.cancel()
                await analyzer.cancelAndFinishNow()
                listening.cancel()
                throw error
            }
        } onCancel: {
            reading.cancel()
            listening.cancel()
        }
    }
}
