import ClipEngine
import Foundation
import SharedModels
import StorageEngine
import VideoEngine
import VisionEngine

public struct DailyMontagePipeline: Sendable {
    private let store: LibraryStore
    private let outputs: ClipOutputs
    private let theme: ReelTheme
    private let instances: InstanceHub?
    private let discord: DiscordPublisher?
    private let localOrigin: URL?
    private let validateSource: @Sendable (Recording) async throws -> URL

    public init(store: LibraryStore, outputs: ClipOutputs, theme: ReelTheme = .init(), instances: InstanceHub? = nil,
                discord: DiscordPublisher? = nil, localOrigin: URL? = nil,
                validateSource: @escaping @Sendable (Recording) async throws -> URL) {
        self.store = store
        self.outputs = outputs
        self.theme = theme
        self.instances = instances
        self.discord = discord
        self.localOrigin = localOrigin
        self.validateSource = validateSource
    }

    public static func enqueue(_ input: DailyMontageRequest, in store: LibraryStore,
                               instances: InstanceHub? = nil, roster: [String] = [],
                               rebuilding: Bool = false, priorPlan: DailyMontagePlan? = nil) async throws -> PersistentJob {
        var plan = try await plan(input, in: store, instances: instances, roster: roster)
        if input.bestOf != nil && plan.clips.isEmpty {
            throw PlatformError.invalid("No standout plays matched these filters. Try a longer period or a different player, class or weapon.")
        }
        if input.rankedOnly && plan.clips.isEmpty {
            throw PlatformError.invalid("No finished highlights had a confirmed Ranked mode in this season.")
        }
        if plan.clips.isEmpty, let children = plan.childSummaries, children.allSatisfy({ $0.availableHighlights == 0 }) {
            let dateBasis = input.dateBasis == .recorded ? "recording dates" : "import dates"
            throw PlatformError.invalid("The parent and connected children have no finished highlights in these \(dateBasis).")
        }
        if let priorPlan, try await store.finalsContextSettings().automatic {
            plan = retainingRankContext(in: plan, from: priorPlan)
        }
        return try await store.enqueueMontage(plan, rebuilding: rebuilding)
    }

    static func retainingRankContext(in plan: DailyMontagePlan, from prior: DailyMontagePlan) -> DailyMontagePlan {
        let clips = plan.clips.map { clip in
            guard clip.arena?.isRanked == true, var card = clip.playerCard, let id = card.confirmedEmbarkID,
                  let previous = prior.clips.first(where: { old in
                      old.arena?.isRanked == true && old.recordingID == clip.recordingID &&
                      old.sourceFingerprint == clip.sourceFingerprint && old.sourceReelID == clip.sourceReelID &&
                      old.contributorID == clip.contributorID && old.start == clip.start && old.end == clip.end &&
                      old.child?.sha256 == clip.child?.sha256 &&
                      sameCaptureTime(old.capturedAt, clip.capturedAt) &&
                      old.playerCard?.matchRank?.embarkID.caseInsensitiveCompare(id) == .orderedSame
                  })?.playerCard?.matchRank else { return clip }
            let current = card.matchRank
            let score = current?.scoreAtStart ?? previous.scoreAtStart
            let change = current?.delta ?? previous.delta
            let league = current?.scoreAtStart != nil ? current?.leagueAtStart : previous.leagueAtStart
            guard current?.matchID == nil || previous.matchID == nil || current?.matchID == previous.matchID else { return clip }
            card.matchRank = .init(embarkID: id, scoreAtStart: score, delta: change, leagueAtStart: league,
                                   matchID: current?.matchID ?? previous.matchID)
            var retained = clip
            retained.playerCard = card
            return retained
        }
        return .init(request: plan.request, clips: clips, presentation: plan.presentation, childSummaries: plan.childSummaries,
                     contextPrepared: plan.contextPrepared, frameStyle: plan.frameStyle)
    }

