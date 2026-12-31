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

public struct SharedRecording: Codable, Sendable, Identifiable {
    public let id: UUID
    public let title: String
    public let recordedAt: Date
    public let duration: Double?
    public let state: RecordingState
    public let highlightState: JobState?
    public let highlightOutcome: ReelOutcome?
    public let canRecheck: Bool
    public let thumbnail: Bool?

    public init(recording: Recording, highlight: PersistentJob?) {
        id = recording.id
        title = String(recording.displayTitle.prefix(160))
        recordedAt = recording.recordedAt
        duration = recording.metadata?.duration
        state = recording.state
        highlightState = highlight?.state
        highlightOutcome = highlight?.reelOutcome
        thumbnail = recording.thumbnail
        canRecheck = recording.state == .ready && recording.metadata != nil && recording.game == "the-finals" &&
            recording.highlightProcessingSkipped != true
    }
}

public struct SharedRecordingPage: Codable, Sendable {
    public let recordings: [SharedRecording]
    public let next: UUID?

    public init(recordings: [SharedRecording], next: UUID?) {
        self.recordings = recordings
        self.next = next
    }
}

public struct SharedRecordingDetail: Codable, Sendable {
    public let recording: SharedRecording
    public let job: TroubleshootingJob?
    public let highlightID: UUID?
    public let logs: [DiagnosticEntry]

    public init(recording: SharedRecording, job: TroubleshootingJob?, highlightID: UUID?, logs: [DiagnosticEntry]) {
        self.recording = recording
        self.job = job
        self.highlightID = highlightID
        self.logs = logs
    }
}

public enum SharedJobAction: String, Codable, Sendable { case cancel, retry }

public struct ChildRecordingPage: Codable, Sendable {
    public let child: InstanceChild
    public let page: SharedRecordingPage?
    public let detail: String?

    public init(child: InstanceChild, page: SharedRecordingPage? = nil, detail: String? = nil) {
        self.child = child
        self.page = page
        self.detail = detail
    }
}

public struct RecordingRecheckDay: Codable, Sendable {
    public let day: String
    public let timeZone: String

    public init(day: String, timeZone: String) { self.day = day; self.timeZone = timeZone }

    public func window() throws -> DateInterval {
        guard let zone = TimeZone(identifier: timeZone) else { throw PlatformError.invalid("Choose a valid time zone.") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return try MontageClock.dayInterval(day, in: calendar)
    }
}

public struct RecordingRecheckResult: Codable, Sendable {
    public var queued = 0
    public var alreadyQueued = 0
    public var skipped = 0
    public var unavailable = 0

    public init() {}
}

public struct SharedHighlightPlay: Codable, Sendable {
    public let start: Double
    public let end: Double
    public let players: [String]
    public let activity: [ReelActivityCue]
    public let playerCard: MontagePlayerCard?
    public let angleCues: [MontageAngleCue]?
    public let angleObservations: [RecordingAngleObservation]?
    public let capturedAt: Date?
    public let arena: ReelArena?

    public init(start: Double, end: Double, players: [String], activity: [ReelActivityCue],
                playerCard: MontagePlayerCard? = nil, angleCues: [MontageAngleCue]? = nil,
                angleObservations: [RecordingAngleObservation]? = nil, capturedAt: Date? = nil, arena: ReelArena? = nil) {
        self.start = start
        self.end = end
        self.players = players
        self.activity = activity
        self.playerCard = playerCard
        self.angleCues = angleCues
        self.angleObservations = angleObservations
        self.capturedAt = capturedAt
        self.arena = arena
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
    public let graphicsVersion: Int?

    public init(recordingID: UUID, recordingFingerprint: String, reelID: UUID, recordedAt: Date, title: String,
                duration: Double, bytes: Int64, sha256: String, plays: [SharedHighlightPlay],
                presentation: ReelPresentation? = nil, graphicsVersion: Int? = nil) {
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
        self.graphicsVersion = graphicsVersion
    }
}

public struct SharedHighlightSession: Codable, Sendable {
    public let pending: Bool
    public let highlights: [SharedHighlight]
    public let recordingAngles: [SharedRecordingAngles]?

    public init(pending: Bool, highlights: [SharedHighlight], recordingAngles: [SharedRecordingAngles]? = nil) {
        self.pending = pending
        self.highlights = highlights
        self.recordingAngles = recordingAngles
    }
}

public struct SharedRecordingAngles: Codable, Sendable {
    public let recordingID: UUID
    public let recordingFingerprint: String
    public let analysisID: UUID
    public let title: String
    public let range: ScanRange
    public let duration: Double
    public let playerCard: MontagePlayerCard
    public let cues: [MontageAngleCue]
    public let captureClock: RecordingMatchClock?
    public let observations: [RecordingAngleObservation]?

