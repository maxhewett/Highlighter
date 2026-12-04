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
public struct PhoneAccessConfiguration: Codable, Sendable {
    public var enabled: Bool?
    public let address: String
    public let port: Int
    public var requireAuthentication: Bool?
    public let certificatePath: String?
    public let privateKeyPath: String?
    public let passwordPath: String?
    public let trustProfilePath: String?

    public var accessEnabled: Bool { enabled != false }
    public var authenticationRequired: Bool { requireAuthentication ?? false }
    public var url: String { "\(authenticationRequired ? "https" : "http")://\(address):\(port)" }

    public static func isPrivateIPv4(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        let octets = parts.compactMap { UInt8($0) }
        guard parts.count == 4, octets.count == 4, octets.map(String.init).joined(separator: ".") == value else { return false }
        return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1])) || (octets[0] == 192 && octets[1] == 168)
    }

    public func validate(localPort: Int) throws {
        guard Self.isPrivateIPv4(address), (1024...65535).contains(port), port != localPort else {
            throw PlatformError.invalid("Phone access needs a private LAN IPv4 address and a separate port.")
        }
        let paths = [certificatePath, privateKeyPath, passwordPath, trustProfilePath].compactMap { $0 }
        guard paths.allSatisfy({
            $0.hasPrefix("/") && !$0.utf8.contains(0)
        }) else { throw PlatformError.invalid("Phone access files must have absolute paths.") }
        if authenticationRequired, certificatePath == nil || privateKeyPath == nil || passwordPath == nil {
            throw PlatformError.invalid("Access-code mode requires a certificate, private key and password file.")
        }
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
    public var linkedGameMode: String?
    public var rankedPlayers: [RankedPlayerSnapshot]?
    public var gameMode: String? { linkedGameMode ?? detectedGameMode }
    public init(id: UUID = UUID(), path: String, folder: WatchedFolder, fingerprint: String, fileSize: Int64, modified: Double) {
        self.id = id; title = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent; filename = URL(fileURLWithPath: path).lastPathComponent; sourcePath = path
        folderID = folder.id; game = folder.game; player = folder.player; self.fingerprint = fingerprint; self.fileSize = fileSize; sourceModified = modified
        importedAt = Date(); recordedAt = Date(timeIntervalSince1970: modified); state = .queued; thumbnail = false; favorite = false
    }
}
public enum JobState: String, Codable, Sendable { case queued, running, completed, failed, cancelled }
public enum JobType: String, Codable, Sendable { case mediaImport, highlightReel, dailyMontage }
public enum ReelOutcome: String, Codable, Sendable { case exported, noEligibleCues }
public struct PersistentJob: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID; public var recordingID: UUID?; public var type: JobType; public var state: JobState; public var progress: Double; public var priority: Int
    public var createdAt: Date; public var startedAt: Date?; public var completedAt: Date?; public var error: String?; public var retryCount: Int
    public var scanRange: ScanRange?
    public var analysisSourceID: UUID?
    public var reelOutcome: ReelOutcome?
    public var reelPosterTime: Double?
    public var reelTitle: String?
    public var highlightCounts: HighlightCounts?
    public var montageRequest: DailyMontageRequest?
    public var reelProgress: ReelProcessingProgress?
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
public struct ServerStatus: Codable, Sendable {
    public var name = "Highlighter"
    public var version = "1.0.3"
    public var phase = "Release"
    public var localOnly: Bool
    public var phoneURL: String?
    public var canManageSettings: Bool?

    public init(localOnly: Bool = true, phoneURL: String? = nil, canManageSettings: Bool? = nil) {
        self.localOnly = localOnly
        self.phoneURL = phoneURL
        self.canManageSettings = canManageSettings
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