    private static func sameCaptureTime(_ first: Date?, _ second: Date?) -> Bool {
        guard let first, let second else { return first == nil && second == nil }
        return abs(first.timeIntervalSince(second)) < 1
    }

    public static func plan(_ input: DailyMontageRequest, in store: LibraryStore,
                            instances: InstanceHub? = nil, roster: [String] = []) async throws -> DailyMontagePlan {
        let (request, window) = try input.validated()
        let candidates = try await store.montageSources(in: window, dateBasis: request.dateBasis, considerOverlap: instances != nil)
        let selection = try await store.highlightSelection()
        let presentation = ReelPresentation.framed
        let frameStyle = try await store.clipExportSettings().resolvedFrameStyle
        var sources: [MontageSource] = []
        var timelines: [UUID: [RecordingMatchSpan]] = [:]
        let role = try await instances?.status().role ?? .standalone
        for source in candidates {
            let timeline: [RecordingMatchSpan]
            if let instances, request.dateBasis == .recorded || role != .standalone {
                timeline = (try? await instances.matchTimeline(recording: source.recording, cues: source.report.cues)) ?? []
            } else { timeline = [] }
            timelines[source.recording.id] = timeline
            if let range = InstanceHub.sessionRange(source, window: window, dateBasis: request.dateBasis, timeline: timeline) {
                var ranked = timeline.isEmpty ? nil : timeline.filter { ReelArena.isRankedMode($0.mode) }.map(\.range)
                if timeline.isEmpty, request.rankedOnly, let mode = try await store.recordingMatch(source.recording.id)?.mode {
                    ranked = ReelArena.isRankedMode(mode) ? [range] : []
                }
                sources.append(.init(recording: source.recording, report: source.report, sessionRange: range, rankedRanges: ranked))
            }
        }
        let initial = DailyMontagePlanner.plan(request: request, sources: sources, selection: selection,
                                               presentation: presentation, preferences: try await store.clipPreferences())
        let sourceByID = Dictionary(uniqueKeysWithValues: sources.map { ($0.recording.id, $0) })
        var decorated: [MontageClip] = []
        for var clip in initial.clips {
            if let source = sourceByID[clip.recordingID] {
                let range = ScanRange(start: clip.start, end: clip.end)
                let timeline = timelines[clip.recordingID] ?? []
                let linked = try await store.recordingMatch(clip.recordingID)
                let time = clip.caption?.timestamp ?? (clip.start + clip.end) / 2
                let matches = timeline.filter { $0.range.start <= time && time < $0.range.end }
                if matches.count == 1 { clip.matchID = matches.first?.id }
                let arena = ReelArena.at(time,
                    in: timeline, linked: linked, fallbackMode: source.recording.gameMode ?? source.report.identity?.mode)
                clip.arena = ReelArena(map: arena?.map ?? clip.arena?.map, mode: arena?.mode ?? clip.arena?.mode)
                clip.playerCard = InstanceHub.playerCard(source, caption: clip.caption, range: range, timeline: timeline)
                let anchors = InstanceHub.angleCues(source.report.cues, range: range, timeline: timeline)
                clip.angleCues = anchors.isEmpty ? nil : anchors
                if role == .parent, request.includeChildren != false, request.bestOf == nil {
                    let observations = source.report.cues.compactMap { cue -> RecordingAngleObservation? in
                        guard cue.firstSeen >= range.start, cue.firstSeen < range.end else { return nil }
                        return RecordingAngleObservation(cue: cue, displayTime: cue.firstSeen)
                    }
                    if !observations.isEmpty {
                        clip.timing = MontageTiming(clock: RecordingMatchClock(recording: source.recording),
                                                    observations: observations)
                    }
                }
                clip.capturedAt = timeline.first?.captureStart.addingTimeInterval(clip.start)
            }
            decorated.append(clip)
        }
        let local = DailyMontagePlan(request: request, clips: decorated, presentation: presentation, frameStyle: frameStyle)
        guard let instances else { return local }
        let remote = try await instances.childClips(request: request, window: window, selection: selection,
                                                    localFingerprints: Set(local.clips.map(\.sourceFingerprint)), roster: roster)
        var angles = remote.angles
        if role == .parent, request.bestOf == nil, request.includeChildren != false, !remote.summaries.isEmpty {
            let players = Set(request.players ?? [])
            for source in try await store.montageAngleSources(in: window, dateBasis: request.dateBasis) {
                // The accepted-play report may differ from the latest analysis for this recording.
                let timeline = sourceByID[source.recording.id]?.report.jobID == source.report.jobID
                    ? timelines[source.recording.id] : nil
                if let recording = try await instances.recordingAngles(source, timeline: timeline),
                   let clip = InstanceHub.angleSource(recording, players: players) { angles.append(clip) }
            }
        }
        let dates = Dictionary(uniqueKeysWithValues: sources.map { ($0.recording.id, $0.recording.recordedAt) })
        let combined = DailyMontagePlanner.combine(local, localDates: dates, remote: remote.clips, angles: angles)
        return DailyMontagePlan(request: combined.request, clips: combined.clips, presentation: combined.presentation,
                                childSummaries: remote.summaries.isEmpty ? nil : remote.summaries, frameStyle: combined.frameStyle)
    }

