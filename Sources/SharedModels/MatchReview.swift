import Foundation

public struct ArenyzeSettingsStatus: Codable, Sendable {
    public enum KeySource: String, Codable, Sendable { case none, settings, environment }
    public let keySource: KeySource
    public let canSaveKey: Bool
    public let lookupAvailable: Bool

    public init(keySource: KeySource, canSaveKey: Bool, lookupAvailable: Bool? = nil) {
        self.keySource = keySource
        self.canSaveKey = canSaveKey
        self.lookupAvailable = lookupAvailable ?? (keySource != .none)
    }
}

public struct FinalsPlayerKeyStatus: Codable, Sendable {
    public let embarkID: String
    public let configured: Bool
    public let savedPlayer: Bool

    public init(embarkID: String, configured: Bool, savedPlayer: Bool) {
        self.embarkID = embarkID
        self.configured = configured
        self.savedPlayer = savedPlayer
    }
}

public struct FinalsPlayerKeysStatus: Codable, Sendable {
    public let canSaveKey: Bool
    public let players: [FinalsPlayerKeyStatus]

    public init(canSaveKey: Bool, players: [FinalsPlayerKeyStatus]) {
        self.canSaveKey = canSaveKey
        self.players = players
    }
}

public struct RankedPlayerLookup: Codable, Sendable {
    public let embarkID: String
    public let score: Int?
    public let league: String?
    public let clubTag: String?
    public let source: MatchSource?
    public let capturedAt: Date?
    public let scoreHidden: Bool?
    public let clubRoster: Bool?

    public init(embarkID: String, score: Int?, league: String?, clubTag: String?, source: MatchSource? = nil,
                capturedAt: Date? = nil, scoreHidden: Bool? = nil, clubRoster: Bool? = nil) {
        self.embarkID = embarkID
        self.score = score
        self.league = league
        self.clubTag = clubTag
        self.source = source
        self.capturedAt = capturedAt
        self.scoreHidden = scoreHidden
        self.clubRoster = clubRoster
    }

    public func snapshot() -> RankedPlayerSnapshot? {
        guard scoreHidden != true, let score, let name = WatchRoster.handle(embarkID) else { return nil }
        var value = RankedPlayerSnapshot(hudName: name, embarkID: embarkID, score: score, league: league, source: source)
        value.capturedAt = capturedAt ?? Date()
        value.clubRoster = clubRoster
        return try? value.validated()
    }
}

public enum MatchSource: String, Codable, Sendable {
    case manual, arenyze, finalsID
}

public struct FinalsContextSettings: Codable, Sendable {
    public let automatic: Bool

    public init(automatic: Bool = false) { self.automatic = automatic }
}

public enum FinalsContextState: String, Codable, Sendable {
    case needsPlayer, needsKey, profileOnly, ambiguousMatch, matched, unavailable
}

public struct ReelMatchRank: Codable, Sendable, Equatable {
    public let embarkID: String
    public let scoreAtStart: Int?
    public let delta: Int?
    public let leagueAtStart: String?
    public let matchID: String?

    public init(embarkID: String, scoreAtStart: Int?, delta: Int?, leagueAtStart: String? = nil, matchID: String? = nil) {
        self.matchID = matchID
        self.embarkID = embarkID
        self.scoreAtStart = scoreAtStart
        self.delta = delta
        self.leagueAtStart = leagueAtStart
    }
}

public struct FinalsRankCrest: Sendable, Equatable {
    private static let leagues = ["bronze", "silver", "gold", "platinum", "diamond"]
    public let league: String
    public let division: Int?
    public var label: String { league.capitalized + (division.map { " \($0)" } ?? "") }

    public init?(providerIndex: Int) {
        guard (1...20).contains(providerIndex) else { return nil }
        let position = providerIndex - 1
        league = Self.leagues[position / 4]
        division = 4 - position % 4
    }