    public init(recordingID: UUID, recordingFingerprint: String, analysisID: UUID, title: String, range: ScanRange,
                duration: Double, playerCard: MontagePlayerCard, cues: [MontageAngleCue],
                captureClock: RecordingMatchClock? = nil, observations: [RecordingAngleObservation]? = nil) {
        self.recordingID = recordingID
        self.recordingFingerprint = recordingFingerprint
        self.analysisID = analysisID
        self.title = title
        self.range = range
        self.duration = duration
        self.playerCard = playerCard
        self.cues = cues
        self.captureClock = captureClock
        self.observations = observations
    }
}

public struct RecordingAngleObservation: Codable, Sendable, Equatable {
    public let time: Double
    public let kind: HUDCueKind
    public let player: String
    public let target: String
    public let clock: Int?
    public let cashGain: Int?
    public let displayTime: Double?

    public init?(cue: HUDCue, displayTime: Double? = nil) {
        guard cue.suitableForReel, cue.perspective == .firstPerson, let player = cue.player, WatchRoster.handle(player) != nil,
              cue.kind == .elimination || cue.kind == .assist || cue.kind.isObjective else { return nil }
        let raw = (cue.kind == .elimination ? cue.eliminationTarget : cue.assistTarget) ?? ""
        let target = raw.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        time = cue.firstSeen
        kind = cue.kind
        self.player = player
        self.target = target.count >= 3 ? String(target.prefix(80)) : ""
        clock = cue.roundSecondsRemaining
        cashGain = cue.cashGain
        self.displayTime = displayTime
    }

    public func angle(in timeline: [RecordingMatchSpan], displayTime: Double) -> MontageAngleCue? {
        guard target.count >= 3 || clock != nil || (cashGain ?? 0) > 0, let handle = WatchRoster.handle(player) else { return nil }
        let matches = timeline.filter {
            time >= $0.range.start && time < $0.range.end && WatchRoster.handle($0.embarkID) == handle
        }
        guard matches.count == 1, let match = matches.first else { return nil }
        let absolute = match.captureStart.addingTimeInterval(time)
        let rounds = match.rounds.filter { absolute >= $0.startedAt && absolute < $0.endedAt }
        return MontageAngleCue(matchID: match.id, roundID: rounds.count == 1 ? rounds[0].id : nil, captureTime: absolute,
                               time: displayTime, target: target, kind: kind, roundSecondsRemaining: clock, cashGain: cashGain)
    }
}

public struct ChildMontageRecording: Codable, Sendable, Equatable {
    public let instanceID: UUID
    public let name: String
    public let duration: Double

    public init(instanceID: UUID, name: String, duration: Double) {
        self.instanceID = instanceID
        self.name = name
        self.duration = duration
    }
}

public struct ChildMontageMedia: Codable, Sendable, Equatable {
    public let instanceID: UUID
    public let name: String
    public let duration: Double
    public let bytes: Int64
    public let sha256: String
    public let presentation: ReelPresentation?
    public let graphicsVersion: Int?

