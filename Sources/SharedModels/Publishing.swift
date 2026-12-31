import Foundation

public enum WatchRoster {
    private static func entryName(_ entry: String) -> String? {
        let value = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.hasPrefix("https://") ? finalsPage(value, section: "player")?.lastPathComponent : value
    }

    public static func handle(_ entry: String) -> String? {
        guard let name = entryName(entry) else { return nil }
        let pieces = name.split(separator: "#", omittingEmptySubsequences: false)
        guard (1...2).contains(pieces.count), let base = pieces.first, (1...32).contains(base.count),
              base.allSatisfy({ $0.isLetter || $0.isNumber || "_-. ".contains($0) }),
              pieces.count == 1 || (pieces[1].count == 4 && pieces[1].utf8.allSatisfy { (48...57).contains($0) }),
              !base.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return base.trimmingCharacters(in: .whitespaces).lowercased()
    }

    public static func lookupIDs(_ entries: [String]) -> [String] {
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard handle(entry) != nil, let name = entryName(entry),
                  let id = try? MatchSnapshot.validatedEmbarkID(name),
                  seen.insert(id.lowercased()).inserted else { return nil }
            return id
        }
    }

    public static func handles(_ entries: [String]) throws -> [String] {
        let unique = Set(entries.compactMap(handle))
        guard entries.count <= 80, entries.allSatisfy({ $0.utf8.count <= 140 && handle($0) != nil }) else {
            throw PlatformError.invalid("Use up to 80 player handles or public finals.id player links.")
        }
        return unique.sorted()
    }

    public static func finalsPage(_ value: String, section: String) -> URL? {
        guard let url = URL(string: value), url.scheme == "https", url.host?.lowercased() == "finals.id",
              url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
              url.pathComponents.count == 3, url.pathComponents[1] == section,
              !url.lastPathComponent.isEmpty else { return nil }
        return url
    }
}

public struct FinalsRoster: Codable, Sendable {
    public let players: [String]
    public let clubURL: String?
    public let lookupIDs: [String]

    public init(players: [String] = [], clubURL: String? = nil) {
        self.players = players
        self.clubURL = clubURL
        lookupIDs = WatchRoster.lookupIDs(players)
    }
}

public enum ReelCadence: String, Codable, CaseIterable, Sendable {
    case daily, weekly, monthly, rankedSeason

    public var title: String {
        switch self {
        case .daily: "Daily Highlights"
        case .weekly: "Weekly Highlights"
        case .monthly: "Monthly Highlights"
        case .rankedSeason: "Ranked Season Highlights"
        }
    }

    public var defaultLength: Int {
        switch self {
        case .daily: 90
        case .weekly: 150
        case .monthly, .rankedSeason: 180
        }
    }

    public func deliveryID(day: String) -> String { "\(rawValue)-\(day)" }
}

public struct RankedReelSeason: Codable, Equatable, Sendable {
    public var name: String
    public var startDay: String
    public var endDay: String

    public init(name: String, startDay: String, endDay: String) {
        self.name = name
        self.startDay = startDay
        self.endDay = endDay
    }

    func window(in calendar: Calendar) throws -> DateInterval {
        let start = try MontageClock.dayInterval(startDay, in: calendar).start
        let end = try MontageClock.dayInterval(endDay, in: calendar).end
        guard start < end, end.timeIntervalSince(start) <= 367 * 86_400,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 42,
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw PlatformError.invalid("Enter a season name and an inclusive date range of up to one year.")
        }
        return DateInterval(start: start, end: end)
    }
}

public struct DiscordSchedule: Codable, Sendable, Equatable {
    public var enabled = false
    public var time = "10:00"
    public var timeZone = TimeZone.current.identifier
    public var dateBasis = MontageDateBasis.recorded
    public var maxSeconds = 60
    public var players: [String] = []
    public var clubURL: String?
    public var sessionStart: String?
    public var sessionEnd: String?
    public var savedPlayersOnly: Bool?
    public var uploadLimitMB: Int?
    public var includeCoverImage: Bool?
    public var cadences: [ReelCadence]?
    public var rankedSeason: RankedReelSeason?

