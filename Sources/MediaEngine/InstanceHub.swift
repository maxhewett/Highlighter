import ClipEngine
import CryptoKit
import Darwin
import Foundation
import SharedModels
import StorageEngine

public actor InstanceHub {
    public struct ConnectionIssue: LocalizedError, Sendable {
        public let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private struct Link: Codable, Sendable {
        let child: InstanceChild
        let key: String

        func request(_ path: String, query: [URLQueryItem] = []) throws -> URLRequest {
            var parts = URLComponents()
            parts.path = "/api/v1/instance-share/" + path
            parts.queryItems = query.isEmpty ? nil : query
            guard let url = parts.url(relativeTo: child.address)?.absoluteURL else {
                throw PlatformError.invalid("The child instance’s address is invalid.")
            }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            return request
        }
    }

    private struct Preferences: Codable {
        var role = InstanceRole.standalone
        var shareDigest: Data?
        var links: [Link] = []

        var status: InstanceStatus {
            InstanceStatus(role: role, children: links.map(\.child), hasShareKey: shareDigest != nil)
        }
    }

    private static let maximumHighlightBytes: Int64 = 1_024 * 1_024 * 1_024
    private static let shareKeyPrefix = "hl_peer_"
    private let store: LibraryStore
    private let storage: URL
    private let privateStorage: Bool
    private let fetch: ArenyzeMatches.Transport
    private let finalsLookup: ArenyzeMatches?
    private let playScope: PlayScopeMatches
    private var saved: Preferences?
    private var revision = 0
    private var publishing = 0
    private var gamesWindowStart: Date?
    private var gamesCheckedAt: Date?
    private var gamesRefreshedAt: Date?
    private var gamesRoster: [String] = []
    private var refreshingGames = false
    private var gamesWarning: String?
    private var gameRanks: [String: RankedPlayerSnapshot] = [:]

    public init(store: LibraryStore, storage: URL, webRoot: URL, finalsLookup: ArenyzeMatches? = nil,
                playScope: PlayScopeMatches = PlayScopeMatches(),
                fetch: @escaping ArenyzeMatches.Transport = { try await ArenyzeMatches.fetch($0, maximumBytes: 2 * 1024 * 1024) }) {
        self.store = store
        self.storage = storage.resolvingSymlinksInPath().standardizedFileURL
        let publicPath = webRoot.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        let storagePath = self.storage.path.lowercased()
        privateStorage = storagePath != publicPath && !storagePath.hasPrefix(publicPath == "/" ? "/" : publicPath + "/")
        self.fetch = fetch
        self.finalsLookup = finalsLookup
        self.playScope = playScope
    }

    public func status() throws -> InstanceStatus { try preferences().status }

    public func setRole(_ role: InstanceRole) throws -> InstanceStatus {
        var updated = try preferences()
        guard role != updated.role else { return updated.status }
        guard role != .child || publishing == 0 else {
            throw PlatformError.invalid("Wait for the active Discord delivery to finish before switching to Child.")
        }
        updated.role = role
        if role != .child { updated.shareDigest = nil }
        try save(updated)
        return updated.status
    }

    public func rotateShareKey() throws -> String {
        var updated = try preferences()
        guard updated.role == .child else { throw PlatformError.invalid("Switch to Child to issue a share key.") }
        let key = Self.shareKeyPrefix + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        updated.shareDigest = Data(SHA256.hash(data: Data(key.utf8)))
        try save(updated)
        return key
    }

    public func authorizeShare(key: String?) throws -> Bool {
        let settings = try preferences()
        guard settings.role == .child, let expected = settings.shareDigest, let key, Self.validKey(key) else { return false }
        let provided = SHA256.hash(data: Data(key.utf8))
        return expected.count == SHA256.Digest.byteCount && zip(expected, provided).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    public func saveChild(name: String, address: URL, key: String) throws -> InstanceStatus {
        var settings = try preferences()
        guard settings.role == .parent else { throw PlatformError.invalid("Switch to Parent to add child instances.") }
        let name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard (1...80).contains(name.utf8.count), !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw PlatformError.invalid("Give the child instance a short name.")
        }
        let address = try InstanceChild.validatedAddress(address)
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validKey(key) else { throw PlatformError.invalid("Paste the share key generated on the child instance.") }
        let id = Self.addressID(address)
        let link = Link(child: InstanceChild(id: id, name: name, address: address), key: key)
        if let index = settings.links.firstIndex(where: { $0.child.id == id }) {
            settings.links[index] = link
        } else {
            guard settings.links.count < 8 else { throw PlatformError.invalid("A parent can connect to up to eight child instances.") }
            settings.links.append(link)
        }
        try save(settings)
        return settings.status
    }

    public func removeChild(_ id: UUID) throws -> InstanceStatus {
        var settings = try preferences()
        settings.links.removeAll { $0.child.id == id }
        try save(settings)
        return settings.status
    }

    public func checkChild(_ id: UUID) async throws {
        guard let link = try preferences().links.first(where: { $0.child.id == id }) else {
            throw PlatformError.missing("The child instance is unavailable.")
        }
        _ = try await readSession(from: link, window: DateInterval(start: .now, duration: 1), dateBasis: .recorded)
    }

    public func childLibraries() async throws -> [ChildRecordingPage] {
        try await readChildren { link in
            do { return try await self.childLibrary(link, before: nil) }
            catch { return ChildRecordingPage(child: link.child, detail: error.localizedDescription) }
        }
    }

    public func childTroubleshooting() async throws -> [ChildTroubleshooting] {
        try await readChildren { link in
            do {
                let data = try await self.requestLibrary(link, path: "troubleshooting")
                let status = try JSONCoding.decoder().decode(InstanceTroubleshooting.self, from: data)
                return ChildTroubleshooting(child: link.child, status: status)
            } catch {
                let detail = (error as? ConnectionIssue)?.localizedDescription ?? "The child returned an unreadable report."
                return ChildTroubleshooting(child: link.child, detail: detail)
            }
        }
    }

    private func readChildren<Value: Sendable>(_ read: @escaping @Sendable (Link) async -> Value) async throws -> [Value] {
        let settings = try preferences()
        guard settings.role == .parent else { return [] }
        let currentRevision = revision
        let pages = await withTaskGroup(of: (Int, Value).self) { group in
            for (index, link) in settings.links.enumerated() {
                group.addTask { (index, await read(link)) }
            }
            var results: [(Int, Value)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
        try Task.checkCancellation()
        guard currentRevision == revision else { throw ConnectionIssue("Instance settings changed. Refresh the library.") }
        return pages
    }

    public func childLibrary(_ id: UUID, before: UUID?) async throws -> ChildRecordingPage {
        try await childLibrary(childLink(id), before: before)
    }

    private func childLibrary(_ link: Link, before: UUID?) async throws -> ChildRecordingPage {
        let query = before.map { [URLQueryItem(name: "before", value: $0.uuidString)] } ?? []
        let data = try await requestLibrary(link, path: "recordings", query: query)
        do {
            let page = try JSONCoding.decoder().decode(SharedRecordingPage.self, from: data)
            return ChildRecordingPage(child: link.child, page: page)
        } catch {
            throw ConnectionIssue("\(link.child.name) returned an unreadable recording list.")
        }
    }

    public func gameLibrary(in window: DateInterval, roster: [String], includeChildren: Bool) async throws -> GameLibrary {
        async let local = sharedGames(in: window, roster: roster)
        var children: [(InstanceChild, SharedGameLibrary)] = []
        var warnings: [String] = []
        if includeChildren, try preferences().role == .parent {
            let responses = try await readChildren { link -> (InstanceChild, SharedGameLibrary?, String?) in
                do {
                    let data = try await self.requestLibrary(link, path: "games", query: [
                        .init(name: "before", value: String(window.end.timeIntervalSince1970)),
                    ])
                    return (link.child, try JSONCoding.decoder().decode(SharedGameLibrary.self, from: data), nil)
                } catch {
                    if let page = try? await self.childLibrary(link, before: nil).page {
                        let samples = page.recordings.compactMap(GameRecordingSample.init(shared:))
                        return (link.child, SharedGameLibrary(matches: [], recordings: samples),
                            "\(link.child.name) can share recording times. Verified match alignment needs the newer app.")
                    }
                    return (link.child, nil, "Match history on \(link.child.name) is unavailable. Check the connection and app version.")
                }
            }
            for (child, library, detail) in responses {
                if let library { children.append((child, library)) }
                if let detail { warnings.append(detail) }
            }
        }
        return try await GameLibrary.assemble(local: local, children: children, warnings: warnings)
    }

    public func sharedGames(in window: DateInterval, roster: [String]) async throws -> SharedGameLibrary {
        let recordings = try await store.gameRecordings(in: window)
        let available = (try? await finalsLookup?.settings().lookupAvailable) == true
        if available, let finalsLookup { await refreshGames(in: window, roster: roster, recordings: recordings, using: finalsLookup) }
        let matches = try await store.finalsHistory(in: window)
        var samples: [GameRecordingSample] = []
        for recording in recordings.prefix(96) {
            let cues = try await store.recordingMatchCues(recording)
            let linked = try await store.recordingMatch(recording.id)
            let names = observedPlayers(cues)
            let spans = await alignedTimeline(recording: recording, cues: cues, matches: matches, linked: linked)
            let configured = WatchRoster.handle(recording.player).map { names.isEmpty || names.contains($0) } == true
                ? [recording.player] : []
            samples.append(GameRecordingSample(recording: recording, playerNames: configured + names.sorted(),
                perspectives: spans, confirmedMatchID: linked?.providerMatchID, ranks: recording.rankedPlayers ?? []))
        }
        return SharedGameLibrary(matches: Array(matches.prefix(192)), recordings: samples,
            refreshedAt: gamesRefreshedAt, lookupAvailable: available, warning: gamesWarning,
            ranks: Array(gameRanks.values))
    }

    private func refreshGames(in window: DateInterval, roster: [String], recordings: [Recording],
                              using provider: ArenyzeMatches) async {
        let start = Date(timeIntervalSince1970: floor(window.start.timeIntervalSince1970 / 86_400) * 86_400)
        guard !refreshingGames, gamesWindowStart != start || gamesRoster != roster ||
            Date.now.timeIntervalSince(gamesCheckedAt ?? .distantPast) > 300 else { return }
        refreshingGames = true
        defer { refreshingGames = false }
        let account = try? await provider.accountUsername()
        let players = WatchRoster.lookupIDs(roster + [account].compactMap { $0 } + recordings.map(\.player))
        var refreshed = false
        gamesWarning = nil
        for player in players.prefix(12) {
            do {
                let matches = try await provider.recent(for: player, since: window.start)
                try await store.saveFinalsHistory(matches)
                refreshed = true
                if let profile = try? await provider.ranked(for: player), let score = profile.score {
                    var snapshot = RankedPlayerSnapshot(hudName: WatchRoster.handle(player) ?? player,
                        embarkID: player, score: score, league: profile.league, source: .finalsID)
                    snapshot.capturedAt = profile.capturedAt
                    gameRanks[player.lowercased()] = try? snapshot.validated()
                } else {
                    gameRanks[player.lowercased()] = nil
                }
            } catch {
                gamesWarning = "Some finals.id match history could not be refreshed. Saved games are still available."
                try? await store.appendDiagnostic(.init(area: .instances, level: .warning,
                    message: "Couldn’t refresh finals.id match history."), repeatAfter: 300)
            }
        }
        gamesWindowStart = start
        gamesCheckedAt = .now
        gamesRoster = roster
        gamesRefreshedAt = refreshed ? .now : gamesRefreshedAt
    }

    private func observedPlayers(_ cues: [HUDCue]) -> Set<String> {
        Set(cues.filter {
            $0.perspective == .firstPerson && $0.suitableForReel && ($0.kind == .elimination || $0.kind == .assist)
        }.compactMap { $0.player.flatMap(WatchRoster.handle) })
    }

    public func scanChildFolders(_ id: UUID) async throws {
        _ = try await requestLibrary(childLink(id), path: "scan", post: true)
    }

    public func childTask(_ id: UUID, command: InstanceTaskCommand) async throws -> InstanceTaskResult {
        let data = try await requestLibrary(childLink(id), path: "task", post: true,
            body: JSONCoding.encoder().encode(command))
        return try JSONCoding.decoder().decode(InstanceTaskResult.self, from: data)
    }

    static let peopleScope = "parent"

    /// Sends Discord members to children that recognize voices and do not have this list yet. Returns whether any child
    /// wants them. Children on an older version do not answer, which is not a problem worth reporting.
    func sharePeople(_ people: VoicePeople?) async -> Bool {
        let wanted = try? await readChildren { link -> Bool in
            guard let data = try? await self.fetch(link.request("library/people")).0,
                  let child = try? JSONCoding.decoder().decode(VoicePeopleRequest.self, from: data), child.wanted else { return false }
            if let people, people.checkedAt != child.checkedAt, var request = try? link.request("library/people"),
               let body = try? JSONCoding.encoder().encode(people) {
                request.httpMethod = "POST"
                request.httpBody = body
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                _ = try? await self.fetch(request)
            }
            return true
        }
        return wanted?.contains(true) == true
    }

    /// The child's side of `sharePeople`.
    public func peopleRequest() async throws -> VoicePeopleRequest {
        try await .init(wanted: store.voiceSettings().enabled, checkedAt: store.voicePeople(scope: Self.peopleScope)?.checkedAt)
    }

    public func acceptPeople(_ people: VoicePeople) async throws {
        guard try await store.voiceSettings().enabled else { throw PlatformError.invalid("Voice recognition is off on this instance.") }
        try await store.saveVoicePeople(VoicePeople(checkedAt: people.checkedAt, cleaning: people.members), scope: Self.peopleScope)
    }

    public func childRecordingThumbnail(_ id: UUID, recordingID: UUID) async throws -> Data {
        let data = try await requestLibrary(childLink(id), path: "recordings/\(recordingID.uuidString)/thumbnail")
        guard data.starts(with: [0xff, 0xd8, 0xff]) else { throw ConnectionIssue("The child returned an invalid recording thumbnail.") }
        return data
    }

    public func childRecordingDetail(_ id: UUID, recordingID: UUID) async throws -> SharedRecordingDetail {
        let data = try await requestLibrary(childLink(id), path: "recordings/\(recordingID.uuidString)")
        return try JSONCoding.decoder().decode(SharedRecordingDetail.self, from: data)
    }

    public func manageChildJob(_ id: UUID, recordingID: UUID, jobID: UUID, action: SharedJobAction) async throws {
        _ = try await requestLibrary(childLink(id),
            path: "recordings/\(recordingID.uuidString)/jobs/\(jobID.uuidString)/\(action.rawValue)", post: true)
    }

    public func childPlaybackRequest(_ id: UUID, recordingID: UUID, highlightID: UUID?,
                                     fingerprint: String? = nil) throws -> URLRequest {
        let link = try childLink(id)
        let media = highlightID.map { "highlights/\($0.uuidString)" } ?? "video"
        let revision = fingerprint.map { [URLQueryItem(name: "fingerprint", value: $0)] } ?? []
        return try link.request("library/recordings/\(recordingID.uuidString)/\(media)", query: revision)
    }

    public func recheckChildRecording(_ id: UUID, recordingID: UUID) async throws -> RecordingRecheckResult {
        let data = try await requestLibrary(childLink(id), path: "recordings/\(recordingID.uuidString)/recheck", post: true)
        return try JSONCoding.decoder().decode(RecordingRecheckResult.self, from: data)
    }

    public func recheckChildDay(_ id: UUID, day: RecordingRecheckDay) async throws -> RecordingRecheckResult {
        _ = try day.window()
        let data = try await requestLibrary(childLink(id), path: "recheck-day", post: true, body: JSONCoding.encoder().encode(day))
        return try JSONCoding.decoder().decode(RecordingRecheckResult.self, from: data)
    }

    private func childLink(_ id: UUID) throws -> Link {
        let settings = try preferences()
        guard settings.role == .parent, let link = settings.links.first(where: { $0.child.id == id }) else {
            throw PlatformError.missing("The child instance is unavailable.")
        }
        return link
    }

    private func requestLibrary(_ link: Link, path: String, query: [URLQueryItem] = [], post: Bool = false,
                                body: Data? = nil) async throws -> Data {
        var request = try link.request("library/" + path, query: query)
        if post { request.httpMethod = "POST" }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let currentRevision = revision
        do {
            let (data, response) = try await fetch(request)
            guard currentRevision == revision else { throw ConnectionIssue("Instance settings changed. Refresh and try again.") }
            switch response.statusCode {
            case 200, 202, 204: return data
            case 401: throw ConnectionIssue("\(link.child.name) refused its share key. Check the saved key.")
            case 403: throw ConnectionIssue("\(link.child.name) refused the library request. Check its address and network access.")
            case 404: throw ConnectionIssue("The recording or library controls are unavailable on \(link.child.name). Check its app version.")
            case 409: throw ConnectionIssue("The recording or job changed on \(link.child.name). Refresh its status and try again.")
            default: throw ConnectionIssue("\(link.child.name) returned HTTP \(response.statusCode) for the library request.")
            }
        } catch {
            try Task.checkCancellation()
            let issue = error as? ConnectionIssue ?? ConnectionIssue("Couldn’t access the library on \(link.child.name).")
            let cause = error as NSError
            let detail = error is ConnectionIssue ? issue.localizedDescription : "\(issue.localizedDescription) (\(cause.domain) \(cause.code))"
            try? await store.appendDiagnostic(.init(area: .instances, level: .error, reference: link.child.id.uuidString,
                                                   message: detail), repeatAfter: 300)
            throw issue
        }
    }

    public func withDiscordDelivery(_ deliver: @Sendable () async throws -> Void) async throws {
        guard try preferences().role != .child else { return }
        publishing += 1
        defer { publishing -= 1 }
        try await deliver()
    }

    public func shareSession(window: DateInterval, dateBasis: MontageDateBasis,
                             includeAngles: Bool = false) async throws -> SharedHighlightSession {
        if try await store.sessionProcessingPending(in: window, dateBasis: dateBasis) {
            return SharedHighlightSession(pending: true, highlights: [])
        }
        let sources = try await store.montageSources(in: window, dateBasis: dateBasis, publishedOnly: true, considerOverlap: true)
        var timelines: [UUID: [RecordingMatchSpan]] = [:]
        var highlights: [SharedHighlight] = []
        for source in sources.prefix(64) {
            guard let export = try await store.publishedClip(source.report.jobID) else { continue }
            let timeline = (try? await matchTimeline(recording: source.recording, cues: source.report.cues)) ?? []
            timelines[source.report.jobID] = timeline
            guard let range = Self.sessionRange(source, window: window, dateBasis: dateBasis, timeline: timeline),
                  let highlight = Self.sharedHighlight(source, export: export, timeline: timeline, sessionRange: range) else { continue }
            highlights.append(highlight)
        }
        var angles: [SharedRecordingAngles] = []
        if includeAngles {
            for source in try await store.montageAngleSources(in: window, dateBasis: dateBasis) {
                if let recording = try await recordingAngles(source, timeline: timelines[source.report.jobID]) {
                    angles.append(recording)
                }
            }
        }
        return SharedHighlightSession(pending: false, highlights: highlights, recordingAngles: includeAngles ? angles : nil)
    }

    func recordingAngles(_ source: MontageSource, timeline: [RecordingMatchSpan]? = nil) async throws -> SharedRecordingAngles? {
        guard let duration = source.recording.metadata?.duration,
              let range = try? source.report.range.validated(for: duration) else { return nil }
        let spans: [RecordingMatchSpan]
        if let timeline { spans = timeline }
        else { spans = (try? await matchTimeline(recording: source.recording, cues: source.report.cues)) ?? [] }
        try Task.checkCancellation()
        let anchors = Self.angleCues(source.report.cues, range: range, timeline: spans, limit: 48)
        let observations = source.report.cues.compactMap { cue -> RecordingAngleObservation? in
            guard cue.firstSeen >= range.start && cue.firstSeen < range.end else { return nil }
            return RecordingAngleObservation(cue: cue)
        }
        let sampleStep = max(1, (observations.count + 95) / 96)
        let sampled = observations.enumerated().compactMap { $0.offset % sampleStep == 0 ? $0.element : nil }
        guard let start = anchors.first?.time ?? sampled.first?.time,
              let card = Self.playerCard(source, caption: nil, range: .init(start: start, end: start + 0.01),
                                         timeline: spans, includeMatchOutcome: false) else { return nil }
        return SharedRecordingAngles(recordingID: source.recording.id, recordingFingerprint: source.recording.fingerprint,
            analysisID: source.report.jobID, title: String(source.recording.displayTitle.prefix(160)), range: range,
            duration: duration, playerCard: card, cues: anchors, captureClock: RecordingMatchClock(recording: source.recording),
            observations: anchors.isEmpty ? sampled : nil)
    }

    static func sessionRange(_ source: MontageSource, window: DateInterval, dateBasis: MontageDateBasis,
                             timeline: [RecordingMatchSpan]) -> ScanRange? {
        guard dateBasis == .recorded else { return source.report.range }
        guard let origin = timeline.first?.captureStart else {
            return source.recording.recordedAt >= window.start && source.recording.recordedAt < window.end ? source.report.range : nil
        }
        let start = max(source.report.range.start, window.start.timeIntervalSince(origin))
        let end = min(source.report.range.end, window.end.timeIntervalSince(origin))
        return end > start ? ScanRange(start: start, end: end) : nil
    }

    private static func sharedHighlight(_ source: MontageSource, export: PublishedClip,
                                        timeline: [RecordingMatchSpan], sessionRange: ScanRange) -> SharedHighlight? {
        guard let artifact = source.report.artifact, artifact.fileSize == export.artifact.fileSize,
              (1...maximumHighlightBytes).contains(artifact.fileSize), artifact.duration.isFinite,
              artifact.duration > 0, validDigest(export.fingerprint) else { return nil }
        let cues = Dictionary(source.report.cues.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var offset = 0.0
        var plays: [SharedHighlightPlay] = []
        // Only continuous original ranges can become one play in an already-rendered export.
        let segments: [ReelSegment]
        if source.report.editorVersion == 9 {
            let deaths = source.report.cues.filter { $0.kind == .death && $0.samples >= 2 }.map(\.firstSeen)
            segments = FinalsPlayPlanner.joinedReactions(source.report.segments, deaths: deaths, dialogue: [], exported: true)
        } else {
            segments = source.report.segments
        }
        for segment in segments {
            let seconds = segment.streak?.elapsed(at: segment.end, from: segment.start) ?? segment.duration
            guard seconds.isFinite, seconds > 0 else { return nil }
            defer { offset += seconds }
            let range = ScanRange(start: max(segment.start, sessionRange.start), end: min(segment.end, sessionRange.end))
            guard range.duration >= 1 else { continue }
            func displayTime(_ sourceTime: Double) -> Double {
                offset + (segment.streak?.elapsed(at: sourceTime, from: segment.start) ?? sourceTime - segment.start)
            }
            let start = displayTime(range.start)
            let end = min(displayTime(range.end), artifact.duration)
            let evidence = segment.cues.compactMap { cues[$0] }.filter(\.suitableForReel)
            let markers = (segment.activity ?? evidence.map(ReelActivityCue.init)).compactMap { event -> ReelActivityCue? in
                guard event.time >= range.start, event.time < range.end else { return nil }
                let time = displayTime(event.time)
                return time < end ? ReelActivityCue(time: time, kind: event.kind, waveform: event.waveform) : nil
            }
            let players = Set((evidence.compactMap(\.player) + [segment.caption?.player].compactMap { $0 }).compactMap(WatchRoster.handle))
            if end - start >= 1, !markers.isEmpty {
                let card = playerCard(source, caption: segment.caption, range: range, timeline: timeline)
                // An exported fast-forward breaks the one-to-one mapping from its play time to the recording clock.
                let continuous = segment.streak?.fastForwards.contains { $0.start < range.end && $0.end > range.start } != true
                let angles = continuous ? angleCues(source.report.cues, range: range, timeline: timeline,
                                                    mapTime: displayTime).filter { $0.time < end } : []
                let pending = continuous ? source.report.cues.lazy.filter {
                    $0.firstSeen >= range.start && $0.firstSeen < range.end
                }.compactMap { RecordingAngleObservation(cue: $0, displayTime: displayTime($0.firstSeen)) }.prefix(16).map { $0 } : []
                let arena = ReelArena.at(segment.caption?.timestamp ?? (range.start + range.end) / 2, in: timeline,
                                         fallbackMode: source.recording.gameMode)
                plays.append(SharedHighlightPlay(start: start, end: end, players: players.sorted(), activity: Array(markers.prefix(60)),
                    playerCard: card, angleCues: angles.isEmpty ? nil : angles,
                    angleObservations: pending.isEmpty ? nil : pending,
                    capturedAt: timeline.first?.captureStart.addingTimeInterval(range.start),
                    arena: ReelArena(map: arena?.map ?? segment.arena?.map, mode: arena?.mode ?? segment.arena?.mode)))
            }
        }
        guard !plays.isEmpty, abs(offset - artifact.duration) < 0.5 else { return nil }
        return SharedHighlight(recordingID: source.recording.id, recordingFingerprint: source.recording.fingerprint,
                               reelID: source.report.jobID, recordedAt: source.recording.recordedAt,
                               title: String(source.recording.displayTitle.prefix(160)), duration: artifact.duration,
                               bytes: artifact.fileSize, sha256: export.fingerprint, plays: Array(plays.prefix(24)),
                               presentation: source.report.presentation, graphicsVersion: source.report.graphicsVersion)
    }

    public func matchTimeline(recording: Recording, cues: [HUDCue], player: String? = nil) async throws -> [RecordingMatchSpan] {
        let observed = observedPlayers(cues)
        guard !observed.isEmpty else { return [] }
        let linked = try await store.recordingMatch(recording.id)
        let readyLink = linked?.source == .finalsID ? linked : nil
        func matchesHUD(_ id: String) -> Bool { WatchRoster.handle(id).map(observed.contains) == true }
        var identity = WatchRoster.lookupIDs([player ?? "", readyLink?.embarkID ?? "", recording.player]).first(where: matchesHUD)
        let clock = RecordingMatchClock(recording: recording)
        guard clock.duration > 0, clock.duration.isFinite else { return [] }
        let window = DateInterval(start: clock.timestamp.addingTimeInterval(-clock.duration), duration: clock.duration * 2)
        var candidates = try await store.finalsHistory(in: window).filter { matchesHUD($0.embarkID) }
        if let readyLink { candidates.insert(readyLink, at: 0) }
        if let finalsLookup, (try? await finalsLookup.settings().lookupAvailable) == true {
            if identity == nil, let account = try? await finalsLookup.accountUsername(), matchesHUD(account) { identity = account }
            if let identity, let fetched = try? await finalsLookup.recent(for: identity, covering: clock) {
                try await store.saveFinalsHistory(fetched)
                candidates = fetched + candidates
            }
        }
        var seen = Set<String>()
        candidates = candidates.filter {
            guard let id = $0.providerMatchID else { return false }
            return seen.insert($0.embarkID.lowercased() + "/" + id).inserted
        }
        let timeline = await alignedTimeline(recording: recording, cues: cues, matches: candidates, linked: linked, player: identity)
        return await withRankOutcomes(timeline, history: candidates)
    }

    private func alignedTimeline(recording: Recording, cues: [HUDCue], matches: [MatchSnapshot],
                                 linked: MatchSnapshot?, player: String? = nil) async -> [RecordingMatchSpan] {
        let clock = RecordingMatchClock(recording: recording)
        let activity = RecordingMatchTimeline.observations(in: cues)
        let inferred = RecordingMatchTimeline.infer(clock: clock, matches: matches, activity: activity,
                                                     confirmedMatchID: linked?.providerMatchID)
        guard !activity.isEmpty, linked == nil, let settings = try? await store.playScopeSettings(),
              settings.automatic == true, let url = settings.dashboardURL else { return inferred }
        let identity = player ?? WatchRoster.lookupIDs([recording.player]).first
        let aligned: [RecordingMatchSpan]
        do {
            aligned = try await playScope.alignedRounds(dashboard: url, recording: clock, player: identity, activity: activity)
        } catch {
            if !Task.isCancelled {
                try? await store.appendDiagnostic(.init(area: .processing, level: .warning, reference: recording.id.uuidString,
                    message: "PlayScope round lookup failed. Check the dashboard connection in Integrations."), repeatAfter: 300)
            }
            return inferred
        }
        guard !aligned.isEmpty, (try? await store.playScopeSettings()) == settings else { return inferred }
        if inferred.isEmpty { return aligned }
        // Keep the full match and its stats when both sources agree. A conflicting
        // capture edge or player cannot override existing match evidence.
        return inferred.map { span in
            guard let other = aligned.first(where: {
                $0.id == span.id && $0.embarkID.caseInsensitiveCompare(span.embarkID) == .orderedSame &&
                    $0.captureStart == span.captureStart
            }) else { return span }
            var merged = span
            merged.playScopePC = other.playScopePC
            if span.rounds.isEmpty {
                merged = RecordingMatchSpan(id: span.id, mode: span.mode ?? other.mode, embarkID: span.embarkID,
                    captureStart: span.captureStart, range: span.range, rounds: other.rounds, map: span.map)
                merged.playScopePC = other.playScopePC
            }
            return merged
        }
    }

    private func withRankOutcomes(_ timeline: [RecordingMatchSpan], history: [MatchSnapshot]) async -> [RecordingMatchSpan] {
        guard let finalsLookup, timeline.contains(where: { ReelArena.isRankedMode($0.mode) }),
              (try? await store.finalsContextSettings().automatic) == true else { return timeline }
        var decorated = timeline
        var profiles: [String: RankedPlayerLookup] = [:]
        var checked: Set<String> = []
        var bracketLookups = 0
        for index in decorated.indices {
            if Task.isCancelled { break }
            let span = decorated[index]
            guard ReelArena.isRankedMode(span.mode) else { continue }
            let player = span.embarkID.lowercased()
            if checked.insert(player).inserted, let profile = try? await finalsLookup.ranked(for: span.embarkID),
               profile.embarkID.lowercased() == player, profile.scoreHidden == false {
                profiles[player] = profile
            }
            guard let profile = profiles[player] else { continue }
            decorated[index].rankedProfile = profile.snapshot()
            guard let match = history.first(where: { match in
                match.source == .finalsID && match.isRanked && match.providerMatchID == span.id && match.embarkID.lowercased() == player
            }) else { continue }
            decorated[index].rankedScoreDelta = match.rankedScoreDelta
            if bracketLookups < 6, match.rankBracketAvailable == true {
                bracketLookups += 1
                if let bracket = try? await finalsLookup.bracket(for: match), let score = bracket.startScore(for: span.embarkID) {
                    decorated[index].matchRank = ReelMatchRank(embarkID: span.embarkID, scoreAtStart: score,
                        delta: match.rankedScoreDelta, leagueAtStart: bracket.startLeague(for: span.embarkID), matchID: span.id)
                }
            }
        }
        return decorated
    }

    func cardsWithRankContext(_ clips: [MontageClip], window: DateInterval) async throws -> [MontagePlayerCard?] {
        var cards = clips.map(\.playerCard)
        guard try await store.finalsContextSettings().automatic else { return cards }
        let ids = WatchRoster.lookupIDs(cards.compactMap { $0?.confirmedEmbarkID })
        guard !ids.isEmpty else { return cards }
        var history = try await store.finalsHistory(in: window)
        var visiblePlayers: Set<String> = []
        for id in ids.prefix(16) {
            try Task.checkCancellation()
            let player = id.lowercased()
            let indices = cards.indices.filter { cards[$0]?.confirmedEmbarkID?.lowercased() == player }
            let ranked = indices.filter { index in
                let clip = clips[index]
                let verified = clip.matchReferences.count == 1 && history.contains {
                    $0.isRanked && $0.providerMatchID == clip.matchReferences.first
                }
                return (clip.arena?.isRanked == true || verified || cards[index]?.matchRank != nil) &&
                    (cards[index]?.matchRank?.scoreAtStart == nil || cards[index]?.matchRank?.leagueAtStart == nil ||
                     cards[index]?.matchRank?.delta == nil || cards[index]?.matchRank?.matchID == nil)
            }
            let needsProfile = indices.contains { cards[$0]?.rank == nil }
            guard needsProfile || !ranked.isEmpty else { continue }
            let profile = try? await finalsLookup?.ranked(for: id)
            let confirmed = profile?.embarkID.lowercased() == player ? profile : nil
            if confirmed?.scoreHidden == true {
                for index in indices {
                    if cards[index]?.rank?.source == .finalsID { cards[index]?.rank = nil }
                    cards[index]?.matchRank = nil
                }
                continue
            }
            // A dated snapshot can identify rank in any play by the same player. A match result cannot.
            let shared = indices.compactMap { cards[$0]?.rank }.filter { snapshot in
                snapshot.embarkID.lowercased() == player && snapshot.capturedAt != nil
            }.max { ($0.capturedAt ?? .distantPast) < ($1.capturedAt ?? .distantPast) }
            let snapshot = confirmed?.snapshot() ?? shared
            for index in indices where cards[index]?.rank == nil { cards[index]?.rank = snapshot }
            guard let finalsLookup, confirmed?.scoreHidden == false, !ranked.isEmpty else { continue }
            visiblePlayers.insert(player)

            var matches = history.filter { $0.embarkID.lowercased() == player }
            let unresolved = ranked.filter { Self.rankMatch(for: clips[$0], in: matches) == nil }
            let earliest = unresolved.compactMap { clips[$0].capturedAt ?? clips[$0].angleCues?.first?.captureTime }.min()
            if let earliest, let recent = try? await finalsLookup.recent(for: id, since: earliest) {
                try await store.saveFinalsHistory(recent)
                matches = recent + matches.filter { saved in !recent.contains { $0.providerMatchID == saved.providerMatchID } }
                history = history.filter { $0.embarkID.lowercased() != player } + matches
            }
            var brackets: [String: FinalsRankedBracket] = [:]
            var details: [String: MatchSnapshot] = [:]
            var checkedBrackets: Set<String> = []
            var checkedDetails: Set<String> = []
            for index in ranked {
                try Task.checkCancellation()
                let old = cards[index]?.matchRank
                let saved = Self.rankMatch(for: clips[index], in: matches)
                let anchors = clips[index].matchReferences
                guard let matchID = saved?.providerMatchID ?? (anchors.count == 1 ? anchors.first : nil) else { continue }
                let needsResult = old?.delta == nil && saved?.rankedScoreDelta == nil
                let needsBracket = old?.leagueAtStart == nil && saved?.rankBracketAvailable != true
                if (saved == nil || needsResult || needsBracket), checkedDetails.count < 12, checkedDetails.insert(matchID).inserted,
                   let detail = try? await finalsLookup.finalsMatch(for: id, id: matchID), detail.isRanked {
                    details[matchID] = detail
                }
                guard let match = details[matchID] ?? saved else { continue }
                if old?.leagueAtStart == nil, checkedBrackets.insert(matchID).inserted {
                    brackets[matchID] = try? await finalsLookup.bracket(for: match)
                }
                let bracket = brackets[matchID]
                let bracketScore = bracket?.startScore(for: id)
                let score = bracketScore ?? old?.scoreAtStart
                let change = match.rankedScoreDelta ?? saved?.rankedScoreDelta ?? old?.delta
                let providerLeague = bracketScore == score ? bracket?.startLeague(for: id) : nil
                let league = providerLeague ?? (old?.scoreAtStart == score ? old?.leagueAtStart : nil) ?? FinalsRankCrest(league: nil, score: score)?.label
                if score != nil || change != nil {
                    cards[index]?.matchRank = ReelMatchRank(embarkID: id, scoreAtStart: score, delta: change, leagueAtStart: league, matchID: matchID)
                }
            }
        }
        if let finalsLookup {
            // A visible bracket belonging to another tracked player may establish a
            // teammate's starting score. Its result is still specific to its owner.
            var brackets: [String: FinalsRankedBracket] = [:]
            var checked: Set<String> = []
            for index in clips.indices {
                try Task.checkCancellation()
                guard let card = cards[index], clips[index].arena?.isRanked == true || card.matchRank != nil || !clips[index].matchReferences.isEmpty,
                      let id = card.confirmedEmbarkID, visiblePlayers.contains(id.lowercased()),
                      card.matchRank?.scoreAtStart == nil else { continue }
                let candidates = Self.sharedRankMatches(for: clips[index], player: id, history: history)
                let needed = Set(candidates.compactMap { match in
                    match.providerMatchID.map { match.embarkID.lowercased() + "/" + $0 }
                }).subtracting(checked)
                guard candidates.count <= 12, checked.count + needed.count <= 16 else { continue }
                var starting: [String: ReelMatchRank] = [:]
                for match in candidates {
                    guard let matchID = match.providerMatchID else { continue }
                    let key = match.embarkID.lowercased() + "/" + matchID
                    if checked.insert(key).inserted {
                        brackets[key] = try? await finalsLookup.bracket(for: match)
                    }
                    guard let bracket = brackets[key], let score = bracket.startScore(for: id) else { continue }
                    starting[matchID] = ReelMatchRank(embarkID: id, scoreAtStart: score, delta: card.matchRank?.delta,
                        leagueAtStart: bracket.startLeague(for: id) ?? FinalsRankCrest(league: nil, score: score)?.label, matchID: matchID)
                }
                if starting.count == 1 { cards[index]?.matchRank = starting.values.first }
            }
        }
        return cards
    }

    private static func rankCaptureTime(for clip: MontageClip) -> Date? {
        clip.capturedAt.map { start in
            start.addingTimeInterval(clip.caption.map { max(0, $0.timestamp - clip.start) } ?? 0)
        }
    }

    private static func rankMatchCandidates(for clip: MontageClip, in matches: [MatchSnapshot]) -> [MatchSnapshot] {
        let anchors = clip.matchReferences
        guard anchors.count <= 1 else { return [] }
        let time = rankCaptureTime(for: clip)
        return matches.filter { match in
            guard match.source == .finalsID else { return false }
            if let id = anchors.first { return match.providerMatchID == id }
            guard let time, let start = match.startedAt, let end = match.endedAt else { return false }
            return start <= time && time < end
        }
    }

    private static func rankMatch(for clip: MontageClip, in matches: [MatchSnapshot]) -> MatchSnapshot? {
        let confirmed = rankMatchCandidates(for: clip, in: matches)
        guard confirmed.count == 1, let match = confirmed.first, match.isRanked else { return nil }
        return match
    }

    private static func sharedRankMatches(for clip: MontageClip, player: String, history: [MatchSnapshot]) -> [MatchSnapshot] {
        rankMatchCandidates(for: clip, in: history).filter { match in
            guard match.isRanked, match.rankBracketAvailable == true,
                  match.embarkID.caseInsensitiveCompare(player) != .orderedSame else { return false }
            if !clip.matchReferences.isEmpty { return true }
            guard let map = clip.arena?.map, let time = rankCaptureTime(for: clip) else { return false }
            let activeMaps = Set((match.rounds ?? []).filter {
                $0.startedAt <= time && time < $0.endedAt
            }.compactMap(\.map))
            let verifiedMap = activeMaps.count == 1 ? activeMaps.first : (activeMaps.isEmpty ? match.map : nil)
            return verifiedMap?.caseInsensitiveCompare(map) == .orderedSame
        }
    }
    static func playerCard(_ source: MontageSource, caption: ReelCaption?, range: ScanRange,
                           timeline: [RecordingMatchSpan], includeMatchOutcome: Bool = true) -> MontagePlayerCard? {
        let visible = source.report.cues.first {
            $0.firstSeen >= range.start && $0.firstSeen < range.end && $0.player != nil &&
                $0.suitableForReel && $0.perspective == .firstPerson
        }
        let name = caption?.player ?? visible?.player
        guard let name, let handle = WatchRoster.handle(name) else { return nil }
        let rank = caption?.rankedPlayer ?? source.recording.rankedPlayers?.first {
            WatchRoster.handle($0.hudName) == handle
        }
        let matchRank = caption?.matchRank.flatMap { WatchRoster.handle($0.embarkID) == handle ? $0 : nil }
        let ids = [rank?.embarkID, matchRank?.embarkID, source.recording.player] + timeline.map { Optional($0.embarkID) }
        let id = WatchRoster.lookupIDs(ids.compactMap { $0 }).first { WatchRoster.handle($0) == handle }
        let card = MontagePlayerCard(name: name, embarkID: id, rank: rank, matchRank: matchRank, loadout: caption?.loadout)
        let timestamp = caption?.timestamp ?? visible?.firstSeen ?? range.start
        return includeMatchOutcome ? card.withMatchOutcome(at: timestamp, in: timeline) : card
    }

    static func angleCues(_ cues: [HUDCue], range: ScanRange, timeline: [RecordingMatchSpan], limit: Int = 8,
                          mapTime: (Double) -> Double = { $0 }) -> [MontageAngleCue] {
        guard !timeline.isEmpty else { return [] }
        let evidence = cues.compactMap { cue -> MontageAngleCue? in
            guard cue.firstSeen >= range.start, cue.firstSeen < range.end else { return nil }
            return RecordingAngleObservation(cue: cue)?.angle(in: timeline, displayTime: mapTime(cue.firstSeen))
        }
        return Array(evidence.prefix(limit))
    }

    public func childClips(request: DailyMontageRequest, window: DateInterval, selection: HighlightSelection,
                           localFingerprints: Set<String>, roster: [String] = []) async throws
        -> (clips: [(clip: MontageClip, date: Date)], angles: [MontageClip], summaries: [MontageChildSummary]) {
        let settings = try preferences()
        guard settings.role == .parent, request.includeChildren != false else { return ([], [], []) }
        let currentRevision = revision
        var fingerprints = localFingerprints
        var clips: [(MontageClip, Date)] = []
        var angles: [MontageClip] = []
        var summaries: [MontageChildSummary] = []
        let players = Set(request.players ?? [])
        for link in settings.links {
            let response = try await readSession(from: link, window: window, dateBasis: request.dateBasis, includeAngles: true)
            guard !response.pending else { throw ConnectionIssue("Waiting for \(link.child.name) to finish analyzing this session’s recordings.") }
            let sharedRecordings = Array((response.recordingAngles ?? []).prefix(64))
            let names = sharedRecordings.filter { $0.cues.isEmpty }.map(\.playerCard.name)
            let providerIDs = WatchRoster.lookupIDs(sharedRecordings.compactMap(\.playerCard.embarkID) + roster)
            if let finalsLookup, (try? await finalsLookup.settings().lookupAvailable) == true {
                let missing = Set(names.compactMap(WatchRoster.handle))
                for id in providerIDs.prefix(12) where WatchRoster.handle(id).map(missing.contains) == true {
                    if let fetched = try? await finalsLookup.recent(for: id, since: window.start) {
                        try await store.saveFinalsHistory(fetched)
                    }
                }
            }
            let history = try await store.finalsHistory(in: window)
            var timelines: [UUID: [RecordingMatchSpan]] = [:]
            for recording in sharedRecordings where timelines[recording.recordingID] == nil {
                let timeline = Self.childTimeline(recording, history: history)
                timelines[recording.recordingID] = await withRankOutcomes(timeline, history: history)
            }
            let previousCount = clips.count
            for highlight in response.highlights {
                let clock = sharedRecordings.first { $0.recordingID == highlight.recordingID &&
                    $0.recordingFingerprint == highlight.recordingFingerprint }?.captureClock
                let picks = Self.candidates(highlight, from: link.child, players: players, selection: selection, clock: clock,
                                            timeline: timelines[highlight.recordingID] ?? [])
                    .filter { !request.rankedOnly || $0.arena?.isRanked == true }
                    .filter { clip in
                        guard let focus = request.bestOf else { return true }
                        guard focus.matches(player: clip.playerCard?.name, loadout: clip.playerCard?.loadout, players: players) else { return false }
                        let events = clip.activity ?? []
                        return events.filter { $0.kind == .elimination }.count >= 2 ||
                            events.filter { $0.kind == .assist }.count >= 3 ||
                            events.contains { $0.kind == .cashoutSteal || $0.kind == .stealStopped }
                    }
                if !picks.isEmpty, fingerprints.insert(highlight.recordingFingerprint).inserted {
                    clips += picks.map { ($0, highlight.recordedAt) }
                }
            }
            for recording in sharedRecordings
                where request.bestOf == nil && !localFingerprints.contains(recording.recordingFingerprint) {
                let child = ChildMontageRecording(instanceID: link.child.id, name: link.child.name, duration: recording.duration)
                if let clip = Self.angleSource(recording, child: child, players: players,
                                               timeline: timelines[recording.recordingID] ?? []) { angles.append(clip) }
            }
            summaries.append(.init(instanceID: link.child.id, name: link.child.name, availableHighlights: response.highlights.count,
                                   eligiblePlays: clips.count - previousCount))
        }
        guard currentRevision == revision else { throw ConnectionIssue("Instance settings changed. Try building the reel again.") }
        return (clips, angles, summaries)
    }

    private static func childTimeline(_ recording: SharedRecordingAngles, history: [MatchSnapshot]) -> [RecordingMatchSpan] {
        guard let clock = recording.captureClock, let observations = recording.observations,
              let player = WatchRoster.handle(recording.playerCard.name) else { return [] }
        let candidates = history.filter { match in
            if let identity = recording.playerCard.embarkID {
                return identity.caseInsensitiveCompare(match.embarkID) == .orderedSame
            }
            return WatchRoster.handle(match.embarkID) == player
        }
        guard Set(candidates.map { $0.embarkID.lowercased() }).count == 1 else { return [] }
        let activity = observations.prefix(96).filter { WatchRoster.handle($0.player) == player }
            .map { RecordingMatchTimeline.Observation(time: $0.time, player: $0.player) }
        return RecordingMatchTimeline.infer(clock: clock, matches: candidates, activity: activity, confirmedMatchID: nil)
    }

    static func angleSource(_ recording: SharedRecordingAngles, child: ChildMontageRecording? = nil,
                            players: Set<String>, timeline: [RecordingMatchSpan] = []) -> MontageClip? {
        guard !recording.recordingFingerprint.isEmpty, recording.recordingFingerprint.utf8.count <= 128,
              let range = try? recording.range.validated(for: recording.duration),
              let card = validatedPlayerCard(recording.playerCard),
              let player = WatchRoster.handle(card.name), players.isEmpty || players.contains(player) else { return nil }
        let projected = (recording.observations ?? []).prefix(96).compactMap { $0.angle(in: timeline, displayTime: $0.time) }
        let cues = validAngleCues((recording.cues.isEmpty ? projected : recording.cues).prefix(48), within: range)
        let observations = Array((recording.observations ?? []).prefix(96))
        guard !cues.isEmpty || (recording.captureClock != nil && !observations.isEmpty) else { return nil }
        var clip = MontageClip(recordingID: recording.recordingID, sourceFingerprint: recording.recordingFingerprint,
            sourceReelID: recording.analysisID, recordingTitle: String(recording.title.prefix(160)),
            start: range.start, end: range.end, playerCard: card, angleCues: cues, childRecording: child)
        if let clock = recording.captureClock, !observations.isEmpty {
            clip.timing = MontageTiming(clock: clock, observations: observations)
        }
        return clip
    }

    private static func validAngleCues(_ cues: ArraySlice<MontageAngleCue>, within range: ScanRange) -> [MontageAngleCue] {
        cues.filter {
            $0.time >= range.start && $0.time < range.end &&
                ((3...80).contains($0.target.utf8.count) || ($0.target.isEmpty &&
                 ($0.roundSecondsRemaining.map { (0...3_600).contains($0) } == true || $0.cashGain.map { (1...1_000_000).contains($0) } == true))) &&
                (1...128).contains($0.matchID.utf8.count) && ($0.roundID?.utf8.count ?? 0) <= 128
        }
    }

    private static func validatedPlayerCard(_ card: MontagePlayerCard) -> MontagePlayerCard? {
        guard let handle = WatchRoster.handle(card.name) else { return nil }
        let id = card.embarkID.flatMap { try? MatchSnapshot.validatedEmbarkID($0) }
            .flatMap { WatchRoster.handle($0) == handle ? $0 : nil }
        let profile = card.rank.flatMap { try? $0.validated() }.flatMap { snapshot in
            WatchRoster.handle(snapshot.hudName) == handle && WatchRoster.handle(snapshot.embarkID) == handle ? snapshot : nil
        }
        let matchRank = card.matchRank.flatMap { rank -> ReelMatchRank? in
            guard rank.embarkID.lowercased() == id?.lowercased(),
                  rank.scoreAtStart.map({ (0...999_999_999).contains($0) }) ?? true,
                  rank.delta.map({ (-999_999_999...999_999_999).contains($0) }) ?? true else { return nil }
            return ReelMatchRank(embarkID: rank.embarkID, scoreAtStart: rank.scoreAtStart, delta: rank.delta,
                                 leagueAtStart: FinalsRankCrest(league: rank.leagueAtStart, score: nil)?.label,
                                 matchID: rank.matchID.flatMap { try? MatchSnapshot.validatedFinalsMatchID($0) })
        }
        let loadout = card.loadout.flatMap { item in
            item.weapon.map { $0.utf8.count <= 32 && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) } ?? true
                ? item : nil
        }
        return MontagePlayerCard(name: card.name, embarkID: id, rank: profile, matchRank: matchRank, loadout: loadout)
    }

    private static func candidates(_ highlight: SharedHighlight, from child: InstanceChild,
                                   players: Set<String>, selection: HighlightSelection,
                                   clock: RecordingMatchClock? = nil,
                                   timeline: [RecordingMatchSpan] = []) -> [MontageClip] {
        guard (1...maximumHighlightBytes).contains(highlight.bytes), highlight.duration.isFinite,
              highlight.duration > 0, validDigest(highlight.sha256),
              !highlight.recordingFingerprint.isEmpty, highlight.recordingFingerprint.utf8.count <= 128 else { return [] }
        let media = ChildMontageMedia(instanceID: child.id, name: child.name, duration: highlight.duration,
                                      bytes: highlight.bytes, sha256: highlight.sha256,
                                      presentation: highlight.presentation, graphicsVersion: highlight.graphicsVersion)
        return highlight.plays.prefix(24).compactMap { play in
            guard play.start >= 0, play.end <= highlight.duration, play.end - play.start >= 1,
                  players.isEmpty || !players.isDisjoint(with: play.players.compactMap(WatchRoster.handle)) else { return nil }
            let eligible = play.activity.prefix(60).filter {
                $0.time >= play.start && $0.time < play.end &&
                    ($0.kind == .reaction ? selection.detectsVoiceReactions : selection.events.contains($0.kind))
            }
            let hasAction = eligible.contains { $0.kind != .cashoutComplete && $0.kind != .reaction }
            let events = eligible.filter {
                $0.kind != .cashoutComplete || selection.includeRoutineCashouts == true || hasAction
            }
            guard !events.isEmpty else { return nil }
            let title = String(highlight.title.prefix(160))
            var card = play.playerCard.flatMap(validatedPlayerCard)
            if let observation = (play.angleObservations ?? []).prefix(16).first(where: { observation in
                guard let time = observation.displayTime else { return false }
                return time >= play.start && time < play.end
            }) {
                card = card?.withMatchOutcome(at: observation.time, in: timeline)
            }
            let projected = (play.angleObservations ?? []).prefix(16).compactMap { observation in
                observation.displayTime.flatMap { observation.angle(in: timeline, displayTime: $0) }
            }
            let angles = validAngleCues((play.angleCues?.isEmpty == false ? play.angleCues ?? [] : projected).prefix(8), within: .init(start: play.start, end: play.end))
            let verified = (play.angleObservations ?? []).first.flatMap {
                ReelArena.at($0.time, in: timeline)
            }
            var clip = MontageClip(recordingID: highlight.recordingID, sourceFingerprint: highlight.recordingFingerprint,
                               sourceReelID: highlight.reelID, recordingTitle: title, start: play.start, end: play.end,
                               activity: events, child: media, playerCard: card, angleCues: angles,
                               capturedAt: play.capturedAt,
                               arena: ReelArena(map: verified?.map ?? play.arena?.map, mode: verified?.mode ?? play.arena?.mode))
            if let observation = play.angleObservations?.first {
                let spans = timeline.filter { $0.range.start <= observation.time && observation.time < $0.range.end }
                if spans.count == 1 { clip.matchID = spans.first?.id }
            }
            if let clock, let observations = play.angleObservations, !observations.isEmpty {
                clip.timing = MontageTiming(clock: clock, observations: Array(observations.prefix(16)))
            }
            return clip
        }
    }

    private func readSession(from link: Link, window: DateInterval, dateBasis: MontageDateBasis,
                             includeAngles: Bool = false) async throws -> SharedHighlightSession {
        let request = try link.request("session", query: [
            URLQueryItem(name: "start", value: String(window.start.timeIntervalSince1970)),
            URLQueryItem(name: "end", value: String(window.end.timeIntervalSince1970)),
            URLQueryItem(name: "dateBasis", value: dateBasis.rawValue),
        ] + (includeAngles ? [URLQueryItem(name: "angles", value: "true")] : []))
        do {
            let (data, response) = try await fetch(request)
            if response.statusCode == 401 || response.statusCode == 403 {
                throw ConnectionIssue("\(link.child.name) refused its share key. Check Child mode and the saved key.")
            }
            guard response.statusCode == 200 else {
                throw ConnectionIssue("\(link.child.name) returned HTTP \(response.statusCode). Check the address and Highlighter version.")
            }
            return try JSONCoding.decoder().decode(SharedHighlightSession.self, from: data)
        } catch {
            try Task.checkCancellation()
            let issue = error as? ConnectionIssue
                ?? ConnectionIssue("Couldn’t read highlights from \(link.child.name). Check its address, network connection and app version.")
            let cause = error as NSError
            let diagnostic = error is ConnectionIssue ? issue.localizedDescription
                : "\(issue.localizedDescription) (\(cause.domain) \(cause.code))"
            try? await store.appendDiagnostic(.init(area: .instances, level: .error,
                reference: link.child.id.uuidString, message: diagnostic), repeatAfter: 300)
            throw issue
        }
    }

    public func stagedMedia(for media: ChildMontageMedia, reelID: UUID, jobID: UUID) async throws -> URL {
        guard privateStorage, Self.validDigest(media.sha256), (1...Self.maximumHighlightBytes).contains(media.bytes) else {
            throw PlatformError.media("The saved child export metadata is invalid.")
        }
        let directory = try cacheDirectory(jobID)
        let file = directory.appendingPathComponent(media.sha256 + ".mp4")
        if FileManager.default.fileExists(atPath: file.path), try await Self.matches(file, media: media) { return file }
        if unlink(file.path) != 0, errno != ENOENT { throw PlatformError.media("Couldn’t clear an incomplete child download.") }
        let settings = try preferences()
        guard settings.role == .parent, let link = settings.links.first(where: { $0.child.id == media.instanceID }) else {
            throw ConnectionIssue("Reconnect \(media.name) to download the clip saved in this reel plan.")
        }
        let transport = URLSessionConfiguration.ephemeral
        transport.httpCookieStorage = nil
        transport.urlCredentialStorage = nil
        transport.timeoutIntervalForRequest = 20
        transport.timeoutIntervalForResource = 300
        let delegate = ChildDownloadDelegate(maximumBytes: media.bytes)
        let session = URLSession(configuration: transport, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let temporary: URL
        let response: URLResponse
        do {
            (temporary, response) = try await session.download(for: link.request("reels/" + reelID.uuidString), delegate: delegate)
        } catch {
            try Task.checkCancellation()
            throw ConnectionIssue("Couldn’t download a highlight from \(media.name). Check the child’s connection and retry.")
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw ConnectionIssue("\(media.name) couldn’t share the saved highlight. Check its key and that the clip is still available.")
        }
        guard try await Self.matches(temporary, media: media) else {
            throw ConnectionIssue("The highlight from \(media.name) didn’t match the saved export. Restore the clip on the child or build a new reel.")
        }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try cacheDirectory(jobID) == directory else { throw PlatformError.media("The child download directory changed.") }
        try FileManager.default.moveItem(at: temporary, to: file)
        return file
    }

    public func discardStagedMedia(for jobID: UUID) {
        if let directory = try? cacheDirectory(jobID) { try? FileManager.default.removeItem(at: directory) }
    }

    private func cacheDirectory(_ jobID: UUID) throws -> URL {
        let directory = storage.appendingPathComponent("instance-downloads", isDirectory: true)
            .appendingPathComponent(jobID.uuidString, isDirectory: true)
        guard directory.resolvingSymlinksInPath().standardizedFileURL.path == directory.path else {
            throw PlatformError.media("The child download directory was redirected.")
        }
        return directory
    }

    private static func matches(_ file: URL, media: ChildMontageMedia) async throws -> Bool {
        try await Task.detached(priority: .utility) {
            let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  values.fileSize.map(Int64.init) == media.bytes else { return false }
            return try MediaFingerprint.sha256(file) == media.sha256
        }.value
    }

    private static func validKey(_ key: String) -> Bool {
        key.hasPrefix(shareKeyPrefix) && key.utf8.count == shareKeyPrefix.count + 64 &&
            validDigest(String(key.dropFirst(shareKeyPrefix.count)))
    }

    private static func validDigest(_ digest: String) -> Bool {
        digest.utf8.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func addressID(_ address: URL) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(address.absoluteString.utf8)).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                          bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private var settingsFile: URL { storage.appendingPathComponent(".instance-links.json") }

    private func preferences() throws -> Preferences {
        if let saved { return saved }
        guard privateStorage else { return Preferences() }
        let descriptor = open(settingsFile.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if descriptor < 0, errno == ENOENT { return Preferences() }
        guard descriptor >= 0 else { throw PlatformError.database("Couldn’t open the private instance settings.") }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o077 == 0, info.st_uid == geteuid(), (1...16_384).contains(info.st_size),
              let data = try file.read(upToCount: 16_385), data.count == info.st_size else {
            throw PlatformError.database("Instance settings must be a private file owned by the server user.")
        }
        let settings = try JSONCoding.decoder().decode(Preferences.self, from: data)
        saved = settings
        return settings
    }

    private func save(_ settings: Preferences) throws {
        guard privateStorage else { throw PlatformError.invalid("Choose private app storage outside the WebUI to save instance settings.") }
        let temporary = storage.appendingPathComponent(".instance-\(UUID().uuidString).tmp")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw PlatformError.database("Couldn’t create the private instance settings.") }
        defer { _ = unlink(temporary.path) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try file.write(contentsOf: JSONCoding.encoder().encode(settings))
        try file.synchronize()
        try file.close()
        guard rename(temporary.path, settingsFile.path) == 0 else { throw PlatformError.database("Couldn’t save instance settings.") }
        revision += 1
        saved = settings
    }
}

private final class ChildDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let maximumBytes: Int64

    init(maximumBytes: Int64) { self.maximumBytes = maximumBytes }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > maximumBytes || totalBytesExpectedToWrite > maximumBytes { downloadTask.cancel() }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
