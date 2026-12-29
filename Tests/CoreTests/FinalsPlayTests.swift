import ClipEngine
import EventEngine
import Foundation
import GamePluginKit
import SharedModels
import Testing
@testable import VideoEngine

private func cue(_ kind: HUDCueKind, _ time: Double, player: String? = nil,
                 perspective: HUDPerspective = .firstPerson) -> HUDCue {
    var event = HUDCue(kind: kind, timestamp: time, evidence: "Synthetic HUD fixture", ocrConfidence: 0.95,
                       perspective: perspective, player: player)
    event.samples = 3
    event.lastSeen = time + 0.8
    return event
}

private func steal(at time: Double) -> HUDCue {
    var event = cue(.cashoutSteal, time, player: "FixturePlayer")
    event.evidence = "STOLE CASHOUT"
    return event
}

@Test func projectedCashoutNeedsASustainedContestAndReturnToPending() throws {
    let before: [(Double, CashoutProjection)] = stride(from: 5.0, through: 33.5, by: 0.5).map {
        ($0, (23.5...29.5).contains($0) ? .contested : .pending)
    }
    let sequence = try #require(TheFinalsHUDTracker.resolvedCashout(payout: 34, samples: before))
    #expect(sequence.projectionStart == 5)
    #expect(sequence.contest == ScanRange(start: 23.5, end: 30))
    let flash: [(Double, CashoutProjection)] = [(31, .pending), (32, .contested), (32.5, .pending), (33, .pending)]
    #expect(TheFinalsHUDTracker.resolvedCashout(payout: 34, samples: flash) == nil)
    let stillContested = before.map { $0.0 > 29.5 ? ($0.0, CashoutProjection.contested) : $0 }
    #expect(TheFinalsHUDTracker.resolvedCashout(payout: 34, samples: stillContested) == nil)
}

@Test func contestedCashoutKeepsTheEarlierSequenceAndRequiresTheDefenseForItsTitle() throws {
    let elimination = cue(.elimination, 32, player: "FixturePlayer", perspective: .spectator)
    var payout = cue(.cashoutComplete, 34, perspective: .unknown)
    payout.cashGain = 18_500
    payout.cashoutSequence = CashoutSequence(projectionStart: 5, contest: .init(start: 23.5, end: 30), teamStealCall: 8.5)
    let scan = ScanRange(start: 0, end: 45)
    let cues = [elimination, payout]
    let play = try #require(FinalsPlayPlanner.plan(cues: cues, in: scan).first)
    #expect(play.segment.start == 0)
    #expect(play.segment.caption?.story?.title == "FixturePlayer defends the cashout against a late steal")
    #expect(FinalsPlayPlanner.plan(cues: [payout], in: scan).isEmpty)
    let trimmed = MontageExporter.visiblePlay(caption: play.segment.caption, activity: play.segment.activity,
                                              sourceStart: 26, editStart: 0, onscreen: 0..<12)
    #expect(trimmed.caption?.story == nil)
    let recording = Recording(path: "/tmp/synthetic.mp4", folder: WatchedFolder(id: "fixture", path: "/tmp"),
                              fingerprint: "fixture", fileSize: 1, modified: 1)
    let report = ReelReport(jobID: UUID(), recordingID: recording.id, sourceFingerprint: recording.fingerprint,
        detector: "synthetic", detectorVersion: 1, range: scan, decodedFrames: 0, sampledFrames: 0, scanSeconds: 0,
        cues: cues, segments: [play.segment], artifact: nil)
    let request = DailyMontageRequest(day: "2026-12-04", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                      transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 25)
    #expect(DailyMontagePlanner.plan(request: request, sources: [.init(recording: recording, report: report)]).clips.isEmpty)
}

@Test func selectionRequiresACloseBurstOfDistinctEnabledEvents() throws {
    let kill = cue(.elimination, 10)
    let assist = cue(.assist, 18)
    let lateKill = cue(.elimination, 27)
    let range = ScanRange(start: 0, end: 45)
    #expect(FinalsPlayPlanner.plan(cues: [kill, kill], in: range).isEmpty)
    #expect(FinalsPlayPlanner.plan(cues: [assist, lateKill], in: range).isEmpty)
    let play = try #require(FinalsPlayPlanner.plan(cues: [kill, assist], in: range).first)
    #expect(play.segment.activity == [ReelActivityCue(kill), ReelActivityCue(assist)])
    #expect(FinalsPlayPlanner.plan(cues: [kill, assist], in: range,
                                   selection: .init(events: [.elimination])).isEmpty)
    #expect(FinalsPlayPlanner.plan(cues: [kill, assist, lateKill], in: range,
                                   selection: .init(minimumEvents: 3, windowSeconds: 16)).isEmpty)
    #expect(FinalsPlayPlanner.plan(cues: [kill, assist, lateKill], in: range,
                                   selection: .init(minimumEvents: 3, windowSeconds: 17)).count == 1)
    #expect(FinalsPlayPlanner.plan(cues: [kill, cue(.death, 15), assist], in: range).isEmpty)
    let otherView = cue(.elimination, 14, player: "OTHER", perspective: .spectator)
    #expect(FinalsPlayPlanner.plan(cues: [cue(.assist, 10), otherView, assist], in: range,
                                   selection: .init(events: [.assist])).isEmpty)
}

@Test func combatCalloutNamesTheObservedPlayerAndRequiresTheWholePlay() throws {
    let kills = [10.0, 13, 17].map { cue(.elimination, $0, player: "FixturePlayer", perspective: .spectator) }
    let range = ScanRange(start: 0, end: 24)
    let play = try #require(FinalsPlayPlanner.plan(cues: kills, in: range).first?.segment)
    #expect(play.caption?.story?.title == "FixturePlayer takes down three")

    let shortened = MontageExporter.visiblePlay(caption: play.caption, activity: play.activity, sourceStart: play.start,
                                                editStart: 0, onscreen: 0..<(16 - play.start))
    #expect(shortened.caption?.story == nil)
    #expect(shortened.caption?.play?.eliminations == 2)

    let unnamed = kills.map { cue(.elimination, $0.firstSeen, perspective: .unknown) }
    let anonymous = try #require(FinalsPlayPlanner.plan(cues: unnamed, in: range).first?.segment)
    #expect(anonymous.caption?.story?.title == "Three takedowns")
    #expect(anonymous.caption?.player == nil)
}

