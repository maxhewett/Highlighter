import Foundation
import SharedModels

public struct ClippingPreferences: Codable, Sendable {
    public var before: Double = 8; public var after: Double = 5; public var minimumDuration: Double = 6; public var maximumDuration: Double = 45
    public var groupingInterval: Double = 6; public var minimumConfidence: Double = 0.7; public var minimumScore: Double = 1; public var maximumHighlights: Int = 20
    public var weights: [String: Double] = ["elimination": 1, "death": 0.2, "teamWipe": 6, "cashoutSteal": 8, "victory": 5, "revive": 2]
    public init() {}
    public func validate() throws {
        guard [before, after, minimumDuration, maximumDuration, groupingInterval, minimumConfidence, minimumScore].allSatisfy(\.isFinite), before >= 0, after >= 0, minimumDuration > 0, maximumDuration >= minimumDuration, groupingInterval >= 0, (0...1).contains(minimumConfidence), maximumHighlights >= 0, weights.values.allSatisfy({ $0.isFinite && $0 >= 0 }) else { throw PlatformError.invalid("Invalid clipping preferences") }
    }
}
public enum HighlightScoring {
    private struct CombatBanner: Hashable {
        let kind: HUDCueKind
        let target: String
        let perspective: String
        let player: String?
        let deathOverlay: Bool

        init?(_ cue: HUDCue) {
            guard cue.kind == .elimination || cue.kind == .assist else { return nil }
            kind = cue.kind
            if let confirmedTarget = cue.kind == .elimination ? cue.eliminationTarget : cue.assistTarget {
                target = confirmedTarget
            } else {
                guard cue.kind == .elimination else { return nil }
                let words = cue.evidence.uppercased().split { !$0.isLetter && !$0.isNumber }
                guard words.first == "ELIMINATED", words.count > 1, words[1] != "BY" else { return nil }
                target = words.dropFirst().joined(separator: " ")
            }
            guard target.count >= 3 else { return nil }
            perspective = cue.perspective.rawValue
            player = cue.player?.lowercased()
            deathOverlay = cue.deathOverlay
        }
    }

    public static func mergingRepeatedCombatBanners(_ cues: [HUDCue]) -> [HUDCue] {
        var merged: [HUDCue] = []
        var episodes: [CombatBanner: Int] = [:]
        for cue in cues.sorted(by: {
            if $0.firstSeen != $1.firstSeen { return $0.firstSeen < $1.firstSeen }
            return $0.id.uuidString < $1.id.uuidString
        }) {
            guard let banner = CombatBanner(cue) else {
                merged.append(cue)
                continue
            }
            if let index = episodes[banner], cue.firstSeen - merged[index].lastSeen <= 1.5 {
                // Preserve the first occurrence for the edit and the last sighting for boundary planning.
                merged[index].lastSeen = max(merged[index].lastSeen, cue.lastSeen)
                merged[index].ocrConfidence = max(merged[index].ocrConfidence, cue.ocrConfidence)
                merged[index].samples = max(merged[index].samples, cue.samples)
                if cue.firstSeen - merged[index].firstSeen <= 0.55 {
                    merged[index].lowHealth = merged[index].lowHealth ?? cue.lowHealth
                }
                merged[index].rankedElimination = merged[index].rankedElimination ?? cue.rankedElimination
            } else {
                episodes[banner] = merged.count
                merged.append(cue)
            }
        }
        return merged
    }

    public static let finalsWeights: [String: Double] = [
        "elimination": 2.5, "assist": 1.5, "teamWipe": 11, "cashoutComplete": 0.5,
        "cashoutSteal": 3, "stealStopped": 5, "revive": 1.5, "laughter": 1, "frustration": 1,
    ]

    public static func cueScore(_ cue: HUDCue) -> Double {
        let weight = finalsWeights[cue.kind.rawValue] ?? 0
        return weight * cue.ocrConfidence
    }

    public static func sharesCombatView(_ lhs: HUDCue, _ rhs: HUDCue) -> Bool {
        let first = lhs.player?.lowercased(), second = rhs.player?.lowercased()
        if lhs.perspective == .spectator || rhs.perspective == .spectator {
            return lhs.perspective == .spectator && rhs.perspective == .spectator && first != nil && first == second
        }
        guard !lhs.deathOverlay, !rhs.deathOverlay else { return false }
        if let leftLife = lhs.life, let rightLife = rhs.life, leftLife != rightLife { return false }
        return first == nil || second == nil || first == second
    }

