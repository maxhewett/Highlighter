import CryptoKit
import Foundation

public enum HighlightRemovalAction: String, Codable, Sendable {
    case delete, skip, reprocess
}

public struct HighlightProcessingUpdate: Codable, Sendable {
    public let skipped: Bool
}

public struct ScanRange: Codable, Sendable, Equatable {
    public var start: Double
    public var end: Double

    public init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }

    public var duration: Double { end - start }

    public func validated(for sourceDuration: Double) throws -> ScanRange {
        guard sourceDuration.isFinite, sourceDuration > 0,
              start.isFinite, end.isFinite, start >= 0, end > start,
              start < sourceDuration, end <= sourceDuration + 0.1 else {
            throw PlatformError.invalid("Choose a time range within the recording.")
        }
        return ScanRange(start: start, end: min(end, sourceDuration))
    }
}

public enum HUDCueKind: String, Codable, Sendable, Equatable {
    case elimination, assist, death, teamWipe, cashoutComplete, cashoutSteal, stealStopped, revive, revivePrompt, reaction
    /// Optional audio cues, separate from the waveform reaction markers.
    case laughter, frustration

    public var caption: String {
        switch self {
        case .elimination: "Elimination"
        case .assist: "Assist"
        case .death: "Death card"
        case .teamWipe: "Team wipe"
        case .cashoutComplete: "Cashout complete"
        case .cashoutSteal: "Cashout stolen"
        case .stealStopped: "Steal stopped"
        case .revive: "Revive"
        case .revivePrompt: "Revive prompt"
        case .reaction: "Voice reaction"
        case .laughter: "Laughter"
        case .frustration: "Frustration"
        }
    }

    public var isHeard: Bool { self == .laughter || self == .frustration }

    public var isObjective: Bool {
        self == .cashoutComplete || self == .cashoutSteal || self == .stealStopped
    }
}

public enum HUDPerspective: String, Codable, Sendable, Equatable {
    case firstPerson, spectator, unknown
}

public struct HighlightSelection: Codable, Sendable, Equatable {
    public static let eventTypes: [HUDCueKind] = [.elimination, .assist, .teamWipe, .cashoutComplete, .cashoutSteal, .stealStopped, .revive, .laughter, .frustration]
    public static let defaultEvents = eventTypes.filter { $0 != .revive && !$0.isHeard }
    public let minimumEvents: Int
    public let windowSeconds: Double
    public let events: [HUDCueKind]
    public let includeRoutineCashouts: Bool?
    public let voiceReactions: Bool?
    public let dialogueLeadIn: Bool?
    public var detectsVoiceReactions: Bool { voiceReactions != false }
    public var usesDialogue: Bool { detectsVoiceReactions && dialogueLeadIn != false }

    public init(minimumEvents: Int = 2, windowSeconds: Double = 8,
                events: [HUDCueKind] = HighlightSelection.defaultEvents, includeRoutineCashouts: Bool? = nil,
                voiceReactions: Bool? = nil, dialogueLeadIn: Bool? = nil) {
        self.minimumEvents = minimumEvents
        self.windowSeconds = windowSeconds
        self.events = events
        self.includeRoutineCashouts = includeRoutineCashouts == true ? true : nil
        self.voiceReactions = voiceReactions == false ? false : nil
        self.dialogueLeadIn = dialogueLeadIn == false ? false : nil
    }

    public func validated() throws -> Self {
        guard (1...8).contains(minimumEvents), (1...30).contains(windowSeconds), !events.isEmpty || detectsVoiceReactions,
              events.count <= Self.eventTypes.count, events.allSatisfy(Self.eventTypes.contains) else {
            throw PlatformError.invalid("Choose 1 to 8 events within 1 to 30 seconds and enable at least one event type.")
        }
        return Self(minimumEvents: minimumEvents, windowSeconds: windowSeconds, events: Self.eventTypes.filter(events.contains),
                    includeRoutineCashouts: includeRoutineCashouts, voiceReactions: voiceReactions, dialogueLeadIn: dialogueLeadIn)
    }
}

/// A sound classification from the mixed soundtrack, independent of HUD events.
public struct VoiceReaction: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable { case laughter, raisedVoice }
    public let id: UUID
    public let time: Double
    public let kind: Kind
    public let strength: Double
    /// Quantized relative levels of the classified window, with no retained speech samples.
    public let waveform: [UInt8]

    public init(time: Double, kind: Kind, strength: Double, waveform: [UInt8]) {
        id = UUID(); self.time = time; self.kind = kind; self.strength = strength; self.waveform = waveform
    }
}

public struct ReelActivityCue: Codable, Sendable, Equatable {
    public let time: Double
    public let kind: HUDCueKind
    public let waveform: [UInt8]?

    public init(time: Double, kind: HUDCueKind, waveform: [UInt8]? = nil) {
        self.time = time; self.kind = kind; self.waveform = waveform
    }
    public init(_ cue: HUDCue) { self.init(time: cue.firstSeen, kind: cue.kind) }
    public init(_ reaction: VoiceReaction) { self.init(time: reaction.time, kind: .reaction, waveform: reaction.waveform) }
}

