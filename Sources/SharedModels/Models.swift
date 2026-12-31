import Foundation

public enum JSONCoding {
    public static func encoder() -> JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e }
    public static func decoder() -> JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}
public struct WatchedFolder: Codable, Sendable, Identifiable, Equatable {
    public var id: String; public var path: String; public var game: String; public var player: String
    public var paused: Bool?
    public var includeSubfolders: Bool?
    public init(id: String, path: String, game: String = "the-finals", player: String = "Local player", paused: Bool? = nil,
                includeSubfolders: Bool? = nil) {
        self.id = id; self.path = path; self.game = game; self.player = player; self.paused = paused
        self.includeSubfolders = includeSubfolders
    }
}
public struct AddWatchedFolder: Codable, Sendable {
    public let path: String
    public let game: String
    public let player: String
    public let includeSubfolders: Bool?
    public init(path: String, game: String, player: String, includeSubfolders: Bool? = nil) {
        self.path = path; self.game = game; self.player = player; self.includeSubfolders = includeSubfolders
    }
}
public enum FolderScanState: String, Codable, Sendable {
    case waiting, watching, paused, offline, partial
}
public struct FolderScanStatus: Codable, Sendable {
    public let folder: WatchedFolder
    public let state: FolderScanState
    public let lastScanAt: Date?
    public let waitingForStability: Int
    public let issues: [String]
    public init(folder: WatchedFolder, state: FolderScanState, lastScanAt: Date? = nil,
                waitingForStability: Int = 0, issues: [String] = []) {
        self.folder = folder; self.state = state; self.lastScanAt = lastScanAt
        self.waitingForStability = waitingForStability; self.issues = issues
    }
}
public struct FolderMonitor: Codable, Sendable {
    public let folders: [FolderScanStatus]
    public let stabilitySeconds: Double
    public let scanIntervalSeconds: Double
    public let automaticHighlights: Bool
    public init(folders: [FolderScanStatus], stabilitySeconds: Double, scanIntervalSeconds: Double, automaticHighlights: Bool) {
        self.folders = folders; self.stabilitySeconds = stabilitySeconds
        self.scanIntervalSeconds = scanIntervalSeconds; self.automaticHighlights = automaticHighlights
    }
}
public struct FolderProcessingSettings: Codable, Sendable {
    public var stabilitySeconds: Double
    public var scanIntervalSeconds: Double
    public var automaticHighlights: Bool

    public init(stabilitySeconds: Double = 30, scanIntervalSeconds: Double = 15, automaticHighlights: Bool = true) {
        self.stabilitySeconds = stabilitySeconds; self.scanIntervalSeconds = scanIntervalSeconds
        self.automaticHighlights = automaticHighlights
    }

    public func validated() throws -> Self {
        guard (1...3600).contains(stabilitySeconds), (1...3600).contains(scanIntervalSeconds) else {
            throw PlatformError.invalid("Use between 1 and 3,600 seconds for both folder scan timings.")
        }
        return self
    }
}
public struct PhoneAccessConfiguration: Codable, Sendable {
    public var enabled: Bool?
    public let address: String
    public let port: Int
    public var requireAuthentication: Bool?
    public let certificatePath: String?
    public let privateKeyPath: String?
    public let passwordPath: String?
    public let trustProfilePath: String?
    public let passkeyHost: String?
    public let proxyHostname: String?
    public var automaticAddress: Bool?
    public var trustedAdministration: Bool?

    public var accessEnabled: Bool { enabled != false }
    public var authenticationRequired: Bool { requireAuthentication ?? false }
    public var allowsAdministration: Bool { authenticationRequired || trustedAdministration != false }
    public var url: String { "\(authenticationRequired ? "https" : "http")://\(address):\(port)" }

