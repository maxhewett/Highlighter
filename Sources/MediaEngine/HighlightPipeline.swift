import ClipEngine
import EventEngine
import Foundation
import GamePluginKit
import SharedModels
import StorageEngine
import VideoEngine
import VisionEngine

public struct HighlightPipeline: Sendable {
    private let store: LibraryStore
    private let outputs: ClipOutputs
    private let posters: URL?
    private let previews: URL?
    private let theme: ReelTheme
    private let validateSource: @Sendable (Recording) async throws -> URL

    public init(store: LibraryStore, outputs: ClipOutputs, posters: URL? = nil, previews: URL? = nil, theme: ReelTheme = .init(),
                validateSource: @escaping @Sendable (Recording) async throws -> URL) {
        self.store = store
        self.outputs = outputs
        self.posters = posters
        self.previews = previews
        self.theme = theme
        self.validateSource = validateSource
    }

    public func process(_ job: PersistentJob) async throws {
        if let saved = try await store.renderCheckpoint(job.id) {
            try await finish(saved, jobID: job.id)
            return
        }
        let preview = previews?.appendingPathComponent(job.id.uuidString + ".jpg")
        defer { if let preview { try? FileManager.default.removeItem(at: preview) } }
        guard let recordingID = job.recordingID, let recording = try await store.recording(recordingID), recording.state == .ready else {
            throw PlatformError.invalid("The recording is unavailable for analysis.")
        }
        let source = try await validateSource(recording)
        let scan = try await cueReport(for: job, recording: recording, source: source, preview: preview)
        try await store.setReelProgress(job.id, phase: .planning)
        try Task.checkCancellation()
        _ = try await validateSource(recording)
        let selection: HighlightSelection
        if let saved = job.highlightSelection { selection = saved }
        else { selection = try await store.highlightSelection() }
        let plays = FinalsPlayPlanner.plan(cues: scan.cues, in: scan.range, selection: selection)
        let quietCuts = try await QuietCutAudio.cuts(source: source, windows: plays.map(\.audioCutWindow),
                                                   preferred: plays.map { $0.segment.end })
        let cuts = zip(plays, quietCuts).map { $0.cutting(at: $1) }
        let objectives = scan.cues.filter { cue in
            cue.kind.isObjective && cue.suitableForReel && cue.roundSecondsRemaining == nil && cuts.contains {
                $0.cues.contains(cue.id) && $0.start <= cue.firstSeen && cue.firstSeen < $0.end
            }
        }
        let clocks = try await FrameAnalyzer.roundClocks(source: source, cues: objectives, within: scan.range)
        let cues = scan.cues.map { cue in
            var updated = cue
            updated.roundSecondsRemaining = clocks[cue.id] ?? cue.roundSecondsRemaining
            return updated
        }
        let cuesByID = Dictionary(cues.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let snapshots = recording.rankedPlayers ?? []
        let segments = cuts.map { cut in
            var segment = cut
            segment.caption = HighlightScoring.caption(for: cut.cues.compactMap { cuesByID[$0] }, from: cut.start, to: cut.end,
                                                       participation: cues)?
                .withRankedPlayer(from: snapshots)
            return segment
        }
        let identity = segments.isEmpty ? nil : ReelIdentity(recording: recording, cues: cues, segments: segments)
        let poster = posters?.appendingPathComponent(job.id.uuidString + ".jpg")
        var retained = false
        defer {
            if !retained {
                outputs.discardRender(job.id)
                if let poster { try? FileManager.default.removeItem(at: poster) }
            }
        }

        let rendered: ReelArtifact?
        if let identity {
            try await store.setReelProgress(job.id, phase: .rendering)
            let local = try outputs.beginRender(job.id)
            rendered = try await MontageExporter.renderHighlight(source: source, segments: segments, identity: identity,
                destination: local, theme: theme) { fraction in
                    try? await store.setReelProgress(job.id, phase: .rendering, fraction: fraction)
                }
            _ = try await validateSource(recording)
        } else {
            rendered = nil
        }
        var posterTime: Double?
        if rendered != nil, let poster, let (cue, segment) = Self.posterCue(scan.cues, within: segments) {
            posterTime = try? await VideoProcessor().highlightPoster(url: source,
                within: ScanRange(start: segment.start, end: segment.end), near: cue.firstSeen, destination: poster)
        }
        try Task.checkCancellation()
        let report = ReelReport(
            jobID: job.id, recordingID: recording.id, sourceFingerprint: recording.fingerprint,
            detector: scan.detector, detectorVersion: scan.detectorVersion, range: scan.range,
            decodedFrames: scan.decodedFrames, sampledFrames: scan.sampledFrames,
            scanSeconds: scan.scanSeconds, cues: cues, segments: segments, artifact: rendered,
            posterTime: posterTime, identity: identity, graphicsVersion: rendered == nil ? nil : 6
        )
        if let rendered, let identity {
            let checkpoint = try await outputs.retainRender(rendered, jobID: job.id, title: identity.title,
                                                            sources: [source], reel: report)
            retained = true
            try await finish(checkpoint, jobID: job.id)
        } else {
            try await store.completeReel(report)
        }
    }

    private func finish(_ checkpoint: ReelRenderCheckpoint, jobID: UUID) async throws {
        guard var report = checkpoint.reel, report.jobID == jobID else {
            throw PlatformError.invalid("The retained reel report is unavailable.")
        }
        report.artifact = try await outputs.publish(checkpoint, jobID: jobID)
        try await store.completeReel(report)
        outputs.discardRender(jobID)
    }

    private func cueReport(for job: PersistentJob, recording: Recording, source: URL, preview: URL?) async throws -> ReelReport {
        if let reusedID = job.analysisSourceID {
            guard let report = try await store.reel(reusedID), report.recordingID == recording.id,
                  report.sourceFingerprint == recording.fingerprint else {
                throw PlatformError.invalid("The saved analysis no longer matches this recording.")
            }
            return report
        }
        try await store.setReelProgress(job.id, phase: .scanning, fraction: 0)
        let scan = try await FrameAnalyzer.analyzeFinals(url: source, range: job.scanRange) { update in
            var previewTime: Double?
            if let preview, let jpeg = update.jpeg {
                do { try jpeg.write(to: preview, options: .atomic); previewTime = update.time }
                catch { /* A preview is optional. Keep the latest successful frame. */ }
            }
            try await store.setReelProgress(job.id, phase: .scanning, fraction: update.fraction,
                                            range: update.range, markers: update.markers, previewTime: previewTime)
        }
        let profile = TheFinalsHUDTracker.profile
        return ReelReport(jobID: job.id, recordingID: recording.id, sourceFingerprint: recording.fingerprint,
                          detector: profile.id, detectorVersion: profile.version, range: scan.range,
                          decodedFrames: scan.timeline.decodedFrames, sampledFrames: scan.timeline.sampledFrames,
                          scanSeconds: scan.timeline.elapsedSeconds, cues: scan.cues, segments: [], artifact: nil)
    }

    private static func posterCue(_ cues: [HUDCue], within segments: [ReelSegment]) -> (HUDCue, ReelSegment)? {
        let candidates = cues.compactMap { cue -> (HUDCue, ReelSegment)? in
            guard cue.suitableForReel, let segment = segments.first(where: {
                $0.cues.contains(cue.id) && cue.firstSeen >= $0.start && cue.firstSeen < $0.end
            }) else { return nil }
            return (cue, segment)
        }
        return candidates.max { HighlightScoring.cueScore($0.0) < HighlightScoring.cueScore($1.0) }
    }
}