public struct ReelProgressMarker: Codable, Sendable, Equatable {
    public let id: UUID
    public let kind: HUDCueKind
    public let time: Double

    public init(_ cue: HUDCue) { id = cue.id; kind = cue.kind; time = cue.firstSeen }
    public init(_ reaction: VoiceReaction) { id = reaction.id; kind = .reaction; time = reaction.time }
}

public struct ReelProcessingProgress: Codable, Sendable, Equatable {
    public enum Phase: String, Codable, Sendable { case scanning, recovering, planning, rendering, saving }
    public let phase: Phase
    public let fraction: Double?
    public let range: ScanRange?
    public let markers: [ReelProgressMarker]?
    public let previewTime: Double?

    public init(phase: Phase, fraction: Double? = nil, range: ScanRange? = nil,
                markers: [ReelProgressMarker]? = nil, previewTime: Double? = nil) {
        self.phase = phase; self.fraction = fraction; self.range = range
        self.markers = markers; self.previewTime = previewTime
    }
}

/// Timings from the experimental cyan-team scoreboard profile, tied to a confirmed team payout.
public struct CashoutSequence: Codable, Sendable, Equatable {
    public let projectionStart: Double
    public let contest: ScanRange
    public var teamStealCall: Double?

    public init(projectionStart: Double, contest: ScanRange, teamStealCall: Double? = nil) {
        self.projectionStart = projectionStart
        self.contest = contest
        self.teamStealCall = teamStealCall
    }

    public var suggestedStart: Double {
        max(projectionStart - 5.5, contest.start - 28)
    }
}

public struct HUDHealth: Codable, Sendable, Equatable {
    public let current: Int
    public let maximum: Int

    public init(current: Int, maximum: Int) {
        self.current = current
        self.maximum = maximum
    }

    public var isLow: Bool { (10...999).contains(maximum) && current > 0 && current <= maximum / 4 }
}

public struct RankedElimination: Codable, Sendable, Equatable {
    public let opponent: String
    public let playerScore: Int
    public let opponentScore: Int

    public init(opponent: String, playerScore: Int, opponentScore: Int) {
        self.opponent = opponent
        self.playerScore = playerScore
        self.opponentScore = opponentScore
    }
}

public struct DetectedLoadout: Codable, Sendable, Equatable, Hashable {
    public enum Build: String, Codable, Sendable {
        case light = "Light", medium = "Medium", heavy = "Heavy"
    }

    public let build: Build
    public let weapon: String?

    public init(build: Build, weapon: String? = nil) {
        self.build = build
        self.weapon = weapon
    }

    public var label: String { [build.rawValue, weapon].compactMap { $0 }.joined(separator: " · ") }

    public static func distinct(_ values: [Self]) -> [Self] {
        let armed = Set(values.filter { $0.weapon != nil }.map(\.build))
        return Set(values.filter { $0.weapon != nil || !armed.contains($0.build) }).sorted { $0.label < $1.label }
    }
}

public struct LoadoutSighting: Codable, Sendable, Equatable {
    public let time: Double
    public let player: String
    public let perspective: HUDPerspective
    public let loadout: DetectedLoadout

    public init(time: Double, player: String, perspective: HUDPerspective, loadout: DetectedLoadout) {
        self.time = time
        self.player = player
        self.perspective = perspective
        self.loadout = loadout
    }
}

public struct HUDCue: Codable, Sendable, Identifiable, Equatable {
    public var id = UUID()
    public let kind: HUDCueKind
    public let firstSeen: Double
    public var lastSeen: Double
    public var evidence: String
    public var ocrConfidence: Double
    public var samples: Int
    public var perspective: HUDPerspective
    public var deathOverlay: Bool
    public var player: String?
    public var life: Int?
    public var eliminationTarget: String?
    public var assistTarget: String?
    public var lowHealth: HUDHealth?
    public var rankedElimination: RankedElimination?
    public var cashGain: Int?
    public var cashGainObservedAt: Double?
    public var roundSecondsRemaining: Int?
    public var cashoutSequence: CashoutSequence?

    public init(
        kind: HUDCueKind, timestamp: Double, evidence: String, ocrConfidence: Double,
        perspective: HUDPerspective = .unknown, deathOverlay: Bool = false,
        player: String? = nil, cashGain: Int? = nil
    ) {
        self.kind = kind
        firstSeen = timestamp
        lastSeen = timestamp
        self.evidence = evidence
        self.ocrConfidence = ocrConfidence
        samples = 1
        self.perspective = perspective
        self.deathOverlay = deathOverlay
        self.player = player
        self.cashGain = cashGain
    }

    public var suitableForReel: Bool {
        // The team can earn a payout during a death card or a camera change.
        if kind.isObjective, cashGain != nil, ocrConfidence >= 0.8 { return true }
        if kind.isHeard { return true }
        guard samples >= 2, kind != .death, kind != .revivePrompt, kind != .reaction else { return false }
        if perspective == .spectator { return player != nil }
        return !deathOverlay
    }