@Test func linkedCombatAndObjectiveCuesStayInOnePlayInEitherOrder() throws {
    let kills = [cue(.elimination, 10), cue(.elimination, 20), cue(.elimination, 41)]
    let stolen = steal(at: 31)
    let plan = FinalsPlayPlanner.plan(cues: kills + [stolen], in: .init(start: 0, end: 60),
                                      selection: .init(windowSeconds: 11))
    let play = try #require(plan.first)
    #expect(plan.count == 1)
    #expect(play.segment.cues == [kills[0].id, kills[1].id, stolen.id, kills[2].id])
    #expect(play.segment.caption?.kind == .cashoutSteal)
    #expect(play.segment.start < 5)
    #expect(play.segment.end > 45)
    let window = try #require(play.audioCutWindow)
    #expect(window.start > 44)
    #expect(play.cutting(at: 39).endReason == .activityGap)
    #expect(play.cutting(at: window.start + 0.2).endReason == .quietAudio)

    let after = [steal(at: 14), cue(.elimination, 25), cue(.elimination, 34)]
    let reversed = FinalsPlayPlanner.plan(cues: after, in: .init(start: 0, end: 45),
                                          selection: .init(windowSeconds: 11))
    #expect(reversed.count == 1)
    #expect(reversed.first?.segment.cues == after.map(\.id))
}

@Test func deathAndCameraChangeSeparateNearbyFightsWithinAScan() throws {
    let before = cue(.elimination, 10)
    let end = cue(.death, 12)
    let after = cue(.elimination, 16, player: "OTHER", perspective: .spectator)
    let plan = FinalsPlayPlanner.plan(cues: [before, end, after], in: .init(start: 6, end: 19),
                                      selection: .init(minimumEvents: 1))
    let first = try #require(plan.first?.segment)
    let last = try #require(plan.last?.segment)
    #expect(plan.count == 2)
    #expect(first.start == 6)
    #expect(abs(first.end - 13.1) < 0.0001)
    #expect(first.endReason == .deathCard)
    #expect(first.cues == [before.id])
    #expect(last.start >= first.end)
    #expect(last.end == 19)
    #expect(last.cues == [after.id])

    let spectating = [cue(.elimination, 10, player: "ONE", perspective: .spectator),
                     cue(.elimination, 14, player: "TWO", perspective: .spectator)]
    let views = FinalsPlayPlanner.plan(cues: spectating, in: .init(start: 0, end: 30),
                                       selection: .init(minimumEvents: 1))
    #expect(views.count == 2)
    #expect(views.first?.segment.endReason == .perspectiveChange)
}

@Test func aWiderWindowCanRetainSameViewEliminationsAcrossTheObservedSpacing() throws {
    // Synthetic cues spaced 13.8 and 9.4 seconds apart, as in the affected reel's cue report.
    let kills = [cue(.elimination, 10, player: "VIEW"), cue(.elimination, 23.8, player: "VIEW"),
                 cue(.elimination, 33.2, perspective: .unknown)]
    let range = ScanRange(start: 0, end: 60)
    #expect(FinalsPlayPlanner.plan(cues: kills, in: range).isEmpty)
    let grouped = FinalsPlayPlanner.plan(cues: kills, in: range, selection: .init(windowSeconds: 10))
    let play = try #require(grouped.first?.segment)
    #expect(grouped.count == 1)
    #expect(play.cues == kills.map(\.id))
    #expect(play.caption?.play?.eliminations == 3)
    #expect(play.caption?.player == "VIEW")
    #expect(play.caption?.play?.firstAction == 10)
    #expect(play.start <= 8.7)

    let boundary = cue(.death, 14)
    let separated = FinalsPlayPlanner.plan(cues: kills + [boundary], in: range, selection: .init(minimumEvents: 1))
    #expect(separated.count == 2)
    #expect(separated.first?.segment.endReason == .deathCard)
}

@Test func confirmedStreakCanSpanLongerGapsAndProtectsInterveningEvidence() throws {
    // Synthetic events reproduce the spacing of the three visible Point Break eliminations.
    let kills = [10.0, 18.8, 27.0].map { cue(.elimination, $0, player: "VIEW") }
    let assist = cue(.assist, 25.8, player: "VIEW")
    let scan = ScanRange(start: 0, end: 65)
    let selection = HighlightSelection(events: [.elimination])
    let plans = FinalsPlayPlanner.plan(cues: kills + [assist], in: scan, selection: selection)
    let plan = try #require(plans.first)
    let streak = try #require(plan.segment.streak)
    #expect(plans.count == 1)
    #expect(streak.eliminations == kills.map(\.firstSeen))
    #expect(streak.fastForwards.count == 2)
    #expect(streak.fastForwards[1].end <= assist.firstSeen - 3)
    #expect(HighlightCounts(cues: kills, segments: [plan.segment]).killStreaks == 1)
    #expect(plan.cutting(at: plan.audioCutWindow?.start).streak == streak)
    #expect(FinalsPlayPlanner.plan(cues: kills, in: scan, selection: .init(minimumEvents: 4)).isEmpty)
    #expect(FinalsPlayPlanner.plan(cues: kills, in: scan, selection: .init(events: [.assist])).isEmpty)
    #expect(FinalsPlayPlanner.plan(cues: kills + [cue(.death, 14)], in: scan, selection: selection).isEmpty)
    let switched = cue(.assist, 14, player: "OTHER", perspective: .spectator)
    #expect(FinalsPlayPlanner.plan(cues: kills + [switched], in: scan, selection: selection).isEmpty)
    let longer = [10.0, 30, 45].map { cue(.elimination, $0, player: "VIEW", perspective: .spectator) }
    #expect(FinalsPlayPlanner.plan(cues: longer, in: scan, selection: selection).isEmpty)
}

