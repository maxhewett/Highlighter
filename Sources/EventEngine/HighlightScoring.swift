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
    private struct EliminationBanner: Hashable {
        let target: String
        let perspective: String
        let player: String?
        let deathOverlay: Bool

        init?(_ cue: HUDCue) {
            guard cue.kind == .elimination else { return nil }
            if let confirmedTarget = cue.eliminationTarget {
                target = confirmedTarget
            } else {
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

    public static func mergingRepeatedEliminationBanners(_ cues: [HUDCue]) -> [HUDCue] {
        var merged: [HUDCue] = []
        var episodes: [EliminationBanner: Int] = [:]
        for cue in cues.sorted(by: {
            if $0.firstSeen != $1.firstSeen { return $0.firstSeen < $1.firstSeen }
            return $0.id.uuidString < $1.id.uuidString
        }) {
            guard let banner = EliminationBanner(cue) else {
                merged.append(cue)
                continue
            }
            if let index = episodes[banner], cue.firstSeen - merged[index].lastSeen <= 1.5 {
                // Preserve the first occurrence for the edit and the last sighting for boundary planning.
                merged[index].lastSeen = max(merged[index].lastSeen, cue.lastSeen)
                merged[index].ocrConfidence = max(merged[index].ocrConfidence, cue.ocrConfidence)
                merged[index].samples = max(merged[index].samples, cue.samples)
            } else {
                episodes[banner] = merged.count
                merged.append(cue)
            }
        }
        return merged
    }

    public static let finalsWeights: [String: Double] = [
        "elimination": 2, "assist": 1, "teamWipe": 11, "cashoutComplete": 12,
        "cashoutSteal": 13, "stealStopped": 12, "revive": 1,
    ]

    public static func cueScore(_ cue: HUDCue) -> Double {
        let weight = finalsWeights[cue.kind.rawValue] ?? 0
        let scoreboardBonus = cue.cashGain == nil ? 0.0 : 2.0
        return weight * cue.ocrConfidence + scoreboardBonus
    }

    public static func sharesCombatView(_ lhs: HUDCue, _ rhs: HUDCue) -> Bool {
        guard !lhs.deathOverlay, !rhs.deathOverlay else { return false }
        let first = lhs.player?.lowercased(), second = rhs.player?.lowercased()
        if lhs.perspective == .spectator || rhs.perspective == .spectator {
            return lhs.perspective == .spectator && rhs.perspective == .spectator && first != nil && first == second
        }
        return first == nil || second == nil || first == second
    }

    public static func wipeEliminations(near wipe: HUDCue, in cues: [HUDCue]) -> [HUDCue] {
        cues.filter {
            $0.kind == .elimination && $0.suitableForReel && sharesCombatView($0, wipe) &&
                $0.firstSeen >= wipe.firstSeen - 8 && $0.firstSeen <= wipe.firstSeen + 0.6
        }
    }

    public static func caption(for cues: [HUDCue], from start: Double, to end: Double,
                               participation: [HUDCue]? = nil) -> ReelCaption? {
        var seen = Set<UUID>()
        let eligible = mergingRepeatedEliminationBanners(cues.filter {
            $0.suitableForReel && $0.firstSeen >= start && $0.firstSeen < end && seen.insert($0.id).inserted
        })
        let included = eligible.filter { $0.kind != .teamWipe || !wipeEliminations(near: $0, in: participation ?? eligible).isEmpty }
        let recentStop = included.last(where: { stop in
            stop.kind == .stealStopped && included.contains {
                $0.kind == .cashoutComplete && (0...3).contains($0.firstSeen - stop.firstSeen)
            }
        })
        guard let primary = recentStop ?? included.filter({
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
            roundSecondsRemaining: primary.kind.isObjective ? primary.roundSecondsRemaining : nil
        )
        return ReelCaption(cue: primary, play: stats, pointOfView: pointOfView,
                           story: story(for: primary, clips: included))
    }

    private static func story(for primary: HUDCue, clips: [HUDCue]) -> ReelStory? {
        func title(_ text: String, needs cues: [HUDCue] = [], window: ScanRange? = nil) -> ReelStory {
            ReelStory(title: text, requiredActivity: ([primary] + cues).map(ReelActivityCue.init), requiredWindow: window)
        }
        func actor(_ cue: HUDCue) -> String? {
            guard cue.perspective == .spectator || (cue.perspective == .firstPerson && !cue.deathOverlay),
                  let player = cue.player, !player.isEmpty else { return nil }
            return player
        }
        switch primary.kind {
        case .stealStopped:
            let name = actor(primary)
            let action = name.map { "\($0) stops a cashout steal" } ?? "Cashout steal stopped"
            if let seconds = primary.roundSecondsRemaining, (1...3).contains(seconds) {
                return title("\(action) with \(seconds)s left in the round")
            }
            if let payout = clips.first(where: {
                $0.kind == .cashoutComplete && (0...2).contains($0.firstSeen - primary.firstSeen)
            }) {
                return title("\(action) just before payout", needs: [payout])
            }
            return title(action)
        case .cashoutComplete:
            if let sequence = primary.cashoutSequence {
                if let defender = clips.last(where: {
                   $0.kind == .elimination && actor($0) != nil &&
                       $0.firstSeen >= sequence.contest.start && $0.firstSeen <= sequence.contest.end + 3.0
                }), let name = actor(defender) {
                    return title("\(name) defends the cashout against a late steal", needs: [defender], window: sequence.contest)
                }
                return title("The team holds the cashout through a late steal", window: sequence.contest)
            }
            let recent = clips.filter { clip in
                clip.kind == .elimination && (0...7).contains(primary.firstSeen - clip.firstSeen) && actor(clip) != nil
            }
            if let latest = recent.last, let name = actor(latest),
               recent.allSatisfy({ actor($0)?.lowercased() == name.lowercased() }),
               primary.player == nil || primary.player?.lowercased() == name.lowercased() {
                let action = recent.count == 1 ? "gets an elimination" : "gets \(recent.count) eliminations"
                return title("\(name) \(action) before the cashout", needs: recent)
            }
            return title(primary.cashGain != nil ? "The team banks the cashout" : "Cashout pays out")
        case .cashoutSteal:
            if primary.evidence.uppercased().filter(\.isLetter).hasPrefix("STOLECASHOUT"), let name = actor(primary) {
                return title("\(name) steals the cashout")
            }
            return title("Cashout changes hands")
        case .elimination:
            let kills = clips.filter { $0.kind == .elimination }
            if let name = actor(primary), kills.allSatisfy({ actor($0)?.lowercased() == name.lowercased() }) {
                return title(kills.count == 1 ? "\(name) gets an elimination" : "\(name) gets \(kills.count) eliminations",
                             needs: kills.filter { $0.id != primary.id })
            }
            return nil
        default:
            return nil
        }
    }

    public static func score(_ events: [GameplayEvent], preferences: ClippingPreferences) -> Double {
        let base = events.reduce(0.0) { $0 + (preferences.weights[$1.kind] ?? 0) * $1.confidence }
        let eliminations = events.filter { $0.kind == "elimination" }.count
        return base + Double(max(0, eliminations - 1)) * 1.5
    }
}