    public init?(league: String?, score: Int?) {
        let words = league?.lowercased().split { $0.isWhitespace || $0 == "-" || $0 == "–" } ?? []
        if words == ["ruby"] {
            self.league = "ruby"
            division = nil
            return
        }
        let namedLeague = words.first.map(String.init).flatMap { Self.leagues.contains($0) ? $0 : nil }
        let namedDivision = words.count == 2 ? words.last.flatMap { Int($0) }.flatMap { (1...4).contains($0) ? $0 : nil } : nil
        let inferred = score.flatMap { score in
            // Embark's published score bands cover Bronze 4 through Diamond 2.
            // Diamond 1 and Ruby can depend on leaderboard placement.
            (0..<47_500).contains(score) ? Self(providerIndex: score / 2_500 + 1) : nil
        }
        guard let resolved = namedLeague ?? inferred?.league else { return nil }
        self.league = resolved
        division = namedDivision ?? (inferred?.league == resolved ? inferred?.division : nil)
    }
}

public struct MatchStats: Codable, Sendable, Equatable {
    public var eliminations: Int?
    public var assists: Int?
    public var deaths: Int?
    public var revives: Int?
    public var combatScore: Int?
    public var supportScore: Int?
    public var objectiveScore: Int?

    public init(eliminations: Int? = nil, assists: Int? = nil, deaths: Int? = nil, revives: Int? = nil,
                combatScore: Int? = nil, supportScore: Int? = nil, objectiveScore: Int? = nil) {
        self.eliminations = eliminations
        self.assists = assists
        self.deaths = deaths
        self.revives = revives
        self.combatScore = combatScore
        self.supportScore = supportScore
        self.objectiveScore = objectiveScore
    }

    func validate() throws {
        let values = [eliminations, assists, deaths, revives, combatScore, supportScore, objectiveScore]
        guard values.compactMap({ $0 }).allSatisfy({ (0...1_000_000_000).contains($0) }) else {
            throw PlatformError.invalid("Match stats must be non-negative whole numbers.")
        }
    }
}

public struct MatchSnapshot: Codable, Sendable, Equatable {
    public var source: MatchSource
    public var providerID: UUID?
    public var providerMatchID: String?
    public var url: URL?
    public var embarkID: String
    public var map: String?
    public var mode: String?
    public var startedAt: Date?
    public var endedAt: Date?
    public var placement: Int?
    public var stats: MatchStats
    public var recordedByPlayer: Bool?
    public var rankedScoreDelta: Int?
    public var rankBracketAvailable: Bool?
    public var rounds: [FinalsRoundWindow]?
    public var isRanked: Bool { mode?.caseInsensitiveCompare("ranked") == .orderedSame }

    public init(source: MatchSource = .manual, providerID: UUID? = nil, url: URL? = nil, embarkID: String,
                map: String? = nil, mode: String? = nil, startedAt: Date? = nil, endedAt: Date? = nil,
                placement: Int? = nil, stats: MatchStats = .init(), recordedByPlayer: Bool? = nil,
                providerMatchID: String? = nil, rankedScoreDelta: Int? = nil, rankBracketAvailable: Bool? = nil,
                rounds: [FinalsRoundWindow]? = nil) {
        self.source = source
        self.providerID = providerID
        self.providerMatchID = providerMatchID
        self.url = url
        self.embarkID = embarkID
        self.map = map
        self.mode = mode
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.placement = placement
        self.stats = stats
        self.recordedByPlayer = recordedByPlayer
        self.rankedScoreDelta = rankedScoreDelta
        self.rankBracketAvailable = rankBracketAvailable
        self.rounds = rounds
    }