@Test func oneLifeCarriesAcrossLongGapsAndResetsOnDeathOrRespawn() throws {
    let range = ScanRange(start: 0, end: 245)
    var kills = [12.0, 54, 102, 151, 189, 234].map { cue(.elimination, $0, player: "VIEW") }
    for index in kills.indices { kills[index].life = index < 3 ? 0 : 1 }
    let firstAndSecond = FinalsPlayPlanner.plan(cues: kills, in: range).map(\.segment)
    #expect(firstAndSecond.compactMap { $0.streak?.count } == [1, 2, 3, 1, 2, 3])
    #expect(firstAndSecond.filter { $0.streak?.count == 3 }.allSatisfy {
        $0.caption?.story?.title == "VIEW adds another kill to the streak" && $0.caption?.play?.eliminations == 1
    })
    #expect(firstAndSecond.first?.caption?.story?.title == "VIEW starts a streak")
    #expect(firstAndSecond.allSatisfy { $0.streak?.fastForwards.isEmpty == true })
    #expect(HighlightCounts(cues: kills, segments: firstAndSecond).killStreaks == 2)
    let third = try #require(firstAndSecond.first(where: { $0.streak?.count == 3 })?.streak)
    #expect(third.within(.init(start: 101, end: 106))?.killNumbers == [3])

    // Saved scans v4 have death cards but have no life ID on first-person cues.
    for index in kills.indices { kills[index].life = nil }
    let legacy = FinalsPlayPlanner.plan(cues: kills + [cue(.death, 116)], in: range).map(\.segment)
    #expect(legacy.compactMap { $0.streak?.count } == [1, 2, 3, 1, 2, 3])
    let switchView = cue(.assist, 72, player: "OTHER", perspective: .spectator)
    let spectator = FinalsPlayPlanner.plan(cues: Array(kills.prefix(3)) + [switchView], in: range)
    #expect(spectator.isEmpty)
}

@Test func dailyReelReeditsSplitStreaksFromSavedCues() throws {
    // Synthetic cues reproduce the two halves of a six-kill life with a 25-second gap.
    let kills = [10.0, 17.2, 24.55, 49.5, 60.45, 74.6].map { cue(.elimination, $0, player: "VIEW") }
    let combat = [cue(.teamWipe, 18.5), cue(.assist, 37, player: "VIEW"),
                  cue(.assist, 63.4, player: "VIEW"), cue(.assist, 66.5, player: "VIEW"), cue(.teamWipe, 76.7)]
    let evidence = kills + combat
    let range = ScanRange(start: 0, end: 90)
    let recording = Recording(path: "/tmp/synthetic.mp4", folder: WatchedFolder(id: "fixture", path: "/tmp"),
                              fingerprint: "fixture", fileSize: 1, modified: 1)
    let oldCuts = [
        ReelSegment(start: 3, end: 33, cues: kills.prefix(3).map(\.id)),
        ReelSegment(start: 42.5, end: 84, cues: kills.suffix(3).map(\.id)),
    ]
    let report = ReelReport(jobID: UUID(), recordingID: recording.id, sourceFingerprint: recording.fingerprint,
                            detector: "synthetic", detectorVersion: 1, range: range, decodedFrames: 0, sampledFrames: 0,
                            scanSeconds: 0, cues: evidence, segments: oldCuts, artifact: nil, editorVersion: 4)
    let request = DailyMontageRequest(day: "2026-12-13", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                      transition: .stinger, transitionSeconds: 0.75, title: "Daily Reel", maxSeconds: 90)
    let reel = DailyMontagePlanner.plan(request: request, sources: [.init(recording: recording, report: report)])
    let play = try #require(reel.clips.first)
    let streak = try #require(play.streak)
    #expect(reel.clips.count == 1)
    #expect(play.caption?.story?.title == "VIEW strings together six kills")
    #expect(play.caption?.play?.eliminations == 6)
    #expect(streak.eliminations == kills.map(\.firstSeen))
    #expect(streak.fastForwards.contains { $0.start > 24.55 && $0.end <= 34 && $0.duration >= 6 })
    #expect(streak.fastForwards.contains { $0.start > 37 && $0.end <= 46.5 && $0.duration >= 6 })
    #expect(streak.fastForwards.allSatisfy { gap in
        evidence.allSatisfy { $0.firstSeen < gap.start || $0.firstSeen >= gap.end }
    })
    let elapsed = streak.elapsed(at: 74.6, from: play.start)
    #expect(elapsed < 74.6 - play.start - 8)
    #expect(abs(streak.sourceTime(at: elapsed, from: play.start) - 74.6) < 0.001)

    let withDeath = FinalsPlayPlanner.plan(cues: evidence + [cue(.death, 40)], in: range)
    #expect(!withDeath.contains { $0.segment.start < 40 && $0.segment.end > 49.5 })
    #expect(withDeath.compactMap { $0.segment.streak?.count }.max() == 3)
}

@Test func streakTimeMappingReachesTheRightActionAfterCompressedGaps() throws {
    let streak = ReelStreak(eliminations: [10, 22, 33], fastForwards: [.init(start: 13, end: 19), .init(start: 25, end: 29)])
    #expect(streak.elapsed(at: 33, from: 3) == 25)
    #expect(streak.sourceTime(at: 25, from: 3) == 33)
    #expect(streak.elapsed(at: 16, from: 3) == 11.5)
    #expect(streak.sourceTime(at: 11.5, from: 3) == 16)
    #expect(streak.within(.init(start: 11, end: 40)) == nil)
    let activity = streak.eliminations.map { ReelActivityCue(time: $0, kind: .elimination) }
    let visible = MontageExporter.visiblePlay(caption: nil, activity: activity, sourceStart: 3, editStart: 2,
                                               onscreen: 26.5..<28, streak: streak)
    #expect(visible.activity == [activity[2]])
}