    public static func isPrivateIPv4(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        let octets = parts.compactMap { UInt8($0) }
        guard parts.count == 4, octets.count == 4, octets.map(String.init).joined(separator: ".") == value else { return false }
        return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1])) || (octets[0] == 192 && octets[1] == 168)
    }

    public static func isTrustedPeer(_ address: String) -> Bool {
        let ipv4 = address.hasPrefix("::ffff:") ? String(address.dropFirst(7)) : address
        let parts = ipv4.split(separator: ".").compactMap { UInt8($0) }
        return isPrivateIPv4(ipv4) || ipv4 == "127.0.0.1"
            || (parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
                && parts.map(String.init).joined(separator: ".") == ipv4)
    }

    public init(address: String, port: Int, enabled: Bool? = nil, requireAuthentication: Bool? = nil,
                certificatePath: String? = nil, privateKeyPath: String? = nil, passwordPath: String? = nil,
                trustProfilePath: String? = nil, automaticAddress: Bool? = nil, trustedAdministration: Bool? = nil,
                passkeyHost: String? = nil, proxyHostname: String? = nil) {
        self.address = address; self.port = port; self.enabled = enabled
        self.requireAuthentication = requireAuthentication; self.certificatePath = certificatePath
        self.privateKeyPath = privateKeyPath; self.passwordPath = passwordPath; self.trustProfilePath = trustProfilePath
        self.automaticAddress = automaticAddress; self.trustedAdministration = trustedAdministration
        self.passkeyHost = passkeyHost?.lowercased()
        self.proxyHostname = proxyHostname?.lowercased()
    }

    public func validate(localPort: Int) throws {
        guard (Self.isPrivateIPv4(address) || (address == "auto" && !authenticationRequired)) else {
            throw PlatformError.invalid("Enter a private IPv4 address for the Mac, or leave it blank for Automatic. Use HTTPS hostname for a domain.")
        }
        guard (1024...65535).contains(port), port != localPort else {
            throw PlatformError.invalid("Choose a network port from 1024 to 65535 that differs from the Mac’s local port.")
        }
        let paths = [certificatePath, privateKeyPath, passwordPath, trustProfilePath].compactMap { $0 }
        guard paths.allSatisfy({
            $0.hasPrefix("/") && !$0.utf8.contains(0)
        }) else { throw PlatformError.invalid("Phone access files must have absolute paths.") }
        if authenticationRequired, certificatePath == nil || privateKeyPath == nil || passwordPath == nil {
            throw PlatformError.invalid("Access-code mode requires a certificate, private key and password file.")
        }
        if let passkeyHost, !Self.isPasskeyHostname(passkeyHost) {
            throw PlatformError.invalid("Use a DNS hostname in the HTTPS certificate for passkeys.")
        }
        if let proxyHostname {
            guard Self.isPasskeyHostname(proxyHostname) else {
                throw PlatformError.invalid("Enter a DNS hostname, such as highlighter.example.com.")
            }
            guard address == "auto", !authenticationRequired else {
                throw PlatformError.invalid("Use Automatic IP and a trusted network mode to add an HTTPS proxy on this Mac. The hostname itself will require sign-in.")
            }
        }
    }

    public static func isPasskeyHostname(_ hostname: String) -> Bool {
        let labels = hostname.split(separator: ".", omittingEmptySubsequences: false)
        return hostname.utf8.count <= 253 && labels.count >= 2 && labels.last?.utf8.contains(where: { (97...122).contains($0) }) == true &&
            labels.allSatisfy { label in
                (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                    label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
            }
    }
}

public struct NetworkAccessOptions: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var port: Int
    public var address: String?
    public var requireAuthentication: Bool
    public var trustedAdministration: Bool?
    public var proxyHostname: String?

    public init(enabled: Bool, port: Int = 8798, address: String? = nil, requireAuthentication: Bool = false,
                trustedAdministration: Bool? = nil, proxyHostname: String? = nil) {
        self.enabled = enabled; self.port = port; self.address = address
        self.requireAuthentication = requireAuthentication; self.trustedAdministration = trustedAdministration
        self.proxyHostname = proxyHostname
    }
}

public struct NetworkAccessStatus: Codable, Sendable {
    public let settings: NetworkAccessOptions
    public let urls: [String]
    public let httpsAvailable: Bool
    public let problem: String?
    public let applying: Bool?
    public let passkeyURL: String?

