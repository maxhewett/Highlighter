import EventEngine
import Foundation
import SharedModels

public enum DailyMontagePlanner {
    private struct Candidate {
        let clip: MontageClip
        let recordedAt: Date
        let score: Double
        let cues: [HUDCue]
        let qualifying: [HUDCue]
        let participation: [HUDCue]
        let keepEnd: Bool
        let rankedPlayers: [RankedPlayerSnapshot]
        let savedCaption: ReelCaption?
    }

    public static func plan(request: DailyMontageRequest, sources: [MontageSource],
                            selection: HighlightSelection = .init(), presentation: ReelPresentation? = nil) -> DailyMontagePlan {
        let players = Set(request.players ?? [])
        let ranked = sources.flatMap { source -> [Candidate] in
            let cues = Dictionary(source.report.cues.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let segments = source.report.editorVersion == ReelReport.currentEditorVersion ? source.report.segments
                : FinalsPlayPlanner.plan(cues: source.report.cues, in: source.report.range, selection: selection).map(\.segment)
            return segments.compactMap { segment in
                var start = max(segment.start, source.sessionRange?.start ?? segment.start)
                var end = min(segment.end, source.sessionRange?.end ?? segment.end)
                guard end - start >= 1, end.isFinite, start >= 0 else { return nil }
                let allEvidence = HighlightScoring.mergingRepeatedCombatBanners(segment.cues.compactMap { cues[$0] }.filter {
                    $0.suitableForReel && selection.events.contains($0.kind) &&
                        $0.firstSeen >= start && $0.firstSeen < end
                })
                guard !allEvidence.isEmpty else { return nil }
                let matchesCaption = segment.caption?.player.map { players.contains($0.lowercased()) } == true
                let matched = players.isEmpty ? allEvidence : allEvidence.filter { cue in
                    cue.player.map { players.contains($0.lowercased()) } ?? (matchesCaption && cue.kind.isObjective)
                }
                if !players.isEmpty, matched.isEmpty { return nil }
                let excluded = players.isEmpty ? [] : allEvidence.filter { cue in
                    cue.player.map { !players.contains($0.lowercased()) } ?? false
                }
                if !excluded.isEmpty, let focus = matched.max(by: { HighlightScoring.cueScore($0) < HighlightScoring.cueScore($1) }) {
                    if let previous = excluded.last(where: { $0.firstSeen <= focus.firstSeen }) {
                        start = (previous.firstSeen + focus.firstSeen) / 2
                    }
                    if let next = excluded.first(where: { $0.firstSeen > focus.firstSeen }) {
                        end = (focus.firstSeen + next.firstSeen) / 2
                    }
                    let span = matched.filter { $0.firstSeen >= start && $0.firstSeen < end }
                    let objective = span.contains { $0.kind.isObjective }
                    start = max(start, (span.first?.firstSeen ?? focus.firstSeen) - (objective ? 10 : 7))
                    end = min(end, (span.last?.firstSeen ?? focus.firstSeen) + (objective ? 6 : 5))
                }
                guard end - start >= 1 else { return nil }
                let scoped = matched.filter { $0.firstSeen >= start && $0.firstSeen < end }
                let participation = segment.activity == nil ? scoped : HighlightScoring.mergingRepeatedCombatBanners(
                    source.report.cues.filter { cue in
                        cue.kind == .elimination && cue.firstSeen >= start && cue.firstSeen < end &&
                            (players.isEmpty || cue.player.map { players.contains($0.lowercased()) } == true)
                    }
                )
                guard let moment = HighlightScoring.moment(in: scoped, selection: selection, streak: segment.streak?.within(
                    ScanRange(start: start, end: end)
                ), participation: participation) else { return nil }
                let evidence = allEvidence.filter { cue in
                    cue.firstSeen >= start && cue.firstSeen < end &&
                        (cue.kind != .cashoutComplete || selection.includeRoutineCashouts == true ||
                         moment.story.requiredActivity.contains(ReelActivityCue(cue)))
                }
                if evidence.count < allEvidence.count, let first = evidence.first, let last = evidence.last {
                    // A legacy cut built around a routine payout may have a long idle lead-out.
                    start = max(start, min(first.firstSeen - 9, moment.story.requiredWindow?.start ?? first.firstSeen))
                    end = min(end, max(last.firstSeen + 6, last.lastSeen + 3))
                }
                guard end - start >= 1 else { return nil }
                let clip = MontageClip(
                    recordingID: source.recording.id, sourceFingerprint: source.recording.fingerprint,
                    sourceReelID: source.report.jobID, recordingTitle: source.recording.displayTitle,
                    start: start, end: end, streak: segment.streak?.within(ScanRange(start: start, end: end))
                )
                return Candidate(clip: clip, recordedAt: source.recording.recordedAt,
                                 score: moment.score, cues: evidence, qualifying: scoped.filter { evidence.contains($0) },
                                 participation: participation,
                                 keepEnd: end == segment.end && segment.endReason == .deathCard,
                                 rankedPlayers: source.recording.rankedPlayers ?? [], savedCaption: segment.caption)
            }
        }.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return earlier($0, $1)
        }

        // Give each recording a chance to contribute before filling the budget with more clips.
        var represented = Set<UUID>()
        let (firstPicks, additionalPicks) = ranked.reduce(into: ([Candidate](), [Candidate]())) { ordered, candidate in
            if represented.insert(candidate.clip.recordingID).inserted { ordered.0.append(candidate) }
            else { ordered.1.append(candidate) }
        }
        var selected: [Candidate] = []
        let titles = request.title == nil ? 0 : DailyMontageRequest.openingSeconds + DailyMontageRequest.closingSeconds
        var remaining = Double(request.maxSeconds) - titles
        for candidate in firstPicks + additionalPicks where selected.count < 24 && remaining >= 1 {
            let clip = candidate.clip
            var start = clip.start, end = clip.end
            if clip.duration > remaining {
                // Trim spare context only. Keep the first and last cue of the play together.
                guard remaining >= 4 else { continue }
                if let first = candidate.cues.first, let last = candidate.cues.last {
                    let objective = candidate.cues.contains { $0.kind.isObjective }
                    let cueLead = first.firstSeen - (first.kind.isObjective ? 9 : 3.5)
                    let sequenceLead = candidate.cues.compactMap(\.cashoutSequence?.suggestedStart).min() ?? cueLead
                    let protectedStart = max(start, min(cueLead, sequenceLead))
                    let visibleEnd = max(last.firstSeen, min(last.lastSeen, last.firstSeen + 2.5))
                    let protectedEnd = candidate.keepEnd ? end : min(end, visibleEnd + (objective ? 5.0 : 2.0))
                    let protectedDuration = clip.streak?.elapsed(at: protectedEnd, from: protectedStart)
                        ?? (protectedEnd - protectedStart)
                    guard protectedDuration <= remaining else { continue }
                    let offset = max(0, (clip.streak?.elapsed(at: protectedEnd, from: start) ?? (protectedEnd - start)) - remaining)
                    start = clip.streak?.sourceTime(at: offset, from: start) ?? start + offset
                }
                end = min(end, clip.streak?.sourceTime(at: remaining, from: start) ?? start + remaining)
            }
            let streak = clip.streak?.within(ScanRange(start: start, end: end))
            let remainingEvidence = candidate.qualifying.filter { $0.firstSeen >= start && $0.firstSeen < end }
            let participation = candidate.participation.filter { $0.firstSeen >= start && $0.firstSeen < end }
            guard let moment = HighlightScoring.moment(in: remainingEvidence, selection: selection, streak: streak, participation: participation),
                  moment.story.requiredWindow.map({ $0.start >= start && $0.end <= end }) ?? true else { continue }
            if moment.isStreakSetup {
                guard let life = streak?.lifeStart, selected.contains(where: {
                    $0.clip.recordingID == clip.recordingID && $0.clip.streak?.lifeStart == life &&
                        ($0.clip.streak?.count ?? 0) >= max(3, selection.minimumEvents)
                }) else { continue }
            }
            let caption = HighlightScoring.caption(for: candidate.cues, from: start, to: end, participation: participation, moment: moment)?
                .withRankedPlayer(from: candidate.rankedPlayers)
                .matchingRankContext(from: candidate.savedCaption)
            let trimmed = MontageClip(
                recordingID: clip.recordingID, sourceFingerprint: clip.sourceFingerprint, sourceReelID: clip.sourceReelID,
                recordingTitle: clip.recordingTitle, start: start, end: end,
                caption: caption,
                activity: candidate.cues.filter {
                    $0.firstSeen >= start && $0.firstSeen < end
                }.map(ReelActivityCue.init),
                streak: streak
            )
            guard trimmed.duration <= remaining + 0.001 else { continue }
            selected.append(Candidate(clip: trimmed, recordedAt: candidate.recordedAt,
                                      score: candidate.score, cues: candidate.cues, qualifying: candidate.qualifying,
                                      participation: candidate.participation,
                                      keepEnd: candidate.keepEnd, rankedPlayers: candidate.rankedPlayers, savedCaption: candidate.savedCaption))
            remaining -= trimmed.duration
        }
        return DailyMontagePlan(request: request, clips: selected.sorted(by: earlier).map(\.clip), presentation: presentation)
    }

