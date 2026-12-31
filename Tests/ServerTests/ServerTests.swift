import AVFoundation
import Foundation
import ImageIO
import Testing
import Vapor
import VaporTesting
import ServerCore
import SharedModels
import StorageEngine
import MediaIngestion
import JobEngine
@testable import MediaEngine

@Test func codexCoachingUsageUsesTheCompletedTurnReceipt() throws {
    let synthetic = """
    {"type":"thread.started","thread_id":"fixture"}
    {"type":"turn.completed","usage":{"input_tokens":3210,"cached_input_tokens":512,"output_tokens":487}}
    """
    let usage = try #require(ExternalCoachingPipeline.usage(in: synthetic))
    #expect(usage.input == 3210 && usage.output == 487 && usage.cached == 512)
    #expect(ExternalCoachingPipeline.usage(in: #"{"type":"turn.failed"}"#) == nil)
}

@Test func coachingNarrationExpandsTimingWithoutChangingWeaponNames() {
    let spoken = CoachingNarrationText.spoken("At 0:05, wait 5s or 2–3s, then reset after 500ms. At 1m 5s, keep 1s of cover. M11 and XP-54. 2x HP and RS.")
    #expect(spoken == "At 5 seconds, wait 5 seconds or 2 to 3 seconds, then reset after 500 milliseconds. At 1 minute and 5 seconds, keep 1 second of cover. M11 and XP-54. 2 times health points and rank score.")
    #expect(CoachingNarrationText.spoken(spoken) == spoken)
    #expect(CoachingNarrationText.spoken("At 29.00 seconds, health 17/250 from firstPerson. At 1:17.") == "At 29 seconds, health 17 out of 250 from first person. At 1 minute and 17 seconds.")
}

@Test func narratedCoachingUsesVerifiedLeadInAndDropsUnverifiedChapters() throws {
    let source = Recording(path: "/tmp/fixture.mp4", folder: WatchedFolder(id: "fixture", path: "/tmp"), fingerprint: "synthetic", fileSize: 1, modified: 1)
    let analysis = ReelReport(jobID: UUID(), recordingID: source.id, sourceFingerprint: source.fingerprint,
        detector: "synthetic", detectorVersion: 1, range: .init(start: 0, end: 20), decodedFrames: 1, sampledFrames: 1,
        scanSeconds: 1, cues: [], segments: [], artifact: nil)
    let safe = CoachingChapter(candidate: .init(time: 5, kind: .death, evidence: [], frameTimes: [1, 2, 4]), reviewedFrames: [1, 2, 4],
        observation: "At 4s the player is alive.", recommendation: "Reset for 2s.", uncertainty: "Cause unclear.")
    let spectator = CoachingChapter(candidate: .init(time: 12, kind: .positive, evidence: [], frameTimes: [12]), reviewedFrames: [12],
        observation: "Spectator fixture.", recommendation: "Review", uncertainty: "Unknown")
    let review = CoachingReview(jobID: UUID(), recording: source, analysis: analysis, chapters: [safe, spectator],
        summary: "Synthetic", strengths: [], priorities: [], practice: [], previousReviews: 0)
    let video = try CoachingVideoPlanner.chapters(for: review, sourceDuration: 20, verifiedRanges: [5: .init(start: 1, end: 4.8)])
    #expect(video.count == 1 && video[0].sourceRange.end == 4.8 && video[0].anchor == 4)
    #expect(video[0].narration.contains("4 seconds") && video[0].narration.contains("2 seconds"))
    #expect(throws: PlatformError.self) { _ = try CoachingVideoPlanner.chapters(for: review, sourceDuration: 20, verifiedRanges: [:]) }
}

@Test func deletingHighlightsCanReprocessOrPersistentlySkipTheRecording() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    let captures = root.appendingPathComponent("captures")
    let exports = root.appendingPathComponent("exports")
    try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = Data("synthetic highlight transport fixture".utf8)
    let original = captures.appendingPathComponent("recording.mp4")
    try fixture.write(to: original)
    let modified = try #require(original.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
    let folder = WatchedFolder(id: "fixture", path: captures.path)
    var config = ServerConfiguration()
    config.storagePath = root.path
    config.webRoot = root.appendingPathComponent("web").path
    config.watchedFolders = [folder]
    let database = root.appendingPathComponent("library.sqlite").path
    let store = try LibraryStore(path: database)
    var source = Recording(path: original.path, folder: folder, fingerprint: "fixture", fileSize: Int64(fixture.count),
                           modified: modified.timeIntervalSince1970)
    try await store.insert(source)
    let importJob = try #require(await store.claimNext())
    source.state = .ready
    source.metadata = MediaMetadata(duration: 30, width: 320, height: 180, frameRate: 30, codec: "avc1")
    try await store.finishImport(source, jobID: importJob.id, automaticHighlights: false)
    let recordingID = source.id
    let range = ScanRange(start: 3, end: 18)
    let originalJob = try await store.enqueueReel(recordingID: recordingID, range: range)

    func complete(_ job: PersistentJob) async throws -> URL {
        let export = exports.appendingPathComponent(ReelReport.filename(jobID: job.id))
        try fixture.write(to: export)
        let artifact = ReelArtifact(duration: 6, width: 320, height: 180, videoCodec: "avc1", audioTracks: 0,
                                    fileSize: Int64(fixture.count))
        var elimination = HUDCue(kind: .elimination, timestamp: 5, evidence: "Synthetic banner fixture", ocrConfidence: 0.9,
                                 perspective: .firstPerson, player: "Fixture")
        elimination.samples = 2
        let prompt = HUDCue(kind: .revivePrompt, timestamp: 8, evidence: "Synthetic prompt fixture", ocrConfidence: 0.9)
        try await store.completeReel(ReelReport(jobID: job.id, recordingID: recordingID, sourceFingerprint: "fixture",
            detector: "synthetic", detectorVersion: 1, range: range, decodedFrames: 0, sampledFrames: 0,
            scanSeconds: 0, cues: [elimination, prompt], segments: [], artifact: artifact))
        return export
    }

    _ = try await store.claimNext()
    let firstExport = try await complete(originalJob)
    let selection = HighlightSelection(minimumEvents: 3, windowSeconds: 10)
    _ = try await store.updateHighlightSelection(selection)
    let app = try await Application.make(.testing)
    let worker = JobWorker(store: store) { _ in }
    let ingestor = FolderIngestor(store: store, configuration: config)
    let headers: HTTPHeaders = ["Host": "127.0.0.1:8797", "Content-Type": "application/json"]
    let recordingRoute = "/api/v1/recordings/\(recordingID)"
    let first = "/api/v1/reels/\(originalJob.id)"
    do {
        try configure(app, configuration: config, store: store, ingestor: ingestor, worker: worker)
        try await app.testing().test(.DELETE, "\(first)?after=bad", headers: headers, afterResponse: {
            #expect($0.status == .badRequest)
        })
        for _ in 0..<2 {
            try await app.testing().test(.DELETE, "\(first)?after=reprocess", headers: headers, afterResponse: {
                #expect($0.status == .noContent)
            })
        }
        try await app.testing().test(.GET, "\(first)/video", headers: headers, afterResponse: { #expect($0.status == .notFound) })
        try await app.testing().test(.GET, "\(recordingRoute)/events", headers: headers, afterResponse: {
            #expect($0.status == .ok)
            let timeline = try $0.content.decode(RecordingTimeline.self)
            #expect(timeline.range == range)
            #expect(timeline.markers.map(\.kind) == [.elimination])
            #expect(timeline.markers.map(\.time) == [5])
        })
        #expect(try await store.recording(recordingID)?.detectedEliminations == nil)
        #expect(try Data(contentsOf: firstExport) == fixture)
        #expect(try await store.reel(originalJob.id) != nil)
        let reprocess = try #require(await store.claimNext())
        #expect(reprocess.analysisSourceID == originalJob.id && reprocess.scanRange == range)
        #expect(reprocess.highlightSelection == selection)
        let second = "/api/v1/reels/\(reprocess.id)"
        try await app.testing().test(.PUT, "\(recordingRoute)/highlight-processing", headers: headers,
                                     body: ByteBuffer(string: #"{"skipped":true}"#), afterResponse: {
            #expect($0.status == .conflict)
        })
        let secondExport = try await complete(reprocess)
        let queued = try await store.enqueueReel(recordingID: recordingID, range: nil, rescan: true)
        try await app.testing().test(.DELETE, "\(second)?after=skip", headers: headers, afterResponse: {
            #expect($0.status == .noContent)
        })
        #expect(try await store.job(queued.id)?.state == .cancelled)
        #expect(try await store.claimNext() == nil)
        #expect(try Data(contentsOf: secondExport) == fixture)
        let reopened = try LibraryStore(path: database)
        #expect(try await reopened.recording(recordingID)?.highlightProcessingSkipped == true)
        try await app.testing().test(.POST, "\(recordingRoute)/reels", headers: headers, afterResponse: {
            #expect($0.status == .badRequest)
        })
        try await app.testing().test(.POST, "/api/v1/jobs/\(queued.id)/retry", headers: headers, afterResponse: {
            #expect($0.status == .conflict)
        })
        try await app.testing().test(.GET, "\(recordingRoute)/stream", headers: ["Host": "127.0.0.1:8797", "Range": "bytes=0-7"],
                                     afterResponse: {
            #expect($0.status == .partialContent)
            #expect(Array($0.body.readableBytesView) == Array(fixture.prefix(8)))
        })
        try await app.testing().test(.PUT, "\(recordingRoute)/highlight-processing", headers: headers,
                                     body: ByteBuffer(string: #"{"skipped":false}"#), afterResponse: {
            #expect($0.status == .ok)
            let resumed = try $0.content.decode(Recording.self)
            #expect(resumed.highlightProcessingSkipped != true)
        })
        #expect(try await reopened.recording(recordingID)?.highlightProcessingSkipped != true)
        try await app.testing().test(.POST, "\(recordingRoute)/reels", headers: headers, afterResponse: { #expect($0.status == .ok) })
        try await app.asyncShutdown()
    } catch {
        try await app.asyncShutdown()
        throw error
    }
}

@Test func webWatchFolderPersistsAndPausedRecordingsStillStream() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let storage = root.appendingPathComponent("storage")
    let captures = root.appendingPathComponent("captures")
    let nested = captures.appendingPathComponent("session")
    for directory in [storage, nested] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    let payload = Data("synthetic transport fixture".utf8)
    let sample = nested.appendingPathComponent("fixture.mp4")
    try payload.write(to: sample)
    var config = ServerConfiguration()
    config.storagePath = storage.path
    config.webRoot = root.appendingPathComponent("web").path
    config.stabilitySeconds = 1
    let database = storage.appendingPathComponent("library.sqlite").path
    let store = try LibraryStore(path: database)
    let ingestor = FolderIngestor(store: store, configuration: config)
    let app = try await Application.make(.testing)
    let worker = JobWorker(store: store) { _ in }
    let host: HTTPHeaders = ["Host": "127.0.0.1:8797", "Content-Type": "application/json"]
    let value = AddWatchedFolder(path: captures.path, game: "other", player: "Fixture player", includeSubfolders: false)
    let body = ByteBuffer(bytes: try JSONCoding.encoder().encode(value))
    do {
        try configure(app, configuration: config, store: store, ingestor: ingestor, worker: worker)
        try await app.testing().test(.POST, "/api/v1/folders",
                                     headers: ["Host": "127.0.0.1:8797", "Origin": "https://example.com", "Content-Type": "application/json"],
                                     body: body, afterResponse: { #expect($0.status == .forbidden) })
        try await app.testing().test(.POST, "/api/v1/folders", headers: host, body: body, afterResponse: {
            #expect($0.status == .ok)
        })
        try await app.testing().test(.POST, "/api/v1/folders", headers: host, body: body, afterResponse: {
            #expect($0.status == .badRequest)
        })
        let watched = try #require(await ingestor.folders().first)
        #expect(watched.path == captures.resolvingSymlinksInPath().path)
        #expect(watched.includeSubfolders == false)
        let clockStart = Date()
        await ingestor.scan(now: clockStart.addingTimeInterval(2))
        await ingestor.scan(now: clockStart.addingTimeInterval(4))
        #expect(try await store.recordings().isEmpty)
        try await app.testing().test(.POST, "/api/v1/folders/\(watched.id)/subfolders", headers: host,
                                     body: ByteBuffer(string: #"{"includeSubfolders":true}"#), afterResponse: {
            #expect($0.status == .ok)
        })
        var imported: Recording?
        for index in 0..<40 {
            await ingestor.scan(now: clockStart.addingTimeInterval(Double(index) * 2 + 6))
            imported = try await store.recordings().first
            if imported != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let recording = try #require(imported)
        #expect(recording.folderID == watched.id)
        #expect(recording.player == "Fixture player")
        try await app.testing().test(.POST, "/api/v1/folders/\(watched.id)/pause", headers: host,
                                     body: ByteBuffer(string: #"{"paused":true}"#), afterResponse: { response in
            #expect(response.status == .ok)
            let monitor = try response.content.decode(FolderMonitor.self)
            #expect(monitor.folders.first?.state == .paused)
        })
        let reopened = try LibraryStore(path: database)
        let savedFolder = try await reopened.watchedFolders(configured: []).first
        #expect(savedFolder?.paused == true)
        #expect(savedFolder?.includeSubfolders == true)
        let later = nested.appendingPathComponent("later.mp4")
        try Data("different synthetic payload".utf8).write(to: later)
        await ingestor.scan(now: Date().addingTimeInterval(10))
        #expect(try await store.recordings().count == 1)
        try await app.testing().test(.GET, "/api/v1/recordings/\(recording.id)/stream",
                                     headers: ["Host": "127.0.0.1:8797", "Range": "bytes=0-8"], afterResponse: {
            #expect($0.status == .partialContent)
            #expect(Array($0.body.readableBytesView) == Array(payload.prefix(9)))
        })
        await ingestor.stopNotifications()
        try await app.asyncShutdown()
    } catch {
        await ingestor.stopNotifications()
        try await app.asyncShutdown()
        throw error
    }
}

@Test func clipDestinationsRetainPublishedLocationsAndExcludeRenamedCopies() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let storage = root.appendingPathComponent("storage")
    let managed = storage.appendingPathComponent("exports")
    let captures = root.appendingPathComponent("captures")
    let custom = root.appendingPathComponent("custom")
    let web = root.appendingPathComponent("web")
    for directory in [managed, captures, custom, web] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    let database = storage.appendingPathComponent("library.sqlite").path
    let store = try LibraryStore(path: database)
    let outputs = ClipOutputs(store: store, storage: storage, webRoot: web)
    let request = DailyMontageRequest(day: "2026-12-04", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                      transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 45)
    let clip = MontageClip(recordingID: UUID(), sourceFingerprint: "fixture", sourceReelID: UUID(), recordingTitle: "Fixture",
                           start: 0, end: 1)
    let plan = DailyMontagePlan(request: request, clips: [clip])
    let job = try await store.enqueueMontage(plan)
    #expect(try await store.claimNext()?.id == job.id)
    let source = captures.appendingPathComponent("source.mp4")
    let fixture = Data("synthetic export bytes".utf8)
    let rendered = ReelArtifact(duration: 1, width: 320, height: 180, videoCodec: "synthetic", audioTracks: 0,
                                fileSize: Int64(fixture.count))
    let local = try outputs.beginRender(job.id)
    try fixture.write(to: local)
    let checkpoint = try await outputs.retainRender(rendered, jobID: job.id, title: "Fixture clip", sources: [source])
    let destination = try await outputs.destination(jobID: job.id, checkpoint: checkpoint)
    #expect(destination.deletingLastPathComponent().path == captures.appendingPathComponent("Highlighter Clips").path)

    // Exercise the SMB fallback with an existing file. It must fail without overwriting it.
    let existing = Data("original fixture at export path".utf8)
    try existing.write(to: destination)
    await #expect(throws: PlatformError.self) {
        _ = try await outputs.publish(checkpoint, jobID: job.id, exclusiveRename: false)
    }
    #expect(try Data(contentsOf: destination) == existing)
    #expect(try Data(contentsOf: local) == fixture)
    var failed = try #require(await store.job(job.id))
    failed.state = .failed
    try await store.save(failed)

    let reopened = try LibraryStore(path: database)
    let reopenedOutputs = ClipOutputs(store: reopened, storage: storage, webRoot: web)
    #expect(try await reopened.job(job.id)?.renderReady == true)
    try await reopened.retry(job.id)
    #expect(try await reopened.claimNext()?.id == job.id)
    let saved = try #require(await reopened.renderCheckpoint(job.id))
    _ = try await reopenedOutputs.update(ClipExportSettings(destination: .alongside))
    let artifact = try await reopenedOutputs.publish(saved, jobID: job.id, exclusiveRename: false)
    let published = try #require(artifact.savedPath)
    #expect(URL(fileURLWithPath: published).deletingLastPathComponent().path == captures.path)
    #expect(try Data(contentsOf: URL(fileURLWithPath: published)) == fixture)
    #expect(try await reopenedOutputs.publish(saved, jobID: job.id).savedPath == published)
    try await reopened.completeMontage(MontageReport(jobID: job.id, plan: plan, artifact: artifact))
    reopenedOutputs.discardRender(job.id)
    #expect(try await reopened.renderCheckpoint(job.id) == nil)
    #expect(!FileManager.default.fileExists(atPath: local.path))

    let mixed = ReelRenderCheckpoint(artifact: rendered, fingerprint: checkpoint.fingerprint,
                                     sourceFolders: [captures.path, custom.path], title: "Fixture day", reel: nil)
    let daily = try await reopenedOutputs.destination(jobID: UUID(), checkpoint: mixed)
    #expect(daily.deletingLastPathComponent().path == managed.path)
    await #expect(throws: PlatformError.self) {
        _ = try await reopenedOutputs.update(ClipExportSettings(destination: .custom, customPath: web.path))
    }
    _ = try await reopenedOutputs.update(ClipExportSettings(destination: .custom, customPath: custom.path))
    let elsewhere = try await reopenedOutputs.destination(jobID: UUID(), checkpoint: mixed)
    #expect(elsewhere.deletingLastPathComponent().path == custom.path)
    #expect(try await reopened.clipExportSettings() == ClipExportSettings(destination: .custom, customPath: custom.path))
    #expect(try await reopenedOutputs.locate(jobID: job.id, size: artifact.fileSize).url.path == published)

    let publishedURL = URL(fileURLWithPath: published)
    let oldTime = try #require(await reopened.publishedClip(job.id)?.modified)
    let newTime = Date(timeIntervalSince1970: oldTime + 6)
    try FileManager.default.setAttributes([.modificationDate: newTime], ofItemAtPath: published)
    let actual = try ClipOutputs.signature(publishedURL).modified
    var config = ServerConfiguration()
    config.storagePath = storage.path
    config.webRoot = web.path
    let app = try await Application.make(.testing)
    let stream = "/api/v1/montages/\(job.id)/video"
    do {
        try configure(app, configuration: config, store: reopened,
                      ingestor: FolderIngestor(store: reopened, configuration: config),
                      worker: JobWorker(store: reopened) { _ in }, sharedOutputs: reopenedOutputs)
        try await app.testing().test(.HEAD, stream, headers: ["Host":"127.0.0.1:8797"]) {
            #expect($0.status == .ok)
            #expect($0.headers.first(name: .contentLength) == String(fixture.count))
        }
        #expect(try await reopened.publishedClip(job.id)?.modified == actual)
        try await app.testing().test(.GET, stream, headers: ["Host":"127.0.0.1:8797", "Range":"bytes=1-4"]) {
            #expect($0.status == .partialContent)
            #expect(Array($0.body.readableBytesView) == Array(fixture[1...4]))
        }
        try await app.asyncShutdown()
    } catch {
        try await app.asyncShutdown()
        throw error
    }

    let watch = WatchedFolder(id: "export-fixture", path: captures.path)
    let copied = Recording(path: captures.appendingPathComponent("renamed.mp4").path, folder: watch,
                           fingerprint: try MediaFingerprint.sha256(URL(fileURLWithPath: published)), fileSize: artifact.fileSize, modified: 1)
    try await reopened.importFromWatch(copied, configured: [watch])
    #expect(try await reopened.recordings().isEmpty)
    try Data(repeating: 0, count: fixture.count).write(to: publishedURL)
    try FileManager.default.setAttributes([.modificationDate: newTime.addingTimeInterval(10)], ofItemAtPath: published)
    await #expect(throws: PlatformError.self) {
        _ = try await reopenedOutputs.locate(jobID: job.id, size: artifact.fileSize)
    }
}

@Test func calibrationDraftsPersistAndInspectionRequiresAnAuthorizedSource() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appendingPathComponent("library.sqlite").path
    let store = try LibraryStore(path: database)
    var config = ServerConfiguration()
    config.storagePath = root.path
    config.webRoot = root.appendingPathComponent("web").path
    var recording = Recording(path: root.appendingPathComponent("synthetic-fixture.mp4").path,
                              folder: WatchedFolder(id: "unconfigured", path: root.path),
                              fingerprint: "synthetic", fileSize: 1, modified: 1)
    try await store.insert(recording)
    recording.state = .ready
    recording.metadata = MediaMetadata(duration: 4, width: 1280, height: 720, frameRate: 30, codec: "synthetic")
    try await store.save(recording)
    let app = try await Application.make(.testing)
    let host: HTTPHeaders = ["Host": "127.0.0.1:8797", "Content-Type": "application/json"]
    let profiles = "/api/v1/calibration/profiles"
    let inspect = "/api/v1/calibration/recordings/\(recording.id)/inspect"
    let region = HUDRegion(id: "fixture", x: 0.2, y: 0.2, width: 0.3, height: 0.3)
    var draft = HUDProfile(id: "synthetic-draft", regions: [region])
    func json(_ value: some Encodable) throws -> ByteBuffer {
        ByteBuffer(bytes: try JSONCoding.encoder().encode(value))
    }
    do {
        try configure(app, configuration: config, store: store, ingestor: FolderIngestor(store: store, configuration: config),
                      worker: JobWorker(store: store) { _ in })
        try await app.testing().test(.POST, profiles + "/validate", headers: host, body: json(draft), afterResponse: {
            #expect($0.status == .ok)
        })
        #expect(try await store.hudProfiles().isEmpty)
        try await app.testing().test(.POST, profiles, headers: host, body: json(draft), afterResponse: {
            #expect($0.status == .ok)
        })
        draft.calibrated = true
        try await app.testing().test(.POST, profiles, headers: host, body: json(draft), afterResponse: {
            #expect($0.status == .badRequest)
        })
        let reopened = try LibraryStore(path: database)
        let saved = try #require(await reopened.hudProfiles().first)
        #expect(!saved.calibrated)
        #expect(saved.regions == [region])
        try await app.testing().test(.POST, inspect, headers: host, body: json(HUDInspectionRequest(time: 4)), afterResponse: {
            #expect($0.status == .badRequest)
        })
        let invalid = HUDRegion(id: "fixture", x: 0.9, y: 0.2, width: 0.3, height: 0.3)
        try await app.testing().test(.POST, inspect, headers: host, body: json(HUDInspectionRequest(time: 1, region: invalid)),
                                     afterResponse: { #expect($0.status == .badRequest) })
        try await app.testing().test(.POST, inspect, headers: host, body: json(HUDInspectionRequest(time: 1)), afterResponse: {
            #expect($0.status == .conflict)
        })
        try await app.asyncShutdown()
    } catch {
        try await app.asyncShutdown()
        throw error
    }
}

@Test func finalsIDKeyStaysPrivateAndFeedsMatchAndRankLookups() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try LibraryStore(path: root.appendingPathComponent("library.sqlite").path)
    var config = ServerConfiguration()
    config.storagePath = root.path
    let web = root.appendingPathComponent("web")
    config.webRoot = web.path
    let client = ArenyzeMatches(storage: root, webRoot: web, environmentKey: nil, service: .finalsID) { request in
        let url = try #require(request.url)
        #expect(url.host == "api.finals.id")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer ftk_synthetic")
        #expect(request.value(forHTTPHeaderField: "api-key") == nil)
        let result: String
        if url.path == "/v1/me" {
            result = #"{"username":"Fixture#0042","discord":{"id":"123456789012345682","username":"fixture","avatar":"https://cdn.discordapp.com/avatars/123456789012345682/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png"}}"#
        } else if url.path.hasSuffix("/bracket") {
            #expect(url.absoluteString.hasSuffix("/Fixture%230042/matches/opaque-fixture-id/bracket"))
            // Synthetic finals.id bracket with same-team, duplicate-handle and redacted rows.
            result = """
            {"teams":[{"teamIndex":0,"players":[{"name":"Fixture#0042","rankScore":18500},
              {"name":"Teammate#0001","rankScore":30000}]},
              {"teamIndex":1,"players":[{"name":"Opponent#1234","rankScore":21400},
              {"name":"Private#0001","rankScore":null},{"name":"Duplicate#0001","rankScore":29000}]},
              {"teamIndex":2,"players":[{"name":"Duplicate#0002","rankScore":28000}]}]}
            """
        } else if url.path.hasSuffix("/matches") {
            #expect(url.absoluteString.hasSuffix("/Fixture%230042/matches?limit=12") ||
                    url.absoluteString.hasSuffix("/Fixture%230042/matches?limit=25&season=lifetime"))
            result = """
            {"results":[{"matchId":"opaque-fixture-id","mode":"ranked","kills":6,"deaths":3,
              "startedAt":"2026-12-01T09:10:00Z","endedAt":"2026-12-01T09:20:00Z",
              "rounds":[{"map":"Fixture map"}],"tournament":{"id":"fixture","live":false,"rsDelta":-460,"bracketAvailable":true}},
              {"matchId":"live-fixture-id","mode":"ranked",
              "tournament":{"id":"live","live":true,"rsDelta":500,"bracketAvailable":true}},
              {"matchId":"redacted-fixture-id","mode":"ranked","private":true}]}
            """
        } else {
            let hidden = url.absoluteString.hasSuffix("/Hidden%230042")
            result = """
            {"username":"\(hidden ? "Hidden" : "Fixture")#0042","rankScoreHidden":\(hidden),
              "ranked":{"score":19000,"leagueName":"Fixture league","capturedAt":"2026-12-01T09:22:00Z"}}
            """
        }
        return (Data(result.utf8), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
    }
    var item = Recording(path: root.appendingPathComponent("fixture.mp4").path,
                         folder: WatchedFolder(id: "sample", path: root.path), fingerprint: "fixture", fileSize: 1, modified: 1)
    try await store.insert(item)
    item.state = .ready
    item.metadata = MediaMetadata(duration: 120, width: 1280, height: 720, frameRate: 30, codec: "synthetic")
    try await store.save(item)
    let recordingPath = "/api/v1/recordings/\(item.id)"
    let settings = "/api/v1/settings/finals-id"
    let headers: HTTPHeaders = ["Host": "127.0.0.1:8797", "Content-Type": "application/json"]
    let app = try await Application.make(.testing)
    let publisher = DiscordPublisher(store: store, storage: root, webRoot: web, transport: .init { request, _ in
        let url = try #require(request.url)
        #expect(url.absoluteString == "https://cdn.discordapp.com/avatars/123456789012345682/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png?size=64")
        return (Data([137, 80, 78, 71, 13, 10, 26, 10]), try #require(HTTPURLResponse(url: url, statusCode: 200,
                    httpVersion: nil, headerFields: nil)))
    }, finalsLookup: client)
    do {
        try configure(app, configuration: config, store: store, ingestor: FolderIngestor(store: store, configuration: config),
                      worker: JobWorker(store: store) { _ in }, discord: publisher, finalsLookup: client)
        try await app.testing().test(.PUT, settings, headers: headers, body: ByteBuffer(string: #"{"apiKey":"ftk_synthetic"}"#), afterResponse: {
            #expect($0.status == .ok)
            #expect(!$0.body.string.contains("ftk_synthetic"))
        })
        let attributes = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(".finals-id-api-key").path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try await app.testing().test(.POST, settings + "/check", headers: headers, afterResponse: {
            #expect($0.status == .ok)
            #expect($0.body.string.contains("Fixture#0042"))
        })
        let linked = try await publisher.playerLinks()
        #expect(!linked.paired && linked.automatic?.embarkID == "Fixture#0042")
        #expect(linked.automatic?.member.username == "fixture")
        let cards = try await publisher.cardsWithPlayerProfiles([.init(name: "Fixture"), .init(name: "Fixture", embarkID: "Fixture#0001")])
        #expect(cards[0]?.discord?.avatarPNG != nil)
        #expect(cards[1]?.discord == nil)
        try await app.testing().test(.POST, recordingPath + "/match/lookup", headers: headers,
                                     body: ByteBuffer(string: "{}"), afterResponse: {
            let rows = try $0.content.decode([MatchCandidate].self)
            let match = try #require(rows.first(where: { $0.match.providerMatchID == "opaque-fixture-id" })?.match)
            #expect(rows.count == 2 && match.source == .finalsID)
            #expect(match.stats.eliminations == 6 && match.map == "Fixture map")
            #expect(match.rankedScoreDelta == -460 && match.rankBracketAvailable == true)
            #expect(rows.first(where: { $0.match.providerMatchID == "live-fixture-id" })?.match.rankedScoreDelta == nil)
        })
        let matches = try await client.recent(for: "Fixture#0042")
        let match = try #require(matches.first { $0.providerMatchID == "opaque-fixture-id" })
        let bracket = try #require(try await client.bracket(for: match))
        #expect(bracket.startScore(for: "Fixture#0042") == 18_500)
        #expect(bracket.elimination(by: "Fixture#0042", target: "OPPONENT") ==
                RankedElimination(opponent: "Opponent#1234", playerScore: 18_500, opponentScore: 21_400))
        for target in ["PRIVATE", "DUPLICATE", "TEAMMATE", "OPPONEN"] {
            #expect(bracket.elimination(by: "Fixture#0042", target: target) == nil)
        }
        for (name, score) in [("Fixture#0042", 19_000), ("Hidden#0042", nil)] as [(String, Int?)] {
            try await app.testing().test(.POST, recordingPath + "/ranked-players/lookup", headers: headers,
                body: ByteBuffer(bytes: try JSONCoding.encoder().encode(["embarkID": name])), afterResponse: {
                    let rank = try $0.content.decode(RankedPlayerLookup.self)
                    #expect(rank.score == score && rank.source == .finalsID)
                    if score != nil { #expect(rank.capturedAt != nil) }
                })
        }
        try await app.asyncShutdown()
    } catch {
        try await app.asyncShutdown()
        throw error
    }
}

