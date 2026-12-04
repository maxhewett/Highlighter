import Foundation
import Darwin
import Vapor
import SharedModels
import StorageEngine
import MediaIngestion
import MediaEngine
import JobEngine
import VideoEngine
import VisionEngine
import ServerCore

@main struct ServerMain {
    static func main() async {
        do { try await run() }
        catch { FileHandle.standardError.write(Data(("highlighter-server: \(error.localizedDescription)\n").utf8)); exit(1) }
    }
    static func run() async throws {
        let path = ProcessInfo.processInfo.environment["HIGHLIGHTER_CONFIG"] ?? "Configuration/local.json"
        var configuration: ServerConfiguration
        if FileManager.default.fileExists(atPath: path) { configuration = try JSONCoding.decoder().decode(ServerConfiguration.self, from: Data(contentsOf: URL(fileURLWithPath: path))) }
        else if ProcessInfo.processInfo.environment["HIGHLIGHTER_CONFIG"] != nil { throw PlatformError.missing("Configuration not found: \(path)") }
        else { configuration = ServerConfiguration() }
        if let webRoot = ProcessInfo.processInfo.environment["HIGHLIGHTER_WEB_ROOT"] { configuration.webRoot = webRoot }
        let c = configuration
        try c.validate()
        let storage = URL(fileURLWithPath: c.storagePath).standardizedFileURL
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let lock = open(storage.appendingPathComponent(".server.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw PlatformError.database("Cannot open the server lock in \(storage.path)") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            let error = errno
            if error == EWOULDBLOCK { throw PlatformError.database("Another Highlighter server is using \(storage.path)") }
            throw PlatformError.database("Cannot lock \(storage.path): \(String(cString: strerror(error)))")
        }
        for child in ["thumbnails", "reel-posters", "reel-scan-previews", "temporary", "exports", "proxies", "montages", "branding"] { try FileManager.default.createDirectory(at: storage.appendingPathComponent(child), withIntermediateDirectories: true) }
        let store = try LibraryStore(path: storage.appendingPathComponent("library.sqlite").path)
        try await store.recover()
        try await store.backfillRecordingModes()
        try await store.backfillReelCounts()
        try await store.recoverDiscordDeliveries()
        let webRoot = URL(fileURLWithPath: c.webRoot)
        let outputs = ClipOutputs(store: store, storage: storage, webRoot: webRoot)
        let discord = DiscordPublisher(store: store, storage: storage, webRoot: webRoot, sharedOutputs: outputs)
        let ingestor = FolderIngestor(store: store, configuration: c)
        let validateSource: @Sendable (Recording) async throws -> URL = {
            try await MediaPaths.authorized($0, folders: store.watchedFolders(configured: c.watchedFolders))
        }
        let importer = ImportPipeline(
            store: store, video: VideoProcessor(ffprobe: c.ffprobePath, ffmpeg: c.ffmpegPath),
            thumbnails: storage.appendingPathComponent("thumbnails"),
            automaticHighlights: c.automaticHighlights != false, validateSource: validateSource
        )
        let theme = ReelTheme(
            artwork: webRoot.appendingPathComponent("reel-theme/stinger.jpg"),
            logo: storage.appendingPathComponent("branding/logo.png"),
            wordmark: webRoot.appendingPathComponent("brand/wordmark.png"),
            glyph: webRoot.appendingPathComponent("brand/glyph.png")
        )
        let highlights = HighlightPipeline(store: store, outputs: outputs,
                                          posters: storage.appendingPathComponent("reel-posters"),
                                          previews: storage.appendingPathComponent("reel-scan-previews"), theme: theme,
                                          validateSource: validateSource)
        let montages = DailyMontagePipeline(store: store, outputs: outputs,
                                            theme: theme, validateSource: validateSource)
        let worker = JobWorker(store: store) { job in
            do {
                switch job.type {
                case .mediaImport: try await importer.process(job)
                case .highlightReel: try await highlights.process(job)
                case .dailyMontage: try await montages.process(job)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                Logger(label: "highlighter.jobs").error("\(job.type.rawValue) \(job.id) failed: \(error.localizedDescription)")
                throw error
            }
        }
        var environment = try Environment.detect(); try LoggingSystem.bootstrap(from: &environment)
        guard environment.arguments.dropFirst().isEmpty || Array(environment.arguments.dropFirst()) == ["serve"] else {
            throw PlatformError.invalid("Set the listening address and port in Highlighter's configuration.")
        }
        let app = try await Application.make(environment)
        let inspector = HUDInspector()
        let matchLookup = ArenyzeMatches(storage: storage, webRoot: webRoot,
                                         environmentKey: ProcessInfo.processInfo.environment["HIGHLIGHTER_ARENYZE_API_KEY"])
        let finalsLookup = ArenyzeMatches(storage: storage, webRoot: webRoot,
            environmentKey: ProcessInfo.processInfo.environment["HIGHLIGHTER_FINALS_ID_API_KEY"], service: .finalsID)
        let phoneApp: Application?
        if let settings = c.phoneAccess, settings.accessEnabled {
            do {
                let access = try PhoneAccess(settings: settings, webRoot: c.webRoot)
                let remote = try await Application.make(environment, .shared(app.eventLoopGroup))
                do {
                    try configure(remote, configuration: c, store: store, ingestor: ingestor, worker: worker,
                                  discord: discord, phone: access, inspector: inspector, matchLookup: matchLookup,
                                  finalsLookup: finalsLookup, sharedOutputs: outputs)
                    try await remote.asyncBoot()
                    try await remote.server.start(address: nil)
                    phoneApp = remote
                } catch {
                    try await remote.asyncShutdown()
                    throw error
                }
            } catch {
                app.logger.error("Phone access is unavailable: \(error.localizedDescription)")
                phoneApp = nil
            }
        } else {
            phoneApp = nil
        }
        do {
            try configure(app, configuration: c, store: store, ingestor: ingestor, worker: worker, discord: discord,
                          phoneURL: phoneApp == nil ? nil : c.phoneAccess?.url, inspector: inspector, matchLookup: matchLookup,
                          finalsLookup: finalsLookup, sharedOutputs: outputs)
            let notify: @Sendable () async -> Void = {
                await broadcastChanges(on: app)
                if let phoneApp { await broadcastChanges(on: phoneApp) }
            }
            let updates = Task {
                for await _ in store.changes { if Task.isCancelled { break }; await notify() }
            }
            let scans = Task.detached(priority: .utility) {
                var previousErrors: [String] = []
                while !Task.isCancelled {
                    await ingestor.scan()
                    let errors = await ingestor.errors
                    if errors != previousErrors { previousErrors = errors; await notify() }
                    do { try await Task.sleep(for: .seconds(c.scanIntervalSeconds)) } catch { break }
                }
            }
            let jobs = Task.detached(priority: .utility) {
                while !Task.isCancelled {
                    do { try await discord.tick() }
                    catch {
                        if Task.isCancelled { break }
                        app.logger.warning("Discord publishing could not advance a pending delivery.")
                    }
                    do { try await worker.tick(); try await Task.sleep(for: .seconds(1)) }
                    catch { if Task.isCancelled { break }; app.logger.error("Worker: \(error.localizedDescription)"); do { try await Task.sleep(for: .seconds(2)) } catch { break } }
                }
            }
            do { try await app.execute() } catch {
                scans.cancel(); jobs.cancel(); updates.cancel()
                await ingestor.stopNotifications(); await worker.shutdown()
                await scans.value; await jobs.value; await updates.value
                throw error
            }
            scans.cancel(); jobs.cancel(); updates.cancel()
            await ingestor.stopNotifications(); await worker.shutdown()
            await scans.value; await jobs.value; await updates.value
        } catch {
            if let phoneApp { await stopHTTPListener(on: phoneApp); try? await phoneApp.asyncShutdown() }
            try await app.asyncShutdown()
            throw error
        }
        if let phoneApp { await stopHTTPListener(on: phoneApp); try? await phoneApp.asyncShutdown() }
        try await app.asyncShutdown()
    }
}
