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
        let quietCut = quietTime.flatMap { time in audioCutWindow.map { ($0.start...$0.end).contains(time) } == true ? time : nil }
        return ReelSegment(start: start, end: quietCut ?? segment.end, cues: segment.cues, caption: segment.caption,
                           endReason: quietCut == nil ? segment.endReason : .quietAudio, activity: segment.activity,
                           streak: segment.streak)
    }
}

/// Groups visible HUD events into plays. The gaps are editing heuristics.
public enum FinalsPlayPlanner {
    /// Keep reaction evidence separate from HUD scoring and avoid replaying an overlapping fight.
    public static func includingReactions(_ reactions: [VoiceReaction], in cuts: [ReelSegment],
                                          within range: ScanRange, cues: [HUDCue] = [],
                                          preferences: ClipPreferences = .init(), dialogue: [DialogueContext] = []) -> [ReelSegment] {
        var segments = cuts
        let deaths = cues.filter { $0.kind == .death && $0.samples >= 2 }.map(\.firstSeen)
        for reaction in reactions.sorted(by: { $0.time < $1.time }) {
            let time = reaction.time
            guard time >= range.start, time < range.end else { continue }
            // A respawn separates unrelated fights. Keep the death itself if it explains the reaction.
            let priorDeath = deaths.filter { $0 < time - 2 }.max() ?? range.start
            let nextDeath = deaths.filter { $0 > time }.min() ?? range.end
            let context = cues.filter {
                $0.visibleOnRecordingTimeline && $0.firstSeen >= max(priorDeath, time - 15) &&
                    $0.firstSeen <= min(nextDeath, time + 12)
            }
            let action = context.filter { $0.suitableForReel && !$0.deathOverlay && !$0.kind.isHeard }
            let speech = dialogue.first { $0.reactionTime == time }
            let lead = max(range.start, priorDeath, min(time - 7, (action.map(\.firstSeen).min() ?? time) - 3,
                                                        (speech?.start ?? time) - 0.65))
            let tail = min(range.end, nextDeath + 1.1, max(time + 4, (action.map(\.lastSeen).max() ?? time) + 3,
                                                          (speech?.end ?? time) + 1))
            let index = segments.firstIndex { $0.end > time } ?? segments.count
            let before = index > 0 ? segments[index - 1].end : range.start
            let after = index < segments.count ? segments[index].start : range.end
            // Attach a response to the preceding play before considering a new cut.
            if index > 0, time < after, before >= priorDeath, min(after, tail) > time + 0.5 {
                let previous = segments[index - 1]
                let connectedSpeech = speech.map { $0.start <= before + 2 && time - before <= 10 } ?? false
                let followsAction = !previous.cues.isEmpty && time - before <= 7 &&
                    previous.endReason != .deathCard && previous.endReason != .perspectiveChange
                let continuesVoice = previous.cues.isEmpty && time - before <= 7.5 &&
                    min(after, tail) - previous.start <= 40
                if connectedSpeech || followsAction || continuesVoice {
                    let start = max(index > 1 ? segments[index - 2].end : range.start, min(previous.start, lead))
                    segments[index - 1] = addingReaction(reaction, to: previous, start: start, end: min(after, tail), speech: speech)
                    continue
                }
            }
            if index < segments.count, segments[index].start <= time ||
                (segments[index].start <= time + 4 && segments[index].start <= tail) {
                let original = segments[index]
                let limit = index + 1 < segments.count ? segments[index + 1].start : range.end
                segments[index] = addingReaction(reaction, to: original, start: min(original.start, max(before, lead)),
                    end: max(original.end, min(limit, tail)), speech: speech)
                continue
            }
            let start = max(before, lead)
            let end = min(after, tail)
            guard end - start >= 2.5, end - time >= 0.5 else { continue }
            let standalone = ReelSegment(start: start, end: end, cues: [], activity: [ReelActivityCue(reaction)])
            let patterns = ClipReviewItem.patterns(segment: standalone, nearby: context)
            // A single poor rating can demote a category, but cannot suppress it.
            if speech == nil && preferences.adjustment(for: patterns) < -0.7 && reaction.strength < 0.8 { continue }
            segments.insert(standalone, at: index)
        }
        segments = joinedReactions(segments, deaths: deaths, dialogue: dialogue)
        return limitingIsolatedReactions(segments, reactions: reactions, within: range, cues: cues, preferences: preferences, dialogue: dialogue)
    }