    public var visibleOnRecordingTimeline: Bool { kind == .death ? samples >= 2 : suitableForReel }

    public static func detectedPlayerEliminations(in cues: [HUDCue]) -> Int {
        cues.filter { $0.kind == .elimination && $0.suitableForReel && $0.perspective == .firstPerson && !$0.deathOverlay }.count
    }

    /// Join nearby classifier windows into laughs. A laugh counts when its confidence, added up over the time it is
    /// heard, reaches 0.4. That way a softer laugh counts if it lasts, and the result does not hinge on where the
    /// windows fall. The limits come from six laughs the owner confirmed. False matches have not been measured.
    public static func laughter(in windows: [LaughterWindow]) -> [HUDCue] {
        var laughs: [HUDCue] = []
        var run: [LaughterWindow] = []
        func finish() {
            defer { run.removeAll(keepingCapacity: true) }
            let strength = run.reduce(0) { $0 + $1.confidence } * LaughterWindow.spacing
            guard strength >= 0.4, let first = run.first, let last = run.last else { return }
            let peak = run.map(\.confidence).max() ?? 0
            var cue = HUDCue(kind: .laughter, timestamp: first.start,
                             evidence: "Laughter heard in the recording audio (experimental)", ocrConfidence: min(1, peak))
            cue.lastSeen = last.end
            cue.samples = run.count
            laughs.append(cue)
        }
        for window in windows.sorted(by: { $0.start < $1.start })
            where window.confidence.isFinite && window.confidence >= 0.35 && window.end > window.start {
            if let last = run.last, window.start - last.end > 1.5 { finish() }
            run.append(window)
        }
        finish()
        return laughs
    }

    public var isWeakCashoutAction: Bool {
        (kind == .elimination || kind == .stealStopped) && samples == 1 && ocrConfidence >= 0.55 && player != nil
            && (perspective == .spectator || (perspective == .firstPerson && !deathOverlay))
    }

    public static func inferredFinalsMode(from cues: [HUDCue]) -> String? {
        cues.contains { $0.kind.isObjective && $0.suitableForReel } ? "Cashout" : nil
    }
}

/// One classifier window, in seconds from the start of the recording.
public struct LaughterWindow: Codable, Sendable, Equatable {
    public static let duration = 1.5
    /// Time between window starts. Windows overlap heavily so that a short laugh cannot fall between them.
    public static let spacing = 0.1875

    public let start: Double
    public let end: Double
    public let confidence: Double

    public init(start: Double, end: Double, confidence: Double) {
        self.start = start; self.end = end; self.confidence = confidence
    }
}

public struct RecordingTimeline: Codable, Sendable {
    public let range: ScanRange
    public let markers: [ReelProgressMarker]

    public init(range: ScanRange, cues: [HUDCue], reactions: [VoiceReaction] = []) {
        self.range = range
        let hud = cues.filter {
            $0.visibleOnRecordingTimeline && $0.firstSeen >= range.start && $0.firstSeen < range.end
        }.map(ReelProgressMarker.init)
        self.markers = (hud + reactions.filter { $0.time >= range.start && $0.time < range.end }
            .map(ReelProgressMarker.init)).sorted { $0.time < $1.time }
    }
}

public struct RankedPlayerSnapshot: Codable, Sendable, Equatable {
    public var hudName: String
    public var embarkID: String
    public var score: Int
    public var league: String?
    public var capturedAt: Date?
    public var source: MatchSource?
    public var clubRoster: Bool?

    public init(hudName: String, embarkID: String, score: Int, league: String? = nil, source: MatchSource? = nil) {
        self.hudName = hudName
        self.embarkID = embarkID
        self.score = score
        self.league = league
        self.source = source
    }

    public var nameKey: String {
        hudName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public func validated() throws -> Self {
        var snapshot = self
        snapshot.hudName = hudName.trimmingCharacters(in: .whitespacesAndNewlines)
        snapshot.embarkID = try MatchSnapshot.validatedEmbarkID(embarkID)
        snapshot.league = league?.trimmingCharacters(in: .whitespacesAndNewlines)
        if snapshot.league?.isEmpty == true { snapshot.league = nil }
        guard !snapshot.hudName.isEmpty, snapshot.hudName.utf8.count <= 80,
              (0...999_999_999).contains(score), (snapshot.league?.utf8.count ?? 0) <= 48,
              [snapshot.hudName, snapshot.league ?? ""].allSatisfy({
                  !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
              }) else {
            throw PlatformError.invalid("Enter a HUD name, a nonnegative ranked score, and a short league name.")
        }
        return snapshot
    }
}

public struct ReelPlayStats: Codable, Sendable, Equatable {
    public let firstAction: Double
    public let eliminations: Int
    public let teamWipes: Int
    public let assists: Int?
    public let teamCashGain: Int?
    public let roundSecondsRemaining: Int?

