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

public struct MontageFocus: Codable, Sendable, Equatable {
    public let days: Int?
    public let build: DetectedLoadout.Build?
    public let weapon: String?

    public init(days: Int? = nil, build: DetectedLoadout.Build? = nil, weapon: String? = nil) {
        self.days = days
        self.build = build
        self.weapon = weapon?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func matches(_ loadout: DetectedLoadout?) -> Bool {
        if let build, loadout?.build != build { return false }
        if let weapon, loadout?.weapon?.caseInsensitiveCompare(weapon) != .orderedSame { return false }
        return true
    }

    public func matches(player: String?, loadout: DetectedLoadout?, players: Set<String>) -> Bool {
        guard players.isEmpty || player.flatMap(WatchRoster.handle).map(players.contains) == true else { return false }
        return matches(loadout)
    }
}

public struct DailyMontageRequest: Codable, Sendable, Equatable {
    public static let openingSeconds = 1.25
    public let day: String
    public let throughDay: String?
    public let fromTime: String?
    public let throughTime: String?
    public let timeZone: String
    public let dateBasis: MontageDateBasis
    public let transition: MontageTransition
    public let transitionSeconds: Double
    public private(set) var title: String?
    public let maxSeconds: Int
    public let cueOverlays: Bool?
    public let players: [String]?
    public let includeChildren: Bool?
    public let cadence: ReelCadence?
    public let bestOf: MontageFocus?
    public var rankedOnly: Bool { cadence == .rankedSeason }

    public var dateLabel: String {
        if let bestOf { return bestOf.days.map { $0 == 1 ? "Today" : "Last \($0) days" } ?? "All time" }
        if let fromTime, let throughTime { return "\(day) \(fromTime) – \(throughDay ?? day) \(throughTime)" }
        return throughDay.map { "\(day) – \($0)" } ?? day
    }
    public var isCalendarWeek: Bool {
        guard bestOf == nil, fromTime == nil, throughTime == nil, let throughDay, let zone = TimeZone(identifier: timeZone) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard let start = try? MontageClock.dayInterval(day, in: calendar).start,
              let end = try? MontageClock.dayInterval(throughDay, in: calendar).start else { return false }
        return calendar.component(.weekday, from: start) == 2 && calendar.date(byAdding: .day, value: 6, to: start) == end
    }
    public var defaultTitle: String {
        if let bestOf {
            let subject = [players?.joined(separator: ", "), bestOf.build?.rawValue, bestOf.weapon].compactMap { $0 }
            return subject.isEmpty ? "Best plays · \(dateLabel)" : "Best of \(subject.joined(separator: " · "))"
        }
        return "\(cadence?.title ?? (isCalendarWeek ? "Weekly Highlights" : throughDay == nil ? "Daily Highlights" : "Highlights")) · \(dateLabel)"
    }
    public var downloadName: String {
        if bestOf != nil { return "best-of-\(day)" }
        return throughDay.map { "highlights-\(day)-to-\($0)" } ?? "daily-highlights-\(day)"
    }

    public init(day: String, timeZone: String, dateBasis: MontageDateBasis, transition: MontageTransition,
                transitionSeconds: Double, title: String?, maxSeconds: Int, cueOverlays: Bool? = nil,
                players: [String]? = nil, throughDay: String? = nil, fromTime: String? = nil, throughTime: String? = nil,
                includeChildren: Bool? = nil, cadence: ReelCadence? = nil, bestOf: MontageFocus? = nil) {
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
        self.cadence = cadence
        self.bestOf = bestOf
    }

    public static func automatic(day: String, throughDay: String?, timeZone: String,
                                 dateBasis: MontageDateBasis = .recorded, cadence: ReelCadence? = nil,
                                 title: String? = nil, players: [String]? = nil, fromTime: String? = nil,
                                 throughTime: String? = nil, includeChildren: Bool? = nil, length: Int? = nil) -> Self {
        let duration = length ?? cadence?.defaultLength ?? 90
        var request = Self(day: day, timeZone: timeZone, dateBasis: dateBasis, transition: .stinger,
            transitionSeconds: 0.45, title: title, maxSeconds: duration, cueOverlays: true,
            players: players, throughDay: throughDay, fromTime: fromTime, throughTime: throughTime,
            includeChildren: includeChildren, cadence: cadence)
        if title == nil { request.title = request.defaultTitle }
        return request
    }

