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
                               rebuilding: Bool = false) async throws -> PersistentJob {
        let plan = try await plan(input, in: store, instances: instances, roster: roster)
        if input.rankedOnly && plan.clips.isEmpty {
            throw PlatformError.invalid("No finished highlights had a confirmed Ranked mode in this season.")
        }
        if plan.clips.isEmpty, let children = plan.childSummaries, children.allSatisfy({ $0.availableHighlights == 0 }) {
            let dateBasis = input.dateBasis == .recorded ? "recording dates" : "import dates"
            throw PlatformError.invalid("The parent and connected children have no finished highlights in these \(dateBasis).")
        }
        return try await store.enqueueMontage(plan, rebuilding: rebuilding)
    }

    public static func plan(_ input: DailyMontageRequest, in store: LibraryStore,
                            instances: InstanceHub? = nil, roster: [String] = []) async throws -> DailyMontagePlan {
        let (request, window) = try input.validated()
        let candidates = try await store.montageSources(in: window, dateBasis: request.dateBasis, considerOverlap: instances != nil)
        let selection = try await store.highlightSelection()
        let presentation = ReelPresentation.framed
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
        let initial = DailyMontagePlanner.plan(request: request, sources: sources, selection: selection, presentation: presentation)
        let sourceByID = Dictionary(uniqueKeysWithValues: sources.map { ($0.recording.id, $0) })
        var decorated: [MontageClip] = []
        for var clip in initial.clips {
            if let source = sourceByID[clip.recordingID] {
                let range = ScanRange(start: clip.start, end: clip.end)
                let timeline = timelines[clip.recordingID] ?? []
                let linked = try await store.recordingMatch(clip.recordingID)
                let arena = ReelArena.at(clip.caption?.timestamp ?? (clip.start + clip.end) / 2,
                    in: timeline, linked: linked, fallbackMode: source.recording.gameMode ?? source.report.identity?.mode)
                clip.arena = ReelArena(map: arena?.map ?? clip.arena?.map, mode: arena?.mode ?? clip.arena?.mode)
                clip.playerCard = InstanceHub.playerCard(source, caption: clip.caption, range: range, timeline: timeline)
                let anchors = InstanceHub.angleCues(source.report.cues, range: range, timeline: timeline)
                clip.angleCues = anchors.isEmpty ? nil : anchors
                clip.capturedAt = timeline.first?.captureStart.addingTimeInterval(clip.start)
            }
            decorated.append(clip)
        }
        let local = DailyMontagePlan(request: request, clips: decorated, presentation: presentation)
        guard let instances else { return local }
        let remote = try await instances.childClips(request: request, window: window, selection: selection,
                                                    localFingerprints: Set(local.clips.map(\.sourceFingerprint)), roster: roster)
        var angles = remote.angles
        if role == .parent, request.includeChildren != false, !remote.summaries.isEmpty {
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
                                childSummaries: remote.summaries.isEmpty ? nil : remote.summaries)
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
        if plan.contextPrepared != true {
            plan = try await preparedContext(for: plan, jobID: job.id)
        }
        var recordings: [UUID: Recording] = [:]
        var paths: [UUID: URL] = [:]
        var downloads: [String: URL] = [:]
        var thumbnails: [UUID: Data?] = [:]
        var transferBytes: Int64 = 0
        var inputs: [MontageInput] = []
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
                guard let instances else { throw PlatformError.media("This reel needs a connected child instance.") }
                if downloads[media.sha256] == nil {
                    transferBytes += media.bytes
                    guard transferBytes <= 4 * 1_024 * 1_024 * 1_024 else {
                        throw PlatformError.media("The combined reel requires more than 4 GB of downloads. Try a shorter reel.")
                    }
                    downloads[media.sha256] = try await instances.stagedMedia(for: media, reelID: clip.sourceReelID, jobID: job.id)
                }
                guard let url = downloads[media.sha256] else { throw PlatformError.media("A child highlight download is unavailable.") }
                let range = try ScanRange(start: clip.start, end: clip.end).validated(for: media.duration)
                let reframing = media.presentation == .framed && plan.presentation != .fullFrame
                inputs.append(MontageInput(source: url, range: range,
                    activity: reframing && plan.request.cueOverlays != false ? clip.activity : nil,
                    playerCard: clip.playerCard, alternateAngle: clip.alternateAngle == true, sourceFramed: media.presentation == .framed,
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
                                       comments: clip.comments))
        }

        let local = try outputs.beginRender(job.id)
        var retained = false
        defer { if !retained { outputs.discardRender(job.id) } }
        try await store.setReelProgress(job.id, phase: .rendering)
        let rendered = try await MontageExporter.render(inputs: inputs, options: plan.request,
                                                        destination: local, theme: theme,
                                                        presentation: plan.presentation ?? .framed) { fraction in
            try? await store.setReelProgress(job.id, phase: .rendering, fraction: fraction)
        }
        for recording in recordings.values { _ = try await validateSource(recording) }
        let combinesInstances = plan.clips.contains { $0.contributorID != nil }
        let checkpoint = try await outputs.retainRender(rendered, jobID: job.id,
            title: plan.request.title ?? plan.request.defaultTitle, sources: combinesInstances ? [] : Array(paths.values))
        retained = true
        try await finish(checkpoint, jobID: job.id, plan: plan)
    }

    private func preparedContext(for input: DailyMontagePlan, jobID: UUID) async throws -> DailyMontagePlan {
        guard input.presentation != .fullFrame else { return input }
        var clips = input.clips
        var attempts = 0
        for index in clips.indices {
            try Task.checkCancellation()
            guard attempts < 8 else { break }
            let clip = clips[index]
            guard clip.contributorID == nil, var card = clip.playerCard, card.loadout?.weapon == nil,
                  let caption = clip.caption, let player = caption.player,
                  let handle = WatchRoster.handle(player), WatchRoster.handle(card.name) == handle,
                  caption.perspective != .unknown else { continue }
            if let loadout = caption.loadout, loadout.weapon != nil {
                card.loadout = loadout
                clips[index].playerCard = card
                continue
            }
            attempts += 1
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
                                      childSummaries: input.childSummaries, contextPrepared: true)
        if let discord, input.request.cadence == .weekly || input.request.isCalendarWeek {
            do { result = try await discord.attachWeeklyCommentary(to: result) }
            catch is CancellationError { throw CancellationError() }
            catch {
                try? await store.appendDiagnostic(.init(area: .publishing, level: .warning, reference: jobID.uuidString,
                    message: "Couldn’t read SwiftBot commentary for this reel. The render can continue."), repeatAfter: 60)
            }
        }
        try await store.prepareMontagePlan(result, jobID: jobID)
        return result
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
