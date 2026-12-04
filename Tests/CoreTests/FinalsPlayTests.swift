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

@Test func linkedCombatAndObjectiveCuesStayInOnePlayInEitherOrder() throws {
    let kills = [cue(.elimination, 10), cue(.elimination, 20), cue(.elimination, 41)]
    let steal = cue(.cashoutSteal, 31)
    let plan = FinalsPlayPlanner.plan(cues: kills + [steal], in: .init(start: 0, end: 60))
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
    let reversed = FinalsPlayPlanner.plan(cues: after, in: .init(start: 0, end: 45))
    #expect(reversed.count == 1)
    #expect(reversed.first?.segment.cues == after.map(\.id))
}

@Test func deathAndCameraChangeSeparateNearbyFightsWithinAScan() throws {
    let before = cue(.elimination, 10)
    let end = cue(.death, 12)
    let after = cue(.elimination, 16, player: "OTHER", perspective: .spectator)
    let plan = FinalsPlayPlanner.plan(cues: [before, end, after], in: .init(start: 6, end: 19))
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
    let views = FinalsPlayPlanner.plan(cues: spectating, in: .init(start: 0, end: 30))
    #expect(views.count == 2)
    #expect(views.first?.segment.endReason == .perspectiveChange)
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
    func daily(budget: Int) -> DailyMontagePlan {
        DailyMontagePlanner.plan(request: DailyMontageRequest(day: "2026-12-04", timeZone: "Pacific/Auckland",
            dateBasis: .recorded, transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: budget),
            sources: [source])
    }
    #expect(daily(budget: 45).clips.first?.duration == 37)
    #expect(daily(budget: 34).clips.first?.end == 37)
    #expect(daily(budget: 15).clips.isEmpty)
}