    public static func validatedEmbarkID(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "#", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].trimmingCharacters(in: .whitespaces).isEmpty,
              parts[1].utf8.count == 4, parts[1].utf8.allSatisfy({ (48...57).contains($0) }),
              trimmed.utf8.count <= 80,
              !trimmed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw PlatformError.invalid("Enter a full Embark ID, including its four-digit tag.")
        }
        return trimmed
    }

    public static func validatedFinalsMatchID(_ value: String) throws -> String {
        guard (1...160).contains(value.utf8.count), value != ".", value != "..",
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw PlatformError.invalid("Enter a valid finals.id match ID.")
        }
        return value
    }

    public func validated() throws -> Self {
        var result = self
        result.embarkID = try Self.validatedEmbarkID(embarkID)
        for name in [map, mode].compactMap({ $0 }) {
            guard name.utf8.count <= 96, !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw PlatformError.invalid("Match map and mode must be short labels.")
            }
        }
        if let url {
            let allowed = source == .arenyze ? "thefinals.arenyze.com" : "finals.id"
            guard url.scheme == "https", url.host?.lowercased() == allowed,
                  url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
                  url.absoluteString.utf8.count <= 400 else {
                throw PlatformError.invalid("Use a public HTTPS link from the match's source.")
            }
        }
        if let startedAt, let endedAt {
            guard (0...86_400).contains(endedAt.timeIntervalSince(startedAt)), endedAt > startedAt else {
                throw PlatformError.invalid("Match end must be after its start and within one day.")
            }
        } else if startedAt != nil || endedAt != nil || source == .arenyze {
            throw PlatformError.invalid("Supply both match times or leave both empty.")
        }
        if let placement, !(1...100).contains(placement) { throw PlatformError.invalid("Invalid match placement.") }
        if source == .arenyze, providerID == nil { throw PlatformError.invalid("Arenyze matches require an ID.") }
        if source == .finalsID {
            guard let providerMatchID else {
                throw PlatformError.invalid("finals.id matches require an ID.")
            }
            _ = try Self.validatedFinalsMatchID(providerMatchID)
        }
        if let rankedScoreDelta {
            guard source == .finalsID, isRanked, (-999_999_999...999_999_999).contains(rankedScoreDelta) else {
                throw PlatformError.invalid("Ranked score changes require a ranked finals.id match.")
            }
        }
        if let rounds {
            guard source == .finalsID, rounds.count <= 32 else { throw PlatformError.invalid("Invalid finals.id round list.") }
            for round in rounds { try round.validate() }
        }
        try stats.validate()
        return result
    }
}

public struct FinalsRoundWindow: Codable, Sendable, Equatable {
    public let id: String
    public let startedAt: Date
    public let endedAt: Date
    public let map: String?

    public init(id: String, startedAt: Date, endedAt: Date, map: String? = nil) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.map = map
    }

    func validate() throws {
        _ = try MatchSnapshot.validatedFinalsMatchID(id)
        guard endedAt > startedAt, endedAt.timeIntervalSince(startedAt) <= 86_400 else {
            throw PlatformError.invalid("Invalid finals.id round interval.")
        }
        if let map, map.utf8.count > 96 || map.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
            throw PlatformError.invalid("Invalid finals.id round map.")
        }
    }
}

public struct RecordingMatchSpan: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let mode: String?
    public let map: String?
    public let embarkID: String
    public let captureStart: Date
    public let range: ScanRange
    public let rounds: [FinalsRoundWindow]
    public var rankedScoreDelta: Int?
    public var matchRank: ReelMatchRank?
    public var rankedProfile: RankedPlayerSnapshot?
    public var playScopePC: String?

    public init(id: String, mode: String?, embarkID: String, captureStart: Date, range: ScanRange, rounds: [FinalsRoundWindow],
                map: String? = nil, rankedScoreDelta: Int? = nil) {
        self.id = id
        self.mode = mode
        self.map = map
        self.embarkID = embarkID
        self.captureStart = captureStart
        self.range = range
        self.rounds = rounds
        self.rankedScoreDelta = rankedScoreDelta
    }
}

public enum RecordingMatchTimeline {
    public struct Observation: Codable, Sendable {
        public let time: Double
        public let player: String

        public init(time: Double, player: String) {
            self.time = time
            self.player = player
        }
    }

    public static func observations(in cues: [HUDCue]) -> [Observation] {
        cues.compactMap { cue -> Observation? in
            guard cue.perspective == .firstPerson, cue.suitableForReel, cue.kind == .elimination || cue.kind == .assist,
                  let player = cue.player else { return nil }
            return .init(time: cue.firstSeen, player: player)
        }
    }

    public static func infer(clock: RecordingMatchClock, matches: [MatchSnapshot], cues: [HUDCue],
                             confirmedMatchID: String?) -> [RecordingMatchSpan] {
        infer(clock: clock, matches: matches, activity: observations(in: cues), confirmedMatchID: confirmedMatchID)
    }

