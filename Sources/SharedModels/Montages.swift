import Foundation

public enum MontageDateBasis: String, Codable, Sendable {
    case recorded, imported
}

public enum MontageTransition: String, Codable, Sendable {
    case cut, crossfade, slide, stinger
}

public struct DailyMontageRequest: Codable, Sendable, Equatable {
    public let day: String
    public let timeZone: String
    public let dateBasis: MontageDateBasis
    public let transition: MontageTransition
    public let transitionSeconds: Double
    public let title: String?
    public let maxSeconds: Int
    public let cueOverlays: Bool?
    public let players: [String]?

    public init(day: String, timeZone: String, dateBasis: MontageDateBasis, transition: MontageTransition,
                transitionSeconds: Double, title: String?, maxSeconds: Int, cueOverlays: Bool? = nil,
                players: [String]? = nil) {
        self.day = day
        self.timeZone = timeZone
        self.dateBasis = dateBasis
        self.transition = transition
        self.transitionSeconds = transitionSeconds
        self.title = title
        self.maxSeconds = maxSeconds
        self.cueOverlays = cueOverlays
        self.players = players
    }

    public func validated() throws -> (request: DailyMontageRequest, window: DateInterval) {
        guard let zone = TimeZone(identifier: timeZone) else {
            throw PlatformError.invalid("Choose a valid time zone.")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: day), formatter.string(from: date) == day,
              let window = calendar.dateInterval(of: .day, for: date) else {
            throw PlatformError.invalid("Choose a valid calendar date.")
        }
        guard (15...180).contains(maxSeconds), transition == .cut || (0.15...1).contains(transitionSeconds) else {
            throw PlatformError.invalid("Choose a reel length from 15 to 180 seconds and a transition from 0.15 to 1 second.")
        }
        let cleanTitle = title?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard (cleanTitle?.count ?? 0) <= 72, (cleanTitle?.utf8.count ?? 0) <= 288,
              cleanTitle?.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) != true else {
            throw PlatformError.invalid("Use up to 72 characters of plain title text.")
        }
        let handles = try WatchRoster.handles(players ?? [])
        return (DailyMontageRequest(
            day: day, timeZone: timeZone, dateBasis: dateBasis, transition: transition,
            transitionSeconds: transition == .cut ? 0 : transitionSeconds,
            title: cleanTitle?.isEmpty == false ? cleanTitle : nil, maxSeconds: maxSeconds, cueOverlays: cueOverlays,
            players: handles.isEmpty ? nil : handles
        ), window)
    }
}

public struct MontageSource: Sendable {
    public let recording: Recording
    public let report: ReelReport

    public init(recording: Recording, report: ReelReport) {
        self.recording = recording
        self.report = report
    }
}

public struct MontageClip: Codable, Sendable, Equatable {
    public let recordingID: UUID
    public let sourceFingerprint: String
    public let sourceReelID: UUID
    public let recordingTitle: String
    public let start: Double
    public let end: Double
    public let caption: ReelCaption?
    public let activity: [ReelActivityCue]?
    public var duration: Double { end - start }

    public init(recordingID: UUID, sourceFingerprint: String, sourceReelID: UUID, recordingTitle: String,
                start: Double, end: Double, caption: ReelCaption? = nil, activity: [ReelActivityCue]? = nil) {
        self.recordingID = recordingID
        self.sourceFingerprint = sourceFingerprint
        self.sourceReelID = sourceReelID
        self.recordingTitle = recordingTitle
        self.start = start
        self.end = end
        self.caption = caption
        self.activity = activity
    }
}

public struct DailyMontagePlan: Codable, Sendable, Equatable {
    public let request: DailyMontageRequest
    public let clips: [MontageClip]

    public init(request: DailyMontageRequest, clips: [MontageClip]) {
        self.request = request
        self.clips = clips
    }
}

public struct MontageReport: Codable, Sendable {
    public let jobID: UUID
    public let plan: DailyMontagePlan
    public let artifact: ReelArtifact

    public init(jobID: UUID, plan: DailyMontagePlan, artifact: ReelArtifact) {
        self.jobID = jobID
        self.plan = plan
        self.artifact = artifact
    }
}