    public static func wipeEliminations(near wipe: HUDCue, in cues: [HUDCue]) -> [HUDCue] {
        cues.filter {
            $0.kind == .elimination && $0.suitableForReel && sharesCombatView($0, wipe) &&
                $0.firstSeen >= wipe.firstSeen - 8 && $0.firstSeen <= wipe.firstSeen + 0.6
        }
    }

    public struct Moment: Sendable {
        public let score: Double
        public let primary: HUDCue
        public let story: ReelStory
        public let isStreakSetup: Bool
    }

    /// Qualify the play from the actions that will actually be visible in the edit.
    public static func moment(in cues: [HUDCue], selection: HighlightSelection, streak: ReelStreak? = nil,
                              participation: [HUDCue]? = nil) -> Moment? {
        let enabled = mergingRepeatedCombatBanners(cues.filter {
            $0.suitableForReel && selection.events.contains($0.kind)
        })
        let kills = enabled.filter { $0.kind == .elimination }
        let acts = enabled.filter { $0.kind == .elimination || $0.kind == .assist || $0.kind == .revive }
        var moments: [Moment] = []
        func add(_ primary: HUDCue, _ text: String, score: Double, evidence: [HUDCue] = [], window: ScanRange? = nil,
                 streakSetup: Bool = false) {
            let ids = Set(evidence.map(\.id)).union([primary.id])
            let required = enabled.filter { ids.contains($0.id) }.map(ReelActivityCue.init)
            moments.append(Moment(score: score + primary.ocrConfidence * 0.1, primary: primary,
                                  story: ReelStory(title: text, requiredActivity: required, requiredWindow: window),
                                  isStreakSetup: streakSetup))
        }
        for kill in kills where kill.perspective == .firstPerson {
            guard let player = namedActor(kill) else { continue }
            if let health = kill.lowHealth, health.isLow {
                add(kill, "\(player) takes one down on low health", score: 10)
            }
            if let rank = kill.rankedElimination, rank.opponentScore > rank.playerScore {
                add(kill, "\(player) takes down a higher-RS opponent", score: 8.5)
            }
        }
        if let streak, selection.events.contains(.elimination) {
            let chain = kills.filter { streak.eliminations.contains($0.firstSeen) && $0.perspective == .firstPerson }
            let ordinal = streak.count
            if let last = chain.last, ordinal >= max(3, selection.minimumEvents) {
                let player = namedActor(last) ?? "The player"
                let count = countWord(chain.count)
                let text: String
                if chain.count == ordinal {
                    text = "\(player) strings together \(count) kills"
                } else if chain.count == 1 {
                    text = "\(player) adds another kill to the streak"
                } else {
                    text = "\(player) adds \(count) kills to the streak"
                }
                add(last, text, score: 10 + Double(min(chain.count, 12)) * 2.4 + Double(min(ordinal, 12)) * 0.4,
                    evidence: chain)
            } else if let last = chain.last, streak.lifeStart != nil {
                let player = namedActor(last) ?? "The player"
                let text = ordinal == 1 ? "\(player) starts a streak" : "\(player) adds to the streak"
                add(last, text, score: 2.5 + Double(chain.count), evidence: chain, streakSetup: true)
            }
        }
        for (index, first) in acts.enumerated() {
            let window = acts.dropFirst(index).prefix { $0.firstSeen - first.firstSeen <= selection.windowSeconds }
                .filter { $0.id == first.id || sharesCombatView(first, $0) }
            let groupedKills = window.filter { $0.kind == .elimination }
            let assists = window.filter { $0.kind == .assist }
            guard window.count >= selection.minimumEvents else { continue }
            if let kill = groupedKills.first {
                if groupedKills.count >= 2 {
                    let count = countWord(groupedKills.count)
                    let text = sharedActor(in: groupedKills).map { "\($0) takes down \(count)" } ?? "\(count.capitalized) takedowns"
                    add(kill, text, score: 5 + Double(groupedKills.count) * 2.2, evidence: groupedKills)
                } else if !assists.isEmpty {
                    let text = sharedActor(in: window).map { "\($0) takes one down and lends a hand" } ?? "A takedown and a helping hand"
                    add(kill, text, score: 6.5 + Double(assists.count) * 1.2, evidence: window)
                } else if window.count > 1 {
                    let text = sharedActor(in: window).map { "\($0) takes one down and gets a teammate back up" } ?? "A takedown and a revival"
                    add(kill, text, score: 6.5, evidence: window)
                } else {
                    add(kill, namedActor(kill).map { "\($0) takes one down" } ?? "Elimination", score: 2)
                }
            } else if let assist = assists.first, assists.count >= max(3, selection.minimumEvents) {
                let count = countWord(assists.count)
                let text = sharedActor(in: assists).map { "\($0) helps take down \(count)" } ?? "\(count.capitalized) assists"
                add(assist, text, score: 5 + Double(assists.count) * 1.3, evidence: assists)
            } else if first.kind == .revive {
                let text = namedActor(first).map { "\($0) gets a teammate back up" } ?? "A teammate gets back up"
                add(first, text, score: 2 + Double(window.count), evidence: window)
            }
        }
        for cue in enabled where cue.kind.isObjective || cue.kind == .teamWipe {
            switch cue.kind {
            case .teamWipe:
                let confirmed = wipeEliminations(near: cue, in: participation ?? kills)
                if let first = confirmed.first {
                    let window = ScanRange(start: min(first.firstSeen, cue.firstSeen), end: max(first.firstSeen, cue.firstSeen))
                    let text = sharedActor(in: confirmed).map { "\($0) helps wipe the opposing team" } ?? "Team wipe"
                    add(cue, text, score: 11 + Double(confirmed.count), evidence: confirmed, window: window)
                }
            case .cashoutSteal, .stealStopped:
                let personal = isPersonalObjective(cue)
                let fight = objectiveFight(near: cue, in: kills)
                guard personal || !fight.isEmpty else { continue }
                let player = personal ? namedActor(cue) : nil
                if cue.kind == .stealStopped {
                    let action = player.map { "\($0) stops the steal" } ?? "Steal stopped"
                    if let seconds = cue.roundSecondsRemaining, (1...3).contains(seconds) {
                        let time = seconds == 1 ? "one second" : "\(countWord(seconds)) seconds"
                        add(cue, "\(action) with \(time) on the round clock", score: 14, evidence: fight)
                    } else if let payout = enabled.first(where: {
                        $0.kind == .cashoutComplete && (0...2).contains($0.firstSeen - cue.firstSeen)
                    }) {
                        add(cue, "\(action) just before payout", score: 13, evidence: fight + [payout])
                    } else {
                        add(cue, action, score: 11, evidence: fight)
                    }
                } else {
                    add(cue, player.map { "\($0) steals the cashout" } ?? "The fight for the cashout", score: 10, evidence: fight)
                }
            case .cashoutComplete:
                let sequence = cue.cashoutSequence
                let defenders = cashoutDefenders(near: cue, in: kills)
                if let defender = defenders.last, let sequence {
                    let who = namedActor(defender).map { "\($0) defends" } ?? "The team defends"
                    add(cue, "\(who) the cashout against a late steal", score: 14, evidence: [defender], window: sequence.contest)
                } else if selection.includeRoutineCashouts == true {
                    add(cue, "Cashout pays out", score: 0.5)
                }
            default: break
            }
        }
        // A longer laugh ranks higher. Multi-event combat and objective plays keep their own titles.
        for laugh in enabled where laugh.kind == .laughter {
            add(laugh, "A good laugh", score: 3 + min(8, max(0, laugh.lastSeen - laugh.firstSeen)) * 0.4)
        }
        for moment in enabled where moment.kind == .frustration {
            add(moment, "A frustrating moment", score: 2.5 + min(8, max(0, moment.lastSeen - moment.firstSeen)) * 0.4)
        }
        return moments.max { $0.score < $1.score }
    }

