import Foundation

public enum MontageDateBasis: String, Codable, Sendable {
    case recorded, imported
}

public enum MontageTransition: String, Codable, Sendable {
    case cut, crossfade, slide, stinger
}

enum MontageClock {
    static func dayInterval(_ value: String, in calendar: Calendar) throws -> DateInterval {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        guard value.utf8.count == 10, let date = formatter.date(from: value),
              formatter.string(from: date) == value,
              let interval = calendar.dateInterval(of: .day, for: date) else {
            throw PlatformError.invalid("Choose a valid calendar date.")
        }
        return interval
    }

    static func parse(_ time: String) -> (hour: Int, minute: Int)? {
        let pieces = time.split(separator: ":", omittingEmptySubsequences: false)
        guard pieces.count == 2, pieces.allSatisfy({ $0.utf8.count == 2 && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let hour = Int(pieces[0]), let minute = Int(pieces[1]), (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return (hour, minute)
    }

    static func date(_ time: String, on day: Date, in calendar: Calendar) -> Date? {
        guard let clock = parse(time),
              let date = calendar.date(bySettingHour: clock.hour, minute: clock.minute, second: 0, of: day,
                                       matchingPolicy: .nextTime, repeatedTimePolicy: .first),
              calendar.isDate(date, inSameDayAs: day) else { return nil }
        return date
    }
}

public struct DailyMontageRequest: Codable, Sendable, Equatable {
    public static let openingSeconds = 1.25
    public static let closingSeconds = 0.70
    public let day: String
    public let throughDay: String?
    public let fromTime: String?
    public let throughTime: String?
    public let timeZone: String
    public let dateBasis: MontageDateBasis
    public let transition: MontageTransition
    public let transitionSeconds: Double
    public let title: String?
    public let maxSeconds: Int
    public let cueOverlays: Bool?
    public let players: [String]?
    public let includeChildren: Bool?

    public var dateLabel: String {
        if let fromTime, let throughTime { return "\(day) \(fromTime) – \(throughDay ?? day) \(throughTime)" }
        return throughDay.map { "\(day) – \($0)" } ?? day
    }
    public var defaultTitle: String { "\(throughDay == nil ? "Daily Highlights" : "Highlights") · \(dateLabel)" }
    public var downloadName: String {
        throughDay.map { "highlights-\(day)-to-\($0)" } ?? "daily-highlights-\(day)"
    }

    public init(day: String, timeZone: String, dateBasis: MontageDateBasis, transition: MontageTransition,
                transitionSeconds: Double, title: String?, maxSeconds: Int, cueOverlays: Bool? = nil,
                players: [String]? = nil, throughDay: String? = nil, fromTime: String? = nil, throughTime: String? = nil,
                includeChildren: Bool? = nil) {
        self.day = day
        self.throughDay = throughDay
        self.fromTime = fromTime
        self.throughTime = throughTime
        self.timeZone = timeZone
        self.dateBasis = dateBasis
        self.transition = transition
        self.transitionSeconds = transitionSeconds
        self.title = title
        self.maxSeconds = maxSeconds
        self.cueOverlays = cueOverlays
        self.players = players
        self.includeChildren = includeChildren
    }

    public func validated() throws -> (request: DailyMontageRequest, window: DateInterval) {
        guard let zone = TimeZone(identifier: timeZone) else {
            throw PlatformError.invalid("Choose a valid time zone.")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let start = try MontageClock.dayInterval(day, in: calendar)
        let finish = try throughDay.map { try MontageClock.dayInterval($0, in: calendar) } ?? start
        guard finish.start >= start.start else { throw PlatformError.invalid("The end date must be on or after the start date.") }
        var window = DateInterval(start: start.start, end: finish.end)
        if fromTime != nil || throughTime != nil {
            guard let fromTime, let throughTime, let lower = MontageClock.date(fromTime, on: start.start, in: calendar),
                  let upper = MontageClock.date(throughTime, on: finish.start, in: calendar), lower < upper else {
                throw PlatformError.invalid("Choose a valid start time and a later end time.")
            }
            window = DateInterval(start: lower, end: upper)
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
            players: handles.isEmpty ? nil : handles, throughDay: throughDay == day ? nil : throughDay,
            fromTime: fromTime, throughTime: throughTime, includeChildren: includeChildren == false ? false : nil
        ), window)
    }
}

public struct MontageSource: Sendable {
    public let recording: Recording
    public let report: ReelReport
    public let sessionRange: ScanRange?

    public init(recording: Recording, report: ReelReport, sessionRange: ScanRange? = nil) {
        self.recording = recording
        self.report = report
        self.sessionRange = sessionRange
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
    public let streak: ReelStreak?
    public let child: ChildMontageMedia?
    public let childRecording: ChildMontageRecording?
    public var playerCard: MontagePlayerCard?
    public var angleCues: [MontageAngleCue]?
    public var alternateAngle: Bool?
    /// This shot continues the preceding shot on the same game timeline.
    public let cameraCut: Bool?
    public var arena: ReelArena?
    public var capturedAt: Date?
    public var contributorID: UUID? { child?.instanceID ?? childRecording?.instanceID }
    public var duration: Double { streak?.elapsed(at: end, from: start) ?? (end - start) }

    public init(recordingID: UUID, sourceFingerprint: String, sourceReelID: UUID, recordingTitle: String,
                start: Double, end: Double, caption: ReelCaption? = nil, activity: [ReelActivityCue]? = nil,
                streak: ReelStreak? = nil, child: ChildMontageMedia? = nil, playerCard: MontagePlayerCard? = nil,
                angleCues: [MontageAngleCue]? = nil, alternateAngle: Bool? = nil,
                childRecording: ChildMontageRecording? = nil, capturedAt: Date? = nil, cameraCut: Bool? = nil,
                arena: ReelArena? = nil) {
        self.recordingID = recordingID
        self.sourceFingerprint = sourceFingerprint
        self.sourceReelID = sourceReelID
        self.recordingTitle = recordingTitle
        self.start = start
        self.end = end
        self.caption = caption
        self.activity = activity
        self.streak = streak
        self.child = child
        self.childRecording = childRecording
        self.playerCard = playerCard
        self.angleCues = angleCues
        self.alternateAngle = alternateAngle
        self.cameraCut = cameraCut
        self.capturedAt = capturedAt
        self.arena = arena
    }
}

public struct MontagePlayerCard: Codable, Sendable, Equatable {
    public let name: String
    public let embarkID: String?
    public let rank: RankedPlayerSnapshot?
    public let matchRank: ReelMatchRank?

    public init(name: String, embarkID: String? = nil, rank: RankedPlayerSnapshot? = nil, matchRank: ReelMatchRank? = nil) {
        self.name = name
        self.embarkID = embarkID
        self.rank = rank
        self.matchRank = matchRank
    }
}

public struct MontageAngleCue: Codable, Sendable, Equatable {
    public let matchID: String
    public let roundID: String?
    public let captureTime: Date
    public let time: Double
    public let target: String
    public let kind: HUDCueKind?
    public let roundSecondsRemaining: Int?
    public let cashGain: Int?

    public init(matchID: String, roundID: String?, captureTime: Date, time: Double, target: String,
                kind: HUDCueKind? = nil, roundSecondsRemaining: Int? = nil, cashGain: Int? = nil) {
        self.matchID = matchID
        self.roundID = roundID
        self.captureTime = captureTime
        self.time = time
        self.target = target
        self.kind = kind
        self.roundSecondsRemaining = roundSecondsRemaining
        self.cashGain = cashGain
    }
}

public struct MontageChildSummary: Codable, Sendable, Equatable {
    public let instanceID: UUID
    public let name: String
    public let availableHighlights: Int
    public let eligiblePlays: Int

    public init(instanceID: UUID, name: String, availableHighlights: Int, eligiblePlays: Int) {
        self.instanceID = instanceID
        self.name = name
        self.availableHighlights = availableHighlights
        self.eligiblePlays = eligiblePlays
    }
}

public struct DailyMontagePlan: Codable, Sendable, Equatable {
    public let request: DailyMontageRequest
    public let clips: [MontageClip]
    public let presentation: ReelPresentation?
    public let childSummaries: [MontageChildSummary]?

    public init(request: DailyMontageRequest, clips: [MontageClip], presentation: ReelPresentation? = nil,
                childSummaries: [MontageChildSummary]? = nil) {
        self.request = request
        self.clips = clips
        self.presentation = presentation
        self.childSummaries = childSummaries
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
