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

public struct RankedPlayerLookup: Codable, Sendable {
    public let embarkID: String
    public let score: Int?
    public let league: String?
    public let clubTag: String?
    public let source: MatchSource?
    public let capturedAt: Date?
    public let scoreHidden: Bool?

    public init(embarkID: String, score: Int?, league: String?, clubTag: String?, source: MatchSource? = nil,
                capturedAt: Date? = nil, scoreHidden: Bool? = nil) {
        self.embarkID = embarkID
        self.score = score
        self.league = league
        self.clubTag = clubTag
        self.source = source
        self.capturedAt = capturedAt
        self.scoreHidden = scoreHidden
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

    public init(embarkID: String, scoreAtStart: Int?, delta: Int?) {
        self.embarkID = embarkID
        self.scoreAtStart = scoreAtStart
        self.delta = delta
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
    public var isRanked: Bool { mode?.caseInsensitiveCompare("ranked") == .orderedSame }

    public init(source: MatchSource = .manual, providerID: UUID? = nil, url: URL? = nil, embarkID: String,
                map: String? = nil, mode: String? = nil, startedAt: Date? = nil, endedAt: Date? = nil,
                placement: Int? = nil, stats: MatchStats = .init(), recordedByPlayer: Bool? = nil,
                providerMatchID: String? = nil, rankedScoreDelta: Int? = nil, rankBracketAvailable: Bool? = nil) {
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
            guard let providerMatchID, (1...160).contains(providerMatchID.utf8.count),
                  !providerMatchID.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw PlatformError.invalid("finals.id matches require an ID.")
            }
        }
        if let rankedScoreDelta {
            guard source == .finalsID, isRanked, (-999_999_999...999_999_999).contains(rankedScoreDelta) else {
                throw PlatformError.invalid("Ranked score changes require a ranked finals.id match.")
            }
        }
        try stats.validate()
        return result
    }
}

public struct RecordingMatchClock: Codable, Sendable {
    public enum Source: String, Codable, Sendable { case embeddedDate, fileModified }
    public var timestamp: Date
    public var source: Source
    public var duration: Double

    public init(recording: Recording) {
        timestamp = recording.metadata?.creationDate ?? Date(timeIntervalSince1970: recording.sourceModified)
        source = recording.metadata?.creationDate == nil ? .fileModified : .embeddedDate
        duration = recording.metadata?.duration ?? 0
    }

    /// The timestamp may be the start, end, or export time of this file.
    /// Try both capture placements and expose an overlap as a suggestion for review.
    public func compare(_ match: MatchSnapshot) -> MatchTiming? {
        guard let start = match.startedAt, let end = match.endedAt, end > start, duration > 0, duration.isFinite else {
            return nil
        }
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

    public init(clock: RecordingMatchClock, linkedMatch: MatchSnapshot?, lookupAvailable: Bool, lookupSource: MatchSource? = nil) {
        self.clock = clock
        self.linkedMatch = linkedMatch
        self.lookupAvailable = lookupAvailable
        self.lookupSource = lookupSource
    }
}