    public init(firstAction: Double, eliminations: Int, teamWipes: Int, teamCashGain: Int?, roundSecondsRemaining: Int?,
                assists: Int? = nil) {
        self.firstAction = firstAction
        self.eliminations = eliminations
        self.teamWipes = teamWipes
        self.assists = assists
        self.teamCashGain = teamCashGain
        self.roundSecondsRemaining = roundSecondsRemaining
    }
}

public struct ReelStory: Codable, Sendable, Equatable {
    public let title: String
    public let requiredActivity: [ReelActivityCue]
    public let requiredWindow: ScanRange?

    public init(title: String, requiredActivity: [ReelActivityCue], requiredWindow: ScanRange? = nil) {
        self.title = title
        self.requiredActivity = requiredActivity
        self.requiredWindow = requiredWindow
    }
}

public struct ReelCaption: Codable, Sendable, Equatable {
    public let kind: HUDCueKind
    public let timestamp: Double
    public let perspective: HUDPerspective
    public let player: String?
    public let cashGain: Int?
    public private(set) var play: ReelPlayStats?
    public var rankedPlayer: RankedPlayerSnapshot?
    public var matchRank: ReelMatchRank?
    public var lowHealth: HUDHealth?
    public var rankedElimination: RankedElimination?
    public var story: ReelStory?
    public var loadout: DetectedLoadout?
    public let cashoutSequence: CashoutSequence?

    public init(cue: HUDCue, play: ReelPlayStats? = nil, pointOfView: HUDCue? = nil, story: ReelStory? = nil) {
        self.kind = cue.kind
        self.timestamp = cue.firstSeen
        let subject = play == nil ? cue : pointOfView
        self.perspective = subject?.perspective ?? .unknown
        self.player = subject?.player
        self.cashGain = cue.cashGain
        self.play = play
        self.story = story
        cashoutSequence = cue.cashoutSequence
        lowHealth = cue.lowHealth
        rankedElimination = cue.rankedElimination
    }

    public func withRankedPlayer(from snapshots: [RankedPlayerSnapshot]) -> Self {
        var caption = self
        let key = player?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        caption.rankedPlayer = perspective == .unknown ? nil : snapshots.first { $0.nameKey == key }
        return caption
    }

    public func matchingRankContext(from previous: ReelCaption?) -> Self {
        guard let previous, let player, perspective == previous.perspective,
              player.caseInsensitiveCompare(previous.player ?? "") == .orderedSame else { return self }
        var caption = self
        caption.rankedPlayer = rankedPlayer ?? previous.rankedPlayer
        caption.matchRank = previous.matchRank
        return caption
    }

    public func withLoadout(from sightings: [LoadoutSighting], visibleSource: ScanRange) -> Self {
        guard let player = player.flatMap(WatchRoster.handle) else { return self }
        let matches = sightings.filter {
            $0.time >= visibleSource.start && $0.time < visibleSource.end && abs($0.time - timestamp) <= 4 &&
                $0.perspective == perspective && WatchRoster.handle($0.player) == player
        }
        let values = DetectedLoadout.distinct(matches.map(\.loadout))
        var caption = self
        caption.loadout = values.count == 1 ? values.first : nil
        return caption
    }

    /// Recount the events represented by this caption using their source times in the rendered play.
    public func withVisibleActivity(_ activity: [ReelActivityCue], includesAllObjectives: Bool,
                                    visibleSource: ScanRange? = nil) -> Self? {
        guard activity.contains(where: { $0.kind == kind && $0.time == timestamp }),
              let firstAction = activity.map(\.time).min() else { return nil }
        var caption = self
        let eliminations = activity.filter { $0.kind == .elimination }.count
        let wipes = activity.filter { $0.kind == .teamWipe }.count
        let gain = play == nil ? cashGain : play?.teamCashGain
        caption.play = ReelPlayStats(firstAction: firstAction, eliminations: eliminations, teamWipes: wipes,
                                    teamCashGain: includesAllObjectives ? gain : nil,
                                    roundSecondsRemaining: play?.roundSecondsRemaining,
                                    assists: activity.filter { $0.kind == .assist }.count)
        if let story, !story.requiredActivity.allSatisfy(activity.contains) { caption.story = nil }
        if let required = caption.story?.requiredWindow, let visibleSource,
           required.start < visibleSource.start || required.end > visibleSource.end {
            caption.story = nil
        }
        return caption
    }
}

public enum ReelEndReason: String, Codable, Sendable, Equatable {
    case activityGap, deathCard, perspectiveChange, editorLimit, scanEnd, quietAudio
}

/// Source-time elimination onsets and the gaps to play at 2×.
public struct ReelStreak: Codable, Sendable, Equatable {
    public let eliminations: [Double]
    public let fastForwards: [ScanRange]
    public let killNumbers: [Int]?
    public let lifeStart: Double?
    public var count: Int { killNumbers?.last ?? eliminations.count }

    public init(eliminations: [Double], fastForwards: [ScanRange], killNumbers: [Int]? = nil, lifeStart: Double? = nil) {
        self.eliminations = eliminations
        self.fastForwards = fastForwards
        self.killNumbers = killNumbers
        self.lifeStart = lifeStart
    }

