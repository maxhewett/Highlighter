import AVFoundation
import Foundation
import Testing
import Vapor
import VaporTesting
import JobEngine
@testable import MediaEngine
import MediaIngestion
import ServerCore
import SharedModels
import StorageEngine

// Voiceprints here are synthetic directions. They check the rules, not how well real voices are recognized.
private func voice(_ print: [Float], from start: Double = 0, seconds: Double = 40) -> DetectedVoice {
    DetectedVoice(print: print, segments: [ScanRange(start: start, end: start + seconds)])
}
private let ana: [Float] = [1, 0, 0], ben: [Float] = [0, 1, 0], caz: [Float] = [0, 0, 1]

@Test func voicesMatchTheClosestProfileAndStaySeparateWhenTheyDiffer() {
    let first = UUID(), second = UUID()
    let known = [first: [ana, [0.9, 0.1, 0]], second: [ben]]
    // Loudness changes the length of a voiceprint, not its direction.
    let matches = VoiceMatching.match([voice([0, 5, 0.5]), voice([0.2, 0, 0.02]), voice(caz)], to: known)
    #expect(matches.map(\.profile) == [second, first, nil])

    // Just under the limit is a new voice. Just over is the same one.
    let limit = Double(VoiceMatching.sameVoice)
    func tilted(_ score: Double) -> [Float] { [Float(score), 0, Float((1 - score * score).squareRoot())] }
    #expect(VoiceMatching.match([voice(tilted(limit - 0.02))], to: [first: [ana]]).map(\.profile) == [nil])
    #expect(VoiceMatching.match([voice(tilted(limit + 0.02))], to: [first: [ana]]).map(\.profile) == [first])

    // Two voices close to one blended profile are still two people.
    let blended = VoiceMatching.match([voice(ana), voice(ben)], to: [first: [[1, 0.9, 0]]])
    #expect(blended.map(\.profile) == [first, nil])
    // Two parts of one voice become one appearance.
    let parts = VoiceMatching.match([voice(ana, from: 60), voice([0.95, 0.1, 0], from: 0, seconds: 20)], to: [first: [ana]])
    #expect(parts.count == 1 && parts[0].voice.seconds == 60 && parts[0].voice.segments.map(\.start) == [0, 60])

    // Too little speech is ignored, and a little more can match a profile but not create one.
    #expect(VoiceMatching.match([voice(ana, seconds: 5)], to: [first: [ana]]).isEmpty)
    #expect(VoiceMatching.match([voice(ana, seconds: 10)], to: [first: [ana]]).count == 1)
    #expect(VoiceMatching.match([voice(caz, seconds: 10)], to: [first: [ana]]).isEmpty)
    // Voiceprints that cannot be compared never match.
    #expect(VoiceMatching.match([voice([1, 0]), voice([0, 0, 0]), voice([.nan, 0, 0])], to: [first: [ana]]).map(\.profile) == [nil])
}

@Test func voiceSamplesComeFromDifferentRecordingsAndStayShort() {
    let first = UUID(), second = UUID()
    func range(_ start: Double, _ seconds: Double) -> ScanRange { ScanRange(start: start, end: start + seconds) }
    let samples = VoiceSample.pick(from: [(first, [range(0, 1), range(10, 3), range(20, 30)]), (second, [range(5, 2)])])
    #expect(samples == [VoiceSample(recordingID: first, range: range(20, 6)), VoiceSample(recordingID: second, range: range(5, 2)),
                        VoiceSample(recordingID: first, range: range(10, 3))])
    #expect(VoiceSample.pick(from: [(first, [range(0, 1)])]).isEmpty)
}

private struct VoiceFixture {
    let root: URL
    let config: ServerConfiguration
    let store: LibraryStore
    let recordings: [Recording]

