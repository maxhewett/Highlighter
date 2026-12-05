import EventEngine
import Foundation
import SharedModels

public struct PlannedPlay: Sendable {
    public let segment: ReelSegment
    /// Optional search around the opening cut for the start of a burst of audio activity.
    public let audioLeadWindow: ScanRange?
    /// An optional search window after the last protected cue.
    public let audioCutWindow: ScanRange?

    public func cutting(at quietTime: Double?, startingAt leadTime: Double? = nil) -> ReelSegment {
        let start: Double
        if let leadTime, let window = audioLeadWindow, (window.start...segment.start).contains(leadTime) {
            start = leadTime
        } else {
            start = segment.start
        }
        if let quietTime, let window = audioCutWindow, (window.start...window.end).contains(quietTime) {
            return ReelSegment(start: start, end: quietTime, cues: segment.cues,
                               caption: segment.caption, endReason: .quietAudio, activity: segment.activity)
        }
        return ReelSegment(start: start, end: segment.end, cues: segment.cues,
                           caption: segment.caption, endReason: segment.endReason, activity: segment.activity)
    }
}

/// Groups visible HUD events into plays. The gaps are editing heuristics.
public enum FinalsPlayPlanner {
    private static let combatGap = 8.0
    private static let eliminationGap = 15.0
    private static let objectiveGap = 14.0
    private static let maximumActionSpan = 37.0
    private static let maximumPlayDuration = 52.0

    private struct Boundary {
        let time: Double
        let reason: ReelEndReason
    }

    private struct Group {
        var cues: [HUDCue]
        var lastPlayer: HUDCue
        var left: Boundary?
        var right: Boundary?

        var isSpectator: Bool { lastPlayer.perspective == .spectator }
    }

    public static func plan(cues: [HUDCue], in range: ScanRange, selection: HighlightSelection = .init()) -> [PlannedPlay] {
        guard range.start.isFinite, range.end.isFinite, range.end > range.start else { return [] }
        var seen = Set<UUID>()
        let candidates = HighlightScoring.mergingRepeatedEliminationBanners(cues.filter {
            $0.suitableForReel && $0.ocrConfidence.isFinite && (0.3...1).contains($0.ocrConfidence) &&
                $0.firstSeen >= range.start && $0.firstSeen < range.end && seen.insert($0.id).inserted
        })
        let deaths = deathOnsets(cues, in: range)
        let anchors = candidates.filter { wipe in
            guard selection.events.contains(wipe.kind) else { return false }
            guard wipe.kind == .teamWipe else { return true }
            return HighlightScoring.wipeEliminations(near: wipe, in: candidates).contains { elimination in
                let start = min(elimination.firstSeen, wipe.firstSeen)
                let end = max(elimination.firstSeen, wipe.firstSeen)
                return (wipe.perspective == .spectator || !deaths.contains { $0 > start && $0 <= end }) &&
                    !candidates.contains { cue in
                        cue.kind != .teamWipe && cue.firstSeen > start && cue.firstSeen < end &&
                            changesView(from: elimination, to: cue)
                    }
            }
        }
        var groups: [Group] = []
        var current: Group?
        for (index, cue) in anchors.enumerated() {
            guard var group = current, let previous = group.cues.last, let first = group.cues.first else {
                current = Group(cues: [cue], lastPlayer: cue)
                continue
            }

            // A nearby objective can join two approaching or defending combat cues.
            let following = index + 1 < anchors.count ? anchors[index + 1] : nil
            let preceding = group.cues.dropLast().last
            let nearObjective = preceding.map { $0.kind.isObjective && previous.firstSeen - $0.firstSeen <= objectiveGap } == true ||
                following.map { $0.kind.isObjective && $0.firstSeen - cue.firstSeen <= objectiveGap } == true
            let gap = cue.firstSeen - previous.firstSeen
            var gapLimit = max(selection.windowSeconds,
                               previous.kind.isObjective || cue.kind.isObjective ? objectiveGap : nearObjective ? 11 : combatGap)
            if cue.kind == .elimination, let lastElimination = group.cues.last(where: { $0.kind == .elimination }),
               cue.firstSeen - lastElimination.firstSeen <= eliminationGap,
               HighlightScoring.sharesCombatView(lastElimination, cue) {
                gapLimit = max(gapLimit, eliminationGap)
            }
            let death = group.isSpectator ? nil : deaths.first {
                $0 > previous.firstSeen + 0.15 && $0 <= cue.firstSeen
            }
            let interveningView = candidates.first {
                $0.kind != .teamWipe && $0.firstSeen > previous.firstSeen + 0.1 &&
                    $0.firstSeen < cue.firstSeen && $0.perspective != .unknown && changesView(from: group.lastPlayer, to: $0)
            }
            let viewChange = interveningView != nil || (gap > 0.1 && changesView(from: group.lastPlayer, to: cue))
            let tooLong = cue.firstSeen - first.firstSeen > maximumActionSpan
            if death != nil || viewChange || gap > gapLimit || tooLong {
                let nextAction = interveningView?.firstSeen ?? cue.firstSeen
                let midpoint = (min(nextAction, visibleEnd(previous)) + nextAction) / 2
                let boundaryTime = death.map { min(cue.firstSeen, $0 + 1.1) } ?? midpoint
                let reason: ReelEndReason = death != nil ? .deathCard :
                    viewChange ? .perspectiveChange : gap > gapLimit ? .activityGap : .editorLimit
                let boundary = Boundary(time: boundaryTime, reason: reason)
                group.right = boundary
                groups.append(group)
                current = Group(cues: [cue], lastPlayer: cue, left: boundary)
            } else {
                group.cues.append(cue)
                // A team-wide payout on a death overlay carries little camera information.
                if cue.perspective != .unknown, !cue.deathOverlay { group.lastPlayer = cue }
                current = group
            }
        }
        if let current { groups.append(current) }

        let planned = groups.compactMap { group -> (PlannedPlay, Double)? in
            guard qualifies(group.cues, selection: selection),
                  let play = plan(group, deaths: deaths, range: range, participation: candidates) else { return nil }
            let eliminations = group.cues.filter { $0.kind == .elimination }.count
            let rank = group.cues.reduce(0.0) { $0 + HighlightScoring.cueScore($1) } + Double(max(0, eliminations - 1)) * 1.5
            return rank >= 0.45 ? (play, rank) : nil
        }
        return planned.sorted {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.0.segment.start < $1.0.segment.start
        }.prefix(14).map(\.0).sorted { $0.segment.start < $1.segment.start }
    }