    public static func infer(clock: RecordingMatchClock, matches: [MatchSnapshot], activity: [Observation],
                             confirmedMatchID: String?) -> [RecordingMatchSpan] {
        guard !activity.isEmpty, clock.duration.isFinite, clock.duration > 0 else { return [] }
        func evaluate(origin: Date) -> (spans: [RecordingMatchSpan], supported: Int, seconds: Double) {
            let spans = matches.compactMap { match -> RecordingMatchSpan? in
                guard match.source == .finalsID, let id = match.providerMatchID, let begin = match.startedAt, let finish = match.endedAt,
                      begin < finish else { return nil }
                let start = max(0, begin.timeIntervalSince(origin))
                let end = min(clock.duration, finish.timeIntervalSince(origin))
                let shorter = min(clock.duration, finish.timeIntervalSince(begin))
                guard end - start >= max(2, min(20, 0.5 * shorter)), activity.contains(where: {
                    $0.time >= start && $0.time < end && WatchRoster.handle($0.player) != nil &&
                        WatchRoster.handle($0.player) == WatchRoster.handle(match.embarkID)
                }) else { return nil }
                return RecordingMatchSpan(id: id, mode: match.mode, embarkID: match.embarkID,
                                          captureStart: origin, range: .init(start: start, end: end), rounds: match.rounds ?? [],
                                          map: match.map)
            }
            let supported = activity.filter { cue in spans.contains { cue.time >= $0.range.start && cue.time < $0.range.end } }.count
            return (spans, supported, spans.reduce(0) { $0 + $1.range.end - $1.range.start })
        }
        let first = evaluate(origin: clock.timestamp)
        let last = evaluate(origin: clock.timestamp.addingTimeInterval(-clock.duration))
        let winner: [RecordingMatchSpan]
        if let confirmedMatchID, first.spans.contains(where: { $0.id == confirmedMatchID }) != last.spans.contains(where: { $0.id == confirmedMatchID }) {
            winner = first.spans.contains(where: { $0.id == confirmedMatchID }) ? first.spans : last.spans
        } else if first.supported > last.supported, first.seconds >= last.seconds * 1.1 {
            winner = first.spans
        } else if last.supported > first.supported, last.seconds >= first.seconds * 1.1 {
            winner = last.spans
        } else {
            return []
        }
        return winner.sorted { $0.range.start < $1.range.start }
    }
}

public struct RecordingMatchClock: Codable, Sendable, Equatable {
    public enum Source: String, Codable, Sendable { case embeddedDate, fileModified }
    public var timestamp: Date
    public var source: Source
    public var duration: Double

    public init(recording: Recording) {
        timestamp = recording.metadata?.creationDate ?? Date(timeIntervalSince1970: recording.sourceModified)
        source = recording.metadata?.creationDate == nil ? .fileModified : .embeddedDate
        duration = recording.metadata?.duration ?? 0
    }

    init(timestamp: Date, duration: Double) {
        self.timestamp = timestamp
        self.duration = duration
        source = .fileModified
    }

    /// The timestamp may be the start, end, or export time of this file.
    /// Try both capture placements and expose an overlap as a suggestion for review.
    public func compare(_ match: MatchSnapshot) -> MatchTiming? {
        guard let start = match.startedAt, let end = match.endedAt else { return nil }
        return compare(startedAt: start, endedAt: end)
    }

    public func compare(startedAt start: Date, endedAt end: Date) -> MatchTiming? {
        guard end > start, duration > 0, duration.isFinite else { return nil }
        let anchor = timestamp.timeIntervalSince1970
        let matchStart = start.timeIntervalSince1970
        let matchEnd = end.timeIntervalSince1970
        func overlap(start: Double, end: Double) -> Double {
            max(0, min(end, matchEnd) - max(start, matchStart))
        }
        let forward = overlap(start: anchor, end: anchor + duration)
        let backward = overlap(start: anchor - duration, end: anchor)
        return MatchTiming(overlapSeconds: max(forward, backward),
                           assumedCaptureEdge: backward > forward ? .end : .start)
    }
}

