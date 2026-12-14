import Foundation

public struct DiagnosticEntry: Codable, Sendable, Identifiable {
    public enum Area: String, Codable, Sendable { case processing, folders, publishing, instances, server }
    public enum Level: String, Codable, Sendable { case info, warning, error }
    public let id: UUID
    public let time: Date
    public let area: Area
    public let level: Level
    public let reference: String?
    public let message: String

    public init(area: Area, level: Level, reference: String? = nil, message: String, time: Date = Date()) {
        id = UUID()
        self.time = time
        self.area = area
        self.level = level
        self.reference = reference
        self.message = Self.redact(message)
    }

    public static func redact(_ value: String) -> String {
        let patterns = [
            #"(?i)https?://[^\s/]+/api(?:/v\d+)?/webhooks/[^\s]+"#,
            #"(?i)\b(?:Bearer\s+|hl_peer_|ftk_)[A-Za-z0-9._~+/=-]+"#,
            #"(?i)https?://[^/\s]+:[^@\s]+@[^/\s]+"#,
        ]
        var text = value
        for pattern in patterns { text = text.replacingOccurrences(of: pattern, with: "[redacted]", options: .regularExpression) }
        return String(text.prefix(3_000))
    }

    public static func supportMessage(_ message: String, hiding paths: [String]) -> String {
        var text = message
        for path in paths.sorted(by: { $0.count > $1.count }) where !path.isEmpty && path != "/" {
            text = text.replacingOccurrences(of: path, with: "[local path]")
        }
        return redact(text)
    }

    public func forSupport(hiding paths: [String]) -> DiagnosticEntry {
        DiagnosticEntry(id: id, time: time, area: area, level: level, reference: reference,
                        message: Self.supportMessage(message, hiding: paths))
    }

    private init(id: UUID, time: Date, area: Area, level: Level, reference: String?, message: String) {
        self.id = id; self.time = time; self.area = area; self.level = level
        self.reference = reference; self.message = message
    }
}

public struct TroubleshootingJob: Codable, Sendable, Identifiable {
    public let id: UUID
    public let recordingID: UUID?
    public let type: JobType
    public let state: JobState
    public let createdAt: Date
    public let startedAt: Date?
    public let completedAt: Date?
    public let progressUpdatedAt: Date?
    public let progress: Double
    public let phase: ReelProcessingProgress.Phase?
    public let phaseFraction: Double?
    public let frameTime: Double?
    public let error: String?
    public let retryCount: Int
    public let renderReady: Bool?

    public init(_ job: PersistentJob, hiding paths: [String]) {
        id = job.id
        recordingID = job.recordingID
        type = job.type
        state = job.state
        createdAt = job.createdAt
        startedAt = job.startedAt
        completedAt = job.completedAt
        progressUpdatedAt = job.progressUpdatedAt
        progress = job.progress
        phase = job.reelProgress?.phase
        phaseFraction = job.reelProgress?.fraction
        frameTime = job.reelProgress?.previewTime
        error = job.error.map { DiagnosticEntry.supportMessage($0, hiding: paths) }
        retryCount = job.retryCount
        renderReady = job.renderReady
    }
}

public struct TroubleshootingFolder: Codable, Sendable, Identifiable {
    public let id: String
    public let state: FolderScanState
    public let lastScanAt: Date?
    public let waitingForStability: Int
    public let issueCount: Int

    public init(_ status: FolderScanStatus) {
        id = status.folder.id
        state = status.state
        lastScanAt = status.lastScanAt
        waitingForStability = status.waitingForStability
        issueCount = status.issues.count
    }
}

public struct InstanceTroubleshooting: Codable, Sendable {
    public let version: String
    public let role: InstanceRole
    public let capturedAt: Date
    public let workerJobID: UUID?
    public let queuedJobs: Int
    public let recentJobs: [TroubleshootingJob]
    public let folders: [TroubleshootingFolder]
    public let logs: [DiagnosticEntry]

    public init(role: InstanceRole, workerJobID: UUID?, queuedJobs: Int, recentJobs: [TroubleshootingJob],
                folders: [TroubleshootingFolder], logs: [DiagnosticEntry]) {
        version = HighlighterVersion.current
        self.role = role
        capturedAt = Date()
        self.workerJobID = workerJobID
        self.queuedJobs = queuedJobs
        self.recentJobs = recentJobs
        self.folders = folders
        self.logs = logs
    }
}

public struct ChildTroubleshooting: Codable, Sendable, Identifiable {
    public let id: UUID
    public let name: String
    public let status: InstanceTroubleshooting?
    public let detail: String?

    public init(child: InstanceChild, status: InstanceTroubleshooting? = nil, detail: String? = nil) {
        id = child.id
        name = child.name
        self.status = status
        self.detail = detail
    }
}

public struct TroubleshootingReport: Codable, Sendable {
    public let schemaVersion: Int
    public let local: InstanceTroubleshooting
    public let children: [ChildTroubleshooting]

    public init(local: InstanceTroubleshooting, children: [ChildTroubleshooting]) {
        schemaVersion = 1
        self.local = local
        self.children = children
    }
}