@Test func reelRankContextUsesThePlayersOwnMatchAndKeepsSharedSnapshotsWhenAccessIsDenied() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let web = root.appendingPathComponent("web")
    let store = try LibraryStore(path: root.appendingPathComponent("library.sqlite").path)
    try await store.saveFinalsContextSettings(.init(automatic: true))
    let client = ArenyzeMatches(storage: root, webRoot: web, environmentKey: "ftk_synthetic", service: .finalsID) { request in
        let url = try #require(request.url)
        // Synthetic provider responses for one visible account and one paired player the parent key cannot read.
        let denied = url.path.contains("Paired")
        let body: String
        if denied {
            body = "{}"
        } else if url.path.hasSuffix("/bracket") {
            #expect(url.path.contains("/settled-fixture/bracket"))
            body = #"{"teams":[{"teamIndex":0,"players":[{"name":"Owner#0042","rankScore":19500,"leagueRankIndex":8}]}]}"#
        } else if url.path.hasSuffix("/matches/settled-fixture") {
            body = """
            {"matchId":"settled-fixture","mode":"Ranked","startedAt":"2026-12-07T12:00:00Z","endedAt":"2026-12-07T12:30:00Z",
              "tournament":{"live":false,"bracketAvailable":true,"rsDelta":-460}}
            """
        } else {
            body = #"{"username":"Owner#0042","rankScoreHidden":false,"ranked":{"score":19040,"leagueName":"Silver","rankIndex":8,"capturedAt":"2026-12-07T12:40:00Z"}}"#
        }
        let response = try #require(HTTPURLResponse(url: url, statusCode: denied ? 403 : 200, httpVersion: nil, headerFields: nil))
        return (Data(body.utf8), response)
    }
    let hub = InstanceHub(store: store, storage: root, webRoot: web, finalsLookup: client)
    let start = try Date.ISO8601FormatStyle().parse("2026-12-07T12:00:00Z")
    let end = start.addingTimeInterval(1_800)
    let match = MatchSnapshot(source: .finalsID, embarkID: "Owner#0042", mode: "Ranked", startedAt: start,
        endedAt: end, providerMatchID: "settled-fixture", rankBracketAvailable: false)
    try await store.saveFinalsHistory([match])
    let local = MontagePlayerCard(name: "Owner", embarkID: "Owner#0042")
    let remote = MontagePlayerCard(name: "Paired", embarkID: "Paired#0001")
    var snapshot = RankedPlayerSnapshot(hudName: "Paired", embarkID: "Paired#0001", score: 27_350, source: .finalsID)
    snapshot.capturedAt = start
    var remoteSnapshot = remote
    remoteSnapshot.rank = snapshot
    let sameName = MontagePlayerCard(name: "Paired", embarkID: "Paired#0002")
    let child = ChildMontageMedia(instanceID: UUID(), name: "Synthetic child", duration: 60, bytes: 1,
                                  sha256: String(repeating: "a", count: 64))
    func clip(_ player: MontagePlayerCard, mode: String, child media: ChildMontageMedia? = nil) -> MontageClip {
        MontageClip(recordingID: UUID(), sourceFingerprint: "fixture", sourceReelID: UUID(), recordingTitle: "Fixture",
            start: 5, end: 15, child: media, playerCard: player, capturedAt: start.addingTimeInterval(60),
            arena: .init(map: nil, mode: mode))
    }
    let clips = [clip(local, mode: "Ranked"), clip(local, mode: "Cashout"), clip(remote, mode: "Ranked", child: child),
                 clip(remoteSnapshot, mode: "Cashout", child: child), clip(sameName, mode: "Ranked", child: child),
                 clip(local, mode: "Ranked")]
    var original = clip(local, mode: "Cashout")
    original.matchID = "settled-fixture"
    let incoming = MontageClip(recordingID: UUID(), sourceFingerprint: "child", sourceReelID: UUID(),
        recordingTitle: "Fixture", start: 1, end: 8, child: child, playerCard: local, cameraCut: true,
        arena: .init(map: nil, mode: "Cashout"))
    let shots = DailyMontagePipeline.carryMatchThroughCuts([original, incoming, clips[1]])
    #expect(shots[1].matchID == "settled-fixture" && shots[2].matchID == nil)
    let reaction = MontageClip(recordingID: incoming.recordingID, sourceFingerprint: incoming.sourceFingerprint,
        sourceReelID: incoming.sourceReelID, recordingTitle: "Fixture", start: 1, end: 8,
        activity: [.init(time: 4, kind: .reaction)], child: child, cameraCut: true)
    var anchor = incoming
    anchor.angleCues = [.init(matchID: "settled-fixture", roundID: nil, captureTime: start, time: 5, target: "")]
    let identified = DailyMontagePipeline.carryMatchThroughCuts([original, reaction, anchor])
    #expect(identified[1].playerCard?.confirmedEmbarkID == "Owner#0042")
    var conflict = anchor
    conflict.playerCard = remote
    #expect(DailyMontagePipeline.carryMatchThroughCuts([original, reaction, anchor, conflict])[1].playerCard == nil)
    anchor.matchID = "other"
    #expect(DailyMontagePipeline.carryMatchThroughCuts([original, reaction, anchor])[1].playerCard == nil)
    let linked = try await hub.cardsWithRankContext(shots, window: DateInterval(start: start, end: end))
    #expect(linked[0]?.matchRank?.delta == -460 && linked[1]?.matchRank?.scoreAtStart == 19_500)
    #expect(linked[2]?.matchRank == nil)
    let cards = try await hub.cardsWithRankContext(clips, window: DateInterval(start: start, end: end))
    #expect(cards[0]?.rank?.score == 19_040)
    #expect(cards[0]?.matchRank?.scoreAtStart == 19_500 && cards[0]?.matchRank?.delta == -460)
    #expect(cards[0]?.matchRank?.leagueAtStart == "Silver 1" && cards[5]?.matchRank == cards[0]?.matchRank)
    #expect(cards[1]?.rank?.score == 19_040 && cards[1]?.matchRank == nil)
    #expect(cards[2]?.rank == snapshot && cards[2]?.matchRank == nil)
    #expect(cards[4]?.rank == nil && cards[4]?.matchRank == nil)
}