public struct GameRecordingSample: Codable, Sendable {
    public let recordingID: UUID
    public let title: String
    public let clock: RecordingMatchClock
    public let playerNames: [String]
    public let perspectives: [RecordingMatchSpan]
    public let confirmedMatchID: String?
    public let thumbnail: Bool
    public let ranks: [RankedPlayerSnapshot]
    public let loadoutSightings: [LoadoutSighting]?

    public init(recording: Recording, playerNames: [String], perspectives: [RecordingMatchSpan],
                confirmedMatchID: String?, ranks: [RankedPlayerSnapshot]) {
        recordingID = recording.id
        title = recording.displayTitle
        clock = RecordingMatchClock(recording: recording)
        self.playerNames = playerNames
        self.perspectives = perspectives
        self.confirmedMatchID = confirmedMatchID
        thumbnail = recording.thumbnail
        self.ranks = ranks
        loadoutSightings = recording.loadoutSightings
    }

    public init?(shared recording: SharedRecording) {
        guard recording.state == .ready, let duration = recording.duration, duration > 0, duration.isFinite else { return nil }
        recordingID = recording.id
        title = recording.title
        clock = RecordingMatchClock(timestamp: recording.recordedAt, duration: duration)
        playerNames = []
        perspectives = []
        confirmedMatchID = nil
        thumbnail = recording.thumbnail ?? false
        ranks = []
        loadoutSightings = nil
    }
}

public struct SharedGameLibrary: Codable, Sendable {
    public let matches: [MatchSnapshot]
    public let recordings: [GameRecordingSample]
    public let refreshedAt: Date?
    public let lookupAvailable: Bool
    public let warning: String?
    public let ranks: [RankedPlayerSnapshot]?

    public init(matches: [MatchSnapshot], recordings: [GameRecordingSample], refreshedAt: Date? = nil,
                lookupAvailable: Bool = false, warning: String? = nil, ranks: [RankedPlayerSnapshot]? = nil) {
        self.matches = matches
        self.recordings = recordings
        self.refreshedAt = refreshedAt
        self.lookupAvailable = lookupAvailable
        self.warning = warning
        self.ranks = ranks
    }
}

public struct GameLibrary: Codable, Sendable {
    public struct Game: Codable, Sendable, Identifiable {
        public struct Player: Codable, Sendable {
            public let embarkID: String
            public let rank: RankedPlayerSnapshot?
            public let matchRank: ReelMatchRank?
            public let loadouts: [DetectedLoadout]?
        }
        public struct Perspective: Codable, Sendable {
            public enum Evidence: String, Codable, Sendable { case confirmed, hudActivity, playScope, timeOverlap }
            public let recordingID: UUID
            public let title: String
            public let childID: UUID?
            public let childName: String?
            public let embarkID: String?
            public let range: ScanRange
            public let evidence: Evidence
            public let thumbnail: Bool
        }
        public let id: String
        public let startedAt: Date
        public let endedAt: Date
        public let maps: [String]
        public let mode: String?
        public let players: [Player]
        public let perspectives: [Perspective]
    }
    public let games: [Game]
    public let refreshedAt: Date?
    public let lookupAvailable: Bool
    public let warnings: [String]