    public var reelPlayers: [String] { savedPlayersOnly == false ? [] : players }
    public var selectedCadences: [ReelCadence] {
        ReelCadence.allCases.filter { (cadences ?? [.daily]).contains($0) }
    }
    public var configuredUploadLimitMB: Int { uploadLimitMB ?? 20 }
    public static func attachmentBudget(limitMB: Int) -> Int { limitMB * 1_000_000 - 200_000 }
    public var attachmentBudget: Int { Self.attachmentBudget(limitMB: configuredUploadLimitMB) }

    public init() {}

    public func validated() throws -> Self {
        guard let zone = TimeZone(identifier: timeZone), postingTime(on: Date(), in: zone) != nil,
              (15...180).contains(maxSeconds) else {
            throw PlatformError.invalid("Choose a valid posting time, time zone, and reel length.")
        }
        guard (5...1_000).contains(configuredUploadLimitMB) else {
            throw PlatformError.invalid("Enter a Discord upload limit from 5 to 1,000 MB.")
        }
        _ = try WatchRoster.handles(players)
        if let clubURL, WatchRoster.finalsPage(clubURL, section: "club") == nil {
            throw PlatformError.invalid("Enter a public finals.id club link.")
        }
        if sessionStart != nil || sessionEnd != nil {
            guard let sessionStart, let sessionEnd, MontageClock.parse(sessionStart) != nil,
                  MontageClock.parse(sessionEnd) != nil, sessionStart != sessionEnd else {
                throw PlatformError.invalid("Choose different start and end times for the session.")
            }
            guard sessionStart < sessionEnd || time >= sessionEnd else {
                throw PlatformError.invalid("Choose a posting time at or after the overnight session ends.")
            }
        }
        if let rankedSeason {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            _ = try rankedSeason.window(in: calendar)
        } else if selectedCadences.contains(.rankedSeason) {
            throw PlatformError.invalid("Enter the ranked season dates before adding a season schedule.")
        }
        if enabled && selectedCadences.isEmpty {
            throw PlatformError.invalid("Choose at least one period for automatic publishing.")
        }
        return self
    }

    public func postingTime(on day: Date, in zone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return MontageClock.date(time, on: day, in: calendar)
    }

    public func due(on now: Date, enabledSince: Date) -> (day: String, request: DailyMontageRequest, window: DateInterval)? {
        guard enabled, let zone = TimeZone(identifier: timeZone), let post = postingTime(on: now, in: zone),
              post <= now, post >= enabledSince, let session = session(forPostingOn: now),
              session.window.end <= now else { return nil }
        return session
    }

    public func latestCompletedSession(at now: Date) -> (day: String, request: DailyMontageRequest, window: DateInterval)? {
        guard let session = session(forPostingOn: now), let zone = TimeZone(identifier: timeZone) else { return nil }
        if session.window.end <= now { return session }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard let prior = calendar.date(byAdding: .day, value: -1, to: now),
              let previous = self.session(forPostingOn: prior), previous.window.end <= now else { return nil }
        return previous
    }