    public func refreshingEdit() -> Self {
        if bestOf != nil { return self }
        let kind = cadence ?? (isCalendarWeek ? .weekly : nil)
        return Self.automatic(day: day, throughDay: throughDay, timeZone: timeZone, dateBasis: dateBasis,
            cadence: kind, title: title, players: players, fromTime: fromTime, throughTime: throughTime,
            includeChildren: includeChildren, length: maxSeconds)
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
        if let bestOf {
            guard throughDay == nil, fromTime == nil, throughTime == nil, cadence == nil, dateBasis == .recorded,
                  (1...3650).contains(bestOf.days ?? 1),
                  bestOf.weapon.map({ !$0.isEmpty && $0.utf8.count <= 80 && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }) ?? true else {
                throw PlatformError.invalid("Choose a valid Best of period and weapon.")
            }
            let lower = bestOf.days.flatMap { calendar.date(byAdding: .day, value: 1 - $0, to: start.start) } ?? Date.distantPast
            window = DateInterval(start: lower, end: start.end)
        }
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
            fromTime: fromTime, throughTime: throughTime, includeChildren: includeChildren == false ? false : nil,
            cadence: cadence, bestOf: bestOf
        ), window)
    }
}

public struct MontageSource: Sendable {
    public let recording: Recording
    public let report: ReelReport
    public let sessionRange: ScanRange?
    public let rankedRanges: [ScanRange]?

    public init(recording: Recording, report: ReelReport, sessionRange: ScanRange? = nil, rankedRanges: [ScanRange]? = nil) {
        self.recording = recording
        self.report = report
        self.sessionRange = sessionRange
        self.rankedRanges = rankedRanges
    }
}

/// An approved comment or reaction connected to a time in the source video.
public struct MontageComment: Codable, Sendable, Equatable {
    public struct DiscordCredit: Codable, Sendable, Equatable {
        public let username: String?
        public let avatarPNG: Data?

        public init(username: String?, avatarPNG: Data?) {
            self.username = username
            self.avatarPNG = avatarPNG
        }
    }
    public struct Reaction: Codable, Sendable, Equatable {
        public let symbol: String
        public let count: Int

        public init(symbol: String, count: Int) {
            self.symbol = symbol
            self.count = count
        }
    }

    public let time: Double
    public let author: String?
    public let text: String?
    public let reactions: [Reaction]?
    public let discord: DiscordCredit?
    public let automatic: Bool?

    public init(time: Double, author: String? = nil, text: String? = nil, reactions: [Reaction]? = nil,
                discord: DiscordCredit? = nil, automatic: Bool? = nil) {
        self.time = time
        self.author = author
        self.text = text
        self.reactions = reactions
        self.discord = discord
        self.automatic = automatic
    }

    public func sanitized() throws -> Self {
        func clean(_ value: String?, limit: Int) -> String? {
            guard let value, value.utf8.count <= 1_024 else { return nil }
            let text = value.replacingOccurrences(
                of: #"(?i)<(?:[@#/]|a?:)[^>]+>|@(?:everyone|here)\b|(?:https?://|www\.|discord\.gg/)\S+"#,
                with: " ", options: .regularExpression
            ).split(whereSeparator: { $0.isWhitespace || $0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) })
                .joined(separator: " ")
            return text.isEmpty ? nil : String(text.prefix(limit))
        }
        var reactions: [MontageComment.Reaction] = []
        var symbols = Set<String>()
        for reaction in (self.reactions ?? []).prefix(16) {
            guard (1...9_999).contains(reaction.count), reaction.symbol.count == 1,
                  reaction.symbol.utf8.count <= 48,
                  reaction.symbol.unicodeScalars.contains(where: \.properties.isEmojiPresentation) ||
                    reaction.symbol.unicodeScalars.contains("\u{FE0F}"),
                  symbols.insert(reaction.symbol).inserted else { continue }
            reactions.append(reaction)
        }
        reactions.sort { ($0.count, $0.symbol) > ($1.count, $1.symbol) }
        let text = clean(self.text, limit: 66)
        guard text != nil || !reactions.isEmpty else {
            throw PlatformError.invalid("Add a short quote or at least one standard emoji reaction.")
        }
        let credit = discord.map { DiscordCredit(username: clean($0.username, limit: 32),
            avatarPNG: $0.avatarPNG.flatMap { $0.count <= 32_768 ? $0 : nil }) }
        return MontageComment(time: time, author: text == nil ? nil : clean(author, limit: 26), text: text,
                              reactions: reactions.isEmpty ? nil : Array(reactions.prefix(3)), discord: credit, automatic: automatic)
    }
}

public struct MontageCommentEdit: Codable, Sendable {
    public let clipIndex: Int
    public let comment: MontageComment
    public let discordReplyID: String?