    /// Two imported recordings with a synthetic tone as their audio.
    init() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let captures = root.appendingPathComponent("captures")
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        var config = ServerConfiguration()
        config.storagePath = root.path
        config.webRoot = root.appendingPathComponent("web").path
        let folder = WatchedFolder(id: "fixture", path: captures.path, game: "the-finals", player: "Fixture")
        config.watchedFolders = [folder]
        self.config = config
        store = try LibraryStore(path: root.appendingPathComponent("library.sqlite").path)
        var ready: [Recording] = []
        for index in 0..<2 {
            let file = captures.appendingPathComponent("synthetic-\(index).wav")
            try Self.writeTone(to: file)
            let (size, modified) = try MediaPaths.signature(file)
            var recording = Recording(path: file.path, folder: folder, fingerprint: "voice-\(index)", fileSize: size, modified: modified)
            recording.recordedAt = Date(timeIntervalSince1970: 1_790_000_000 + Double(index) * 86_400)
            try await store.insert(recording)
            let job = try #require(await store.claimNext())
            recording.metadata = MediaMetadata(duration: 3, width: 1920, height: 1080, frameRate: 60, codec: "avc1", audioTracks: 1)
            recording.state = .ready
            try await store.finishImport(recording, jobID: job.id, automaticHighlights: false)
            ready.append(recording)
        }
        recordings = ready
    }

    private static func writeTone(to file: URL) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000 * 3))
        buffer.frameLength = buffer.frameCapacity
        let samples = try #require(buffer.floatChannelData?[0])
        for frame in 0..<Int(buffer.frameLength) { samples[frame] = Float(sin(2 * Double.pi * 440 * Double(frame) / 48_000) * 0.4) }
        try AVAudioFile(forWriting: file, settings: format.settings).write(from: buffer)
    }

    func library() async throws -> VoiceLibrary { try await store.voiceLibrary(problem: nil, modelInstalled: true) }

    func scan(_ index: Int, hearing voices: [DetectedVoice], expected: Int? = nil) async throws {
        _ = try await store.enqueueVoiceScan(recordingID: recordings[index].id, expectedVoices: expected)
        let job = try #require(await store.claimNext())
        try await store.completeVoiceScan(job.id, fingerprint: recordings[index].fingerprint, heard: voices)
    }
}

@Test func voiceNamesFollowPeopleAcrossRecordingsUntilTheyAreDeleted() async throws {
    let fixture = try await VoiceFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let store = fixture.store
    // Off by default: importing queued nothing and nothing can be scanned.
    #expect(try await store.jobs().allSatisfy { $0.type == .mediaImport })
    await #expect(throws: PlatformError.self) { _ = try await store.enqueueVoiceScan(recordingID: fixture.recordings[0].id) }
    try await store.updateVoiceSettings(.init(enabled: true))
    #expect(try await fixture.library().uncheckedRecordings == 2)

    try await fixture.scan(0, hearing: [voice(ana), voice(ben, from: 50)])
    var library = try await fixture.library()
    #expect(library.voices.map(\.number) == [1, 2] && library.voices.allSatisfy { $0.name == nil && $0.samples == 1 })
    #expect(library.checkedRecordings == [fixture.recordings[0].id] && library.uncheckedRecordings == 1)
    try await store.answerVoices([library.voices[0].id], .name("  Ana "))
    for name in ["  ", String(repeating: "a", count: 41)] {
        await #expect(throws: PlatformError.self) { try await store.answerVoices([library.voices[1].id], .name(name)) }
    }

    // A later recording recognizes the named voice and adds the new one.
    try await fixture.scan(1, hearing: [voice([0.95, 0.05, 0.1]), voice(caz)])
    library = try await fixture.library()
    #expect(library.voices.map(\.name) == ["Ana", nil, nil] && library.voices.map(\.number) == [1, 2, 3])
    #expect(library.voices[0].appearances.map(\.recordingID) == [fixture.recordings[1].id, fixture.recordings[0].id])

    // Checking a recording again replaces its result and drops an unnamed voice nobody else has.
    try await fixture.scan(0, hearing: [voice(ana)], expected: 1)
    library = try await fixture.library()
    #expect(library.voices.map(\.number) == [1, 3])

    // Two voices can be one person. They stay separate, so each one keeps what it was heard in.
    try await store.answerVoices([library.voices[1].id], .name("ANA"))
    library = try await fixture.library()
    #expect(library.voices.map(\.name) == ["Ana", "Ana"] && library.voices.map(\.appearances.count) == [2, 1])

    // Names and matches survive a restart, and the API model never carries a voiceprint.
    let reopened = try LibraryStore(path: fixture.root.appendingPathComponent("library.sqlite").path)
    let restored = try await reopened.voiceLibrary(problem: nil, modelInstalled: true)
    #expect(restored.voices == library.voices)
    #expect(!String(decoding: try JSONCoding.encoder().encode(restored), as: UTF8.self).contains("print"))

    _ = try await store.enqueueVoiceScan(recordingID: fixture.recordings[0].id)
    try await store.deleteAllVoices()
    library = try await fixture.library()
    #expect(library.voices.isEmpty && library.checkedRecordings.isEmpty && library.uncheckedRecordings == 2)
    #expect(try await store.claimNext() == nil)
}