    public func process(_ job: PersistentJob) async throws {
        guard var plan = try await store.montagePlan(job.id), !plan.clips.isEmpty else {
            throw PlatformError.invalid("The daily reel plan is unavailable.")
        }
        if let saved = try await store.renderCheckpoint(job.id) {
            try await finish(saved, jobID: job.id, plan: plan)
            return
        }
        try await store.setReelProgress(job.id, phase: .planning)
        let childExports = try await stagedChildExports(in: plan.clips, jobID: job.id)
        if plan.contextPrepared != true {
            plan = try await preparedContext(for: plan, jobID: job.id, childExports: childExports)
        }
        var recordings: [UUID: Recording] = [:]
        var paths: [UUID: URL] = [:]
        var thumbnails: [UUID: Data?] = [:]
        var inputs: [MontageInput] = []
        let localIDs = Set(plan.clips.filter { $0.contributorID == nil }.map(\.recordingID))
        let speakers = plan.presentation == .fullFrame || plan.request.cueOverlays == false
            ? [:] : await discord?.speakers(in: localIDs) ?? [:]
        for clip in plan.clips {
            try Task.checkCancellation()
            let thumbnail: Data?
            if plan.presentation != .fullFrame, clip.cameraCut != true, theme.arenaArtwork(clip.arena) == nil {
                if let cached = thumbnails[clip.recordingID] {
                    thumbnail = cached
                } else {
                    if let childID = clip.contributorID {
                        thumbnail = try? await instances?.childRecordingThumbnail(childID, recordingID: clip.recordingID)
                    } else {
                        thumbnail = theme.recordingThumbnail(clip.recordingID)
                    }
                    thumbnails.updateValue(thumbnail, forKey: clip.recordingID)
                }
            } else { thumbnail = nil }
            if let media = clip.childRecording {
                guard clip.alternateAngle == true, clip.duration <= 6.001, let localOrigin,
                      let range = try? ScanRange(start: clip.start, end: clip.end).validated(for: media.duration) else {
                    throw PlatformError.media("The alternate recording range is unavailable.")
                }
                var url = URLComponents()
                url.path = "/api/v1/instances/\(media.instanceID.uuidString)/recordings/\(clip.recordingID.uuidString)/video"
                url.queryItems = [.init(name: "fingerprint", value: clip.sourceFingerprint)]
                guard let original = url.url(relativeTo: localOrigin)?.absoluteURL else {
                    throw PlatformError.media("The paired recording playback address is unavailable.")
                }
                inputs.append(MontageInput(source: original, range: range, playerCard: clip.playerCard, alternateAngle: true,
                                           cameraCut: clip.cameraCut == true, arena: clip.arena, thumbnail: thumbnail,
                                           comments: clip.comments))
                continue
            }
            if let media = clip.child {
                guard let export = childExports[media.sha256] else {
                    throw PlatformError.media("A child highlight download is unavailable.")
                }
                let range = try ScanRange(start: clip.start, end: clip.end).validated(for: media.duration)
                let reframing = export.framed && plan.presentation != .fullFrame
                inputs.append(MontageInput(source: export.url, range: range,
                    activity: reframing && plan.request.cueOverlays != false ? clip.activity : nil,
                    playerCard: clip.playerCard, alternateAngle: clip.alternateAngle == true, sourceFramed: export.framed,
                    cameraCut: clip.cameraCut == true, arena: clip.arena, thumbnail: thumbnail,
                    sourceGraphicsVersion: media.graphicsVersion, comments: clip.comments))
                continue
            }
            if recordings[clip.recordingID] == nil {
                recordings[clip.recordingID] = try await store.recording(clip.recordingID)
            }
            guard let recording = recordings[clip.recordingID], recording.state == .ready,
                  let metadata = recording.metadata, recording.fingerprint == clip.sourceFingerprint else {
                throw PlatformError.media("A montage source recording changed or is unavailable.")
            }
            if paths[recording.id] == nil { paths[recording.id] = try await validateSource(recording) }
            guard let url = paths[recording.id] else { throw PlatformError.media("A montage source path is unavailable.") }
            let range = try ScanRange(start: clip.start, end: clip.end).validated(for: metadata.duration)
            inputs.append(MontageInput(source: url, range: range, caption: plan.request.cueOverlays == false ? nil : clip.caption,
                                       activity: plan.request.cueOverlays == false ? nil : clip.activity,
                                       streak: clip.streak, playerCard: clip.playerCard, alternateAngle: clip.alternateAngle == true,
                                       cameraCut: clip.cameraCut == true, arena: clip.arena, thumbnail: thumbnail,
                                       comments: clip.comments, speakers: speakers[recording.id] ?? []))
        }

        let local = try outputs.beginRender(job.id)
        var retained = false
        defer { if !retained { outputs.discardRender(job.id) } }
        try await store.setReelProgress(job.id, phase: .rendering)
        let rendered = try await MontageExporter.render(inputs: inputs, options: plan.request,
                                                        destination: local, theme: theme,
                                                        presentation: plan.presentation ?? .framed, frameStyle: plan.frameStyle) { fraction in
            try? await store.setReelProgress(job.id, phase: .rendering, fraction: fraction)
        }
        for recording in recordings.values { _ = try await validateSource(recording) }
        let combinesInstances = plan.clips.contains { $0.contributorID != nil }
        let checkpoint = try await outputs.retainRender(rendered, jobID: job.id,
            title: plan.request.title ?? plan.request.defaultTitle, sources: combinesInstances ? [] : Array(paths.values))
        retained = true
        try await finish(checkpoint, jobID: job.id, plan: plan)
    }

