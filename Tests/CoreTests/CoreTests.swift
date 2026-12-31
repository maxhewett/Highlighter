import AVFoundation
import Foundation
import ImageIO
import Speech
@testable import VideoEngine
import Testing
import SharedModels
import StorageEngine
import MediaIngestion
import JobEngine
import EventEngine
import ClipEngine

@Test func reelCastResolvesExactHandlesAndScopesOCRCorrectionsToAConfirmedChildExport() {
    let recording = UUID()
    let reel = UUID()
    let child = ChildMontageMedia(instanceID: UUID(), name: "Child fixture", duration: 30, bytes: 1,
                                  sha256: String(repeating: "a", count: 64))
    func clip(_ name: String, id: String? = nil, shared: Bool = false, export: UUID? = nil) -> MontageClip {
        MontageClip(recordingID: recording, sourceFingerprint: "fixture", sourceReelID: export ?? reel,
                    recordingTitle: "Fixture", start: 0, end: 2, child: shared ? child : nil,
                    playerCard: MontagePlayerCard(name: name, embarkID: id))
    }
    let clips = [clip("MAX"), clip("max", id: "max#1111"), clip("ionwatso", shared: true),
                 clip("jonwatso", id: "jonwatso#2222", shared: true), clip("ionwatso", shared: true, export: UUID()),
                 clip("mate"), clip("mate", id: "mate#3333"), clip("mate", id: "mate#4444")]
    let resolved = MontagePlayerCard.resolvingIdentities(in: clips, roster: ["max#1111", "jonwatso#2222"])
    #expect(resolved[0]?.featureKey == resolved[1]?.featureKey)
    #expect(resolved[2]?.name == "jonwatso" && resolved[2]?.featureKey == resolved[3]?.featureKey)
    #expect(resolved[4]?.featureKey == "ionwatso")
    #expect(resolved[5]?.embarkID == nil && resolved[6]?.featureKey != resolved[7]?.featureKey)
    let distinct = MontagePlayerCard.resolvingIdentities(in: clips, roster: ["ionwatso#5555", "jonwatso#2222"])
    #expect(distinct[2]?.featureKey == "ionwatso#5555")
}

@Test func aPlayerCardUsesTheOutcomeOfTheMatchedClipOnly() {
    let capture = Date(timeIntervalSince1970: 0)
    let win = RecordingMatchSpan(id: "win", mode: "Ranked", embarkID: "Fixture#0042", captureStart: capture,
        range: .init(start: 0, end: 100), rounds: [], rankedScoreDelta: 620)
    let loss = RecordingMatchSpan(id: "loss", mode: "Ranked", embarkID: "Fixture#0042", captureStart: capture,
        range: .init(start: 100, end: 200), rounds: [], rankedScoreDelta: -410)
    let wrongPlayer = RecordingMatchSpan(id: "other", mode: "Ranked", embarkID: "Fixture#0018", captureStart: capture,
        range: .init(start: 0, end: 100), rounds: [], rankedScoreDelta: 1_000)
    let hidden = RecordingMatchSpan(id: "hidden", mode: "Ranked", embarkID: "Fixture#0042", captureStart: capture,
        range: .init(start: 200, end: 300), rounds: [])
    let spans = [win, loss, wrongPlayer, hidden]
    let player = MontagePlayerCard(name: "fixture", embarkID: "fixture#0042")
    #expect(player.withMatchOutcome(at: 80, in: spans).matchRank?.delta == 620)
    #expect(player.withMatchOutcome(at: 100, in: spans).matchRank?.delta == -410)
    #expect(player.withMatchOutcome(at: 220, in: spans).matchRank == nil)
    #expect(MontagePlayerCard(name: "fixture").withMatchOutcome(at: 80, in: spans).matchRank == nil)
}

@Test func finalsCrestsUseTheDisplayedScoreAndKeepVerifiedLeagueLabels() {
    #expect(FinalsRankCrest(league: nil, score: 30_535)?.label == "Platinum 4")
    #expect(FinalsRankCrest(league: "Platinum", score: 32_500)?.label == "Platinum 3")
    #expect(FinalsRankCrest(league: nil, score: 47_499)?.label == "Diamond 2")
    #expect(FinalsRankCrest(league: nil, score: 47_500) == nil)
    #expect(FinalsRankCrest(league: "Ruby", score: 55_000)?.label == "Ruby")
    #expect(FinalsRankCrest(providerIndex: 13)?.label == "Platinum 4")
}

@Test func dailyReelUsesContributorTimeForSelection() throws {
    // Synthetic reel candidates with local and paired events competing for the same time budget.
    let origin = Date(timeIntervalSince1970: 0)
    let request = DailyMontageRequest(day: "2026-12-13", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                     transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 90)
    let child = ChildMontageMedia(instanceID: UUID(), name: "Child fixture", duration: 90, bytes: 1,
                                  sha256: String(repeating: "a", count: 64))
    let localID = UUID()
    let childID = UUID()
    func clip(id: UUID, start: Double, end: Double, kinds: [HUDCueKind], child: ChildMontageMedia? = nil) -> MontageClip {
        MontageClip(recordingID: id, sourceFingerprint: id.uuidString, sourceReelID: id, recordingTitle: "Fixture",
                    start: start, end: end, activity: kinds.enumerated().map {
                        ReelActivityCue(time: start + Double($0.offset + 1), kind: $0.element)
                    }, child: child)
    }
    let local = [clip(id: localID, start: 0, end: 64, kinds: Array(repeating: .elimination, count: 6)),
                 clip(id: localID, start: 70, end: 89, kinds: [.elimination, .elimination])]
    let remote = [clip(id: childID, start: 0, end: 12, kinds: [.elimination], child: child),
                  clip(id: childID, start: 12, end: 35, kinds: [.elimination, .elimination, .teamWipe], child: child),
                  clip(id: childID, start: 40, end: 59, kinds: [.cashoutSteal, .assist], child: child)]
    let plan = DailyMontagePlanner.combine(.init(request: request, clips: local), localDates: [localID: origin],
                                          remote: remote.map { ($0, origin.addingTimeInterval(1)) })
    #expect(plan.clips.contains(remote[1]))
    #expect(plan.clips.contains(remote[2]))
    #expect(plan.clips.contains(local[1]))
    #expect(plan.clips.reduce(0) { $0 + $1.duration } <= Double(request.maxSeconds))
}

@Test func dailyReelFavorsSeveralPlaysOverOneTakingAnEntireShare() {
    // Synthetic candidates reproduce the 150-second reel budget with two long streaks.
    let origin = Date(timeIntervalSince1970: 0)
    let localID = UUID()
    let childID = UUID()
    let child = ChildMontageMedia(instanceID: UUID(), name: "Child fixture", duration: 145, bytes: 1,
                                sha256: String(repeating: "a", count: 64))
    func clip(_ id: UUID, start: Double, duration: Double, eliminations: Int, child: ChildMontageMedia? = nil) -> MontageClip {
        MontageClip(recordingID: id, sourceFingerprint: id.uuidString, sourceReelID: id, recordingTitle: "Fixture",
                    start: start, end: start + duration, activity: (1...eliminations).map {
                        ReelActivityCue(time: start + Double($0), kind: .elimination)
                    }, child: child)
    }
    let local = [clip(localID, start: 0, duration: 68, eliminations: 6),
                 clip(localID, start: 70, duration: 20, eliminations: 2),
                 clip(localID, start: 95, duration: 18, eliminations: 2)]
    let remote = [clip(childID, start: 0, duration: 73, eliminations: 5, child: child),
                  clip(childID, start: 75, duration: 33, eliminations: 2, child: child),
                  clip(childID, start: 112, duration: 31, eliminations: 2, child: child)]
    let request = DailyMontageRequest(day: "2026-12-13", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                     transition: .slide, transitionSeconds: 0.25, title: "Fixture reel", maxSeconds: 150)
    let plan = DailyMontagePlanner.combine(.init(request: request, clips: local), localDates: [localID: origin],
                                          remote: remote.map { ($0, origin.addingTimeInterval(1)) })
    #expect(plan.clips.filter { $0.child != nil } == Array(remote.dropFirst()))
    #expect(plan.clips.filter { $0.child == nil } == Array(local.dropFirst()))
    #expect(plan.clips.reduce(0) { $0 + $1.duration } <= 148.05)
}

@Test func dailyReelCanSwitchCamerasInTwoDifferentPlaysFromOneMatch() {
    // Both original-recording angles are in the same fixture match and have no qualifying play of their own.
    let origin = Date(timeIntervalSince1970: 0)
    let match = "fixture-match"
    let round = "fixture-round"
    let request = DailyMontageRequest(day: "2026-12-13", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                     transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 60)
    let primary = UUID()
    let alternate = UUID()
    func cue(_ time: Double, delayedBy delay: Double = 0, target: String) -> MontageAngleCue {
        MontageAngleCue(matchID: match, roundID: round, captureTime: origin.addingTimeInterval(time + delay),
                        time: time, target: target)
    }
    let plays = [cue(20, target: "OPPONENT1"), cue(40, target: "OPPONENT2")].map {
        MontageClip(recordingID: primary, sourceFingerprint: "primary", sourceReelID: primary, recordingTitle: "Primary",
                    start: $0.time - 4, end: $0.time + 4, playerCard: .init(name: "Alice"), angleCues: [$0])
    }
    let otherView = MontageClip(recordingID: alternate, sourceFingerprint: "alternate", sourceReelID: alternate,
        recordingTitle: "Other view", start: 0, end: 60, playerCard: .init(name: "Bob"),
        angleCues: [cue(22, delayedBy: -1.5, target: "OPPONENT1"), cue(42, delayedBy: -1.8, target: "OPPONENT2")])
    let plan = DailyMontagePlanner.combine(.init(request: request, clips: plays), localDates: [primary: origin],
                                          remote: [], angles: [otherView])
    #expect(plan.clips.map(\.recordingID) == [primary, alternate, primary, alternate])
    #expect(plan.clips.filter { $0.alternateAngle == true }.map(\.start) == [22.85, 42.85])
    #expect(plan.clips.filter { $0.cameraCut == true }.count == 2)
    for (outgoing, incoming) in [(plan.clips[0], plan.clips[1]), (plan.clips[2], plan.clips[3])] {
        #expect(abs(incoming.start - outgoing.end - 2) < 0.001)
        #expect(abs(outgoing.duration + incoming.duration - 8) < 0.001)
    }
}

@Test func dailyReelGroupsTwoQualifiedPlaysWithTheSameRoundClock() throws {
    // Synthetic clock observations of the same fight in two recordings with different start times.
    let timestamp = Date(timeIntervalSince1970: 100)
    let request = DailyMontageRequest(day: "2026-12-13", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                     transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 60)
    let alice = UUID(), bob = UUID(), other = UUID()
    func clip(_ id: UUID, name: String, start: Double, time: Double, kind: HUDCueKind, clock: Int,
              capture: Date = timestamp) -> MontageClip {
        let activity = [ReelActivityCue(time: time, kind: kind)] +
            (name == "Alice" ? [.init(time: time + 3, kind: .elimination)] : []) +
            (name == "Bob" ? [.init(time: time + 9, kind: .elimination)] : [])
        return MontageClip(recordingID: id, sourceFingerprint: id.uuidString, sourceReelID: id, recordingTitle: "Fixture",
                    start: start, end: start + (name == "Bob" ? 18 : 12), activity: activity,
                    playerCard: .init(name: name), angleCues: [.init(matchID: id.uuidString, roundID: "fixture-round",
                        captureTime: capture, time: time, target: "", kind: kind, roundSecondsRemaining: clock)])
    }
    let first = clip(alice, name: "Alice", start: 20, time: 25, kind: .elimination, clock: 96)
    let second = clip(bob, name: "Bob", start: 5, time: 10, kind: .assist, clock: 95,
                      capture: timestamp.addingTimeInterval(4))
    let independent = clip(other, name: "Casey", start: 7, time: 12, kind: .assist, clock: 73)
    let plan = DailyMontagePlanner.combine(.init(request: request, clips: [first, independent, second]),
                                            localDates: [:], remote: [])
    #expect(plan.clips.map(\.recordingID) == [alice, bob, alice, bob, other])
    #expect(plan.clips.filter { $0.cameraCut == true }.map(\.recordingID) == [bob, alice])
    #expect(plan.clips.filter { $0.alternateAngle == true }.map(\.recordingID) == [bob])
    #expect(plan.clips.flatMap { $0.activity ?? [] }.map(\.time) == [25, 28, 19, 12])
    #expect(abs(plan.clips[1].start + 15 - plan.clips[0].end) < 0.001)
    #expect(abs(plan.clips[1].end + 15 - plan.clips[2].start) < 0.001)
}