    public static func combine(_ local: DailyMontagePlan, localDates: [UUID: Date],
                               remote: [(clip: MontageClip, date: Date)], angles: [MontageClip] = []) -> DailyMontagePlan {
        let picks = local.clips.map { (clip: $0, date: $0.capturedAt ?? localDates[$0.recordingID] ?? .distantPast) } +
            remote.map { (clip: $0.clip, date: $0.clip.capturedAt ?? $0.date) }
        let scores = picks.map { editorialScore($0.clip) }
        let durations = picks.map { $0.clip.duration }
        let priority = picks.indices.sorted {
            let (a, b) = (scores[$0], scores[$1])
            if a != b { return a > b }
            if picks[$0].date != picks[$1].date { return picks[$0].date < picks[$1].date }
            return $0 < $1
        }
        let cards = local.request.title == nil ? 0 : DailyMontageRequest.openingSeconds + DailyMontageRequest.closingSeconds
        let budget = Double(local.request.maxSeconds) - cards

        func selectedClips(budget: Double) -> [MontageClip] {
            guard !remote.isEmpty || budget < local.clips.reduce(0, { $0 + $1.duration }) else { return local.clips }
            let contributors = Dictionary(grouping: priority, by: { picks[$0].clip.contributorID })
            let share = budget / Double(max(1, contributors.count))
            let slots = max(1, 24 / max(1, contributors.count))
            var remaining = budget
            var selected = Set<Int>()
            var screenTime: [UUID?: Double] = [:]

            func select(_ index: Int) {
                let clip = picks[index].clip
                selected.insert(index)
                remaining -= clip.duration
                screenTime[clip.contributorID, default: 0] += clip.duration
            }

            for group in contributors.values {
                for index in contributorPlays(group, scores: scores, durations: durations, budget: share, limit: slots) {
                    select(index)
                }
            }
            while selected.count < 24 {
                let fitting = priority.filter { !selected.contains($0) && picks[$0].clip.duration <= remaining }
                guard let next = fitting.min(by: {
                    screenTime[picks[$0].clip.contributorID, default: 0] < screenTime[picks[$1].clip.contributorID, default: 0]
                }) else { break }
                select(next)
            }
            return selected.sorted {
                if picks[$0].date != picks[$1].date { return picks[$0].date < picks[$1].date }
                if picks[$0].clip.recordingID == picks[$1].clip.recordingID { return picks[$0].clip.start < picks[$1].clip.start }
                return $0 < $1
            }.map { picks[$0].clip }
        }

        let selected = selectedClips(budget: budget)
        let pool = priority.map { picks[$0].clip } + angles
        var edited = arrangePerspectives(selected, pool: pool, budget: budget)
        if !edited.contains(where: { $0.alternateAngle == true }),
           selected.contains(where: { play in pool.contains { sharedEvent(play, $0) != nil } }) {
            let shorter = selectedClips(budget: budget - 6)
            let withRoom = arrangePerspectives(shorter, pool: pool, budget: budget)
            if withRoom.contains(where: { $0.alternateAngle == true }) { edited = withRoom }
        }
        return DailyMontagePlan(request: local.request, clips: edited, presentation: local.presentation)
    }