    private static func namedActor(_ cue: HUDCue) -> String? {
        guard cue.perspective == .spectator || (cue.perspective == .firstPerson && !cue.deathOverlay),
              let player = cue.player, !player.isEmpty else { return nil }
        return player
    }

    private static func sharedActor(in cues: some Collection<HUDCue>) -> String? {
        guard let first = cues.first, let player = namedActor(first),
              cues.allSatisfy({ namedActor($0)?.caseInsensitiveCompare(player) == .orderedSame }) else { return nil }
        return player
    }

    private static func countWord(_ count: Int) -> String {
        let words = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
        return words.indices.contains(count) ? words[count] : String(count)
    }

    public static func isPersonalObjective(_ cue: HUDCue) -> Bool {
        guard namedActor(cue) != nil else { return false }
        let text = cue.evidence.uppercased().filter(\.isLetter)
        switch cue.kind {
        case .cashoutSteal: return text.hasPrefix("STOLECASHOUT")
        case .stealStopped: return text.hasPrefix("STOPPEDASTEAL")
        default: return false
        }
    }

    public static func objectiveFight(near cue: HUDCue, in kills: [HUDCue]) -> [HUDCue] {
        kills.filter { sharesCombatView($0, cue) && abs($0.firstSeen - cue.firstSeen) <= 4 }
    }

