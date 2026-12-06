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
    #expect(FinalsPlayPlanner.plan(cues: [payout], in: scan).first?.segment.caption?.story?.title ==
            "The team holds the cashout through a late steal")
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

@Test func linkedCombatAndObjectiveCuesStayInOnePlayInEitherOrder() throws {
    let kills = [cue(.elimination, 10), cue(.elimination, 20), cue(.elimination, 41)]
    let steal = cue(.cashoutSteal, 31)
    let plan = FinalsPlayPlanner.plan(cues: kills + [steal], in: .init(start: 0, end: 60),
                                      selection: .init(windowSeconds: 11))
    let play = try #require(plan.first)
    #expect(plan.count == 1)
    #expect(play.segment.cues == [kills[0].id, kills[1].id, steal.id, kills[2].id])
    #expect(play.segment.caption?.kind == .cashoutSteal)
    #expect(play.segment.start < 5)
    #expect(play.segment.end > 45)
    let window = try #require(play.audioCutWindow)
    #expect(window.start > 44)
    #expect(play.cutting(at: 39).endReason == .activityGap)
    #expect(play.cutting(at: window.start + 0.2).endReason == .quietAudio)

    let after = [cue(.cashoutSteal, 14), cue(.elimination, 25), cue(.elimination, 34)]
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
    #expect(firstAndSecond.allSatisfy { $0.streak?.fastForwards.isEmpty == true })
    #expect(HighlightCounts(cues: kills, segments: firstAndSecond).killStreaks == 2)
    let third = try #require(firstAndSecond[2].streak)
    #expect(third.within(.init(start: 101, end: 106))?.killNumbers == [3])

    // Saved scans v4 have death cards but have no life ID on first-person cues.
    for index in kills.indices { kills[index].life = nil }
    let legacy = FinalsPlayPlanner.plan(cues: kills + [cue(.death, 116)], in: range).map(\.segment)
    #expect(legacy.compactMap { $0.streak?.count } == [1, 2, 3, 1, 2, 3])
    let switchView = cue(.assist, 72, player: "OTHER", perspective: .spectator)
    let spectator = FinalsPlayPlanner.plan(cues: Array(kills.prefix(3)) + [switchView], in: range)
    #expect(spectator.isEmpty)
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
    let play = try #require(FinalsPlayPlanner.plan(cues: [payout], in: range,
                                                  selection: .init(minimumEvents: 1)).first)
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
    let clip = try #require(DailyMontagePlanner.plan(request: request,
        sources: [.init(recording: recording, report: report)]).clips.first)
    #expect(clip.start <= 11)
    #expect(clip.end >= 25)
    #expect(clip.duration <= 15)
}

@Test func objectiveTitlesNeedEvidenceForThePlayerActionAndTiming() throws {
    var payout = cue(.cashoutComplete, 21)
    payout.cashGain = 18_500
    payout.player = "FixturePlayer"
    payout.roundSecondsRemaining = 0
    var elimination = cue(.elimination, 18, player: "FixturePlayer", perspective: .spectator)
    elimination.deathOverlay = true
    let neutral = try #require(HighlightScoring.caption(for: [payout], from: 8, to: 28))
    #expect(neutral.story?.title == "The team banks the cashout")
    payout.player = nil
    let supported = try #require(HighlightScoring.caption(for: [elimination, payout], from: 8, to: 28))
    #expect(supported.story?.title == "FixturePlayer gets an elimination before the cashout")
    let trimmed = supported.withVisibleActivity([ReelActivityCue(payout)], includesAllObjectives: true)
    #expect(trimmed?.story == nil)

    var stopped = cue(.stealStopped, 20, player: "FixturePlayer")
    stopped.roundSecondsRemaining = 1
    let explicit = try #require(HighlightScoring.caption(for: [stopped, payout], from: 8, to: 28))
    #expect(explicit.kind == .stealStopped)
    #expect(explicit.story?.title == "FixturePlayer stops a cashout steal with 1s left in the round")
    stopped.roundSecondsRemaining = 0
    let overtime = try #require(HighlightScoring.caption(for: [stopped, payout], from: 8, to: 28))
    #expect(overtime.story?.title == "FixturePlayer stops a cashout steal just before payout")
}

@Test func dailyReelPreservesLongPlaysAndSkipsAPlayThatCannotFit() throws {
    let folder = WatchedFolder(id: "sample", path: "/tmp")
    let recording = Recording(path: "/tmp/synthetic.mp4", folder: folder, fingerprint: "fixture", fileSize: 1, modified: 1)
    let cues = [cue(.elimination, 7), cue(.cashoutSteal, 24), cue(.elimination, 31)]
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
    let clip = try #require(DailyMontagePlanner.plan(request: request, sources: [.init(recording: recording, report: report)]).clips.first)
    #expect(clip.activity == [ReelActivityCue(first)])
    #expect(clip.caption?.play?.eliminations == 1)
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
