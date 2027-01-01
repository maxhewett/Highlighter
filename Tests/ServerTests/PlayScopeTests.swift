import Foundation
import Testing
import Vapor
import VaporTesting
import JobEngine
import MediaEngine
import MediaIngestion
import ServerCore
import SharedModels
import StorageEngine

@Test func playScopeAlignsSeveralGamesWithoutOverwritingManualLinks() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try LibraryStore(path: root.appendingPathComponent("library.sqlite").path)
    let dashboard = try #require(URL(string: "http://playscope.fixture:3060"))
    let epoch = 1_800_000_000
    let answer = PlayScopeMatches { request in
        let url = try #require(request.url)
        #expect(url.path == "/api/finals" && request.value(forHTTPHeaderField: "Authorization") == nil)
        // Synthetic PC intervals differ from the provider's round boundaries.
        let payload = """
        {"on":true,"player":"Fixture#0042","syncing":false,"error":"","rounds":[
        {"id":"pc-1","pc":"Test PC","start":\(epoch + 5),"end":\(epoch + 95),"map":"Kyoto",
         "round_timing":{"version":1,"id":"r1","match":"m1","start":\(epoch),"end":\(epoch + 100),"overlap":1,"mode":"Ranked"}},
        {"id":"pc-2","pc":"Test PC","start":\(epoch + 120),"end":\(epoch + 220),"map":"Bernal",
         "round_timing":{"version":1,"id":"r2","match":"m2","start":\(epoch + 120),"end":\(epoch + 220),"overlap":1,"mode":"QuickCash"}}
        ]}
        """
        return (Data(payload.utf8), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
    }
    #expect(try await answer.check(dashboard: dashboard).syncFailed == false)
    let hub = InstanceHub(store: store, storage: root, webRoot: root.appendingPathComponent("web"), playScope: answer)
    var recording = Recording(path: root.appendingPathComponent("fixture.mp4").path,
                              folder: WatchedFolder(id: "fixture", path: root.path), fingerprint: "fixture", fileSize: 1,
                              modified: Double(epoch + 220))
    recording.state = .ready
    recording.metadata = MediaMetadata(duration: 220, width: 1280, height: 720, frameRate: 30, codec: "synthetic")
    try await store.insert(recording)
    func cue(_ time: Double, _ player: String) -> HUDCue {
        var cue = HUDCue(kind: .elimination, timestamp: time, evidence: "fixture", ocrConfidence: 1,
                         perspective: .firstPerson, player: player)
        cue.samples = 2
        return cue
    }
    let cues = [cue(40, "Fixture"), cue(170, "Fixture")]
    _ = try await store.updatePlayScopeSettings(.init(dashboardURL: dashboard, automatic: false))
    #expect(try await hub.matchTimeline(recording: recording, cues: cues).isEmpty)
    _ = try await store.updatePlayScopeSettings(.init(dashboardURL: dashboard, automatic: true))
    let spans = try await hub.matchTimeline(recording: recording, cues: cues)
    #expect(spans.map(\.id) == ["m1", "m2"])
    #expect(spans.map(\.range) == [.init(start: 0, end: 100), .init(start: 120, end: 220)])
    #expect(spans.first?.rounds.first?.id == "r1" && spans.first?.playScopePC == "Test PC")
    let sample = GameRecordingSample(recording: recording, playerNames: ["Fixture"], perspectives: spans,
                                     confirmedMatchID: nil, ranks: [])
    let library = GameLibrary.assemble(local: .init(matches: [], recordings: [sample]), children: [], warnings: [])
    #expect(library.games.map(\.id) == ["m2", "m1"])
    #expect(library.games.last?.perspectives.first?.evidence == .playScope)
    #expect(library.games.last?.maps == ["Kyoto"])
    #expect(library.games.last?.players.first?.matchRank == nil)
    #expect(try await hub.matchTimeline(recording: recording, cues: [cue(40, "Other")]).isEmpty)
    #expect(try await hub.matchTimeline(recording: recording, cues: cues, player: "Fixture#1111").isEmpty)
    var ambiguous = recording
    ambiguous.sourceModified = Double(epoch + 110)
    ambiguous.metadata = MediaMetadata(duration: 100, width: 1280, height: 720, frameRate: 30, codec: "synthetic")
    #expect(try await hub.matchTimeline(recording: ambiguous, cues: [cue(40, "Fixture")]).isEmpty)
    #expect(try await store.recordingPlayScopeRound(recording.id) == nil)
    _ = try await store.linkMatch(.init(embarkID: "Fixture#0042", map: "Manual"), to: recording.id)
    #expect(try await hub.matchTimeline(recording: recording, cues: cues).isEmpty)
}

