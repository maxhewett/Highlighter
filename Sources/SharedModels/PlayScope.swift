import Foundation

public struct PlayScopeSettings: Codable, Sendable, Equatable {
    public let dashboardURL: URL?

    public let automatic: Bool?

    public init(dashboardURL: URL? = nil, automatic: Bool? = nil) {
        self.dashboardURL = dashboardURL
        self.automatic = automatic
    }

    public func validated() throws -> Self {
        guard let dashboardURL else { return self }
        guard var origin = URLComponents(url: dashboardURL, resolvingAgainstBaseURL: false),
              let scheme = origin.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = origin.host, !host.isEmpty,
              origin.user == nil, origin.password == nil, origin.query == nil, origin.fragment == nil,
              origin.port.map({ (1...65_535).contains($0) }) != false,
              origin.percentEncodedPath.isEmpty || origin.percentEncodedPath == "/",
              dashboardURL.absoluteString.utf8.count <= 500 else {
            throw PlatformError.invalid("Enter the PlayScope dashboard address, such as http://playscope.local:3060.")
        }
        origin.scheme = scheme
        origin.host = host.lowercased()
        origin.path = ""
        guard let url = origin.url else { throw PlatformError.invalid("Enter a valid PlayScope dashboard address.") }
        return Self(dashboardURL: url, automatic: automatic)
    }
}

public struct PlayScopeConnection: Codable, Sendable {
    public let finalsConnected: Bool
    public let embarkID: String?
    public let syncing: Bool
    public let syncFailed: Bool

    public init(finalsConnected: Bool, embarkID: String?, syncing: Bool, syncFailed: Bool) {
        self.finalsConnected = finalsConnected
        self.embarkID = embarkID
        self.syncing = syncing
        self.syncFailed = syncFailed
    }
}

public struct PlayScopeRound: Codable, Sendable, Equatable {
    public let id: String
    public let url: URL
    public let startedAt: Date
    public let endedAt: Date
    public let pc: String
    public let map: String?
    public let mode: String?
    public let roundNumber: Int?
    public let averageFPS: Double?
    public let lowFPS: Double?
    public let pcLatencyMS: Double?
    public let lostPackets: Int?
    public let embarkID: String?
    public let finalsMatchID: String?

    public init(id: String, url: URL, startedAt: Date, endedAt: Date, pc: String,
                map: String?, mode: String?, roundNumber: Int?, averageFPS: Double?, lowFPS: Double?,
                pcLatencyMS: Double?, lostPackets: Int?, embarkID: String?, finalsMatchID: String?) {
        self.id = id
        self.url = url
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.pc = pc
        self.map = map
        self.mode = mode
        self.roundNumber = roundNumber
        self.averageFPS = averageFPS
        self.lowFPS = lowFPS
        self.pcLatencyMS = pcLatencyMS
        self.lostPackets = lostPackets
        self.embarkID = embarkID
        self.finalsMatchID = finalsMatchID
    }

    public func identifies(_ match: MatchSnapshot) -> Bool {
        guard let embarkID, let finalsMatchID else { return false }
        return match.source == .finalsID && match.providerMatchID == finalsMatchID &&
            match.embarkID.caseInsensitiveCompare(embarkID) == .orderedSame
    }
}

public struct PlayScopeCandidate: Codable, Sendable {
    public let round: PlayScopeRound
    public let timing: MatchTiming

    public init(round: PlayScopeRound, timing: MatchTiming) {
        self.round = round
        self.timing = timing
    }
}