    private struct ContributorSelection {
        var indices: [Int] = []
        var score = 0

        func outranks(_ current: Self?) -> Bool {
            guard let current else { return true }
            return (score, indices.count) > (current.score, current.indices.count)
        }
    }

    private static func contributorPlays(_ indices: [Int], scores: [Int], durations: [Double],
                                         budget: Double, limit: Int) -> [Int] {
        // Round durations up to half seconds so any chosen combination fits its share.
        let capacity = Int((budget * 2).rounded(.down))
        guard capacity >= 2 else { return [] }
        // Keep separate choices for zero, one, and multiple plays at each duration.
        var choices = Array(repeating: Array<ContributorSelection?>(repeating: nil, count: 3), count: capacity + 1)
        choices[0][0] = ContributorSelection()
        for index in indices where durations[index] >= 1 && durations[index] <= budget {
            let cost = Int((durations[index] * 2).rounded(.up))
            guard cost <= capacity else { continue }
            for spent in stride(from: capacity - cost, through: 0, by: -1) {
                for previous in choices[spent] {
                    guard var candidate = previous, candidate.indices.count < limit else { continue }
                    candidate.indices.append(index)
                    candidate.score += scores[index]
                    let count = min(2, candidate.indices.count)
                    if candidate.outranks(choices[spent + cost][count]) {
                        choices[spent + cost][count] = candidate
                    }
                }
            }
        }
        let best = choices.reduce(into: Array<ContributorSelection?>(repeating: nil, count: 3)) { best, atDuration in
            for count in 1...2 {
                if let candidate = atDuration[count], candidate.outranks(best[count]) { best[count] = candidate }
            }
        }
        // Preserve the contributor's strongest full play when their share can only fit one.
        return (best[2] ?? best[1])?.indices ?? []
    }

