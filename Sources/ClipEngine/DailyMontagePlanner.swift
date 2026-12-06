import EventEngine
import Foundation
import SharedModels

public enum DailyMontagePlanner {
    private struct Candidate {
        let clip: MontageClip
        let recordedAt: Date
        let score: Double
        let cues: [HUDCue]
        let keepEnd: Bool
        let rankedPlayers: [RankedPlayerSnapshot]
    }

    public static func plan(request: DailyMontageRequest, sources: [MontageSource]) -> DailyMontagePlan {
        var preferences = ClippingPreferences()
        preferences.weights = HighlightScoring.finalsWeights
        let players = Set(request.players ?? [])
        let ranked = sources.flatMap { source -> [Candidate] in
            let cues = Dictionary(source.report.cues.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return source.report.segments.compactMap { segment in
                guard segment.duration >= 1, segment.end.isFinite, segment.start >= 0 else { return nil }
                let eligible = HighlightScoring.mergingRepeatedEliminationBanners(segment.cues.compactMap { cues[$0] }.filter {
                    $0.suitableForReel && $0.firstSeen >= segment.start && $0.firstSeen < segment.end
                })
                let allEvidence = eligible.filter {
                    segment.activity != nil || $0.kind != .teamWipe ||
                        !HighlightScoring.wipeEliminations(near: $0, in: eligible).isEmpty
                }
                guard eligible.isEmpty || !allEvidence.isEmpty else { return nil }
                let matched = players.isEmpty ? allEvidence : allEvidence.filter {
                    $0.player.map { players.contains($0.lowercased()) } ?? false
                }
                if !players.isEmpty, matched.isEmpty { return nil }
                let excluded = players.isEmpty ? [] : allEvidence.filter { cue in
                    cue.player.map { !players.contains($0.lowercased()) } ?? false
                }
                var start = segment.start
                var end = segment.end
                if allEvidence.isEmpty {
                    // Older reports can have timed ranges without any cue IDs to protect.
                    end = min(end, start + 18)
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
                let evidence = allEvidence.filter { $0.firstSeen >= start && $0.firstSeen < end }
                let clip = MontageClip(
                    recordingID: source.recording.id, sourceFingerprint: source.recording.fingerprint,
                    sourceReelID: source.report.jobID, recordingTitle: source.recording.displayTitle,
                    start: start, end: end, streak: segment.streak?.within(ScanRange(start: start, end: end))
                )
                let events = matched.filter { $0.firstSeen >= start && $0.firstSeen < end }.map { cue in
                    GameplayEvent(id: cue.id, kind: cue.kind.rawValue, timestamp: cue.firstSeen, confidence: cue.ocrConfidence)
                }
                return Candidate(clip: clip, recordedAt: source.recording.recordedAt,
                                 score: HighlightScoring.score(events, preferences: preferences) +
                                     (evidence.contains { $0.cashGain != nil } ? 2 : 0),
                                 cues: evidence, keepEnd: end == segment.end && segment.endReason == .deathCard,
                                 rankedPlayers: source.recording.rankedPlayers ?? [])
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
            let caption = HighlightScoring.caption(for: candidate.cues, from: start, to: end)?
                .withRankedPlayer(from: candidate.rankedPlayers)
            let trimmed = MontageClip(
                recordingID: clip.recordingID, sourceFingerprint: clip.sourceFingerprint, sourceReelID: clip.sourceReelID,
                recordingTitle: clip.recordingTitle, start: start, end: end,
                caption: request.cueOverlays == false ? nil : caption,
                activity: candidate.cues.filter {
                    $0.firstSeen >= start && $0.firstSeen < end
                }.map(ReelActivityCue.init),
                streak: clip.streak?.within(ScanRange(start: start, end: end))
            )
            guard trimmed.duration <= remaining + 0.001 else { continue }
            selected.append(Candidate(clip: trimmed, recordedAt: candidate.recordedAt,
                                      score: candidate.score, cues: candidate.cues, keepEnd: candidate.keepEnd,
                                      rankedPlayers: candidate.rankedPlayers))
            remaining -= trimmed.duration
        }
        return DailyMontagePlan(request: request, clips: selected.sorted(by: earlier).map(\.clip))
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