@Test func deletedVoiceprintsLeaveTheDatabaseFiles() async throws {
    let fixture = try await VoiceFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try await fixture.store.updateVoiceSettings(.init(enabled: true))
    try await fixture.scan(0, hearing: [voice([0.6, 0.8, 0], from: 1_234_567)])
    func filesContainVoice() throws -> Bool {
        try ["library.sqlite", "library.sqlite-wal"].contains { name in
            let file = fixture.root.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: file.path) else { return false }
            return try Data(contentsOf: file).range(of: Data("1234567".utf8)) != nil
        }
    }
    #expect(try filesContainVoice())
    let saved = try #require(await fixture.library().voices.first)
    try await fixture.store.deleteVoice(saved.id)
    #expect(try !filesContainVoice())
}

@Test func turningVoicesOffStopsQueuedAndUnfinishedScans() async throws {
    let fixture = try await VoiceFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let store = fixture.store
    try await store.updateVoiceSettings(.init(enabled: true))
    #expect(try await store.enqueueMissingVoiceScans() == 2)
    #expect(try await store.enqueueMissingVoiceScans() == 0)
    let running = try #require(await store.claimNext())
    // The newest recording goes first.
    #expect(running.recordingID == fixture.recordings[1].id)
    try await store.updateVoiceSettings(.init(enabled: false))
    #expect(try await store.claimNext() == nil)
    await #expect(throws: CancellationError.self) {
        try await store.completeVoiceScan(running.id, fingerprint: fixture.recordings[1].fingerprint, heard: [voice(ana)])
    }
    #expect(try await fixture.library().voices.isEmpty)
    await #expect(throws: PlatformError.self) { _ = try await store.enqueueMissingVoiceScans() }
}

@Test func voiceJobReadsTheRecordingAtTheModelRateAndRemovesItsAudio() async throws {
    let fixture = try await VoiceFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let store = fixture.store
    try await store.updateVoiceSettings(.init(enabled: true))
    let pipeline = VoiceProfilePipeline(store: store, storage: fixture.root, recognize: { audio, expected, _ in
        let samples = try Data(contentsOf: audio).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        #expect(abs(samples.count - 48_000) < 200 && expected == 2)
        let crossings = zip(samples, samples.dropFirst()).count { $0 < 0 && $1 >= 0 }
        #expect(abs(crossings - 1_320) < 10)
        return [voice(ana), voice(ben)]
    }, validateSource: { URL(fileURLWithPath: $0.sourcePath) })
    _ = try await store.enqueueVoiceScan(recordingID: fixture.recordings[0].id, expectedVoices: 2)
    let worker = JobWorker(store: store) { try await pipeline.process($0) }
    try await worker.tick()
    #expect(try await store.jobs().first?.state == .completed)
    #expect(try await fixture.library().voices.count == 2)
    #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.appendingPathComponent("temporary").path).isEmpty)

    // A failed check is reported on its job and leaves the saved voices alone.
    let failing = VoiceProfilePipeline(store: store, storage: fixture.root, recognize: { _, _, _ in
        throw PlatformError.media("Synthetic failure")
    }, validateSource: { URL(fileURLWithPath: $0.sourcePath) })
    _ = try await store.enqueueVoiceScan(recordingID: fixture.recordings[0].id)
    try await JobWorker(store: store) { try await failing.process($0) }.tick()
    let failed = try #require(await store.jobs().first)
    #expect(failed.state == .failed && failed.error == "Synthetic failure")
    #expect(try await fixture.library().voices.count == 2)
}

@Test func voiceModelIsOnlyInstalledWhenEveryFileMatches() async throws {
    let storage = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: storage) }
    let model = VoiceModel(storage: storage)
    await #expect(throws: PlatformError.self) { _ = try await model.install { _ in Data("not the model".utf8) } }
    #expect(!model.isInstalled)
    #expect(try FileManager.default.contentsOfDirectory(atPath: storage.appendingPathComponent("Speech").path).isEmpty)
    #expect(VoiceModel.files.count == 23 && VoiceModel.files.allSatisfy { !$0.path.contains("..") && $0.digest.count == 64 })
}