    private static func addingReaction(_ reaction: VoiceReaction, to original: ReelSegment, start: Double,
                                       end: Double, speech: DialogueContext?) -> ReelSegment {
        let marker = ReelActivityCue(reaction)
        var activity = original.activity ?? []
        if !activity.contains(marker) { activity.append(marker) }
        let streak = original.streak.map { streak in
            let gaps = streak.fastForwards.filter {
                $0.end < (speech?.start ?? reaction.time) - 1 || $0.start > (speech?.end ?? reaction.time) + 1
            }
            return ReelStreak(eliminations: streak.eliminations, fastForwards: gaps,
                              killNumbers: streak.killNumbers, lifeStart: streak.lifeStart)
        }
        return ReelSegment(start: start, end: end, cues: original.cues, caption: original.caption,
                           endReason: original.endReason, activity: activity.sorted { $0.time < $1.time },
                           streak: streak, arena: original.arena)
    }

    /// Work in source time. An exported reel can place unrelated recordings back to back.
    public static func joinedReactions(_ segments: [ReelSegment], deaths: [Double], dialogue: [DialogueContext],
                                      exported: Bool = false) -> [ReelSegment] {
        var result: [ReelSegment] = []
        for next in segments {
            guard let previous = result.last, previous.cues.isEmpty || next.cues.isEmpty,
                  previous.endReason != .deathCard, previous.endReason != .perspectiveChange,
                  next.start <= previous.end + 2, next.end - previous.start <= 45,
                  !exported || (abs(next.start - previous.end) < 0.001 &&
                    previous.streak?.fastForwards.isEmpty != false && next.streak?.fastForwards.isEmpty != false),
                  !deaths.contains(where: { $0 >= previous.start && $0 <= next.end }),
                  previous.arena?.map == nil || next.arena?.map == nil || previous.arena?.map == next.arena?.map else {
                result.append(next)
                continue
            }
            let markers = (previous.activity ?? []) + (next.activity ?? [])
            let voice = previous.cues.isEmpty ? previous : next
            guard voice.activity?.contains(where: { $0.kind == .reaction }) == true,
                  next.start <= previous.end ||
                  dialogue.contains(where: { $0.start <= previous.end && $0.end >= next.start }) else {
                result.append(next)
                continue
            }
            let play = previous.cues.isEmpty ? next : previous
            let activity = markers.sorted { $0.time < $1.time }.reduce(into: [ReelActivityCue]()) { unique, marker in
                if !unique.contains(marker) { unique.append(marker) }
            }
            result[result.count - 1] = ReelSegment(start: previous.start, end: max(previous.end, next.end),
                cues: play.cues, caption: play.caption, endReason: next.endReason, activity: activity,
                streak: play.streak, arena: play.arena ?? previous.arena ?? next.arena)
        }
        return result
    }