@Test func dailyReelAlignsDifferentActionsByCountdownAndSharedPayment() throws {
    // Timing fixture from the Dec 30 SYS$HORIZON round. The parent's match history was empty.
    let request = DailyMontageRequest(day: "2026-12-30", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                     transition: .stinger, transitionSeconds: 0.45, title: nil, maxSeconds: 150)
    let origin = Date(timeIntervalSince1970: 1_798_632_050)
    let player = UUID(), teammate = UUID()
    var recording = Recording(path: "/tmp/fixture.mp4", folder: WatchedFolder(id: "fixture", path: "/tmp"),
                              fingerprint: "local", fileSize: 1, modified: origin.timeIntervalSince1970)
    recording.metadata = MediaMetadata(duration: 900.063, width: 1920, height: 1080, frameRate: 60, codec: "avc1")
    func observation(_ time: Double, clock: Int?, payout: Int? = nil) throws -> RecordingAngleObservation {
        var cue = HUDCue(kind: payout == nil ? .elimination : .cashoutComplete, timestamp: time, evidence: "Fixture",
                         ocrConfidence: 1, perspective: .firstPerson, player: "Alice", cashGain: payout)
        cue.samples = 2
        cue.roundSecondsRemaining = clock
        return try #require(RecordingAngleObservation(cue: cue))
    }
    var local = MontageClip(recordingID: player, sourceFingerprint: "local", sourceReelID: player, recordingTitle: "Local",
        start: 675.9, end: 706.8, activity: [.init(time: 685.18, kind: .elimination), .init(time: 695.06, kind: .elimination),
        .init(time: 696.8, kind: .teamWipe)], playerCard: .init(name: "Alice"), arena: .init(map: "SYS$HORIZON", mode: "Cashout"))
    local.timing = try MontageTiming(clock: RecordingMatchClock(recording: recording),
        observations: [observation(685.18, clock: 485), observation(695.06, clock: 475), observation(703.8, clock: nil, payout: 25000)])
    let child = MontageClip(recordingID: teammate, sourceFingerprint: "remote", sourceReelID: teammate, recordingTitle: "Child",
        start: 81.03, end: 116.4, activity: [.init(time: 93.03, kind: .elimination), .init(time: 99.3, kind: .assist),
        .init(time: 101.45, kind: .reaction), .init(time: 106.9, kind: .cashoutComplete)],
        playerCard: .init(name: "Bob"), angleCues: [.init(matchID: "fixture", roundID: "final", captureTime: origin.addingTimeInterval(-186),
        time: 106.9, target: "", kind: .cashoutComplete, roundSecondsRemaining: 467, cashGain: 25000)],
        arena: .init(map: "SYS$HORIZON", mode: "Ranked"))
    func edit(_ a: MontageClip, _ b: MontageClip) -> [MontageClip] {
        DailyMontagePlanner.combine(.init(request: request, clips: [a]), localDates: [:], remote: [(b, origin)]).clips
    }
    let shots = edit(local, child)
    #expect(shots.map(\.recordingID) == [player, teammate, player, teammate])
    #expect(shots.dropFirst().allSatisfy { $0.cameraCut == true })
    #expect(shots.flatMap { $0.activity ?? [] }.map(\.kind) == [.elimination, .elimination, .elimination, .teamWipe, .reaction, .cashoutComplete])
    let positions = shots.map { $0.recordingID == player ? 0.0 : 703.8 - 106.9 }
    for i in shots.indices.dropFirst() {
        #expect(abs(shots[i-1].end + positions[i-1] - shots[i].start - positions[i]) < 0.001)
    }
    var conflict = child
    conflict.angleCues = [.init(matchID: "fixture", roundID: "final", captureTime: origin.addingTimeInterval(-186),
        time: 106.9, target: "", kind: .cashoutComplete, roundSecondsRemaining: 310, cashGain: 25000)]
    #expect(edit(local, conflict).count == 2)
    var differentRound = local
    differentRound.angleCues = [.init(matchID: "fixture", roundID: "earlier", captureTime: origin.addingTimeInterval(-196),
        time: 703.8, target: "", kind: .cashoutComplete, cashGain: 25000)]
    #expect(edit(differentRound, child).count == 2)

    // The second camera has a recording, but no qualifying highlight. Its source
    // clock shows an elimination between Alice's two kills and the same payout.
    let original = MontageClip(recordingID: teammate, sourceFingerprint: "remote", sourceReelID: teammate,
        recordingTitle: "Original", start: 0, end: 900, playerCard: .init(name: "Bob"),
        angleCues: [
            .init(matchID: "fixture", roundID: "final", captureTime: origin.addingTimeInterval(-200),
                  time: 690.33, target: "", kind: .elimination, roundSecondsRemaining: 481),
            .init(matchID: "fixture", roundID: "final", captureTime: origin.addingTimeInterval(-186),
                  time: 704.2, target: "", kind: .cashoutComplete, roundSecondsRemaining: 467, cashGain: 25000)
        ], childRecording: .init(instanceID: UUID(), name: "Child fixture", duration: 900))
    let single = DailyMontagePlanner.combine(.init(request: request, clips: [local]), localDates: [:],
                                             remote: [], angles: [original])
    let incoming = try #require(single.clips.first { $0.alternateAngle == true })
    #expect(incoming.start < 690.33 && incoming.end > 690.33 && incoming.duration <= 6)
    #expect(single.clips.flatMap { $0.activity ?? [] } == local.activity)
    #expect(abs(single.clips.reduce(0) { $0 + $1.duration } - local.duration) < 0.001)
}

@Test func voiceOnlyAngleOfAThousandDollarStealJoinsTheOriginalFight() throws {
    let before: Set<Int> = [17568, 36500, 30550, 16673]
    let after: Set<Int> = [18568, 36500, 30550, 16673]
    let main = [(time: 243.5, balances: before), (time: 244.5, balances: after)]
    let other = [(time: 26.0, balances: before), (time: 26.5, balances: after)]
    let offset = try #require(DailyMontagePlanner.stealOffset(primary: main, alternate: other, gain: 1000))
    let flicker: [(time: Double, balances: Set<Int>)] = [
        (243.5, before), (244, [30550, 18000, 16673]), (244.5, after)
    ]
    let obscured: [(time: Double, balances: Set<Int>)] = [(26, before), (26.5, [18568, 30550, 16673])]
    #expect(DailyMontagePlanner.stealOffset(primary: flicker, alternate: obscured, gain: 1000) == offset)
    #expect(DailyMontagePlanner.stealOffset(primary: main, alternate: other, gain: 500) == nil)
    #expect(DailyMontagePlanner.stealOffset(primary: main, alternate: [
        (time: 26, balances: [17568, 36500, 49000]), (time: 26.5, balances: [18568, 36500, 49000])
    ], gain: 1000) == nil)
    let a = UUID(), b = UUID()
    let fight = MontageClip(recordingID: a, sourceFingerprint: "a", sourceReelID: a, recordingTitle: "Fixture",
        start: 232, end: 254.6, activity: [.init(time: 244, kind: .cashoutSteal),
        .init(time: 245.75, kind: .reaction), .init(time: 245.86, kind: .elimination)])
    let response = MontageClip(recordingID: b, sourceFingerprint: "b", sourceReelID: b, recordingTitle: "Fixture",
        start: 21.4, end: 35.9, activity: [.init(time: 28.4, kind: .reaction), .init(time: 31.9, kind: .reaction)])
    let result = DailyMontagePlanner.joinSteal([fight, response], primary: 0, alternate: 1, offset: offset)
    #expect(result.map(\.recordingID) == [a, b])
    #expect(result.dropFirst().allSatisfy { $0.cameraCut == true })
    #expect(result.flatMap { $0.activity ?? [] }.map(\.kind) == [.cashoutSteal, .reaction, .elimination, .reaction])
    #expect(abs(result[0].end + offset - result[1].start) < 0.001)
    #expect(abs(result[1].end - response.end) < 0.001)
    #expect(abs(result.reduce(0) { $0 + $1.duration } - fight.duration) < 1)
}

@Test func dailyReelSwitchesToTheFinisherBeforeTheSharedElimination() {
    let instant = Date(timeIntervalSince1970: 100)
    let request = DailyMontageRequest(day: "2026-12-13", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                     transition: .stinger, transitionSeconds: 0.75, title: nil, maxSeconds: 30)
    let alice = UUID(), bob = UUID()
    func cue(_ kind: HUDCueKind, at time: Double) -> MontageAngleCue {
        .init(matchID: "fixture-match", roundID: "fixture-round", captureTime: instant, time: time, target: "OPPONENT", kind: kind)
    }
    let main = MontageClip(recordingID: alice, sourceFingerprint: "alice", sourceReelID: alice, recordingTitle: "Fixture",
        start: 5, end: 18, activity: [.init(time: 10, kind: .assist), .init(time: 14, kind: .elimination)],
        playerCard: .init(name: "Alice"), angleCues: [cue(.assist, at: 10)])
    let other = MontageClip(recordingID: bob, sourceFingerprint: "bob", sourceReelID: bob, recordingTitle: "Fixture",
        start: 40, end: 60, activity: [.init(time: 50, kind: .elimination)],
        playerCard: .init(name: "Bob"), angleCues: [cue(.elimination, at: 50)])
    let plan = DailyMontagePlanner.combine(.init(request: request, clips: [main]), localDates: [:], remote: [], angles: [other])
    #expect(plan.clips.map(\.recordingID) == [alice, bob, alice])
    #expect(plan.clips[0].end == 9 && plan.clips[1].start == 49)
    #expect(plan.clips[1].activity == [.init(time: 50, kind: .elimination)])
    #expect(plan.clips[2].activity == [.init(time: 14, kind: .elimination)])
    #expect(abs(plan.clips.reduce(0) { $0 + $1.duration } - main.duration) < 0.001)
}

@Test func reelArenaUsesTheEditedRoundMap() {
    let opening = Date(timeIntervalSince1970: 1_800_000_000)
    let first = FinalsRoundWindow(id: "one", startedAt: opening,
                                 endedAt: opening.addingTimeInterval(90), map: "Monaco")
    let second = FinalsRoundWindow(id: "two", startedAt: opening.addingTimeInterval(100),
                                  endedAt: opening.addingTimeInterval(190), map: "Seoul")
    let span = RecordingMatchSpan(id: "fixture", mode: "Ranked", embarkID: "Fixture#0001",
                                  captureStart: opening, range: .init(start: 0, end: 190), rounds: [first, second],
                                  map: "Monaco")
    #expect(ReelArena.at(40, in: [span]) == ReelArena(map: "Monaco", mode: "Ranked"))
    #expect(ReelArena.at(125, in: [span]) == ReelArena(map: "Seoul", mode: "Ranked"))
    #expect(ReelArena.at(95, in: [span]) == ReelArena(map: nil, mode: "Ranked"))
    #expect(ReelArena.at(200, in: [span]) == nil)
}
import GamePluginKit

@Test func loadoutReadingsRequireTheSameNamedViewAndARecognizedWeapon() {
    let active = HUDReading(text: "250/250 TestPlayer", confidence: 0.95, lines: [
        .init(text: "250/250", x: 0.05, y: 0.28, confidence: 0.96),
        .init(text: "TestPlayer", x: 0.21, y: 0.58, confidence: 0.95),
    ])
    let clear = HUDReading(text: "", confidence: 0)
    let weapon = HUDReading(text: "MODEL 1887", confidence: 0.94, lines: [
        .init(text: "MODEL 1887", x: 0.12, y: 0.40, confidence: 0.94),
    ])
    let wrongClass = HUDReading(text: "KS-23", confidence: 0.95, lines: [
        .init(text: "KS-23", x: 0.12, y: 0.40, confidence: 0.95),
    ])
    let spectator = HUDReading(text: "RESPAWN AVAILABLE IN 20", confidence: 0.95)
    #expect(TheFinalsHUDTracker.loadoutReading(active: active, footer: clear, death: clear, equipment: weapon,
                                               player: "TestPlayer#1234", perspective: .firstPerson) ==
        DetectedLoadout(build: .medium, weapon: "Model 1887"))
    #expect(TheFinalsHUDTracker.loadoutReading(active: active, footer: clear, death: clear, equipment: wrongClass,
                                               player: "TestPlayer", perspective: .firstPerson) == DetectedLoadout(build: .medium))
    #expect(TheFinalsHUDTracker.loadoutReading(active: active, footer: spectator, death: clear, equipment: weapon,
                                               player: "TestPlayer", perspective: .firstPerson) == nil)
    #expect(TheFinalsHUDTracker.loadoutReading(active: active, footer: spectator, death: clear, equipment: weapon,
                                               player: "OtherPlayer", perspective: .spectator) == nil)
    let heavy = HUDReading(text: "229 / 325 TestPlayer", confidence: 1, lines: [
        .init(text: "229 / 325", x: 0.12, y: 0.55, confidence: 1),
        .init(text: "TestPlayer", x: 0.24, y: 0.93, confidence: 1),
    ])
    let clippedLabel = HUDReading(text: "EWIS GUN", confidence: 1, lines: [
        .init(text: "EWIS GUN", x: 0.22, y: 0.42, confidence: 1),
    ])
    #expect(TheFinalsHUDTracker.loadoutReading(active: heavy, footer: clear, death: clear, equipment: clippedLabel,
                                               player: "TestPlayer", perspective: .firstPerson) == DetectedLoadout(build: .heavy, weapon: "Lewis Gun"))
}

@Test func weeklyReelsCoverMondayThroughSundayAcrossDaylightSaving() throws {
    // New Zealand returned to standard time on Sunday, 5 April 2026.
    let week = DailyMontageRequest(day: "2026-03-30", timeZone: "Pacific/Auckland", dateBasis: .recorded,
        transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 150, throughDay: "2026-04-05")
    #expect(week.isCalendarWeek && week.defaultTitle.hasPrefix("Weekly Highlights"))
    #expect(try week.validated().window.duration == 169 * 3_600)
    let partial = DailyMontageRequest(day: week.day, timeZone: week.timeZone, dateBasis: week.dateBasis,
        transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 150, throughDay: "2026-04-04")
    #expect(!partial.isCalendarWeek)
}

@Test func discordScheduleUsesPreviousLocalDayAndDoesNotBackdateActivation() throws {
    let clock = ISO8601DateFormatter()
    var schedule = DiscordSchedule()
    schedule.enabled = true
    schedule.time = "09:30"
    schedule.timeZone = "Pacific/Auckland"
    let onTime = try #require(clock.date(from: "2026-12-04T20:30:00Z"))
    let enabled = onTime.addingTimeInterval(-100)
    let due = try #require(schedule.due(on: onTime, enabledSince: enabled))
    #expect(due.day == "2026-12-04")
    #expect(due.window.start == clock.date(from: "2026-12-03T11:00:00Z"))
    #expect(due.window.end == clock.date(from: "2026-12-04T11:00:00Z"))
    #expect(schedule.due(on: onTime.addingTimeInterval(-1), enabledSince: enabled) == nil)
    #expect(schedule.due(on: onTime.addingTimeInterval(60), enabledSince: onTime.addingTimeInterval(1)) == nil)
    #expect(schedule.nextPost(after: onTime) == clock.date(from: "2026-12-05T20:30:00Z"))
    #expect(try WatchRoster.handles(["HUDName", "https://finals.id/player/HUDName%231234"]) == ["hudname"])
}

@Test func discordCanPostAnOvernightSessionTheNextMorning() throws {
    let clock = ISO8601DateFormatter()
    var schedule = DiscordSchedule()
    schedule.enabled = true
    schedule.timeZone = "Pacific/Auckland"
    schedule.time = "09:00"
    schedule.sessionStart = "21:00"
    schedule.sessionEnd = "02:00"
    let post = try #require(clock.date(from: "2026-12-04T20:00:00Z"))
    let due = try #require(try schedule.validated().due(on: post, enabledSince: .distantPast))
    #expect(due.day == "2026-12-04")
    #expect(due.request.throughDay == "2026-12-05")
    #expect(due.window.start == clock.date(from: "2026-12-04T08:00:00Z"))
    #expect(due.window.end == clock.date(from: "2026-12-04T13:00:00Z"))
    #expect(try due.request.validated().window == due.window)
    #expect(schedule.due(on: post.addingTimeInterval(-1), enabledSince: .distantPast) == nil)
    schedule.time = "01:30"
    #expect(throws: PlatformError.self) { try schedule.validated() }
}

