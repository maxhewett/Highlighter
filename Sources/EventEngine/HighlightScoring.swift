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
    public static let finalsWeights: [String: Double] = [
        "elimination": 2, "assist": 1, "teamWipe": 11, "cashoutComplete": 12,
        "cashoutSteal": 13, "stealStopped": 12, "revive": 1,
    ]

    public static func cueScore(_ cue: HUDCue) -> Double {
        let weight = finalsWeights[cue.kind.rawValue] ?? 0
        let scoreboardBonus = cue.cashGain == nil ? 0.0 : 2.0
        return weight * cue.ocrConfidence + scoreboardBonus
    }

    public static func caption(for cues: [HUDCue], from start: Double, to end: Double) -> ReelCaption? {
        var seen = Set<UUID>()
        let included = cues.filter {
            $0.suitableForReel && $0.firstSeen >= start && $0.firstSeen < end && seen.insert($0.id).inserted
        }
        guard let primary = included.filter({
            $0.player != nil || $0.kind.isObjective || $0.kind == .teamWipe || $0.kind == .elimination
        }).max(by: { cueScore($0) < cueScore($1) }),
              let firstAction = included.map(\.firstSeen).min() else { return nil }

        let eliminations = included.filter { $0.kind == .elimination }
        let perspectives = eliminations.isEmpty ? [primary] : eliminations
        let candidate = perspectives.first
        let name = candidate?.player?.lowercased()
        let consistent = name != nil && (perspectives.count == 1 || candidate?.perspective != .unknown) &&
            perspectives.allSatisfy { $0.player?.lowercased() == name && $0.perspective == candidate?.perspective } &&
            (primary.player == nil || (primary.player?.lowercased() == name && primary.perspective == candidate?.perspective))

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
        return ReelCaption(cue: primary, play: stats, pointOfView: consistent ? candidate : nil)
    }

    public static func score(_ events: [GameplayEvent], preferences: ClippingPreferences) -> Double {
        let base = events.reduce(0.0) { $0 + (preferences.weights[$1.kind] ?? 0) * $1.confidence }
        let eliminations = events.filter { $0.kind == "elimination" }.count
        return base + Double(max(0, eliminations - 1)) * 1.5
    }
}