    public func within(_ range: ScanRange) -> ReelStreak? {
        let indices = eliminations.indices.filter { eliminations[$0] >= range.start && eliminations[$0] < range.end }
        let kills = indices.map { eliminations[$0] }
        guard let first = kills.first, let last = kills.last, lifeStart != nil || kills.count >= 3 else { return nil }
        let numbers = killNumbers.flatMap { values in values.count == eliminations.count ? indices.map { values[$0] } : nil }
        return ReelStreak(eliminations: kills, fastForwards: fastForwards.filter {
            $0.start >= first && $0.end <= last && $0.duration > 0
        }, killNumbers: numbers, lifeStart: lifeStart)
    }

    public func elapsed(at source: Double, from start: Double) -> Double {
        source - start - fastForwards.reduce(0) { removed, gap in
            removed + max(0, min(source, gap.end) - max(start, gap.start)) / 2
        }
    }

    public func sourceTime(at elapsed: Double, from start: Double) -> Double {
        var source = start + elapsed
        for gap in fastForwards {
            let lower = max(start, gap.start)
            source += min(max(0, gap.end - lower) / 2, max(0, source - lower))
        }
        return source
    }
}

public struct ReelSegment: Codable, Sendable, Equatable {
    public let start: Double
    public let end: Double
    public let cues: [UUID]
    public var caption: ReelCaption?
    public var activity: [ReelActivityCue]?
    public var streak: ReelStreak?
    public var arena: ReelArena?
    public let endReason: ReelEndReason?
    public var duration: Double { end - start }

    public init(start: Double, end: Double, cues: [UUID], caption: ReelCaption? = nil, endReason: ReelEndReason? = nil,
                activity: [ReelActivityCue]? = nil, streak: ReelStreak? = nil, arena: ReelArena? = nil) {
        self.start = start
        self.end = end
        self.cues = cues
        self.caption = caption
        self.endReason = endReason
        self.activity = activity
        self.streak = streak
        self.arena = arena
    }
}

/// Features describe the play, without treating a reaction as a gameplay event.
public enum ClipPattern: String, Codable, Sendable {
    case voiceOnly, voiceWithAction, combat, multiKill, objective, support, streak, spectator, death
}

public struct ClipReview: Codable, Sendable {
    public let jobID: UUID
    public let index: Int
    public let rating: Int
    public let comment: String
    public let updatedAt: Date
    public let patterns: [ClipPattern]
    public let recordingID: UUID
    public let source: ScanRange
    public init(jobID: UUID, index: Int, rating: Int, comment: String, patterns: [ClipPattern], recordingID: UUID, source: ScanRange) {
        self.jobID = jobID; self.index = index; self.rating = rating; self.comment = comment
        self.patterns = patterns; self.recordingID = recordingID; self.source = source; updatedAt = Date()
    }
}

public struct ClipReviewItem: Codable, Sendable {
    public let jobID: UUID
    public let index: Int
    public let recordingID: UUID
    public let source: ScanRange
    public let playback: ScanRange
    public let streak: ReelStreak?
    public let title: String
    public let events: [ReelActivityCue]
    public let patterns: [ClipPattern]
    public let review: ClipReview?
    public let dialogue: DialogueContext?

    public init(report: ReelReport, index: Int, offset: Double, review: ClipReview?) {
        let segment = report.segments[index]
        streak = segment.streak
        jobID = report.jobID; recordingID = report.recordingID; self.index = index; self.review = review
        source = ScanRange(start: segment.start, end: segment.end)
        let length = segment.streak?.elapsed(at: segment.end, from: segment.start) ?? segment.duration
        playback = ScanRange(start: offset, end: offset + length)
        let nearby = report.cues.filter { cue in
            cue.firstSeen >= segment.start && cue.firstSeen < segment.end && cue.visibleOnRecordingTimeline
        }
        let reactions = (segment.activity ?? []).filter { $0.kind == .reaction }
        dialogue = report.dialogueContexts?.first { context in
            reactions.contains { $0.time == context.reactionTime }
        }
        events = (nearby.map(ReelActivityCue.init) + reactions).sorted { $0.time < $1.time }
        title = segment.caption?.story?.title ?? segment.caption?.kind.caption ??
            (reactions.isEmpty ? "Highlight" : "Voice reaction")
        patterns = Self.patterns(segment: segment, nearby: nearby)
    }

    public static func patterns(segment: ReelSegment, nearby: [HUDCue]) -> [ClipPattern] {
        let actions = nearby.filter { $0.suitableForReel && !$0.deathOverlay && !$0.kind.isHeard }
        let kills = actions.filter { $0.kind == .elimination }.count
        var result: [ClipPattern] = []
        if segment.activity?.contains(where: { $0.kind == .reaction }) == true {
            result.append(actions.isEmpty ? .voiceOnly : .voiceWithAction)
        }
        if kills > 0 { result.append(kills > 1 ? .multiKill : .combat) }
        if actions.contains(where: { $0.kind.isObjective }) { result.append(.objective) }
        if actions.contains(where: { $0.kind == .assist || $0.kind == .revive }) { result.append(.support) }
        if (segment.streak?.count ?? 0) >= 3 { result.append(.streak) }
        if actions.contains(where: { $0.perspective == .spectator }) { result.append(.spectator) }
        if nearby.contains(where: { $0.kind == .death }) { result.append(.death) }
        return result
    }
}

/// A small, regularized preference model. One rating per source window, even across re-renders.
public struct ClipPreferences: Sendable {
    private var weights: [ClipPattern: Double] = [:]
    private var byRecording: [UUID: [ClipReview]] = [:]
    public var hasFeedback: Bool { !byRecording.isEmpty }