@Test func dailyReelKeepsStreakSetupOnlyWithItsPayoff() {
    let range = ScanRange(start: 0, end: 135)
    let cues = [20.0, 65, 110].map { cue(.elimination, $0, player: "FixturePlayer") }
    let segments = FinalsPlayPlanner.plan(cues: cues, in: range).map(\.segment)
    let recording = Recording(path: "/tmp/synthetic.mp4", folder: WatchedFolder(id: "fixture", path: "/tmp"),
                              fingerprint: "fixture", fileSize: 1, modified: 1)
    func daily(selection: HighlightSelection) -> [MontageClip] {
        let report = ReelReport(jobID: UUID(), recordingID: recording.id, sourceFingerprint: recording.fingerprint,
            detector: "synthetic", detectorVersion: 1, range: range, decodedFrames: 0, sampledFrames: 0, scanSeconds: 0,
            cues: cues, segments: segments, artifact: nil)
        let request = DailyMontageRequest(day: "2026-12-04", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                          transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 60)
        return DailyMontagePlanner.plan(request: request, sources: [.init(recording: recording, report: report)],
                                        selection: selection).clips
    }
    #expect(daily(selection: .init()).compactMap { $0.streak?.count } == [1, 2, 3])
    #expect(daily(selection: .init(minimumEvents: 4)).isEmpty)
}

@Test func pointBreakRoleAcceptsEitherTeamAndRequiresTheWholeHUDLabel() {
    #expect(TheFinalsHUDTracker.isPointBreakRole("ATTACKERS", confidence: 0.91))
    #expect(TheFinalsHUDTracker.isPointBreakRole("  Defenders  ", confidence: 0.91))
    #expect(!TheFinalsHUDTracker.isPointBreakRole("DEFEND", confidence: 0.98))
    #expect(!TheFinalsHUDTracker.isPointBreakRole("Stop the attackers", confidence: 0.98))
    #expect(!TheFinalsHUDTracker.isPointBreakRole("ATTACKERS", confidence: 0.25))
}

@Test func passiveTeamWipesDoNotCreatePlaysOrOverrideACombatIntro() throws {
    let wipe = cue(.teamWipe, 28, player: "VIEW")
    let assist = cue(.assist, 27, player: "VIEW")
    let distantKill = cue(.elimination, 18, player: "VIEW")
    let range = ScanRange(start: 0, end: 60)
    let singles = HighlightSelection(minimumEvents: 1)
    #expect(FinalsPlayPlanner.plan(cues: [wipe], in: range, selection: singles).isEmpty)
    for cues in [[wipe, assist], [wipe, distantKill]] {
        let plan = FinalsPlayPlanner.plan(cues: cues, in: range, selection: singles)
        #expect(!plan.flatMap { $0.segment.cues }.contains(wipe.id))
        #expect(plan.first?.segment.caption?.kind != .teamWipe)
    }

    let kill = cue(.elimination, 25, perspective: .unknown)
    let earned = try #require(FinalsPlayPlanner.plan(cues: [kill, wipe], in: range).first?.segment)
    #expect(earned.cues == [kill.id, wipe.id])
    #expect(earned.caption?.play?.teamWipes == 1)
    #expect(earned.caption?.play?.eliminations == 1)
    let wipeOnly = try #require(FinalsPlayPlanner.plan(cues: [kill, wipe], in: range,
        selection: .init(minimumEvents: 1, events: [.teamWipe])).first?.segment)
    #expect(wipeOnly.activity == [ReelActivityCue(wipe)])

    for intervening in [cue(.death, 26), cue(.elimination, 26, player: "OTHER", perspective: .spectator)] {
        let plan = FinalsPlayPlanner.plan(cues: [kill, intervening, wipe], in: range)
        #expect(!plan.flatMap { $0.segment.cues }.contains(wipe.id))
    }
}

@Test func quietCutNeedsASustainedRelativeLull() throws {
    let window = ScanRange(start: 15, end: 17)
    #expect(QuietCutAudio.quietTime(in: window, energy: [1, 1, 1, 0.03, 1, 1, 1, 1], preferred: 16) == nil)
    let result = try #require(QuietCutAudio.quietTime(in: window, energy: [1, 0.03, 0.02, 0.03, 1, 1, 1, 1], preferred: 16))
    #expect(abs(result - 15.625) < 0.0001)
}

@Test func objectivePlayKeepsItsLeadUpAndAftersUnderAMontageBudget() throws {
    let payout = cue(.cashoutComplete, 20)
    let range = ScanRange(start: 0, end: 35)
    let selection = HighlightSelection(minimumEvents: 1, includeRoutineCashouts: true)
    #expect(FinalsPlayPlanner.plan(cues: [payout], in: range, selection: .init(minimumEvents: 1)).isEmpty)
    let play = try #require(FinalsPlayPlanner.plan(cues: [payout], in: range, selection: selection).first)
    #expect(play.segment.start <= 8)
    #expect(play.segment.end >= 27)
    let window = try #require(play.audioLeadWindow)
    let onset = try #require(QuietCutAudio.leadingTime(in: window,
        energy: [0.002, 0.002, 0.014, 0.018, 0.017, 0.016], preferred: play.segment.start))
    #expect(play.cutting(at: nil, startingAt: onset).start < play.segment.start)
    #expect(QuietCutAudio.leadingTime(in: window, energy: [0.02, 0.02, 0.02, 0.02, 0.02],
                                     preferred: play.segment.start) == nil)

    let recording = Recording(path: "/tmp/synthetic.mp4", folder: WatchedFolder(id: "fixture", path: "/tmp"),
                              fingerprint: "fixture", fileSize: 1, modified: 1)
    let report = ReelReport(jobID: UUID(), recordingID: recording.id, sourceFingerprint: recording.fingerprint,
        detector: "synthetic", detectorVersion: 1, range: range, decodedFrames: 0, sampledFrames: 0, scanSeconds: 0,
        cues: [payout], segments: [play.segment], artifact: nil)
    let request = DailyMontageRequest(day: "2026-12-04", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                      transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 15)
    let source = MontageSource(recording: recording, report: report)
    #expect(DailyMontagePlanner.plan(request: request, sources: [source], selection: .init(minimumEvents: 1)).clips.isEmpty)
    let clip = try #require(DailyMontagePlanner.plan(request: request, sources: [source], selection: selection).clips.first)
    #expect(clip.start <= 11)
    #expect(clip.end >= 25)
    #expect(clip.duration <= 15)
}