    public static func assemble(local: SharedGameLibrary, children: [(InstanceChild, SharedGameLibrary)],
                                warnings: [String]) -> Self {
        let libraries = [local] + children.map(\.1)
        let samples = local.recordings.map { ($0, Optional<InstanceChild>.none) } +
            children.flatMap { child, library in library.recordings.map { ($0, Optional(child)) } }
        var matches = libraries.flatMap(\.matches).filter { $0.source == .finalsID && $0.providerMatchID != nil }
        // A PlayScope pairing carries actual Finals ID round boundaries. Use them
        // for the game list only, without writing partial history over a full match.
        let known = Set(matches.map { $0.embarkID.lowercased() + "/" + ($0.providerMatchID ?? "") })
        for (sample, _) in samples {
            for span in sample.perspectives where span.playScopePC != nil {
                guard !known.contains(span.embarkID.lowercased() + "/" + span.id),
                      let start = span.rounds.map(\.startedAt).min(), let end = span.rounds.map(\.endedAt).max(),
                      start < end else { continue }
                matches.append(MatchSnapshot(source: .finalsID, embarkID: span.embarkID, mode: span.mode,
                    startedAt: start, endedAt: end, providerMatchID: span.id, rounds: span.rounds))
            }
        }
        var byRound: [String: Set<String>] = [:]
        for match in matches {
            guard let id = match.providerMatchID else { continue }
            for round in match.rounds ?? [] { byRound[round.id, default: []].insert(id) }
        }
        var aliases: [String: String] = [:]
        func canonicalID(_ id: String) -> String {
            var current = id
            while let preceding = aliases[current] { current = preceding }
            return current
        }
        for ids in byRound.values where ids.count > 1 {
            let related = Set(ids.map(canonicalID))
            guard let canonical = related.min() else { continue }
            for other in related where other != canonical { aliases[other] = canonical }
        }
        let groups = Dictionary(grouping: matches) { canonicalID($0.providerMatchID ?? "") }
        let ranks = libraries.flatMap { $0.ranks ?? [] } + samples.flatMap { $0.0.ranks }
        var games: [Game] = []
        for (id, rows) in groups {
            let ids = Set(rows.compactMap(\.providerMatchID))
            guard let start = rows.compactMap(\.startedAt).min(),
                  let end = rows.compactMap(\.endedAt).max(), start < end else { continue }
            var perspectives: [Game.Perspective] = []
            var loadouts: [String: [DetectedLoadout]] = [:]
            for (recording, child) in samples {
                let matches = rows.filter { match in
                    recording.playerNames.contains { name in
                        let known = WatchRoster.lookupIDs([name]).first
                        if let known { return known.caseInsensitiveCompare(match.embarkID) == .orderedSame }
                        guard let handle = WatchRoster.handle(name) else { return false }
                        return handle == WatchRoster.handle(match.embarkID)
                    }
                }
                let players = Set(matches.map { $0.embarkID.lowercased() })
                let player = players.count == 1 ? matches.first?.embarkID : nil
                guard player != nil || (child != nil && recording.playerNames.isEmpty) else { continue }
                let matchingSpans = recording.perspectives.filter { ids.contains($0.id) && $0.embarkID.lowercased() == player?.lowercased() }
                let range: ScanRange
                let evidence: Game.Perspective.Evidence
                if let span = matchingSpans.first {
                    range = span.range
                    if recording.confirmedMatchID == span.id { evidence = .confirmed }
                    else { evidence = span.playScopePC == nil ? .hudActivity : .playScope }
                } else {
                    let minimum = player == nil ? min(recording.clock.duration, end.timeIntervalSince(start)) * 0.7
                        : min(25, end.timeIntervalSince(start) * 0.8)
                    guard let timing = recording.clock.compare(startedAt: start, endedAt: end),
                          timing.overlapSeconds >= minimum else { continue }
                    let origin = recording.clock.timestamp.addingTimeInterval(timing.assumedCaptureEdge == .end ? -recording.clock.duration : 0)
                    range = .init(start: max(0, start.timeIntervalSince(origin)), end: min(recording.clock.duration, end.timeIntervalSince(origin)))
                    evidence = .timeOverlap
                }
                guard range.duration > 0 else { continue }
                if evidence != .timeOverlap, let player, let handle = WatchRoster.handle(player) {
                    for sighting in (recording.loadoutSightings ?? []).prefix(48)
                        where sighting.perspective == .firstPerson && sighting.time >= range.start && sighting.time < range.end &&
                              WatchRoster.handle(sighting.player) == handle {
                        loadouts[player.lowercased(), default: []].append(sighting.loadout)
                    }
                }
                perspectives.append(.init(recordingID: recording.recordingID, title: recording.title, childID: child?.id,
                    childName: child?.name, embarkID: player, range: range, evidence: evidence, thumbnail: recording.thumbnail))
            }
            let players = Dictionary(grouping: rows, by: { $0.embarkID.lowercased() }).values.compactMap { entries -> Game.Player? in
                guard let player = entries.first?.embarkID else { return nil }
                let rank = ranks.filter { $0.embarkID.caseInsensitiveCompare(player) == .orderedSame }
                    .max(by: { ($0.capturedAt ?? .distantPast) < ($1.capturedAt ?? .distantPast) })
                let result = entries.first { $0.isRanked && $0.rankedScoreDelta != nil }
                let matchRank = result.map { ReelMatchRank(embarkID: player, scoreAtStart: nil, delta: $0.rankedScoreDelta,
                                                          matchID: $0.providerMatchID) }
                return Game.Player(embarkID: player, rank: rank, matchRank: matchRank,
                    loadouts: loadouts[player.lowercased()].map(DetectedLoadout.distinct))
            }.sorted { $0.embarkID.localizedCaseInsensitiveCompare($1.embarkID) == .orderedAscending }
            let maps = Set(rows.flatMap { row in [row.map].compactMap { $0 } + (row.rounds ?? []).compactMap(\.map) })
            games.append(.init(id: id, startedAt: start, endedAt: end, maps: maps.sorted(), mode: rows.sorted {
                $0.embarkID.localizedCaseInsensitiveCompare($1.embarkID) == .orderedAscending
            }.compactMap(\.mode).first, players: players, perspectives: perspectives))
        }
        return Self(games: games.sorted { $0.startedAt == $1.startedAt ? $0.id < $1.id : $0.startedAt > $1.startedAt },
                    refreshedAt: libraries.compactMap(\.refreshedAt).max(), lookupAvailable: libraries.contains(where: \.lookupAvailable),
                    warnings: warnings + libraries.compactMap(\.warning))
    }
}