    private static func editorialScore(_ clip: MontageClip) -> Int {
        (clip.activity ?? []).reduce(0) { score, event in
            let weight = switch event.kind {
            case .cashoutSteal, .stealStopped: 4
            case .elimination: 3
            case .assist, .teamWipe: 2
            default: 1
            }
            return score + weight
        }
    }

    private static func arrangePerspectives(_ clips: [MontageClip], pool: [MontageClip], budget: Double) -> [MontageClip] {
        var remaining = Set(clips.indices)
        var edited: [MontageClip] = []
        var free = budget - clips.reduce(0) { $0 + $1.duration }
        var extraSlots = 24 - clips.count
        for index in clips.indices where remaining.remove(index) != nil {
            let play = clips[index]
            var primary = play
            var pairedReplay: MontageClip?
            if let other = remaining.sorted().first(where: { sharedEvent(play, clips[$0]) != nil }),
               let (here, there) = sharedEvent(play, clips[other]) {
                let second = clips[other]
                let primaryIsFirst = editorialScore(play) >= editorialScore(second)
                let replaySource = primaryIsFirst ? second : play
                let anchor = primaryIsFirst ? there : here
                let hasIndependentAction = replaySource.activity?.contains {
                    abs($0.time - anchor.time) > 6 && ($0.kind == .elimination || $0.kind == .assist || $0.kind.isObjective)
                } == true
                if let replay = alternate(replaySource, at: anchor, preserveContext: hasIndependentAction) {
                    remaining.remove(other)
                    primary = primaryIsFirst ? play : second
                    pairedReplay = replay
                    free += replaySource.duration - replay.duration
                }
            }
            edited.append(primary)
            if let pairedReplay { edited.append(pairedReplay) }
            guard extraSlots > 0, free >= 1 else { continue }
            for source in pool {
                guard let (_, anchor) = sharedEvent(primary, source), let replay = alternate(source, at: anchor),
                      replay.duration <= free,
                      !(clips + edited).contains(where: { existing in
                          existing.sourceFingerprint == replay.sourceFingerprint && sharedEvent(primary, existing) != nil
                      }) else { continue }
                edited.append(replay)
                extraSlots -= 1
                free -= replay.duration
                break
            }
        }
        return edited
    }

