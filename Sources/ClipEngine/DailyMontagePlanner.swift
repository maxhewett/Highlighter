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
                            selection: HighlightSelection = .init(), presentation: ReelPresentation? = nil,
                            preferences: ClipPreferences = .init()) -> DailyMontagePlan {
        let players = Set(request.players ?? [])
        let sightings = Dictionary(sources.map { ($0.recording.id, $0.report.loadoutSightings ?? []) },
                                   uniquingKeysWith: { first, _ in first })
        let ranked = sources.flatMap { source -> [Candidate] in
            let cues = Dictionary(source.report.cues.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let segments: [ReelSegment]
            switch source.report.editorVersion {
            case ReelReport.currentEditorVersion:
                segments = source.report.segments
            case 9 where selection.detectsVoiceReactions && request.bestOf == nil && players.isEmpty:
                let deaths = source.report.cues.filter { $0.kind == .death && $0.samples >= 2 }.map(\.firstSeen)
                segments = FinalsPlayPlanner.joinedReactions(source.report.segments, deaths: deaths,
                    dialogue: selection.usesDialogue ? source.report.dialogueContexts ?? [] : [])
            case 6, 7, 8, 9:
                segments = source.report.segments
            case 5 where source.report.voiceReactions != nil:
                // Preserve the saved cut points when upgrading reaction-heavy exports.
                segments = FinalsPlayPlanner.limitingIsolatedReactions(source.report.segments,
                    reactions: source.report.voiceReactions ?? [], within: source.report.range,
                    cues: source.report.cues, preferences: preferences)
            default:
                segments = FinalsPlayPlanner.plan(cues: source.report.cues, in: source.report.range, selection: selection).map(\.segment)
            }
            return segments.compactMap { segment in
                var start = max(segment.start, source.sessionRange?.start ?? segment.start)
                var end = min(segment.end, source.sessionRange?.end ?? segment.end)
                if request.rankedOnly {
                    let focus = segment.caption?.timestamp ?? (segment.start + segment.end) / 2
                    if let ranges = source.rankedRanges {
                        guard let range = ranges.first(where: { focus >= $0.start && focus < $0.end }) else { return nil }
                        start = max(start, range.start)
                        end = min(end, range.end)
                    } else if segment.arena?.isRanked != true {
                        return nil
                    }
                }
                guard end - start >= 1, end.isFinite, start >= 0 else { return nil }
                let allEvidence = HighlightScoring.mergingRepeatedCombatBanners(segment.cues.compactMap { cues[$0] }.filter {
                    $0.suitableForReel && selection.events.contains($0.kind) &&
                        $0.firstSeen >= start && $0.firstSeen < end
                })
                let reactions = selection.detectsVoiceReactions ? (segment.activity ?? []).filter {
                    $0.kind == .reaction && $0.time >= start && $0.time < end
                } : []
                let nearby = source.report.cues.filter { $0.firstSeen >= start && $0.firstSeen < end && $0.visibleOnRecordingTimeline }
                let patterns = ClipReviewItem.patterns(segment: segment, nearby: nearby)
                let adjustment = preferences.adjustment(for: patterns)
                let rating = preferences.rating(for: source.recording.id, source: .init(start: segment.start, end: segment.end))
                if request.bestOf != nil, rating == 1 || rating == 2 { return nil }
                func voiceCandidate() -> Candidate? {
                    guard !reactions.isEmpty, players.isEmpty, request.bestOf == nil else { return nil }
                    let clip = MontageClip(recordingID: source.recording.id, sourceFingerprint: source.recording.fingerprint,
                        sourceReelID: source.report.jobID, recordingTitle: source.recording.displayTitle,
                        start: start, end: end, activity: reactions, arena: segment.arena)
                    let contextScore = patterns.contains(.voiceWithAction) ? 4.0 : 2.0
                    return Candidate(clip: clip, recordedAt: source.recording.recordedAt, score: contextScore + adjustment * 2,
                        cues: [], qualifying: [], participation: [], keepEnd: false, rankedPlayers: [], savedCaption: nil)
                }
                if allEvidence.isEmpty { return voiceCandidate() }
                let matchesCaption = segment.caption?.player.map { players.contains($0.lowercased()) } == true
                let matched = players.isEmpty ? allEvidence : allEvidence.filter { cue in
                    cue.player.map { players.contains($0.lowercased()) } ?? (matchesCaption && (cue.kind.isObjective || cue.kind.isHeard))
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
                ), participation: participation) else { return voiceCandidate() }
                if let focus = request.bestOf {
                    let card = segment.caption
                    let owner = moment.primary.player ?? card?.player
                    let loadout = card?.player.flatMap(WatchRoster.handle) == owner.flatMap(WatchRoster.handle) &&
                        card?.perspective == moment.primary.perspective ? card?.loadout : nil
                    guard focus.matches(player: owner, loadout: loadout, players: players),
                          moment.score >= 6 || rating == 5 else { return nil }
                }
                let evidence = allEvidence.filter { cue in
                    cue.firstSeen >= start && cue.firstSeen < end &&
                        (cue.kind != .cashoutComplete || selection.includeRoutineCashouts == true ||
                         moment.story.requiredActivity.contains(ReelActivityCue(cue)))
                }
                if reactions.isEmpty, evidence.count < allEvidence.count, let first = evidence.first, let last = evidence.last {
                    // A legacy cut built around a routine payout may have a long idle lead-out.
                    start = max(start, min(first.firstSeen - 9, moment.story.requiredWindow?.start ?? first.firstSeen))
                    end = min(end, max(last.firstSeen + 6, last.lastSeen + 3))
                }
                guard end - start >= 1 else { return nil }
                let clip = MontageClip(
                    recordingID: source.recording.id, sourceFingerprint: source.recording.fingerprint,
                    sourceReelID: source.report.jobID, recordingTitle: source.recording.displayTitle,
                    start: start, end: end, activity: reactions, streak: segment.streak?.within(ScanRange(start: start, end: end)),
                    arena: segment.arena
                )
                return Candidate(clip: clip, recordedAt: source.recording.recordedAt,
                                 score: moment.score + adjustment * 2 + (reactions.isEmpty ? 0 : 1) +
                                    (rating.map { Double($0 - 3) * 2 } ?? 0),
                                 cues: evidence, qualifying: scoped.filter { evidence.contains($0) },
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
        let opening = request.title == nil ? 0 : DailyMontageRequest.openingSeconds
        var remaining = Double(request.maxSeconds) - opening
        let ordered = request.bestOf == nil ? firstPicks + additionalPicks : ranked
        for candidate in ordered where selected.count < 24 && remaining >= 1 {
            let clip = candidate.clip
            if candidate.cues.isEmpty {
                guard clip.duration <= remaining else { continue }
                selected.append(candidate)
                remaining -= clip.duration
                continue
            }
            var start = clip.start, end = clip.end
            if clip.duration > remaining {
                // A cut through a conversation can lose the setup or the reply.
                guard clip.activity?.contains(where: { $0.kind == .reaction }) != true else { continue }
                // Trim spare context only. Keep the first and last cue of the play together.
                guard remaining >= 4 else { continue }
                if let first = candidate.cues.first, let last = candidate.cues.last {
                    let objective = candidate.cues.contains { $0.kind.isObjective }
                    let cueLead = first.firstSeen - (first.kind.isObjective || first.kind.isHeard ? 9 : 3.5)
                    let sequenceLead = candidate.cues.compactMap(\.cashoutSequence?.suggestedStart).min() ?? cueLead
                    let protectedStart = max(start, min(cueLead, sequenceLead))
                    let visibleEnd = max(last.firstSeen, min(last.lastSeen, last.firstSeen + (last.kind.isHeard ? 6 : 2.5)))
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
            var caption = HighlightScoring.caption(for: candidate.cues, from: start, to: end, participation: participation, moment: moment)?
                .withRankedPlayer(from: candidate.rankedPlayers)
                .matchingRankContext(from: candidate.savedCaption)
                .withLoadout(from: sightings[clip.recordingID] ?? [], visibleSource: ScanRange(start: start, end: end))
            if let focus = request.bestOf {
                if let saved = candidate.savedCaption, let current = caption, current.loadout == nil,
                   current.perspective == saved.perspective, current.player?.lowercased() == saved.player?.lowercased(),
                   saved.timestamp >= start && saved.timestamp < end {
                    caption?.loadout = saved.loadout
                }
                guard focus.matches(player: caption?.player, loadout: caption?.loadout, players: players) else { continue }
            }
            let trimmed = MontageClip(
                recordingID: clip.recordingID, sourceFingerprint: clip.sourceFingerprint, sourceReelID: clip.sourceReelID,
                recordingTitle: clip.recordingTitle, start: start, end: end,
                caption: caption,
                activity: candidate.cues.filter {
                    $0.firstSeen >= start && $0.firstSeen < end
                }.map(ReelActivityCue.init) + (clip.activity ?? []).filter { $0.time >= start && $0.time < end },
                streak: streak, arena: clip.arena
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
        let opening = local.request.title == nil ? 0 : DailyMontageRequest.openingSeconds
        let budget = Double(local.request.maxSeconds) - opening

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
        if local.request.bestOf != nil {
            return DailyMontagePlan(request: local.request, clips: selected, presentation: local.presentation, frameStyle: local.frameStyle)
        }
        let pool = priority.map { picks[$0].clip } + angles
        let edited = arrangePerspectives(selected, pool: pool, budget: budget).map { clip in
            var output = clip
            output.timing = nil
            return output
        }
        return DailyMontagePlan(request: local.request, clips: edited, presentation: local.presentation, frameStyle: local.frameStyle)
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
        var free = max(0, budget - clips.reduce(0) { $0 + $1.duration })
        // A camera switch is part of the selected play. Reserve room for switches
        // even when the 24-play selection is full.
        var extraSlots = 48 - clips.count
        for index in clips.indices where remaining.remove(index) != nil {
            let play = clips[index]
            let paired = remaining.sorted().lazy.compactMap { other -> (Int, [MontageClip])? in
                let next = clips[other]
                let commonEvent = sharedEvent(play, next)
                if commonEvent == nil, let offset = synchronizedOffset(play, next) {
                    guard let cut = interleave(play, next, offset: offset) else { return nil }
                    guard cut.count - 2 <= extraSlots, duration(of: cut) <= play.duration + next.duration + free + 0.001 else {
                        return nil
                    }
                    return (other, cut)
                }
                guard let (here, there) = commonEvent else { return nil }
                let keepFirst = editorialScore(play) >= editorialScore(next)
                let main = keepFirst ? play : next
                let second = keepFirst ? next : play
                let common = keepFirst ? here : there
                let alternate = keepFirst ? there : here
                let offset = alternate.time - common.time
                let before = independentShot(second, within: .init(start: second.start, end: min(second.end, main.start + offset)))
                let after = independentShot(second, within: .init(start: max(second.start, main.end + offset), end: second.end))
                let cut = cameraHandoff(main, to: second, shared: common, alternate: alternate)
                let ordered = [before].compactMap { $0 } + (cut ?? [main]) + [after].compactMap { $0 }
                let limit = main.duration + second.duration + free
                if ordered.count - 2 <= extraSlots, duration(of: ordered) <= limit + 0.001 { return (other, ordered) }
                if let cut, cut.count - 2 <= extraSlots, duration(of: cut) <= limit + 0.001 { return (other, cut) }
                return (other, [main])
            }.first
            if let (other, cut) = paired {
                remaining.remove(other)
                free += play.duration + clips[other].duration - duration(of: cut)
                extraSlots += 2 - cut.count
                edited += cut
                continue
            }
            let cut = extraSlots > 0 ? pool.lazy.compactMap { source -> [MontageClip]? in
                if sharedEvent(play, source) == nil, let offset = synchronizedOffset(play, source),
                   !clips.contains(where: {
                       $0.sourceFingerprint == source.sourceFingerprint && synchronizedOffset(play, $0) != nil
                   }), let cut = insertAngle(play, source, offset: offset),
                   cut.count - 1 <= extraSlots, duration(of: cut) <= play.duration + free + 0.001 {
                    return cut
                }
                guard let (here, there) = sharedEvent(play, source),
                      !clips.contains(where: {
                          $0.sourceFingerprint == source.sourceFingerprint && sharedEvent(play, $0) != nil
                      }),
                      let cut = cameraHandoff(play, to: source, shared: here, alternate: there),
                      cut.count - 1 <= extraSlots, duration(of: cut) - play.duration <= free + 0.001 else { return nil }
                return cut
            }.first : nil
            if let cut {
                edited += cut
                extraSlots -= cut.count - 1
                free += play.duration - duration(of: cut)
            } else {
                edited.append(play)
            }
        }
        return edited
    }

    /// A reaction-only export may show the same steal without a readable banner.
    /// Require the same balance change and two other team balances on both sides
    /// of it. Repeated or ambiguous changes cannot establish a cut.
    public static func stealOffset(primary: [(time: Double, balances: Set<Int>)],
                                   alternate: [(time: Double, balances: Set<Int>)], gain: Int) -> Double? {
        guard (1...1_000_000).contains(gain) else { return nil }
        func changes(_ samples: [(time: Double, balances: Set<Int>)]) -> [(time: Double, from: Int, stable: Set<Int>)] {
            var changes: [(time: Double, from: Int, stable: Set<Int>)] = []
            for (index, next) in samples.enumerated() {
                // The steal banner can hide a balance in one frame. Use the closest
                // readable pair, and count a sustained increase only once.
                for previous in samples[..<index].reversed() {
                    guard next.time - previous.time <= 1.25 else { break }
                    let stable = previous.balances.intersection(next.balances)
                    let lost = previous.balances.subtracting(next.balances).filter {
                        (1...2_000_000).contains($0) && next.balances.contains($0 + gain) && !previous.balances.contains($0 + gain)
                    }
                    guard next.time > previous.time, stable.count >= 2, lost.count == 1, let balance = lost.first else { continue }
                    let time = (previous.time + next.time) / 2
                    if let last = changes.last, last.from == balance, time - last.time <= 1.25 { break }
                    changes.append((time, balance, stable))
                    break
                }
            }
            return changes
        }
        let first = changes(primary), second = changes(alternate)
        guard first.count == 1, second.count == 1, first[0].from == second[0].from,
              first[0].stable.intersection(second[0].stable).count >= 2 else { return nil }
        return second[0].time - first[0].time
    }

    /// Keep the steal and the kill in view. Hand off to the teammate for the
    /// reaction or result, then return only if the main shot has more action.
    public static func joinSteal(_ clips: [MontageClip], primary: Int, alternate: Int, offset: Double) -> [MontageClip] {
        guard clips.indices.contains(primary), clips.indices.contains(alternate), primary != alternate,
              offset.isFinite else { return clips }
        let play = clips[primary], response = clips[alternate]
        guard play.cameraCut != true, response.cameraCut != true,
              play.streak?.fastForwards.isEmpty != false, response.streak?.fastForwards.isEmpty != false,
              let last = play.activity?.map(\.time).max(),
              response.activity?.allSatisfy({ $0.kind == .reaction }) == true,
              min(play.end, response.end - offset) - max(play.start, response.start - offset) >= 2 else { return clips }
        let start = max(last + 1.15, response.start - offset, play.caption?.story?.requiredWindow?.end ?? play.start)
        let end = min(play.end, response.end - offset)
        guard start < play.end, end - start >= 2 else { return clips }
        let arena = play.arena ?? response.arena
        var shots = [
            shot(play, keeping: .init(start: play.start, end: start)),
            shot(response, keeping: .init(start: max(response.start, start + offset), end: min(response.end, end + offset)),
                 cameraCut: true, alternate: true, arena: arena)
        ]
        if play.end - end >= 1.5 {
            shots.append(shot(play, keeping: .init(start: end, end: play.end), cameraCut: true))
        }
        var result = clips
        result[primary] = shots[0]
        result.remove(at: alternate)
        result.insert(contentsOf: shots.dropFirst(), at: primary + (alternate < primary ? 0 : 1))
        return result
    }

    private static func duration(of clips: [MontageClip]) -> Double {
        clips.reduce(0) { $0 + $1.duration }
    }

    private struct Reading {
        let time: Double
        let captures: [Date]
        let clock: Int?
        let payout: Int?
        let target: String
    }

    private static func readings(_ clip: MontageClip) -> [Reading] {
        let linked = (clip.angleCues ?? []).map {
            Reading(time: $0.time, captures: [$0.captureTime], clock: $0.roundSecondsRemaining,
                    payout: $0.kind == .cashoutComplete ? $0.cashGain : nil, target: $0.target)
        }
        guard let timing = clip.timing, timing.clock.duration.isFinite, timing.clock.duration > 0,
              let player = clip.playerCard.flatMap({ WatchRoster.handle($0.name) }) else { return linked }
        let clock = timing.clock
        let observations = timing.observations.prefix(96).compactMap { observation -> Reading? in
            let time = observation.displayTime ?? observation.time
            guard time >= clip.start, time < clip.end, observation.time >= 0, observation.time < clock.duration,
                  observation.clock != nil || (observation.kind == .cashoutComplete && (observation.cashGain ?? 0) > 0),
                  WatchRoster.handle(observation.player) == player, !linked.contains(where: { $0.time == time }) else { return nil }
            let timestamp = clock.timestamp.addingTimeInterval(observation.time)
            return Reading(time: time, captures: [timestamp, timestamp.addingTimeInterval(-clock.duration)],
                           clock: observation.clock, payout: observation.kind == .cashoutComplete ? observation.cashGain : nil,
                           target: observation.target)
        }
        return linked + observations
    }

    /// A clock reading identifies a point in a round, even when the players hit different opponents.
    /// A shared payout confirms the fight when one recording has no personal match history.
    private static func synchronizedOffset(_ first: MontageClip, _ second: MontageClip) -> Double? {
        guard first.sourceFingerprint != second.sourceFingerprint,
              let a = first.playerCard.flatMap({ WatchRoster.handle($0.name) }),
              let b = second.playerCard.flatMap({ WatchRoster.handle($0.name) }), a != b,
              first.caption?.perspective != .spectator, second.caption?.perspective != .spectator,
              first.streak?.fastForwards.isEmpty != false, second.streak?.fastForwards.isEmpty != false else { return nil }
        if let map = first.arena?.map, let other = second.arena?.map, map.caseInsensitiveCompare(other) != .orderedSame {
            return nil
        }
        let left = first.angleCues ?? [], right = second.angleCues ?? []
        let rounds = Set(left.compactMap(\.roundID)), others = Set(right.compactMap(\.roundID))
        let sameRound = rounds.count == 1 && rounds == others
        if !rounds.isEmpty && !others.isEmpty && rounds.isDisjoint(with: others) { return nil }
        if !sameRound && !left.isEmpty && !right.isEmpty && Set(left.map(\.matchID)).isDisjoint(with: right.map(\.matchID)) {
            return nil
        }
        let one = readings(first), two = readings(second)
        let matchingMap = first.arena?.map != nil && first.arena?.map?.caseInsensitiveCompare(second.arena?.map ?? "") == .orderedSame
        var payments: [Double] = []
        var countdowns: [Double] = []
        for x in one {
            for y in two {
                let delta = y.time - x.time
                guard x.captures.contains(where: { date in
                    y.captures.contains { abs(date.timeIntervalSince($0)) <= 15 }
                }) else { continue }
                let payout = x.payout == y.payout && (x.payout ?? 0) > 0
                if payout {
                    let agrees = one.contains { a in
                        two.contains { b in
                            guard let l = a.clock, let r = b.clock, (0...3600).contains(l), (0...3600).contains(r),
                                  abs(a.time - x.time) <= 35, abs(b.time - y.time) <= 35 else { return false }
                            return abs((b.time - a.time) + Double(r - l) - delta) <= 1.5
                        }
                    }
                    if agrees { payments.append(delta) }
                } else if sameRound || (matchingMap && x.target.count >= 3 && x.target == y.target),
                          let l = x.clock, let r = y.clock,
                          (0...3600).contains(l), (0...3600).contains(r),
                          abs(l - r) <= 5, x.payout == nil, y.payout == nil {
                    countdowns.append(delta + Double(r - l))
                }
            }
        }
        // The banner is a more precise cut point than the integer countdown.
        let offsets = payments.isEmpty ? countdowns : payments
        guard let low = offsets.min(), let high = offsets.max(), high - low <= 1.5 else { return nil }
        let offset = (low + high) / 2
        let overlap = min(first.end, second.end - offset) - max(first.start, second.start - offset)
        return overlap >= 2 ? offset : nil
    }

    /// Keep the stronger play as the backbone. Show the other camera's actions in its gaps,
    /// then continue on that camera if it has a distinct ending.
    private static func interleave(_ first: MontageClip, _ second: MontageClip, offset: Double) -> [MontageClip]? {
        let keepFirst = editorialScore(first) >= editorialScore(second)
        let primary = keepFirst ? first : second
        let alternate = keepFirst ? second : first
        let shift = keepFirst ? offset : -offset
        let arena = ReelArena(map: primary.arena?.map ?? alternate.arena?.map,
                              mode: primary.arena?.mode ?? alternate.arena?.mode)
        var result: [MontageClip] = []
        var position = primary.start
        func append(_ source: MontageClip, _ start: Double, _ end: Double, alternate: Bool) {
            guard end - start >= 1 else { return }
            result.append(shot(source, keeping: .init(start: start, end: end), cameraCut: !result.isEmpty,
                               alternate: alternate, arena: arena))
        }
        let protected = (primary.activity ?? []).map(\.time).sorted()
        let story = primary.caption?.story?.requiredWindow
        if let lead = independentShot(alternate, within: .init(start: alternate.start, end: primary.start + shift)) {
            result.append(lead)
        }
        for action in (alternate.activity ?? []).sorted(by: { $0.time < $1.time }) {
            let time = action.time - shift
            guard time >= position + 2, time < primary.end, action.kind != .cashoutComplete else { continue }
            let before = protected.last(where: { $0 <= time }) ?? -.infinity
            let after = protected.first(where: { $0 > time }) ?? .infinity
            let start = max(position + 1, alternate.start - shift, before + 1, time - 2)
            var end = min(primary.end, alternate.end - shift, after - 0.8, start + 6)
            if after == .infinity && alternate.end - shift >= primary.end { end = alternate.end - shift }
            guard start <= time - 0.5, end >= time + 0.75, end - start >= 2,
                  end >= primary.end || primary.end - end >= 1,
                  story.map({ $0.end <= start || $0.start >= end }) ?? true else { continue }
            append(primary, position, start, alternate: false)
            append(alternate, start + shift, end + shift, alternate: true)
            position = end
        }
        append(primary, position, primary.end, alternate: false)
        if position <= primary.end, alternate.end - shift >= primary.end + 1,
           alternate.activity?.contains(where: { $0.time >= primary.end + shift }) == true {
            append(alternate, primary.end + shift, alternate.end, alternate: true)
        }
        return result.contains { $0.alternateAngle == true } ? result : nil
    }

    private static func insertAngle(_ play: MontageClip, _ source: MontageClip, offset: Double) -> [MontageClip]? {
        let actions = readings(source).filter { $0.payout == nil && $0.clock != nil }
        for action in actions {
            let time = action.time - offset
            let start = max(play.start + 1, source.start - offset, time - 1.5)
            let next = play.activity?.filter { $0.time > time }.map(\.time).min() ?? .infinity
            let end = min(play.end - 1, source.end - offset, start + 5, next - 0.8)
            guard start <= time - 0.5, end >= time + 0.75,
                  play.activity?.contains(where: { $0.time >= start - 0.8 && $0.time < end + 0.8 }) != true,
                  play.caption?.story?.requiredWindow.map({ $0.end <= start || $0.start >= end }) ?? true else { continue }
            return [
                shot(play, keeping: .init(start: play.start, end: start)),
                shot(source, keeping: .init(start: start + offset, end: end + offset), cameraCut: true, alternate: true, arena: play.arena),
                shot(play, keeping: .init(start: end, end: play.end), cameraCut: true)
            ]
        }
        return nil
    }

    private static func independentShot(_ source: MontageClip, within range: ScanRange) -> MontageClip? {
        guard range.duration >= 2, source.activity?.contains(where: {
            $0.time >= range.start + 0.2 && $0.time < range.end - 0.2 &&
                ($0.kind == .elimination || $0.kind == .assist || $0.kind.isObjective)
        }) == true else { return nil }
        return shot(source, keeping: range)
    }

    private static func cameraHandoff(_ primary: MontageClip, to secondary: MontageClip, shared: MontageAngleCue,
                                      alternate: MontageAngleCue) -> [MontageClip]? {
        // Map the incoming camera onto the outgoing recording's clock using the corroborated event.
        let offset = alternate.time - shared.time
        let useFinisher = shared.kind == .assist && alternate.kind == .elimination
        let start = max(primary.start + 1, secondary.start - offset, shared.time + (useFinisher ? -1 : 0.85))
        let nextAction = primary.activity?.filter {
            $0.time >= start && !(useFinisher && $0.kind == .assist && abs($0.time - shared.time) <= 0.35) &&
                ($0.kind == .elimination || $0.kind.isObjective || $0.kind == .assist)
        }.map(\.time).min()
        let end = min(primary.end, secondary.end - offset, start + 6, (nextAction ?? .infinity) - 0.65)
        let covered = ScanRange(start: start, end: end)
        let incoming = ScanRange(start: start + offset, end: end + offset)
        let tail = primary.end - end
        let canFinishOnSecond = tail <= 0.35 && primary.activity?.contains(where: { $0.time >= end }) != true
        guard covered.duration >= 1, canFinishOnSecond || tail >= 1,
              !useFinisher || (start <= shared.time - 0.35 && end >= shared.time + 0.5),
              primary.caption?.story?.requiredWindow.map({ $0.end <= start || $0.start >= end }) ?? true,
              primary.streak?.fastForwards.contains(where: { $0.start < end && $0.end > start }) != true,
              secondary.streak?.fastForwards.contains(where: { $0.start < incoming.end && $0.end > incoming.start }) != true else {
            return nil
        }
        let arena = ReelArena(map: primary.arena?.map ?? secondary.arena?.map,
                              mode: primary.arena?.mode ?? secondary.arena?.mode)
        var cut = [
            shot(primary, keeping: .init(start: primary.start, end: start), arena: arena),
            shot(secondary, keeping: incoming, cameraCut: true, alternate: true, arena: arena)
        ]
        if !canFinishOnSecond {
            cut.append(shot(primary, keeping: .init(start: end, end: primary.end), cameraCut: true, arena: arena))
        }
        return cut
    }

    private static func shot(_ source: MontageClip, keeping range: ScanRange,
                             cameraCut: Bool? = nil, alternate: Bool? = nil, arena: ReelArena? = nil) -> MontageClip {
        let activity = source.activity?.filter { $0.time >= range.start && $0.time < range.end }
        let caption = source.caption.flatMap { caption in
            activity.flatMap { events in
                let objectives = source.activity?.filter { $0.kind.isObjective } ?? []
                return caption.withVisibleActivity(events, includesAllObjectives: objectives.allSatisfy(events.contains),
                                                   visibleSource: range)
            }
        }
        var result = MontageClip(recordingID: source.recordingID, sourceFingerprint: source.sourceFingerprint,
            sourceReelID: source.sourceReelID, recordingTitle: source.recordingTitle, start: range.start, end: range.end,
            caption: caption, activity: activity, streak: source.streak?.within(range), child: source.child,
            playerCard: source.playerCard,
            angleCues: source.angleCues?.filter { $0.time >= range.start && $0.time < range.end },
            alternateAngle: alternate, childRecording: source.childRecording,
            capturedAt: source.capturedAt?.addingTimeInterval(range.start - source.start), cameraCut: cameraCut,
            arena: arena ?? source.arena, comments: source.comments?.filter { $0.time >= range.start && $0.time < range.end })
        if source.matchReferences.count == 1 { result.matchID = source.matchReferences.first }
        return result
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