    public init(reviews: [ClipReview] = []) {
        var seen = Set<String>()
        var samples: [ClipPattern: [Double]] = [:]
        for review in reviews.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            let key = "\(review.recordingID):\(review.source.start):\(review.source.end)"
            guard seen.insert(key).inserted else { continue }
            byRecording[review.recordingID, default: []].append(review)
            for pattern in review.patterns { samples[pattern, default: []].append(Double(review.rating - 3)) }
        }
        for (pattern, values) in samples {
            weights[pattern] = values.reduce(0, +) / Double(values.count + 4)
        }
    }

    public func adjustment(for patterns: [ClipPattern]) -> Double {
        guard !patterns.isEmpty else { return 0 }
        return patterns.reduce(0) { $0 + (weights[$1] ?? 0) } / Double(patterns.count)
    }

    /// Follow a reviewed play through small changes to the lead-in or tail.
    public func rating(for recording: UUID, source: ScanRange) -> Int? {
        byRecording[recording]?.first { review in
            let overlap = min(source.end, review.source.end) - max(source.start, review.source.start)
            return overlap > 0 && overlap >= 0.6 * max(source.duration, review.source.duration)
        }?.rating
    }
}

public struct ReelArena: Codable, Equatable, Sendable {
    public let map: String?
    public let mode: String?
    public var isRanked: Bool { Self.isRankedMode(mode) }

    public static func isRankedMode(_ mode: String?) -> Bool {
        ["ranked", "ranked cashout", "ranked tournament"].contains(mode?.trimmingCharacters(in: .whitespaces).lowercased() ?? "")
    }

    public init?(map: String?, mode: String?) {
        self.map = Self.label(map)
        self.mode = Self.label(mode)
        guard self.map != nil || self.mode != nil else { return nil }
    }

    private static func label(_ value: String?) -> String? {
        guard let value, value.utf8.count <= 96,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        let text = value.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    public static func at(_ timestamp: Double, in timeline: [RecordingMatchSpan],
                          linked: MatchSnapshot? = nil, fallbackMode: String? = nil) -> Self? {
        let matches = timeline.filter { timestamp >= $0.range.start && timestamp < $0.range.end }
        if matches.count == 1, let match = matches.first {
            let shot = match.captureStart.addingTimeInterval(timestamp)
            let rounds = match.rounds.filter { shot >= $0.startedAt && shot < $0.endedAt }
            let map = rounds.count == 1 ? rounds.first?.map : nil
            return Self(map: map ?? singleMap(match.map, rounds: match.rounds), mode: match.mode ?? fallbackMode)
        }
        let fallback = timeline.isEmpty ? linked : nil
        return Self(map: singleMap(fallback?.map, rounds: fallback?.rounds ?? []), mode: fallback?.mode ?? fallbackMode)
    }

    private static func singleMap(_ map: String?, rounds: [FinalsRoundWindow]) -> String? {
        let names = Set(rounds.compactMap(\.map))
        if names.isEmpty { return map }
        return names.count == 1 && rounds.allSatisfy { $0.map != nil } ? names.first : nil
    }
}

public enum ReelPresentation: String, Codable, Sendable {
    case framed, fullFrame
}

public enum ReelFrameStyle: String, Codable, CaseIterable, Sendable {
    case replayDesk, sideline, scorebar, contactSheet

    public static let defaultStyle: Self = .replayDesk
}

public struct ClipExportSettings: Codable, Sendable, Equatable {
    public enum Destination: String, Codable, Sendable { case subfolder, alongside, custom }

    public static let subfolderName = "Highlighter Clips"
    public let destination: Destination
    public let customPath: String?
    public let presentation: ReelPresentation?
    public let frameStyle: ReelFrameStyle?
    public var resolvedFrameStyle: ReelFrameStyle { frameStyle ?? .defaultStyle }

    public init(destination: Destination = .subfolder, customPath: String? = nil, presentation: ReelPresentation? = nil,
                frameStyle: ReelFrameStyle? = nil) {
        self.destination = destination
        self.customPath = customPath
        self.presentation = presentation
        self.frameStyle = frameStyle
    }
}

public struct PublishedClip: Codable, Sendable, Equatable {
    public let directory: String
    public let filename: String
    public let fingerprint: String
    public let modified: Double
    public let artifact: ReelArtifact

    public init(directory: String, filename: String, fingerprint: String, modified: Double, artifact: ReelArtifact) {
        self.directory = directory
        self.filename = filename
        self.fingerprint = fingerprint
        self.modified = modified
        self.artifact = artifact
    }