public struct MatchTiming: Codable, Sendable, Equatable {
    public enum Edge: String, Codable, Sendable { case start, end }
    public let overlapSeconds: Double
    public let assumedCaptureEdge: Edge
}

public struct MatchCandidate: Codable, Sendable {
    public let match: MatchSnapshot
    public let timing: MatchTiming?

    public static func ranked(_ matches: [MatchSnapshot], using clock: RecordingMatchClock) -> [Self] {
        matches.map { Self(match: $0, timing: clock.compare($0)) }.sorted {
            let left = $0.timing?.overlapSeconds ?? 0
            let right = $1.timing?.overlapSeconds ?? 0
            if left != right { return left > right }
            return ($0.match.startedAt ?? .distantPast) > ($1.match.startedAt ?? .distantPast)
        }
    }

    /// A strong match must explain most of the shorter interval and have one unambiguous capture edge.
    public static func automatic(_ matches: [MatchSnapshot], using clock: RecordingMatchClock) -> Self? {
        let plausible = ranked(matches, using: clock).filter { row in
            guard let start = row.match.startedAt, let end = row.match.endedAt, let timing = row.timing else { return false }
            let interval = min(clock.duration, end.timeIntervalSince(start))
            let alternateEdge = timing.assumedCaptureEdge == .start ? clock.timestamp.addingTimeInterval(-clock.duration) : clock.timestamp
            let alternateOverlap = min(end, alternateEdge.addingTimeInterval(clock.duration)).timeIntervalSince(max(start, alternateEdge))
            return timing.overlapSeconds >= max(45, interval * 0.8) &&
                alternateOverlap < timing.overlapSeconds * 0.35
        }
        guard plausible.count == 1 else { return nil }
        return plausible[0]
    }
}

public struct MatchReview: Codable, Sendable {
    public let clock: RecordingMatchClock
    public let linkedMatch: MatchSnapshot?
    public let lookupAvailable: Bool
    public let lookupSource: MatchSource?
    public let playScopeAvailable: Bool?
    public let playScopeRound: PlayScopeRound?

    public init(clock: RecordingMatchClock, linkedMatch: MatchSnapshot?, lookupAvailable: Bool, lookupSource: MatchSource? = nil,
                playScopeAvailable: Bool? = nil, playScopeRound: PlayScopeRound? = nil) {
        self.clock = clock
        self.linkedMatch = linkedMatch
        self.lookupAvailable = lookupAvailable
        self.lookupSource = lookupSource
        self.playScopeAvailable = playScopeAvailable
        self.playScopeRound = playScopeRound
    }
}
