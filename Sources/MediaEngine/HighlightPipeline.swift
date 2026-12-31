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
    private let finalsLookup: ArenyzeMatches?
    private let finalsRoster: @Sendable () async throws -> FinalsRoster
    private let discord: DiscordPublisher?
    private let video: VideoProcessor

    public init(store: LibraryStore, outputs: ClipOutputs, posters: URL? = nil, previews: URL? = nil, theme: ReelTheme = .init(),
                finalsLookup: ArenyzeMatches? = nil, finalsRoster: @escaping @Sendable () async throws -> FinalsRoster = { .init() },
                discord: DiscordPublisher? = nil,
                video: VideoProcessor = .init(),
                validateSource: @escaping @Sendable (Recording) async throws -> URL) {
        self.store = store
        self.outputs = outputs
        self.posters = posters
        self.previews = previews
        self.theme = theme
        self.finalsLookup = finalsLookup
        self.finalsRoster = finalsRoster
        self.discord = discord
        self.video = video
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
        do {
            try await build(job, recording: recording, source: source, original: source, preview: preview)
        } catch {
            try Task.checkCancellation()
            let cause = (error as? FrameReadFailure)?.cause ?? error
            guard VideoProcessor.isDecodeFailure(cause) else { throw error }
            let detail = error is FrameReadFailure ? error.localizedDescription : "\(recording.filename). \(error.localizedDescription)"
            guard let metadata = recording.metadata else { throw error }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("highlighter-recovery-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: directory) }
            let recovered = directory.appendingPathComponent("recovered.mp4")
            do {
                try await store.setReelProgress(job.id, phase: .recovering)
                try? await store.appendDiagnostic(.init(area: .processing, level: .warning, reference: job.id.uuidString,
                    message: "Native video decode failed. Trying FFmpeg recovery for \(detail)"))
                _ = try await validateSource(recording)
                try await video.recoverForEditing(source: source, destination: recovered, duration: metadata.duration)
                _ = try await validateSource(recording)
                try await build(job, recording: recording, source: recovered, original: source, preview: preview)
            } catch {
                try Task.checkCancellation()
                throw PlatformError.media("Native decode failed for \(detail) FFmpeg recovery failed. \(error.localizedDescription)")
            }
        }
    }

    private func build(_ job: PersistentJob, recording: Recording, source: URL, original: URL, preview: URL?) async throws {
        let scan = try await cueReport(for: job, recording: recording, source: source, preview: preview)
        try await store.setReelProgress(job.id, phase: .planning)
        try Task.checkCancellation()
        _ = try await validateSource(recording)
        let pointBreakHUD: Bool
        if let reviewed = scan.pointBreakHUD { pointBreakHUD = reviewed }
        else { pointBreakHUD = try await FrameAnalyzer.hasPointBreakHUD(source: source, within: scan.range) }
        var identifiedRecording = recording
        if pointBreakHUD { identifiedRecording.detectedGameMode = "Point Break" }
        var reviewedCues = scan.needsCashoutContextReview
            ? try await FrameAnalyzer.corroborateCashoutLeadIn(source: source, cues: scan.cues, within: scan.range)
            : scan.cues
        if scan.needsCashoutSequenceReview {
            let payouts = reviewedCues.filter { $0.kind == .cashoutComplete && $0.suitableForReel && ($0.cashGain ?? 0) > 0 }
            let sequences = try await FrameAnalyzer.cashoutSequences(source: source, payouts: payouts, within: scan.range)
            for index in reviewedCues.indices {
                reviewedCues[index].cashoutSequence = sequences[reviewedCues[index].id]
            }
        }
        let linkedMatch = try await store.recordingMatch(recording.id)
        let finals = try await store.finalsContextSettings().automatic
            ? await resolveFinalsContext(recording, cues: reviewedCues, linkedMatch: linkedMatch, pointBreakHUD: pointBreakHUD) : nil
        if let mode = finals?.mode, identifiedRecording.linkedGameMode == nil {
            identifiedRecording.detectedGameMode = mode
        }
        for index in reviewedCues.indices {
            let cue = reviewedCues[index]
            reviewedCues[index].rankedElimination = finals?.rankedElimination(for: cue)
        }
        let selection: HighlightSelection
        if let saved = job.highlightSelection { selection = saved }
        else { selection = try await store.highlightSelection() }
        var laughterReviewed = scan.laughterReviewed
        if scan.needsLaughterReview(for: selection) {
            do {
                reviewedCues += try await LaughterDetector.laughs(source: source, within: scan.range)
                reviewedCues.sort { $0.firstSeen < $1.firstSeen }
                laughterReviewed = true
            } catch {
                try Task.checkCancellation()
                // The HUD highlights still stand. The next build tries the audio again.
                try? await store.appendDiagnostic(.init(area: .processing, level: .warning, reference: job.id.uuidString,
                    message: "Couldn’t check the recording for laughter. \(error.localizedDescription)"), repeatAfter: 60)
            }
        }
        var frustrationReviewed = scan.frustrationReviewed
        if scan.needsFrustrationReview(for: selection) {
            do {
                reviewedCues += try await VoiceTranscriber.frustration(source: source, within: scan.range)
                reviewedCues.sort { $0.firstSeen < $1.firstSeen }
                frustrationReviewed = true
            } catch {
                try Task.checkCancellation()
                try? await store.appendDiagnostic(.init(area: .processing, level: .warning, reference: job.id.uuidString,
                    message: "Couldn’t check the recording for frustrated moments. \(error.localizedDescription)"), repeatAfter: 60)
            }
        }
        let plays = FinalsPlayPlanner.plan(cues: reviewedCues, in: scan.range, selection: selection)
        let quietCuts = try await QuietCutAudio.cuts(source: source, windows: plays.map(\.audioCutWindow),
                                                   preferred: plays.map { $0.segment.end })
        let leadCuts = try await QuietCutAudio.leadingCuts(source: source, windows: plays.map(\.audioLeadWindow),
                                                         preferred: plays.map { $0.segment.start })
        let reactions: [VoiceReaction]?
        if !selection.detectsVoiceReactions || scan.voiceReactions != nil {
            reactions = scan.voiceReactions
        } else {
            do {
                reactions = try await VoiceReactionAnalyzer.analyze(source: source, within: scan.range)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try await store.appendDiagnostic(.init(area: .processing, level: .warning, reference: job.id.uuidString,
                    message: "Voice reaction analysis unavailable. The HUD edit can still render. \(error.localizedDescription)"))
                reactions = nil
            }
        }
        let dialogue: [DialogueContext]?
        if !selection.usesDialogue || (scan.dialogueContexts != nil && scan.editorVersion == ReelReport.currentEditorVersion) {
            dialogue = scan.dialogueContexts
        } else if let reactions, !reactions.isEmpty {
            do {
                dialogue = try await VoiceTranscriber.contexts(source: source, within: scan.range, reactions: reactions)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try await store.appendDiagnostic(.init(area: .processing, level: .warning, reference: job.id.uuidString,
                    message: "Local speech recognition unavailable. Using the audio and HUD timings. \(error.localizedDescription)"))
                dialogue = nil
            }
        } else {
            dialogue = nil
        }
        let speech = selection.usesDialogue ? dialogue ?? [] : []
        let hudCuts = zip(plays, zip(quietCuts, leadCuts)).map { $0.cutting(at: $1.0, startingAt: $1.1) }
        let preferences = try await store.clipPreferences()
        // The dedicated laughter detector and the broader voice detector may hear the same laugh.
        let waveforms = (reactions ?? []).filter { reaction in
            guard selection.events.contains(.laughter), reaction.kind == .laughter else { return true }
            return !reviewedCues.contains { $0.kind == .laughter && reaction.time >= $0.firstSeen - 1 && reaction.time <= $0.lastSeen + 1 }
        }
        let combined = FinalsPlayPlanner.includingReactions(selection.detectsVoiceReactions ? waveforms : [],
                                                        in: hudCuts, within: scan.range, cues: reviewedCues, preferences: preferences, dialogue: speech)
        let cuts = FinalsPlayPlanner.contextualEdits(combined, cues: reviewedCues, reactions: reactions ?? [],
            range: scan.range, recording: recording.id, selection: selection, preferences: preferences, dialogue: speech)
        let objectives = reviewedCues.filter { cue in
            cue.kind.isObjective && cue.suitableForReel && cue.roundSecondsRemaining == nil && cuts.contains {
                $0.cues.contains(cue.id) && $0.start <= cue.firstSeen && cue.firstSeen < $0.end
            }
        }
        let combat = reviewedCues.filter {
            $0.suitableForReel && $0.perspective == .firstPerson && $0.roundSecondsRemaining == nil &&
                ($0.kind == .elimination || $0.kind == .assist)
        }
        // Spread clock readings across the recording so matches late in a long capture can still align.
        let stride = max(1, (combat.count + 31) / 32)
        let clockAnchors = combat.enumerated().compactMap { $0.offset % stride == 0 ? $0.element : nil }
        let clocks = try await FrameAnalyzer.roundClocks(source: source, cues: objectives + clockAnchors, within: scan.range)
        let cues = reviewedCues.map { cue in
            var updated = cue
            updated.roundSecondsRemaining = clocks[cue.id] ?? cue.roundSecondsRemaining
            return updated
        }
        let cuesByID = Dictionary(cues.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let snapshots = recording.rankedPlayers ?? []
        let match = finals?.match ?? linkedMatch
        let timeline = RecordingMatchTimeline.infer(clock: RecordingMatchClock(recording: recording),
            matches: [match].compactMap { $0 }, cues: cues, confirmedMatchID: linkedMatch?.providerMatchID)
        let mode = identifiedRecording.gameMode ?? HUDCue.inferredFinalsMode(from: cues)
        let sightings: [LoadoutSighting]?
        if let saved = scan.loadoutSightings {
            sightings = saved
        } else {
            sightings = (try? await FrameAnalyzer.observedLoadouts(source: source, within: scan.range, cues: cues,
                                                                   configuredPlayer: recording.player))
            try Task.checkCancellation()
        }
        let segments = cuts.map { cut in
            var segment = cut
            let activity = cut.cues.compactMap { cuesByID[$0] }
            let visible = cues.filter { $0.firstSeen >= cut.start && $0.firstSeen < cut.end }
            let moment = HighlightScoring.moment(in: activity, selection: selection, streak: cut.streak, participation: visible)
            let caption = moment.flatMap {
                HighlightScoring.caption(for: activity, from: cut.start, to: cut.end, participation: visible, moment: $0)
            } ?? cut.caption
            segment.caption = caption?
                .withRankedPlayer(from: snapshots)
                .withLoadout(from: sightings ?? [], visibleSource: ScanRange(start: cut.start, end: cut.end))
            if var caption = segment.caption, caption.perspective == .firstPerson,
               let player = caption.player, let finals, finals.matches(player) {
                caption.rankedPlayer = finals.hidesRank ? nil : finals.profile ?? caption.rankedPlayer
                if finals.contains(caption.timestamp) { caption.matchRank = finals.matchRank }
                segment.caption = caption
            }
            segment.arena = ReelArena.at(segment.caption?.timestamp ?? cut.activity?.first?.time ?? (cut.start + cut.end) / 2,
                                         in: timeline, linked: linkedMatch, fallbackMode: mode)
            if segment.caption?.matchRank != nil {
                segment.arena = ReelArena(map: segment.arena?.map, mode: "Ranked")
            }
            return segment
        }
        let identity = segments.isEmpty ? nil : ReelIdentity(recording: identifiedRecording, cues: cues, segments: segments)
        let poster = posters?.appendingPathComponent(job.id.uuidString + ".jpg")
        var retained = false
        defer {
            if !retained {
                outputs.discardRender(job.id)
                if let poster { try? FileManager.default.removeItem(at: poster) }
            }
        }

        let exportSettings = try await store.clipExportSettings()
        let presentation = exportSettings.presentation ?? .framed
        let frameStyle = presentation == .framed ? exportSettings.resolvedFrameStyle : nil
        let rendered: ReelArtifact?
        if let identity {
            try await store.setReelProgress(job.id, phase: .rendering)
            var cards: [MontagePlayerCard?]?
            if presentation == .framed, let discord {
                do { cards = try await discord.cardsWithPlayerProfiles(segments.map { MontagePlayerCard(caption: $0.caption) }) }
                catch is CancellationError { throw CancellationError() }
                catch {
                    try? await store.appendDiagnostic(.init(area: .publishing, level: .warning, reference: job.id.uuidString,
                        message: "Couldn’t load linked player profiles. The highlight can still render."), repeatAfter: 60)
                }
            }
            let speakers = presentation == .framed ? await discord?.speakers(in: [recording.id])[recording.id] ?? [] : []
            let local = try outputs.beginRender(job.id)
            rendered = try await MontageExporter.renderHighlight(source: source, segments: segments, identity: identity,
                destination: local, theme: theme, presentation: presentation, frameStyle: frameStyle,
                thumbnail: presentation == .framed ? theme.recordingThumbnail(recording.id) : nil, playerCards: cards, speakers: speakers) { fraction in
                    try? await store.setReelProgress(job.id, phase: .rendering, fraction: fraction)
                }
            _ = try await validateSource(recording)
        } else {
            rendered = nil
        }
        var posterTime: Double?
        if rendered != nil, let poster, let (cue, segment) = Self.posterCue(cues, within: segments) {
            posterTime = try? await VideoProcessor().highlightPoster(url: source,
                within: ScanRange(start: segment.start, end: segment.end), near: cue.firstSeen, destination: poster)
        } else if rendered != nil, let poster, let segment = segments.first,
                  let reaction = segment.activity?.first(where: { $0.kind == .reaction }) {
            posterTime = try? await VideoProcessor().highlightPoster(url: source,
                within: ScanRange(start: segment.start, end: segment.end), near: reaction.time, destination: poster)
        }
        try Task.checkCancellation()
        let report = ReelReport(
            jobID: job.id, recordingID: recording.id, sourceFingerprint: recording.fingerprint,
            detector: scan.detector, detectorVersion: scan.detectorVersion, range: scan.range,
            decodedFrames: scan.decodedFrames, sampledFrames: scan.sampledFrames,
            scanSeconds: scan.scanSeconds, cues: cues, segments: segments, artifact: rendered,
            posterTime: posterTime, identity: identity, graphicsVersion: rendered == nil ? nil : MontageExporter.graphicsVersion(for: frameStyle),
            cashoutContextReviewed: true, cashoutSequenceReviewed: true, pointBreakHUD: pointBreakHUD,
            finalsContext: finals?.state, presentation: rendered == nil ? nil : presentation, loadoutSightings: sightings,
            voiceReactions: reactions, dialogueContexts: dialogue,
            laughterReviewed: laughterReviewed, frustrationReviewed: frustrationReviewed
        )
        if let rendered, let identity {
            let checkpoint = try await outputs.retainRender(rendered, jobID: job.id, title: identity.title,
                                                            sources: [original], reel: report)
            retained = true
            try await finish(checkpoint, jobID: job.id)
        } else {
            try await store.completeReel(report)
        }
    }

    private struct FinalsContext {
        var state: FinalsContextState
        var embarkID: String?
        var profile: RankedPlayerSnapshot?
        var mode: String?
        var match: MatchSnapshot?
        var recordingWindow: ScanRange?
        var bracket: FinalsRankedBracket?
        var matchRank: ReelMatchRank?
        var hidesRank = false

        func matches(_ player: String) -> Bool {
            guard let embarkID, let name = WatchRoster.handle(embarkID) else { return false }
            return name == WatchRoster.handle(player)
        }

        func contains(_ timestamp: Double) -> Bool {
            recordingWindow.map { timestamp >= $0.start && timestamp <= $0.end } ?? true
        }

        func rankedElimination(for cue: HUDCue) -> RankedElimination? {
            guard cue.kind == .elimination, cue.suitableForReel, cue.perspective == .firstPerson,
                  let player = cue.player, matches(player), contains(cue.firstSeen), let embarkID,
                  let target = cue.eliminationTarget else { return nil }
            return bracket?.elimination(by: embarkID, target: target)
        }
    }

    private func resolveFinalsContext(_ recording: Recording, cues: [HUDCue], linkedMatch: MatchSnapshot?,
                                      pointBreakHUD: Bool) async -> FinalsContext {
        guard let finalsLookup else { return FinalsContext(state: .needsKey) }
        var context = FinalsContext(state: .needsPlayer)
        do {
            guard try await finalsLookup.settings().lookupAvailable else { return FinalsContext(state: .needsKey) }
            let observed = Set(cues.filter {
                $0.suitableForReel && $0.perspective == .firstPerson && ($0.kind == .elimination || $0.kind == .assist)
            }.compactMap { $0.player.flatMap(WatchRoster.handle) })
            guard !observed.isEmpty else { return context }
            let roster = try await finalsRoster()
            let known = [linkedMatch?.embarkID, WatchRoster.lookupIDs([recording.player]).first].compactMap { $0 }
            let rosterMatches = roster.lookupIDs.filter { WatchRoster.handle($0).map(observed.contains) == true }
            var player = known.first { WatchRoster.handle($0).map(observed.contains) == true }
                ?? (rosterMatches.count == 1 ? rosterMatches.first : nil)
            if player == nil, let owner = try await finalsLookup.accountUsername(),
               WatchRoster.handle(owner).map(observed.contains) == true { player = owner }
            guard let embarkID = player else { return context }
            context.embarkID = embarkID
            let lookup = try await finalsLookup.ranked(for: embarkID)
            guard lookup.embarkID.caseInsensitiveCompare(embarkID) == .orderedSame else { return context }
            context.hidesRank = lookup.scoreHidden == true
            context.profile = lookup.snapshot()
            context.state = .ambiguousMatch
            let match: MatchSnapshot
            if let linkedMatch, linkedMatch.embarkID.caseInsensitiveCompare(embarkID) == .orderedSame {
                if linkedMatch.source == .finalsID {
                    guard let refreshed = try await finalsLookup.finalsMatch(confirmed: linkedMatch) else { return context }
                    match = refreshed
                } else {
                    context.state = .profileOnly
                    return context
                }
            } else {
                let recent = try await finalsLookup.recent(for: embarkID)
                let clock = RecordingMatchClock(recording: recording)
                guard let candidate = MatchCandidate.automatic(recent, using: clock),
                      let start = candidate.match.startedAt, let end = candidate.match.endedAt, let timing = candidate.timing else {
                    return context
                }
                match = candidate.match
                let origin = clock.timestamp.addingTimeInterval(timing.assumedCaptureEdge == .end ? -clock.duration : 0)
                context.recordingWindow = ScanRange(start: start.timeIntervalSince(origin), end: end.timeIntervalSince(origin))
            }
            if pointBreakHUD, match.mode?.lowercased().filter(\.isLetter) != "pointbreak" { return context }
            context.state = .matched
            context.mode = match.mode
            context.match = match
            if match.isRanked, lookup.scoreHidden != true {
                context.bracket = try? await finalsLookup.bracket(for: match)
                let starting = context.bracket?.startScore(for: embarkID)
                if starting != nil || match.rankedScoreDelta != nil {
                    context.matchRank = ReelMatchRank(embarkID: embarkID, scoreAtStart: starting, delta: match.rankedScoreDelta,
                                                      leagueAtStart: context.bracket?.startLeague(for: embarkID), matchID: match.providerMatchID)
                }
            }
        } catch {
            context.state = .unavailable
        }
        return context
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
                          scanSeconds: scan.timeline.elapsedSeconds, cues: scan.cues, segments: [], artifact: nil,
                          editorVersion: nil)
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