    public func session(forPostingOn postingDay: Date) -> (day: String, request: DailyMontageRequest, window: DateInterval)? {
        guard let zone = TimeZone(identifier: timeZone) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let today = calendar.startOfDay(for: postingDay)
        guard let prior = calendar.date(byAdding: .day, value: -1, to: today) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: prior)
        let wraps = sessionStart.flatMap { start in sessionEnd.map { $0 < start } } ?? false
        let request = DailyMontageRequest.automatic(day: day, throughDay: wraps ? formatter.string(from: today) : nil,
            timeZone: timeZone, dateBasis: dateBasis, cadence: .daily, title: "Daily Highlights · \(day)",
            players: reelPlayers, fromTime: sessionStart, throughTime: sessionEnd, length: maxSeconds)
        guard let result = try? request.validated() else { return nil }
        return (day, result.request, result.window)
    }

    public func nextPost(after now: Date) -> Date? {
        guard enabled, let zone = TimeZone(identifier: timeZone), let today = postingTime(on: now, in: zone) else { return nil }
        if today > now { return today }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return nil }
        return postingTime(on: tomorrow, in: zone)
    }

    public typealias Period = (day: String, request: DailyMontageRequest, window: DateInterval)

    public func latestCompleted(_ cadence: ReelCadence, at now: Date) -> Period? {
        if cadence == .daily { return latestCompletedSession(at: now) }
        guard let calendar = reelCalendar(), let window = periodWindow(cadence, at: now, calendar: calendar),
              window.end <= now else { return nil }
        return period(cadence, window: window, calendar: calendar)
    }

    public func due(_ cadence: ReelCadence, on now: Date, enabledSince: Date) -> Period? {
        guard enabled, selectedCadences.contains(cadence) else { return nil }
        if cadence == .daily { return due(on: now, enabledSince: enabledSince) }
        guard let completed = latestCompleted(cadence, at: now), let calendar = reelCalendar(),
              let post = MontageClock.date(time, on: completed.window.end, in: calendar),
              post <= now, post >= enabledSince else { return nil }
        return completed
    }

    public func next(_ cadence: ReelCadence, after now: Date) -> (post: Date, period: Period)? {
        guard enabled, selectedCadences.contains(cadence) else { return nil }
        if cadence == .daily {
            guard let post = nextPost(after: now), let period = session(forPostingOn: post) else { return nil }
            return (post, period)
        }
        guard let calendar = reelCalendar() else { return nil }
        let window: DateInterval?
        if cadence == .rankedSeason {
            window = periodWindow(cadence, at: now, calendar: calendar)
        } else if let completed = periodWindow(cadence, at: now, calendar: calendar),
                  let post = MontageClock.date(time, on: completed.end, in: calendar), post > now {
            return period(cadence, window: completed, calendar: calendar).map { (post, $0) }
        } else {
            window = calendar.dateInterval(of: cadence == .weekly ? .weekOfYear : .month, for: now)
        }
        guard let window, let post = MontageClock.date(time, on: window.end, in: calendar), post > now,
              let period = period(cadence, window: window, calendar: calendar) else { return nil }
        return (post, period)
    }

    private func reelCalendar() -> Calendar? {
        guard let zone = TimeZone(identifier: timeZone) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        calendar.firstWeekday = 2
        return calendar
    }

    private func periodWindow(_ cadence: ReelCadence, at now: Date, calendar: Calendar) -> DateInterval? {
        if cadence == .rankedSeason { return try? rankedSeason?.window(in: calendar) }
        let component: Calendar.Component = cadence == .weekly ? .weekOfYear : .month
        guard let current = calendar.dateInterval(of: component, for: now) else { return nil }
        return calendar.dateInterval(of: component, for: current.start.addingTimeInterval(-1))
    }

    private func period(_ cadence: ReelCadence, window: DateInterval, calendar: Calendar) -> Period? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: window.start)
        let endDay = formatter.string(from: window.end.addingTimeInterval(-1))
        let season = cadence == .rankedSeason
        let title = season ? "\(rankedSeason?.name ?? cadence.title) · Ranked Highlights" : "\(cadence.title) · \(day) – \(endDay)"
        let request = DailyMontageRequest.automatic(day: day, throughDay: endDay, timeZone: timeZone,
            dateBasis: season ? .recorded : dateBasis, cadence: cadence, title: title, players: reelPlayers)
        guard let validated = try? request.validated() else { return nil }
        return (day, validated.request, validated.window)
    }
}

public struct DiscordSettingsUpdate: Codable, Sendable {
    public let schedule: DiscordSchedule
    public let webhook: String?
    public let clearWebhook: Bool?
    public let keepRoster: Bool?
}

public struct DiscordWebhookConnection: Codable, Sendable {
    public let name: String?
    public let channelURL: String?

    public init(name: String?, channelURL: String?) {
        self.name = name
        self.channelURL = channelURL
    }
}

public enum DiscordReelKind: String, Codable, Sendable {
    case individual, daily, coaching
}

public enum DiscordDeliveryState: String, Codable, Sendable {
    case queued, sending, posted, failed, uncertain
}

public struct DiscordPostReactions: Codable, Sendable, Equatable {
    public struct Reaction: Codable, Sendable, Equatable {
        public let name: String
        public let customID: String?
        public let count: Int

