import Foundation

public enum WatchRoster {
    public static func handle(_ entry: String) -> String? {
        let value = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        let name: String
        if value.hasPrefix("https://") {
            guard let profile = finalsPage(value, section: "player") else { return nil }
            name = profile.lastPathComponent
        } else {
            name = value
        }
        let pieces = name.split(separator: "#", omittingEmptySubsequences: false)
        guard (1...2).contains(pieces.count), let base = pieces.first, (1...32).contains(base.count),
              base.allSatisfy({ $0.isLetter || $0.isNumber || "_-. ".contains($0) }),
              pieces.count == 1 || (pieces[1].count == 4 && pieces[1].utf8.allSatisfy { (48...57).contains($0) }),
              !base.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return base.trimmingCharacters(in: .whitespaces).lowercased()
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

public struct DiscordSchedule: Codable, Sendable, Equatable {
    public var enabled = false
    public var time = "10:00"
    public var timeZone = TimeZone.current.identifier
    public var dateBasis = MontageDateBasis.recorded
    public var maxSeconds = 60
    public var players: [String] = []
    public var clubURL: String?

    public init() {}

    public func validated() throws -> Self {
        guard let zone = TimeZone(identifier: timeZone), postingTime(on: Date(), in: zone) != nil,
              (15...180).contains(maxSeconds) else {
            throw PlatformError.invalid("Choose a valid posting time, time zone, and reel length.")
        }
        _ = try WatchRoster.handles(players)
        if let clubURL, WatchRoster.finalsPage(clubURL, section: "club") == nil {
            throw PlatformError.invalid("Enter a public finals.id club link.")
        }
        return self
    }

    public func postingTime(on day: Date, in zone: TimeZone) -> Date? {
        let pieces = time.split(separator: ":", omittingEmptySubsequences: false)
        guard pieces.count == 2, pieces.allSatisfy({ $0.utf8.count == 2 && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let hour = Int(pieces[0]), let minute = Int(pieces[1]), (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day,
                             matchingPolicy: .nextTime, repeatedTimePolicy: .first)
    }

    public func due(on now: Date, enabledSince: Date) -> (day: String, request: DailyMontageRequest, window: DateInterval)? {
        guard enabled, let zone = TimeZone(identifier: timeZone), let post = postingTime(on: now, in: zone),
              post <= now, post >= enabledSince else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let today = calendar.startOfDay(for: now)
        guard let prior = calendar.date(byAdding: .day, value: -1, to: today) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: prior)
        let request = DailyMontageRequest(day: day, timeZone: timeZone, dateBasis: dateBasis, transition: .stinger,
                                          transitionSeconds: 0.75, title: "Daily Highlights · \(day)",
                                          maxSeconds: maxSeconds, cueOverlays: true, players: players)
        return (day, request, DateInterval(start: prior, end: today))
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
    public let createdAt: Date
    public let kind: DiscordReelKind?
    public let title: String?
    public var attempts = 0
    public var retryAfter: Date?
    public var detail: String?
    public var messageID: String?
    public var messageURL: String?
    public var postedAt: Date?
    public var state = DiscordDeliveryState.queued

    public init(reelID: UUID, day: String, webhookID: String, scheduled: Bool, now: Date = Date(),
                kind: DiscordReelKind? = nil, title: String? = nil) {
        id = scheduled ? "daily-\(day)" : "reel-\(reelID.uuidString)-\(webhookID)"
        self.reelID = reelID
        self.day = day
        self.webhookID = webhookID
        self.scheduled = scheduled
        createdAt = now
        self.kind = kind
        self.title = title
    }
}

public struct DiscordStatus: Codable, Sendable {
    public let schedule: DiscordSchedule
    public let configured: Bool
    public let nextPost: Date?
    public let waiting: String?
    public let deliveries: [DiscordDelivery]

    public init(schedule: DiscordSchedule, configured: Bool, nextPost: Date?, waiting: String?, deliveries: [DiscordDelivery]) {
        self.schedule = schedule
        self.configured = configured
        self.nextPost = nextPost
        self.waiting = waiting
        self.deliveries = deliveries
    }
}