@Test func objectiveTitlesNeedEvidenceForThePlayerActionAndTiming() throws {
    var payout = cue(.cashoutComplete, 21)
    payout.cashGain = 18_500
    payout.player = "FixturePlayer"
    payout.roundSecondsRemaining = 0
    let range = ScanRange(start: 0, end: 40)
    let elimination = cue(.elimination, 18, player: "FixturePlayer")
    #expect(FinalsPlayPlanner.plan(cues: [payout], in: range).isEmpty)
    payout.player = nil
    #expect(FinalsPlayPlanner.plan(cues: [elimination, payout], in: range).isEmpty)
    let combat = try #require(FinalsPlayPlanner.plan(cues: [elimination, payout], in: range,
                                                   selection: .init(minimumEvents: 1)).first?.segment)
    #expect(combat.cues == [elimination.id] && combat.caption?.story?.title == "FixturePlayer takes one down")

    var stopped = cue(.stealStopped, 20, player: "FixturePlayer")
    stopped.roundSecondsRemaining = 1
    #expect(FinalsPlayPlanner.plan(cues: [stopped, payout], in: range).isEmpty)
    stopped.evidence = "STOPPED A STEAL"
    let explicit = try #require(FinalsPlayPlanner.plan(cues: [stopped, payout], in: range).first?.segment.caption)
    #expect(explicit.kind == .stealStopped)
    #expect(explicit.story?.title == "FixturePlayer stops the steal with one second on the round clock")
    stopped.roundSecondsRemaining = 0
    let overtime = try #require(FinalsPlayPlanner.plan(cues: [stopped, payout], in: range).first?.segment.caption)
    #expect(overtime.story?.title == "FixturePlayer stops the steal just before payout")
    #expect(overtime.withVisibleActivity([ReelActivityCue(stopped)], includesAllObjectives: false)?.story == nil)
}

@Test func dailyReelPreservesLongPlaysAndSkipsAPlayThatCannotFit() throws {
    let folder = WatchedFolder(id: "sample", path: "/tmp")
    let recording = Recording(path: "/tmp/synthetic.mp4", folder: folder, fingerprint: "fixture", fileSize: 1, modified: 1)
    let cues = [cue(.elimination, 7), steal(at: 24), cue(.elimination, 31)]
    let segment = ReelSegment(start: 0, end: 37, cues: cues.map(\.id), endReason: .deathCard)
    let report = ReelReport(jobID: UUID(), recordingID: recording.id, sourceFingerprint: recording.fingerprint,
        detector: "synthetic", detectorVersion: 1, range: .init(start: 0, end: 37), decodedFrames: 0,
        sampledFrames: 0, scanSeconds: 0, cues: cues, segments: [segment], artifact: nil)
    let source = MontageSource(recording: recording, report: report)
    func daily(budget: Int, overlays: Bool = true) -> DailyMontagePlan {
        DailyMontagePlanner.plan(request: DailyMontageRequest(day: "2026-12-04", timeZone: "Pacific/Auckland",
            dateBasis: .recorded, transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: budget, cueOverlays: overlays),
            sources: [source])
    }
    #expect(daily(budget: 45).clips.first?.duration == 37)
    #expect(daily(budget: 45).clips.first?.activity == cues.map(ReelActivityCue.init))
    #expect(daily(budget: 45, overlays: false).clips.first?.activity?.map(\.time) == [7, 24, 31])
    #expect(daily(budget: 34).clips.first?.end == 37)
    #expect(daily(budget: 15).clips.isEmpty)
}

@Test func repeatedNamedBannerFromASavedScanCountsOnce() throws {
    var first = cue(.elimination, 10, player: "Fixture", perspective: .spectator)
    first.evidence = "ELIMINATED TARGET ONE"
    first.deathOverlay = true
    var repeated = cue(.elimination, 12, player: "Fixture", perspective: .spectator)
    repeated.evidence = "Eliminated  Target One"
    repeated.deathOverlay = true
    var distinct = cue(.elimination, 12.5, player: "Fixture", perspective: .spectator)
    distinct.evidence = "ELIMINATED TARGET TWO"
    distinct.deathOverlay = true
    let range = ScanRange(start: 0, end: 20)
    #expect(FinalsPlayPlanner.plan(cues: [first, repeated], in: range).isEmpty)
    let play = try #require(FinalsPlayPlanner.plan(cues: [first, repeated, distinct], in: range).first)
    #expect(play.segment.cues == [first.id, distinct.id])
    #expect(play.segment.caption?.play?.eliminations == 2)

    let recording = Recording(path: "/tmp/synthetic.mp4", folder: WatchedFolder(id: "fixture", path: "/tmp"),
                              fingerprint: "fixture", fileSize: 1, modified: 1)
    let report = ReelReport(jobID: UUID(), recordingID: recording.id, sourceFingerprint: recording.fingerprint,
        detector: "synthetic", detectorVersion: 1, range: range, decodedFrames: 0, sampledFrames: 0, scanSeconds: 0,
        cues: [first, repeated], segments: [.init(start: 1, end: 18, cues: [first.id, repeated.id])], artifact: nil)
    let request = DailyMontageRequest(day: "2026-12-04", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                      transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 45)
    let source = MontageSource(recording: recording, report: report)
    #expect(DailyMontagePlanner.plan(request: request, sources: [source]).clips.isEmpty)
    let clip = try #require(DailyMontagePlanner.plan(request: request, sources: [source], selection: .init(minimumEvents: 1)).clips.first)
    #expect(clip.activity == [ReelActivityCue(first)])
    #expect(clip.caption?.play?.eliminations == 1)
}