@Test func weeklyMonthlyAndSeasonSchedulesRunIndependentlyOnTheSameMorning() throws {
    let clock = ISO8601DateFormatter()
    var schedule = DiscordSchedule()
    schedule.enabled = true
    schedule.timeZone = "Pacific/Auckland"
    schedule.time = "10:00"
    schedule.cadences = [.daily, .weekly, .monthly, .rankedSeason]
    schedule.rankedSeason = .init(name: "Fixture Season", startDay: "2027-01-01", endDay: "2027-01-31")
    let post = try #require(clock.date(from: "2027-01-31T21:00:00Z"))
    let before = post.addingTimeInterval(-1)
    let earliestDays = ["2027-01-31", "2027-01-25", "2027-01-01", "2027-01-01"]
    let all = try schedule.validated().selectedCadences
    let due = try all.map { cadence in
        #expect(schedule.next(cadence, after: before)?.post == post)
        #expect(schedule.due(cadence, on: before, enabledSince: .distantPast) == nil)
        #expect(schedule.due(cadence, on: post, enabledSince: post.addingTimeInterval(1)) == nil)
        return try #require(schedule.due(cadence, on: post, enabledSince: .distantPast))
    }
    #expect(due.map(\.day) == earliestDays)
    #expect(due.map { $0.request.throughDay } == [nil, "2027-01-31", "2027-01-31", "2027-01-31"])
    #expect(Set(zip(all, due).map { cadence, period in cadence.deliveryID(day: period.day) }).count == 4)
    #expect(due.filter { $0.request.rankedOnly }.map { $0.request.title } == ["Fixture Season · Ranked Highlights"])
    #expect(schedule.next(.rankedSeason, after: post) == nil)
}

@Test func namedDailyRosterKeepsOnlyMatchingCues() throws {
    let folder = WatchedFolder(id: "capture", path: "/tmp")
    let recording = Recording(path: "/tmp/fixture.mp4", folder: folder, fingerprint: "fixture", fileSize: 1, modified: 1)
    let teammate = [4.0, 7].map { time in
        var cue = HUDCue(kind: .elimination, timestamp: time, evidence: "Fixture", ocrConfidence: 1,
                         perspective: .firstPerson, player: "ONE")
        cue.samples = 2
        return cue
    }
    var other = HUDCue(kind: .cashoutComplete, timestamp: 16, evidence: "Fixture", ocrConfidence: 1, player: "TWO")
    other.samples = 2
    let reel = ReelReport(jobID: UUID(), recordingID: recording.id, sourceFingerprint: recording.fingerprint,
                          detector: "synthetic", detectorVersion: 1, range: ScanRange(start: 0, end: 25),
                          decodedFrames: 0, sampledFrames: 0, scanSeconds: 0, cues: teammate + [other],
                          segments: [ReelSegment(start: 0, end: 22, cues: (teammate + [other]).map(\.id))], artifact: nil)
    let request = try DailyMontageRequest(day: "2026-12-04", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                         transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 30,
                                         players: ["ONE#1234"]).validated().request
    let plan = DailyMontagePlanner.plan(request: request, sources: [MontageSource(recording: recording, report: reel)])
    let clip = try #require(plan.clips.first)
    #expect(plan.clips.count == 1)
    #expect(clip.caption?.player == "ONE")
    #expect(clip.activity == teammate.map(ReelActivityCue.init))
    #expect(clip.end < other.firstSeen)
}

@Test func automaticMatchContextRequiresOneStrongCapturePlacement() {
    let stamp = Date(timeIntervalSince1970: 1_800_000_000)
    var item = Recording(path: "/tmp/fixture.mp4", folder: WatchedFolder(id: "fixture", path: "/tmp"),
                         fingerprint: "fixture", fileSize: 1, modified: stamp.timeIntervalSince1970)
    item.metadata = MediaMetadata(duration: 600, width: 1920, height: 1080, frameRate: 60, codec: "avc1", creationDate: stamp)
    let clock = RecordingMatchClock(recording: item)
    func match(_ name: String, start: Double, end: Double) -> MatchSnapshot {
        MatchSnapshot(source: .finalsID, embarkID: "Fixture#0001", mode: "Ranked",
                      startedAt: stamp.addingTimeInterval(start), endedAt: stamp.addingTimeInterval(end), providerMatchID: name)
    }
    let ending = match("ending", start: -590, end: -12)
    let starting = match("starting", start: 9, end: 590)
    let straddling = match("straddling", start: -259, end: 291)
    #expect(MatchCandidate.automatic([ending], using: clock)?.timing?.assumedCaptureEdge == .end)
    #expect(MatchCandidate.automatic([starting], using: clock)?.timing?.assumedCaptureEdge == .start)
    #expect(MatchCandidate.automatic([ending, starting], using: clock) == nil)
    #expect(MatchCandidate.automatic([straddling], using: clock) == nil)
}

private func temporary() throws -> URL { let url = FileManager.default.temporaryDirectory.appendingPathComponent("HighlighterTests-" + UUID().uuidString); try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true); return url }
private func recording(_ root: URL, fingerprint: String = "abc") -> Recording { Recording(path: root.appendingPathComponent("game.mp4").path, folder: WatchedFolder(id: "test", path: root.path), fingerprint: fingerprint, fileSize: 10, modified: 1) }

@Test func childVersion14LayoutUsesTheRecordedBadgeWhenMetadataIsMissing() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let framed = root.appendingPathComponent("synthetic-legacy-badge.mp4")
    let fullFrame = root.appendingPathComponent("synthetic-full-frame.mp4")
    try await writeSolidVideo(to: framed, width: 960, height: 540, pixel: 0xFF30202A, legacyBadge: true)
    try await writeSolidVideo(to: fullFrame, width: 960, height: 540, pixel: 0xFFBE303A)
    func media(_ presentation: ReelPresentation? = nil) -> ChildMontageMedia {
        ChildMontageMedia(instanceID: UUID(), name: "Child fixture", duration: 2, bytes: 1,
                          sha256: String(repeating: "a", count: 64), presentation: presentation, graphicsVersion: 14)
    }
    let range = ScanRange(start: 0, end: 2)
    #expect(try await MontageExporter.childExportIsFramed(media(), source: framed, within: range))
    #expect(try await !MontageExporter.childExportIsFramed(media(), source: fullFrame, within: range))
    #expect(try await !MontageExporter.childExportIsFramed(media(.fullFrame), source: framed, within: range))
    let viewport = MontageExporter.normalizedGameplayViewport(graphicsVersion: 14)
    #expect(abs(viewport.minY - 0.03) < 0.0001 && abs(viewport.width - 0.84) < 0.0001)
}

private let discordTestFFmpeg = ProcessInfo.processInfo.environment["HIGHLIGHTER_TEST_FFMPEG"] ?? "/opt/homebrew/bin/ffmpeg"

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: discordTestFFmpeg), "Requires FFmpeg with libx264"))
func discordAttachmentRecoversFromNativeFailureWithTheFullVideoAndAudio() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let input = root.appendingPathComponent("synthetic-960x540-with-audio.mp4")
    let output = root.appendingPathComponent("discord.mp4")
    let fixture = Process()
    fixture.executableURL = URL(fileURLWithPath: discordTestFFmpeg)
    fixture.arguments = ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=960x540:rate=30:duration=4",
        "-f", "lavfi", "-i", "sine=frequency=440:duration=4", "-c:v", "libx264", "-crf", "12", "-threads", "2",
        "-c:a", "aac", input.path]
    try fixture.run()
    fixture.waitUntilExit()
    try #require(fixture.terminationStatus == 0)
    let original = try Data(contentsOf: input)
    let artifact = try await ReelExporter.verifiedMP4(at: input, duration: 4, hasAudio: true)
    let budget = 245_000
    try #require(artifact.fileSize > budget)
    let passthrough = try await DiscordAttachment.prepare(source: input, artifact: artifact, destination: output,
        maxBytes: Int(artifact.fileSize), ffmpeg: discordTestFFmpeg, native: { _, _, _, _ in
            Issue.record("An in-budget original should bypass encoding.")
        })
    #expect(passthrough == input)

    let recovered = try await DiscordAttachment.prepare(source: input, artifact: artifact, destination: output,
        maxBytes: budget, ffmpeg: discordTestFFmpeg, onFallback: { reason in
            #expect(reason == "Simulated native pixel-transfer failure")
        }, native: { _, _, _, _ in
            throw PlatformError.media("Simulated native pixel-transfer failure")
        })
    #expect(recovered == output)
    let copy = try await ReelExporter.verifiedMP4(at: recovered, duration: artifact.duration, hasAudio: true)
    #expect(copy.fileSize <= budget)
    #expect(copy.width == 640 && copy.height == 360)
    #expect(copy.audioTracks == artifact.audioTracks)
    #expect(try Data(contentsOf: input) == original)
    #expect(Set(try FileManager.default.contentsOfDirectory(atPath: root.path)) == [input.lastPathComponent, output.lastPathComponent])
}

@Test func aCancelledDiscordEncodeDoesNotStartFFmpeg() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let input = root.appendingPathComponent("fixture.mp4")
    let output = root.appendingPathComponent("discord.mp4")
    try Data(repeating: 0, count: 2).write(to: input)
    let artifact = ReelArtifact(duration: 2, width: 640, height: 360, videoCodec: "avc1", audioTracks: 0, fileSize: 2)
    await #expect(throws: CancellationError.self) {
        _ = try await DiscordAttachment.prepare(source: input, artifact: artifact, destination: output, maxBytes: 1,
            ffmpeg: "/usr/bin/false", onFallback: { _ in Issue.record("Cancellation should bypass fallback.") },
            native: { _, _, _, _ in throw CancellationError() })
    }
    #expect(!FileManager.default.fileExists(atPath: output.path))
}

@Test func dailyReelRendersAfterMixedResolutionTransition() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let small = root.appendingPathComponent("synthetic-720p-red.mp4")
    let large = root.appendingPathComponent("synthetic-1080p-green.mp4")
    try await writeSolidVideo(to: small, width: 1280, height: 720, pixel: 0xFFFF0000)
    try await writeSolidVideo(to: large, width: 1920, height: 1080, pixel: 0xFF00FF00)
    let range = ScanRange(start: 0, end: 1.5)
    let framed = root.appendingPathComponent("synthetic-child-framed.mp4")
    let childOptions = DailyMontageRequest(day: "2026-12-04", timeZone: "UTC", dateBasis: .recorded,
                                           transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 30)
    _ = try await MontageExporter.render(inputs: [.init(source: large, range: range)], options: childOptions, destination: framed)
    let modes: [(MontageTransition, Bool)] = [(.cut, false), (.crossfade, false), (.slide, false), (.stinger, false), (.stinger, true)]
    for (transition, cameraCut) in modes {
        let inputs = [MontageInput(source: small, range: range),
                      MontageInput(source: framed, range: range, playerCard: .init(name: "Synthetic#0042", embarkID: "Synthetic#0042"),
                                   alternateAngle: true, sourceFramed: true, cameraCut: cameraCut,
                                   sourceGraphicsVersion: MontageExporter.arenaGraphicsVersion)]
        let output = root.appendingPathComponent("synthetic-\(transition.rawValue)-\(cameraCut).mp4")
        let options = DailyMontageRequest(day: "2026-12-04", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                          transition: transition, transitionSeconds: 0.5,
                                          title: transition == .cut ? nil : "Synthetic test title", maxSeconds: 45)
        let artifact = try await MontageExporter.render(inputs: inputs, options: options, destination: output)
        #expect(artifact.videoCodec == "avc1")
        #expect(artifact.height == 1080)
        #expect(artifact.audioTracks == 0)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: output))
        generator.maximumSize = CGSize(width: 64, height: 36)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let offset = options.title == nil ? 0 : DailyMontageRequest.openingSeconds
        let overlap = transition == .cut || cameraCut ? 0 : options.transitionSeconds
        #expect(abs(artifact.duration - offset - 3 + overlap) < 0.05)
        if cameraCut {
            let before = try await generator.image(at: CMTime(seconds: offset + 1.4, preferredTimescale: 600)).image
            let after = try await generator.image(at: CMTime(seconds: offset + 1.6, preferredTimescale: 600)).image
            #expect(try centerPixel(before)[0] > 160)
            #expect(try centerPixel(after)[1] > 160)
        }
        let first = try await generator.image(at: CMTime(seconds: offset + 0.5, preferredTimescale: 600)).image
        let second = try await generator.image(at: CMTime(seconds: offset + 2.1, preferredTimescale: 600)).image
        let red = try centerPixel(first)
        let green = try centerPixel(second)
        #expect(red[0] > 160 && red[1] < 80 && red[2] < 80, "\(transition): first clip should still be red")
        #expect(green[0] < 80 && green[1] > 160 && green[2] < 80, "\(transition): second clip should still be green")
        // The synthetic colors must also reach the four inside corners of the gameplay area.
        for point in [CGPoint(x: 5, y: 7), CGPoint(x: 46, y: 7), CGPoint(x: 5, y: 28), CGPoint(x: 46, y: 28)] {
            let firstCorner = try pixel(first, at: point)
            let secondCorner = try pixel(second, at: point)
            #expect(firstCorner[0] > 160 && firstCorner[1] < 80 && firstCorner[2] < 80)
            #expect(secondCorner[0] < 80 && secondCorner[1] > 160 && secondCorner[2] < 80)
        }
        if options.title != nil {
            let opening = try await generator.image(at: CMTime(value: 15, timescale: 30)).image
            let ending = try await generator.image(at: CMTime(seconds: artifact.duration - 0.3, preferredTimescale: 600)).image
            let teaser = try pixel(opening, at: CGPoint(x: 50, y: 16))
            #expect(try centerPixel(opening) != red)
            #expect(teaser[0] > 160 && teaser[1] < 80 && teaser[2] < 80)
            #expect(try centerPixel(ending)[1] > 160)
        }
    }
}

@Test func framedChildExportsCanBeReframedInReplayDesk() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("synthetic-green-gameplay.mp4")
    try await writeSolidVideo(to: source, width: 1280, height: 720, pixel: 0xFF00FF00)
    let range = ScanRange(start: 0, end: 1)
    let request = DailyMontageRequest(day: "2026-12-04", timeZone: "UTC", dateBasis: .recorded,
                                      transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 30)
    var inputs: [MontageInput] = []
    var viewports: Set<Int> = []
    for style in ReelFrameStyle.allCases {
        let child = root.appendingPathComponent(style.rawValue + ".mp4")
        _ = try await MontageExporter.render(inputs: [.init(source: source, range: range)], options: request,
                                             destination: child, frameStyle: style)
        let version = MontageExporter.graphicsVersion(for: style)
        viewports.insert(version)
        inputs.append(MontageInput(source: child, range: range, sourceFramed: true, sourceGraphicsVersion: version))
    }
    #expect(viewports.count == ReelFrameStyle.allCases.count)

    let combined = root.appendingPathComponent("parent-replay-desk.mp4")
    _ = try await MontageExporter.render(inputs: inputs, options: request, destination: combined, frameStyle: .replayDesk)
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: combined))
    generator.maximumSize = CGSize(width: 320, height: 180)
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    let viewport = MontageExporter.normalizedGameplayViewport(graphicsVersion: MontageExporter.graphicsVersion(for: .replayDesk))
    for index in inputs.indices {
        let image = try await generator.image(at: CMTime(seconds: Double(index) + 0.55, preferredTimescale: 60)).image
        for (x, y) in [(0.07, 0.07), (0.93, 0.07), (0.07, 0.93), (0.93, 0.93)] {
            let point = CGPoint(x: floor((viewport.minX + x * viewport.width) * Double(image.width)),
                                y: floor((viewport.minY + y * viewport.height) * Double(image.height)))
            let rgb = try pixel(image, at: point)
            #expect(rgb[1] > 150 && rgb[0] < 80 && rgb[2] < 80, "The input frame exterior must stay outside the parent gameplay view.")
        }
    }
}

