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
                guard segment.duration >= 1, segment.end.isFinite, segment.start >= 0 else { return nil }
                let allEvidence = HighlightScoring.mergingRepeatedCombatBanners(segment.cues.compactMap { cues[$0] }.filter {
                    $0.suitableForReel && selection.events.contains($0.kind) &&
                        $0.firstSeen >= segment.start && $0.firstSeen < segment.end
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
                var start = segment.start
                var end = segment.end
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

    private static func earlier(_ lhs: Candidate, _ rhs: Candidate) -> Bool {
        if lhs.recordedAt != rhs.recordedAt { return lhs.recordedAt < rhs.recordedAt }
        if lhs.clip.recordingID != rhs.clip.recordingID {
            if lhs.clip.recordingTitle != rhs.clip.recordingTitle { return lhs.clip.recordingTitle < rhs.clip.recordingTitle }
            return lhs.clip.recordingID.uuidString < rhs.clip.recordingID.uuidString
        }
        return lhs.clip.start < rhs.clip.start
    }
}