        public init(name: String, customID: String?, count: Int) {
            self.name = name
            self.customID = customID
            self.count = count
        }
    }

    public let checkedAt: Date
    public let reactions: [Reaction]

    public init(checkedAt: Date, reactions: [Reaction]) {
        self.checkedAt = checkedAt
        self.reactions = reactions
    }
}

public struct SwiftBotReply: Codable, Sendable, Equatable, Identifiable {
    public enum Relation: String, Codable, Sendable { case direct, nearby }
    public let id: String
    public let postID: String
    public let text: String
    public let author: String?
    public let reactions: [MontageComment.Reaction]
    public let relation: Relation?
    public let username: String?
    public let userID: String?
    public let avatarHash: String?

    public init(id: String, postID: String, text: String, author: String? = nil, reactions: [MontageComment.Reaction] = [],
                relation: Relation? = nil, username: String? = nil, userID: String? = nil, avatarHash: String? = nil) {
        self.id = id
        self.postID = postID
        self.text = text
        self.author = author
        self.reactions = reactions
        self.relation = relation
        self.username = username
        self.userID = userID
        self.avatarHash = avatarHash
    }

    public var sentAt: Date? {
        UInt64(id).map { Date(timeIntervalSince1970: Double(($0 >> 22) + 1_420_070_400_000) / 1000) }
    }
}

public struct SwiftBotReplyScan: Codable, Sendable {
    public let guildID: String
    public let channelID: String
    public let postIDs: [String]
    public let oldestSeenID: String?
    public let unreadableReplies: Bool?
    public let replies: [SwiftBotReply]
}

public struct SwiftBotReplyTargets: Codable, Sendable {
    public let postIDs: [String]
    /// Asks SwiftBot to send the server's members, because someone wants to tag voices with them.
    public let membersWanted: Bool?
    public init(postIDs: [String], membersWanted: Bool = false) {
        self.postIDs = postIDs
        self.membersWanted = membersWanted ? true : nil
    }
}

public struct DiscordPlayerMember: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let displayName: String
    public let username: String?

    public let avatarHash: String?

    public init(id: String, displayName: String, username: String?, avatarHash: String? = nil) {
        self.avatarHash = avatarHash
        self.id = id
        self.displayName = displayName
        self.username = username
    }
}

public struct DiscordPlayerLinks: Codable, Sendable {
    public struct Link: Codable, Sendable, Equatable {
        public let embarkID: String
        public let member: DiscordPlayerMember

        public init(embarkID: String, member: DiscordPlayerMember) {
            self.embarkID = embarkID
            self.member = member
        }
    }

    public let paired: Bool
    public let players: [String]
    public let members: [DiscordPlayerMember]
    public let links: [Link]
    public let automatic: Link?

    public init(paired: Bool, players: [String], members: [DiscordPlayerMember] = [], links: [Link] = [], automatic: Link? = nil) {
        self.paired = paired
        self.players = players
        self.members = members
        self.links = links
        self.automatic = automatic
    }
}

public struct SwiftBotReplySnapshot: Codable, Sendable {
    public let checkedAt: Date
    public let unreadableReplies: Bool
    public let replies: [SwiftBotReply]

    public init(checkedAt: Date, unreadableReplies: Bool, replies: [SwiftBotReply]) {
        self.checkedAt = checkedAt
        self.unreadableReplies = unreadableReplies
        self.replies = replies
    }
}

public struct SwiftBotReplyReview: Codable, Sendable {
    public struct Entry: Codable, Sendable {
        public enum Evidence: String, Codable, Sendable { case sourceHighlight, matchingDetails, similarDescription }
        public let reply: SwiftBotReply
        public let day: String
        public let reelID: UUID
        public let title: String?
        public let sourceURL: String
        public let suggestedClip: Int?
        public let evidence: Evidence?

        public init(reply: SwiftBotReply, day: String, reelID: UUID, title: String?, sourceURL: String,
                    suggestedClip: Int? = nil, evidence: Evidence? = nil) {
            self.reply = reply
            self.day = day
            self.reelID = reelID
            self.title = title
            self.sourceURL = sourceURL
            self.suggestedClip = suggestedClip
            self.evidence = evidence
        }
    }

