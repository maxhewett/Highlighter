import AVFoundation
import CryptoKit
import Darwin
import Foundation
import SharedModels
import StorageEngine
import VideoEngine
import VisionEngine

/// Keep timestamps and compact gaming notation readable on screen, but expand them for speech.
public enum CoachingNarrationText {
    public static func spoken(_ text: String) -> String {
        func replace(_ input: String, _ pattern: String, _ transform: ([String]) -> String) -> String {
            guard let expression = try? NSRegularExpression(pattern: pattern) else { return input }
            let original = input as NSString
            let output = NSMutableString(string: input)
            for match in expression.matches(in: input, range: NSRange(location: 0, length: original.length)).reversed() {
                let values = (1..<match.numberOfRanges).map { index -> String in
                    let range = match.range(at: index)
                    return range.location == NSNotFound ? "" : original.substring(with: range)
                }
                output.replaceCharacters(in: match.range, with: transform(values))
            }
            return output as String
        }
        func unit(_ value: String, _ name: String) -> String {
            let number = value.contains(".") ? value.replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression) : value
            return "\(number) \(name)\(Double(value) == 1 ? "" : "s")"
        }
        func clock(_ hours: Int = 0, _ minutes: Int, _ seconds: Int) -> String {
            var parts: [String] = []
            if hours > 0 { parts.append(unit(String(hours), "hour")) }
            if minutes > 0 { parts.append(unit(String(minutes), "minute")) }
            if seconds > 0 || parts.isEmpty { parts.append(unit(String(seconds), "second")) }
            return parts.joined(separator: " and ")
        }
        var result = replace(text, #"\b([0-9]{1,3}):([0-5][0-9])(?::([0-5][0-9]))?\b"#) { values in
            let first = Int(values[0]) ?? 0, second = Int(values[1]) ?? 0
            if let third = Int(values[2]) { return clock(first, second, third) }
            return clock(0, first, second)
        }
        result = replace(result, #"(?i)\b([0-9]+)\s*m\s*([0-9]+)\s*s\b"#) { values in
            clock(0, Int(values[0]) ?? 0, Int(values[1]) ?? 0)
        }
        result = replace(result, #"(?i)(?<![\w.])([0-9]+(?:\.[0-9]+)?)\s*s?\s*[-–—]\s*([0-9]+(?:\.[0-9]+)?)\s*(?:seconds?|secs?|s)\b"#) { values in
            "\(values[0]) to \(values[1]) seconds"
        }
        result = replace(result, #"(?i)(?<![\w.])([0-9]+(?:\.[0-9]+)?)\s*(milliseconds?|ms|seconds?|secs?|s|minutes?|mins?|hours?|hrs?|h)\b"#) { values in
            let name = switch values[1].lowercased() {
            case "ms", "millisecond", "milliseconds": "millisecond"
            case "min", "mins", "minute", "minutes": "minute"
            case "h", "hr", "hrs", "hour", "hours": "hour"
            default: "second"
            }
            return unit(values[0], name)
        }
        result = replace(result, #"(?i)\b([0-9]+)x\b"#) { "\($0[0]) times" }
        result = replace(result, #"(?i)\b(?:health|HP)\s+([0-9]{1,3})\s*/\s*([0-9]{2,3})\b"#) { "health \($0[0]) out of \($0[1])" }
        result = replace(result, #"(?i)\bfirstPerson\b"#) { _ in "first person" }
        for (pattern, words) in [(#"\bHP\b"#, "health points"), (#"\bRS\b"#, "rank score"), (#"\bPOV\b"#, "point of view")] {
            result = replace(result, pattern) { _ in words }
        }
        return result
    }
}

/// Turn saved, timestamped coaching evidence into a local narration script.
public enum CoachingVideoPlanner {
    public static func chapters(for review: CoachingReview, sourceDuration: Double, verifiedRanges: [Double: ScanRange]) throws -> [CoachingVideoChapter] {
        guard sourceDuration.isFinite, sourceDuration >= 0.2, !review.chapters.isEmpty else {
            throw PlatformError.invalid("The saved review has no usable coaching chapters.")
        }
        let bounds = try (review.sampleRange ?? ScanRange(start: 0, end: sourceDuration)).validated(for: sourceDuration)
        func moment(_ title: String, range: ScanRange, anchor: Double, observation: String, recommendation: String,
                    uncertainty: String, narration: String) -> CoachingVideoChapter {
            CoachingVideoChapter(title: title, sourceRange: range, anchor: min(max(range.start, anchor), range.end - 0.05), observation: String(observation.prefix(320)),
                recommendation: String(recommendation.prefix(320)), uncertainty: String(uncertainty.prefix(200)),
                narration: CoachingNarrationText.spoken(String(narration.prefix(1_600))))
        }
        let valid = review.chapters.compactMap { chapter -> (CoachingChapter, ScanRange)? in
            guard let range = verifiedRanges[chapter.time], range.start >= bounds.start, range.end <= bounds.end,
                  range.duration >= 1.25 else { return nil }
            return (chapter, range)
        }.prefix(8)
        guard let (first, firstRange) = valid.first, let (last, lastRange) = valid.last else {
            throw PlatformError.invalid("The saved review has no verified first-person gameplay. Reanalyse a recording of the player's own point of view.")
        }
        var result: [CoachingVideoChapter] = []
        if review.sampleRange == nil, valid.count > 1, review.duration >= 60, valid.count == review.chapters.count {
            let practice = review.priorities.prefix(2).joined(separator: ". ")
            let evidence = review.evidenceMode == .hudText ? "This review uses the detected HUD timeline. Visual decisions remain unverified." : "This review uses the saved HUD timeline and selected gameplay frames."
            result.append(moment("Match overview", range: firstRange, anchor: first.time, observation: review.summary,
                recommendation: practice, uncertainty: evidence,
                narration: "\(review.player.isEmpty ? "Let's" : "\(review.player), let's") review your \(review.mode ?? "gameplay") recording. \(review.summary) \(practice) \(evidence)"))
        }
        for (chapter, range) in valid {
            let title = switch chapter.kind {
            case .death: "Survival and decisions"
            case .positive: "Combat review"
            case .objective: "Objective review"
            case .overview: "Game sense"
            }
            let anchor = chapter.reviewedFrames.last(where: { $0 <= chapter.time && $0 >= range.start && $0 <= range.end }) ?? min(chapter.time, range.end)
            let stamp = Int(chapter.time)
            let timestamp = "\(stamp / 60):\(String(format: "%02d", stamp % 60))"
            let narration = "At \(timestamp). \(chapter.observation.prefix(650)) \(chapter.recommendation.prefix(500)) \(chapter.uncertainty.prefix(350))"
            result.append(moment(title, range: range, anchor: anchor, observation: chapter.observation,
                recommendation: chapter.recommendation, uncertainty: chapter.uncertainty, narration: narration))
        }
        if review.sampleRange == nil, valid.count > 1, review.duration >= 60, valid.count == review.chapters.count, !review.practice.isEmpty {
            let training = review.practice.prefix(3).joined(separator: ". ")
            result.append(moment("Next session", range: lastRange, anchor: last.time, observation: "Build on these reviewed moments.",
                recommendation: training, uncertainty: "Evaluate these priorities in your next matches.",
                narration: "For your next ranked sessions, here is your practice plan. \(training) Revisit these timestamps and measure your progress in the next reviews."))
        }
        return result
    }
}

/// The only model download is a pinned public speech model pack; scripts and recordings stay on the Mac.
public struct CoachingNarrationEngine: Sendable {
    public static let packURL = URL(string: "https://github.com/Jud/kokoro-coreml/releases/download/models-2026-03-23/kokoro-models.tar.gz")!
    public static let packDigest = "0d24bbf80526456bd8640f9f484cd1c333aee8a936e618ac44e619eafb79aec9"
    private let storage: URL
    private let helper: URL?
    private let archive: URL?

    public init(storage: URL, helper: URL? = CoachingNarrationEngine.bundledHelper,
                archive: URL? = nil) {
        self.storage = storage; self.helper = helper; self.archive = archive
    }

    public static var bundledHelper: URL? {
        guard let executable = Bundle.main.executableURL else { return nil }
        let macOS = executable.deletingLastPathComponent()
        let embedded = macOS.deletingLastPathComponent().appendingPathComponent("Helpers/CoachingNarrator/highlighter-narrator")
        if FileManager.default.isExecutableFile(atPath: embedded.path) { return embedded }
        let sibling = macOS.appendingPathComponent("highlighter-narrator")
        return FileManager.default.isExecutableFile(atPath: sibling.path) ? sibling : nil
    }

    private struct Line: Encodable { let name: String; let text: String }
    private static let required = ["kokoro_frontend.mlmodelc/weights/weight.bin", "kokoro_backend.mlmodelc/weights/weight.bin", "voices/af_heart.bin"]

    private static func verifiedPack(_ directory: URL) -> Bool {
        (try? String(contentsOf: directory.appendingPathComponent(".receipt"), encoding: .utf8)) == packDigest &&
        required.allSatisfy { FileManager.default.isReadableFile(atPath: directory.appendingPathComponent($0).path) }
    }

    private func modelPack(in directory: URL) async throws -> URL {
        if Self.verifiedPack(directory) { return directory }
        let swiftBot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/SwiftBot/Speech/Kokoro")
        if Self.verifiedPack(swiftBot) { return swiftBot }
        let parent = directory.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staging = parent.appendingPathComponent(".install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: staging) }
        let downloaded: URL
        if let archive { downloaded = archive }
        else {
            let (file, response) = try await URLSession.shared.download(from: Self.packURL)
            guard let response = response as? HTTPURLResponse, response.statusCode == 200 else { throw PlatformError.media("Kokoro voice model download failed.") }
            downloaded = file
        }
        defer { if archive == nil { try? FileManager.default.removeItem(at: downloaded) } }
        let bytes = try Data(contentsOf: downloaded, options: .mappedIfSafe)
        guard bytes.count == 103_394_124, SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == Self.packDigest else {
            throw PlatformError.media("The downloaded speech model did not pass checksum verification.")
        }
        try await run(URL(fileURLWithPath: "/usr/bin/tar"), ["-xzf", downloaded.path, "-C", staging.path], timeout: 90)
        try Self.packDigest.write(to: staging.appendingPathComponent(".receipt"), atomically: true, encoding: .utf8)
        guard Self.verifiedPack(staging) else { throw PlatformError.media("The Kokoro speech model pack is incomplete.") }
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: directory.path) { throw PlatformError.media("The existing local speech model pack is incomplete.") }
        try FileManager.default.moveItem(at: staging, to: directory)
        return directory
    }

    public func render(chapters: [CoachingVideoChapter], directory: URL,
                       fallback: @Sendable (String) async -> Void = { _ in }) async throws -> (voice: String, files: [URL]) {
        let lines = chapters.enumerated().map { Line(name: "chapter-\($0.offset)", text: CoachingNarrationText.spoken($0.element.narration)) }
        guard !lines.isEmpty, lines.count <= 10 else { throw PlatformError.invalid("No coaching narration was planned.") }
        #if arch(arm64)
        if #available(macOS 15, *), let helper, FileManager.default.isExecutableFile(atPath: helper.path) {
            do {
                let models = try await modelPack(in: storage.appendingPathComponent("Speech/Kokoro", isDirectory: true))
                let script = directory.appendingPathComponent("narration.json")
                try JSONCoding.encoder().encode(lines).write(to: script, options: .atomic)
                try await run(helper, [models.path, script.path, directory.path], timeout: 1_200)
                let files = lines.map { directory.appendingPathComponent($0.name + ".wav") }
                guard files.allSatisfy({ url in
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    return size > 44
                }) else {
                    throw PlatformError.media("Kokoro did not render every narration chapter.")
                }
                return ("Kokoro · af_heart", files)
            } catch is CancellationError { throw CancellationError() }
            catch { await fallback("Kokoro could not finish locally. Using the installed macOS narration voice. \(error.localizedDescription)") }
        }
        #endif
        var files: [URL] = []
        for line in lines {
            try Task.checkCancellation()
            let text = directory.appendingPathComponent(line.name + ".txt")
            let audio = directory.appendingPathComponent(line.name + ".aiff")
            try line.text.write(to: text, atomically: true, encoding: .utf8)
            try await run(URL(fileURLWithPath: "/usr/bin/say"), ["-v", "Samantha", "-r", "166", "-f", text.path, "-o", audio.path], timeout: 120)
            files.append(audio)
        }
        return ("macOS · Samantha", files)
    }

    private func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval) async throws {
        let process = Process(); process.executableURL = executable; process.arguments = arguments
        process.standardInput = FileHandle.nullDevice; process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        do {
            while process.isRunning {
                try Task.checkCancellation()
                guard Date() < deadline else { throw PlatformError.media("Local narration timed out.") }
                try await Task.sleep(for: .milliseconds(250))
            }
        } catch {
            if process.isRunning { process.terminate(); if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) } }
            throw error
        }
        guard process.terminationStatus == 0 else { throw PlatformError.media("Local narration failed (\(executable.lastPathComponent), exit \(process.terminationStatus)).") }
    }
}