    public init(instanceID: UUID, name: String, duration: Double, bytes: Int64, sha256: String,
                presentation: ReelPresentation? = nil, graphicsVersion: Int? = nil) {
        self.instanceID = instanceID
        self.name = name
        self.duration = duration
        self.bytes = bytes
        self.sha256 = sha256
        self.presentation = presentation
        self.graphicsVersion = graphicsVersion
    }
}

/// Versioned task commands used by the existing paired SwiftBot and instance transports.
public enum InstanceTaskAction: String, Codable, Sendable {
    case status, scan, targets, recordings, coach, sample, reel, job, post, delivery, estimate, approve, decline, catalog, shareReview, coachingVideo
    public var requiresWrite: Bool { [.scan, .coach, .sample, .reel, .post, .estimate, .approve, .decline, .shareReview, .coachingVideo].contains(self) }
}

public enum InstanceTaskCatalog: String, Codable, Sendable {
    case activity, posts, reels, localReviews
}

public struct InstanceTaskSelection: Codable, Sendable {
    public let targetID: UUID?
    public let recordingIDs: [UUID]?
    public let day: String?
    public let throughDay: String?
    public let timeZone: String?
    public let cadence: ReelCadence?
    public let jobID: UUID?
    public let deliveryID: String?
    public let confirm: Bool?
    public let reviewIDs: [UUID]?
    public let quoteID: UUID?
    public let model: String?
    public let range: ScanRange?
    public let visual: Bool?
    public let catalog: InstanceTaskCatalog?
    public let page: Int?
    public let engine: CoachingReviewEngine?
    public let renderVideo: Bool?
}

public struct InstanceTaskCommand: Codable, Sendable {
    public let action: InstanceTaskAction
    public let selection: InstanceTaskSelection?
    public init(action: InstanceTaskAction, selection: InstanceTaskSelection? = nil) {
        self.action = action; self.selection = selection
    }
}

public struct InstanceTaskTarget: Codable, Sendable {
    public let id: UUID?
    public let name: String
    public init(id: UUID?, name: String) { self.id = id; self.name = name }
}

public struct InstanceTaskRecording: Codable, Sendable {
    public let id: UUID
    public let title: String
    public let recordedAt: Date
    public let player: String
    public init(_ recording: Recording) { id = recording.id; title = recording.displayTitle; recordedAt = recording.recordedAt; player = recording.player }
}

public struct InstanceTaskJob: Codable, Sendable {
    public let id: UUID
    public let type: JobType
    public let state: JobState
    public let progress: Double
    public let error: String?
    public let title: String?
    public let player: String?
    public let recordedAt: Date?
    public let publishable: Bool?
    public let visualReview: Bool?
    public let recordingID: UUID?
    public let localReviewID: UUID?
    public let canRenderVideo: Bool?
    public init(_ job: PersistentJob, title: String? = nil, player: String? = nil, recordedAt: Date? = nil,
                publishable: Bool? = nil, visualReview: Bool? = nil, recordingID: UUID? = nil, localReviewID: UUID? = nil,
                canRenderVideo: Bool? = nil) {
        id = job.id; type = job.type; state = job.state; progress = job.progress; error = job.error.map { String($0.prefix(300)) }
        self.title = title ?? job.reelTitle ?? job.montageRequest?.title ?? job.montageRequest?.defaultTitle
        self.player = player; self.recordedAt = recordedAt ?? job.createdAt
        self.publishable = publishable; self.visualReview = visualReview
        self.recordingID = recordingID ?? job.recordingID; self.localReviewID = localReviewID
        self.canRenderVideo = canRenderVideo
    }
}

public struct InstanceTaskReviewPost: Codable, Sendable {
    public let title: String
    public let body: String

    public init(review: CoachingReview) {
        title = String("\(review.player.isEmpty ? "Gameplay" : review.player) · Coaching review".prefix(256))
        var sections = [review.title, String(review.summary.prefix(1_000))]
        for (heading, items) in [("Strengths", review.strengths), ("Priorities", review.priorities), ("Practice", review.practice)] where !items.isEmpty {
            sections.append("**\(heading)**\n" + items.prefix(3).map { "• " + String($0.prefix(180)) }.joined(separator: "\n"))
        }
        sections.append("Reviewed saved HUD evidence and selected frames. \(review.model).")
        body = String(sections.joined(separator: "\n\n").prefix(3_800))
    }

    public init(external: CoachingExternalReview) {
        title = "Coaching review · \(external.model ?? "External model")"
        body = String(external.response.prefix(3_800))
    }
}

public struct InstanceTaskResult: Codable, Sendable {
    public let message: String
    public let targets: [InstanceTaskTarget]?
    public let recordings: [InstanceTaskRecording]?
    public let jobs: [InstanceTaskJob]?
    public let reviewSummary: String?
    public let deliveryID: String?
    public let deliveryState: String?
    public let estimate: CoachingExternalEstimate?
    public let nextPage: Int?
    public let reviewPost: InstanceTaskReviewPost?
    public init(message: String, targets: [InstanceTaskTarget]? = nil, recordings: [InstanceTaskRecording]? = nil,
                jobs: [InstanceTaskJob]? = nil, reviewSummary: String? = nil, deliveryID: String? = nil, deliveryState: String? = nil,
                estimate: CoachingExternalEstimate? = nil, nextPage: Int? = nil, reviewPost: InstanceTaskReviewPost? = nil) {
        self.message = message; self.targets = targets; self.recordings = recordings; self.jobs = jobs
        self.reviewSummary = reviewSummary; self.deliveryID = deliveryID; self.deliveryState = deliveryState
        self.estimate = estimate; self.nextPage = nextPage; self.reviewPost = reviewPost
    }
}