    public let channelURL: String?
    public let checkedAt: Date?
    public let unreadableReplies: Bool
    public let replies: [Entry]
    public let controlsEnabled: Bool?

    public init(channelURL: String? = nil, checkedAt: Date? = nil, unreadableReplies: Bool = false, replies: [Entry] = [],
                controlsEnabled: Bool? = nil) {
        self.channelURL = channelURL
        self.checkedAt = checkedAt
        self.unreadableReplies = unreadableReplies
        self.replies = replies
        self.controlsEnabled = controlsEnabled
    }
}

public struct DiscordDelivery: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let reelID: UUID
    public let day: String
    public let webhookID: String
    public let scheduled: Bool
    public var requestedManually: Bool?
    public let createdAt: Date
    public let kind: DiscordReelKind?
    public let cadence: ReelCadence?
    public let title: String?
    public var attempts = 0
    public var retryAfter: Date?
    public var detail: String?
    public var messageID: String?
    public var messageURL: String?
    public var postedAt: Date?
    public var feedback: DiscordPostReactions?
    public var attachmentBytes: Int?
    public var attachmentCompressed: Bool?
    public var fallbackLimitMB: Int?
    public var state = DiscordDeliveryState.queued

    public init(reelID: UUID, day: String, webhookID: String, scheduled: Bool, now: Date = Date(),
                kind: DiscordReelKind? = nil, title: String? = nil, requestedManually: Bool? = nil,
                cadence: ReelCadence? = nil) {
        id = scheduled ? (cadence ?? .daily).deliveryID(day: day) : "reel-\(reelID.uuidString)-\(webhookID)"
        self.reelID = reelID
        self.day = day
        self.webhookID = webhookID
        self.scheduled = scheduled
        self.requestedManually = requestedManually
        createdAt = now
        self.kind = kind
        self.cadence = cadence
        self.title = title
    }
}

public struct DiscordSessionWindow: Codable, Sendable {
    public let day: String
    public let start: Date
    public let end: Date

    public init(day: String, window: DateInterval) {
        self.day = day
        start = window.start
        end = window.end
    }
}

public struct DiscordBuildStatus: Codable, Sendable {
    public let reelID: UUID
    public let state: JobState
    public let progress: Double

    public init(_ job: PersistentJob) {
        reelID = job.id
        state = job.state
        progress = job.progress
    }
}

public struct DiscordCadenceStatus: Codable, Sendable {
    public let cadence: ReelCadence
    public let latest: DiscordSessionWindow?
    public let next: Date?
    public let waiting: String?

    public init(cadence: ReelCadence, latest: DiscordSessionWindow?, next: Date?, waiting: String?) {
        self.cadence = cadence
        self.latest = latest
        self.next = next
        self.waiting = waiting
    }
}

public struct DiscordStatus: Codable, Sendable {
    public let schedule: DiscordSchedule
    public let configured: Bool
    public let nextPost: Date?
    public let waiting: String?
    public let deliveries: [DiscordDelivery]
    public let latestSession: DiscordSessionWindow?
    public let nextSession: DiscordSessionWindow?
    public let builds: [DiscordBuildStatus]?
    public var problem: String?
    public var lastCheckedAt: Date?
    public var preparingDelivery: String?
    public var effectiveUploadLimitMB: Int?
    public var managedByParent: Bool?
    public var periods: [DiscordCadenceStatus]?
    public var latestPost: DiscordDelivery?

    public init(schedule: DiscordSchedule, configured: Bool, nextPost: Date?, waiting: String?, deliveries: [DiscordDelivery],
                latestSession: DiscordSessionWindow? = nil, nextSession: DiscordSessionWindow? = nil,
                builds: [DiscordBuildStatus]? = nil) {
        self.schedule = schedule
        self.configured = configured
        self.nextPost = nextPost
        self.waiting = waiting
        self.deliveries = deliveries
        self.latestSession = latestSession
        self.nextSession = nextSession
        self.builds = builds
    }
}