@Test func brandedHardCutKeepsTheSourceAndRendersTheCornerGlyph() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("synthetic-blue.mp4")
    let output = root.appendingPathComponent("synthetic-watermark.mp4")
    try await writeSolidVideo(to: source, width: 1280, height: 720, pixel: 0xFF0000FF)
    let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let theme = ReelTheme(glyph: project.appendingPathComponent("WebUI/public/brand/glyph.png"))
    let artifact = try await ReelExporter.render(source: source, segments: [.init(start: 0, end: 1.5, cues: [])],
                                                 destination: output, theme: theme)
    #expect(artifact.width == 1280 && artifact.height == 720)
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: output))
    let frame = try await generator.image(at: CMTime(value: 1, timescale: 2)).image
    let blue = try centerPixel(frame)
    #expect(blue[0] < 40 && blue[1] < 40 && blue[2] > 160)
    var foundWhite = false
    for x in stride(from: 1222, to: 1242, by: 3) {
        for y in stride(from: 38, to: 57, by: 3) {
            let mark = try pixel(frame, at: CGPoint(x: x, y: y))
            if mark.prefix(3).allSatisfy({ $0 > 165 }) { foundWhite = true }
        }
    }
    #expect(foundWhite)
}

@Test func dailyReelRendersAcrossFractionalSpeedChangesAndTheNextClip() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("synthetic-high-speed-source.mp4")
    try await writeSolidVideo(to: source, width: 1280, height: 720, pixel: 0xFF0000FF)
    let streak = ReelStreak(eliminations: [0.18, 0.78, 1.50], fastForwards: [
        .init(start: 0.34213, end: 0.58700), .init(start: 0.91113, end: 1.16738)
    ])
    let request = DailyMontageRequest(day: "2026-12-07", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                      transition: .crossfade, transitionSeconds: 0.2, title: nil, maxSeconds: 30)
    let destination = root.appendingPathComponent("synthetic-paced-daily.mp4")
    let clips = [MontageInput(source: source, range: .init(start: 0.12000, end: 1.82), streak: streak),
                 MontageInput(source: source, range: .init(start: 0.1, end: 1.10))]
    let artifact = try await MontageExporter.render(inputs: clips, options: request, destination: destination)
    let expected = streak.elapsed(at: 1.82, from: 0.12) + 1 - request.transitionSeconds
    #expect(abs(artifact.duration - expected) <= 1.0 / 30)
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: destination))
    let last = try await generator.image(at: CMTime(seconds: 2.1, preferredTimescale: 600)).image
    #expect(try centerPixel(last)[2] > 160)
}

private func writeSolidVideo(to url: URL, width: Int, height: Int, pixel: UInt32, legacyBadge: Bool = false) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    try #require(writer.canAdd(input))
    writer.add(input)
    try #require(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    let pool = try #require(adaptor.pixelBufferPool)
    var buffer: CVPixelBuffer?
    try #require(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess)
    let frame = try #require(buffer)
    CVPixelBufferLockBaseAddress(frame, [])
    let stride = CVPixelBufferGetBytesPerRow(frame) / MemoryLayout<UInt32>.stride
    if let pixels = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt32.self) {
        pixels.initialize(repeating: pixel, count: stride * height)
        if legacyBadge {
            for y in 475..<533 {
                for x in 11..<71 { pixels[y * stride + x] = 0xFFBE303A }
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(frame, [])
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(15))
    for index in 0..<30 {
        while !input.isReadyForMoreMediaData {
            try #require(writer.status == .writing && clock.now < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(adaptor.append(frame, withPresentationTime: CMTime(value: Int64(index), timescale: 15)))
    }
    writer.endSession(atSourceTime: CMTime(value: 2, timescale: 1))
    input.markAsFinished()
    await writer.finishWriting()
    try #require(writer.status == .completed)
}

private func centerPixel(_ image: CGImage) throws -> [UInt8] {
    try pixel(image, at: CGPoint(x: image.width / 2, y: image.height / 2))
}

private func pixel(_ image: CGImage, at point: CGPoint) throws -> [UInt8] {
    var pixel = [UInt8](repeating: 0, count: 4)
    try pixel.withUnsafeMutableBytes { bytes in
        let context = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                             bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let sample = CGRect(origin: point, size: CGSize(width: 1, height: 1))
        context.draw(try #require(image.cropping(to: sample)), in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return pixel
}

@Test func persistenceMigrationAndDuplicateImportAreAtomic() async throws {
    let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let store = try LibraryStore(path: root.appendingPathComponent("library.sqlite").path)
    let r = recording(root); let inserted = try await store.insert(r); #expect(inserted)
    var same = recording(root, fingerprint: "abc"); same.sourcePath += ".duplicate"
    let duplicate = try await store.insert(same); #expect(!duplicate)
    let records = try await store.recordings(); let jobs = try await store.jobs(); #expect(records.count == 1); #expect(jobs.count == 1)
    let reopened = try LibraryStore(path: root.appendingPathComponent("library.sqlite").path)
    let persisted = try await reopened.recording(r.id); #expect(persisted?.id == r.id); #expect(persisted?.fingerprint == r.fingerprint); #expect(persisted?.fileSize == r.fileSize)
}
@Test func fileStabilitySurvivesReopenAndResetsOnChange() async throws {
    let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let path = root.appendingPathComponent("library.sqlite").path
    let store = try LibraryStore(path: path)
    let first = try await store.observe(path: "recording", size: 10, modified: 90, now: 100, stability: 10); #expect(!first)
    let reopened = try LibraryStore(path: path)
    let stable = try await reopened.observe(path: "recording", size: 10, modified: 90, now: 110, stability: 10); #expect(stable)
    let changed = try await reopened.observe(path: "recording", size: 11, modified: 111, now: 111, stability: 10); #expect(!changed)
    let tooSoon = try await reopened.observe(path: "recording", size: 11, modified: 111, now: 115, stability: 10); #expect(!tooSoon)
}
@Test func interruptedJobRecoversAndRetryPreservesHistory() async throws {
    let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let store = try LibraryStore(path: root.appendingPathComponent("library.sqlite").path)
    try await store.insert(recording(root))
    let first = try #require(await store.claimNext()); #expect(first.state == .running)
    try await store.recover()
    var recovered = try #require(await store.claimNext()); #expect(recovered.id == first.id)
    recovered.state = .failed; recovered.error = "fixture failure"; try await store.save(recovered)
    try await store.retry(recovered.id)
    let retried = try #require(await store.job(recovered.id)); #expect(retried.state == .queued); #expect(retried.retryCount == 1); #expect(retried.error == nil)
}
@Test func recursiveIngestionDeduplicatesAndDoesNotMoveSources() async throws {
    let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let input = root.appendingPathComponent("input"); try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
    let media = input.appendingPathComponent("synthetic.mp4"); try Data("synthetic bytes, not a real movie".utf8).write(to: media)
    try FileManager.default.copyItem(at: media, to: input.appendingPathComponent("duplicate.mov"))
    var config = ServerConfiguration(); config.watchedFolders = [WatchedFolder(id: "test", path: input.path)]; config.stabilitySeconds = 1
    let store = try LibraryStore(path: root.appendingPathComponent("library.sqlite").path); let ingestor = FolderIngestor(store: store, configuration: config)
    await ingestor.scan(now: Date().addingTimeInterval(2)); #expect(try await store.recordings().isEmpty)
    await ingestor.scan(now: Date().addingTimeInterval(4)); #expect(try await store.recordings().count == 1); #expect(FileManager.default.fileExists(atPath: media.path))
    #expect(await ingestor.errors.isEmpty)
}
@Test func sourceContainmentRejectsTraversalSiblingAndSymlink() throws {
    let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let input = root.appendingPathComponent("input"); try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
    let outside = root.appendingPathComponent("private.mp4"); try Data([1]).write(to: outside)
    let link = input.appendingPathComponent("escape.mp4"); try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
    #expect(!MediaPaths.contained(link.path, root: input.path)); #expect(!MediaPaths.contained(input.path + "-other/file.mp4", root: input.path)); #expect(!MediaPaths.contained(input.path + "/../private.mp4", root: input.path))
}
@Test func fingerprintUsesContentsAndDetectsChange() throws {
    let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("video"); try Data([1,2,3]).write(to: file); let a = try MediaPaths.fingerprint(file)
    try Data([1,2,4]).write(to: file); #expect(try MediaPaths.fingerprint(file) != a)
}
@Test func groupingScoresConfidenceAndClampsBoundaries() throws {
    var preferences = ClippingPreferences(); preferences.before = 8; preferences.after = 5
    let event = GameplayEvent(kind: "elimination", timestamp: 1, confidence: 0.9)
    let clips = try ClipBuilder.build(events: [event,event,GameplayEvent(kind: "elimination", timestamp: 4, confidence: 0.8),GameplayEvent(kind: "elimination", timestamp: 5, confidence: 0.1)], duration: 10, preferences: preferences)
    #expect(clips.count == 1); #expect(clips[0].start == 0); #expect(clips[0].end <= 10); #expect(clips[0].events.count == 2); #expect(abs(clips[0].score - 3.2) < 0.001)
    #expect(throws: (any Error).self) { try ClipBuilder.build(events: [], duration: .nan) }
    #expect(!ClipBuilder.canDeleteSource(retainedVirtualClips: 2, validatedIndependentReplacements: 1))
}
@Test func profilesRequireValidRegionsAndExplicitCalibration() throws {
    let invalid = HUDProfile(regions: [HUDRegion(id: "bad", x: 0.9, y: 0, width: 0.2, height: 1)])
    #expect(throws: (any Error).self) { try invalid.validate() }
    #expect(TheFinalsPlugin().profile.regions.isEmpty); #expect(!TheFinalsPlugin().profile.calibrated)
    var configuration = ServerConfiguration(); configuration.host = "0.0.0.0"
    #expect(throws: (any Error).self) { try configuration.validate() }
}

@Test func queuedCancellationAndPriorityOrdering() async throws {
    let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let store = try LibraryStore(path: root.appendingPathComponent("queue.sqlite").path)
    let a = recording(root); var b = recording(root, fingerprint: "second"); b.sourcePath += ".second"
    try await store.insert(a); try await store.insert(b)
    var jobs = try await store.jobs(); let bIndex = try #require(jobs.firstIndex { $0.recordingID == b.id }); jobs[bIndex].priority = 5; try await store.save(jobs[bIndex])
    let claimed = try #require(await store.claimNext()); #expect(claimed.recordingID == b.id)
    let aJob = try #require(jobs.first { $0.recordingID == a.id })
    let worker = JobWorker(store: store) { _ in }
    try await worker.cancel(aJob.id)
    let cancelled = try #require(await store.job(aJob.id)); #expect(cancelled.state == .cancelled)
    #expect(try await store.claimNext() == nil)
}

@Test func shutdownCancelsActiveWorkAndLeavesQueuedWorkUntouched() async throws {
    let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let store = try LibraryStore(path: root.appendingPathComponent("shutdown.sqlite").path)
    try await store.insert(recording(root))
    var second = recording(root, fingerprint: "second"); second.sourcePath += ".second"; try await store.insert(second)
    let signal = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let worker = JobWorker(store: store) { _ in signal.continuation.yield(()); try await Task.sleep(for: .seconds(30)) }
    let execution = Task { try await worker.tick() }
    var iterator = signal.stream.makeAsyncIterator(); _ = await iterator.next()
    await worker.shutdown(); try await execution.value
    try await worker.tick()
    let jobs = try await store.jobs()
    #expect(jobs.filter { $0.state == .cancelled }.count == 1)
    #expect(jobs.filter { $0.state == .queued }.count == 1)
    #expect(jobs.allSatisfy { $0.state != .running })
}

@Test func onlyNativeDecoderErrorsTriggerVideoRecovery() {
    let video = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.decodeFailed.rawValue)
    let wrapped = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.unknown.rawValue,
                          userInfo: [NSUnderlyingErrorKey: video])
    #expect(VideoProcessor.isDecodeFailure(video))
    #expect(VideoProcessor.isDecodeFailure(wrapped))
    #expect(!VideoProcessor.isDecodeFailure(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)))
    #expect(!VideoProcessor.isDecodeFailure(PlatformError.media("Cannot Decode")))
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/ffmpeg") && FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/ffprobe"), "Requires optional Homebrew FFmpeg tools"))
func mkvCompatibilityFallbackPreservesSyntheticSource() async throws {
    let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("SYNTHETIC-COMPATIBILITY-FIXTURE.mkv")
    let process = Process(); process.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
    process.arguments = ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "color=c=red:s=320x180:r=10:d=1", "-c:v", "libx264", "-threads", "1", source.path]
    let errors = Pipe(); process.standardError = errors; process.standardOutput = FileHandle.nullDevice
    try process.run(); let output = errors.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw PlatformError.media(String(decoding: output, as: UTF8.self)) }
    let fingerprint = try MediaPaths.fingerprint(source)
    let video = VideoProcessor(ffprobe: "/opt/homebrew/bin/ffprobe", ffmpeg: "/opt/homebrew/bin/ffmpeg")
    let metadata = try await video.metadata(url: source)
    #expect(metadata.width == 320 && metadata.height == 180)
    #expect(metadata.duration > 0 && metadata.duration < 2)
    #expect(!metadata.playbackCompatible)
    let thumbnail = root.appendingPathComponent("thumbnail.jpg")
    try await video.thumbnail(url: source, duration: metadata.duration, destination: thumbnail)
    let imageSource = try #require(CGImageSourceCreateWithURL(thumbnail as CFURL, nil))
    #expect(CGImageSourceCreateImageAtIndex(imageSource, 0, nil) != nil)
    let recovered = root.appendingPathComponent("recovered.mp4")
    try await video.recoverForEditing(source: source, destination: recovered, duration: metadata.duration)
    let recoveredMetadata = try await video.metadata(url: recovered)
    #expect(recoveredMetadata.codec == "avc1" && recoveredMetadata.playbackCompatible)
    #expect(abs(recoveredMetadata.duration - metadata.duration) <= 0.1)
    #expect(try MediaPaths.fingerprint(source) == fingerprint)
}