    public init(clipIndex: Int, comment: MontageComment, discordReplyID: String? = nil) {
        self.clipIndex = clipIndex
        self.comment = comment
        self.discordReplyID = discordReplyID
    }
}

/// Evidence used while planning a camera change. Source and export times differ for child reels.
public struct MontageTiming: Codable, Sendable, Equatable {
    public let clock: RecordingMatchClock
    public let observations: [RecordingAngleObservation]

    public init(clock: RecordingMatchClock, observations: [RecordingAngleObservation]) {
        self.clock = clock
        self.observations = observations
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
    public var timing: MontageTiming?
    /// Match evidence survives trimming away the HUD event that established it.
    public var matchID: String?
    public var matchReferences: Set<String> {
        Set((angleCues ?? []).map(\.matchID) + [matchID, playerCard?.matchRank?.matchID].compactMap { $0 })
    }
    public var alternateAngle: Bool?
    /// This shot continues the preceding shot on the same game timeline.
    public let cameraCut: Bool?
    public var arena: ReelArena?
    public var comments: [MontageComment]?
    public var capturedAt: Date?
    public var contributorID: UUID? { child?.instanceID ?? childRecording?.instanceID }
    public var duration: Double { streak?.elapsed(at: end, from: start) ?? (end - start) }

    public init(recordingID: UUID, sourceFingerprint: String, sourceReelID: UUID, recordingTitle: String,
                start: Double, end: Double, caption: ReelCaption? = nil, activity: [ReelActivityCue]? = nil,
                streak: ReelStreak? = nil, child: ChildMontageMedia? = nil, playerCard: MontagePlayerCard? = nil,
                angleCues: [MontageAngleCue]? = nil, alternateAngle: Bool? = nil,
                childRecording: ChildMontageRecording? = nil, capturedAt: Date? = nil, cameraCut: Bool? = nil,
                arena: ReelArena? = nil, comments: [MontageComment]? = nil) {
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
        self.comments = comments
    }
}

public struct MontagePlayerCard: Codable, Sendable, Equatable {
    public struct DiscordProfile: Codable, Sendable, Equatable {
        public let displayName: String
        public let username: String?
        public let avatarPNG: Data?

        public init(displayName: String, username: String?, avatarPNG: Data?) {
            self.displayName = displayName
            self.username = username
            self.avatarPNG = avatarPNG
        }
    }

    public let name: String
    public var embarkID: String?
    public var rank: RankedPlayerSnapshot?
    public var matchRank: ReelMatchRank?
    public var loadout: DetectedLoadout?
    public var discord: DiscordProfile?

    public init(name: String, embarkID: String? = nil, rank: RankedPlayerSnapshot? = nil, matchRank: ReelMatchRank? = nil,
                loadout: DetectedLoadout? = nil, discord: DiscordProfile? = nil) {
        self.name = name
        self.embarkID = embarkID
        self.rank = rank
        self.matchRank = matchRank
        self.loadout = loadout
        self.discord = discord
    }

    public var featureKey: String {
        (confirmedEmbarkID ?? WatchRoster.handle(name) ?? name).lowercased()
    }

    public var confirmedEmbarkID: String? {
        WatchRoster.lookupIDs([embarkID, matchRank?.embarkID, rank?.embarkID].compactMap { $0 }).first
    }

    public func withMatchOutcome(at timestamp: Double, in timeline: [RecordingMatchSpan]) -> Self {
        guard let handle = WatchRoster.handle(name) else { return self }
        let identity = confirmedEmbarkID
        let spans = timeline.filter { span in
            guard timestamp >= span.range.start && timestamp < span.range.end, WatchRoster.handle(span.embarkID) == handle else { return false }
            return identity.map { $0.caseInsensitiveCompare(span.embarkID) == .orderedSame } ?? true
        }
        guard spans.count == 1, let span = spans.first, ReelArena.isRankedMode(span.mode) else { return self }
        var card = self
        card.embarkID = span.embarkID
        card.rank = rank ?? span.rankedProfile
        let previous = matchRank?.matchID == nil || matchRank?.matchID == span.id ? matchRank : nil
        let score = span.matchRank?.scoreAtStart ?? previous?.scoreAtStart
        let delta = span.rankedScoreDelta ?? previous?.delta
        if score != nil || delta != nil {
            card.matchRank = ReelMatchRank(embarkID: span.embarkID, scoreAtStart: score, delta: delta,
                leagueAtStart: span.matchRank?.leagueAtStart ?? previous?.leagueAtStart, matchID: span.id)
        } else { card.matchRank = nil }
        return card
    }

