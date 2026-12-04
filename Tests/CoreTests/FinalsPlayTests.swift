import ClipEngine
import Foundation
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
    #expect(daily(budget: 45, overlays: false).clips.first?.activity == nil)
    #expect(daily(budget: 34).clips.first?.end == 37)
    #expect(daily(budget: 15).clips.isEmpty)
}