    public static func exportName(for label: String, jobID: UUID) -> String {
        let words = label.lowercased().split { !$0.isASCII || !($0.isLetter || $0.isNumber) }
        let slug = String(words.joined(separator: "-").prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return "Highlighter-\(slug.isEmpty ? "clip" : slug)--\(jobID.uuidString.lowercased()).mp4"
    }

    public static func exportID(for filename: String) -> UUID? {
        let name = filename.lowercased()
        guard name.hasPrefix("highlighter-"), name.hasSuffix(".mp4"), !name.contains("/"),
              let separator = name.range(of: "--", options: .backwards),
              separator.lowerBound >= name.index(name.startIndex, offsetBy: 12) else { return nil }
        return UUID(uuidString: String(name[separator.upperBound...].dropLast(4)))
    }
}

public struct ReelArtifact: Codable, Sendable, Equatable {
    public let duration: Double
    public let width: Int
    public let height: Int
    public let videoCodec: String
    public let audioTracks: Int
    public let fileSize: Int64
    public var savedPath: String?

    public init(duration: Double, width: Int, height: Int, videoCodec: String, audioTracks: Int, fileSize: Int64) {
        self.duration = duration
        self.width = width
        self.height = height
        self.videoCodec = videoCodec
        self.audioTracks = audioTracks
        self.fileSize = fileSize
    }
}

public struct ReelRenderCheckpoint: Codable, Sendable {
    public let artifact: ReelArtifact
    public let fingerprint: String
    public let sourceFolders: [String]
    public let title: String
    public let reel: ReelReport?

    public init(artifact: ReelArtifact, fingerprint: String, sourceFolders: [String], title: String, reel: ReelReport?) {
        self.artifact = artifact; self.fingerprint = fingerprint; self.sourceFolders = sourceFolders
        self.title = title; self.reel = reel
    }
}

public struct HighlightCounts: Codable, Sendable, Equatable {
    public var eliminations = 0
    public var teamWipes = 0
    public var objectives = 0
    public var assists = 0
    public var killStreaks: Int?

    public init(cues: [HUDCue], segments: [ReelSegment]) {
        let byID = Dictionary(cues.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var counted = Set<UUID>()
        let chains = segments.compactMap(\.streak).filter { $0.count >= 3 }
        let streaks = Set(chains.compactMap(\.lifeStart)).count + chains.filter { $0.lifeStart == nil }.count
        killStreaks = streaks > 0 ? streaks : nil
        for segment in segments {
            for id in segment.cues {
                guard let cue = byID[id], cue.firstSeen >= segment.start, cue.firstSeen < segment.end,
                      counted.insert(id).inserted else { continue }
                switch cue.kind {
                case .elimination: eliminations += 1
                case .teamWipe: teamWipes += 1
                case .assist: assists += 1
                case .cashoutComplete, .cashoutSteal, .stealStopped: objectives += 1
                default: break
                }
            }
        }
    }
}

public struct ReelIdentity: Codable, Sendable, Equatable {
    public let headline: String
    public let mode: String
    public let date: String
    public var title: String { "\(headline) · \(mode) · \(date)" }

    public init(recording: Recording, cues: [HUDCue], segments: [ReelSegment], timeZone: TimeZone = .current) {
        let included = cues.filter { cue in
            cue.suitableForReel && segments.contains {
                $0.start <= cue.firstSeen && cue.firstSeen < $0.end && $0.cues.contains(cue.id)
            }
        }
        let counts = Dictionary(grouping: included, by: \.kind).mapValues(\.count)
        let legacy = segments.allSatisfy { $0.caption == nil }
        let kinds: [HUDCueKind] = legacy ? [.cashoutSteal, .cashoutComplete, .stealStopped, .teamWipe, .elimination, .assist, .revive]
            : [.teamWipe, .elimination, .assist, .cashoutSteal, .stealStopped, .cashoutComplete, .revive, .laughter, .frustration]
        let streaks = segments.compactMap(\.streak)
        let lives = Dictionary(grouping: streaks.filter { $0.lifeStart != nil }, by: \.lifeStart)
        let visibleStreaks = lives.values.map { Set($0.flatMap(\.eliminations)).count } +
            streaks.filter { $0.lifeStart == nil }.map { $0.eliminations.count }
        if segments.count == 1, let story = segments.first?.caption?.story {
            headline = story.title
        } else if let longest = visibleStreaks.max(), longest >= 3 {
            headline = "\(longest)-kill streak highlights"
        } else if let story = segments.compactMap(\.caption).first(where: {
            $0.kind == .stealStopped || $0.story?.requiredWindow != nil
        })?.story {
            headline = story.title
        } else if let kind = kinds.first(where: { counts[$0, default: 0] > 0 }) {
            let count = counts[kind, default: 0]
            switch (kind, count) {
            case (.teamWipe, 2...): headline = "\(count) Team Wipes"
            case (.elimination, 2...): headline = "\(count) Eliminations"
            case (.assist, 2...): headline = "\(count) Assists"
            case (.cashoutSteal, 2...): headline = "\(count) Cashout Steals"
            case (.cashoutComplete, 2...): headline = "\(count) Cashouts Completed"
            case (.stealStopped, 2...): headline = "\(count) Steals Stopped"
            default: headline = kind.caption.capitalized
            }
        } else if segments.contains(where: { $0.activity?.contains(where: { $0.kind == .reaction }) == true }) {
            headline = segments.count == 1 ? "Voice reaction" : "Voice reactions"
        } else {
            headline = segments.count == 1 ? "Highlight Play" : "Highlights"
        }
        mode = recording.linkedGameMode ?? recording.detectedGameMode ?? HUDCue.inferredFinalsMode(from: cues)
            ?? "THE FINALS"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_NZ")
        formatter.timeZone = timeZone
        formatter.dateFormat = "d MMM yyyy"
        date = formatter.string(from: recording.recordedAt)
    }
}

public struct ReelReport: Codable, Sendable {
    public static let currentEditorVersion = 10
    public let jobID: UUID
    public let recordingID: UUID
    public let sourceFingerprint: String
    public let detector: String
    public let detectorVersion: Int
    public let range: ScanRange
    public let decodedFrames: Int
    public let sampledFrames: Int
    public let scanSeconds: Double
    public let cues: [HUDCue]
    public let segments: [ReelSegment]
    public var artifact: ReelArtifact?
    public let posterTime: Double?
    public var identity: ReelIdentity?
    public let graphicsVersion: Int?
    public let cashoutContextReviewed: Bool?
    public let cashoutSequenceReviewed: Bool?
    public let pointBreakHUD: Bool?
    public let editorVersion: Int?
    public let finalsContext: FinalsContextState?
    public let presentation: ReelPresentation?
    public let loadoutSightings: [LoadoutSighting]?
    /// nil means the audio has not been analyzed. An empty result is reusable.
    public let voiceReactions: [VoiceReaction]?
    /// An empty array means the on-device pass found no useful speech.
    public let dialogueContexts: [DialogueContext]?
    public let laughterReviewed: Bool?
    public let frustrationReviewed: Bool?