@Test func oldDailyHighlightCanUseRecordedCombatAndDropItsRoutinePayout() throws {
    // Synthetic cues match the structure of a saved edit from before the new selection rules.
    let elimination = cue(.elimination, 10, player: "FixturePlayer")
    let assist = cue(.assist, 16, player: "FixturePlayer")
    let payout = cue(.cashoutComplete, 19, perspective: .unknown)
    let recording = Recording(path: "/tmp/synthetic.mp4", folder: WatchedFolder(id: "fixture", path: "/tmp"),
                              fingerprint: "fixture", fileSize: 1, modified: 1)
    let report = ReelReport(jobID: UUID(), recordingID: recording.id, sourceFingerprint: recording.fingerprint,
        detector: "synthetic", detectorVersion: 5, range: .init(start: 0, end: 40), decodedFrames: 0,
        sampledFrames: 0, scanSeconds: 0, cues: [elimination, assist, payout],
        segments: [.init(start: 2, end: 32, cues: [elimination.id, payout.id])], artifact: nil, editorVersion: 3)
    let request = DailyMontageRequest(day: "2026-12-08", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                      transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 40)
    let clip = try #require(DailyMontagePlanner.plan(request: request,
        sources: [.init(recording: recording, report: report)]).clips.first)
    #expect(clip.caption?.story?.title == "FixturePlayer takes one down and lends a hand")
    #expect(clip.activity == [ReelActivityCue(elimination), ReelActivityCue(assist)])
}

@Test func assistBurstsRequireSeparateTargetsAndRespectThePointOfView() throws {
    // Synthetic stored readings, with two OCR sightings of the same confirmed assist.
    let assists = [(10.0, "ALPHA"), (10.8, "ALPHA"), (13, "BRAVO"), (16, "CHARLIE")].map { time, target in
        var event = cue(.assist, time, player: "FixturePlayer")
        event.assistTarget = target
        return event
    }
    let range = ScanRange(start: 0, end: 30)
    #expect(FinalsPlayPlanner.plan(cues: Array(assists.dropLast()), in: range).isEmpty)
    #expect(FinalsPlayPlanner.plan(cues: assists + [cue(.death, 14)], in: range).isEmpty)
    let play = try #require(FinalsPlayPlanner.plan(cues: assists, in: range).first?.segment)
    #expect(play.caption?.story?.title == "FixturePlayer helps take down three")
    #expect(play.caption?.player == "FixturePlayer" && play.caption?.play?.assists == 3)
    #expect(play.cues == [assists[0].id, assists[2].id, assists[3].id])
}

@Test func lowHealthBannersRequireCorroboratedHealthCloseToTheElimination() throws {
    // Synthetic OCR readings in the supported active player crop.
    func observed(first: String = "23 / 250", second: String = "19 / 250", earlier: Double = 0.5,
                  spectator: Bool = false) -> [HUDCue] {
        var tracker = TheFinalsHUDTracker()
        func health(_ value: String) -> HUDReading {
            HUDReading(text: "FIXTUREPLAYER \(value)", confidence: 0.95, lines: [
                .init(text: "FIXTUREPLAYER", x: 0.1, y: 0.7, confidence: 0.95),
                .init(text: value, x: 0.1, y: 0.4, confidence: 0.95),
            ])
        }
        let banner = HUDReading(text: "ELIMINATED ANOTHERPLAYER", confidence: 0.95)
        tracker.observe(at: 9, readings: [TheFinalsHUDTracker.activePlayer: health("245 / 250")])
        tracker.observe(at: 10 - earlier, readings: [TheFinalsHUDTracker.activePlayer: health(first)])
        var atKill = [TheFinalsHUDTracker.activePlayer: health(second), TheFinalsHUDTracker.center: banner]
        if spectator { atKill[TheFinalsHUDTracker.spectator] = HUDReading(text: "RESPAWN AVAILABLE", confidence: 0.95) }
        tracker.observe(at: 10, readings: atKill)
        tracker.observe(at: 10.3, readings: [TheFinalsHUDTracker.center: banner])
        return tracker.cues
    }
    let range = ScanRange(start: 0, end: 30)
    let play = try #require(FinalsPlayPlanner.plan(cues: observed(), in: range).first?.segment)
    #expect(play.caption?.story?.title == "FIXTUREPLAYER takes one down on low health")
    #expect(play.caption?.lowHealth == .init(current: 19, maximum: 250))
    for readings in [observed(first: "240 / 250"), observed(second: "0 / 250"), observed(earlier: 0.9), observed(spectator: true)] {
        #expect(FinalsPlayPlanner.plan(cues: readings, in: range).isEmpty)
    }
}