    private struct ChildExport {
        let url: URL
        let framed: Bool
    }

    private func stagedChildExports(in clips: [MontageClip], jobID: UUID) async throws -> [String: ChildExport] {
        var exports: [String: ChildExport] = [:]
        var transferBytes: Int64 = 0
        for clip in clips {
            guard let media = clip.child, exports[media.sha256] == nil else { continue }
            try Task.checkCancellation()
            guard let instances else { throw PlatformError.media("This reel needs a connected child instance.") }
            transferBytes += media.bytes
            guard transferBytes <= 4 * 1_024 * 1_024 * 1_024 else {
                throw PlatformError.media("The combined reel requires more than 4 GB of downloads. Try a shorter reel.")
            }
            let range = try ScanRange(start: clip.start, end: clip.end).validated(for: media.duration)
            let url = try await instances.stagedMedia(for: media, reelID: clip.sourceReelID, jobID: jobID)
            let framed = try await MontageExporter.childExportIsFramed(media, source: url, within: range)
            exports[media.sha256] = ChildExport(url: url, framed: framed)
        }
        return exports
    }

    /// The staged child MP4 can contain useful HUD evidence that wasn't included
    /// in its highlight manifest. Inspect only a few candidate windows per reel.
    private func alignStealReactions(_ clips: [MontageClip], exports: [String: ChildExport]) async throws -> [MontageClip] {
        var edited = clips
        var remaining = 6
        for play in clips where play.child == nil && play.childRecording == nil {
            guard remaining > 0, let caption = play.caption, caption.kind == .cashoutSteal,
                  let gain = caption.cashGain, gain > 0,
                  let index = edited.firstIndex(of: play), let recording = try await store.recording(play.recordingID),
                  recording.fingerprint == play.sourceFingerprint else { continue }
            let candidates = edited.indices.filter { i in
                let clip = edited[i]
                return clip.child != nil && clip.cameraCut != true && clip.activity?.isEmpty == false &&
                    clip.activity?.allSatisfy { $0.kind == .reaction } == true &&
                    (clip.arena?.map == nil || play.arena?.map == clip.arena?.map)
            }
            guard !candidates.isEmpty else { continue }
            let source = try await validateSource(recording)
            let local = try await FrameAnalyzer.scoreboardSamples(source: source,
                times: (-4...4).map { caption.timestamp + Double($0) / 2 }.filter { $0 >= play.start && $0 < play.end })
            var matches: [(index: Int, offset: Double)] = []
            for candidate in candidates {
                guard remaining > 0 else { break }
                let other = edited[candidate]
                guard let media = other.child, let export = exports[media.sha256],
                      let reaction = other.activity?.first else { continue }
                remaining -= 1
                let viewport = export.framed ? MontageExporter.normalizedGameplayViewport(graphicsVersion: media.graphicsVersion) : nil
                let times = (-8...3).map { reaction.time + Double($0) / 2 }.filter { $0 >= other.start && $0 < other.end }
                let remote = try await FrameAnalyzer.scoreboardSamples(source: export.url, times: times, gameplayViewport: viewport)
                if let offset = DailyMontagePlanner.stealOffset(primary: local, alternate: remote, gain: gain) {
                    matches.append((candidate, offset))
                }
            }
            if matches.count == 1, let match = matches.first {
                edited = DailyMontagePlanner.joinSteal(edited, primary: index, alternate: match.index, offset: match.offset)
            }
        }
        return edited
    }