@Test func repeatedHUDCuesStayGroupedAndSpectatorCuesStayOutOfReels() throws {
    var tracker = TheFinalsHUDTracker()
    let center = TheFinalsHUDTracker.center
    let death = TheFinalsHUDTracker.death
    let footer = TheFinalsHUDTracker.spectator

    // Synthetic OCR strings exercise attribution and grouping without claiming a gameplay observation.
    tracker.observe(at: 0, readings: [center: HUDReading(text: "ELIMINATED RIVAL", confidence: 0.9)])
    tracker.observe(at: 0.4, readings: [center: HUDReading(text: "ELIMINATED RIVAL", confidence: 0.95)])
    tracker.observe(at: 0.8, readings: [:])
    tracker.observe(at: 1.2, readings: [center: HUDReading(text: "ELIMINATED RIVAL", confidence: 0.9)])
    tracker.observe(at: 3, readings: [
        center: HUDReading(text: "ELIMINATED OTHER", confidence: 0.9),
        death: HUDReading(text: "ELIMINATED BY", confidence: 0.9)
    ])
    tracker.observe(at: 3.4, readings: [
        center: HUDReading(text: "ELIMINATED OTHER", confidence: 0.9),
        footer: HUDReading(text: "RESPAWN AVAILABLE IN 23", confidence: 0.95)
    ])
    tracker.observe(at: 3.8, readings: [center: HUDReading(text: "ELIMINATED BY", confidence: 1)])
    tracker.observe(at: 5.5, readings: [center: HUDReading(text: "CASHOUT COMPLETE BONUS", confidence: 1)])
    tracker.observe(at: 5.9, readings: [center: HUDReading(text: "CASHOUTCOMPLETE BONUS", confidence: 1)])

    let cues = tracker.cues
    #expect(cues.filter { $0.kind == .elimination }.count == 2)
    let first = try #require(cues.first { $0.firstSeen == 0 })
    #expect(first.samples == 3)
    #expect(first.lastSeen == 1.2)
    #expect(first.perspective == .unknown)
    let spectator = try #require(cues.first { $0.firstSeen == 3 && $0.kind == .elimination })
    #expect(spectator.perspective == .spectator)
    #expect(spectator.deathOverlay)
    #expect(cues.filter(\.suitableForReel).map(\.kind) == [.elimination, .cashoutComplete])
}

@Test func roughOCRPromptsConfirmationWithoutBeingTreatedAsAnEvent() {
    #expect(TheFinalsHUDTracker.needsPreciseRead("EIIMINA TED 151N£5", regionID: TheFinalsHUDTracker.center))
    #expect(TheFinalsHUDTracker.needsPreciseRead("RE5PAWNA VAIIABIEIN25", regionID: TheFinalsHUDTracker.spectator))
    #expect(!TheFinalsHUDTracker.needsPreciseRead("SCOUTING TALENT + 20 FANS", regionID: TheFinalsHUDTracker.center))
    #expect(TheFinalsHUDTracker.centerKind("EIIMINA TED") == nil)
}

@Test func changedEliminationTargetsSplitAnUninterruptedBannerAfterTwoReadings() {
    // Synthetic transcriptions exercise stacked score-line noise and a rapid change of victim.
    let center = TheFinalsHUDTracker.center
    let player = TheFinalsHUDTracker.activePlayer
    let health = HUDReading(text: "150/150 FIXTURE", confidence: 0.95, lines: [
        .init(text: "150/150", x: 0.1, y: 0.2, confidence: 0.98),
        .init(text: "FIXTURE", x: 0.1, y: 0.55, confidence: 0.98),
    ])
    var tracker = TheFinalsHUDTracker()
    func read(_ text: String, at time: Double) {
        tracker.observe(at: time, readings: [player: health, center: HUDReading(text: text, confidence: 0.95, lines: [
            .init(text: text, x: 0.2, y: 0.4, confidence: 0.95),
        ])])
    }
    read("ELIMINATED RIVERFOX", at: 1.00)
    read("ELIMINATED RIVERFO", at: 1.20)
    read("ELIMINATED RIVERFOX", at: 1.30)
    read("ELIMINATED ELIMINATION", at: 1.40)
    read("ELIMINATED ONEOFFGLITCH", at: 1.50)
    read("ELIMINATED RIVERFOX", at: 1.60)
    read("ELIMINATED [TEAM] COPPERBIRD", at: 1.72)
    read("ELIMINATED [TEAM] COPPERBIRD", at: 1.90)
    read("ELIMINATED QERBIRD", at: 2.00)
    read("ELIMINATED QERBIRD", at: 2.15)
    let kills = tracker.cues.filter { $0.kind == .elimination && $0.suitableForReel }
    #expect(kills.map(\.firstSeen) == [1.00, 1.72])
    #expect(kills.map(\.eliminationTarget) == ["RIVERFOX", "COPPERBIRD"])
    #expect(kills.map(\.life) == [0, 0])
}

@Test func objectiveCuesUseConfirmedCashChangesAndFavorTeamWipes() throws {
    var tracker = TheFinalsHUDTracker()
    let center = TheFinalsHUDTracker.center
    let scoreboard = TheFinalsHUDTracker.scoreboard
    func reading(_ text: String) -> HUDReading { HUDReading(text: text, confidence: 0.95) }
    tracker.observe(at: 0, readings: [scoreboard: reading("28341"), center: reading("HOLD TO STEAL")])
    tracker.observe(at: 0.8, readings: [scoreboard: reading("28341")])
    tracker.observe(at: 1.6, readings: [scoreboard: reading("28841")])
    tracker.observe(at: 2.4, readings: [scoreboard: reading("28841")])
    tracker.observe(at: 3.2, readings: [scoreboard: reading("46841"), center: reading("CASHOUT COMPLETE BONUS"),
                                      TheFinalsHUDTracker.death: reading("ELIMINATED BY")])
    tracker.observe(at: 3.6, readings: [center: reading("CASHOUT COMPLETE BONUS")])
    tracker.observe(at: 4, readings: [scoreboard: reading("46841")])
    let cashout = try #require(tracker.cues.first { $0.kind == .cashoutComplete })
    #expect(tracker.cues.map(\.kind).sorted(by: { $0.rawValue < $1.rawValue }) == [.cashoutComplete, .death])
    #expect(cashout.cashGain == 18000)
    #expect(cashout.deathOverlay)
    #expect(cashout.player == nil)
    #expect(cashout.suitableForReel)
    #expect(TheFinalsHUDTracker.centerKind("CASHOUT STOLEN") == .cashoutSteal)
    #expect(TheFinalsHUDTracker.centerKind("STOPPED A STEAL") == .stealStopped)
    #expect(TheFinalsHUDTracker.centerKind("HOLD TO STEAL") == nil)
    let wipe = GameplayEvent(kind: "teamWipe", timestamp: 0, confidence: 1)
    let triples = (0..<3).map { GameplayEvent(kind: "elimination", timestamp: Double($0), confidence: 1) }
    var preferences = ClippingPreferences()
    preferences.weights = HighlightScoring.finalsWeights
    #expect(HighlightScoring.score([wipe], preferences: preferences) > HighlightScoring.score(triples, preferences: preferences))
}

@Test func attributedSpectatorCueRequiresRepeatedName() throws {
    var tracker = TheFinalsHUDTracker()
    let center = TheFinalsHUDTracker.center
    let name = TheFinalsHUDTracker.spectatedPlayer
    let footer = TheFinalsHUDTracker.spectator
    let death = TheFinalsHUDTracker.death
    let who = HUDReading(text: "SAMPLE_HANDLE", confidence: 0.95,
                         lines: [HUDTextLine(text: "SAMPLE_HANDLE", x: 0.38, y: 0.48, confidence: 0.95)])
    let readings = [
        center: HUDReading(text: "ELIMINATED RIVAL", confidence: 0.95), name: who,
        footer: HUDReading(text: "RESPAWN AVAILABLE IN 10", confidence: 0.99),
        death: HUDReading(text: "ELIMINATED BY", confidence: 0.95),
    ]
    tracker.observe(at: 0, readings: readings)
    #expect(tracker.cues.first { $0.kind == .elimination }?.player == nil)
    tracker.observe(at: 0.4, readings: readings)
    let cue = try #require(tracker.cues.first { $0.kind == .elimination })
    #expect(cue.perspective == .spectator)
    #expect(cue.player == "SAMPLE_HANDLE")
    #expect(cue.suitableForReel)
    #expect(tracker.cues.first { $0.kind == .death }?.suitableForReel == false)
}

@Test func reviveInteractionMarkerCannotTriggerAnAutomaticClip() throws {
    var tracker = TheFinalsHUDTracker()
    let center = TheFinalsHUDTracker.center
    // Synthetic transcriptions cover the marker observed in the 15-minute match and the score banner shape.
    let prompt = [center: HUDReading(text: "REVIVE", confidence: 1)]
    tracker.observe(at: 0, readings: prompt)
    tracker.observe(at: 0.4, readings: prompt)
    let reward = [center: HUDReading(text: "REVIVE TEAMMATE REVIVE 200 + 200", confidence: 0.95)]
    tracker.observe(at: 3, readings: reward)
    tracker.observe(at: 3.4, readings: reward)

    let excluded = try #require(tracker.cues.first)
    #expect(excluded.kind == .revivePrompt)
    #expect(!excluded.suitableForReel)
    #expect(tracker.cues.filter(\.suitableForReel).map(\.kind) == [.revive])
}

@Test func automaticReelQueueAndReportPreserveTheImportedRecording() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appendingPathComponent("reels.sqlite").path
    let store = try LibraryStore(path: database)
    var imported = recording(root)
    try await store.insert(imported)
    let importJob = try #require(await store.claimNext())
    #expect(importJob.type == .mediaImport)
    imported.metadata = MediaMetadata(duration: 30, width: 1920, height: 1080, frameRate: 60, codec: "avc1")
    imported.state = .ready
    try await store.finishImport(imported, jobID: importJob.id, automaticHighlights: true)
    let first = try await store.enqueueReel(recordingID: imported.id, range: nil)
    let duplicate = try await store.enqueueReel(recordingID: imported.id, range: nil)
    #expect(first.id == duplicate.id)
    #expect(first.highlightSelection == HighlightSelection())

    try await store.cancelQueuedJob(first.id)
    #expect(try await store.recording(imported.id)?.state == .ready)
    try await store.retry(first.id)
    let running = try #require(await store.claimNext())
    #expect(running.id == first.id)
    try await store.setReelProgress(running.id, phase: .scanning, fraction: 0.5)
    #expect(try await store.job(running.id)?.progress == 0.4)
    #expect(try await store.job(running.id)?.reelProgress?.fraction == 0.5)
    let report = ReelReport(
        jobID: running.id, recordingID: imported.id, sourceFingerprint: imported.fingerprint,
        detector: "synthetic-test", detectorVersion: 1, range: ScanRange(start: 0, end: 30),
        decodedFrames: 100, sampledFrames: 15, scanSeconds: 1, cues: [], segments: [], artifact: nil, editorVersion: nil
    )
    try await store.completeReel(report)
    let reopened = try LibraryStore(path: database)
    #expect(try await reopened.job(importJob.id)?.state == .completed)
    #expect(try await reopened.job(running.id)?.state == .completed)
    #expect(try await reopened.job(running.id)?.reelOutcome == .noEligibleCues)
    #expect(try await reopened.job(running.id)?.highlightCounts == nil)
    #expect(try await reopened.reel(running.id)?.sourceFingerprint == imported.fingerprint)
    #expect(try await reopened.recording(imported.id)?.state == .ready)
    let updated = try await reopened.setRecordingTitle(imported.id, title: " Last-second    steal ")
    #expect(updated.title == "Last-second steal")
    #expect(updated.displayTitle == "Last-second steal")
    #expect(updated.filename == imported.filename && updated.sourcePath == imported.sourcePath)
    let legacyEdit = try await reopened.enqueueReel(recordingID: imported.id, range: nil)
    #expect(legacyEdit.id != running.id)
    #expect(legacyEdit.analysisSourceID == running.id)
    _ = try await reopened.claimNext()
    try await reopened.completeReel(ReelReport(
        jobID: legacyEdit.id, recordingID: imported.id, sourceFingerprint: imported.fingerprint,
        detector: report.detector, detectorVersion: report.detectorVersion, range: report.range,
        decodedFrames: report.decodedFrames, sampledFrames: report.sampledFrames, scanSeconds: report.scanSeconds,
        cues: [], segments: [], artifact: nil
    ))
    let cached = try await reopened.enqueueReel(recordingID: imported.id, range: nil)
    #expect(cached.id == legacyEdit.id)
    #expect(cached.state == .completed)
    await #expect(throws: PlatformError.self) {
        try await reopened.updateHighlightSelection(.init(minimumEvents: 0, events: [.death]))
    }
    let newSelection = HighlightSelection(minimumEvents: 3, windowSeconds: 12, events: [.elimination, .assist])
    #expect(try await reopened.updateHighlightSelection(newSelection) == newSelection)
    let edit = try await reopened.enqueueReel(recordingID: imported.id, range: nil)
    #expect(edit.id != running.id)
    #expect(edit.analysisSourceID == legacyEdit.id)
    #expect(edit.highlightSelection == newSelection)
    let sameEdit = try await reopened.enqueueReel(recordingID: imported.id, range: nil, analysisSourceID: legacyEdit.id)
    #expect(sameEdit.id == edit.id)
    await #expect(throws: PlatformError.self) {
        try await reopened.enqueueReel(recordingID: imported.id, range: nil, analysisSourceID: UUID())
    }
    _ = try await reopened.claimNext()
    try await reopened.completeReel(ReelReport(
        jobID: edit.id, recordingID: imported.id, sourceFingerprint: imported.fingerprint,
        detector: report.detector, detectorVersion: report.detectorVersion, range: report.range,
        decodedFrames: report.decodedFrames, sampledFrames: report.sampledFrames, scanSeconds: report.scanSeconds,
        cues: [], segments: [], artifact: nil
    ))
    let persisted = try LibraryStore(path: database)
    #expect(try await persisted.highlightSelection() == newSelection)
    #expect(try await persisted.enqueueReel(recordingID: imported.id, range: nil).id == edit.id)
    // Enabling optional ranked review reopens an empty offline result without running OCR again.
    try await persisted.saveFinalsContextSettings(.init(automatic: true))
    let withRank = try await persisted.enqueueReel(recordingID: imported.id, range: nil)
    #expect(withRank.id != edit.id && withRank.analysisSourceID == edit.id)
    try await persisted.cancelQueuedJob(withRank.id)
    try await persisted.removeReel(edit.id)
    #expect(try await persisted.visibleReel(edit.id) == nil)
    #expect(try await persisted.reel(edit.id)?.sourceFingerprint == imported.fingerprint)
    let rebuilt = try await persisted.enqueueReel(recordingID: imported.id, range: nil)
    #expect(rebuilt.id != edit.id)
    #expect(rebuilt.analysisSourceID == edit.id)
    #expect(try await persisted.recording(imported.id)?.state == .ready)
}