    public init(settings: NetworkAccessOptions, urls: [String], httpsAvailable: Bool, problem: String? = nil,
                applying: Bool? = nil, passkeyURL: String? = nil) {
        self.settings = settings; self.urls = urls; self.httpsAvailable = httpsAvailable; self.problem = problem
        self.applying = applying
        self.passkeyURL = passkeyURL
    }
}
public struct ServerConfiguration: Codable, Sendable {
    public var host: String = "127.0.0.1"
    public var port: Int = 8797
    public var storagePath: String = "./var"
    public var webRoot: String = "./WebUI/dist"
    public var watchedFolders: [WatchedFolder] = []
    public var stabilitySeconds: Double = 30
    public var scanIntervalSeconds: Double = 15
    public var automaticHighlights: Bool? = true
    public var ffprobePath: String? = "/opt/homebrew/bin/ffprobe"
    public var ffmpegPath: String? = "/opt/homebrew/bin/ffmpeg"
    public var phoneAccess: PhoneAccessConfiguration?
    public init() {}
    public func validate() throws {
        guard ["127.0.0.1", "::1", "localhost"].contains(host) else {
            throw PlatformError.invalid("The main listener must bind to loopback. Configure phone access separately.")
        }
        guard (1024...65535).contains(port), stabilitySeconds >= 1, scanIntervalSeconds >= 1 else { throw PlatformError.invalid("Invalid port or scan/stability interval") }
        guard Set(watchedFolders.map(\.id)).count == watchedFolders.count else { throw PlatformError.invalid("Watched-folder IDs must be unique") }
        for folder in watchedFolders { guard !folder.id.isEmpty, folder.path.hasPrefix("/"), folder.path != "/" else { throw PlatformError.invalid("Watched roots must be explicit absolute directories, excluding /") } }
        if let phoneAccess, phoneAccess.accessEnabled { try phoneAccess.validate(localPort: port) }
    }
}
public enum PlatformError: Error, LocalizedError, Sendable {
    case invalid(String), missing(String), media(String), database(String)
    public var errorDescription: String? { switch self { case .invalid(let s), .missing(let s), .media(let s), .database(let s): return s } }
}
public struct MediaMetadata: Codable, Sendable, Equatable {
    public var duration: Double; public var width: Int; public var height: Int; public var frameRate: Double
    public var codec: String; public var bitrate: Double; public var audioTracks: Int; public var creationDate: Date?; public var playbackCompatible: Bool
    public init(duration: Double, width: Int, height: Int, frameRate: Double, codec: String, bitrate: Double = 0, audioTracks: Int = 0, creationDate: Date? = nil, playbackCompatible: Bool = true) {
        self.duration = duration; self.width = width; self.height = height; self.frameRate = frameRate; self.codec = codec; self.bitrate = bitrate; self.audioTracks = audioTracks; self.creationDate = creationDate; self.playbackCompatible = playbackCompatible
    }
}
public enum RecordingState: String, Codable, Sendable { case queued, processing, ready, failed }
public struct Recording: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID; public var title: String; public var filename: String; public var sourcePath: String
    public var folderID: String; public var game: String; public var player: String; public var fingerprint: String
    public var fileSize: Int64; public var sourceModified: Double; public var importedAt: Date; public var recordedAt: Date
    public var state: RecordingState; public var metadata: MediaMetadata?; public var thumbnail: Bool; public var error: String?; public var favorite: Bool
    public var detectedGameMode: String?
    public var detectedEliminations: Int?
    public var usesCustomTitle: Bool?
    public var linkedGameMode: String?
    public var rankedPlayers: [RankedPlayerSnapshot]?
    public var loadoutSightings: [LoadoutSighting]?
    public var highlightProcessingSkipped: Bool?
    public var gameMode: String? { linkedGameMode ?? detectedGameMode }
    public var hasCustomTitle: Bool { usesCustomTitle == true || title != (filename as NSString).deletingPathExtension }
    public var displayTitle: String {
        if hasCustomTitle { return title }
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_NZ")
        date.dateFormat = "d MMM yyyy"
        var parts = [gameMode ?? (game == "the-finals" ? "THE FINALS" : "Recording"), date.string(from: recordedAt)]
        if let detectedEliminations {
            parts.append("\(detectedEliminations) detected \(detectedEliminations == 1 ? "kill" : "kills")")
        }
        return parts.joined(separator: " · ")
    }
    public init(id: UUID = UUID(), path: String, folder: WatchedFolder, fingerprint: String, fileSize: Int64, modified: Double) {
        self.id = id; title = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent; filename = URL(fileURLWithPath: path).lastPathComponent; sourcePath = path
        folderID = folder.id; game = folder.game; player = folder.player; self.fingerprint = fingerprint; self.fileSize = fileSize; sourceModified = modified
        importedAt = Date(); recordedAt = Date(timeIntervalSince1970: modified); state = .queued; thumbnail = false; favorite = false
    }
}
public enum JobState: String, Codable, Sendable { case queued, running, completed, failed, cancelled }
public enum JobType: String, Codable, Sendable { case mediaImport, highlightReel, dailyMontage, coachingReview, coachingExternal, coachingVideo, voiceScan }
public enum ReelOutcome: String, Codable, Sendable { case exported, noEligibleCues }
public struct PersistentJob: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID; public var recordingID: UUID?; public var type: JobType; public var state: JobState; public var progress: Double; public var priority: Int
    public var createdAt: Date; public var startedAt: Date?; public var completedAt: Date?; public var error: String?; public var retryCount: Int
    public var scanRange: ScanRange?
    public var coachingFrameTimes: [Double]?
    public var coachingVideoRequested: Bool?
    public var coachingReviewID: UUID?
    /// How many voices to look for, when someone corrected the automatic count.
    public var expectedVoices: Int?
    public var analysisSourceID: UUID?
    public var reelOutcome: ReelOutcome?
    public var reelPosterTime: Double?
    public var reelTitle: String?
    public var highlightCounts: HighlightCounts?
    public var montageRequest: DailyMontageRequest?
    public var montageRebuild: Bool?
    public var reelProgress: ReelProcessingProgress?
    public var progressUpdatedAt: Date?
    public var renderReady: Bool?
    public var highlightSelection: HighlightSelection?
    public var reelRemovedAt: Date?
    public init(recordingID: UUID?, priority: Int = 0, type: JobType = .mediaImport, scanRange: ScanRange? = nil) {
        id = UUID(); self.recordingID = recordingID; self.type = type; state = .queued; progress = 0
        self.priority = priority; createdAt = Date(); retryCount = 0; self.scanRange = scanRange
    }
}
public struct LibrarySnapshot: Codable, Sendable {
    public var recordings: [Recording]; public var jobs: [PersistentJob]; public var folders: [WatchedFolder]; public var scanErrors: [String]
    public init(recordings: [Recording], jobs: [PersistentJob], folders: [WatchedFolder], scanErrors: [String] = []) { self.recordings = recordings; self.jobs = jobs; self.folders = folders; self.scanErrors = scanErrors }
}
public enum HighlighterVersion {
    public static let current = "1.0.33"
}