    private static func qualifies(_ cues: [HUDCue], selection: HighlightSelection) -> Bool {
        guard selection.minimumEvents > 0 else { return false }
        if selection.minimumEvents == 2, cues.contains(where: { cue in
            cue.kind == .cashoutComplete && cue.cashoutSequence.map {
                (0...selection.windowSeconds).contains(cue.firstSeen - $0.contest.end)
            } == true
        }) { return true }
        guard cues.count >= selection.minimumEvents else { return false }
        let separation = selection.minimumEvents - 1
        return cues.indices.dropFirst(separation).contains { last in
            cues[last].firstSeen - cues[last - separation].firstSeen <= selection.windowSeconds
        }
    }

    private static func plan(_ group: Group, deaths: [Double], range: ScanRange, participation: [HUDCue]) -> PlannedPlay? {
        guard let first = group.cues.first, let last = group.cues.last else { return nil }
        let objective = group.cues.contains { $0.kind.isObjective }
        let lead = objective ? 12.0 : 7.0
        let sequenceLead = group.cues.compactMap(\.cashoutSequence?.suggestedStart).min() ?? first.firstSeen - lead
        let start = max(range.start, group.left?.time ?? range.start, min(first.firstSeen - lead, sequenceLead))
        let minimumEnd = min(range.end, last.firstSeen + 0.05)
        let endOfAction = group.cues.map(visibleEnd).max() ?? last.firstSeen
        let naturalEnd = endOfAction + (objective ? 7.0 : 5.0)
        let terminalDeath = group.isSpectator ? nil : deaths.first {
            $0 > last.firstSeen + 0.15 && $0 <= endOfAction + 6.0
        }

        var cap = Boundary(time: range.end, reason: .scanEnd)
        if let right = group.right, right.time < cap.time { cap = right }
        if start + maximumPlayDuration < cap.time {
            cap = Boundary(time: start + maximumPlayDuration, reason: .editorLimit)
        }
        if let terminalDeath, terminalDeath + 1.1 <= cap.time {
            cap = Boundary(time: terminalDeath + 1.1, reason: .deathCard)
        }

        let end = min(cap.time, max(minimumEnd, terminalDeath.map { $0 + 1.1 } ?? naturalEnd))
        guard end - start >= min(0.25, range.duration), last.firstSeen < end else { return nil }
        let reason = cap.time <= end ? cap.reason : .activityGap
        let segment = ReelSegment(start: start, end: end, cues: group.cues.map(\.id),
                                  caption: HighlightScoring.caption(for: group.cues, from: start, to: end, participation: participation),
                                  endReason: reason, activity: group.cues.map(ReelActivityCue.init))
        let windowStart = max(minimumEnd, endOfAction + (objective ? 5.0 : 3.0))
        let windowEnd = min(cap.time, endOfAction + (objective ? 10.0 : 8.0))
        let window = reason == .activityGap && windowEnd - windowStart >= 0.8
            ? ScanRange(start: windowStart, end: windowEnd) : nil
        let earliestLead = max(range.start, group.left?.time ?? range.start, start - 4, (window?.end ?? end) - maximumPlayDuration)
        let leadWindow = start - earliestLead >= 0.8 ? ScanRange(start: earliestLead, end: min(first.firstSeen, start + 1.25)) : nil
        return PlannedPlay(segment: segment, audioLeadWindow: leadWindow, audioCutWindow: window)
    }

    private static func visibleEnd(_ cue: HUDCue) -> Double {
        max(cue.firstSeen, min(cue.lastSeen, cue.firstSeen + 2.5))
    }

    private static func deathOnsets(_ cues: [HUDCue], in range: ScanRange) -> [Double] {
        let cards = cues.filter {
            $0.kind == .death && $0.samples >= 2 && $0.firstSeen >= range.start && $0.firstSeen < range.end
        }.sorted { $0.firstSeen < $1.firstSeen }
        var onsets: [Double] = []
        var lastVisible = -Double.infinity
        for card in cards {
            if card.firstSeen > lastVisible + 3 { onsets.append(card.firstSeen) }
            lastVisible = max(lastVisible, card.lastSeen, card.firstSeen)
        }
        return onsets
    }

    private static func changesView(from left: HUDCue, to right: HUDCue) -> Bool {
        if left.deathOverlay || right.deathOverlay { return false }
        if (left.kind.isObjective && left.perspective == .unknown) ||
            (right.kind.isObjective && right.perspective == .unknown) { return false }
        if (left.perspective == .spectator) != (right.perspective == .spectator) { return true }
        return left.player != nil && right.player != nil && left.player?.lowercased() != right.player?.lowercased()
    }
}