    private static func alternate(_ source: MontageClip, at anchor: MontageAngleCue,
                                  preserveContext: Bool = false) -> MontageClip? {
        let start = preserveContext ? source.start : max(source.start, anchor.time - 2.5)
        let end = preserveContext ? source.end : min(source.end, anchor.time + 3.5)
        guard end - start >= 1 else { return nil }
        return MontageClip(recordingID: source.recordingID, sourceFingerprint: source.sourceFingerprint,
            sourceReelID: source.sourceReelID, recordingTitle: source.recordingTitle, start: start, end: end,
            activity: source.activity?.filter { $0.time >= start && $0.time < end },
            streak: source.streak?.within(.init(start: start, end: end)), child: source.child,
            playerCard: source.playerCard, angleCues: [anchor], alternateAngle: true, childRecording: source.childRecording,
            capturedAt: anchor.captureTime.addingTimeInterval(start - anchor.time))
    }

    private static func sharedEvent(_ first: MontageClip, _ second: MontageClip) -> (MontageAngleCue, MontageAngleCue)? {
        guard first.sourceFingerprint != second.sourceFingerprint,
              let firstPlayer = first.playerCard.flatMap({ WatchRoster.handle($0.name) }),
              let secondPlayer = second.playerCard.flatMap({ WatchRoster.handle($0.name) }),
              firstPlayer != secondPlayer else { return nil }
        let pairs = (first.angleCues ?? []).flatMap { cue in
            (second.angleCues ?? []).compactMap { other -> (MontageAngleCue, MontageAngleCue, Int)? in
                let sameRound = cue.roundID.flatMap { left in other.roundID.map { $0 == left } }
                guard sameRound == true || (sameRound == nil && cue.matchID == other.matchID) else { return nil }
                let separation = abs(cue.captureTime.timeIntervalSince(other.captureTime))
                let clockGap = cue.roundSecondsRemaining.flatMap { left in other.roundSecondsRemaining.map { abs(left - $0) } }
                let consistentClock = clockGap.map { $0 <= 1 } ?? true
                let namedWindow = separation <= 3 || (sameRound == true && clockGap != nil && separation <= 12)
                if !cue.target.isEmpty, cue.target == other.target, consistentClock, namedWindow {
                    return (cue, other, 3)
                }
                if sameRound == true, cue.kind == other.kind, cue.kind?.isObjective == true,
                   let cash = cue.cashGain, cash > 0, cash == other.cashGain, separation <= 3,
                   clockGap.map({ $0 <= 1 }) ?? true {
                    return (cue, other, 2)
                }
                let sharedFight = (cue.kind == .elimination && other.kind == .assist) ||
                    (cue.kind == .assist && other.kind == .elimination)
                if sameRound == true, sharedFight, cue.target.isEmpty || other.target.isEmpty,
                   let clockGap, clockGap <= 1, separation <= 6 {
                    return (cue, other, 1)
                }
                return nil
            }
        }
        // An exact opponent or confirmed shared payout can settle competing clock-only matches.
        for (here, there, strength) in pairs.sorted(by: { $0.2 > $1.2 }) {
            let conflicts = pairs.filter { pair in
                pair.2 >= strength && ((pair.0 == here && pair.1 != there) || (pair.1 == there && pair.0 != here))
            }
            if conflicts.isEmpty { return (here, there) }
        }
        return nil
    }

    private static func earlier(_ lhs: Candidate, _ rhs: Candidate) -> Bool {
        if lhs.recordedAt != rhs.recordedAt { return lhs.recordedAt < rhs.recordedAt }
        if lhs.clip.recordingID != rhs.clip.recordingID {
            if lhs.clip.recordingTitle != rhs.clip.recordingTitle { return lhs.clip.recordingTitle < rhs.clip.recordingTitle }
            return lhs.clip.recordingID.uuidString < rhs.clip.recordingID.uuidString
        }
        return lhs.clip.start < rhs.clip.start
    }
}