    public static func resolvingIdentities(in clips: [MontageClip], roster: [String]) -> [Self?] {
        struct Export: Hashable {
            let instance: UUID
            let recording: UUID
            let fingerprint: String
            let reel: UUID

            init?(_ clip: MontageClip) {
                guard let instance = clip.child?.instanceID else { return nil }
                self.instance = instance
                recording = clip.recordingID
                fingerprint = clip.sourceFingerprint
                reel = clip.sourceReelID
            }
        }

        let ids = WatchRoster.lookupIDs(roster + clips.compactMap { $0.playerCard?.confirmedEmbarkID })
        let idsByHandle = Dictionary(grouping: ids) { WatchRoster.handle($0) ?? "" }
        let trackedHandles = Set(roster.compactMap(WatchRoster.handle))
        var exportIDs: [Export: Set<String>] = [:]
        for clip in clips {
            guard let export = Export(clip), let id = clip.playerCard?.confirmedEmbarkID else { continue }
            exportIDs[export, default: []].insert(id.lowercased())
        }

        return clips.map { clip in
            guard let card = clip.playerCard, let handle = WatchRoster.handle(card.name),
                  card.confirmedEmbarkID == nil else { return clip.playerCard }
            let exact = idsByHandle[handle] ?? []
            if exact.count == 1 {
                var resolved = card
                resolved.embarkID = exact[0]
                return resolved
            }
            // The older HUD reads sometimes confused a leading I and J. Require a confirmed
            // identity in this exact child export and preserve handles already known to the roster.
            guard exact.isEmpty, !trackedHandles.contains(handle), handle.count >= 5,
                  let first = handle.first, first == "i" || first == "j",
                  let export = Export(clip), let confirmed = exportIDs[export], confirmed.count == 1 else { return card }
            let alternate = (first == "i" ? "j" : "i") + handle.dropFirst()
            guard let candidates = idsByHandle[alternate], candidates.count == 1, let id = candidates.first,
                  confirmed.contains(id.lowercased()), let name = id.split(separator: "#").first else { return card }
            return Self(name: String(name), embarkID: id, loadout: card.loadout)
        }
    }

    public init?(caption: ReelCaption?) {
        guard let caption, let name = caption.player else { return nil }
        self.init(name: name, embarkID: caption.matchRank?.embarkID ?? caption.rankedPlayer?.embarkID,
                  rank: caption.rankedPlayer, matchRank: caption.matchRank, loadout: caption.loadout)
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
    public let contextPrepared: Bool?
    public let frameStyle: ReelFrameStyle?

    public init(request: DailyMontageRequest, clips: [MontageClip], presentation: ReelPresentation? = nil,
                childSummaries: [MontageChildSummary]? = nil, contextPrepared: Bool? = nil, frameStyle: ReelFrameStyle? = nil) {
        self.request = request
        self.clips = clips
        self.presentation = presentation
        self.childSummaries = childSummaries
        self.contextPrepared = contextPrepared
        self.frameStyle = frameStyle
    }

    public var hasManualComments: Bool { clips.contains { $0.comments?.contains { $0.automatic != true } == true } }

    public func refreshingContext(frameStyle: ReelFrameStyle? = nil) -> Self {
        let retained = clips.map { clip in
            var result = clip
            result.comments = clip.comments?.filter { $0.automatic != true }
            result.playerCard?.discord = nil
            return result
        }
        return .init(request: request, clips: retained, presentation: presentation, childSummaries: childSummaries,
                     frameStyle: frameStyle ?? self.frameStyle)
    }

    public func addingComment(_ edit: MontageCommentEdit) throws -> Self {
        guard clips.indices.contains(edit.clipIndex), request.cueOverlays != false else {
            throw PlatformError.invalid("Choose a play in a reel with overlays enabled.")
        }
        let clip = clips[edit.clipIndex]
        let input = edit.comment
        guard input.time.isFinite, input.time >= clip.start, input.time < clip.end else {
            throw PlatformError.invalid("Choose a time inside the selected play in the original recording.")
        }
        let comment = try input.sanitized()
        var comments = clip.comments ?? []
        if comments.contains(comment) { return self }
        guard comments.count < 4 else { throw PlatformError.invalid("This play already has four comments.") }
        comments.append(comment)
        var revised = clips
        revised[edit.clipIndex].comments = comments.sorted { $0.time < $1.time }
        return .init(request: request, clips: revised, presentation: .framed, childSummaries: childSummaries,
                     contextPrepared: contextPrepared, frameStyle: frameStyle)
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
