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

    public var reelPlayers: [String] { savedPlayersOnly == false ? [] : players }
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
        let request = DailyMontageRequest(day: day, timeZone: timeZone, dateBasis: dateBasis, transition: .stinger,
                                          transitionSeconds: 0.75, title: "Daily Highlights · \(day)",
                                          maxSeconds: maxSeconds, cueOverlays: true, players: reelPlayers,
                                          throughDay: wraps ? formatter.string(from: today) : nil,
                                          fromTime: sessionStart, throughTime: sessionEnd)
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
    case individual, daily
}

public enum DiscordDeliveryState: String, Codable, Sendable {
    case queued, sending, posted, failed, uncertain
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
    public let title: String?
    public var attempts = 0
    public var retryAfter: Date?
    public var detail: String?
    public var messageID: String?
    public var messageURL: String?
    public var postedAt: Date?
    public var attachmentBytes: Int?
    public var attachmentCompressed: Bool?
    public var fallbackLimitMB: Int?
    public var state = DiscordDeliveryState.queued

    public init(reelID: UUID, day: String, webhookID: String, scheduled: Bool, now: Date = Date(),
                kind: DiscordReelKind? = nil, title: String? = nil, requestedManually: Bool? = nil) {
        id = scheduled ? "daily-\(day)" : "reel-\(reelID.uuidString)-\(webhookID)"
        self.reelID = reelID
        self.day = day
        self.webhookID = webhookID
        self.scheduled = scheduled
        self.requestedManually = requestedManually
        createdAt = now
        self.kind = kind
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