@Test func overlayRecountsEliminationsAfterTrimsAndTransitions() throws {
    let hiddenByTransition = cue(.elimination, 10.1)
    let shown = cue(.elimination, 13)
    let trimmed = cue(.elimination, 17)
    let wipe = cue(.teamWipe, 18)
    let activity = [hiddenByTransition, shown, trimmed, wipe].map(ReelActivityCue.init)
    let stats = ReelPlayStats(firstAction: 10.1, eliminations: 3, teamWipes: 1,
                              teamCashGain: nil, roundSecondsRemaining: nil)
    let combat = ReelCaption(cue: shown, play: stats)
    let cropped = MontageExporter.visiblePlay(caption: combat, activity: activity, sourceStart: 10,
                                              editStart: 20, onscreen: 20.5..<27)
    #expect(cropped.activity == [ReelActivityCue(shown)])
    #expect(cropped.caption?.play?.eliminations == 1)
    #expect(cropped.caption?.play?.firstAction == shown.firstSeen)
    #expect(cropped.caption?.play?.teamWipes == 0)

    let missingWipe = MontageExporter.visiblePlay(caption: ReelCaption(cue: wipe, play: stats),
                                                   activity: activity, sourceStart: 10,
                                                   editStart: 20, onscreen: 20.5..<27)
    #expect(missingWipe.caption == nil)
    let complete = MontageExporter.visiblePlay(caption: combat, activity: activity, sourceStart: 10,
                                               editStart: 20, onscreen: 20.5..<29)
    #expect(complete.caption?.play?.eliminations == 2)
    #expect(complete.caption?.play?.teamWipes == 1)
}

/// Synthetic classifier windows. They exercise the edit rules and say nothing about recognition accuracy.
private func laugh(_ start: Double, seconds: Double = 3) throws -> HUDCue {
    let windows = stride(from: start, through: start + seconds - LaughterWindow.duration, by: LaughterWindow.spacing).map {
        LaughterWindow(start: $0, end: $0 + LaughterWindow.duration, confidence: 0.9)
    }
    return try #require(HUDCue.laughter(in: windows).first)
}

private let laughing = HighlightSelection(events: HighlightSelection.defaultEvents + [.laughter])

@Test func laughterNeedsSustainedConfidentWindows() throws {
    func windows(_ values: [Double], from start: Double = 10) -> [LaughterWindow] {
        values.enumerated().map {
            let start = start + Double($0.offset) * LaughterWindow.spacing
            return .init(start: start, end: start + LaughterWindow.duration, confidence: $0.element)
        }
    }
    #expect(HUDCue.laughter(in: windows([0.1, 0.95, 0.1])).isEmpty)
    #expect(HUDCue.laughter(in: windows([0.5, 0.5, 0.5])).isEmpty)
    #expect(HUDCue.laughter(in: windows(Array(repeating: 0.3, count: 40))).isEmpty)
    #expect(HUDCue.laughter(in: windows([.nan, .infinity])).isEmpty)
    // A softer laugh counts when it lasts.
    #expect(HUDCue.laughter(in: windows(Array(repeating: 0.5, count: 6))).count == 1)
    // A quieter moment inside a laugh does not split it, and quiet windows at the edges are left out.
    let laugh = try #require(HUDCue.laughter(in: windows([0.1, 0.4, 0.8, 0.2, 0.2, 0.7, 0.6, 0.1])).first)
    #expect(laugh.firstSeen == 10.1875 && laugh.lastSeen == 12.625 && laugh.samples == 4)
    #expect(laugh.kind == .laughter && laugh.suitableForReel && laugh.player == nil && laugh.perspective == .unknown)
    let burst = Array(repeating: 0.8, count: 4)
    #expect(HUDCue.laughter(in: windows(burst) + windows(burst, from: 30)).count == 2)
}

@Test func laughterDoesNotDependOnWhereWindowsFall() {
    // Synthetic confidence that is strong for windows starting within `length` seconds of 10.
    func laughs(strongFor length: Double, offset: Double) -> [HUDCue] {
        HUDCue.laughter(in: (0..<80).map {
            let start = offset + Double($0) * LaughterWindow.spacing
            return LaughterWindow(start: start, end: start + LaughterWindow.duration,
                                  confidence: (10...(10 + length)).contains(start) ? 0.8 : 0.1)
        })
    }
    for step in 0..<16 {
        let offset = Double(step) * LaughterWindow.spacing / 16
        #expect(laughs(strongFor: 0.75, offset: offset).count == 1)
        #expect(laughs(strongFor: 0.3, offset: offset).isEmpty)
    }
}

@Test func laughterIsOffUntilSelected() throws {
    let range = ScanRange(start: 0, end: 60)
    #expect(!HighlightSelection().events.contains(.laughter))
    #expect(FinalsPlayPlanner.plan(cues: [try laugh(30)], in: range).isEmpty)
    #expect(try laughing.validated().events.contains(.laughter))
    let kills = [cue(.elimination, 20, player: "FixturePlayer"), cue(.elimination, 23, player: "FixturePlayer")]
    let before = FinalsPlayPlanner.plan(cues: kills, in: range).map(\.segment)
    #expect(FinalsPlayPlanner.plan(cues: kills + [try laugh(26)], in: range).map(\.segment) == before)
}

@Test func laughAfterADeathKeepsWhatCausedIt() throws {
    let early = try laugh(1)
    let laugh = try laugh(32)
    let death = cue(.death, 29)
    let play = try #require(FinalsPlayPlanner.plan(cues: [death, laugh], in: .init(start: 0, end: 60), selection: laughing).first)
    #expect(play.segment.start == 2 && play.segment.end == laugh.lastSeen + 1.5)
    #expect(play.segment.cues == [laugh.id])
    #expect(play.segment.caption?.story?.title == "A good laugh")
    #expect(play.segment.caption?.player == nil)
    // Nothing useful can be shown before a laugh at the very start.
    #expect(FinalsPlayPlanner.plan(cues: [early], in: .init(start: 0, end: 60), selection: laughing).isEmpty)
}