public struct CoachingVideoPipeline: Sendable {
    private let store: LibraryStore
    private let storage: URL
    private let theme: ReelTheme
    private let validateSource: @Sendable (Recording) async throws -> URL
    private let narration: CoachingNarrationEngine

    public init(store: LibraryStore, storage: URL, theme: ReelTheme = .init(), validateSource: @escaping @Sendable (Recording) async throws -> URL,
                narration: CoachingNarrationEngine? = nil) {
        self.store = store; self.storage = storage; self.theme = theme; self.validateSource = validateSource
        self.narration = narration ?? CoachingNarrationEngine(storage: storage)
    }

    public func process(_ job: PersistentJob) async throws {
        guard let reviewID = job.coachingReviewID, let review = try await store.coachingReview(reviewID),
              let recording = try await store.recording(review.recordingID), let duration = recording.metadata?.duration,
              let analysis = try await store.reel(review.analysisID), analysis.sourceFingerprint == recording.fingerprint else {
            throw PlatformError.invalid("The original coaching review or recording is unavailable.")
        }
        let source = try await validateSource(recording)
        let bounds = try (review.sampleRange ?? analysis.range).validated(for: duration)
        var verifiedRanges: [Double: ScanRange] = [:]
        for chapter in review.chapters.prefix(8) {
            try Task.checkCancellation()
            if let range = chapter.sourceRange, range.start >= bounds.start, range.end <= bounds.end, range.duration >= 1.25 {
                verifiedRanges[chapter.time] = range
                continue
            }
            guard let window = try await FrameAnalyzer.coachingWindow(source: source, anchor: chapter.time,
                kind: chapter.kind, bounds: bounds, player: review.player) else { continue }
            // A legacy visual assessment might have been written while spectating. Only reuse
            // it if all of its actual reviewed stills belong to the confirmed player interval.
            if review.evidenceMode != .hudText {
                guard !chapter.reviewedFrames.isEmpty, chapter.reviewedFrames.allSatisfy({
                    $0 >= window.range.start - 0.05 && $0 <= window.range.end + 0.05
                }) else { continue }
            }
            verifiedRanges[chapter.time] = window.range
        }
        let chapters = try CoachingVideoPlanner.chapters(for: review, sourceDuration: duration, verifiedRanges: verifiedRanges)
        let temporary = storage.appendingPathComponent("temporary/coach-\(job.id.uuidString)", isDirectory: true)
        let exports = storage.appendingPathComponent("exports", isDirectory: true)
        if FileManager.default.fileExists(atPath: temporary.path) { try FileManager.default.removeItem(at: temporary) }
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temporary) }
        let spoken = try await narration.render(chapters: chapters, directory: temporary) { [store] reason in
            try? await store.appendDiagnostic(.init(area: .processing, level: .warning, reference: job.id.uuidString, message: reason))
        }
        var updated = job; updated.progress = 0.35; updated.progressUpdatedAt = Date()
        try await store.save(updated)
        let inputs = zip(chapters, spoken.files).map { NarratedCoachingInput(chapter: $0, narration: $1) }
        let staged = temporary.appendingPathComponent("video.mp4")
        let label = review.evidenceMode == .hudText ? "HUD EVIDENCE" : "REVIEWED FRAMES"
        let rendered = try await MontageExporter.renderNarratedCoaching(source: source, player: review.player,
            engine: review.model, evidenceLabel: label, chapters: inputs, destination: staged, theme: theme) { [store] fraction in
                guard var current = try? await store.job(job.id), current.state == .running else { return }
                current.progress = 0.35 + fraction * 0.64; current.progressUpdatedAt = Date()
                try? await store.save(current)
            }
        try Task.checkCancellation()
        let destination = exports.appendingPathComponent(ReelReport.filename(jobID: job.id))
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        try FileManager.default.moveItem(at: staged, to: destination)
        try await store.completeCoachingVideo(CoachingVideoReport(jobID: job.id, review: review, voice: spoken.voice,
            chapters: chapters, chapterStarts: rendered.starts, artifact: rendered.artifact))
    }
}
