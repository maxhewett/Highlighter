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
    private let theme: ReelTheme
    private let validateSource: @Sendable (Recording) async throws -> URL

    public init(store: LibraryStore, outputs: ClipOutputs, posters: URL? = nil, theme: ReelTheme = .init(),
                validateSource: @escaping @Sendable (Recording) async throws -> URL) {
        self.store = store
        self.outputs = outputs
        self.posters = posters
        self.theme = theme
        self.validateSource = validateSource
    }

    public func process(_ job: PersistentJob) async throws {
        guard let recordingID = job.recordingID, let recording = try await store.recording(recordingID), recording.state == .ready else {
            throw PlatformError.invalid("The recording is unavailable for analysis.")
        }
        let source = try await validateSource(recording)
        let scan = try await cueReport(for: job, recording: recording, source: source)
        try Task.checkCancellation()
        _ = try await validateSource(recording)
        let plays = FinalsPlayPlanner.plan(cues: scan.cues, in: scan.range)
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
            segment.caption = HighlightScoring.caption(for: cut.cues.compactMap { cuesByID[$0] }, from: cut.start, to: cut.end)?
                .withRankedPlayer(from: snapshots)
            return segment
        }
        let identity = segments.isEmpty ? nil : ReelIdentity(recording: recording, cues: cues, segments: segments)
        let file: StagedReel? = if let identity {
            try await outputs.stage(jobID: job.id, title: identity.title, sources: [source])
        } else { nil }
        defer { file?.discardTemporary() }

        let poster = posters?.appendingPathComponent(job.id.uuidString + ".jpg")
        do {
            let artifact: ReelArtifact?
            if let identity, let file {
                if let recovered = file.recovered {
                    _ = try await validateSource(recording)
                    artifact = recovered
                } else {
                    try await store.setJobProgress(job.id, 0.85)
                    let rendered = try await MontageExporter.renderHighlight(source: source, segments: segments,
                        identity: identity, destination: file.temporary, theme: theme)
                    _ = try await validateSource(recording)
                    artifact = try await file.publish(rendered, jobID: job.id, store: store)
                }
            } else {
                artifact = nil
            }
            var posterTime: Double?
            if artifact != nil, let poster, let (cue, segment) = Self.posterCue(scan.cues, within: segments) {
                posterTime = try? await VideoProcessor().highlightPoster(url: source,
                    within: ScanRange(start: segment.start, end: segment.end), near: cue.firstSeen, destination: poster)
            }
            try Task.checkCancellation()
            let report = ReelReport(
                jobID: job.id, recordingID: recording.id, sourceFingerprint: recording.fingerprint,
                detector: scan.detector, detectorVersion: scan.detectorVersion, range: scan.range,
                decodedFrames: scan.decodedFrames, sampledFrames: scan.sampledFrames,
                scanSeconds: scan.scanSeconds, cues: cues, segments: segments, artifact: artifact,
                posterTime: posterTime, identity: identity, graphicsVersion: artifact == nil ? nil : 3
            )
            try await store.completeReel(report)
        } catch {
            if let poster { try? FileManager.default.removeItem(at: poster) }
            throw error
        }
    }

    private func cueReport(for job: PersistentJob, recording: Recording, source: URL) async throws -> ReelReport {
        if let reusedID = job.analysisSourceID {
            guard let report = try await store.reel(reusedID), report.recordingID == recording.id,
                  report.sourceFingerprint == recording.fingerprint else {
                throw PlatformError.invalid("The saved analysis no longer matches this recording.")
            }
            try await store.setJobProgress(job.id, 0.8)
            return report
        }
        let scan = try await FrameAnalyzer.analyzeFinals(url: source, range: job.scanRange) { completed in
            try await store.setJobProgress(job.id, completed * 0.8)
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
