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
    private var saved: Preferences?
    private var revision = 0
    private var publishing = 0

    public init(store: LibraryStore, storage: URL, webRoot: URL, finalsLookup: ArenyzeMatches? = nil,
                fetch: @escaping ArenyzeMatches.Transport = { try await ArenyzeMatches.fetch($0, maximumBytes: 2 * 1024 * 1024) }) {
        self.store = store
        self.storage = storage.resolvingSymlinksInPath().standardizedFileURL
        let publicPath = webRoot.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        let storagePath = self.storage.path.lowercased()
        privateStorage = storagePath != publicPath && !storagePath.hasPrefix(publicPath == "/" ? "/" : publicPath + "/")
        self.fetch = fetch
        self.finalsLookup = finalsLookup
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

    public func scanChildFolders(_ id: UUID) async throws {
        _ = try await requestLibrary(childLink(id), path: "scan", post: true)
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
        let sources = try await store.montageSources(in: window, dateBasis: dateBasis, publishedOnly: true)
        var timelines: [UUID: [RecordingMatchSpan]] = [:]
        var highlights: [SharedHighlight] = []
        for source in sources.prefix(64) {
            guard let export = try await store.publishedClip(source.report.jobID) else { continue }
            let timeline = (try? await matchTimeline(recording: source.recording, cues: source.report.cues)) ?? []
            timelines[source.report.jobID] = timeline
            guard let highlight = Self.sharedHighlight(source, export: export, timeline: timeline) else { continue }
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
        guard let anchor = anchors.first,
              let card = Self.playerCard(source, caption: nil, range: .init(start: anchor.time, end: anchor.time + 0.01),
                                         timeline: spans) else { return nil }
        return SharedRecordingAngles(recordingID: source.recording.id, recordingFingerprint: source.recording.fingerprint,
            analysisID: source.report.jobID, title: String(source.recording.displayTitle.prefix(160)), range: range,
            duration: duration, playerCard: card, cues: anchors)
    }

    private static func sharedHighlight(_ source: MontageSource, export: PublishedClip,
                                        timeline: [RecordingMatchSpan]) -> SharedHighlight? {
        guard let artifact = source.report.artifact, artifact.fileSize == export.artifact.fileSize,
              (1...maximumHighlightBytes).contains(artifact.fileSize), artifact.duration.isFinite,
              artifact.duration > 0, validDigest(export.fingerprint) else { return nil }
        let cues = Dictionary(source.report.cues.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var offset = 0.0
        var plays: [SharedHighlightPlay] = []
        for segment in source.report.segments {
            let seconds = segment.streak?.elapsed(at: segment.end, from: segment.start) ?? segment.duration
            guard seconds.isFinite, seconds > 0 else { return nil }
            let end = min(offset + seconds, artifact.duration)
            let evidence = segment.cues.compactMap { cues[$0] }.filter(\.suitableForReel)
            let markers = (segment.activity ?? evidence.map(ReelActivityCue.init)).compactMap { event -> ReelActivityCue? in
                guard event.time >= segment.start, event.time < segment.end else { return nil }
                let time = offset + (segment.streak?.elapsed(at: event.time, from: segment.start) ?? event.time - segment.start)
                return time < end ? ReelActivityCue(time: time, kind: event.kind) : nil
            }
            let players = Set((evidence.compactMap(\.player) + [segment.caption?.player].compactMap { $0 }).compactMap(WatchRoster.handle))
            if end - offset >= 1, !markers.isEmpty {
                let range = ScanRange(start: segment.start, end: segment.end)
                let card = playerCard(source, caption: segment.caption, range: range, timeline: timeline)
                let angles = angleCues(source.report.cues, range: range, timeline: timeline) { sourceTime in
                    offset + (segment.streak?.elapsed(at: sourceTime, from: segment.start) ?? sourceTime - segment.start)
                }.filter { $0.time < end }
                plays.append(SharedHighlightPlay(start: offset, end: end, players: players.sorted(), activity: Array(markers.prefix(60)),
                                                  playerCard: card, angleCues: angles.isEmpty ? nil : angles))
            }
            offset += seconds
        }
        guard !plays.isEmpty, abs(offset - artifact.duration) < 0.5 else { return nil }
        return SharedHighlight(recordingID: source.recording.id, recordingFingerprint: source.recording.fingerprint,
                               reelID: source.report.jobID, recordedAt: source.recording.recordedAt,
                               title: String(source.recording.displayTitle.prefix(160)), duration: artifact.duration,
                               bytes: artifact.fileSize, sha256: export.fingerprint, plays: Array(plays.prefix(24)),
                               presentation: source.report.presentation)
    }

    public func matchTimeline(recording: Recording, cues: [HUDCue], player: String? = nil) async throws -> [RecordingMatchSpan] {
        let observed = Set(cues.filter {
            $0.perspective == .firstPerson && $0.suitableForReel && ($0.kind == .elimination || $0.kind == .assist)
        }.compactMap { $0.player.flatMap(WatchRoster.handle) })
        guard !observed.isEmpty else { return [] }
        let linked = try await store.recordingMatch(recording.id)
        let readyLink = linked?.source == .finalsID ? linked : nil
        func matchesHUD(_ id: String) -> Bool { WatchRoster.handle(id).map(observed.contains) == true }
        var identity = WatchRoster.lookupIDs([player ?? "", readyLink?.embarkID ?? "", recording.player]).first(where: matchesHUD)
        let clock = RecordingMatchClock(recording: recording)
        var candidates: [MatchSnapshot] = readyLink.map { [$0] } ?? []
        if let finalsLookup, try await finalsLookup.settings().lookupAvailable {
            if identity == nil, let account = try await finalsLookup.accountUsername(), matchesHUD(account) { identity = account }
            if let identity {
                let fetched = try await finalsLookup.recent(for: identity, covering: clock)
                let alreadyLinked = readyLink?.providerMatchID
                candidates = fetched + candidates.filter { snapshot in !fetched.contains { $0.providerMatchID == snapshot.providerMatchID } }
                return RecordingMatchTimeline.infer(clock: clock, matches: candidates, cues: cues, confirmedMatchID: alreadyLinked)
            }
        }
        return RecordingMatchTimeline.infer(clock: clock, matches: candidates, cues: cues, confirmedMatchID: readyLink?.providerMatchID)
    }

    static func playerCard(_ source: MontageSource, caption: ReelCaption?, range: ScanRange,
                           timeline: [RecordingMatchSpan]) -> MontagePlayerCard? {
        let visible = source.report.cues.first {
            $0.firstSeen >= range.start && $0.firstSeen < range.end && $0.player != nil &&
                $0.suitableForReel && $0.perspective == .firstPerson
        }
        let name = caption?.player ?? visible?.player
        guard let name, let handle = WatchRoster.handle(name) else { return nil }
        let rank = caption == nil ? source.recording.rankedPlayers?.first {
            WatchRoster.handle($0.hudName) == handle
        } : caption?.rankedPlayer
        let matchRank = caption?.matchRank.flatMap { WatchRoster.handle($0.embarkID) == handle ? $0 : nil }
        let ids = [rank?.embarkID, matchRank?.embarkID, source.recording.player] + timeline.map { Optional($0.embarkID) }
        let id = WatchRoster.lookupIDs(ids.compactMap { $0 }).first { WatchRoster.handle($0) == handle }
        return MontagePlayerCard(name: name, embarkID: id, rank: rank, matchRank: matchRank)
    }

    static func angleCues(_ cues: [HUDCue], range: ScanRange, timeline: [RecordingMatchSpan], limit: Int = 8,
                          mapTime: (Double) -> Double = { $0 }) -> [MontageAngleCue] {
        guard !timeline.isEmpty else { return [] }
        let evidence = cues.compactMap { cue -> MontageAngleCue? in
            guard cue.suitableForReel, cue.perspective == .firstPerson, cue.kind == .elimination || cue.kind == .assist,
                  cue.firstSeen >= range.start, cue.firstSeen < range.end,
                  let raw = cue.kind == .elimination ? cue.eliminationTarget : cue.assistTarget else { return nil }
            let target = raw.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
            guard target.count >= 3 else { return nil }
            let matching = timeline.filter {
                cue.firstSeen >= $0.range.start && cue.firstSeen < $0.range.end &&
                    WatchRoster.handle($0.embarkID) == cue.player.flatMap(WatchRoster.handle)
            }
            guard matching.count == 1, let span = matching.first else { return nil }
            let absolute = span.captureStart.addingTimeInterval(cue.firstSeen)
            let rounds = span.rounds.filter { absolute >= $0.startedAt && absolute < $0.endedAt }
            return MontageAngleCue(matchID: span.id, roundID: rounds.count == 1 ? rounds[0].id : nil, captureTime: absolute,
                                   time: mapTime(cue.firstSeen), target: target)
        }
        return Array(evidence.prefix(limit))
    }

    public func childClips(request: DailyMontageRequest, window: DateInterval, selection: HighlightSelection,
                           localFingerprints: Set<String>) async throws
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
            let previousCount = clips.count
            for highlight in response.highlights {
                let picks = Self.candidates(highlight, from: link.child, players: players, selection: selection)
                if !picks.isEmpty, fingerprints.insert(highlight.recordingFingerprint).inserted {
                    clips += picks.map { ($0, highlight.recordedAt) }
                }
            }
            for recording in (response.recordingAngles ?? []).prefix(64)
                where !localFingerprints.contains(recording.recordingFingerprint) {
                let child = ChildMontageRecording(instanceID: link.child.id, name: link.child.name, duration: recording.duration)
                if let clip = Self.angleSource(recording, child: child, players: players) { angles.append(clip) }
            }
            summaries.append(.init(instanceID: link.child.id, name: link.child.name, availableHighlights: response.highlights.count,
                                   eligiblePlays: clips.count - previousCount))
        }
        guard currentRevision == revision else { throw ConnectionIssue("Instance settings changed. Try building the reel again.") }
        return (clips, angles, summaries)
    }

    static func angleSource(_ recording: SharedRecordingAngles, child: ChildMontageRecording? = nil,
                            players: Set<String>) -> MontageClip? {
        guard !recording.recordingFingerprint.isEmpty, recording.recordingFingerprint.utf8.count <= 128,
              let range = try? recording.range.validated(for: recording.duration),
              let card = validatedPlayerCard(recording.playerCard),
              let player = WatchRoster.handle(card.name), players.isEmpty || players.contains(player) else { return nil }
        let cues = validAngleCues(recording.cues.prefix(48), within: range)
        guard !cues.isEmpty else { return nil }
        return MontageClip(recordingID: recording.recordingID, sourceFingerprint: recording.recordingFingerprint,
            sourceReelID: recording.analysisID, recordingTitle: String(recording.title.prefix(160)),
            start: range.start, end: range.end, playerCard: card, angleCues: cues, childRecording: child)
    }

    private static func validAngleCues(_ cues: ArraySlice<MontageAngleCue>, within range: ScanRange) -> [MontageAngleCue] {
        cues.filter {
            $0.time >= range.start && $0.time < range.end && (3...80).contains($0.target.utf8.count) &&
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
        let matchRank = card.matchRank.flatMap { rank in
            rank.embarkID == id && (rank.scoreAtStart.map { (0...999_999_999).contains($0) } ?? true) &&
                (rank.delta.map { (-999_999_999...999_999_999).contains($0) } ?? true) ? rank : nil
        }
        return MontagePlayerCard(name: card.name, embarkID: id, rank: profile, matchRank: matchRank)
    }

    private static func candidates(_ highlight: SharedHighlight, from child: InstanceChild,
                                   players: Set<String>, selection: HighlightSelection) -> [MontageClip] {
        guard (1...maximumHighlightBytes).contains(highlight.bytes), highlight.duration.isFinite,
              highlight.duration > 0, validDigest(highlight.sha256),
              !highlight.recordingFingerprint.isEmpty, highlight.recordingFingerprint.utf8.count <= 128 else { return [] }
        let media = ChildMontageMedia(instanceID: child.id, name: child.name, duration: highlight.duration,
                                      bytes: highlight.bytes, sha256: highlight.sha256, presentation: highlight.presentation)
        return highlight.plays.prefix(24).compactMap { play in
            guard play.start >= 0, play.end <= highlight.duration, play.end - play.start >= 1,
                  players.isEmpty || !players.isDisjoint(with: play.players.compactMap(WatchRoster.handle)) else { return nil }
            let eligible = play.activity.prefix(60).filter {
                $0.time >= play.start && $0.time < play.end && selection.events.contains($0.kind)
            }
            let hasAction = eligible.contains { $0.kind != .cashoutComplete }
            let events = eligible.filter {
                $0.kind != .cashoutComplete || selection.includeRoutineCashouts == true || hasAction
            }
            guard !events.isEmpty else { return nil }
            let title = String(highlight.title.prefix(160))
            let card = play.playerCard.flatMap(validatedPlayerCard)
            let angles = play.angleCues.map { validAngleCues($0.prefix(8), within: .init(start: play.start, end: play.end)) }
            return MontageClip(recordingID: highlight.recordingID, sourceFingerprint: highlight.recordingFingerprint,
                               sourceReelID: highlight.reelID, recordingTitle: title, start: play.start, end: play.end,
                               activity: events, child: media, playerCard: card, angleCues: angles)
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