    public static func cashoutDefenders(near payout: HUDCue, in kills: [HUDCue]) -> [HUDCue] {
        guard let contest = payout.cashoutSequence?.contest else { return [] }
        return kills.filter { kill in
            namedActor(kill) != nil && (payout.player == nil || sharesCombatView(kill, payout)) &&
                kill.firstSeen >= contest.start && kill.firstSeen <= contest.end + 3
        }
    }

    public static func caption(for cues: [HUDCue], from start: Double, to end: Double,
                               participation: [HUDCue]? = nil, moment: Moment? = nil) -> ReelCaption? {
        var seen = Set<UUID>()
        let eligible = mergingRepeatedCombatBanners(cues.filter {
            $0.suitableForReel && $0.firstSeen >= start && $0.firstSeen < end && seen.insert($0.id).inserted
        })
        let included = eligible.filter { $0.kind != .teamWipe || !wipeEliminations(near: $0, in: participation ?? eligible).isEmpty }
        let recentStop = included.last(where: { stop in
            stop.kind == .stealStopped && included.contains {
                $0.kind == .cashoutComplete && (0...3).contains($0.firstSeen - stop.firstSeen)
            }
        })
        guard let primary = moment?.primary ?? recentStop ?? included.filter({
            $0.player != nil || $0.kind.isObjective || $0.kind == .teamWipe || $0.kind == .elimination
        }).max(by: { cueScore($0) < cueScore($1) }),
              let firstAction = included.map(\.firstSeen).min() else { return nil }

        let eliminations = included.filter { $0.kind == .elimination }
        let perspectives = eliminations.isEmpty ? [primary] : eliminations
        let candidate = perspectives.first { $0.player != nil && $0.perspective != .unknown } ?? perspectives.first
        let pointOfView = candidate.flatMap { subject -> HUDCue? in
            guard subject.player != nil, perspectives.count == 1 || subject.perspective != .unknown,
                  perspectives.allSatisfy({ sharesCombatView(subject, $0) }),
                  primary.player == nil || sharesCombatView(subject, primary) else { return nil }
            return subject
        }

        var cashChanges: [Double: Int] = [:]
        var legacyCashGain = 0
        for cue in included where cue.kind.isObjective {
            guard let amount = cue.cashGain, amount > 0, amount <= 2_000_000 else { continue }
            if let time = cue.cashGainObservedAt, time.isFinite, time >= start, time < end {
                cashChanges[time] = max(cashChanges[time, default: 0], amount)
            } else if cue.cashGainObservedAt == nil {
                // Older reports can attach one scoreboard increase to several banners.
                legacyCashGain = max(legacyCashGain, amount)
            }
        }
        let gain = max(legacyCashGain, cashChanges.values.reduce(0, +))
        let stats = ReelPlayStats(
            firstAction: firstAction, eliminations: eliminations.count,
            teamWipes: included.filter { $0.kind == .teamWipe }.count,
            teamCashGain: gain > 0 ? gain : nil,
            roundSecondsRemaining: primary.kind.isObjective ? primary.roundSecondsRemaining : nil,
            assists: included.filter { $0.kind == .assist }.count
        )
        return ReelCaption(cue: primary, play: stats, pointOfView: pointOfView,
                           story: moment?.story)
    }

    public static func score(_ events: [GameplayEvent], preferences: ClippingPreferences) -> Double {
        let base = events.reduce(0.0) { $0 + (preferences.weights[$1.kind] ?? 0) * $1.confidence }
        let eliminations = events.filter { $0.kind == "elimination" }.count
        return base + Double(max(0, eliminations - 1)) * 1.5
    }
}