@Test func exportedReelCountsAreDurableAndBackfilledFromRetainedCues() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appendingPathComponent("reels.sqlite").path
    let store = try LibraryStore(path: database)
    var imported = recording(root)
    try await store.insert(imported)
    let importJob = try #require(await store.claimNext())
    imported.metadata = MediaMetadata(duration: 30, width: 1920, height: 1080, frameRate: 60, codec: "avc1")
    imported.state = .ready
    try await store.finishImport(imported, jobID: importJob.id, automaticHighlights: true)
    let job = try #require(await store.claimNext())
    func cue(_ kind: HUDCueKind, at time: Double) -> HUDCue {
        var cue = HUDCue(kind: kind, timestamp: time, evidence: "Synthetic cue fixture", ocrConfidence: 1,
                         perspective: .firstPerson, player: "Fixture")
        cue.samples = 2
        return cue
    }
    let elimination = cue(.elimination, at: 4)
    let wipe = cue(.teamWipe, at: 5)
    let steal = cue(.cashoutSteal, at: 6)
    let stop = cue(.stealStopped, at: 7)
    let assist = cue(.assist, at: 8)
    let death = cue(.death, at: 9)
    let outside = cue(.elimination, at: 12)
    let trimmed = cue(.elimination, at: 10)
    let cues = [elimination, wipe, steal, stop, assist, death, outside, trimmed]
    let report = ReelReport(
        jobID: job.id, recordingID: imported.id, sourceFingerprint: imported.fingerprint,
        detector: "synthetic-test", detectorVersion: 1, range: ScanRange(start: 0, end: 30),
        decodedFrames: 0, sampledFrames: 0, scanSeconds: 0, cues: cues,
        segments: [ReelSegment(start: 4, end: 8, cues: [elimination.id, wipe.id, steal.id, stop.id]),
                   ReelSegment(start: 7, end: 10, cues: [stop.id, assist.id, death.id, trimmed.id])],
        artifact: ReelArtifact(duration: 7, width: 1920, height: 1080, videoCodec: "avc1", audioTracks: 1, fileSize: 1)
    )
    try await store.completeReel(report)
    var legacyJob = try #require(await store.job(job.id))
    let queue = try await store.clipReviewQueue()
    #expect(queue.map(\.playback) == [ScanRange(start: 0, end: 4), ScanRange(start: 4, end: 7)])
    _ = try await store.saveClipReview(jobID: job.id, index: 1, rating: 1, comment: "Cut too early")
    _ = try await store.saveClipReview(jobID: job.id, index: 1, rating: 5, comment: "Good recovery")
    let restoredReviews = try await LibraryStore(path: database).clipReviewQueue()
    #expect(restoredReviews.compactMap(\.review).count == 1)
    #expect(restoredReviews[1].review?.comment == "Good recovery")
    #expect(try await store.clipPreferences().adjustment(for: [.support]) > 0)
    await #expect(throws: PlatformError.self) { _ = try await store.saveClipReview(jobID: job.id, index: 1, rating: 6, comment: "") }
    await #expect(throws: PlatformError.self) { _ = try await store.saveClipReview(jobID: job.id, index: 8, rating: 2, comment: "") }
    let counts = try #require(legacyJob.highlightCounts)
    #expect(counts.eliminations == 1)
    #expect(counts.teamWipes == 1)
    #expect(counts.objectives == 2)
    #expect(counts.assists == 1)
    #expect(try await store.recording(imported.id)?.detectedGameMode == "Cashout")
    let recordingSummary = try #require(await store.recording(imported.id))
    #expect(recordingSummary.detectedEliminations == 3)
    #expect(recordingSummary.displayTitle.hasSuffix("3 detected kills"))
    _ = try await store.linkMatch(MatchSnapshot(embarkID: "Synthetic#1000", mode: "Quick Cash"), to: imported.id)
    #expect(try await store.recording(imported.id)?.gameMode == "Quick Cash")
    try await store.unlinkMatch(from: imported.id)
    #expect(try await store.recording(imported.id)?.gameMode == "Cashout")

    legacyJob.highlightCounts = nil
    try await store.save(legacyJob)
    let reopened = try LibraryStore(path: database)
    try await reopened.backfillReelCounts()
    try await reopened.backfillReelCounts()
    #expect(try await reopened.job(job.id)?.highlightCounts == counts)
    let titled = try #require(await reopened.reel(job.id)?.identity)
    #expect(titled.headline == "Cashout Stolen")
    #expect(titled.mode == "Cashout")
    #expect(!titled.title.contains(imported.title))
    #expect(try await reopened.job(job.id)?.reelTitle == titled.title)
}

@Test func rankedSnapshotsPersistAndOnlyCaptionTheNamedPerspective() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appendingPathComponent("ranked.sqlite").path
    let store = try LibraryStore(path: database)
    var imported = recording(root)
    try await store.insert(imported)
    let importJob = try #require(await store.claimNext())
    imported.state = .ready
    try await store.finishImport(imported, jobID: importJob.id, automaticHighlights: false)
    let snapshot = RankedPlayerSnapshot(hudName: " FixtureOne ", embarkID: "FixtureOne#1234", score: 12345, league: "Fixture league")
    _ = try await store.updateRankedPlayer(imported.id, snapshot: snapshot)
    let reopened = try LibraryStore(path: database)
    let profiles = try #require(await reopened.recording(imported.id)?.rankedPlayers)
    let matching = HUDCue(kind: .elimination, timestamp: 10, evidence: "Synthetic cue fixture", ocrConfidence: 1,
                          perspective: .spectator, player: "fixtureone")
    let other = HUDCue(kind: .elimination, timestamp: 11, evidence: "Synthetic cue fixture", ocrConfidence: 1,
                       perspective: .firstPerson, player: "FixtureOneX")
    let unknown = HUDCue(kind: .elimination, timestamp: 12, evidence: "Synthetic cue fixture", ocrConfidence: 1,
                         perspective: .unknown, player: "FixtureOne")
    #expect(ReelCaption(cue: matching).withRankedPlayer(from: profiles).rankedPlayer?.score == snapshot.score)
    #expect(profiles.first?.capturedAt != nil)
    #expect(ReelCaption(cue: other).withRankedPlayer(from: profiles).rankedPlayer == nil)
    #expect(ReelCaption(cue: unknown).withRankedPlayer(from: profiles).rankedPlayer == nil)
    let updated = try await reopened.updateRankedPlayer(imported.id, snapshot: nil, removingName: "FIXTUREONE")
    #expect(updated.rankedPlayers == nil)
}

@Test func montageDayUsesLocalCalendarAcrossDaylightSaving() throws {
    let overnight = DailyMontageRequest.automatic(day: "2026-12-30", throughDay: "2026-12-31",
        timeZone: "Pacific/Auckland", cadence: .daily, fromTime: "20:00", throughTime: "04:00", length: 150)
    #expect(overnight.refreshingEdit() == overnight)
    let input = DailyMontageRequest(day: "2026-09-27", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                    transition: .cut, transitionSeconds: 0.5, title: "  Game  day  ", maxSeconds: 45)
    let (request, window) = try input.validated()
    #expect(window.duration == 23 * 3_600)
    #expect(request.title == "Game day")
    #expect(request.transitionSeconds == 0)
    let invalid = DailyMontageRequest(day: "2026-02-30", timeZone: input.timeZone, dateBasis: .recorded,
                                      transition: .crossfade, transitionSeconds: 0.5, title: nil, maxSeconds: 45)
    #expect(throws: PlatformError.self) { try invalid.validated() }
    let range = DailyMontageRequest(day: "2026-09-26", timeZone: input.timeZone, dateBasis: .recorded,
                                    transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 45,
                                    throughDay: "2026-09-27")
    #expect(try range.validated().window.duration == 47 * 3_600)
    let reversed = DailyMontageRequest(day: "2026-09-27", timeZone: input.timeZone, dateBasis: .recorded,
                                       transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 45,
                                       throughDay: "2026-09-26")
    #expect(throws: PlatformError.self) { try reversed.validated() }
}

@Test func playIntroCountsOnlyRetainedEventsAndAvoidsDoubleCredit() throws {
    func fixture(_ kind: HUDCueKind, at time: Double, player: String = "Synthetic", cash: Int? = nil) -> HUDCue {
        var cue = HUDCue(kind: kind, timestamp: time, evidence: "Synthetic fixture", ocrConfidence: 1,
                         perspective: .spectator, player: player, cashGain: cash)
        cue.samples = 2
        return cue
    }
    let first = fixture(.elimination, at: 8)
    let second = fixture(.elimination, at: 10)
    var steal = fixture(.cashoutSteal, at: 12, cash: 10_000)
    steal.cashGainObservedAt = 13
    steal.roundSecondsRemaining = 4
    var payout = fixture(.cashoutComplete, at: 13, cash: 10_000)
    payout.cashGainObservedAt = 13
    let outside = fixture(.elimination, at: 15, player: "Another fixture")
    let caption = try #require(HighlightScoring.caption(for: [first, first, second, steal, payout, outside], from: 5, to: 15))
    #expect(caption.player == "Synthetic")
    #expect(caption.perspective == .spectator)
    #expect(caption.play?.firstAction == 8)
    #expect(caption.play?.eliminations == 2)
    #expect(caption.play?.teamCashGain == 10_000)
    #expect(caption.play?.roundSecondsRemaining == 4)

    let mixed = try #require(HighlightScoring.caption(for: [first, second, outside], from: 5, to: 16))
    #expect(mixed.player == nil)
    #expect(mixed.play?.eliminations == 3)
    #expect(mixed.play?.roundSecondsRemaining == nil)
}

@Test func roundClockRequiresNearbyConsistentCountdownReadings() {
    #expect(TheFinalsHUDTracker.roundClockSeconds("14:38") == 878)
    #expect(TheFinalsHUDTracker.roundClockSeconds("0:00") == 0)
    #expect(TheFinalsHUDTracker.roundClockSeconds("0:64") == nil)
    #expect(TheFinalsHUDTracker.roundClockSeconds("RESPAWN 0:04") == nil)
    #expect(TheFinalsHUDTracker.confirmedRoundClock(before: (9.24, 5), at: (10, 4), after: (10.76, 3)) == 4)
    #expect(TheFinalsHUDTracker.confirmedRoundClock(before: (9.24, 5), at: (10, 4), after: (10.76, 8)) == nil)
    #expect(TheFinalsHUDTracker.confirmedRoundClock(before: nil, at: (10, 4), after: nil) == nil)
}

@Test func dailyMontageBalancesRecordingsAndPersistsItsQueuedInputs() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appendingPathComponent("montages.sqlite").path
    let store = try LibraryStore(path: database)
    let firstTime = ISO8601DateFormatter().date(from: "2026-12-03T11:00:00Z")!
    let secondTime = ISO8601DateFormatter().date(from: "2026-12-04T10:59:59Z")!
    let nextDay = ISO8601DateFormatter().date(from: "2026-12-04T11:00:00Z")!
    for (index, date) in [firstTime, secondTime, nextDay].enumerated() {
        var item = recording(root, fingerprint: "montage-fixture-\(index)")
        item.sourcePath += ".\(index)"
        try await store.insert(item)
        let job = try #require(await store.claimNext())
        item.recordedAt = date
        item.importedAt = firstTime
        item.state = .ready
        item.metadata = MediaMetadata(duration: 120, width: 1920, height: 1080, frameRate: 60, codec: "avc1")
        try await store.finishImport(item, jobID: job.id, automaticHighlights: false)
        _ = try await store.enqueueReel(recordingID: item.id, range: nil)
        let reel = try #require(await store.claimNext())
        let cues = [26.0, 29, 55, 58].map { time in
            var event = HUDCue(kind: .elimination, timestamp: time, evidence: "Synthetic edit fixture", ocrConfidence: 0.95)
            event.samples = 3
            return event
        }
        let report = ReelReport(
            jobID: reel.id, recordingID: item.id, sourceFingerprint: item.fingerprint, detector: "fixture", detectorVersion: 1,
            range: ScanRange(start: 0, end: 120), decodedFrames: 0, sampledFrames: 0, scanSeconds: 0, cues: cues,
            segments: [ReelSegment(start: 10, end: 35, cues: cues.prefix(2).map(\.id)),
                       ReelSegment(start: 50, end: 65, cues: cues.suffix(2).map(\.id))], artifact: nil
        )
        try await store.completeReel(report)
    }

    let input = DailyMontageRequest(day: "2026-12-04", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                    transition: .crossfade, transitionSeconds: 0.5, title: nil, maxSeconds: 35)
    let (request, window) = try input.validated()
    let sources = try await store.montageSources(in: window, dateBasis: .recorded)
    #expect(sources.count == 2)
    #expect(try await store.montageSources(in: window, dateBasis: .imported).count == 3)
    let plan = DailyMontagePlanner.plan(request: request, sources: sources)
    #expect(plan.clips.map(\.sourceFingerprint) == ["montage-fixture-0", "montage-fixture-1"])
    #expect(plan.clips.reduce(0) { $0 + $1.duration } == 35)
    let job = try await store.enqueueMontage(plan)
    #expect(job.recordingID == nil)
    #expect(try await store.enqueueMontage(plan).id == job.id)
    let scheduled = try await store.scheduleDiscordMontage(plan, day: request.day, webhookID: "fixture", now: firstTime)
    #expect(scheduled.reelID == job.id)
    let rebuilt = try await store.enqueueMontage(plan, rebuilding: true)
    #expect(rebuilt.id != job.id)
    #expect(try await store.enqueueMontage(plan, rebuilding: true).id == rebuilt.id)
    #expect(try await store.discordDeliveries(for: rebuilt.id).isEmpty)
    let reopened = try LibraryStore(path: database)
    #expect(try await reopened.montagePlan(job.id) == plan)
    let claimed = try #require(await reopened.claimNext())
    #expect(claimed.type == .dailyMontage)
    var clips = plan.clips
    var rank = RankedPlayerSnapshot(hudName: "Fixture", embarkID: "Fixture#0001", score: 20_000, source: .finalsID)
    rank.capturedAt = firstTime.addingTimeInterval(0.375)
    clips[0].playerCard = MontagePlayerCard(name: "Fixture", rank: rank)
    let enriched = DailyMontagePlan(request: request, clips: clips, contextPrepared: true)
    let prepared = try await reopened.prepareMontagePlan(enriched, jobID: job.id)
    let artifact = ReelArtifact(duration: 34.5, width: 1920, height: 1080, videoCodec: "avc1", audioTracks: 1, fileSize: 4)
    try await reopened.completeMontage(MontageReport(jobID: job.id, plan: prepared, artifact: artifact))
    #expect(try await reopened.job(job.id)?.state == .completed)
    #expect(try await reopened.montage(job.id)?.artifact == artifact)
    #expect(try await reopened.montage(job.id)?.plan.clips[0].playerCard?.rank?.score == 20_000)
}