@Test func playScopeRoundAndExactFinalsMatchCanBeLinkedFromARoutedAddress() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appendingPathComponent("library.sqlite").path
    let store = try LibraryStore(path: database)
    var config = ServerConfiguration()
    config.storagePath = root.path
    let web = root.appendingPathComponent("web")
    config.webRoot = web.path
    let start = try Date.ISO8601FormatStyle().parse("2026-12-06T08:55:00Z")
    let epoch = Int(start.timeIntervalSince1970)
    let roundID = "\(epoch)~Fixture PC #2"
    let redactedID = "\(epoch + 20)"
    let answer = PlayScopeMatches { request in
        let url = try #require(request.url)
        #expect(url.host == "playscope.fixture" && url.port == 3060 && url.path == "/api/finals")
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map(\.name) == ["days"])
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "api-key") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        // Synthetic PlayScope dashboard payload. Older untagged recording IDs are JSON integers.
        let result = """
        {"on":true,"player":"Fixture#0042","synced":\(epoch),"syncing":false,"error":null,"matches":2,"rounds":[
          {"id":"\(roundID)","start":\(epoch),"end":\(epoch + 120),"pc":"Fixture PC #2","map":"Fixture arena",
           "mode":"Ranked","round_no":2,"match":"ranked-fixture+one","fps":165.5,"low":92,
           "latency":9.2,"lost":0,"region":"ignored-region"},
          {"id":\(redactedID),"start":\(epoch + 20),"end":\(epoch + 50),"pc":"Fixture PC",
           "map":"Fixture arena","match":"redacted-fixture","fps":null},
          {"id":\(epoch - 800),"start":\(epoch - 800),"end":\(epoch - 600),"pc":"Different time"}
        ]}
        """
        return (Data(result.utf8), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
    }
    let finals = ArenyzeMatches(storage: root, webRoot: web, environmentKey: "ftk_fixture", service: .finalsID) { request in
        let url = try #require(request.url)
        #expect(url.host == "api.finals.id")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer ftk_fixture")
        #expect(url.absoluteString.contains("/Fixture%230042/matches/"))
        // Synthetic exact-match responses. The redacted match exposes only its public fields.
        let result: String
        if url.path.hasSuffix("/redacted-fixture") {
            result = #"{"matchId":"redacted-fixture","mode":"ranked","private":true}"#
        } else {
            #expect(url.absoluteString.hasSuffix("/ranked-fixture%2Bone"))
            result = """
            {"matchId":"ranked-fixture+one","mode":"ranked","gameMode":"Ranked","kills":8,"deaths":2,
             "startedAt":"2026-12-06T08:50:00Z","endedAt":"2026-12-06T08:57:00Z",
             "rounds":[{"map":"Fixture arena"}],"tournament":{"live":false,"bracketAvailable":true,"rsDelta":220}}
            """
        }
        return (Data(result.utf8), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
    }
    var recording = Recording(path: root.appendingPathComponent("fixture.mp4").path,
                              folder: WatchedFolder(id: "fixture", path: root.path), fingerprint: "fixture", fileSize: 1,
                              modified: start.timeIntervalSince1970)
    try await store.insert(recording)
    recording.state = .ready
    recording.metadata = MediaMetadata(duration: 125, width: 1280, height: 720, frameRate: 30, codec: "synthetic",
                                       creationDate: start.addingTimeInterval(120))
    try await store.save(recording)
    let id = recording.id
    let matchPath = "/api/v1/recordings/\(id)/match"
    let playScopePath = matchPath + "/playscope"
    let settingsPath = "/api/v1/settings/playscope"
    let headers: HTTPHeaders = ["Host": "10.36.4.8:8798", "Origin": "http://10.36.4.8:8798", "Content-Type": "application/json"]
    let phone = try PhoneAccess(settings: .init(address: "auto", port: 8798), webRoot: config.webRoot,
                                addresses: ["192.168.2.8", "10.36.4.8"])
    let app = try await Application.make(.testing)
    do {
        try configure(app, configuration: config, store: store, ingestor: FolderIngestor(store: store, configuration: config),
                      worker: JobWorker(store: store) { _ in }, phone: phone, finalsLookup: finals, playScopeLookup: answer)
        let invalidAddress = ByteBuffer(string: #"{"dashboardURL":"http://user@playscope.fixture:3060/api/finals"}"#)
        try await app.testing().test(.PUT, settingsPath, headers: headers, body: invalidAddress, afterResponse: {
            #expect($0.status == .badRequest)
        })
        let address = ByteBuffer(string: #"{"dashboardURL":"http://playscope.fixture:3060/"}"#)
        try await app.testing().test(.PUT, settingsPath, headers: headers, body: address, afterResponse: {
            let settings = try $0.content.decode(PlayScopeSettings.self)
            #expect(settings.dashboardURL?.absoluteString == "http://playscope.fixture:3060")
        })
        try await app.testing().test(.POST, settingsPath + "/check", headers: headers, afterResponse: {
            let connection = try $0.content.decode(PlayScopeConnection.self)
            #expect(connection.finalsConnected && connection.embarkID == "Fixture#0042")
        })
        try await app.testing().test(.POST, playScopePath + "/lookup", headers: headers, afterResponse: {
            let candidates = try $0.content.decode([PlayScopeCandidate].self)
            let best = try #require(candidates.first)
            #expect(candidates.map(\.round.id) == [roundID, redactedID])
            #expect(best.timing.overlapSeconds == 120 && best.timing.assumedCaptureEdge == .end)
            #expect(best.round.averageFPS == 165.5 && best.round.pcLatencyMS == 9.2 && best.round.lostPackets == 0)
            #expect(best.round.url.absoluteString.hasSuffix("#/match/\(epoch)~Fixture%20PC%20%232"))
            #expect(!$0.body.string.contains("ignored-region"))
        })
        #expect(try await store.recordingPlayScopeRound(id) == nil)
        let redactedBody = ByteBuffer(string: #"{"id":"\#(redactedID)"}"#)
        try await app.testing().test(.PUT, playScopePath, headers: headers, body: redactedBody, afterResponse: {
            #expect($0.status == .ok)
        })
        try await app.testing().test(.POST, playScopePath + "/finals-id", headers: headers, body: redactedBody, afterResponse: {
            #expect($0.status == .notFound)
        })
        #expect(try await store.recordingMatch(id) == nil)
        #expect(try await store.recordingPlayScopeRound(id)?.id == redactedID)
        let link = ByteBuffer(string: #"{"id":"\#(roundID)"}"#)
        try await app.testing().test(.PUT, playScopePath, headers: headers, body: link, afterResponse: {
            #expect($0.status == .ok)
        })
        _ = try await store.linkMatch(MatchSnapshot(embarkID: "Fixture#0001"), to: id)
        try await app.testing().test(.POST, playScopePath + "/finals-id", headers: headers, body: link, afterResponse: {
            #expect($0.status == .conflict)
        })
        try await store.unlinkMatch(from: id)
        try await app.testing().test(.POST, playScopePath + "/finals-id", headers: headers, body: link, afterResponse: {
            let match = try $0.content.decode(MatchSnapshot.self)
            #expect(match.providerMatchID == "ranked-fixture+one" && match.embarkID == "Fixture#0042")
            #expect(match.stats.eliminations == 8 && match.rankedScoreDelta == 220)
        })
        let reopened = try LibraryStore(path: database)
        #expect(try await reopened.recordingPlayScopeRound(id)?.id == roundID)
        #expect(try await reopened.recordingMatch(id)?.rankedScoreDelta == 220)
        try await app.testing().test(.GET, matchPath, headers: headers, afterResponse: {
            let review = try $0.content.decode(MatchReview.self)
            #expect(review.playScopeAvailable == true && review.playScopeRound?.id == roundID)
            #expect(review.linkedMatch?.providerMatchID == "ranked-fixture+one")
        })
        try await app.testing().test(.DELETE, playScopePath, headers: headers, afterResponse: {
            #expect($0.status == .noContent)
        })
        #expect(try await reopened.recordingPlayScopeRound(id) == nil)
        #expect(try await reopened.recordingMatch(id)?.rankedScoreDelta == 220)
        try await app.asyncShutdown()
    } catch {
        try await app.asyncShutdown()
        throw error
    }
}

@Test func finalsHistoryUsesTheRecordingDateAndTheEncodedCursor() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let client = ArenyzeMatches(storage: root, webRoot: root.appendingPathComponent("web"), environmentKey: "ftk_fixture",
                                service: .finalsID) { request in
        let url = try #require(request.url)
        var address = "https://api.finals.id/v1/profiles/Fixture%230042/matches?limit=25&season=lifetime"
        // Synthetic finals.id pages with a recent match and an older recording's match.
        let result: String
        if url.query?.contains("cursor=") == true {
            address += "&cursor=page%2B%2F%3D"
            result = """
            {"results":[{"matchId":"older-recording","mode":"quickcash","gameMode":"QuickCash",
             "startedAt":"2026-06-18T09:05:00Z","endedAt":"2026-06-18T09:14:00Z"}]}
            """
        } else {
            result = """
            {"results":[{"matchId":"recent","mode":"quickcash","gameMode":"QuickCash",
             "startedAt":"2026-12-05T18:00:00Z","endedAt":"2026-12-05T18:04:00Z"}],
             "nextCursor":"page+/="}
            """
        }
        #expect(url.absoluteString == address)
        return (Data(result.utf8), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
    }
    let date = try Date.ISO8601FormatStyle().parse("2026-06-18T09:12:00Z")
    var recording = Recording(path: "/fixture.mp4", folder: WatchedFolder(id: "fixture", path: "/"), fingerprint: "fixture",
                              fileSize: 1, modified: date.timeIntervalSince1970)
    recording.metadata = MediaMetadata(duration: 300, width: 1280, height: 720, frameRate: 30, codec: "synthetic")
    let clock = RecordingMatchClock(recording: recording)
    let matches = try await client.recent(for: "Fixture#0042", covering: clock)
    let best = try #require(MatchCandidate.ranked(matches, using: clock).first)
    #expect(matches.count == 2)
    #expect(best.match.providerMatchID == "older-recording")
    #expect(best.timing?.overlapSeconds == 300)
}