@Test func laughExtendsThePlayItFollowsWithoutTakingItsTitle() throws {
    let range = ScanRange(start: 0, end: 90)
    let kills = [cue(.elimination, 20, player: "FixturePlayer"), cue(.elimination, 23, player: "FixturePlayer")]
    let original = try #require(FinalsPlayPlanner.plan(cues: kills, in: range).first)
    let laugh = try laugh(original.segment.end + 2, seconds: 4.5)
    let plays = FinalsPlayPlanner.plan(cues: kills + [laugh], in: range, selection: laughing)
    let play = try #require(plays.first)
    #expect(plays.count == 1)
    #expect(play.segment.start == original.segment.start && play.segment.end == laugh.lastSeen + 1.5)
    #expect(play.audioCutWindow == nil)
    #expect(play.segment.caption?.story?.title == original.segment.caption?.story?.title)
    let activity = kills + [laugh]
    let moment = try #require(HighlightScoring.moment(in: activity, selection: laughing))
    #expect(moment.primary.kind == .elimination)
}

@Test func laughBetweenPlaysNeverOverlapsThem() throws {
    let range = ScanRange(start: 0, end: 120)
    func pair(_ time: Double) -> [HUDCue] {
        [cue(.elimination, time, player: "FixturePlayer"), cue(.elimination, time + 3, player: "FixturePlayer")]
    }
    for time in stride(from: 24.0, through: 70, by: 1) {
        let plays = FinalsPlayPlanner.plan(cues: pair(20) + [try laugh(time, seconds: 6)] + pair(70), in: range, selection: laughing)
        for (left, right) in zip(plays, plays.dropFirst()) { #expect(left.segment.end <= right.segment.start) }
        #expect(plays.filter { $0.segment.activity?.contains { $0.kind == .laughter } == true }.count <= 1)
    }
    let many = try stride(from: 20.0, to: 400, by: 30).map { try laugh($0) }
    #expect(FinalsPlayPlanner.plan(cues: many, in: .init(start: 0, end: 420), selection: laughing).count == 4)
}

@Test func laughReachesTheDailyReelWithItsLeadUp() throws {
    let laugh = try laugh(32)
    let range = ScanRange(start: 0, end: 60)
    let play = try #require(FinalsPlayPlanner.plan(cues: [laugh], in: range, selection: laughing).first)
    let recording = Recording(path: "/tmp/synthetic.mp4", folder: WatchedFolder(id: "fixture", path: "/tmp"),
                              fingerprint: "fixture", fileSize: 1, modified: 1)
    let report = ReelReport(jobID: UUID(), recordingID: recording.id, sourceFingerprint: recording.fingerprint,
        detector: "synthetic", detectorVersion: 1, range: range, decodedFrames: 0, sampledFrames: 0, scanSeconds: 0,
        cues: [laugh], segments: [play.segment], artifact: nil, laughterReviewed: true)
    #expect(!report.needsLaughterReview(for: laughing))
    let request = DailyMontageRequest(day: "2026-12-04", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                      transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 15)
    let source = MontageSource(recording: recording, report: report)
    let clip = try #require(DailyMontagePlanner.plan(request: request, sources: [source], selection: laughing).clips.first)
    #expect(clip.start <= laugh.firstSeen - 9 && clip.end >= laugh.lastSeen)
    #expect(DailyMontagePlanner.plan(request: request, sources: [source]).clips.isEmpty)
}

@Test func frustrationNeedsAComplaintOrRegret() throws {
    for text in ["I shouldn't have pushed that", "Shouldn't have pushed that", "I probably should've waited", "Fuck, I shouldn’t have pushed that", "We should have won that one",
                 "Yeah, that's my bad.", "How did I miss that?"] {
        #expect(FrustrationWording(text) == .regret, "\(text)")
    }
    for text in ["How is that fair?", "There's fucking five of them.", "Fuck off, he was behind a wall", "That's so unfair"] {
        #expect(FrustrationWording(text) == .complaint, "\(text)")
    }
    // Swearing alone, praise and calm questions are not frustration.
    for text in ["Fuck off!", "What the fuck?", "Oh, for fuck's sake.", "Holy shit", "Good shit", "Why is it so dark in here?",
                 "We should have to go left", "That should have been a door", "I think it should have opened", "Three, two, one"] {
        #expect(FrustrationWording(text) == nil, "\(text)")
    }
}

@Test func frustrationJoinsSplitSentencesAndKeepsWordsPrivate() throws {
    let moments = HUDCue.frustration(in: [
        SpokenPhrase(start: 40, end: 41, text: "For fuck's sake."), SpokenPhrase(start: 41.4, end: 42, text: "He heard me."),
        SpokenPhrase(start: 45, end: 46, text: "That was my bad."), SpokenPhrase(start: 90, end: 91, text: "What the fuck?"),
    ])
    let moment = try #require(moments.first)
    #expect(moments.count == 1 && moment.kind == .frustration && moment.suitableForReel)
    #expect(moment.firstSeen == 40 && moment.lastSeen == 46 && moment.samples == 2)
    #expect(moment.evidence == "Regret heard in the recording audio (experimental)")
}

@Test func frustrationMakesClipsOnlyWhenSelected() throws {
    let range = ScanRange(start: 0, end: 400)
    let selection = HighlightSelection(events: HighlightSelection.defaultEvents + [.frustration])
    let moments = HUDCue.frustration(in: stride(from: 40.0, to: 400, by: 60).map { SpokenPhrase(start: $0, end: $0 + 2, text: "My bad") })
    #expect(moments.count == 6 && !HighlightSelection().events.contains(.frustration))
    #expect(FinalsPlayPlanner.plan(cues: moments, in: range).isEmpty && FinalsPlayPlanner.plan(cues: moments, in: range, selection: laughing).isEmpty)
    let plays = FinalsPlayPlanner.plan(cues: moments, in: range, selection: selection)
    #expect(plays.count == 4)
    let play = try #require(plays.first)
    #expect(play.segment.start == 10 && play.segment.end == 43.5)
    #expect(play.segment.caption?.story?.title == "A frustrating moment")
}