@Test func coachingUsesCorroboratedDeathLeadInsAndExplicitlyExcludesOtherSpectatorCombat() throws {
    func cue(_ kind: HUDCueKind, _ time: Double, _ samples: Int, _ perspective: HUDPerspective) -> HUDCue {
        var cue = HUDCue(kind: kind, timestamp: time, evidence: "synthetic fixture", ocrConfidence: 0.9, perspective: perspective)
        cue.samples = samples
        return cue
    }
    let cues = [cue(.death, 20, 1, .spectator), cue(.death, 23, 5, .spectator), cue(.death, 25, 9, .spectator),
        cue(.elimination, 100, 3, .firstPerson), cue(.elimination, 150, 3, .spectator), cue(.death, 180, 1, .unknown)]
    #expect(CoachingCandidate.deathAnchors(cues) == [20])
    let candidates = CoachingCandidate.select(cues: cues, duration: 240)
    let death = try #require(candidates.first { $0.kind == .death })
    #expect(death.time == 20 && death.frameTimes.allSatisfy { $0 < 20 })
    #expect(death.evidence.contains { $0.contains("spectator") })
    #expect(candidates.contains { $0.kind == .positive && $0.time == 100 })
    #expect(!candidates.contains { $0.kind == .positive && $0.time == 150 })
    #expect(candidates.count <= 8)
}

@Test func coachingReviewsAndOneTimeExternalApprovalPersistWithoutAutomaticUsageRetry() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appendingPathComponent("coach.sqlite").path
    let store = try LibraryStore(path: database)
    var source = recording(root)
    try await store.insert(source)
    let imported = try #require(await store.claimNext())
    source.state = .ready
    source.metadata = MediaMetadata(duration: 90, width: 1280, height: 720, frameRate: 30, codec: "avc1")
    try await store.finishImport(source, jobID: imported.id, automaticHighlights: false)
    await #expect(throws: PlatformError.self) { _ = try await store.enqueueCoaching(recordingID: source.id) }
    let scanJob = try await store.enqueueReel(recordingID: source.id, range: nil)
    _ = try #require(await store.claimNext())
    let analysis = ReelReport(jobID: scanJob.id, recordingID: source.id, sourceFingerprint: source.fingerprint,
        detector: "synthetic-test", detectorVersion: 1, range: .init(start: 0, end: 90), decodedFrames: 40,
        sampledFrames: 10, scanSeconds: 1, cues: [], segments: [], artifact: nil)
    try await store.completeReel(analysis)
    let job = try await store.enqueueCoaching(recordingID: source.id)
    #expect(try await store.enqueueCoaching(recordingID: source.id).id == job.id)
    _ = try #require(await store.claimNext())
    let review = CoachingReview(jobID: job.id, recording: source, analysis: analysis, chapters: [],
        summary: "Synthetic review", strengths: [], priorities: [], practice: [], previousReviews: 0)
    try await store.completeCoaching(review)
    let range = ScanRange(start: 6, end: 18)
    let sampleJob = try await store.enqueueCoachingSample(recordingID: source.id, range: range, frameTimes: [7, 10, 12])
    _ = try #require(await store.claimNext())
    let sampleReview = CoachingReview(jobID: sampleJob.id, recording: source, analysis: analysis, chapters: [],
        summary: "Synthetic clip review", strengths: [], priorities: [], practice: [], previousReviews: 0, sampleRange: range)
    let sample = CoachingVisualSample(recordingID: source.id, sourceFingerprint: source.fingerprint, range: range,
        instructions: "Synthetic comparison instructions", prompt: "Synthetic comparison prompt",
        frames: [7.0, 10.0, 12.0].map { CoachingSampleFrame(time: $0, jpeg: Data([1, 2, 3])) })
    try await store.completeCoaching(sampleReview, sample: sample)
    let visual = try await store.estimateExternalCoaching(reviewIDs: [sampleJob.id], model: "fixture-model", cliAvailable: true, visual: true)
    #expect(visual.visualFrameCount == 3 && visual.sampleRange == range)
    #expect(visual.estimatedInputTokens >= CoachingExternalPlan.initialCLIOverhead + 3 * 612)
    try await store.declineExternalCoaching(visual.quoteID)
    let quote = try await store.estimateExternalCoaching(reviewIDs: [job.id], model: nil, cliAvailable: false)
    #expect(quote.estimatedInputTokens > 0 && quote.usagePercent == nil && !quote.cliAvailable)
    #expect(try await store.jobs().filter { $0.type == .coachingExternal }.isEmpty)
    try await store.declineExternalCoaching(quote.quoteID)
    await #expect(throws: PlatformError.self) { _ = try await store.approveExternalCoaching(quote.quoteID) }
    let approved = try await store.estimateExternalCoaching(reviewIDs: [job.id], model: "available-model-fixture", cliAvailable: true)
    let external = try await store.approveExternalCoaching(approved.quoteID)
    #expect(try await store.approveExternalCoaching(approved.quoteID).id == external.id)
    _ = try #require(await store.claimNext())
    let restarted = try LibraryStore(path: database)
    try await restarted.recover()
    #expect(try await restarted.job(external.id)?.state == .failed)
    await #expect(throws: PlatformError.self) { try await restarted.retry(external.id) }
    #expect(try await restarted.coachingReviews().contains { $0.jobID == job.id })
}

@Test func directCoachingQuoteRetainsNotesAndQueuesVideoOnlyAfterApprovalAndReview() async throws {
    let root = try temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try LibraryStore(path: root.appendingPathComponent("coach.sqlite").path)
    var source = recording(root)
    source.player = "fixture#1234"
    try await store.insert(source)
    let imported = try #require(await store.claimNext())
    source.state = .ready
    source.metadata = MediaMetadata(duration: 90, width: 1280, height: 720, frameRate: 30, codec: "avc1")
    try await store.finishImport(source, jobID: imported.id, automaticHighlights: false)
    let scan = try await store.enqueueReel(recordingID: source.id, range: nil)
    _ = try #require(await store.claimNext())
    var elimination = HUDCue(kind: .elimination, timestamp: 30, evidence: "synthetic fixture", ocrConfidence: 0.95,
                             perspective: .firstPerson, player: "fixture")
    elimination.samples = 3
    let analysis = ReelReport(jobID: scan.id, recordingID: source.id, sourceFingerprint: source.fingerprint,
        detector: "synthetic-test", detectorVersion: 1, range: .init(start: 0, end: 90), decodedFrames: 40,
        sampledFrames: 10, scanSeconds: 1, cues: [elimination], segments: [], artifact: nil)
    try await store.completeReel(analysis)
    _ = try await store.saveCoachingNote(recordingID: source.id, text: "Practice disengaging after fights.")
    let quote = try await store.estimateRecordingCoaching(recordingID: source.id, model: "fixture-model",
        renderVideo: true, roster: [], cliAvailable: true)
    #expect(quote.recordingID == source.id && quote.notesIncluded == 1 && quote.renderVideo == true)
    #expect(quote.visualFrameCount == nil && quote.reviewIDs.isEmpty)
    #expect(try await store.claimNext() == nil)
    let job = try await store.approveExternalCoaching(quote.quoteID)
    #expect(try await store.approveExternalCoaching(quote.quoteID).id == job.id)
    #expect(try await store.claimNext()?.id == job.id)
    let plan = try #require(await store.externalCoachingPlan(job.id))
    let evidence = try #require(plan.directEvidence)
    #expect(plan.prompt.contains("Practice disengaging after fights."))
    let fixture = #"{"summary":"Synthetic review","strengths":[],"priorities":["Check cover"],"practice":[],"chapters":[{"index":0,"observation":"No corroborated event.","recommendation":"Review cover usage.","uncertainty":"HUD evidence is limited."}]}"#
    let decoder = JSONDecoder()
    let response = try decoder.decode(CoachingDirectAssessment.self, from: Data(fixture.utf8))
    let review = try response.review(jobID: job.id, recording: source, analysis: analysis, evidence: evidence, model: "fixture-model")
    #expect(review.evidenceMode == .hudText && review.chapters.first?.reviewedFrames.isEmpty == true)
    let invalid = try decoder.decode(CoachingDirectAssessment.self, from: Data(fixture.replacingOccurrences(of: "\"index\":0", with: "\"index\":999").utf8))
    #expect(throws: PlatformError.self) { _ = try invalid.review(jobID: job.id, recording: source, analysis: analysis, evidence: evidence, model: "fixture-model") }
    try await store.completeExternalCoaching(.init(jobID: job.id, plan: plan, inputTokens: 0, outputTokens: 0,
        response: fixture, structuredReview: review))
    let production = try #require(await store.claimNext())
    #expect(production.type == .coachingVideo && production.coachingReviewID == job.id)
    #expect(try await store.enqueueCoachingVideo(reviewID: job.id).id == production.id)
    var nextMatch = source
    nextMatch.id = UUID(); nextMatch.recordedAt = source.recordedAt.addingTimeInterval(3600)
    let history = try await store.coachingHistory(for: nextMatch, embarkID: "fixture#1234")
    #expect(history.count == 1 && history.notes == 1 && history.text.contains("Check cover"))
    let unrelated = try await store.coachingHistory(for: nextMatch, embarkID: "other#1234")
    #expect(unrelated.count == 0 && unrelated.notes == 0)
}

@Test func coachingRejectsSpectatorAndUnknownWindowsAndKeepsTheDeathLeadIn() throws {
    let active = HUDReading(text: "250/250 TestPlayer", confidence: 0.95, lines: [
        .init(text: "250/250", x: 0.05, y: 0.28, confidence: 0.96),
        .init(text: "TestPlayer", x: 0.21, y: 0.58, confidence: 0.95),
    ])
    let spectator = HUDReading(text: "RESPAWN AVAILABLE IN 20", confidence: 0.95)
    let death = HUDReading(text: "ELIMINATED BY", confidence: 0.95)
    #expect(TheFinalsHUDTracker.coachingPerspective(active: active, footer: nil, death: nil, player: "TestPlayer#1234") == .firstPerson)
    #expect(TheFinalsHUDTracker.coachingPerspective(active: active, footer: spectator, death: nil, player: "TestPlayer") == .spectator)
    #expect(TheFinalsHUDTracker.coachingPerspective(active: active, footer: nil, death: death, player: "TestPlayer") == .spectator)
    #expect(TheFinalsHUDTracker.coachingPerspective(active: active, footer: nil, death: nil, player: "OtherPlayer") == .unknown)
    let samples: [(time: Double, perspective: HUDPerspective)] = [
        (0, .firstPerson), (0.65, .firstPerson), (1.3, .firstPerson), (1.95, .firstPerson),
        (2.6, .spectator), (3.25, .spectator), (3.9, .unknown), (4.55, .firstPerson), (5.2, .unknown), (5.85, .firstPerson),
    ]
    #expect(CoachingCandidate.firstPersonRun(samples, near: 2.6, kind: .death) == [0, 0.65, 1.3, 1.95])
    #expect(CoachingCandidate.firstPersonRun(samples, near: 4, kind: .positive) == nil)
    #expect(CoachingCandidate.firstPersonRun(samples.map { ($0.time, .spectator) }, near: 2.6, kind: .death) == nil)
    var witnessed = HUDCue(kind: .elimination, timestamp: 4, evidence: "synthetic fixture", ocrConfidence: 0.95,
                           perspective: .spectator, player: "OtherPlayer")
    witnessed.samples = 3
    #expect(CoachingCandidate.select(cues: [witnessed], duration: 19, player: "TestPlayer", requireFirstPersonEvidence: true).isEmpty)
}

@Test func voiceReactionsRequireVoiceEvidenceAndCollapseOverlappingWindows() {
    // Synthetic classifier outputs and energy bins, independent of the installed Apple model.
    func sound(_ start: Double, speech: Double = 0, laugh: Double = 0, raised: Double = 0,
               competing: Double = 0) -> VoiceReactionAnalyzer.Observation {
        .init(start: start, speech: speech, laughter: laugh, raised: raised, competing: competing)
    }
    let observations = [
        sound(0, speech: 0.9), sound(0.5, speech: 0.9), sound(1, speech: 0.9), sound(1.5, speech: 0.9),
        sound(4, competing: 0.99), sound(5, raised: 0.74, competing: 0.9),
        sound(7, speech: 0.95), sound(12, laugh: 0.65), sound(12.5, laugh: 0.93),
        sound(17, raised: 0.86), sound(20, laugh: 0.99),
    ]
    var energy = Array(repeating: 0.0005, count: 440)
    for index in 80..<180 { energy[index] = 0.02 }
    for index in 400..<440 { energy[index] = 0 }
    let detected = VoiceReactionAnalyzer.detect(observations, energy: energy, origin: 10)
    #expect(detected.map(\.kind) == [.raisedVoice, .laughter, .raisedVoice])
    #expect(detected.map(\.time) == [17.75, 23.25, 27.75])
    #expect(detected.allSatisfy { $0.waveform.count == 30 && $0.waveform.contains(255) })
}

@Test func reactionOnlyPlaysSurviveDailyEditsWithoutInventingHUDStats() throws {
    #expect(try HighlightSelection(events: [], voiceReactions: true).validated().detectsVoiceReactions)
    #expect(throws: PlatformError.self) { try HighlightSelection(events: [], voiceReactions: false).validated() }
    let range = ScanRange(start: 0, end: 50)
    let reaction = VoiceReaction(time: 12, kind: .laughter, strength: 0.9, waveform: [0, 127, 255])
    let nearFight = VoiceReaction(time: 32, kind: .raisedVoice, strength: 0.8, waveform: [255, 64])
    let fight = ReelSegment(start: 27, end: 38, cues: [UUID()], activity: [.init(time: 30, kind: .elimination)])
    let segments = FinalsPlayPlanner.includingReactions([reaction, nearFight], in: [fight], within: range)
    #expect(segments.count == 2 && segments[0].cues.isEmpty)
    #expect(segments[0].start == 5 && segments[0].end == 16)
    #expect(segments[1].activity?.map(\.kind) == [.elimination, .reaction])
    #expect(HighlightCounts(cues: [], segments: segments).eliminations == 0)
    let source = recording(URL(fileURLWithPath: "/tmp"))
    let report = ReelReport(jobID: UUID(), recordingID: source.id, sourceFingerprint: source.fingerprint,
        detector: "synthetic fixture", detectorVersion: 1, range: range, decodedFrames: 0, sampledFrames: 0,
        scanSeconds: 0, cues: [], segments: [segments[0]], artifact: nil, voiceReactions: [reaction])
    let saved = try JSONCoding.decoder().decode(ReelReport.self, from: JSONCoding.encoder().encode(report))
    #expect(RecordingTimeline(range: range, cues: [], reactions: saved.voiceReactions ?? []).markers.first?.kind == .reaction)
    let request = DailyMontageRequest.automatic(day: "2026-12-29", throughDay: nil, timeZone: "UTC")
    let input = MontageSource(recording: source, report: saved)
    let plan = DailyMontagePlanner.plan(request: request, sources: [input])
    #expect(plan.clips.first?.activity?.first?.waveform == reaction.waveform)
    #expect(DailyMontagePlanner.plan(request: request, sources: [input], selection: .init(voiceReactions: false)).clips.isEmpty)
}