    /// Treat a payout after a fight as an ending, without implying the player stole it.
    public static func contextualEdits(_ segments: [ReelSegment], cues: [HUDCue], reactions: [VoiceReaction], range: ScanRange,
                                       recording: UUID, selection: HighlightSelection,
                                       preferences: ClipPreferences, dialogue: [DialogueContext] = []) -> [ReelSegment] {
        guard !selection.events.isEmpty else { return segments }
        let byID = Dictionary(cues.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return segments.enumerated().compactMap { index, segment in
            let actions = segment.cues.compactMap { byID[$0] }
            let kills = actions.filter { $0.kind == .elimination }
            let next = index + 1 < segments.count ? segments[index + 1].start : range.end
            let bounds = ScanRange(start: segment.start, end: segment.end)
            let rating = preferences.rating(for: recording, source: bounds)
            let payout = cues.first { cue in
                guard selection.events.contains(.cashoutComplete), cue.kind == .cashoutComplete, cue.suitableForReel,
                      cue.firstSeen < next, cue.firstSeen >= segment.start, let last = kills.last,
                      cue.firstSeen > last.firstSeen, cue.firstSeen - last.firstSeen <= 12 else { return false }
                return !cues.contains { $0.kind == .death && $0.samples >= 2 &&
                    $0.firstSeen > last.firstSeen && $0.firstSeen < cue.firstSeen }
            }
            let meaningful = actions.contains { $0.kind.isHeard } || kills.count >= 2 || (segment.streak?.count ?? 0) >= 3 ||
                actions.contains { $0.kind == .cashoutSteal || $0.kind == .stealStopped ||
                    $0.lowHealth?.isLow == true || $0.rankedElimination.map { $0.opponentScore > $0.playerScore } == true } ||
                actions.filter { $0.kind == .assist }.count >= 3 || payout != nil ||
                (selection.includeRoutineCashouts == true && actions.contains { $0.kind == .cashoutComplete })
            if preferences.hasFeedback && !meaningful && rating != 5 {
                // Keep a sustained burst of laughter as a possible story, not a lone peak or a shout on death.
                let laughter = reactions.filter { $0.kind == .laughter && $0.time >= segment.start && $0.time < segment.end }.count
                let death = cues.contains { $0.kind == .death && $0.samples >= 2 &&
                    $0.firstSeen >= segment.start && $0.firstSeen < segment.end + 2 }
                let setup = dialogue.contains { $0.reactionTime >= segment.start && $0.reactionTime < segment.end &&
                    $0.start <= $0.reactionTime - 2 && $0.topic != .response }
                guard rating != 1, rating != 2, !death, laughter >= 2 || setup, segment.duration >= 12,
                      segment.activity?.contains(where: { $0.kind == .reaction }) == true else { return nil }
            }
            var end = segment.end
            if let payout { end = max(end, min(next, payout.firstSeen + 3)) }
            if (segment.streak?.count ?? 0) >= 3,
               let death = cues.first(where: { $0.kind == .death && $0.samples >= 2 &&
                 $0.firstSeen >= segment.end - 2 && $0.firstSeen <= segment.end + 1 }) {
                let follow = cues.first { $0.perspective == .spectator && $0.suitableForReel &&
                    $0.firstSeen > death.firstSeen && $0.firstSeen <= death.firstSeen + 8 }
                if let follow { end = max(end, min(next, follow.firstSeen + 3)) }
            }
            guard end > segment.end else { return segment }
            var activity = segment.activity ?? []
            if let payout, payout.firstSeen < end, !activity.contains(ReelActivityCue(payout)) {
                activity.append(ReelActivityCue(payout))
            }
            return ReelSegment(start: segment.start, end: end, cues: segment.cues, caption: segment.caption,
                endReason: segment.endReason, activity: activity, streak: segment.streak, arena: segment.arena)
        }
    }

    /// Keep the full timeline, but reserve standalone cuts for the strongest independent moments.
    static func limitingIsolatedReactions(_ segments: [ReelSegment], reactions: [VoiceReaction],
                                          within range: ScanRange, cues: [HUDCue], preferences: ClipPreferences,
                                          dialogue: [DialogueContext] = []) -> [ReelSegment] {
        let budget = max(1, min(5, Int(ceil((range.end - range.start) / 180))))
        var candidates: [(index: Int, score: Double)] = []
        for (index, segment) in segments.enumerated() where segment.cues.isEmpty {
            guard let activity = segment.activity, activity.contains(where: { $0.kind == .reaction }) else { continue }
            let nearby = cues.filter { $0.firstSeen >= segment.start && $0.firstSeen < segment.end && $0.visibleOnRecordingTimeline }
            let patterns = ClipReviewItem.patterns(segment: segment, nearby: nearby)
            guard patterns.contains(.voiceOnly) else { continue }
            let inPlay = reactions.filter { $0.time >= segment.start && $0.time < segment.end }
            let strength = inPlay.map {
                $0.strength + ($0.kind == .laughter ? 0.15 : 0)
            }.max() ?? 0
            let burst = inPlay.filter { $0.kind == .laughter }.count >= 2
            let setup = dialogue.contains { $0.reactionTime >= segment.start && $0.reactionTime < segment.end && $0.start < $0.reactionTime }
            candidates.append((index, strength + (burst ? 0.3 : 0) + (setup ? 0.4 : 0) + preferences.adjustment(for: patterns)))
        }
        guard candidates.count > budget else { return segments }
        let excluded = Set(candidates.sorted {
            $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score
        }.dropFirst(budget).map(\.index))
        return segments.enumerated().compactMap { excluded.contains($0.offset) ? nil : $0.element }
    }

    private static let combatGap = 8.0
    private static let eliminationGap = 15.0
    private static let streakEditGap = 30.0
    private static let minimumStreak = 3
    private static let objectiveGap = 14.0
    private static let maximumActionSpan = 37.0
    private static let maximumPlayDuration = 52.0
    private static let maximumStreakActionSpan = 82.0
    private static let maximumStreakPlayDuration = 96.0
    private static let reactionLead = 30.0
    private static let reactionGap = 4.0
    private static let maximumReactionDuration = 10.0
    private static let maximumReactionPlays = 4

    private struct Boundary {
        let time: Double
        let reason: ReelEndReason
    }

    private struct LifeKill {
        let start: Double
        let number: Int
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
        let heardAndSeen = HighlightScoring.mergingRepeatedCombatBanners(cues.filter {
            $0.suitableForReel && $0.ocrConfidence.isFinite && (0.3...1).contains($0.ocrConfidence) &&
                $0.firstSeen >= range.start && $0.firstSeen < range.end && seen.insert($0.id).inserted
        })
        // Heard reactions have no camera view or life, so they join the finished plays instead of shaping the HUD groups.
        let candidates = heardAndSeen.filter { !$0.kind.isHeard }
        let reactions = heardAndSeen.filter { $0.kind.isHeard && selection.events.contains($0.kind) }
        let deaths = deathOnsets(cues, in: range)
        let enabled = candidates.filter { selection.events.contains($0.kind) }
        let kills = enabled.filter { $0.kind == .elimination }
        let anchors = enabled.filter { wipe in
            if wipe.kind == .cashoutComplete {
                return selection.includeRoutineCashouts == true || !HighlightScoring.cashoutDefenders(near: wipe, in: kills).isEmpty
            }
            if wipe.kind == .cashoutSteal || wipe.kind == .stealStopped {
                return HighlightScoring.isPersonalObjective(wipe) || !HighlightScoring.objectiveFight(near: wipe, in: kills).isEmpty
            }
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
        let lifeKills = selection.events.contains(.elimination)
            ? qualifyingLifeKills(in: candidates, deaths: deaths, minimum: max(minimumStreak, selection.minimumEvents)) : [:]
        var nextStreakKill: HUDCue?
        var upcomingKills = Array<HUDCue?>(repeating: nil, count: anchors.count)
        for index in anchors.indices.reversed() {
            if lifeKills[anchors[index].id] != nil { nextStreakKill = anchors[index] }
            upcomingKills[index] = nextStreakKill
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
            let lastElimination = group.cues.last { $0.kind == .elimination }
            if cue.kind == .elimination, let lastElimination, HighlightScoring.sharesCombatView(lastElimination, cue),
               cue.firstSeen - lastElimination.firstSeen <= eliminationGap {
                gapLimit = max(gapLimit, eliminationGap)
            }
            // An assist or objective between two confirmed kills can be part of the same play.
            var keepsStreakTogether = false
            if let lastElimination, let lastKill = lifeKills[lastElimination.id], let nextKill = upcomingKills[index],
               lifeKills[nextKill.id]?.start == lastKill.start,
               nextKill.firstSeen - lastElimination.firstSeen <= streakEditGap,
               nextKill.firstSeen - first.firstSeen <= maximumStreakActionSpan {
                keepsStreakTogether = true
                gapLimit = max(gapLimit, streakEditGap)
            }
            let death = group.isSpectator ? nil : deaths.first {
                $0 > previous.firstSeen + 0.15 && $0 <= cue.firstSeen
            }
            let interveningView = candidates.first {
                $0.kind != .teamWipe && $0.firstSeen > previous.firstSeen + 0.1 &&
                    $0.firstSeen < cue.firstSeen && $0.perspective != .unknown && changesView(from: group.lastPlayer, to: $0)
            }
            let viewChange = interveningView != nil || (gap > 0.1 && changesView(from: group.lastPlayer, to: cue))
            let containsStreak = group.cues.lazy.filter { lifeKills[$0.id] != nil }.prefix(2).count == 2
            let spanLimit = keepsStreakTogether || containsStreak ? maximumStreakActionSpan : maximumActionSpan
            let tooLong = cue.firstSeen - first.firstSeen > spanLimit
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

        let planned = groups.compactMap { group -> (PlannedPlay, HighlightScoring.Moment)? in
            let kills = group.cues.compactMap { cue in lifeKills[cue.id].map { (cue, $0) } }
            let streak = kills.first.map { first in
                pace(kills.filter { $0.1.start == first.1.start }, around: cues, threshold: selection.windowSeconds)
            }
            return plan(group, deaths: deaths, range: range, participation: candidates, enabled: enabled,
                        selection: selection, streak: streak)
        }
        let ranked = planned.sorted {
            if $0.1.score != $1.1.score { return $0.1.score > $1.1.score }
            return $0.0.segment.start < $1.0.segment.start
        }
        var selected = Array(ranked.filter { !$0.1.isStreakSetup }.prefix(14).map(\.0))
        let payoffs = Set(selected.compactMap { play -> Double? in
            guard let streak = play.segment.streak, streak.count >= max(minimumStreak, selection.minimumEvents) else { return nil }
            return streak.lifeStart
        })
        let setups = ranked.filter { play, moment in
            moment.isStreakSetup && play.segment.streak?.lifeStart.map(payoffs.contains) == true
        }
        selected.append(contentsOf: setups.prefix(14 - selected.count).map(\.0))
        return adding(reactions, to: selected.sorted { $0.segment.start < $1.segment.start }, in: range, selection: selection)
    }

    /// Hold a play through the reaction that follows it, and keep the lead-up to a reaction that has no play of its own.
    /// Deaths do not cut the lead-up, because a death is often the joke.
    private static func adding(_ reactions: [HUDCue], to plays: [PlannedPlay], in range: ScanRange,
                               selection: HighlightSelection) -> [PlannedPlay] {
        guard !reactions.isEmpty else { return plays }
        var plays = plays
        let unattached = reactions.filter { !extend(&plays, with: $0, in: range) }
        var added: [HUDCueKind: Int] = [:]
        for reaction in unattached.sorted(by: { ($0.lastSeen - $0.firstSeen, $1.firstSeen) > ($1.lastSeen - $1.firstSeen, $0.firstSeen) }) {
            if extend(&plays, with: reaction, in: range) { continue }
            guard added[reaction.kind, default: 0] < maximumReactionPlays else { continue }
            let previous = plays.last { $0.segment.start <= reaction.firstSeen }
            let following = plays.first { $0.segment.start > reaction.firstSeen }
            let previousEnd = previous.map { max($0.segment.end, $0.audioCutWindow?.end ?? $0.segment.end) }
            let start = max(range.start, previousEnd ?? range.start, reaction.firstSeen - reactionLead)
            let end = min(range.end, following?.segment.start ?? range.end, reactionEnd(reaction) + 1.5)
            guard reaction.firstSeen - start >= 3, end - reaction.firstSeen >= 1,
                  let moment = HighlightScoring.moment(in: [reaction], selection: selection) else { continue }
            let segment = ReelSegment(start: start, end: end, cues: [reaction.id],
                                      caption: HighlightScoring.caption(for: [reaction], from: start, to: end, moment: moment),
                                      endReason: .activityGap, activity: [ReelActivityCue(reaction)])
            plays.append(PlannedPlay(segment: segment, audioLeadWindow: nil, audioCutWindow: nil))
            plays.sort { $0.segment.start < $1.segment.start }
            added[reaction.kind, default: 0] += 1
        }
        // An opening moved earlier for its audio must not replay the end of a reaction.
        for index in plays.indices.dropFirst() {
            let previous = plays[index - 1].segment
            guard previous.activity?.contains(where: { $0.kind.isHeard }) == true,
                  let lead = plays[index].audioLeadWindow, lead.start < previous.end else { continue }
            let play = plays[index]
            let window = play.segment.start - previous.end >= 0.8 ? ScanRange(start: previous.end, end: lead.end) : nil
            plays[index] = PlannedPlay(segment: play.segment, audioLeadWindow: window, audioCutWindow: play.audioCutWindow)
        }
        return plays
    }

    private static func extend(_ plays: inout [PlannedPlay], with reaction: HUDCue, in range: ScanRange) -> Bool {
        guard let index = plays.lastIndex(where: {
            $0.segment.start <= reaction.firstSeen && reaction.firstSeen <= $0.segment.end + reactionGap
        }) else { return false }
        let play = plays[index], segment = play.segment
        let next = index + 1 < plays.count ? plays[index + 1].segment.start : range.end
        let end = max(segment.end, min(range.end, next, segment.start + maximumStreakPlayDuration, reactionEnd(reaction) + 1.5))
        guard end - reaction.firstSeen >= 1 else { return false }
        let activity = ((segment.activity ?? []) + [ReelActivityCue(reaction)]).sorted { $0.time < $1.time }
        let extended = ReelSegment(start: segment.start, end: end, cues: segment.cues + [reaction.id], caption: segment.caption,
                                   endReason: end > segment.end ? .activityGap : segment.endReason, activity: activity,
                                   streak: segment.streak, arena: segment.arena)
        // A lull inside the reaction is not an ending.
        let cut = play.audioCutWindow.flatMap { reactionEnd(reaction) <= $0.start && end == segment.end ? $0 : nil }
        plays[index] = PlannedPlay(segment: extended, audioLeadWindow: play.audioLeadWindow, audioCutWindow: cut)
        return true
    }

    private static func reactionEnd(_ reaction: HUDCue) -> Double {
        max(reaction.firstSeen, min(reaction.lastSeen, reaction.firstSeen + maximumReactionDuration))
    }

    private static func qualifyingLifeKills(in cues: [HUDCue], deaths: [Double], minimum: Int) -> [UUID: LifeKill] {
        var result: [UUID: LifeKill] = [:]
        var run: [HUDCue] = []
        func finishLife() {
            if let first = run.first, run.count >= minimum {
                for (index, kill) in run.enumerated() {
                    result[kill.id] = LifeKill(start: first.firstSeen, number: index + 1)
                }
            }
            run.removeAll(keepingCapacity: true)
        }
        for cue in cues {
            if let last = run.last {
                let changedLife = last.life != nil && cue.life != nil && last.life != cue.life
                let death = deaths.contains { $0 > last.firstSeen && $0 <= cue.firstSeen }
                let changedView = cue.perspective == .spectator ||
                    (cue.perspective == .firstPerson && changesView(from: last, to: cue))
                if changedLife || death || changedView { finishLife() }
            }
            if cue.kind == .elimination, cue.perspective == .firstPerson, cue.player?.isEmpty == false {
                run.append(cue)
            }
        }
        finishLife()
        return result
    }

    private static func pace(_ kills: [(HUDCue, LifeKill)], around cues: [HUDCue], threshold: Double) -> ReelStreak {
        let run = kills.map(\.0)
        var gaps: [ScanRange] = []
        let cashoutContext = cues.compactMap { cue in
            cue.cashoutSequence.map { ScanRange(start: $0.suggestedStart, end: cue.firstSeen) }
        }
        for (previous, next) in zip(run, run.dropFirst()) where next.firstSeen - previous.firstSeen > threshold {
            let context = [previous] + cues.filter {
                $0.visibleOnRecordingTimeline && $0.firstSeen > previous.firstSeen && $0.firstSeen < next.firstSeen
            }.sorted { $0.firstSeen < $1.firstSeen }
            guard !context.contains(where: { $0.kind == .death }) else { continue }
            var protectedUntil = previous.firstSeen
            for (cue, following) in zip(context, context.dropFirst() + [next]) {
                protectedUntil = max(protectedUntil, visibleEnd(cue) + 1.25, cue.firstSeen + 2.5)
                let resume = following.firstSeen - (following.kind.isObjective ? 6 : 3)
                if resume - protectedUntil >= 1.5,
                   !cashoutContext.contains(where: { resume > $0.start && protectedUntil < $0.end }) {
                    gaps.append(ScanRange(start: protectedUntil, end: resume))
                }
            }
        }
        return ReelStreak(eliminations: run.map(\.firstSeen), fastForwards: gaps,
                          killNumbers: kills.map { $0.1.number }, lifeStart: kills.first?.1.start)
    }

    private static func plan(_ group: Group, deaths: [Double], range: ScanRange, participation: [HUDCue], enabled: [HUDCue],
                             selection: HighlightSelection, streak: ReelStreak?) -> (PlannedPlay, HighlightScoring.Moment)? {
        guard let first = group.cues.first, let last = group.cues.last else { return nil }
        let objective = group.cues.contains { $0.kind.isObjective }
        let lead = objective ? 12.0 : 7.0
        let sequenceLead = group.cues.compactMap(\.cashoutSequence?.suggestedStart).min() ?? first.firstSeen - lead
        let start = max(range.start, group.left?.time ?? range.start, min(first.firstSeen - lead, sequenceLead))
        let minimumEnd = min(range.end, last.firstSeen + 0.05)
        let endOfAction = group.cues.map(visibleEnd).max() ?? last.firstSeen
        let naturalEnd = endOfAction + (objective ? 7.0 : 5.0)
        let durationLimit = (streak?.eliminations.count ?? 0) > 1 ? maximumStreakPlayDuration : maximumPlayDuration
        let terminalDeath = group.isSpectator ? nil : deaths.first {
            $0 > last.firstSeen + 0.15 && $0 <= endOfAction + 6.0
        }

        var cap = Boundary(time: range.end, reason: .scanEnd)
        if let right = group.right, right.time < cap.time { cap = right }
        if start + durationLimit < cap.time {
            cap = Boundary(time: start + durationLimit, reason: .editorLimit)
        }
        if let terminalDeath, terminalDeath + 1.1 <= cap.time {
            cap = Boundary(time: terminalDeath + 1.1, reason: .deathCard)
        }

        let end = min(cap.time, max(minimumEnd, terminalDeath.map { $0 + 1.1 } ?? naturalEnd))
        guard end - start >= min(0.25, range.duration), last.firstSeen < end else { return nil }
        let anchors = Set(group.cues.map(\.id))
        let activity = enabled.filter { cue in
            cue.firstSeen >= start && cue.firstSeen < end && (anchors.contains(cue.id) || (
                cue.kind == .cashoutComplete && group.cues.contains {
                    $0.kind == .stealStopped && (0...2).contains(cue.firstSeen - $0.firstSeen)
                }
            ))
        }
        let visible = participation.filter { $0.firstSeen >= start && $0.firstSeen < end }
        guard let moment = HighlightScoring.moment(in: activity, selection: selection, streak: streak, participation: visible),
              moment.story.requiredWindow.map({ $0.start >= start && $0.end <= end }) ?? true else { return nil }
        let reason = cap.time <= end ? cap.reason : .activityGap
        let segment = ReelSegment(start: start, end: end, cues: activity.map(\.id),
                                  caption: HighlightScoring.caption(for: activity, from: start, to: end,
                                                                   participation: visible, moment: moment),
                                  endReason: reason, activity: activity.map(ReelActivityCue.init), streak: streak)
        let windowStart = max(minimumEnd, endOfAction + (objective ? 5.0 : 3.0))
        let windowEnd = min(cap.time, endOfAction + (objective ? 10.0 : 8.0))
        let window = reason == .activityGap && windowEnd - windowStart >= 0.8
            ? ScanRange(start: windowStart, end: windowEnd) : nil
        let earliestLead = max(range.start, group.left?.time ?? range.start, start - 4, (window?.end ?? end) - durationLimit)
        let leadWindow = start - earliestLead >= 0.8 ? ScanRange(start: earliestLead, end: min(first.firstSeen, start + 1.25)) : nil
        return (PlannedPlay(segment: segment, audioLeadWindow: leadWindow, audioCutWindow: window), moment)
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
        if left.perspective == .firstPerson, right.perspective == .firstPerson, let leftLife = left.life, let rightLife = right.life {
            return leftLife != rightLife
        }
        return left.player != nil && right.player != nil && left.player?.lowercased() != right.player?.lowercased()
    }
}