    public func needsLaughterReview(for selection: HighlightSelection) -> Bool {
        laughterReviewed != true && selection.events.contains(.laughter)
    }

    public func needsFrustrationReview(for selection: HighlightSelection) -> Bool {
        frustrationReviewed != true && selection.events.contains(.frustration)
    }

    public var needsCashoutSequenceReview: Bool {
        cashoutSequenceReviewed != true && cues.contains {
            $0.kind == .cashoutComplete && $0.suitableForReel && ($0.cashGain ?? 0) > 0
        }
    }

    public var needsCashoutContextReview: Bool {
        guard cashoutContextReviewed != true else { return false }
        let payouts = cues.filter { $0.kind == .cashoutComplete && $0.suitableForReel }
        return cues.contains { cue in
            cue.isWeakCashoutAction && payouts.contains { (0...8).contains($0.firstSeen - cue.firstSeen) }
        }
    }

    public init(
        jobID: UUID, recordingID: UUID, sourceFingerprint: String, detector: String, detectorVersion: Int,
        range: ScanRange, decodedFrames: Int, sampledFrames: Int, scanSeconds: Double,
        cues: [HUDCue], segments: [ReelSegment], artifact: ReelArtifact?, posterTime: Double? = nil,
        identity: ReelIdentity? = nil, graphicsVersion: Int? = nil, cashoutContextReviewed: Bool? = nil,
        cashoutSequenceReviewed: Bool? = nil, pointBreakHUD: Bool? = nil,
        editorVersion: Int? = ReelReport.currentEditorVersion, finalsContext: FinalsContextState? = nil,
        presentation: ReelPresentation? = nil, loadoutSightings: [LoadoutSighting]? = nil,
        voiceReactions: [VoiceReaction]? = nil, dialogueContexts: [DialogueContext]? = nil,
        laughterReviewed: Bool? = nil, frustrationReviewed: Bool? = nil
    ) {
        self.jobID = jobID
        self.recordingID = recordingID
        self.sourceFingerprint = sourceFingerprint
        self.detector = detector
        self.detectorVersion = detectorVersion
        self.range = range
        self.decodedFrames = decodedFrames
        self.sampledFrames = sampledFrames
        self.scanSeconds = scanSeconds
        self.cues = cues
        self.segments = segments
        self.artifact = artifact
        self.posterTime = posterTime
        self.identity = identity
        self.graphicsVersion = graphicsVersion
        self.cashoutContextReviewed = cashoutContextReviewed
        self.cashoutSequenceReviewed = cashoutSequenceReviewed
        self.pointBreakHUD = pointBreakHUD
        self.editorVersion = editorVersion
        self.finalsContext = finalsContext
        self.presentation = presentation
        self.loadoutSightings = loadoutSightings
        self.voiceReactions = voiceReactions
        self.dialogueContexts = dialogueContexts
        self.laughterReviewed = laughterReviewed
        self.frustrationReviewed = frustrationReviewed
    }

    public static func filename(jobID: UUID) -> String { jobID.uuidString + ".mp4" }
}


public enum MediaFingerprint {
    public static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