@Test func finalsTeamKeyCanEnrichATeammatesReelWhileAccountLookupUsesThePersonalKey() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let web = root.appendingPathComponent("web")
    let store = try LibraryStore(path: root.appendingPathComponent("library.sqlite").path)
    try await store.saveFinalsContextSettings(.init(automatic: true))
    let client = ArenyzeMatches(storage: root, webRoot: web, environmentKey: nil, service: .finalsID) { request in
        let url = try #require(request.url)
        #expect(url.host == "api.finals.id")
        let team = request.value(forHTTPHeaderField: "Authorization") == "Bearer ftk_fixture_team"
        let personal = request.value(forHTTPHeaderField: "Authorization") == "Bearer ftk_fixture_personal"
        let match = """
        {"matchId":"consented-fixture","mode":"Ranked","startedAt":"2026-12-07T12:00:00Z","endedAt":"2026-12-07T12:30:00Z",
          "tournament":{"live":false,"bracketAvailable":true,"rsDelta":-275}}
        """
        let result: (Int, String)
        if url.path == "/v1/me" {
            #expect(personal)
            result = (200, #"{"username":"Owner#0042"}"#)
        } else if url.absoluteString.hasSuffix("/Owner%230042") {
            result = personal ? (200, #"{"username":"Owner#0042","rankScoreHidden":false,"ranked":{"score":26500}}"#) : (403, "{}")
        } else if !team || !url.absoluteString.contains("/Member%233771") {
            result = (403, "{}")
        } else if url.path.hasSuffix("/matches") {
            result = (200, "{\"results\":[\(match)]}")
        } else if url.path.hasSuffix("/bracket") {
            #expect(url.path.contains("/consented-fixture/bracket"))
            result = (200, #"{"teams":[{"teamIndex":0,"players":[{"name":"Member#3771","rankScore":30300,"leagueRankIndex":13}]}]}"#)
        } else {
            result = (200, #"{"username":"Member#3771","rankScoreHidden":false,"ranked":{"score":30025,"leagueName":"Platinum","rankIndex":13}}"#)
        }
        return (Data(result.1.utf8), try #require(HTTPURLResponse(url: url, statusCode: result.0, httpVersion: nil, headerFields: nil)))
    }
    _ = try await client.updateKey("ftk_fixture_team", scope: .team)
    let personalStatus = try await client.settings()
    #expect(personalStatus.keySource == .none && personalStatus.lookupAvailable)
    await #expect(throws: ArenyzeMatches.LookupError.missingKey) { _ = try await client.accountUsername() }

    let start = try Date.ISO8601FormatStyle().parse("2026-12-07T12:00:00Z")
    let source = MontageClip(recordingID: UUID(), sourceFingerprint: "fixture", sourceReelID: UUID(), recordingTitle: "Fixture",
        start: 10, end: 20, playerCard: .init(name: "Member", embarkID: "Member#3771"),
        capturedAt: start.addingTimeInterval(60), arena: .init(map: nil, mode: "Ranked"))
    let hub = InstanceHub(store: store, storage: root, webRoot: web, finalsLookup: client)
    let cards = try await hub.cardsWithRankContext([source], window: DateInterval(start: start, duration: 1_800))
    let rank = cards[0]?.matchRank
    #expect(rank?.scoreAtStart == 30_300 && rank?.delta == -275 && rank?.leagueAtStart == "Platinum 4")

    _ = try await client.updateKey("ftk_fixture_personal")
    #expect(try await client.ranked(for: "Owner#0042").score == 26_500)
    #expect(try await client.accountUsername() == "Owner#0042")
    _ = try await client.updateKey(nil, scope: .team)
    await #expect(throws: ArenyzeMatches.LookupError.forbidden) { _ = try await client.recent(for: "Member#3771") }
}

@Test func personalPlayerKeysAreVerifiedPersistedAndUsedForTheirOwnRankedPlays() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let web = root.appendingPathComponent("web")
    let store = try LibraryStore(path: root.appendingPathComponent("library.sqlite").path)
    try await store.saveFinalsContextSettings(.init(automatic: true))
    let roster = ["One#1234", "Two#5678"]
    let transport: ArenyzeMatches.Transport = { request in
        let url = try #require(request.url)
        #expect(url.host == "api.finals.id")
        let token = request.value(forHTTPHeaderField: "Authorization")
        let one = token == "Bearer ftk_fixture_one"
        let two = token == "Bearer ftk_fixture_two"
        let owner = token == "Bearer ftk_fixture_owner"
        let limited = token == "Bearer ftk_fixture_limited_one"
        let team = token == "Bearer ftk_fixture_team"
        let firstPlayer = url.absoluteString.lowercased().contains("/one%231234")
        let result: (Int, String)
        if url.path == "/v1/me" {
            result = one || limited ? (200, #"{"username":"One#1234"}"#)
                : two ? (200, #"{"username":"Two#5678"}"#)
                : owner ? (200, #"{"username":"Owner#0042"}"#) : (401, "{}")
        } else if ((one || team) && firstPlayer) ||
                  (two && url.absoluteString.lowercased().contains("/two%235678")) {
            if url.path.hasSuffix("/bracket") {
                result = (200, """
                {"teams":[{"teamIndex":0,"players":[{"name":"One#1234","rankScore":30000,"leagueRankIndex":13},
                  {"name":"Two#5678","rankScore":32000,"leagueRankIndex":13}]}]}
                """)
            } else if url.path.hasSuffix("/matches") {
                result = (200, """
                {"results":[{"matchId":"fixture-shared","mode":"Ranked","startedAt":"2026-12-07T12:00:00Z",
                    "endedAt":"2026-12-07T12:30:00Z","tournament":{"live":false,"bracketAvailable":true,"rsDelta":\(firstPlayer ? 650 : -400)}}]}
                """)
            } else {
                result = (200, """
                {"username":"\(firstPlayer ? "One#1234" : "Two#5678")","rankScoreHidden":false,
                  "ranked":{"score":\(firstPlayer ? 30650 : 31600),"rankIndex":13}}
                """)
            }
        } else {
            result = (403, "{}")
        }
        return (Data(result.1.utf8), try #require(HTTPURLResponse(url: url, statusCode: result.0, httpVersion: nil, headerFields: nil)))
    }

    let client = ArenyzeMatches(storage: root, webRoot: web, environmentKey: nil, service: .finalsID, transport: transport)
    let initial = try await client.playerKeySettings(roster: roster)
    #expect(initial.players.count == 2 && initial.players.allSatisfy { !$0.configured })
    _ = try await client.updatePlayerKey("ftk_fixture_one", for: "one#1234", roster: roster)
    _ = try await client.updatePlayerKey("ftk_fixture_two", for: "Two#5678", roster: roster)
    #expect(try await client.settings().lookupAvailable)
    await #expect(throws: ArenyzeMatches.LookupError.missingKey) { _ = try await client.accountUsername() }
    await #expect(throws: PlatformError.self) {
        _ = try await client.updatePlayerKey("ftk_fixture_two", for: "One#1234", roster: roster)
    }
    await #expect(throws: PlatformError.self) {
        _ = try await client.updatePlayerKey("ftk_fixture_owner", for: "Owner#0042", roster: roster)
    }
    await #expect(throws: ArenyzeMatches.LookupError.unauthorized) {
        _ = try await client.updatePlayerKey("ftk_fixture_invalid", for: "One#1234", roster: roster)
    }
    let file = root.appendingPathComponent(".finals-id-player-keys.json")
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

    let restored = ArenyzeMatches(storage: root, webRoot: web, environmentKey: "ftk_fixture_owner", service: .finalsID, transport: transport)
    let status = try await restored.playerKeySettings(roster: roster)
    #expect(status.players.allSatisfy { $0.configured })
    #expect(!String(decoding: try JSONEncoder().encode(status), as: UTF8.self).contains("ftk_"))
    #expect(try await restored.accountUsername() == "Owner#0042")
    #expect(try await restored.ranked(for: "one#1234").score == 30_650)
    #expect(try await restored.ranked(for: "Two#5678").score == 31_600)
    await #expect(throws: ArenyzeMatches.LookupError.forbidden) {
        _ = try await restored.recent(for: "One#9999")
    }

    let start = try Date.ISO8601FormatStyle().parse("2026-12-07T12:00:00Z")
    let clips = roster.map { player in
        MontageClip(recordingID: UUID(), sourceFingerprint: player, sourceReelID: UUID(), recordingTitle: "Fixture",
            start: 10, end: 20, playerCard: .init(name: player, embarkID: player),
            capturedAt: start.addingTimeInterval(60), arena: .init(map: nil, mode: "Ranked"))
    }
    let hub = InstanceHub(store: store, storage: root, webRoot: web, finalsLookup: restored)
    let cards = try await hub.cardsWithRankContext(clips, window: DateInterval(start: start, duration: 1_800))
    #expect(cards[0]?.matchRank?.delta == 650 && cards[0]?.matchRank?.scoreAtStart == 30_000)
    #expect(cards[1]?.matchRank?.delta == -400 && cards[1]?.matchRank?.scoreAtStart == 32_000)

    let former = try await restored.playerKeySettings(roster: ["Two#5678"])
    #expect(former.players.contains { $0.embarkID == "one#1234" && $0.configured && !$0.savedPlayer })
    _ = try await restored.updatePlayerKey(nil, for: "One#1234", roster: ["Two#5678"])
    await #expect(throws: ArenyzeMatches.LookupError.forbidden) { _ = try await restored.recent(for: "One#1234") }
    #expect(try await restored.recent(for: "Two#5678").count == 1)
    _ = try await restored.updatePlayerKey(nil, for: "Two#5678", roster: [])
    #expect(!FileManager.default.fileExists(atPath: file.path))

    let fallback = ArenyzeMatches(storage: root, webRoot: web, environmentKey: nil, service: .finalsID,
                                   environmentTeamKey: "ftk_fixture_team", transport: transport)
    _ = try await fallback.updatePlayerKey("ftk_fixture_limited_one", for: "One#1234", roster: roster)
    #expect(try await fallback.recent(for: "One#1234").first?.rankedScoreDelta == 650)
    _ = try await fallback.updatePlayerKey(nil, for: "One#1234", roster: roster)
}

@Test func aPersonalFinalsKeyCanUseVisibleClubScoresAndSharedBracketWithoutBorrowingTheOwnersResult() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let web = root.appendingPathComponent("web")
    let store = try LibraryStore(path: root.appendingPathComponent("library.sqlite").path)
    try await store.saveFinalsContextSettings(.init(automatic: true))
    let client = ArenyzeMatches(storage: root, webRoot: web, environmentKey: "ftk_personal_fixture", service: .finalsID) { request in
        let url = try #require(request.url)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer ftk_personal_fixture")
        let result: (Int, String)
        if url.path == "/v1/me" {
            result = (200, #"{"username":"Owner#0042"}"#)
        } else if url.path == "/v1/clubs/c-fixture" {
            result = (200, """
            {"clubId":"c-fixture","tag":"TEST","refreshedAt":"2026-12-07T13:00:00.375Z","members":[
              {"username":"Member#3771","displayName":"Member#3771","score":31004},
              {"username":"Hidden#0001","displayName":"Hidden#0001","score":null},
              {"displayName":"Anonymous","score":39000}]}
            """)
        } else if !url.absoluteString.contains("/Owner%230042") {
            result = (403, "{}")
        } else if url.path.hasSuffix("/matches") {
            result = (200, """
            {"results":[{"matchId":"shared-fixture","mode":"Ranked","startedAt":"2026-12-07T12:00:00Z","endedAt":"2026-12-07T12:30:00Z",
                "rounds":[{"map":"Fixture map"}],"tournament":{"live":false,"bracketAvailable":true,"rsDelta":722}}]}
            """)
        } else if url.path.hasSuffix("/bracket") {
            result = (200, """
            {"teams":[{"teamIndex":0,"players":[{"name":"Owner#0042","rankScore":29450,"leagueRankIndex":12},
              {"name":"Member#3771","rankScore":30535,"leagueRankIndex":13}]}]}
            """)
        } else {
            result = (200, #"{"username":"Owner#0042","rankScoreHidden":false,"ranked":{"score":30172},"club":{"clubId":"c-fixture"}}"#)
        }
        return (Data(result.1.utf8), try #require(HTTPURLResponse(url: url, statusCode: result.0, httpVersion: nil, headerFields: nil)))
    }
    let snapshot = try await client.ranked(for: "member#3771")
    #expect(snapshot.score == 31_004 && snapshot.clubRoster == true && snapshot.league == "Platinum 4")
    #expect(snapshot.capturedAt != nil && snapshot.snapshot()?.clubRoster == true)
    #expect(try await client.ranked(for: "Hidden#0001").scoreHidden == true)
    await #expect(throws: ArenyzeMatches.LookupError.forbidden) { _ = try await client.ranked(for: "Member#4321") }
    let start = try Date.ISO8601FormatStyle().parse("2026-12-07T12:00:00Z")
    func clip(player: String, name: String, map: String) -> MontageClip {
        MontageClip(recordingID: UUID(), sourceFingerprint: "fixture", sourceReelID: UUID(), recordingTitle: "Fixture",
            start: 10, end: 20, playerCard: .init(name: name, embarkID: player), capturedAt: start.addingTimeInterval(60),
            arena: .init(map: map, mode: "Ranked"))
    }
    let hub = InstanceHub(store: store, storage: root, webRoot: web, finalsLookup: client)
    let clips = [clip(player: "Member#3771", name: "Member", map: "Fixture map"),
                 clip(player: "Owner#0042", name: "Owner", map: "Fixture map"),
                 clip(player: "Member#3771", name: "Member", map: "Different arena")]
    let cards = try await hub.cardsWithRankContext(clips, window: DateInterval(start: start, duration: 1_800))
    #expect(cards[0]?.rank?.score == 31_004 && cards[0]?.rank?.clubRoster == true)
    #expect(cards[0]?.matchRank?.scoreAtStart == 30_535 && cards[0]?.matchRank?.leagueAtStart == "Platinum 4")
    #expect(cards[0]?.matchRank?.delta == nil)
    #expect(cards[1]?.matchRank?.delta == 722)
    #expect(cards[2]?.matchRank == nil)
}

@Test func rebuildingRetainsVerifiedRankForTheSameShotAfterAKeyChange() throws {
    let start = try Date.ISO8601FormatStyle().parse("2026-12-07T12:00:00Z")
    let recordingID = UUID(), reelID = UUID()
    let request = DailyMontageRequest.automatic(day: "2026-12-07", throughDay: nil, timeZone: "UTC")
    let previous = ReelMatchRank(embarkID: "Member#3771", scoreAtStart: 30_535, delta: 1_131, leagueAtStart: "Platinum 4")
    func shot(id: String = "Member#3771", end: Double = 20, capture: Date = start, match: ReelMatchRank? = nil) -> MontageClip {
        MontageClip(recordingID: recordingID, sourceFingerprint: "fixture", sourceReelID: reelID, recordingTitle: "Fixture",
            start: 10, end: end, playerCard: .init(name: "Member", embarkID: id, matchRank: match),
            capturedAt: capture, arena: .init(map: "Fixture map", mode: "Ranked"))
    }
    let prior = DailyMontagePlan(request: request, clips: [shot(match: previous)])
    let updated = ReelMatchRank(embarkID: "Member#3771", scoreAtStart: nil, delta: 1_100)
    let change = DailyMontagePlan(request: request, clips: [shot(), shot(match: updated),
        shot(end: 21), shot(id: "Member#1111"), shot(capture: start.addingTimeInterval(60))])
    let retained = DailyMontagePipeline.retainingRankContext(in: change, from: prior)
    #expect(retained.clips[0].playerCard?.matchRank == previous)
    #expect(retained.clips[1].playerCard?.matchRank?.delta == 1_100)
    #expect(retained.clips[1].playerCard?.matchRank?.scoreAtStart == 30_535)
    #expect(retained.clips.dropFirst(2).allSatisfy { $0.playerCard?.matchRank == nil })
}

@Test func matchLookupSuggestsTheTimestampOverlapAndOnlyPersistsAConfirmedLink() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appendingPathComponent("library.sqlite").path
    let store = try LibraryStore(path: database)
    var config = ServerConfiguration()
    config.storagePath = root.path
    config.webRoot = root.appendingPathComponent("web").path
    let recordedAt = try Date.ISO8601FormatStyle().parse("2026-12-01T09:10:00Z")
    var recording = Recording(path: root.appendingPathComponent("synthetic-fixture.mp4").path,
                              folder: WatchedFolder(id: "fixture", path: root.path), fingerprint: "synthetic",
                              fileSize: 1, modified: recordedAt.timeIntervalSince1970)
    try await store.insert(recording)
    recording.state = .ready
    recording.metadata = MediaMetadata(duration: 120, width: 1280, height: 720, frameRate: 30, codec: "synthetic")
    try await store.save(recording)
    let recordingID = recording.id
    let provider = ArenyzeMatches(storage: root, webRoot: URL(fileURLWithPath: config.webRoot), environmentKey: nil) { request in
        let url = try #require(request.url)
        #expect(request.value(forHTTPHeaderField: "api-key") == "synthetic-test-credential")
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let profileURL = "https://public-api.arenyze.com/thefinals/api/player/Fixture%230042"
        if url.absoluteString == profileURL {
            return (Data(#"{"embarkName":"Fixture#0042","currentScore":24500,"currentLeague":"Gold","currentRankFormer":false}"#.utf8), response)
        }
        #expect(url.absoluteString == profileURL + "/matches?limit=50")
        let data = Data("""
        {"embarkName":"Fixture#0042","matches":[
          {"id":"B5E17B60-9AF5-443A-A5E7-31FEA5554A66","mode":{"name":"Synthetic mode"},
           "map":"Synthetic map","startedAt":"2026-12-01T09:10:30.000Z","endedAt":"2026-12-01T09:20:30.000Z",
           "stats":{"eliminations":9,"deaths":3},"recordedByPlayer":true},
          {"id":"0E07202F-572C-4E11-A35C-328D5998D6F7","mode":{"name":"Synthetic mode"},
           "map":"Another synthetic map","startedAt":"2026-12-01T08:59:00.000Z","endedAt":"2026-12-01T09:10:00.000Z",
           "stats":{"eliminations":5,"deaths":6},"recordedByPlayer":false}]}
        """.utf8)
        return (data, response)
    }
    let app = try await Application.make(.testing)
    let route = "/api/v1/recordings/\(recordingID)/match"
    let host: HTTPHeaders = ["Host": "127.0.0.1:8797", "Content-Type": "application/json"]
    func body(_ value: some Encodable) throws -> ByteBuffer {
        ByteBuffer(bytes: try JSONCoding.encoder().encode(value))
    }
    do {
        let publishing = DiscordPublisher(store: store, storage: root, webRoot: URL(fileURLWithPath: config.webRoot))
        try configure(app, configuration: config, store: store,
                      ingestor: FolderIngestor(store: store, configuration: config),
                      worker: JobWorker(store: store) { _ in }, discord: publishing, matchLookup: provider)
        let rosterSettings = "/api/v1/settings/finals-roster"
        try await app.testing().test(.PUT, rosterSettings, headers: host, body: ByteBuffer(string: """
            {"players":["https://finals.id/player/Fixture%230042","fixture#0042","HUD-only"],"clubURL":"https://finals.id/club/fixture"}
            """), afterResponse: { response in
            #expect(response.status == .ok)
            let roster = try response.content.decode(FinalsRoster.self)
            #expect(roster.lookupIDs == ["Fixture#0042"])
            #expect(roster.players.count == 3)
        })
        // An already-open Publishing form must retain a roster saved in Settings.
        try await app.testing().test(.POST, "/api/v1/publishing/discord/settings", headers: host,
                                     body: ByteBuffer(string: """
            {"schedule":{"enabled":false,"time":"09:00","timeZone":"Pacific/Auckland","dateBasis":"recorded",
              "maxSeconds":45,"players":[],"sessionStart":"21:00","sessionEnd":"02:00"},"keepRoster":true}
            """), afterResponse: { response in
            #expect(response.status == .ok)
            let status = try response.content.decode(DiscordStatus.self)
            #expect(status.schedule.sessionEnd == "02:00")
            #expect(status.schedule.players.count == 3)
            #expect(status.schedule.clubURL == "https://finals.id/club/fixture")
        })
        let savedPlayer = try #require(try await publishing.finalsRoster().lookupIDs.first)
        let settings = "/api/v1/settings/arenyze"
        try await app.testing().test(.GET, settings, headers: host, afterResponse: { response in
            let status = try response.content.decode(ArenyzeSettingsStatus.self)
            #expect(status.keySource == .none)
            #expect(!status.lookupAvailable)
        })
        try await app.testing().test(.PUT, settings, headers: host,
                                     body: ByteBuffer(string: #"{"apiKey":"synthetic-test-credential"}"#), afterResponse: { response in
            #expect(response.status == .ok)
            #expect(!response.body.string.contains("synthetic-test-credential"))
            let saved = try response.content.decode(ArenyzeSettingsStatus.self)
            #expect(saved.keySource == .settings)
        })
        let keyPath = root.appendingPathComponent(".arenyze-api-key").path
        let mode = try FileManager.default.attributesOfItem(atPath: keyPath)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        let restarted = ArenyzeMatches(storage: root, webRoot: URL(fileURLWithPath: config.webRoot), environmentKey: nil)
        #expect(try await restarted.settings().lookupAvailable)
        let rank = "/api/v1/recordings/\(recordingID)/ranked-players/lookup"
        try await app.testing().test(.POST, rank, headers: host,
                                     body: try body(["embarkID": savedPlayer]), afterResponse: { response in
            #expect(response.status == .ok)
            let snapshot = try response.content.decode(RankedPlayerLookup.self)
            #expect(snapshot.score == 24_500)
            #expect(snapshot.league == "Gold")
        })
        #expect(try await store.recording(recordingID)?.rankedPlayers == nil)
        try await app.testing().test(.POST, route + "/lookup", headers: host,
                                     body: try body(["embarkID": savedPlayer]), afterResponse: { response in
            #expect(response.status == .ok)
            let candidates = try response.content.decode([MatchCandidate].self)
            #expect(candidates.first?.match.map == "Another synthetic map")
            #expect(candidates.first?.timing?.assumedCaptureEdge == .end)
            #expect(candidates.first?.timing?.overlapSeconds == 120)
            #expect(candidates.first?.match.recordedByPlayer == false)
            #expect(candidates.last?.timing?.overlapSeconds == 90)
        })
        #expect(try await store.recordingMatch(recordingID) == nil)
        var manual = MatchSnapshot(url: URL(string: "https://finals.id/player/Fixture%230042"), embarkID: "Fixture#0042",
                                   stats: MatchStats(eliminations: 7, deaths: 0))
        try await app.testing().test(.PUT, route, headers: host, body: body(manual), afterResponse: {
            #expect($0.status == .ok)
        })
        let reopened = try LibraryStore(path: database)
        #expect(try await reopened.recordingMatch(recordingID) == manual)
        manual.stats.deaths = -1
        try await app.testing().test(.PUT, route, headers: host, body: body(manual), afterResponse: {
            #expect($0.status == .badRequest)
        })
        #expect(try await reopened.recordingMatch(recordingID)?.stats.deaths == 0)
        try await app.testing().test(.DELETE, route, headers: host, afterResponse: {
            #expect($0.status == .ok)
        })
        #expect(try await reopened.recordingMatch(recordingID) == nil)
        #expect(try await reopened.recording(recordingID)?.state == .ready)
        try await app.testing().test(.DELETE, settings, headers: host, afterResponse: { response in
            #expect(response.status == .ok)
            let saved = try response.content.decode(ArenyzeSettingsStatus.self)
            #expect(saved.keySource == .none)
        })
        #expect(!FileManager.default.fileExists(atPath: keyPath))
        try await app.asyncShutdown()
    } catch {
        try await app.asyncShutdown()
        throw error
    }
}

@Test func codeFreeLANManagesExistingWatchesAndKeepsPathsAndCredentialsProtected() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try LibraryStore(path: root.appendingPathComponent("library.sqlite").path)
    let settings = try JSONCoding.decoder().decode(PhoneAccessConfiguration.self,
        from: Data(#"{"address":"192.168.1.51","port":8798,"trustedAdministration":false}"#.utf8))
    #expect(settings.accessEnabled)
    #expect(!settings.authenticationRequired)
    #expect(settings.url == "http://192.168.1.51:8798")
    var requiringCode = settings
    requiringCode.requireAuthentication = true
    #expect(throws: PlatformError.self) { try requiringCode.validate(localPort: 8797) }
    var config = ServerConfiguration()
    config.storagePath = root.path
    config.webRoot = root.appendingPathComponent("web").path
    requiringCode.enabled = false
    config.phoneAccess = requiringCode
    try config.validate()
    #expect(config.phoneAccess?.accessEnabled == false)
    config.phoneAccess = settings
    config.watchedFolders = [WatchedFolder(id: "fixture", path: root.appendingPathComponent("capture").path)]
    let custom = root.appendingPathComponent("test-custom")
    try await store.saveClipExportSettings(ClipExportSettings(destination: .custom, customPath: custom.path))
    let app = try await Application.make(.testing)
    let phone = try PhoneAccess(settings: settings, webRoot: config.webRoot)
    let host: HTTPHeaders = ["Host": "192.168.1.51:8798"]
    let localWrite: HTTPHeaders = ["Host": "192.168.1.51:8798", "Origin": "http://192.168.1.51:8798",
                                   "Content-Type": "application/json"]
    let ingestor = FolderIngestor(store: store, configuration: config)
    do {
        try configure(app, configuration: config, store: store, ingestor: ingestor,
                      worker: JobWorker(store: store) { _ in }, phone: phone,
                      matchLookup: ArenyzeMatches(apiKey: "synthetic-test-credential"))
        try await app.testing().test(.GET, "/api/v1/library", headers: host, afterResponse: {
            #expect($0.status == .ok)
        })
        try await app.testing().test(.GET, "/api/v1/library", headers: ["Host": "unconfigured.example"], afterResponse: {
            #expect($0.status == .forbidden)
        })
        try await app.testing().test(.POST, "/api/v1/folders", headers: localWrite, afterResponse: {
            #expect($0.status == .forbidden)
        })
        try await app.testing().test(.GET, "/api/v1/status", headers: host, afterResponse: {
            let status = try $0.content.decode(ServerStatus.self)
            #expect(status.canManageSettings == false)
        })
        try await app.testing().test(.POST, "/api/v1/folders/fixture/subfolders", headers: localWrite,
                                     body: ByteBuffer(string: #"{"includeSubfolders":false}"#), afterResponse: {
            #expect($0.status == .ok)
            let monitor = try $0.content.decode(FolderMonitor.self)
            #expect(monitor.folders.first?.folder.includeSubfolders == false)
        })
        try await app.testing().test(.POST, "/api/v1/folders/fixture/pause", headers: localWrite,
                                     body: ByteBuffer(string: #"{"paused":true}"#), afterResponse: {
            #expect($0.status == .ok)
        })
        let exports = "/api/v1/settings/clip-exports"
        try await app.testing().test(.GET, exports, headers: host, afterResponse: {
            let destination = try $0.content.decode(ClipExportSettings.self)
            #expect(destination.destination == .custom)
            #expect(destination.customPath == nil)
            #expect(destination.frameStyle == .replayDesk)
        })
        try await app.testing().test(.PUT, exports, headers: localWrite,
                                     body: ByteBuffer(string: #"{"destination":"custom","customPath":"/tmp"}"#), afterResponse: {
            #expect($0.status == .forbidden)
        })
        try await app.testing().test(.PUT, exports, headers: localWrite,
                                     body: ByteBuffer(string: #"{"destination":"alongside"}"#), afterResponse: {
            #expect($0.status == .ok)
        })
        let settingsPath = "/api/v1/settings/arenyze"
        try await app.testing().test(.GET, "/api/v1/settings/finals-roster", headers: host, afterResponse: {
            #expect($0.status == .forbidden)
        })
        try await app.testing().test(.GET, "/api/v1/settings/player-links", headers: host, afterResponse: {
            #expect($0.status == .forbidden)
        })
        try await app.testing().test(.PUT, "/api/v1/settings/finals-id/automatic-context", headers: localWrite,
                                     body: ByteBuffer(string: #"{"automatic":true}"#), afterResponse: {
            #expect($0.status == .forbidden)
        })
        for method in [HTTPMethod.GET, .PUT, .DELETE] {
            try await app.testing().test(method, "/api/v1/settings/finals-id/team-key", headers: localWrite,
                                         body: method == .PUT ? ByteBuffer(string: #"{"apiKey":"ftk_fixture_denied"}"#) : nil,
                                         afterResponse: { #expect($0.status == .forbidden) })
            try await app.testing().test(method, "/api/v1/settings/finals-id/player-keys", headers: localWrite,
                                         body: method == .GET ? nil : ByteBuffer(string: #"{"embarkID":"Fixture#1234","apiKey":"ftk_fixture_denied"}"#),
                                         afterResponse: { #expect($0.status == .forbidden) })
        }
        try await app.testing().test(.GET, "/api/v1/settings/playscope", headers: host, afterResponse: {
            #expect($0.status == .forbidden)
        })
        try await app.testing().test(.GET, "/api/v1/logs", headers: host, afterResponse: {
            #expect($0.status == .forbidden)
        })
        try await app.testing().test(.GET, "/api/v1/troubleshooting", headers: host, afterResponse: {
            #expect($0.status == .forbidden)
        })
        try await app.testing().test(.GET, "/api/v1/coach", headers: host, afterResponse: {
            #expect($0.status == .forbidden)
        })
        try await app.testing().test(.POST, "/api/v1/coach/estimate", headers: localWrite,
            body: ByteBuffer(string: #"{"reviewIDs":[]}"#), afterResponse: { #expect($0.status == .forbidden) })
        try await app.testing().test(.PUT, "/api/v1/settings/instances", headers: localWrite,
                                     body: ByteBuffer(string: #"{"role":"parent"}"#), afterResponse: {
            #expect($0.status == .forbidden)
        })
        try await app.testing().test(.PUT, "/api/v1/settings/playscope", headers: localWrite,
                                     body: ByteBuffer(string: #"{"dashboardURL":"http://playscope.fixture:3060"}"#), afterResponse: {
            #expect($0.status == .forbidden)
        })
        try await app.testing().test(.GET, settingsPath, headers: host, afterResponse: {
            let status = try $0.content.decode(ArenyzeSettingsStatus.self)
            #expect(status.keySource == .environment)
            #expect(!status.canSaveKey && !status.lookupAvailable)
            #expect(!$0.body.string.contains("synthetic-test-credential"))
        })
        try await app.testing().test(.PUT, settingsPath, headers: localWrite,
                                     body: ByteBuffer(string: #"{"apiKey":"test-key"}"#), afterResponse: {
            #expect($0.status == .forbidden)
        })
        try await app.testing().test(.POST, "/api/v1/scan",
                                     headers: ["Host": "192.168.1.51:8798", "Origin": "https://example.invalid"], afterResponse: {
            #expect($0.status == .forbidden)
        })
        try await app.testing().test(.POST, "/phone/sign-in", headers: localWrite, afterResponse: {
            #expect($0.status == .notFound)
        })
        await ingestor.stopNotifications()
        try await app.asyncShutdown()
    } catch {
        await ingestor.stopNotifications()
        try await app.asyncShutdown()
        throw error
    }
}

@Test func trustedNetworkUsesTheSameSettingsOnEachServerAddress() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    var config = ServerConfiguration()
    config.storagePath = root.path
    config.webRoot = root.appendingPathComponent("web").path
    let store = try LibraryStore(path: root.appendingPathComponent("library.sqlite").path)
    let addresses = ["192.168.2.8", "10.36.4.8"]
    let phone = try PhoneAccess(settings: .init(address: "auto", port: 8798), webRoot: config.webRoot, addresses: addresses)
    let app = try await Application.make(.testing)
    let publisher = DiscordPublisher(store: store, storage: root, webRoot: URL(fileURLWithPath: config.webRoot))
    let finalsLookup = ArenyzeMatches(storage: root, webRoot: URL(fileURLWithPath: config.webRoot),
                                      environmentKey: nil, service: .finalsID) { request in
        let url = try #require(request.url)
        #expect(url.path == "/v1/me" && request.value(forHTTPHeaderField: "Authorization") == "Bearer ftk_fixture_remote_player")
        return (Data(#"{"username":"Fixture#1234"}"#.utf8),
                try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
    }
    let headers: HTTPHeaders = ["Host": "10.36.4.8:8798", "Origin": "http://10.36.4.8:8798", "Content-Type": "application/json"]
    do {
        try configure(app, configuration: config, store: store, ingestor: FolderIngestor(store: store, configuration: config),
                      worker: JobWorker(store: store) { _ in }, discord: publisher, phone: phone, finalsLookup: finalsLookup)
        for address in addresses {
            try await app.testing().test(.GET, "/api/v1/status", headers: ["Host": "\(address):8798"], afterResponse: {
                let status = try $0.content.decode(ServerStatus.self)
                #expect(status.canManageSettings == true)
            })
        }
        let body = ByteBuffer(string: #"{"stabilitySeconds":20,"scanIntervalSeconds":60,"automaticHighlights":false}"#)
        try await app.testing().test(.PUT, "/api/v1/settings/folder-processing", headers: headers, body: body,
                                     afterResponse: { #expect($0.status == .ok) })
        try await app.testing().test(.GET, "/api/v1/folders/monitor", headers: headers, afterResponse: {
            let monitor = try $0.content.decode(FolderMonitor.self)
            #expect(monitor.scanIntervalSeconds == 60 && !monitor.automaticHighlights)
        })
        try await app.testing().test(.GET, "/api/v1/publishing/discord", headers: headers, afterResponse: { #expect($0.status == .ok) })
        try await app.testing().test(.GET, "/api/v1/coach", headers: headers, afterResponse: {
            #expect($0.status == .ok)
            let status = try $0.content.decode(CoachingStatus.self)
            #expect(status.reviews.isEmpty && status.analyzedRecordings.isEmpty)
        })
        let reactionCheck = "/api/v1/publishing/discord/deliveries/unknown/reactions"
        try await app.testing().test(.POST, reactionCheck, headers: headers, afterResponse: { #expect($0.status == .notFound) })
        try await app.testing().test(.GET, "/api/v1/publishing/discord/swiftbot", headers: headers,
                                     afterResponse: { #expect($0.status == .ok) })
        try await app.testing().test(.GET, "/api/v1/settings/player-links", headers: headers, afterResponse: {
            #expect($0.status == .ok)
            let status = try $0.content.decode(DiscordPlayerLinks.self)
            #expect(!status.paired)
        })
        try await app.testing().test(.PUT, "/api/v1/settings/player-links", headers: headers,
                                     body: ByteBuffer(string: #"{"embarkID":"Untracked#1234"}"#),
                                     afterResponse: { #expect($0.status == .badRequest) })
        try await app.testing().test(.GET, "/api/v1/swiftbot/replies", headers: ["Host": "10.36.4.8:8798"],
                                     afterResponse: { #expect($0.status == .forbidden) })
        try await app.testing().test(.PUT, "/api/v1/settings/instances", headers: headers,
                                     body: ByteBuffer(string: #"{"role":"parent"}"#), afterResponse: {
            let settings = try $0.content.decode(InstanceStatus.self)
            #expect(settings.role == .parent)
        })
        try await app.testing().test(.GET, "/api/v1/logs", headers: headers, afterResponse: { #expect($0.status == .ok) })
        let context = "/api/v1/settings/finals-id/automatic-context"
        try await app.testing().test(.GET, context, headers: headers, afterResponse: {
            let saved = try $0.content.decode(FinalsContextSettings.self)
            #expect(!saved.automatic)
        })
        try await app.testing().test(.PUT, context, headers: headers, body: ByteBuffer(string: #"{"automatic":true}"#),
                                     afterResponse: { #expect($0.status == .ok) })
        try await app.testing().test(.GET, context, headers: ["Host": "192.168.2.8:8798"], afterResponse: {
            let saved = try $0.content.decode(FinalsContextSettings.self)
            #expect(saved.automatic)
        })
        let teamPath = "/api/v1/settings/finals-id/team-key"
        try await app.testing().test(.PUT, teamPath, headers: headers, body: ByteBuffer(string: #"{"apiKey":"ftk_fixture_remote"}"#),
            afterResponse: {
                #expect($0.status == .ok)
                #expect(!$0.body.string.contains("ftk_fixture_remote"))
            })
        try await app.testing().test(.GET, teamPath, headers: ["Host": "192.168.2.8:8798"], afterResponse: {
            let saved = try $0.content.decode(ArenyzeSettingsStatus.self)
            #expect(saved.keySource == .settings && saved.lookupAvailable)
        })
        let file = root.appendingPathComponent(".finals-id-team-api-key")
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try await app.testing().test(.DELETE, teamPath, headers: headers, afterResponse: { #expect($0.status == .ok) })
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let playerPath = "/api/v1/settings/finals-id/player-keys"
        try await app.testing().test(.PUT, "/api/v1/settings/finals-roster", headers: headers,
            body: ByteBuffer(string: #"{"players":["Fixture#1234"]}"#), afterResponse: { #expect($0.status == .ok) })
        try await app.testing().test(.PUT, playerPath, headers: headers,
            body: ByteBuffer(string: #"{"embarkID":"Fixture#1234","apiKey":"ftk_fixture_remote_player"}"#), afterResponse: {
                #expect($0.status == .ok && !$0.body.string.contains("ftk_fixture_remote_player"))
                #expect($0.headers.first(name: "Cache-Control") == "private, no-store")
                let status = try $0.content.decode(FinalsPlayerKeysStatus.self)
                #expect(status.players.first?.configured == true)
            })
        try await app.testing().test(.GET, playerPath, headers: ["Host": "192.168.2.8:8798"], afterResponse: {
            #expect($0.status == .ok && !$0.body.string.contains("ftk_fixture_remote_player"))
            let status = try $0.content.decode(FinalsPlayerKeysStatus.self)
            #expect(status.players.first?.embarkID == "Fixture#1234" && status.players.first?.configured == true)
        })
        try await app.testing().test(.DELETE, playerPath, headers: headers,
            body: ByteBuffer(string: #"{"embarkID":"Fixture#1234"}"#), afterResponse: {
                #expect($0.status == .ok)
                let status = try $0.content.decode(FinalsPlayerKeysStatus.self)
                #expect(status.players.first?.configured == false)
            })
        let exports = "/api/v1/settings/clip-exports"
        try await app.testing().test(.PUT, exports, headers: headers,
                                     body: ByteBuffer(string: #"{"destination":"subfolder","presentation":"fullFrame","frameStyle":"contactSheet"}"#),
                                     afterResponse: { #expect($0.status == .ok) })
        try await app.testing().test(.PUT, exports, headers: headers,
                                     body: ByteBuffer(string: #"{"destination":"alongside"}"#), afterResponse: {
            let saved = try $0.content.decode(ClipExportSettings.self)
            #expect(saved.presentation == .fullFrame)
            #expect(saved.frameStyle == .contactSheet)
        })
        let crossOrigin: HTTPHeaders = ["Host": "10.36.4.8:8798", "Origin": "http://192.168.2.8:8798"]
        try await app.testing().test(.POST, reactionCheck, headers: crossOrigin, afterResponse: { #expect($0.status == .forbidden) })
        let commentary = "/api/v1/montages/\(UUID())/comments"
        try await app.testing().test(.POST, commentary, headers: headers, afterResponse: { #expect($0.status == .notFound) })
        try await app.testing().test(.POST, commentary, headers: crossOrigin, afterResponse: { #expect($0.status == .forbidden) })
        try await app.testing().test(.PUT, "/api/v1/settings/folder-processing", headers: crossOrigin, body: body,
                                     afterResponse: { #expect($0.status == .forbidden) })
        #expect(PhoneAccessConfiguration.isTrustedPeer("172.20.30.40"))
        #expect(PhoneAccessConfiguration.isTrustedPeer("100.90.30.40"))
        #expect(!PhoneAccessConfiguration.isTrustedPeer("203.0.113.5"))
        try await app.asyncShutdown()
    } catch {
        try await app.asyncShutdown()
        throw error
    }
}

@Test func childLibraryUsesThePairingKeyOnTheNetworkListener() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    var config = ServerConfiguration()
    config.storagePath = root.path
    config.webRoot = root.appendingPathComponent("web").path
    let store = try LibraryStore(path: root.appendingPathComponent("library.sqlite").path)
    let instances = InstanceHub(store: store, storage: root, webRoot: URL(fileURLWithPath: config.webRoot))
    _ = try await instances.setRole(.child)
    let key = try await instances.rotateShareKey()
    let host = "10.36.4.8:8798"
    let phone = try PhoneAccess(settings: .init(address: "auto", port: 8798), webRoot: config.webRoot, addresses: ["10.36.4.8"])
    let app = try await Application.make(.testing)
    let ingestor = FolderIngestor(store: store, configuration: config)
    let peer: HTTPHeaders = ["Host": host, "Authorization": "Bearer \(key)"]
    let records = "/api/v1/instance-share/library/recordings"
    let scan = "/api/v1/instance-share/library/scan"
    do {
        try configure(app, configuration: config, store: store, ingestor: ingestor,
                      worker: JobWorker(store: store) { _ in }, phone: phone, sharedInstances: instances)
        try await app.testing().test(.GET, records, headers: ["Host": host], afterResponse: { #expect($0.status == .unauthorized) })
        try await app.testing().test(.GET, records, headers: peer, afterResponse: {
            let page = try $0.content.decode(SharedRecordingPage.self)
            #expect(page.recordings.isEmpty)
        })
        try await app.testing().test(.POST, scan, headers: ["Host": host], afterResponse: { #expect($0.status == .unauthorized) })
        var crossOrigin = peer
        crossOrigin.add(name: .origin, value: "https://example.invalid")
        try await app.testing().test(.POST, scan, headers: crossOrigin, afterResponse: { #expect($0.status == .forbidden) })
        try await app.testing().test(.POST, scan, headers: peer, afterResponse: { #expect($0.status == .accepted) })
        let task = "/api/v1/instance-share/library/task"
        var taskHeaders = peer
        taskHeaders.add(name: .contentType, value: "application/json")
        let taskBody = ByteBuffer(string: #"{"action":"status"}"#)
        try await app.testing().test(.POST, task, headers: ["Host": host], body: taskBody,
            afterResponse: { #expect($0.status == .unauthorized) })
        try await app.testing().test(.POST, task, headers: taskHeaders, body: taskBody, afterResponse: {
            #expect($0.status == .ok)
            let status = try $0.content.decode(InstanceTaskResult.self)
            #expect(status.message.contains("online"))
        })
        try await app.testing().test(.PUT, "/api/v1/settings/instances", headers: peer, afterResponse: {
            #expect($0.status == .forbidden)
        })
        _ = try await instances.rotateShareKey()
        try await app.testing().test(.GET, records, headers: peer, afterResponse: { #expect($0.status == .unauthorized) })
        try await app.testing().test(.POST, scan, headers: peer, afterResponse: { #expect($0.status == .unauthorized) })
        await ingestor.stopNotifications()
        try await app.asyncShutdown()
    } catch {
        await ingestor.stopNotifications()
        try await app.asyncShutdown()
        throw error
    }
}

private func discordPayload(from body: Data) throws -> [String: Any] {
    let separator = try #require(body.range(of: Data("\r\n\r\n".utf8)))
    let end = try #require(body.range(of: Data("\r\n--highlighter-".utf8), in: separator.upperBound..<body.endIndex))
    return try #require(JSONSerialization.jsonObject(with: body[separator.upperBound..<end.lowerBound]) as? [String: Any])
}

private actor CapturedDiscordPosts {
    var count = 0
    var checks = 0
    var reactionChecks = 0

    func send(_ request: URLRequest, _ body: Data) throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        if request.httpMethod == "GET" {
            #expect(url.host == "discord.com")
            #expect(url.query == nil)
            #expect(body.isEmpty)
            if url.path.hasSuffix("/messages/123456789012345679") {
                reactionChecks += 1
                let message = #"{"id":"123456789012345679","content":"PRIVATE_FIXTURE_TEXT","reactions":[{"count":\#(reactionChecks + 3),"emoji":{"id":null,"name":"🔥"}},{"count":2,"emoji":{"id":"123456789012345682","name":"thumbsup_custom"}}]}"#
                return (Data(message.utf8), response)
            }
            checks += 1
            return (Data(#"{"id":"123456789012345678","type":1,"name":"Fixture channel","token":"SYNTHETIC_TOKEN_FOR_TESTS","guild_id":"123456789012345680","channel_id":"123456789012345681"}"#.utf8), response)
        }
        count += 1
        #expect(request.url?.host == "discord.com")
        #expect(request.url?.query == "wait=true")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
        let prefix = count == 1 ? "daily-highlights" : "highlighter"
        #expect(body.range(of: Data("name=\"files[0]\"; filename=\"\(prefix)-2026-12-04.mp4\"".utf8)) != nil)
        let payload = try discordPayload(from: body)
        #expect(payload["content"] as? String == (count == 1 ? "Highlights from 4 December 2026" : "Recorded 4 December 2026"))
        #expect(payload["embeds"] == nil) // This test deliberately uses a non-video fixture.
        #expect((payload["allowed_mentions"] as? [String: [String]])?["parse"] == [])
        #expect((payload["attachments"] as? [[String: Any]])?.first?["filename"] as? String == "\(prefix)-2026-12-04.mp4")
        #expect(body.range(of: Data("SYNTHETIC_DISCORD_ATTACHMENT".utf8)) != nil)
        let result = Data(#"{"id":"123456789012345679","guild_id":"123456789012345680","channel_id":"123456789012345681"}"#.utf8)
        return (result, response)
    }
}

private actor ScheduledUploadFixture {
    private(set) var count = 0
    private(set) var receivedBytes: [Int] = []
    private(set) var captions: [String] = []
    private var acceptedBytes: Int?
    let expectsCover: Bool

    init(acceptedBytes: Int? = nil, expectsCover: Bool = false) {
        self.acceptedBytes = acceptedBytes
        self.expectsCover = expectsCover
    }

    func changeLimit(to bytes: Int) { acceptedBytes = bytes }

    func send(_ request: URLRequest, _ body: Data) throws -> (Data, HTTPURLResponse) {
        count += 1
        let url = try #require(request.url)
        #expect(request.httpMethod == "POST" && url.host == "discord.com")
        #expect(body.range(of: Data("ftyp".utf8)) != nil)
        let payload = try discordPayload(from: body)
        captions.append(try #require(payload["content"] as? String))
        if expectsCover {
            let embeds = try #require(payload["embeds"] as? [[String: Any]])
            #expect((embeds.first?["image"] as? [String: String])?["url"] == "attachment://reel-cover.jpg")
            #expect((payload["attachments"] as? [[String: Any]])?.last?["filename"] as? String == "reel-cover.jpg")
            #expect(body.range(of: Data("name=\"files[1]\"; filename=\"reel-cover.jpg\"".utf8)) != nil)
        } else {
            #expect(payload["embeds"] == nil)
            #expect((payload["attachments"] as? [[String: Any]])?.count == 1)
            #expect(body.range(of: Data("name=\"files[1]\"".utf8)) == nil)
        }
        receivedBytes.append(body.count)
        if let acceptedBytes, body.count > acceptedBytes {
            let response = try #require(HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil))
            return (Data(#"{"code":50045,"message":"File uploaded exceeds the maximum size"}"#.utf8), response)
        }
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (Data(#"{"id":"123456789012345679"}"#.utf8), response)
    }
}

@Test(arguments: [false, true])
func discordSizeRejectionRetriesWithSmallerAttachmentFromSameReel(legacyFailure: Bool) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let exports = root.appendingPathComponent("exports")
    try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try LibraryStore(path: root.appendingPathComponent("library.sqlite").path)
    let options = DailyMontageRequest(day: "2026-12-04", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                      transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 45)
    let plan = DailyMontagePlan(request: options, clips: [.init(recordingID: UUID(), sourceFingerprint: "fixture",
                                                              sourceReelID: UUID(), recordingTitle: "Fixture", start: 0, end: 2)])
    let job = try await store.enqueueMontage(plan)
    _ = try await store.claimNext()
    let movie = exports.appendingPathComponent(ReelReport.filename(jobID: job.id))
    try await writeScheduledVideoFixture(movie)
    // An ISO BMFF free box pads this synthetic MP4 past the simulated webhook limit.
    let padding = legacyFailure ? 88_300_000 : 5_000_000
    var boxSize = UInt32(padding + 8).bigEndian
    let file = try FileHandle(forWritingTo: movie)
    try file.seekToEnd()
    try file.write(contentsOf: withUnsafeBytes(of: &boxSize) { Data($0) })
    try file.write(contentsOf: Data("free".utf8))
    try file.truncate(atOffset: file.offset() + UInt64(padding))
    try file.close()
    let size = try #require(movie.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    try await store.completeMontage(MontageReport(jobID: job.id, plan: plan,
        artifact: ReelArtifact(duration: 2, width: 320, height: 180, videoCodec: "avc1", audioTracks: 0, fileSize: Int64(size))))

    let fallback = legacyFailure ? 50 : 5
    let fixture = ScheduledUploadFixture(acceptedBytes: fallback * 1_000_000 - 100_000, expectsCover: true)
    let transport = DiscordTransport { request, payload in try await fixture.send(request, payload) }
    let publisher = DiscordPublisher(store: store, storage: root, webRoot: root.appendingPathComponent("web"), transport: transport)
    var schedule = DiscordSchedule()
    schedule.uploadLimitMB = legacyFailure ? 100 : 250
    schedule.includeCoverImage = true
    let settings = try JSONSerialization.jsonObject(with: JSONCoding.encoder().encode(schedule))
    let payload = try JSONSerialization.data(withJSONObject: [
        "schedule": settings,
        "webhook": "https://discord.com/api/webhooks/123456789012345678/SYNTHETIC_TOKEN_FOR_TESTS",
    ])
    _ = try await publisher.update(JSONCoding.decoder().decode(DiscordSettingsUpdate.self, from: payload))
    let delivery = try await publisher.queue(reelID: job.id)
    if legacyFailure {
        var failed = delivery
        failed.state = .failed
        failed.attempts = 1
        failed.attachmentBytes = size
        failed.attachmentCompressed = false
        failed.detail = "Discord rejected the attachment size. Lower the upload limit in Publishing and retry, or use a shorter reel."
        try await store.updateDiscordDelivery(failed)
        let status = try await publisher.status()
        #expect(status.builds?.first(where: { $0.reelID == job.id })?.state == .completed)
        _ = try await publisher.retry(delivery.id)
    } else {
        try await publisher.tick()
    }
    let queued = try #require(await publisher.status(reelID: job.id).deliveries.first)
    #expect(queued.id == delivery.id && queued.state == .queued && queued.fallbackLimitMB == fallback)
    if !legacyFailure { #expect(queued.detail?.contains("rejected the attachment size") == true) }
    try await publisher.tick()
    let posted = try #require(await publisher.status(reelID: job.id).deliveries.first)
    #expect(posted.id == delivery.id && posted.state == .posted && posted.attachmentCompressed == true)
    #expect(await fixture.receivedBytes.count == (legacyFailure ? 1 : 2))
    #expect(try await store.jobs().count == 1)

    if legacyFailure {
        // An older app saved 50 MB for this same destination. The next scheduled upload can now fit at full size.
        let settingsFile = root.appendingPathComponent(".discord-publishing.json")
        var saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: settingsFile)) as? [String: Any])
        saved["acceptedFallbackMB"] = fallback
        var savedSchedule = try #require(saved["schedule"] as? [String: Any])
        savedSchedule["enabled"] = true
        saved["schedule"] = savedSchedule
        try JSONSerialization.data(withJSONObject: saved).write(to: settingsFile)
        let restarted = DiscordPublisher(store: store, storage: root, webRoot: root.appendingPathComponent("web"), transport: transport)
        let nextRequest = DailyMontageRequest(day: "2026-12-05", timeZone: options.timeZone, dateBasis: options.dateBasis,
            transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 45)
        let nextPlan = DailyMontagePlan(request: nextRequest, clips: plan.clips)
        let session = try await store.scheduleDiscordMontage(nextPlan, day: nextRequest.day, webhookID: delivery.webhookID, now: Date())
        _ = try await store.claimNext()
        try FileManager.default.linkItem(at: movie, to: exports.appendingPathComponent(ReelReport.filename(jobID: session.reelID)))
        try await store.completeMontage(.init(jobID: session.reelID, plan: nextPlan,
            artifact: ReelArtifact(duration: 2, width: 320, height: 180, videoCodec: "avc1", audioTracks: 0, fileSize: Int64(size))))
        await fixture.changeLimit(to: 100_000_000)
        try await restarted.tick()
        let published = try #require(await store.discordDelivery(session.id))
        #expect(published.scheduled && published.state == .posted && published.attempts == 1)
        #expect(published.attachmentBytes == size && published.attachmentCompressed == false)
        #expect(await fixture.receivedBytes.count == 2)
    }
}

private func writeScheduledVideoFixture(_ url: URL, seconds: Int = 2) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180,
    ])
    writer.add(input)
    try #require(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    var buffer: CVPixelBuffer?
    let pool = try #require(adaptor.pixelBufferPool)
    try #require(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess)
    let frame = try #require(buffer)
    CVPixelBufferLockBaseAddress(frame, [])
    CVPixelBufferGetBaseAddress(frame)?.initializeMemory(as: UInt8.self, repeating: 96, count: CVPixelBufferGetDataSize(frame))
    CVPixelBufferUnlockBaseAddress(frame, [])
    let deadline = ContinuousClock().now.advanced(by: .seconds(10))
    for index in 0..<(seconds * 15) {
        while !input.isReadyForMoreMediaData {
            try #require(writer.status == .writing && ContinuousClock().now < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(adaptor.append(frame, withPresentationTime: CMTime(value: Int64(index), timescale: 15)))
    }
    writer.endSession(atSourceTime: CMTime(value: Int64(seconds), timescale: 1))
    input.markAsFinished()
    await writer.finishWriting()
    try #require(writer.status == .completed)
}

@Test func parentPullsAChildAngleForOneScheduledDiscordPost() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let child = root.appendingPathComponent("child")
    let parent = root.appendingPathComponent("parent")
    let web = root.appendingPathComponent("web")
    for path in [child, parent.appendingPathComponent("exports"), web] {
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
    }
    let childStore = try LibraryStore(path: child.appendingPathComponent("library.sqlite").path)
    let parentStore = try LibraryStore(path: parent.appendingPathComponent("library.sqlite").path)
    let capture = try Date.ISO8601FormatStyle().parse("2026-12-12T12:00:00Z")
    let post = try Date.ISO8601FormatStyle().parse("2026-12-13T08:00:00Z")
    // Synthetic media and synthetic HUD observations on two independent instances.
    func finishSource(store: LibraryStore, storage: URL, player: String, targets: [(HUDCueKind, Double, String)],
                      publish: Bool = true, linkMatch: Bool = true) async throws -> (Recording, UUID) {
        let duration = 12.0
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let original = storage.appendingPathComponent("synthetic-original.mp4")
        try await writeScheduledVideoFixture(original, seconds: Int(duration))
        try FileManager.default.setAttributes([.modificationDate: capture], ofItemAtPath: original.path)
        let size = try #require(original.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        var recording = Recording(path: original.path, folder: WatchedFolder(id: "fixture", path: storage.path, player: player),
                                  fingerprint: player, fileSize: Int64(size), modified: capture.timeIntervalSince1970)
        try await store.insert(recording)
        let importJob = try #require(await store.claimNext())
        recording.state = .ready
        recording.metadata = MediaMetadata(duration: duration, width: 320, height: 180, frameRate: 15, codec: "avc1", creationDate: capture)
        let thumbnails = storage.appendingPathComponent("thumbnails")
        try FileManager.default.createDirectory(at: thumbnails, withIntermediateDirectories: true)
        let thumbnail = thumbnails.appendingPathComponent(recording.id.uuidString + ".jpg")
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: original))
        let frame = try await generator.image(at: .zero)
        let destination = try #require(CGImageDestinationCreateWithURL(thumbnail as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, frame.image, nil)
        try #require(CGImageDestinationFinalize(destination))
        recording.thumbnail = true
        try await store.finishImport(recording, jobID: importJob.id, automaticHighlights: false)
        let job = try await store.enqueueReel(recordingID: recording.id, range: nil)
        _ = try await store.claimNext()
        let cues = targets.map { kind, time, target in
            var cue = HUDCue(kind: kind, timestamp: time, evidence: "Synthetic match evidence", ocrConfidence: 0.96,
                             perspective: .firstPerson, player: player)
            cue.samples = 2
            if kind == .assist { cue.assistTarget = target } else { cue.eliminationTarget = target }
            return cue
        }
        var artifact: ReelArtifact?
        if publish {
            let name = PublishedClip.exportName(for: "fixture", jobID: job.id)
            let export = storage.appendingPathComponent(name)
            try FileManager.default.copyItem(at: original, to: export)
            let digest = try MediaFingerprint.sha256(export)
            let modified = try #require(export.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            let rendered = ReelArtifact(duration: duration, width: 320, height: 180, videoCodec: "avc1", audioTracks: 0, fileSize: Int64(size))
            try await store.registerClip(.init(directory: storage.resolvingSymlinksInPath().path, filename: name,
                fingerprint: digest, modified: modified.timeIntervalSince1970, artifact: rendered), jobID: job.id)
            artifact = rendered
        }
        let segment = ReelSegment(start: 0, end: duration, cues: cues.map(\.id), activity: cues.map(ReelActivityCue.init))
        try await store.completeReel(ReelReport(jobID: job.id, recordingID: recording.id, sourceFingerprint: recording.fingerprint,
            detector: "synthetic", detectorVersion: 7, range: .init(start: 0, end: duration), decodedFrames: 0, sampledFrames: 0,
            scanSeconds: 0, cues: cues, segments: publish ? [segment] : [], artifact: artifact))
        if linkMatch {
            _ = try await store.linkMatch(.init(source: .finalsID, embarkID: player + "#0042", mode: "Ranked",
                startedAt: capture, endedAt: capture.addingTimeInterval(180), providerMatchID: "fixture-match",
                rounds: [.init(id: "fixture-round", startedAt: capture, endedAt: capture.addingTimeInterval(180), map: "Monaco")]),
                to: recording.id)
        }
        return (recording, job.id)
    }
    let (local, _) = try await finishSource(store: parentStore, storage: parent, player: "Alice",
        targets: [(.elimination, 2, "OPPONENT"), (.elimination, 7, "OPPONENTTWO")])
    let (remote, remoteJob) = try await finishSource(store: childStore, storage: child, player: "Bob",
        targets: [(.assist, 2.15, "OPPONENT")])
    let childHub = InstanceHub(store: childStore, storage: child, webRoot: web)
    _ = try await childHub.setRole(.child)
    let key = try await childHub.rotateShareKey()
    let parentHub = InstanceHub(store: parentStore, storage: parent, webRoot: web)
    _ = try await parentHub.setRole(.parent)
    let app = try await Application.make(.testing)
    var listening = false
    do {
        var config = ServerConfiguration()
        config.storagePath = child.path
        config.webRoot = web.path
        config.watchedFolders = [WatchedFolder(id: "fixture", path: child.path)]
        try configure(app, configuration: config, store: childStore, ingestor: FolderIngestor(store: childStore, configuration: config),
                      worker: JobWorker(store: childStore) { _ in }, sharedInstances: childHub)
        try await app.testing().test(.GET, "/api/v1/instance-share/reels/\(remoteJob)", headers: ["Host": "127.0.0.1:8797"],
                                     afterResponse: { #expect($0.status == .unauthorized) })
        try await app.testing().test(.GET, "/api/v1/instance-share/library/recordings/\(remote.id)/video",
                                     headers: ["Host": "127.0.0.1:8797"], afterResponse: { #expect($0.status == .unauthorized) })
        try await app.asyncBoot()
        try await app.server.start(address: .hostname("127.0.0.1", port: 0))
        listening = true
        let port = try #require(app.http.server.shared.localAddress?.port)
        let address = try #require(URL(string: "http://127.0.0.1:\(port)"))
        _ = try await parentHub.saveChild(name: "Bob’s Mac", address: address, key: key)
        let childID = try #require(try await parentHub.status().children.first?.id)
        let childStatus = try await parentHub.childTask(childID, command: .init(action: .status))
        #expect(childStatus.message.contains("online"))
        let shared = try #require(await parentHub.childLibraries().first?.page?.recordings.first)
        #expect(shared.id == remote.id && shared.highlightOutcome == .exported)
        let payload = String(decoding: try JSONCoding.encoder().encode(shared), as: UTF8.self)
        #expect(!payload.contains(remote.sourcePath) && !payload.contains("fingerprint"))
        let fixture = ScheduledUploadFixture()
        let transport = DiscordTransport { request, payload in try await fixture.send(request, payload) }
        let childPublisher = DiscordPublisher(store: childStore, storage: child, webRoot: web, transport: transport, instances: childHub)
        let publisher = DiscordPublisher(store: parentStore, storage: parent, webRoot: web, transport: transport, instances: parentHub)
        let settings = try JSONCoding.decoder().decode(DiscordSettingsUpdate.self, from: Data("""
            {"webhook":"https://discord.com/api/webhooks/123456789012345678/SYNTHETIC_TOKEN_FOR_TESTS",
             "schedule":{"enabled":true,"time":"08:00","timeZone":"UTC","dateBasis":"recorded","maxSeconds":30,
             "players":[],"savedPlayersOnly":false}}
            """.utf8))
        _ = try await childPublisher.update(settings, now: post.addingTimeInterval(-90))
        try await childPublisher.tick(now: post)
        #expect(try await childPublisher.status(now: post).managedByParent == true)
        #expect(try await childStore.discordDeliveries().isEmpty)
        let connected = try #require(await parentHub.status().children.first)
        let image = try await parentHub.childRecordingThumbnail(connected.id, recordingID: remote.id)
        #expect(CGImageSourceCreateWithData(image as CFData, nil) != nil)
        let requested = try await parentHub.recheckChildRecording(connected.id, recordingID: remote.id)
        #expect(requested.queued == 1)
        let pending = try #require(await childStore.jobs().first { $0.state == .queued && $0.type == .highlightReel })
        #expect(pending.recordingID == remote.id && pending.analysisSourceID == nil)
        let day = try JSONCoding.decoder().decode(RecordingRecheckDay.self,
            from: Data(#"{"day":"2026-12-13","timeZone":"Pacific/Auckland"}"#.utf8))
        let duplicate = try await parentHub.recheckChildDay(connected.id, day: day)
        #expect(duplicate.alreadyQueued == 1 && duplicate.queued == 0)
        _ = try await publisher.update(settings, now: post.addingTimeInterval(-90))
        try await publisher.tick(now: post)
        #expect(try await publisher.status(now: post).waiting?.contains("Bob’s Mac") == true)
        #expect(try await parentStore.discordDeliveries().isEmpty)
        try await childStore.appendDiagnostic(.init(area: .processing, level: .warning, reference: pending.id.uuidString,
            message: "Synthetic diagnostic at \(remote.sourcePath) with Bearer synthetic-support-key."))
        let parentApp = try await Application.make(.testing)
        do {
            var parentConfig = ServerConfiguration()
            parentConfig.storagePath = parent.path
            parentConfig.webRoot = web.path
            try configure(parentApp, configuration: parentConfig, store: parentStore,
                          ingestor: FolderIngestor(store: parentStore, configuration: parentConfig),
                          worker: JobWorker(store: parentStore) { _ in }, sharedInstances: parentHub)
            let path = "/api/v1/instances/\(connected.id)/recordings/\(remote.id)"
            let host: HTTPHeaders = ["Host": "127.0.0.1:8797"]
            try await parentApp.testing().test(.GET, "/api/v1/troubleshooting", headers: host, afterResponse: {
                let support = try $0.content.decode(TroubleshootingReport.self)
                #expect(support.schemaVersion == 1 && support.local.role == .parent)
                #expect(support.children.first?.status?.queuedJobs == 1)
                #expect(support.children.first?.status?.recentJobs.first?.id == pending.id)
                #expect(!$0.body.string.contains(remote.sourcePath) && !$0.body.string.contains(key))
            })
            try await parentApp.testing().test(.GET, "/api/v1/games?before=\(post.timeIntervalSince1970)", headers: host, afterResponse: {
                let library = try $0.content.decode(GameLibrary.self)
                let game = try #require(library.games.first)
                #expect(game.maps == ["Monaco"])
                #expect(game.players.map(\.embarkID) == ["Alice#0042", "Bob#0042"])
                #expect(Set(game.perspectives.map(\.recordingID)) == [local.id, remote.id])
                #expect(game.perspectives.first { $0.recordingID == remote.id }?.childID == connected.id)
                #expect(!$0.body.string.contains(remote.sourcePath) && !$0.body.string.contains(key))
            })
            try await parentApp.testing().test(.GET, path, headers: host, afterResponse: {
                let detail = try $0.content.decode(SharedRecordingDetail.self)
                #expect(detail.job?.id == pending.id && detail.highlightID == remoteJob)
                #expect(detail.logs.first?.message.contains("[local path]") == true)
                #expect(!$0.body.string.contains("synthetic-support-key"))
            })
            let original = try Data(contentsOf: URL(fileURLWithPath: remote.sourcePath))
            for resource in ["/video", "/highlights/\(remoteJob)"] {
                try await parentApp.testing().test(.GET, path + resource,
                    headers: ["Host": "127.0.0.1:8797", "Range": "bytes=4-23"], afterResponse: {
                    #expect($0.status == .partialContent)
                    #expect($0.headers.first(name: .contentRange) == "bytes 4-23/\(original.count)")
                    #expect(Array($0.body.readableBytesView) == Array(original[4..<24]))
                })
            }
            try await parentApp.testing().test(.GET, path + "/video",
                headers: ["Host": "127.0.0.1:8797", "Range": "bytes=\(original.count)-"], afterResponse: {
                #expect($0.status == .rangeNotSatisfiable)
                #expect($0.headers.first(name: .contentRange) == "bytes */\(original.count)")
            })
            let wrong = "/api/v1/instances/\(connected.id)/recordings/\(local.id)"
            try await parentApp.testing().test(.POST, wrong + "/jobs/\(pending.id)/cancel", headers: host, afterResponse: {
                #expect($0.status == .badGateway)
            })
            #expect(try await childStore.job(pending.id)?.state == .queued)
            for action in ["cancel", "retry", "cancel"] {
                try await parentApp.testing().test(.POST, path + "/jobs/\(pending.id)/" + action, headers: host, afterResponse: {
                    #expect($0.status == .accepted)
                })
            }
            try await parentApp.asyncShutdown()
        } catch {
            try await parentApp.asyncShutdown()
            throw error
        }
        #expect(try await childStore.job(pending.id)?.state == .cancelled)
        try await publisher.tick(now: post.addingTimeInterval(20))
        let queued = try #require(await parentStore.discordDeliveries().first)
        let plan = try #require(await parentStore.montagePlan(queued.reelID))
        #expect(plan.presentation == .framed)
        #expect(plan.clips.map(\.recordingID) == [local.id, remote.id, local.id])
        #expect(plan.clips.allSatisfy { $0.arena == ReelArena(map: "Monaco", mode: "Ranked") })
        #expect(plan.childSummaries?.first?.name == "Bob’s Mac")
        #expect(plan.childSummaries?.first?.availableHighlights == 1)
        #expect(plan.childSummaries?.first?.eligiblePlays == 1)
        #expect(plan.clips.first?.playerCard?.embarkID == "Alice#0042")
        let angle = try #require(plan.clips.first { $0.alternateAngle == true })
        #expect(angle.cameraCut == true && plan.clips.last?.cameraCut == true)
        let media = try #require(angle.child)
        let first = try await parentHub.stagedMedia(for: media, reelID: remoteJob, jobID: queued.reelID)
        let replacementKey = try await childHub.rotateShareKey()
        let retry = try await parentHub.stagedMedia(for: media, reelID: remoteJob, jobID: queued.reelID)
        #expect(first == retry)
        let outputs = ClipOutputs(store: parentStore, storage: parent, webRoot: web)
        let pipeline = DailyMontagePipeline(store: parentStore, outputs: outputs, instances: parentHub) {
            URL(fileURLWithPath: $0.sourcePath)
        }
        try await JobWorker(store: parentStore) { try await pipeline.process($0) }.tick()
        let build = try #require(await parentStore.job(queued.reelID))
        try #require(build.state == .completed, "\(build.error ?? "Missing result")")
        #expect(try await parentStore.montage(queued.reelID)?.artifact.videoCodec == "avc1")
        #expect(!FileManager.default.fileExists(atPath: first.path))
        try await publisher.tick(now: post.addingTimeInterval(30))
        #expect(try await publisher.runLatestSession(now: post.addingTimeInterval(40)).id == queued.id)
        try await publisher.tick(now: post.addingTimeInterval(55))
        #expect(await fixture.count == 1)

        let (raw, _) = try await finishSource(store: childStore, storage: child.appendingPathComponent("raw"),
            player: "Charlie", targets: [(.assist, 7.15, "OPPONENTTWO")], publish: false, linkMatch: false)
        try await parentStore.saveFinalsHistory([.init(source: .finalsID, embarkID: "Charlie#0042", mode: "Ranked",
            startedAt: capture, endedAt: capture.addingTimeInterval(180), providerMatchID: "fixture-match",
            rounds: [.init(id: "fixture-round", startedAt: capture, endedAt: capture.addingTimeInterval(180))])])
        _ = try await parentHub.saveChild(name: "Bob’s Mac", address: address, key: replacementKey)
        let renderApp = try await Application.make(.testing)
        var renderListening = false
        do {
            var parentConfig = ServerConfiguration()
            parentConfig.storagePath = parent.path
            parentConfig.webRoot = web.path
            let liveWorker = JobWorker(store: parentStore) { _ in }
            try configure(renderApp, configuration: parentConfig, store: parentStore,
                          ingestor: FolderIngestor(store: parentStore, configuration: parentConfig),
                          worker: liveWorker, sharedInstances: parentHub)
            try await renderApp.asyncBoot()
            try await renderApp.server.start(address: .hostname("127.0.0.1", port: 0))
            renderListening = true
            let port = try #require(renderApp.http.server.shared.localAddress?.port)
            let localOrigin = try #require(URL(string: "http://127.0.0.1:\(port)"))
            let rawRoute = "/api/v1/instances/\(connected.id)/recordings/\(raw.id)/video"
            try await renderApp.testing().test(.GET, rawRoute + "?fingerprint=outdated",
                headers: ["Host": "127.0.0.1:8797", "Range": "bytes=0-31"], afterResponse: {
                    #expect($0.status == .conflict)
                })
            let request = DailyMontageRequest(day: "2026-12-12", timeZone: "UTC", dateBasis: .recorded,
                transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 30, players: ["alice", "charlie"])
            let job = try await DailyMontagePipeline.enqueue(request, in: parentStore, instances: parentHub)
            let plan = try #require(await parentStore.montagePlan(job.id))
            #expect(plan.clips.map(\.recordingID) == [local.id, raw.id])
            let originalAngle = try #require(plan.clips.first { $0.childRecording != nil })
            #expect(originalAngle.alternateAngle == true && originalAngle.cameraCut == true && originalAngle.playerCard?.name == "Charlie")
            #expect(plan.childSummaries?.first?.availableHighlights == 1)
            let renderer = DailyMontagePipeline(store: parentStore, outputs: outputs, instances: parentHub, localOrigin: localOrigin) {
                URL(fileURLWithPath: $0.sourcePath)
            }
            try await JobWorker(store: parentStore) { try await renderer.process($0) }.tick()
            let completed = try #require(await parentStore.job(job.id))
            try #require(completed.state == .completed, "\(completed.error ?? "Missing result")")
            #expect(try await parentStore.montage(job.id)?.plan.clips.count == 2)
            try await renderApp.testing().test(.GET, "/api/v1/montages/\(job.id)/poster",
                headers: ["Host": "127.0.0.1:8797"], afterResponse: {
                    #expect($0.status == .ok)
                    #expect($0.headers.first(name: .cacheControl) == "private, max-age=3600")
                    #expect($0.body.readableBytesView.starts(with: [0xff, 0xd8, 0xff]))
                })
            await renderApp.server.shutdown()
            renderListening = false
            try await renderApp.asyncShutdown()
        } catch {
            if renderListening { await renderApp.server.shutdown() }
            try await renderApp.asyncShutdown()
            throw error
        }
        await app.server.shutdown()
        listening = false
        try await app.asyncShutdown()
    } catch {
        if listening { await app.server.shutdown() }
        try await app.asyncShutdown()
        throw error
    }
}

@Test func processingLogsSurviveRetryAndRedactCredentials() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let database = root.appendingPathComponent("library.sqlite").path
    let store = try LibraryStore(path: database)
    let recording = Recording(path: root.appendingPathComponent("fixture.mp4").path, folder: .init(id: "fixture", path: root.path),
                              fingerprint: "fixture", fileSize: 1, modified: 1)
    try await store.insert(recording)
    var job = try #require(await store.claimNext())
    job.state = .failed
    job.error = "Export failed. https://discord.com/api/webhooks/123/example_secret ftk_example_secret"
    try await store.save(job)
    try await store.retry(job.id)
    let reopened = try LibraryStore(path: database)
    let logs = try await reopened.diagnostics(area: .processing, reference: job.id.uuidString)
    #expect(logs.count == 2)
    #expect(logs.first?.message.contains("Retry 1") == true)
    #expect(logs.last?.message.contains("Export failed. [redacted] [redacted]") == true)
    #expect(try await reopened.diagnostics(area: .publishing, reference: job.id.uuidString).isEmpty)
}

@Test func finalsMatchTimelineCanAlignMultipleMatchesAndRejectAmbiguousCaptureTimes() throws {
    // Synthetic provider windows and first-person OCR observations.
    let date = try Date.ISO8601FormatStyle().parse("2026-12-12T12:00:00Z")
    var recording = Recording(path: "/fixture.mp4", folder: .init(id: "fixture", path: "/"),
                              fingerprint: "fixture", fileSize: 1, modified: date.timeIntervalSince1970)
    recording.metadata = MediaMetadata(duration: 220, width: 320, height: 180, frameRate: 30, codec: "synthetic", creationDate: date)
    let clock = RecordingMatchClock(recording: recording)
    func match(_ id: String, start: Int, end: Int) -> MatchSnapshot {
        let lower = date.addingTimeInterval(Double(start)), upper = date.addingTimeInterval(Double(end))
        return MatchSnapshot(source: .finalsID, embarkID: "Fixture#0042", mode: "Ranked", startedAt: lower, endedAt: upper,
                             providerMatchID: id, rounds: [.init(id: id + "-round", startedAt: lower, endedAt: upper)])
    }
    let cues = [20.0, 140.0].map { time in
        var cue = HUDCue(kind: .elimination, timestamp: time, evidence: "Synthetic HUD", ocrConfidence: 0.95,
                         perspective: .firstPerson, player: "Fixture")
        cue.samples = 2
        return cue
    }
    let matches = [match("one", start: 0, end: 100), match("two", start: 110, end: 210)]
    let timeline = RecordingMatchTimeline.infer(clock: clock, matches: matches, cues: cues, confirmedMatchID: nil)
    #expect(timeline.map(\.id) == ["one", "two"])
    #expect(timeline.last?.range.start == 110 && timeline.last?.rounds.first?.id == "two-round")
    let ambiguous = matches + [match("earlier-one", start: -220, end: -120), match("earlier-two", start: -110, end: -10)]
    #expect(RecordingMatchTimeline.infer(clock: clock, matches: ambiguous, cues: cues, confirmedMatchID: nil).isEmpty)
    #expect(RecordingMatchTimeline.infer(clock: clock, matches: ambiguous, cues: cues, confirmedMatchID: "one") == timeline)
}

@Test func aSessionCanUsePartOfARecordingThatStartedBeforeIt() throws {
    let origin = Date(timeIntervalSince1970: 1_000)
    var recording = Recording(path: "/synthetic.mp4", folder: .init(id: "fixture", path: "/"),
                              fingerprint: "fixture", fileSize: 1, modified: 1_000)
    recording.recordedAt = origin
    recording.metadata = MediaMetadata(duration: 240, width: 320, height: 180, frameRate: 30, codec: "synthetic", creationDate: origin)
    let report = ReelReport(jobID: UUID(), recordingID: recording.id, sourceFingerprint: recording.fingerprint,
        detector: "synthetic", detectorVersion: 6, range: .init(start: 0, end: 240), decodedFrames: 0, sampledFrames: 0,
        scanSeconds: 0, cues: [], segments: [], artifact: nil)
    let source = MontageSource(recording: recording, report: report)
    let window = DateInterval(start: origin.addingTimeInterval(100), duration: 100)
    let span = RecordingMatchSpan(id: "fixture-match", mode: "Ranked", embarkID: "Fixture#0001",
        captureStart: origin, range: .init(start: 75, end: 190), rounds: [])
    #expect(InstanceHub.sessionRange(source, window: window, dateBasis: .recorded, timeline: [span]) == .init(start: 100, end: 200))
    #expect(InstanceHub.sessionRange(source, window: window, dateBasis: .recorded, timeline: []) == nil)
    #expect(InstanceHub.sessionRange(source, window: window, dateBasis: .imported, timeline: [span]) == report.range)
}

@Test func overnightSchedulerBuildsAndUploadsWithoutAManualReel() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let captures = root.appendingPathComponent("captures")
    let storage = root.appendingPathComponent("storage")
    let web = root.appendingPathComponent("web")
    for directory in [captures, storage.appendingPathComponent("exports"), storage.appendingPathComponent("temporary"), web] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    let source = captures.appendingPathComponent("synthetic-scheduled-recording.mp4")
    try await writeScheduledVideoFixture(source)
    let store = try LibraryStore(path: storage.appendingPathComponent("library.sqlite").path)
    let fixture = ScheduledUploadFixture()
    let transport = DiscordTransport { request, payload in try await fixture.send(request, payload) }
    let publisher = DiscordPublisher(store: store, storage: storage, webRoot: web, transport: transport)
    let post = try Date.ISO8601FormatStyle().parse("2026-12-04T20:00:00Z")
    func change(savedPlayersOnly: Bool) throws -> DiscordSettingsUpdate {
        let data = Data("""
            {"webhook":"https://discord.com/api/webhooks/123456789012345678/SYNTHETIC_TOKEN_FOR_TESTS",
             "schedule":{"enabled":true,"time":"09:00","timeZone":"Pacific/Auckland","dateBasis":"recorded",
             "maxSeconds":30,"players":["AnotherPlayer"],"sessionStart":"21:00","sessionEnd":"02:00",
             "savedPlayersOnly":\(savedPlayersOnly)}}
            """.utf8)
        return try JSONCoding.decoder().decode(DiscordSettingsUpdate.self, from: data)
    }
    _ = try await publisher.update(change(savedPlayersOnly: true), now: post.addingTimeInterval(-120))

    let recordedAt = try Date.ISO8601FormatStyle().parse("2026-12-04T12:00:00Z")
    var recording = Recording(path: source.path, folder: WatchedFolder(id: "fixture", path: captures.path),
                              fingerprint: "fixture", fileSize: Int64(try #require(source.resourceValues(forKeys: [.fileSizeKey]).fileSize)),
                              modified: recordedAt.timeIntervalSince1970)
    try await store.insert(recording)
    let importJob = try #require(await store.claimNext())
    recording.state = .ready
    recording.metadata = MediaMetadata(duration: 2, width: 320, height: 180, frameRate: 15, codec: "avc1")
    try await store.finishImport(recording, jobID: importJob.id, automaticHighlights: true)
    try await publisher.tick(now: post)
    #expect(try await publisher.status(now: post).waiting?.contains("finish analysis") == true)

    let analysis = try #require(await store.claimNext())
    let cues = [0.5, 0.9].map { time in
        var cue = HUDCue(kind: .elimination, timestamp: time, evidence: "Synthetic cue", ocrConfidence: 1)
        cue.samples = 2
        return cue
    }
    let segment = ReelSegment(start: 0, end: 1.9, cues: cues.map(\.id))
    try await store.completeReel(ReelReport(jobID: analysis.id, recordingID: recording.id, sourceFingerprint: recording.fingerprint,
        detector: "synthetic-fixture", detectorVersion: 1, range: ScanRange(start: 0, end: 2),
        decodedFrames: 0, sampledFrames: 0, scanSeconds: 0, cues: cues, segments: [segment], artifact: nil))
    let analyzed = post.addingTimeInterval(20)
    try await publisher.tick(now: analyzed)
    #expect(try await publisher.status(now: analyzed).waiting?.contains("saved players") == true)
    #expect(try await store.jobs().allSatisfy { $0.type != .dailyMontage })

    // Changing the roster filter after the posting time must allow the session to catch up.
    _ = try await publisher.update(change(savedPlayersOnly: false), now: analyzed)
    try await publisher.tick(now: analyzed)
    let beforeBuild = try await publisher.status(now: analyzed)
    let queued = try #require(beforeBuild.deliveries.first)
    #expect(queued.scheduled && queued.day == "2026-12-04")
    #expect(beforeBuild.builds?.first?.state == .queued)
    #expect(await fixture.count == 0)
    let outputs = ClipOutputs(store: store, storage: storage, webRoot: web)
    let pipeline = DailyMontagePipeline(store: store, outputs: outputs) { _ in source }
    let worker = JobWorker(store: store) { job in try await pipeline.process(job) }
    try await worker.tick()
    #expect(try await store.montage(queued.reelID)?.plan.clips.first?.recordingID == recording.id)
    try await publisher.tick(now: analyzed.addingTimeInterval(1))
    let delivered = try #require(await store.discordDelivery(queued.id))
    #expect(delivered.state == .posted && delivered.attachmentCompressed == false)
    #expect(try await publisher.runLatestSession(now: analyzed.addingTimeInterval(10)).id == queued.id)
    try await publisher.tick(now: analyzed.addingTimeInterval(30))
    #expect(await fixture.count == 1)
    let captions = await fixture.captions.map { $0.replacingOccurrences(of: #"\s*–\s*"#, with: "–", options: .regularExpression) }
    #expect(captions == ["Highlights from 4–5 December 2026"])
}

@Test func discordDeliveryIsPrivateDurableAndDoesNotPostTwice() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let exports = root.appendingPathComponent("exports")
    try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try LibraryStore(path: root.appendingPathComponent("library.sqlite").path)
    let captured = CapturedDiscordPosts()
    let transport = DiscordTransport { request, content in try await captured.send(request, content) }
    let publisher = DiscordPublisher(store: store, storage: root, webRoot: root.appendingPathComponent("web"), transport: transport)
    var config = ServerConfiguration()
    config.storagePath = root.path
    config.webRoot = root.appendingPathComponent("web").path
    let app = try await Application.make(.testing)
    do {
        try configure(app, configuration: config, store: store, ingestor: FolderIngestor(store: store, configuration: config),
                      worker: JobWorker(store: store) { _ in }, discord: publisher)
        let credential = "SYNTHETIC_TOKEN_FOR_TESTS"
        let route = "/api/v1/publishing/discord/settings"
        let headers: HTTPHeaders = ["Host": "127.0.0.1:8797", "Content-Type": "application/json"]
        let options = DiscordSchedule()
        let schedule = try JSONSerialization.jsonObject(with: JSONCoding.encoder().encode(options))
        func body(_ host: String) throws -> ByteBuffer {
            let webhook = "https://\(host)/api/webhooks/123456789012345678/\(credential)"
            let data = try JSONSerialization.data(withJSONObject: ["webhook": webhook, "schedule": schedule])
            return ByteBuffer(bytes: data)
        }
        try await app.testing().test(.POST, route, headers: headers, body: body("example.com"), afterResponse: {
            #expect($0.status == .badRequest)
        })
        try await app.testing().test(.POST, route, headers: headers, body: body("discord.com"), afterResponse: { response in
            #expect(response.status == .ok)
            #expect(!response.body.string.contains(credential))
        })
        try await app.testing().test(.POST, "/api/v1/publishing/discord/check", headers: headers,
                                     body: ByteBuffer(string: "{}"), afterResponse: { response in
            #expect(response.status == .ok)
            #expect(response.body.string.contains("Fixture channel"))
            #expect(!response.body.string.contains(credential))
        })
        #expect(await captured.checks == 1)
        #expect(await captured.count == 0)
        let attributes = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(".discord-publishing.json").path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        let optionsForReel = DailyMontageRequest(day: "2026-12-04", timeZone: "Pacific/Auckland", dateBasis: .recorded,
                                                 transition: .cut, transitionSeconds: 0, title: nil, maxSeconds: 45)
        let clip = MontageClip(recordingID: UUID(), sourceFingerprint: "fixture", sourceReelID: UUID(), recordingTitle: "Monaco cashout defense",
                               start: 0, end: 1, arena: ReelArena(map: "Monaco", mode: "Cashout"))
        let plan = DailyMontagePlan(request: optionsForReel, clips: [clip])
        let job = try await store.enqueueMontage(plan)
        _ = try await store.claimNext()
        let attachment = Data("SYNTHETIC_DISCORD_ATTACHMENT".utf8)
        try attachment.write(to: exports.appendingPathComponent(ReelReport.filename(jobID: job.id)))
        let artifact = ReelArtifact(duration: 1, width: 320, height: 180, videoCodec: "avc1", audioTracks: 0,
                                    fileSize: Int64(attachment.count))
        try await store.completeMontage(MontageReport(jobID: job.id, plan: plan, artifact: artifact))
        let first = try await publisher.queue(reelID: job.id)
        #expect(try await publisher.queue(reelID: job.id).id == first.id)
        let restarted = DiscordPublisher(store: store, storage: root, webRoot: root.appendingPathComponent("web"), transport: transport)
        try await restarted.tick()
        try await restarted.tick()
        #expect(await captured.count == 1)
        #expect(try await store.discordDelivery(first.id)?.state == .posted)
        #expect(try await publisher.queue(reelID: job.id).state == .posted)
        let feedbackEndpoint = "/api/v1/publishing/discord/deliveries/\(first.id)/reactions"
        try await app.testing().test(.POST, feedbackEndpoint, headers: headers, afterResponse: { response in
            #expect(response.status == .ok)
            let saved = try response.content.decode(DiscordDelivery.self)
            #expect(saved.feedback?.reactions.map(\.count) == [4, 2])
            #expect(!response.body.string.contains(credential))
            #expect(!response.body.string.contains("PRIVATE_FIXTURE_TEXT"))
        })
        let cached = try await restarted.refreshReactions(first.id)
        #expect(cached.feedback?.reactions.first?.count == 4)
        #expect(await captured.reactionChecks == 1)
        let refreshed = try await restarted.refreshReactions(first.id, now: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) + 31))
        #expect(refreshed.feedback?.reactions.first?.count == 5)
        #expect(try await store.discordDelivery(first.id)?.feedback == refreshed.feedback)

        let swiftBot = "/api/v1/publishing/discord/swiftbot"
        let bridge = "/api/v1/swiftbot/replies"
        let targets = bridge + "?guildID=123456789012345680&channelID=123456789012345681"
        try await app.testing().test(.GET, targets, headers: headers, afterResponse: { #expect($0.status == .unauthorized) })
        let paired = try await app.testing().sendRequest(.POST, swiftBot + "/pair", headers: headers)
        #expect(paired.status == .ok)
        let key = try paired.content.get(String.self, at: "key")
        var source = Recording(path: root.appendingPathComponent("coaching-fixture.mp4").path,
                               folder: WatchedFolder(id: "coaching-fixture", path: root.path, game: "the-finals", player: "Fixture Player"),
                               fingerprint: "coaching-fixture", fileSize: 1, modified: Date().timeIntervalSince1970)
        try await store.insert(source)
        let imported = try #require(await store.claimNext())
        source.state = .ready
        source.metadata = MediaMetadata(duration: 90, width: 1280, height: 720, frameRate: 30, codec: "avc1")
        try await store.finishImport(source, jobID: imported.id, automaticHighlights: false)
        let scanJob = try await store.enqueueReel(recordingID: source.id, range: nil)
        _ = try #require(await store.claimNext())
        let analysis = ReelReport(jobID: scanJob.id, recordingID: source.id, sourceFingerprint: source.fingerprint,
                                  detector: "synthetic-fixture", detectorVersion: 1, range: .init(start: 0, end: 90),
                                  decodedFrames: 0, sampledFrames: 0, scanSeconds: 0, cues: [], segments: [], artifact: nil)
        try await store.completeReel(analysis)
        let coachJob = try await store.enqueueCoaching(recordingID: source.id)
        _ = try #require(await store.claimNext())
        try await store.completeCoaching(CoachingReview(jobID: coachJob.id, recording: source, analysis: analysis, chapters: [],
            summary: "Synthetic coaching summary", strengths: [], priorities: ["Synthetic practice priority"], practice: [], previousReviews: 0))
        var relayHeaders = headers
        relayHeaders.bearerAuthorization = .init(token: key)
        let control = "/api/v1/swiftbot/control"
        func command(_ action: String, channelID: String = "123456789012345681") -> ByteBuffer {
            ByteBuffer(string: """
                {"action":"\(action)","guildID":"123456789012345680","channelID":"\(channelID)"}
                """)
        }
        func selectionCommand(_ action: String, _ selection: String) -> ByteBuffer {
            ByteBuffer(string: """
                {"action":"\(action)","guildID":"123456789012345680","channelID":"123456789012345681","selection":\(selection)}
                """)
        }
        try await app.testing().test(.POST, control, headers: relayHeaders, body: selectionCommand("catalog", #"{"catalog":"posts"}"#), afterResponse: {
            #expect($0.status == .ok)
            let result = try $0.content.decode(InstanceTaskResult.self)
            #expect(result.jobs?.contains { $0.id == job.id && $0.publishable == true && $0.title != nil } == true)
            #expect(result.jobs?.contains { $0.id == coachJob.id && $0.player == "Fixture Player" && $0.publishable == true } == true)
            #expect(!($0.body.string.contains(source.sourcePath)))
        })
        try await app.testing().test(.POST, control, headers: relayHeaders, body: selectionCommand("catalog", #"{"catalog":"posts","page":-1}"#), afterResponse: {
            #expect($0.status == .conflict)
        })
        let shareReview = selectionCommand("shareReview", "{\"jobID\":\"\(coachJob.id.uuidString)\",\"confirm\":true}")
        try await app.testing().test(.POST, control, headers: relayHeaders, body: shareReview, afterResponse: {
            #expect($0.status == .conflict)
        })
        try await app.testing().test(.POST, control, headers: headers, body: command("status"), afterResponse: {
            #expect($0.status == .unauthorized)
        })
        try await app.testing().test(.POST, control, headers: relayHeaders, body: command("status"), afterResponse: {
            #expect($0.status == .ok && $0.body.string.contains("is online"))
        })
        try await app.testing().test(.POST, control, headers: relayHeaders, body: command("targets"), afterResponse: {
            #expect($0.status == .ok)
            let task = try $0.content.decode(InstanceTaskResult.self)
            #expect(task.targets?.first?.id == nil && task.targets?.count == 1)
        })
        try await app.testing().test(.POST, control, headers: relayHeaders, body: command("scan"), afterResponse: {
            #expect($0.status == .conflict)
        })
        try await app.testing().test(.PUT, swiftBot + "/controls", headers: headers,
                                     body: ByteBuffer(string: #"{"enabled":true}"#), afterResponse: { #expect($0.status == .noContent) })
        try await app.testing().test(.POST, control, headers: relayHeaders, body: selectionCommand("shareReview", "{\"jobID\":\"\(coachJob.id.uuidString)\"}"), afterResponse: {
            #expect($0.status == .conflict)
        })
        try await app.testing().test(.POST, control, headers: relayHeaders, body: shareReview, afterResponse: {
            #expect($0.status == .ok)
            let result = try $0.content.decode(InstanceTaskResult.self)
            #expect(result.reviewPost?.title.contains("Fixture Player") == true)
            #expect(result.reviewPost?.body.contains("Synthetic practice priority") == true)
        })
        try await app.testing().test(.POST, control, headers: relayHeaders, body: command("scan", channelID: "123456789012345690"),
                                     afterResponse: { #expect($0.status == .unauthorized) })
        try await app.testing().test(.POST, control, headers: relayHeaders, body: command("scan"), afterResponse: {
            #expect($0.status == .ok && $0.body.string.contains("watched folders"))
        })
        try await app.testing().test(.POST, control, headers: relayHeaders, body: command("post"), afterResponse: {
            #expect($0.status == .conflict)
            #expect($0.body.string.contains("Confirm"))
        })
        try await app.testing().test(.POST, control, headers: relayHeaders, body: command("coach"), afterResponse: {
            #expect($0.status == .conflict)
        })
        try await app.testing().test(.POST, control, headers: relayHeaders, body: command("sample"), afterResponse: {
            #expect($0.status == .conflict)
            #expect($0.body.string.contains("clip range"))
        })
        try await app.testing().test(.GET, targets, headers: relayHeaders, afterResponse: {
            let result = try $0.content.decode(SwiftBotReplyTargets.self)
            #expect(result.postIDs == ["123456789012345679"])
        })
        try await app.testing().test(.GET, targets.replacingOccurrences(of: "123456789012345681", with: "123456789012345690"),
                                     headers: relayHeaders, afterResponse: { #expect($0.status == .unauthorized) })
        try await app.testing().test(.GET, "/api/v1/library", headers: relayHeaders, afterResponse: {
            #expect(!$0.body.string.contains(key))
        })
        func replyScan(seconds: UInt64, relation: String) throws -> ByteBuffer {
            let postID: UInt64 = 123456789012345679
            let replyID = postID + ((seconds * 1_000) << 22)
            return ByteBuffer(bytes: try JSONSerialization.data(withJSONObject: [
                "guildID": "123456789012345680", "channelID": "123456789012345681", "postIDs": [String(postID)],
                "replies": [["id": String(replyID), "postID": String(postID), "relation": relation,
                             "text": "Monaco cashout save https://example.test/private", "author": "Sky", "username": "sky",
                             "userID": "123456789012345682",
                             "reactions": [["symbol": "🔥", "count": 4]]]]
            ]))
        }
        try await app.testing().test(.PUT, bridge, headers: relayHeaders, body: try replyScan(seconds: 181, relation: "nearby"),
                                     afterResponse: { #expect($0.status == .badRequest) })
        try await app.testing().test(.PUT, bridge, headers: relayHeaders, body: try replyScan(seconds: 60, relation: "nearby"),
                                     afterResponse: { #expect($0.status == .noContent) })
        try await app.testing().test(.GET, swiftBot + "?reelID=\(job.id)", headers: headers, afterResponse: {
            let result = try $0.content.decode(SwiftBotReplyReview.self)
            #expect(result.replies.first?.reply.text == "Monaco cashout save")
            #expect(result.replies.first?.reply.relation == .nearby)
            #expect(result.replies.first?.reply.username == "sky")
            #expect(result.replies.first?.suggestedClip == 0)
            #expect(result.replies.first?.evidence == .matchingDetails)
            #expect(!$0.body.string.contains(key))
        })
        _ = try await publisher.updateFinalsRoster(players: ["Sky#1024", "Other#2048"], clubURL: nil)
        let links = "/api/v1/settings/player-links"
        try await app.testing().test(.GET, links, headers: headers, afterResponse: {
            let result = try $0.content.decode(DiscordPlayerLinks.self)
            #expect(result.paired)
            #expect(result.members.first?.displayName == "Sky")
            #expect(!$0.body.string.contains(key))
        })
        let link = ByteBuffer(string: #"{"embarkID":"Sky#1024","discordUserID":"123456789012345682"}"#)
        try await app.testing().test(.PUT, links, headers: headers, body: link, afterResponse: {
            #expect($0.status == .ok)
            let result = try $0.content.decode(DiscordPlayerLinks.self)
            #expect(result.links.first?.embarkID == "Sky#1024")
        })
        let duplicate = ByteBuffer(string: #"{"embarkID":"Other#2048","discordUserID":"123456789012345682"}"#)
        try await app.testing().test(.PUT, links, headers: headers, body: duplicate, afterResponse: {
            #expect($0.status == .badRequest)
        })
        let profiles = try await publisher.cardsWithPlayerProfiles([
            .init(name: "Sky"), .init(name: "Sky", embarkID: "Sky#9999"), .init(name: "Other")
        ])
        #expect(profiles[0]?.embarkID == "Sky#1024")
        #expect(profiles[0]?.discord?.username == "sky")
        #expect(profiles[1]?.discord == nil)
        #expect(profiles[2]?.discord == nil)
        let readBack = DiscordPublisher(store: store, storage: root, webRoot: root.appendingPathComponent("web"), transport: transport)
        #expect(try await readBack.playerLinks().links.first?.embarkID == "Sky#1024")
        _ = try await publisher.updateFinalsRoster(players: ["Sky#1024", "Sky#9999"], clubURL: nil)
        let ambiguousName = try await publisher.cardsWithPlayerProfiles([.init(name: "Sky"), .init(name: "Sky", embarkID: "Sky#1024")])
        #expect(ambiguousName[0]?.discord == nil)
        #expect(ambiguousName[1]?.discord?.username == "sky")
        let weekly = DailyMontageRequest.automatic(day: "2026-11-30", throughDay: "2026-12-06",
            timeZone: "Pacific/Auckland", cadence: .weekly)
        let weeklyPlay = MontageClip(recordingID: clip.recordingID, sourceFingerprint: clip.sourceFingerprint,
            sourceReelID: job.id, recordingTitle: clip.recordingTitle, start: 0, end: 6, arena: clip.arena)
        let weeklyPlan = DailyMontagePlan(request: weekly, clips: [weeklyPlay])
        let automatic = try await publisher.attachWeeklyCommentary(to: weeklyPlan)
        let comment = try #require(automatic.clips.first?.comments?.first)
        #expect(comment.text == "Monaco cashout save")
        #expect(comment.automatic == true)
        #expect(comment.time == 1)
        #expect(!automatic.hasManualComments)
        #expect(try await publisher.attachWeeklyCommentary(to: automatic) == automatic)
        let otherPlay = MontageClip(recordingID: UUID(), sourceFingerprint: "other", sourceReelID: job.id,
            recordingTitle: weeklyPlay.recordingTitle, start: 12, end: 18, arena: weeklyPlay.arena)
        let ambiguous = DailyMontagePlan(request: weekly, clips: [weeklyPlay, otherPlay])
        #expect(try await publisher.attachWeeklyCommentary(to: ambiguous) == ambiguous)
        #expect(try await publisher.attachWeeklyCommentary(to: plan) == plan)
        try await app.testing().test(.DELETE, swiftBot + "/pair", headers: headers, afterResponse: { #expect($0.status == .noContent) })
        #expect(try await publisher.cardsWithPlayerProfiles(profiles).allSatisfy { $0?.discord == nil })
        try await app.testing().test(.GET, targets, headers: relayHeaders, afterResponse: { #expect($0.status == .unauthorized) })

        let recordedAt = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 12)))
        let folder = WatchedFolder(id: "discord-fixture", path: root.path)
        var recording = Recording(path: root.appendingPathComponent("synthetic.mp4").path,
                                  folder: folder, fingerprint: "discord-fixture", fileSize: 1,
                                  modified: recordedAt.timeIntervalSince1970)
        try await store.insert(recording)
        let importJob = try #require(await store.claimNext())
        recording.state = .ready
        recording.metadata = MediaMetadata(duration: 20, width: 320, height: 180, frameRate: 30, codec: "avc1")
        try await store.finishImport(recording, jobID: importJob.id, automaticHighlights: false)
        let exportJob = try await store.enqueueReel(recordingID: recording.id, range: nil)
        _ = try await store.claimNext()
        var wipe = HUDCue(kind: .teamWipe, timestamp: 0.4, evidence: "Synthetic fixture", ocrConfidence: 1)
        wipe.samples = 2
        let report = ReelReport(jobID: exportJob.id, recordingID: recording.id, sourceFingerprint: recording.fingerprint,
                                detector: "synthetic-fixture", detectorVersion: 1, range: ScanRange(start: 0, end: 20),
                                decodedFrames: 0, sampledFrames: 0, scanSeconds: 0, cues: [wipe],
                                segments: [ReelSegment(start: 0, end: 1, cues: [wipe.id])], artifact: artifact)
        try await attachment.write(to: exports.appendingPathComponent(ReelReport.filename(jobID: exportJob.id)))
        try await store.completeReel(report)
        let single = try await restarted.queue(reelID: exportJob.id)
        #expect(single.kind == .individual)
        try await restarted.tick()
        #expect(try await store.discordDelivery(single.id)?.state == .posted)
        #expect(await captured.count == 2)
        let comments = "/api/v1/montages/\(job.id)/comments"
        let invalid = ByteBuffer(string: #"{"clipIndex":0,"comment":{"time":100,"text":"Outside the play"}}"#)
        try await app.testing().test(.POST, comments, headers: headers, body: invalid, afterResponse: { #expect($0.status == .badRequest) })
        let quote = ByteBuffer(string: #"{"clipIndex":0,"comment":{"time":0.1,"text":"Nice save! https://example.org/test","reactions":[{"symbol":"🔥","count":4}]}}"#)
        let copy = try await app.testing().sendRequest(.POST, comments, headers: headers, body: quote)
        #expect(copy.status == .ok)
        let copyID = try copy.content.decode(PersistentJob.self).id
        #expect(copyID != job.id)
        let revised = try #require(await store.montagePlan(copyID))
        #expect(revised.clips.first?.comments == [.init(time: 0.1, text: "Nice save!", reactions: [.init(symbol: "🔥", count: 4)])])
        #expect(try await store.montagePlan(job.id) == plan)
        try await app.asyncShutdown()
    } catch {
        try await app.asyncShutdown()
        throw error
    }
}

@Test func apiServesEmptyLibraryAndRejectsRemoteOrigins() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
    var configuration = ServerConfiguration(); configuration.storagePath = root.path; configuration.webRoot = root.path
    let store = try LibraryStore(path: root.appendingPathComponent("db.sqlite").path)
    let ingestor = FolderIngestor(store: store, configuration: configuration)
    let worker = JobWorker(store: store) { _ in }
    let app = try await Application.make(.testing)
    do {
        try configure(app, configuration: configuration, store: store, ingestor: ingestor, worker: worker)
        try await app.testing().test(.GET, "/api/v1/library", headers: ["Host":"127.0.0.1:8797"], afterResponse: { response in
            #expect(response.status == .ok)
            let snapshot = try response.content.decode(LibrarySnapshot.self); #expect(snapshot.recordings.isEmpty)
        })
        try await app.testing().test(.POST, "/api/v1/scan", headers: ["Host":"127.0.0.1:8797", "Origin":"https://evil.example"], afterResponse: { #expect($0.status == .forbidden) })
        try await app.testing().test(.GET, "/api/v1/status", headers: ["Host":"evil.example"], afterResponse: { #expect($0.status == .forbidden) })
        try await app.testing().test(.GET, "/api/v1/recordings/not-an-id/stream", headers: ["Host":"127.0.0.1:8797"], afterResponse: { #expect($0.status == .badRequest) })
        try await app.testing().test(.GET, "/api/v1/recordings/\(UUID())/stream", headers: ["Host":"127.0.0.1:8797"], afterResponse: { #expect($0.status == .notFound) })
        try await app.asyncShutdown()
    } catch { try await app.asyncShutdown(); throw error }
}

@Test func streamingHonorsInclusiveRangesAndRejectsPastEOF() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
    // Synthetic bytes test the transport contract; this is not a gameplay/video fixture.
    let payload = Data((0..<2048).map { UInt8($0 % 256) })
    let source = root.appendingPathComponent("transport-fixture.mp4"); try payload.write(to: source)
    let folder = WatchedFolder(id: "fixture", path: root.path)
    var config = ServerConfiguration(); config.storagePath = root.path; config.webRoot = root.appendingPathComponent("web").path; config.watchedFolders = [folder]
    let store = try LibraryStore(path: root.appendingPathComponent("db.sqlite").path)
    let signature = try MediaPaths.signature(source)
    let recording = Recording(path: source.path, folder: folder, fingerprint: "transport-fixture", fileSize: signature.0, modified: signature.1)
    try await store.insert(recording)
    let app = try await Application.make(.testing)
    do {
        try configure(app, configuration: config, store: store, ingestor: FolderIngestor(store: store, configuration: config), worker: JobWorker(store: store) { _ in })
        let path = "/api/v1/recordings/\(recording.id)/stream"
        for (header, expectedRange) in [("bytes=0-1023", 0..<1024), ("bytes=2000-9999", 2000..<2048), ("bytes=-10000", 0..<2048)] {
            try await app.testing().test(.GET, path, headers: ["Host":"127.0.0.1:8797", "Range":header], afterResponse: { response in
                #expect(response.status == .partialContent)
                #expect(response.headers.first(name: .contentRange) == "bytes \(expectedRange.lowerBound)-\(expectedRange.upperBound-1)/2048")
                #expect(Array(response.body.readableBytesView) == Array(payload[expectedRange]))
            })
        }
        for header in ["bytes=2048-", "bytes=9999-", "bytes=-0", "bytes=10-5"] {
            try await app.testing().test(.GET, path, headers: ["Host":"127.0.0.1:8797", "Range":header], afterResponse: { response in
                #expect(response.status == .rangeNotSatisfiable)
                #expect(response.headers.first(name: .contentRange) == "bytes */2048")
            })
        }
        try await app.asyncShutdown()
    } catch { try await app.asyncShutdown(); throw error }
}