@Test func reactionContextPreservesTheLeadInAndRespectsDeathsAndFeedback() throws {
    let reaction = VoiceReaction(time: 21.25, kind: .laughter, strength: 0.48, waveform: [100, 220])
    let fight = ReelSegment(start: 20, end: 37, cues: [UUID()], activity: [.init(time: 29.8, kind: .elimination)])
    let range = ScanRange(start: 0, end: 60)
    let joined = FinalsPlayPlanner.includingReactions([reaction], in: [fight], within: range)
    #expect(joined.count == 1 && joined[0].start == 14.25 && joined[0].end == 37)
    var death = HUDCue(kind: .death, timestamp: 18, evidence: "Fixture", ocrConfidence: 1)
    death.samples = 3
    let bounded = FinalsPlayPlanner.includingReactions([reaction], in: [], within: range, cues: [death])
    #expect(bounded.first?.start == 18)
    let ratings = (0..<3).map { index in
        ClipReview(jobID: UUID(), index: index, rating: 1, comment: "", patterns: [.voiceOnly],
                   recordingID: UUID(), source: range)
    }
    let taste = ClipPreferences(reviews: ratings)
    #expect(FinalsPlayPlanner.includingReactions([reaction], in: [], within: range, preferences: taste).isEmpty)
    #expect(FinalsPlayPlanner.includingReactions([reaction], in: [fight], within: range, preferences: taste).count == 1)
}

@Test func reactionSequenceKeepsTheFightTheResponseAndTheReplyTogether() throws {
    let range = ScanRange(start: 0, end: 100)
    let fight = ReelSegment(start: 17, end: 32, cues: [UUID()], activity: [.init(time: 27, kind: .elimination)])
    let shout = VoiceReaction(time: 37, kind: .raisedVoice, strength: 0.9, waveform: [2, 3])
    let laugh = VoiceReaction(time: 45, kind: .laughter, strength: 0.8, waveform: [4, 5])
    let response = try #require(DialogueContext.conversation(around: shout, in: [
        .init(start: 30, end: 33, text: "That was the wrong door"),
        .init(start: 35, end: 38, text: "Wait for me"),
        .init(start: 40, end: 42, text: "Here we go")
    ]))
    let cuts = FinalsPlayPlanner.includingReactions([shout, laugh], in: [fight], within: range, dialogue: [response])
    #expect(cuts.count == 1 && cuts.first?.start == 17 && cuts.first?.end == 49)
    #expect(cuts.first?.activity?.map(\.time) == [27, 37, 45])
    var death = HUDCue(kind: .death, timestamp: 34, evidence: "Fixture", ocrConfidence: 1)
    death.samples = 2
    let separate = FinalsPlayPlanner.includingReactions([shout], in: [fight], within: range, cues: [death], dialogue: [response])
    #expect(separate.count == 2 && separate.last?.start == 34)
    let voice = ReelSegment(start: 32, end: 43, cues: [], activity: [ReelActivityCue(shout)])
    #expect(FinalsPlayPlanner.joinedReactions([fight, voice], deaths: [], dialogue: [], exported: true).count == 1)
    let unrelated = ReelSegment(start: 56, end: 67, cues: [], activity: [.init(time: 63, kind: .reaction)])
    #expect(FinalsPlayPlanner.joinedReactions([fight, unrelated], deaths: [], dialogue: [], exported: true).count == 2)

    // A saved clip with one kill is below the default combat threshold. It can
    // still supply the context for a reaction in an automatic daily edit.
    let source = recording(URL(fileURLWithPath: "/tmp"))
    var kill = HUDCue(kind: .elimination, timestamp: 27, evidence: "Fixture", ocrConfidence: 1,
                      perspective: .firstPerson, player: "Alice")
    kill.samples = 3
    let savedFight = ReelSegment(start: 17, end: 32, cues: [kill.id], activity: [ReelActivityCue(kill)])
    let report = ReelReport(jobID: UUID(), recordingID: source.id, sourceFingerprint: source.fingerprint,
        detector: "synthetic fixture", detectorVersion: 1, range: range, decodedFrames: 0, sampledFrames: 0,
        scanSeconds: 0, cues: [kill], segments: [savedFight, voice], artifact: nil, editorVersion: 9,
        voiceReactions: [shout])
    let input = MontageSource(recording: source, report: report)
    let request = DailyMontageRequest.automatic(day: "2026-12-30", throughDay: nil, timeZone: "UTC")
    let plan = DailyMontagePlanner.plan(request: request, sources: [input])
    #expect(plan.clips.count == 1 && plan.clips.first?.start == 17 && plan.clips.first?.end == 43)
    #expect(plan.clips.first?.activity?.map(\.kind) == [.reaction])
    #expect(DailyMontagePlanner.plan(request: request, sources: [input], selection: .init(voiceReactions: false)).clips.isEmpty)
}

@Test func busyVoiceChatKeepsTheBestStandaloneReactionAndPreservesTheFight() {
    let range = ScanRange(start: 0, end: 160)
    let reactions = [
        VoiceReaction(time: 10, kind: .raisedVoice, strength: 0.61, waveform: [1]),
        VoiceReaction(time: 40, kind: .laughter, strength: 0.76, waveform: [2]),
        VoiceReaction(time: 80, kind: .raisedVoice, strength: 0.58, waveform: [3]),
        VoiceReaction(time: 120, kind: .raisedVoice, strength: 0.84, waveform: [4])
    ]
    let fight = ReelSegment(start: 79, end: 92, cues: [UUID()], activity: [.init(time: 83, kind: .elimination)])
    let segments = FinalsPlayPlanner.includingReactions(reactions, in: [fight], within: range)
    #expect(segments.count == 2)
    #expect(segments.first?.activity?.first?.time == 40)
    #expect(segments.last?.activity?.map(\.kind) == [.reaction, .elimination])
    #expect(RecordingTimeline(range: range, cues: [], reactions: reactions).markers.count == 4)
}

@Test func speechSetupAbsorbsAnEarlierPeakAndKeepsTheReplyWithoutSavingWords() throws {
    let laugh = VoiceReaction(time: 67, kind: .laughter, strength: 0.85, waveform: [33])
    let peak = VoiceReaction(time: 54, kind: .raisedVoice, strength: 0.88, waveform: [44])
    let speech = [
        SpokenPhrase(start: 39, end: 46, text: "Scotty, the powerhouses are back"),
        SpokenPhrase(start: 48, end: 51, text: "This is a synthetic fixture"),
        SpokenPhrase(start: 53, end: 57, text: "Try the voice changer"),
        SpokenPhrase(start: 59, end: 60, text: "Okay, here it goes"),
        SpokenPhrase(start: 62, end: 63, text: "Ah, yeah", confidence: 0.33),
        SpokenPhrase(start: 69, end: 72, text: "That sounds very strange")
    ]
    let context = try #require(DialogueContext.around(laugh, in: speech))
    #expect(context.topic == .voiceEffect && context.start == 48 && context.end == 72)
    #expect(!String(decoding: try JSONCoding.encoder().encode(context), as: UTF8.self).contains("synthetic fixture"))
    let cuts = FinalsPlayPlanner.includingReactions([peak, laugh], in: [], within: .init(start: 0, end: 90), dialogue: [context])
    #expect(cuts.count == 1 && cuts[0].start <= 48 && cuts[0].end >= 72)
    #expect(cuts[0].activity?.count == 2)
    #expect(DialogueContext.around(laugh, in: [.init(start: 65, end: 66, text: "Here we go, Scotty")]) == nil)
    #expect(DialogueContext.around(peak, in: speech) == nil)
    #expect(try !HighlightSelection(dialogueLeadIn: false).validated().usesDialogue)
}

@Test func spokenResponseCanExtendAFightWithoutRepeatingFootage() throws {
    let laugh = VoiceReaction(time: 24, kind: .laughter, strength: 0.7, waveform: [10])
    let speech = try #require(DialogueContext.around(laugh, in: [
        .init(start: 19, end: 21, text: "Where did that go?"),
        .init(start: 25, end: 29, text: "You almost got it")
    ]))
    let fight = ReelSegment(start: 5, end: 22, cues: [UUID()], activity: [.init(time: 18, kind: .elimination)])
    let next = ReelSegment(start: 31, end: 45, cues: [UUID()])
    let cuts = FinalsPlayPlanner.includingReactions([laugh], in: [fight, next], within: .init(start: 0, end: 50), dialogue: [speech])
    #expect(cuts.count == 2 && cuts.first?.end == 30 && cuts.last?.start == 31)
    #expect(cuts.first?.activity?.map(\.kind) == [.elimination, .reaction])
}

@Test func reviewedEditsKeepAnObjectiveEndingAndDropIsolatedShouts() {
    let id = UUID()
    let bounds = ScanRange(start: 0, end: 100)
    let preferences = ClipPreferences(reviews: [.init(jobID: UUID(), index: 0, rating: 2, comment: "",
        patterns: [.voiceOnly], recordingID: id, source: .init(start: 0, end: 12))])
    var kill = HUDCue(kind: .elimination, timestamp: 30, evidence: "Fixture", ocrConfidence: 1)
    kill.samples = 3
    var paid = HUDCue(kind: .cashoutComplete, timestamp: 39, evidence: "Fixture", ocrConfidence: 1)
    paid.samples = 3
    let shout = VoiceReaction(time: 7, kind: .raisedVoice, strength: 0.9, waveform: [100])
    let cuts = [ReelSegment(start: 0, end: 12, cues: [], activity: [ReelActivityCue(shout)]),
                ReelSegment(start: 23, end: 35, cues: [kill.id], activity: [ReelActivityCue(kill)])]
    let result = FinalsPlayPlanner.contextualEdits(cuts, cues: [kill, paid], reactions: [shout], range: bounds,
        recording: id, selection: .init(), preferences: preferences)
    #expect(result.count == 1)
    #expect(result.first?.end == 42)
    #expect(result.first?.activity?.map(\.kind) == [.elimination, .cashoutComplete])
    var death = HUDCue(kind: .death, timestamp: 37, evidence: "Fixture", ocrConfidence: 1)
    death.samples = 3
    #expect(FinalsPlayPlanner.contextualEdits(cuts, cues: [kill, death, paid], reactions: [shout], range: bounds,
        recording: id, selection: .init(), preferences: preferences).isEmpty)
}

@Test func bestOfFiltersByPlayerAndPlayLoadoutAndRetainsItsWindow() throws {
    let item = recording(URL(fileURLWithPath: "/tmp"))
    let focus = MontageFocus(days: 7, build: .medium, weapon: "model 1887")
    let request = DailyMontageRequest(day: "2026-12-30", timeZone: "Pacific/Auckland", dateBasis: .recorded,
        transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 90, players: ["Max"], bestOf: focus)
    let validated = try request.validated()
    #expect(validated.window.duration == 7 * 86400)
    #expect(validated.request.refreshingEdit().bestOf == focus)
    let cues = [10.0, 13, 40, 43].map { time in
        var event = HUDCue(kind: .elimination, timestamp: time, evidence: "Fixture", ocrConfidence: 1,
                           perspective: .firstPerson, player: "max")
        event.samples = 3
        return event
    }
    let segments = [0, 2].map { index in
        var caption = ReelCaption(cue: cues[index])
        caption.loadout = .init(build: .medium, weapon: index == 0 ? "Model 1887" : "FCAR")
        return ReelSegment(start: cues[index].firstSeen - 5, end: cues[index].firstSeen + 10,
            cues: [cues[index].id, cues[index+1].id], caption: caption)
    }
    let report = ReelReport(jobID: UUID(), recordingID: item.id, sourceFingerprint: item.fingerprint,
        detector: "fixture", detectorVersion: 1, range: .init(start: 0, end: 60), decodedFrames: 0,
        sampledFrames: 0, scanSeconds: 0, cues: cues, segments: segments, artifact: nil)
    let plan = DailyMontagePlanner.plan(request: validated.request, sources: [.init(recording: item, report: report)])
    #expect(plan.clips.count == 1)
    #expect(plan.clips.first?.caption?.loadout?.weapon == "Model 1887")
    #expect(!focus.matches(player: "Jon", loadout: segments[0].caption?.loadout, players: ["max"]))
    #expect(!focus.matches(nil))
}

@Test func laughterDetectorReadsTheSelectedAudioOnTheRecordingClock() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    // A synthetic stereo tone checks decoding, timing and rejection. It is not evidence that real laughter is recognized.
    let tone = directory.appendingPathComponent("synthetic-tone.wav")
    try {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000 * 12))
        buffer.frameLength = buffer.frameCapacity
        let channels = try #require(buffer.floatChannelData)
        for frame in 0..<Int(buffer.frameLength) {
            let value = Float(sin(2 * Double.pi * 440 * Double(frame) / 48_000) * 0.4)
            channels[0][frame] = value
            channels[1][frame] = value
        }
        try AVAudioFile(forWriting: tone, settings: format.settings).write(from: buffer)
    }()
    let range = ScanRange(start: 4, end: 10)
    let windows = try await LaughterDetector.windows(source: tone, within: range)
    let first = try #require(windows.first), last = try #require(windows.last)
    #expect(zip(windows, windows.dropFirst()).allSatisfy { $1.start - $0.start < 0.2 })
    #expect(abs(first.start - 4) < 0.1 && abs(first.end - first.start - 1.5) < 0.1)
    #expect(last.end > 9 && last.end <= 10.1)
    #expect(windows.allSatisfy { (0...1).contains($0.confidence) })
    #expect(try await LaughterDetector.windows(source: tone, within: range) == windows)
    #expect(try await LaughterDetector.laughs(source: tone, within: range).isEmpty)

    let silent = directory.appendingPathComponent("synthetic-no-audio.mp4")
    try await writeSolidVideo(to: silent, width: 320, height: 180, pixel: 0xFF20_2020)
    #expect(try await LaughterDetector.windows(source: silent, within: .init(start: 0, end: 0.5)).isEmpty)
}

private func canTranscribe() async -> Bool {
    guard #available(macOS 26, *) else { return false }
    return await SpeechTranscriber.installedLocales.contains { $0.language.languageCode == .english }
}

@Test(.enabled("Needs macOS 26 and an installed English speech model") { await canTranscribe() })
func transcriberKeepsTheRecordingClock() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    // Synthetic speech checks timing and wiring. It is not evidence of accuracy on real voice chat.
    let speech = directory.appendingPathComponent("synthetic-speech.aiff")
    let say = Process()
    say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    say.arguments = ["-v", "Samantha", "-o", speech.path, "[[slnc 4000]] I should not have pushed that. [[slnc 1000]]"]
    try say.run()
    say.waitUntilExit()
    try #require(say.terminationStatus == 0)
    let duration = try await AVURLAsset(url: speech).load(.duration).seconds
    for start in [0.0, 2.0] {
        let moment = try #require(try await VoiceTranscriber.frustration(source: speech, within: .init(start: start, end: duration)).first)
        #expect(abs(moment.firstSeen - 4) < 0.7 && moment.lastSeen <= duration + 0.1)
    }
    let silent = directory.appendingPathComponent("synthetic-no-audio.mp4")
    try await writeSolidVideo(to: silent, width: 320, height: 180, pixel: 0xFF20_2020)
    #expect(try await VoiceTranscriber.phrases(source: silent, within: .init(start: 0, end: 0.5)).isEmpty)
}
