import Foundation

public enum InstanceRole: String, Codable, Sendable {
    case standalone, parent, child
}

public struct InstanceChild: Codable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let address: URL

    public init(id: UUID = UUID(), name: String, address: URL) {
        self.id = id
        self.name = name
        self.address = address
    }

    public static func validatedAddress(_ address: URL) throws -> URL {
        guard var parts = URLComponents(url: address, resolvingAgainstBaseURL: false),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/",
              parts.port.map({ (1...65_535).contains($0) }) != false, address.absoluteString.utf8.count <= 500 else {
            throw PlatformError.invalid("Enter the child instance’s root address, including its port if needed.")
        }
        let scheme = parts.scheme?.lowercased()
        guard scheme == "https" || (scheme == "http" &&
               (PhoneAccessConfiguration.isTrustedPeer(host) || ["localhost", "[::1]", "::1"].contains(host))) else {
            throw PlatformError.invalid("Use HTTPS for a hostname or the child’s private network or VPN IP address for HTTP.")
        }
        parts.path = ""
        parts.scheme = scheme
        parts.host = host
        guard let url = parts.url else { throw PlatformError.invalid("Enter a valid child instance address.") }
        return url
    }
}

public struct InstanceStatus: Codable, Sendable {
    public let role: InstanceRole
    public let children: [InstanceChild]
    public let hasShareKey: Bool

    public init(role: InstanceRole, children: [InstanceChild], hasShareKey: Bool) {
        self.role = role
        self.children = children
        self.hasShareKey = hasShareKey
    }
}

public struct SharedHighlightPlay: Codable, Sendable {
    public let start: Double
    public let end: Double
    public let players: [String]
    public let activity: [ReelActivityCue]
    public let playerCard: MontagePlayerCard?
    public let angleCues: [MontageAngleCue]?

    public init(start: Double, end: Double, players: [String], activity: [ReelActivityCue],
                playerCard: MontagePlayerCard? = nil, angleCues: [MontageAngleCue]? = nil) {
        self.start = start
        self.end = end
        self.players = players
        self.activity = activity
        self.playerCard = playerCard
        self.angleCues = angleCues
    }
}

/// Paths and raw recording metadata stay on the instance that owns the export.
public struct SharedHighlight: Codable, Sendable {
    public let recordingID: UUID
    public let recordingFingerprint: String
    public let reelID: UUID
    public let recordedAt: Date
    public let title: String
    public let duration: Double
    public let bytes: Int64
    public let sha256: String
    public let plays: [SharedHighlightPlay]
    public let presentation: ReelPresentation?

    public init(recordingID: UUID, recordingFingerprint: String, reelID: UUID, recordedAt: Date, title: String,
                duration: Double, bytes: Int64, sha256: String, plays: [SharedHighlightPlay],
                presentation: ReelPresentation? = nil) {
        self.recordingID = recordingID
        self.recordingFingerprint = recordingFingerprint
        self.reelID = reelID
        self.recordedAt = recordedAt
        self.title = title
        self.duration = duration
        self.bytes = bytes
        self.sha256 = sha256
        self.plays = plays
        self.presentation = presentation
    }
}

public struct SharedHighlightSession: Codable, Sendable {
    public let pending: Bool
    public let highlights: [SharedHighlight]

    public init(pending: Bool, highlights: [SharedHighlight]) {
        self.pending = pending
        self.highlights = highlights
    }
}

public struct ChildMontageMedia: Codable, Sendable, Equatable {
    public let instanceID: UUID
    public let name: String
    public let duration: Double
    public let bytes: Int64
    public let sha256: String
    public let presentation: ReelPresentation?

    public init(instanceID: UUID, name: String, duration: Double, bytes: Int64, sha256: String,
                presentation: ReelPresentation? = nil) {
        self.instanceID = instanceID
        self.name = name
        self.duration = duration
        self.bytes = bytes
        self.sha256 = sha256
        self.presentation = presentation
    }
}