    private func preparedContext(for input: DailyMontagePlan, jobID: UUID,
                                 childExports: [String: ChildExport]) async throws -> DailyMontagePlan {
        guard input.presentation != .fullFrame else { return input }
        var clips = input.clips
        if !input.hasManualComments && !childExports.isEmpty {
            do { clips = try await alignStealReactions(clips, exports: childExports) }
            catch is CancellationError { throw CancellationError() }
            catch {
                try? await store.appendDiagnostic(.init(area: .processing, level: .warning, reference: jobID.uuidString,
                    message: "Couldn’t compare the cashout scoreboards. Keeping the original cuts."), repeatAfter: 60)
            }
        }
        var roster = (try? await discord?.finalsRoster().players) ?? []
        if clips.contains(where: { $0.cameraCut == true && $0.playerCard == nil }) {
            roster += (try? await discord?.voicePeople().players) ?? []
        }
        let resolved = MontagePlayerCard.resolvingIdentities(in: clips, roster: roster)
        for (index, card) in zip(clips.indices, resolved) { clips[index].playerCard = card }
        let knownPlayers = WatchRoster.lookupIDs(roster + resolved.compactMap { $0?.featureKey })
        var localAttempts = 0
        var childAttempts = 0
        for index in clips.indices {
            try Task.checkCancellation()
            let clip = clips[index]
            if let media = clip.child, let export = childExports[media.sha256], childAttempts < 8,
               clip.playerCard?.loadout?.weapon == nil, clip.playerCard != nil || !knownPlayers.isEmpty {
                childAttempts += 1
                do {
                    clips[index].playerCard = try await childPlayerCard(for: clip, export: export, media: media,
                        knownPlayers: knownPlayers, originalName: input.clips.first { $0.sourceReelID == clip.sourceReelID }?.playerCard?.name)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try? await store.appendDiagnostic(.init(area: .processing, level: .warning, reference: jobID.uuidString,
                        message: "Couldn’t check the loadout on one child play. The reel can still render."), repeatAfter: 60)
                }
                continue
            }
            guard clip.contributorID == nil, localAttempts < 8, var card = clip.playerCard, card.loadout?.weapon == nil,
                  let caption = clip.caption, let player = caption.player,
                  let handle = WatchRoster.handle(player), WatchRoster.handle(card.name) == handle,
                  caption.perspective != .unknown else { continue }
            if let loadout = caption.loadout, loadout.weapon != nil {
                card.loadout = loadout
                clips[index].playerCard = card
                continue
            }
            localAttempts += 1
            do {
                guard let recording = try await store.recording(clip.recordingID), recording.state == .ready,
                      recording.fingerprint == clip.sourceFingerprint else { continue }
                let source = try await validateSource(recording)
                let range = ScanRange(start: max(caption.timestamp - 3.5, clip.start),
                                      end: min(caption.timestamp + 3.5, clip.end))
                let report = try await store.reel(clip.sourceReelID)
                let cues = (report?.cues ?? []).filter { $0.firstSeen >= range.start && $0.firstSeen < range.end &&
                    $0.perspective == caption.perspective && $0.player.flatMap(WatchRoster.handle) == handle }
                let sightings = try await FrameAnalyzer.observedLoadouts(source: source, within: range, cues: cues,
                    configuredPlayer: caption.perspective == .firstPerson ? player : "")
                let observed = caption.withLoadout(from: sightings, visibleSource: range)
                if let loadout = observed.loadout, card.loadout == nil || loadout.weapon != nil {
                    card.loadout = loadout
                    clips[index].playerCard = card
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try? await store.appendDiagnostic(.init(area: .processing, level: .warning, reference: jobID.uuidString,
                    message: "Couldn’t check the loadout on one source play. The reel can still render."), repeatAfter: 60)
            }
        }
        if let instances {
            do {
                clips = Self.carryMatchThroughCuts(clips)
                let cards = try await instances.cardsWithRankContext(clips, window: input.request.validated().window)
                for (index, card) in zip(clips.indices, cards) {
                    clips[index].playerCard = card
                    if card?.matchRank != nil {
                        clips[index].arena = ReelArena(map: clips[index].arena?.map, mode: "Ranked")
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                try? await store.appendDiagnostic(.init(area: .processing, level: .warning, reference: jobID.uuidString,
                    message: "Couldn’t prepare ranked context for this reel. The render can continue."), repeatAfter: 60)
            }
        }
        if let discord {
            do {
                let cards = try await discord.cardsWithPlayerProfiles(clips.map(\.playerCard))
                for (index, card) in zip(clips.indices, cards) { clips[index].playerCard = card }
            } catch is CancellationError { throw CancellationError() }
            catch {
                try? await store.appendDiagnostic(.init(area: .publishing, level: .warning, reference: jobID.uuidString,
                    message: "Couldn’t load linked player profiles. The reel can still render."), repeatAfter: 60)
            }
        }
        var result = DailyMontagePlan(request: input.request, clips: clips, presentation: input.presentation,
                                      childSummaries: input.childSummaries, contextPrepared: true, frameStyle: input.frameStyle)
        if let discord, input.request.cadence == .weekly || input.request.isCalendarWeek {
            do { result = try await discord.attachWeeklyCommentary(to: result) }
            catch is CancellationError { throw CancellationError() }
            catch {
                try? await store.appendDiagnostic(.init(area: .publishing, level: .warning, reference: jobID.uuidString,
                    message: "Couldn’t read SwiftBot commentary for this reel. The render can continue."), repeatAfter: 60)
            }
        }
        return try await store.prepareMontagePlan(result, jobID: jobID)
    }

    static func carryMatchThroughCuts(_ input: [MontageClip]) -> [MontageClip] {
        var clips = input
        var start = 0
        while start < clips.count {
            var end = start + 1
            while end < clips.count && clips[end].cameraCut == true { end += 1 }
            let references = clips[start..<end].reduce(into: Set<String>()) { $0.formUnion($1.matchReferences) }
            if references.count == 1 {
                for index in start..<end { clips[index].matchID = references.first }
            }
            start = end
        }
        // Reaction-only shots may have no HUD events of their own. Use a confirmed
        // camera from the same export and match, provided no other player appears.
        for index in clips.indices {
            let clip = clips[index]
            guard clip.cameraCut == true, clip.playerCard == nil, let media = clip.child,
                  let match = clip.matchID, clip.activity?.isEmpty == false,
                  clip.activity?.allSatisfy({ $0.kind == .reaction }) == true else { continue }
            let peers = input.filter {
                $0.child == media && $0.recordingID == clip.recordingID && $0.sourceReelID == clip.sourceReelID &&
                $0.sourceFingerprint == clip.sourceFingerprint && $0.playerCard != nil
            }
            let ids = Set(peers.compactMap { $0.playerCard?.confirmedEmbarkID?.lowercased() })
            guard ids.count == 1, peers.allSatisfy({ $0.playerCard?.confirmedEmbarkID != nil }),
                  let anchor = peers.first(where: { $0.matchReferences == [match] && $0.angleCues?.isEmpty == false }),
                  let player = anchor.playerCard, let id = player.confirmedEmbarkID else { continue }
            clips[index].playerCard = MontagePlayerCard(name: player.name, embarkID: id)
        }
        return clips
    }

    private func childPlayerCard(for clip: MontageClip, export: ChildExport, media: ChildMontageMedia,
                                 knownPlayers: [String], originalName: String?) async throws -> MontagePlayerCard? {
        let range = try ScanRange(start: clip.start, end: clip.end).validated(for: media.duration)
        let viewport = export.framed ? MontageExporter.normalizedGameplayViewport(graphicsVersion: media.graphicsVersion) : nil
        let context = try await FrameAnalyzer.cameraContext(source: export.url, within: range, player: clip.playerCard?.name,
            actionTimes: (clip.activity ?? []).map(\.time), gameplayViewport: viewport, alternatePlayer: originalName)
        let sightings = context.loadouts
        var card = clip.playerCard
        if card == nil {
            let observed = Set(sightings.map(\.player) + [context.player].compactMap { $0 })
            // Each sighting already checks two frames. A stable equipment label corroborates the active view.
            let confirmed = context.player != nil || Set(sightings.map(\.time)).count >= 2 || sightings.contains { $0.loadout.weapon != nil }
            guard confirmed, observed.count == 1, let player = observed.first else { return nil }
            let matches = knownPlayers.filter { WatchRoster.handle($0) == player }
            guard matches.count == 1, let id = matches.first, let name = id.split(separator: "#").first else { return nil }
            card = MontagePlayerCard(name: String(name), embarkID: id)
        }
        let loadouts = DetectedLoadout.distinct(sightings.map(\.loadout))
        if loadouts.count == 1, card?.loadout == nil || loadouts[0].weapon != nil { card?.loadout = loadouts[0] }
        return card
    }

    private func finish(_ checkpoint: ReelRenderCheckpoint, jobID: UUID, plan: DailyMontagePlan) async throws {
        let artifact = try await outputs.publish(checkpoint, jobID: jobID)
        if let source = try? await outputs.locate(jobID: jobID, size: artifact.fileSize).url {
            _ = await outputs.prepareMontagePoster(jobID: jobID, source: source, duration: artifact.duration,
                                                   opening: plan.request.title == nil ? 0 : DailyMontageRequest.openingSeconds)
        }
        try await store.completeMontage(MontageReport(jobID: jobID, plan: plan, artifact: artifact))
        outputs.discardRender(jobID)
        await instances?.discardStagedMedia(for: jobID)
    }
}
