import AVFoundation
import SharedModels
import Speech

/// Local recognition of short windows from the same audio track as the exported reel.
public enum VoiceTranscriber {
    /// Bound speech recognition to eight reaction windows, combining bursts into one read.
    public static func contexts(source: URL, within range: ScanRange, reactions: [VoiceReaction]) async throws -> [DialogueContext] {
        let peaks = reactions.filter { $0.time >= range.start && $0.time < range.end }
            .sorted { $0.time < $1.time }
        var groups: [[VoiceReaction]] = []
        for peak in peaks {
            if let last = groups.last, let first = last.first, peak.time - first.time <= 10 {
                groups[groups.count - 1].append(peak)
            } else {
                groups.append([peak])
            }
        }
        var result: [DialogueContext] = []
        func priority(_ group: [VoiceReaction]) -> Double {
            group.map { $0.strength + ($0.kind == .laughter ? 1 : 0) }.max() ?? 0
        }
        for group in groups.sorted(by: { priority($0) > priority($1) }).prefix(8) {
            try Task.checkCancellation()
            guard let first = group.first, let last = group.last else { continue }
            let window = ScanRange(start: max(range.start, first.time - 30), end: min(range.end, last.time + 9))
            let lines = try await phrases(source: source, within: window)
            result.append(contentsOf: group.compactMap { DialogueContext.conversation(around: $0, in: lines) })
        }
        return result.sorted { $0.reactionTime < $1.reactionTime }
    }

    public static func frustration(source: URL, within range: ScanRange) async throws -> [HUDCue] {
        HUDCue.frustration(in: try await phrases(source: source, within: range))
            .filter { $0.firstSeen >= range.start && $0.firstSeen < range.end }
    }

    /// Everything said in the first audio track, including the game's announcer. A recording without audio has nothing.
    public static func phrases(source: URL, within range: ScanRange) async throws -> [SpokenPhrase] {
        guard let audio = try await RecordingAudio(source: source) else { return [] }
        guard #available(macOS 26, *) else {
            throw PlatformError.media("Dialogue recognition needs macOS 26 or later.")
        }
        return try await transcribe(audio, within: range)
    }

    @available(macOS 26, *)
    private static func transcribe(_ audio: RecordingAudio, within range: ScanRange) async throws -> [SpokenPhrase] {
        let english = await SpeechTranscriber.installedLocales.filter { $0.language.languageCode == .english }
        guard let locale = english.first(where: { $0.identifier(.bcp47) == "en-NZ" }) ?? english.first(where: { $0.identifier(.bcp47) == "en-US" }) ?? english.first else {
            throw PlatformError.media("English speech recognition is not installed on this Mac.")
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange, .transcriptionConfidence])
        guard SpeechTranscriber.isAvailable else {
            throw PlatformError.media("On-device speech recognition is unavailable.")
        }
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
            let start = AVAudioFramePosition((range.start * sampleRate).rounded())
            try audio.read(range, as: target) { buffer, position in
                feed.yield(AnalyzerInput(buffer: buffer, bufferStartTime: CMTime(value: start + position,
                                                                                timescale: CMTimeScale(sampleRate))))
            }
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