@Test func voicesNeedAFullAccessSessionAndAreNotSharedWithAParent() async throws {
    let fixture = try await VoiceFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let store = fixture.store, config = fixture.config
    try await store.updateVoiceSettings(.init(enabled: true))
    try await fixture.scan(0, hearing: [DetectedVoice(print: ana, segments: [ScanRange(start: 0.5, end: 2.5), ScanRange(start: 3, end: 40)])])
    let voiceID = try #require(await fixture.library().voices.first).id
    let instances = InstanceHub(store: store, storage: fixture.root, webRoot: URL(fileURLWithPath: config.webRoot))
    _ = try await instances.setRole(.child)
    let key = try await instances.rotateShareKey()
    let address = "10.36.4.8"
    let headers: HTTPHeaders = ["Host": "\(address):8798", "Origin": "http://\(address):8798", "Content-Type": "application/json"]

    func run(trusted: Bool, problem: String? = nil, _ body: (Application) async throws -> Void) async throws {
        let phone = try PhoneAccess(settings: .init(address: "auto", port: 8798, trustedAdministration: trusted),
                                    webRoot: config.webRoot, addresses: [address])
        let app = try await Application.make(.testing)
        do {
            try configure(app, configuration: config, store: store, ingestor: FolderIngestor(store: store, configuration: config),
                          worker: JobWorker(store: store) { _ in }, phone: phone, sharedInstances: instances, voiceProblem: problem)
            try await body(app)
            try await app.asyncShutdown()
        } catch {
            try await app.asyncShutdown()
            throw error
        }
    }

    try await run(trusted: false) { app in
        let requests: [(HTTPMethod, String, String?)] = [
            (.GET, "voices", nil), (.GET, "voices/people", nil), (.GET, "voices/\(voiceID)/samples/0", nil), (.DELETE, "voices", nil), (.DELETE, "voices/\(voiceID)", nil),
            (.PATCH, "voices", #"{"voiceIDs":["\#(voiceID)"],"name":"Ana"}"#), (.GET, "voices/recordings/\(fixture.recordings[0].id)", nil),
            (.POST, "voices/undo", nil), (.POST, "voices/scan", "{}"), (.PUT, "settings/voices", #"{"enabled":false}"#),
        ]
        for (method, path, body) in requests {
            try await app.testing().test(method, "/api/v1/" + path, headers: headers, body: body.map { ByteBuffer(string: $0) },
                                         afterResponse: { #expect($0.status == .forbidden, "\(method) \(path)") })
        }
    }
    try await run(trusted: true) { app in
        try await app.testing().test(.PATCH, "/api/v1/voices", headers: headers, body: ByteBuffer(string: #"{"voiceIDs":["\#(voiceID)"],"name":"Ana"}"#), afterResponse: {
            let library = try $0.content.decode(VoiceLibrary.self)
            #expect(library.voices.first?.name == "Ana")
            #expect($0.headers.first(name: .cacheControl) == "private, no-store")
        })
        // Saying nothing, or two things at once, changes nothing.
        for body in [#"{"voiceIDs":["\#(voiceID)"]}"#, #"{"voiceIDs":["\#(voiceID)"],"name":"Ben","unknown":true}"#] {
            try await app.testing().test(.PATCH, "/api/v1/voices", headers: headers, body: ByteBuffer(string: body), afterResponse: { #expect($0.status == .badRequest) })
        }
        try await app.testing().test(.PATCH, "/api/v1/voices", headers: headers, body: ByteBuffer(string: #"{"voiceIDs":["\#(UUID())"],"name":"Ben"}"#),
                                     afterResponse: { #expect($0.status == .notFound) })
        #expect(try await fixture.library().voices.map(\.name) == ["Ana"])
        try await app.testing().test(.GET, "/api/v1/voices/recordings/\(fixture.recordings[0].id)", headers: headers, afterResponse: {
            let heard = try $0.content.decode([RecordingVoice].self)
            #expect(heard == [RecordingVoice(voiceID: voiceID, segments: [ScanRange(start: 0.5, end: 2.5), ScanRange(start: 3, end: 40)])])
            #expect($0.headers.first(name: .cacheControl) == "private, no-store" && !$0.body.string.contains("print"))
        })
        try await app.testing().test(.GET, "/api/v1/voices/recordings/\(fixture.recordings[1].id)", headers: headers, afterResponse: {
            let heard = try $0.content.decode([RecordingVoice].self)
            #expect(heard.isEmpty)
        })
        // The longer stretch starts after this three-second file ends, so only the second sample can be cut.
        try await app.testing().test(.GET, "/api/v1/voices/\(voiceID)/samples/1", headers: headers, afterResponse: {
            #expect($0.status == .ok && $0.headers.contentType?.type == "audio")
            #expect(abs($0.body.readableBytes - 44 - 2 * 24_000 * 2) < 2_000)
        })
        try await app.testing().test(.GET, "/api/v1/voices/\(voiceID)/samples/9", headers: headers, afterResponse: { #expect($0.status == .notFound) })
        try await app.testing().test(.DELETE, "/api/v1/voices/\(UUID())", headers: headers, afterResponse: { #expect($0.status == .notFound) })
        try await app.testing().test(.POST, "/api/v1/voices/scan", headers: headers,
            body: ByteBuffer(string: #"{"recordingID":"\#(fixture.recordings[0].id)","expectedVoices":13}"#), afterResponse: { #expect($0.status == .badRequest) })
        try await app.testing().test(.POST, "/api/v1/voices/scan", headers: headers, body: ByteBuffer(string: "{}"), afterResponse: { #expect($0.status == .ok) })
        #expect(try await store.jobs().contains { $0.type == .voiceScan && $0.state == .queued })

        let peer: HTTPHeaders = ["Host": "\(address):8798", "Authorization": "Bearer \(key)", "Content-Type": "application/json"]
        for (method, path, body) in [(HTTPMethod.GET, "troubleshooting", nil), (.POST, "task", #"{"action":"status"}"#),
                                     (.POST, "task", #"{"action":"catalog"}"#)] as [(HTTPMethod, String, String?)] {
            try await app.testing().test(method, "/api/v1/instance-share/library/" + path, headers: peer, body: body.map { ByteBuffer(string: $0) }, afterResponse: {
                #expect($0.status == .ok)
                #expect(!$0.body.string.contains("voiceScan") && !$0.body.string.contains("Ana"))
            })
        }
    }
    try await run(trusted: true, problem: "No helper") { app in
        try await app.testing().test(.PUT, "/api/v1/settings/voices", headers: headers, body: ByteBuffer(string: #"{"enabled":true}"#),
                                     afterResponse: { #expect($0.status == .conflict) })
        try await app.testing().test(.PUT, "/api/v1/settings/voices", headers: headers, body: ByteBuffer(string: #"{"enabled":false}"#),
                                     afterResponse: { #expect($0.status == .ok) })
        #expect(try await store.claimNext() == nil)
    }
}

@Test func voicesCanShareAPersonAndEveryAnswerCanBeChanged() async throws {
    let fixture = try await VoiceFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let store = fixture.store
    try await store.updateVoiceSettings(.init(enabled: true))
    try await fixture.scan(0, hearing: [voice(ana), voice(ben), voice(caz)])
    var voices = try await fixture.library().voices
    let first = voices[0].id, second = voices[1].id, third = voices[2].id
    func people() async throws -> [String] {
        try await fixture.library().voices.map { $0.ignored ? "game" : [$0.name, $0.discord?.id.suffix(1).description].compactMap(\.self).joined(separator: " ") }
    }

    // A later recording matches the announcer instead of finding a new voice.
    try await store.answerVoices([second], .gameAnnouncer)
    try await fixture.scan(1, hearing: [voice([0.05, 0.95, 0.1])])
    voices = try await fixture.library().voices
    #expect(voices.count == 3 && voices[1].ignored && voices[1].appearances.count == 2)

    // Two members can share a display name and stay two people.
    let quill = DiscordPlayerMember(id: "123456789012345601", displayName: "Quill", username: "quill.one")
    let otherQuill = DiscordPlayerMember(id: "123456789012345602", displayName: "Quill", username: "quill.two")
    try await store.answerVoices([first], .discord(quill))
    try await store.answerVoices([third], .discord(otherQuill))
    #expect(try await people() == ["Quill 1", "game", "Quill 2"])
    // An announcer who turns out to be a person joins exactly the one that was picked.
    try await store.answerVoices([second], .sameAs(third))
    #expect(try await people() == ["Quill 1", "Quill 2", "Quill 2"])
    // Renaming everyone at once drops the tag. Going back to unknown clears one voice only.
    try await store.answerVoices([second, third], .name("Kit"))
    try await store.answerVoices([second], .unknown)
    #expect(try await people() == ["Quill 1", "", "Kit"])
    // Typing a name that is taken joins that person, tag included.
    try await store.answerVoices([second], .name("quill"))
    #expect(try await people() == ["Quill 1", "Quill 1", "Kit"])
    // Fixing the spelling of a tagged person keeps the tag.
    try await store.answerVoices([first, second], .name("QUILL"))
    #expect(try await people() == ["QUILL 1", "QUILL 1", "Kit"])
    // Picking a member also tags the voices that already had that name.
    let kit = DiscordPlayerMember(id: "123456789012345603", displayName: "Kit", username: "kit")
    try await store.answerVoices([second], .discord(kit))
    #expect(try await people() == ["QUILL 1", "Kit 3", "Kit 3"])

    // An announcer is not a person to join, and an unknown voice changes nothing.
    try await store.answerVoices([third], .gameAnnouncer)
    for target in [third, UUID()] {
        await #expect(throws: PlatformError.self) { try await store.answerVoices([first], .sameAs(target)) }
    }
    await #expect(throws: PlatformError.self) { try await store.answerVoices([first, UUID()], .name("Nobody")) }
    await #expect(throws: PlatformError.self) { try await store.answerVoices([], .name("Nobody")) }
    #expect(try await people() == ["QUILL 1", "Kit 3", "game"])
}

@Test func theLastVoiceAnswerCanBeUndoneUntilVoicesChangeAgain() async throws {
    let fixture = try await VoiceFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let store = fixture.store
    try await store.updateVoiceSettings(.init(enabled: true))
    await #expect(throws: PlatformError.self) { try await store.undoVoiceAnswer() }
    try await fixture.scan(0, hearing: [voice(ana), voice(ben, from: 100, seconds: 30)])
    let ids = try await fixture.library().voices.map(\.id)
    #expect(try await fixture.library().canUndo == false)
    try await store.answerVoices([ids[0]], .name("Ana"))
    let before = try await fixture.library().voices

    // The member also tags the voice that already had the name, and undo takes back both.
    let answers: [([UUID], VoiceAnswer)] = [([ids[1]], .sameAs(ids[0])), ([ids[1]], .gameAnnouncer), ([ids[0]], .unknown), (ids, .name("Someone else")),
        ([ids[1]], .discord(DiscordPlayerMember(id: "123456789012345601", displayName: "Ana", username: nil)))]
    for (voices, answer) in answers {
        try await store.answerVoices(Set(voices), answer)
        let changed = try await fixture.library()
        #expect(changed.voices != before && changed.canUndo, "\(answer)")
        try await store.undoVoiceAnswer()
        let restored = try await fixture.library()
        #expect(restored.voices == before && !restored.canUndo, "\(answer)")
        await #expect(throws: PlatformError.self) { try await store.undoVoiceAnswer() }
    }

    // A scan or a deletion ends the chance to undo, so nothing deleted can come back.
    try await store.answerVoices([ids[1]], .gameAnnouncer)
    try await fixture.scan(1, hearing: [voice(ana)])
    #expect(try await fixture.library().canUndo == false)
    try await store.answerVoices([ids[0]], .name("Ana B"))
    try await store.deleteVoice(ids[0])
    await #expect(throws: PlatformError.self) { try await store.undoVoiceAnswer() }
    #expect(try await fixture.library().voices.map(\.id) == [ids[1]])
}

@Test func swiftBotSendsDiscordMembersOnlyWhenVoicesNeedThem() async throws {
    let fixture = try await VoiceFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let store = fixture.store, config = fixture.config
    // Synthetic webhook details. Nothing is sent to Discord.
    let transport = DiscordTransport { request, _ in
        let url = try #require(request.url)
        let connection = #"{"id":"123456789012345678","type":1,"name":"Fixture","guild_id":"123456789012345680","channel_id":"123456789012345681"}"#
        return (Data(connection.utf8), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
    }
    let publisher = DiscordPublisher(store: store, storage: fixture.root, webRoot: URL(fileURLWithPath: config.webRoot), transport: transport)
    _ = try await publisher.update(JSONCoding.decoder().decode(DiscordSettingsUpdate.self, from: Data("""
        {"webhook":"https://discord.com/api/webhooks/123456789012345678/SYNTHETIC_TOKEN_FOR_TESTS",
         "schedule":{"enabled":false,"time":"08:00","timeZone":"UTC","dateBasis":"recorded","maxSeconds":30,"players":[]}}
        """.utf8)))
    let key = try await publisher.rotateSwiftBotKey()
    let app = try await Application.make(.testing)
    do {
        try configure(app, configuration: config, store: store, ingestor: FolderIngestor(store: store, configuration: config),
                      worker: JobWorker(store: store) { _ in }, discord: publisher)
        let page: HTTPHeaders = ["Host": "127.0.0.1:8797", "Content-Type": "application/json"]
        var bot = page
        bot.bearerAuthorization = .init(token: key)
        let targets = "/api/v1/swiftbot/replies?guildID=123456789012345680&channelID=123456789012345681"
        func wanted() async throws -> Bool? {
            try await app.testing().sendRequest(.GET, targets, headers: bot).content.decode(SwiftBotReplyTargets.self).membersWanted
        }
        func send(_ headers: HTTPHeaders, channel: String = "123456789012345681") async throws -> HTTPStatus {
            let members = #"""
                [{"id":"123456789012345602","displayName":" Ben\n B ","username":"ben"},{"id":"123456789012345601","displayName":"Ana","username":"Not A Username"},
                 {"id":"123456789012345601","displayName":"Ana again"},{"id":"../../jobs","displayName":"Bad ID"},{"id":"123456789012345603","displayName":"  "}]
                """#
            return try await app.testing().sendRequest(.PUT, "/api/v1/swiftbot/members", headers: headers, body: ByteBuffer(string:
                #"{"guildID":"123456789012345680","channelID":"\#(channel)","members":\#(members)}"#)).status
        }
        func people() async throws -> VoicePeopleStatus {
            try await app.testing().sendRequest(.GET, "/api/v1/voices/people", headers: page).content.decode(VoicePeopleStatus.self)
        }

        // Nothing is asked for or accepted while voice recognition is off.
        #expect(try await wanted() == nil)
        #expect(try await send(bot) == .conflict)
        try await store.updateVoiceSettings(.init(enabled: true))
        #expect(try await wanted() == true)
        #expect(try await send(page) == .unauthorized)
        #expect(try await send(bot, channel: "123456789012345699") == .unauthorized)
        #expect(try await people() == VoicePeopleStatus(source: .swiftBot))

        #expect(try await send(bot) == .noContent)
        #expect(try await wanted() == nil)
        let ana = DiscordPlayerMember(id: "123456789012345601", displayName: "Ana", username: nil)
        let ben = DiscordPlayerMember(id: "123456789012345602", displayName: "Ben B", username: "ben")
        #expect(try await people() == VoicePeopleStatus(source: .swiftBot, members: [ana, ben]))
        // The list is refreshed after an hour.
        #expect(try await publisher.swiftBotReplyTargets(key: key, guildID: "123456789012345680", channelID: "123456789012345681",
                                                         now: Date().addingTimeInterval(3_700)).membersWanted == true)

        try await fixture.scan(0, hearing: [voice([1, 0, 0])])
        let voiceID = try #require(await fixture.library().voices.first).id
        try await app.testing().test(.PATCH, "/api/v1/voices", headers: page,
            body: ByteBuffer(string: #"{"voiceIDs":["\#(voiceID)"],"discordUserID":"123456789012345602"}"#), afterResponse: {
                let saved = try #require(try $0.content.decode(VoiceLibrary.self).voices.first)
                #expect(saved.name == "Ben B" && saved.discord == ben)
            })
        try await app.testing().test(.PATCH, "/api/v1/voices", headers: page,
            body: ByteBuffer(string: #"{"voiceIDs":["\#(voiceID)"],"discordUserID":"123456789012345699"}"#), afterResponse: { #expect($0.status == .badRequest) })

        _ = try await publisher.updateFinalsRoster(players: ["Player#1234"], clubURL: nil)
        try await app.testing().test(.PATCH, "/api/v1/voices", headers: page,
            body: ByteBuffer(string: #"{"voiceIDs":["\#(voiceID)"],"embarkID":"Player#1234","discordUserID":"123456789012345602"}"#),
            afterResponse: { #expect($0.status == .ok) })
        let linked = try await people()
        #expect(linked.links.first?.member == ben)
        #expect(try await fixture.library().voices.first?.embarkID == "Player#1234")
        let recording = fixture.recordings[0].id
        let speakers = try await store.speakers(in: [recording], people: linked)
        #expect(speakers[recording]?.first?.name == "Ben B")
        #expect(speakers[recording]?.first?.segments == [ScanRange(start: 0, end: 40)])
        let card = MontagePlayerCard(name: "Player", embarkID: "Player#1234")
        #expect(try await publisher.cardsWithPlayerProfiles([card]).first??.discord?.displayName == "Ben B")
        try await store.undoVoiceAnswer()
        #expect(try await fixture.library().voices.first?.embarkID == nil)
        _ = try await publisher.updateFinalsRoster(players: [], clubURL: nil)

        // Unpairing removes the list. The tag the owner chose stays.
        try await publisher.revokeSwiftBotKey()
        #expect(try await people() == VoicePeopleStatus(source: nil))
        #expect(try await send(bot) == .unauthorized)
        #expect(try await fixture.library().voices.first?.discord == ben)
        try await app.asyncShutdown()
    } catch {
        try await app.asyncShutdown()
        throw error
    }
}

@Test func aParentPassesDiscordMembersToChildrenThatRecognizeVoices() async throws {
    let parent = try await VoiceFixture(), child = try await VoiceFixture()
    defer { for fixture in [parent, child] { try? FileManager.default.removeItem(at: fixture.root) } }
    let web = URL(fileURLWithPath: child.config.webRoot)
    let childHub = InstanceHub(store: child.store, storage: child.root, webRoot: web)
    _ = try await childHub.setRole(.child)
    let shareKey = try await childHub.rotateShareKey()
    let app = try await Application.make(.testing)
    do {
        try configure(app, configuration: child.config, store: child.store, ingestor: FolderIngestor(store: child.store, configuration: child.config),
                      worker: JobWorker(store: child.store) { _ in }, sharedInstances: childHub)
        // The parent reaches the child's real routes.
        let parentHub = InstanceHub(store: parent.store, storage: parent.root, webRoot: web, fetch: { request in
            let url = try #require(request.url)
            let headers: HTTPHeaders = ["Host": "127.0.0.1:8797", "Content-Type": "application/json",
                                        "Authorization": request.value(forHTTPHeaderField: "Authorization") ?? ""]
            let answer = try await app.testing().sendRequest(HTTPMethod(rawValue: request.httpMethod ?? "GET"), url.path, headers: headers,
                                                             body: request.httpBody.map { ByteBuffer(data: $0) } ?? ByteBuffer())
            return (Data(buffer: answer.body), try #require(HTTPURLResponse(url: url, statusCode: Int(answer.status.code), httpVersion: nil, headerFields: nil)))
        })
        _ = try await parentHub.setRole(.parent)
        let address = try #require(URL(string: "http://127.0.0.1:8797"))
        _ = try await parentHub.saveChild(name: "Child", address: address, key: shareKey)
        let childPublisher = DiscordPublisher(store: child.store, storage: child.root, webRoot: web, instances: childHub)
        let ana = DiscordPlayerMember(id: "123456789012345601", displayName: "Ana", username: "ana")
        let list = VoicePeople(checkedAt: Date(timeIntervalSince1970: 1_790_000_000), members: [ana])

        #expect(await !parentHub.sharePeople(list))
        #expect(try await childPublisher.voicePeople() == VoicePeopleStatus(source: .parent))
        try await child.store.updateVoiceSettings(.init(enabled: true))
        // A child that wants the list is reported even before the parent has one to send.
        #expect(await parentHub.sharePeople(nil))
        #expect(try await childPublisher.voicePeople().members.isEmpty)
        #expect(await parentHub.sharePeople(list))
        #expect(try await childPublisher.voicePeople() == VoicePeopleStatus(source: .parent, members: [ana]))
        #expect(try await childHub.peopleRequest().checkedAt == list.checkedAt)
        // Turning the feature off on the child removes the list there.
        try await child.store.updateVoiceSettings(.init(enabled: false))
        #expect(try await childPublisher.voicePeople().members.isEmpty)
        #expect(await !parentHub.sharePeople(list))
        // The routes need the child's share key, and older children that do not have them are skipped quietly.
        try await app.testing().test(.GET, "/api/v1/instance-share/library/people", headers: ["Host": "127.0.0.1:8797"],
                                     afterResponse: { #expect($0.status == .unauthorized) })
        try await app.testing().test(.POST, "/api/v1/instance-share/library/people", headers: ["Host": "127.0.0.1:8797"],
                                     afterResponse: { #expect($0.status == .unauthorized) })
        #expect(try await parent.store.diagnostics(area: .instances, reference: nil).isEmpty)
        try await app.asyncShutdown()
    } catch {
        try await app.asyncShutdown()
        throw error
    }
}