public struct ServerStatus: Codable, Sendable {
    public var name = "Highlighter"
    public var version = HighlighterVersion.current
    public var phase = "Release"
    public var localOnly: Bool
    public var phoneURL: String?
    public var canManageSettings: Bool?
    public var instanceRole: InstanceRole?

    public init(localOnly: Bool = true, phoneURL: String? = nil, canManageSettings: Bool? = nil,
                instanceRole: InstanceRole? = nil) {
        self.localOnly = localOnly
        self.phoneURL = phoneURL
        self.canManageSettings = canManageSettings
        self.instanceRole = instanceRole
    }
}
public struct LibraryChange: Codable, Sendable { public var type: String; public var timestamp: Date; public init(type: String = "library.updated") { self.type = type; timestamp = Date() } }
public struct GameplayEvent: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID; public var kind: String; public var timestamp: Double; public var confidence: Double; public var evidence: String
    public init(id: UUID = UUID(), kind: String, timestamp: Double, confidence: Double, evidence: String = "") { self.id = id; self.kind = kind; self.timestamp = timestamp; self.confidence = confidence; self.evidence = evidence }
}
public struct VirtualClip: Codable, Sendable, Equatable {
    public var start: Double; public var end: Double; public var score: Double; public var events: [GameplayEvent]
    public init(start: Double, end: Double, score: Double, events: [GameplayEvent]) { self.start = start; self.end = end; self.score = score; self.events = events }
}
