import Foundation
import Darwin
import SystemConfiguration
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
        for child in ["thumbnails", "reel-posters", "reel-scan-previews", "temporary", "exports", "proxies", "montages", "branding", "coaching-previews"] { try FileManager.default.createDirectory(at: storage.appendingPathComponent(child), withIntermediateDirectories: true) }
        let store = try LibraryStore(path: storage.appendingPathComponent("library.sqlite").path)
        try await store.recover()
        try await store.backfillRecordingModes()
        try await store.backfillReelCounts()
        try await store.recoverDiscordDeliveries()
        let webRoot = URL(fileURLWithPath: c.webRoot)
        let outputs = ClipOutputs(store: store, storage: storage, webRoot: webRoot)
        let finalsLookup = ArenyzeMatches(storage: storage, webRoot: webRoot,
            environmentKey: ProcessInfo.processInfo.environment["HIGHLIGHTER_FINALS_ID_API_KEY"], service: .finalsID,
            environmentTeamKey: ProcessInfo.processInfo.environment["HIGHLIGHTER_FINALS_ID_TEAM_API_KEY"])
        let instances = InstanceHub(store: store, storage: storage, webRoot: webRoot, finalsLookup: finalsLookup)
        let discord = DiscordPublisher(store: store, storage: storage, webRoot: webRoot, sharedOutputs: outputs,
                                       instances: instances, finalsLookup: finalsLookup, ffmpeg: c.ffmpegPath)
        let ingestor = FolderIngestor(store: store, configuration: c)
        let validateSource: @Sendable (Recording) async throws -> URL = {
            try await MediaPaths.authorized($0, folders: store.watchedFolders(configured: c.watchedFolders))
        }
        let video = VideoProcessor(ffprobe: c.ffprobePath, ffmpeg: c.ffmpegPath)
        let importer = ImportPipeline(
            store: store, video: video,
            thumbnails: storage.appendingPathComponent("thumbnails"),
            automaticHighlights: c.automaticHighlights != false, validateSource: validateSource
        )
        let theme = ReelTheme(
            artwork: webRoot.appendingPathComponent("reel-theme/stinger.jpg"),
            logo: storage.appendingPathComponent("branding/logo.png"),
            wordmark: webRoot.appendingPathComponent("brand/wordmark.png"),
            glyph: webRoot.appendingPathComponent("brand/glyph.png"),
            embarkArtwork: webRoot.appendingPathComponent("embark"),
            thumbnails: storage.appendingPathComponent("thumbnails"),
            fonts: webRoot.appendingPathComponent("fonts")
        )
        let highlights = HighlightPipeline(store: store, outputs: outputs,
                                          posters: storage.appendingPathComponent("reel-posters"),
                                          previews: storage.appendingPathComponent("reel-scan-previews"), theme: theme,
                                          finalsLookup: finalsLookup, finalsRoster: { try await discord.finalsRoster() },
                                          discord: discord, video: video, validateSource: validateSource)
        var localOrigin = URLComponents()
        localOrigin.scheme = "http"
        localOrigin.host = c.host == "::1" ? "[::1]" : c.host
        localOrigin.port = c.port
        let montages = DailyMontagePipeline(store: store, outputs: outputs, theme: theme, instances: instances,
                                            discord: discord, localOrigin: localOrigin.url, validateSource: validateSource)
        let coachingPreviews = storage.appendingPathComponent("coaching-previews")
        let coaching = CoachingPipeline(store: store, validateSource: validateSource,
            roster: { try await discord.finalsRoster().lookupIDs }, previewRoot: coachingPreviews, theme: theme)
        let externalCoaching = ExternalCoachingPipeline(store: store, previewRoot: coachingPreviews, theme: theme, validateSource: validateSource)
        let coachingVideos = CoachingVideoPipeline(store: store, storage: storage, theme: theme, validateSource: validateSource)
        let voices = VoiceProfilePipeline(store: store, storage: storage, validateSource: validateSource)
        let worker = JobWorker(store: store) { job in
            do {
                switch job.type {
                case .mediaImport: try await importer.process(job)
                case .highlightReel: try await highlights.process(job)
                case .dailyMontage: try await montages.process(job)
                case .coachingReview: try await coaching.process(job)
                case .coachingExternal: try await externalCoaching.process(job)
                case .coachingVideo: try await coachingVideos.process(job)
                case .voiceScan: try await voices.process(job)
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
        let serverEnvironment = environment
        let network = NetworkListener(configuration: c, file: storage.appendingPathComponent(".network-access.json"),
                                      logger: app.logger) { access, control in
            let remote = try await Application.make(serverEnvironment, .shared(app.eventLoopGroup))
            do {
                try configure(remote, configuration: c, store: store, ingestor: ingestor, worker: worker,
                              discord: discord, phone: access, inspector: inspector, matchLookup: matchLookup,
                              finalsLookup: finalsLookup, sharedOutputs: outputs, network: control, sharedInstances: instances)
                try await remote.asyncBoot()
                try await remote.server.start(address: nil)
                return remote
            } catch {
                try await remote.asyncShutdown()
                throw error
            }
        }
        await network.start()
        do {
            try configure(app, configuration: c, store: store, ingestor: ingestor, worker: worker, discord: discord,
                          inspector: inspector, matchLookup: matchLookup, finalsLookup: finalsLookup,
                          sharedOutputs: outputs, network: network.control, sharedInstances: instances)
            let notify: @Sendable () async -> Void = {
                await broadcastChanges(on: app)
                await network.broadcast()
            }
            let updates = Task {
                for await _ in store.changes { if Task.isCancelled { break }; await notify() }
            }
            let scans = Task.detached(priority: .utility) {
                var previousErrors: [String] = []
                let clock = ContinuousClock()
                var lastScan: ContinuousClock.Instant?
                while !Task.isCancelled {
                    let interval = (try? await ingestor.settings().scanIntervalSeconds) ?? c.scanIntervalSeconds
                    let now = clock.now
                    let next = lastScan.map { $0 + .seconds(interval) } ?? now
                    if next <= now {
                        lastScan = now
                        await ingestor.scan()
                        let errors = await ingestor.errors
                        if errors != previousErrors { previousErrors = errors; await notify() }
                    }
                    do { try await clock.sleep(until: min(next > now ? next : now + .seconds(interval), now + .seconds(2))) }
                    catch { break }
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
                    catch {
                        if Task.isCancelled { break }
                        app.logger.error("Worker: \(error.localizedDescription)")
                        try? await store.appendDiagnostic(.init(area: .server, level: .error,
                            message: "Worker: \(error.localizedDescription)"), repeatAfter: 300)
                        do { try await Task.sleep(for: .seconds(2)) } catch { break }
                    }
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
            await network.shutdown()
            try await app.asyncShutdown()
            throw error
        }
        await network.shutdown()
        try await app.asyncShutdown()
    }
}

private actor NetworkListener {
    typealias Start = @Sendable (PhoneAccess, NetworkAccessControl) async throws -> Application

    private let configuration: ServerConfiguration
    private let file: URL
    private let logger: Logger
    private let makeListener: Start
    private var settings: NetworkAccessOptions
    private var application: Application?
    private var urls: [String] = []
    private var problem: String?
    private var pending: Task<Void, Never>?

    init(configuration: ServerConfiguration, file: URL, logger: Logger, makeListener: @escaping Start) {
        self.configuration = configuration
        self.file = file
        self.logger = logger
        self.makeListener = makeListener
        let previous = configuration.phoneAccess
        let desktop = ProcessInfo.processInfo.environment["HIGHLIGHTER_DEFAULT_NETWORK"] == "1"
        let fixedAddress = previous?.authenticationRequired == true || previous?.automaticAddress == false
        settings = NetworkAccessOptions(enabled: previous?.accessEnabled ?? desktop,
            port: previous?.port ?? (configuration.port == 8798 ? 8799 : 8798),
            address: fixedAddress ? previous?.address : nil,
            requireAuthentication: previous?.authenticationRequired ?? false,
            trustedAdministration: previous?.trustedAdministration, proxyHostname: previous?.proxyHostname)
    }

    nonisolated var control: NetworkAccessControl {
        NetworkAccessControl(status: { await self.status() }, update: { try await self.update($0) })
    }

    private var httpsAvailable: Bool {
        let setup = configuration.phoneAccess
        return setup?.certificatePath != nil && setup?.privateKeyPath != nil && setup?.passwordPath != nil
    }

    func status() -> NetworkAccessStatus {
        NetworkAccessStatus(settings: settings, urls: urls, httpsAvailable: httpsAvailable, problem: problem,
                            applying: pending != nil, passkeyURL: passkeyURL(in: urls))
    }

    func start() async {
        do {
            if FileManager.default.fileExists(atPath: file.path) {
                settings = try JSONCoding.decoder().decode(NetworkAccessOptions.self, from: Data(contentsOf: file))
            }
            if let access = try access(for: settings) {
                application = try await makeListener(access.listener, control)
                urls = access.urls
            }
        } catch {
            report(error)
        }
    }

    func update(_ proposed: NetworkAccessOptions) throws -> NetworkAccessStatus {
        guard pending == nil else { throw PlatformError.invalid("Network settings are already being applied.") }
        var input = proposed
        let hostname = proposed.proxyHostname?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        input.proxyHostname = hostname.flatMap { $0.isEmpty ? nil : $0 }
        let prepared = try access(for: input)
        let next = prepared?.urls ?? []
        pending = Task { [input] in
            // Let the active HTTP connection finish writing the response before rebinding its listener.
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await apply(input, prepared: prepared)
        }
        return NetworkAccessStatus(settings: input, urls: next, httpsAvailable: httpsAvailable, applying: true,
                                   passkeyURL: passkeyURL(in: next))
    }

    private func apply(_ input: NetworkAccessOptions, prepared: (listener: PhoneAccess, urls: [String])?) async {
        defer { pending = nil }
        let previous = settings
        await stop()
        do {
            if let prepared {
                application = try await makeListener(prepared.listener, control)
            }
            try JSONCoding.encoder().encode(input).write(to: file, options: .atomic)
            settings = input
            urls = prepared?.urls ?? []
            problem = nil
        } catch {
            await stop()
            report(error)
            if let fallback = try? access(for: previous),
               let restored = try? await makeListener(fallback.listener, control) {
                application = restored
                urls = fallback.urls
            }
        }
    }

    private func access(for input: NetworkAccessOptions) throws -> (listener: PhoneAccess, urls: [String])? {
        guard input.enabled else { return nil }
        let legacy = configuration.phoneAccess
        let requestedAddress = input.address?.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = requestedAddress.flatMap { $0.isEmpty ? nil : $0 }
            ?? (input.requireAuthentication ? legacy?.address : nil) ?? "auto"
        let settings = PhoneAccessConfiguration(address: address, port: input.port, enabled: true,
            requireAuthentication: input.requireAuthentication, certificatePath: legacy?.certificatePath,
            privateKeyPath: legacy?.privateKeyPath, passwordPath: legacy?.passwordPath,
            trustProfilePath: legacy?.trustProfilePath, trustedAdministration: input.trustedAdministration,
            passkeyHost: legacy?.passkeyHost, proxyHostname: input.proxyHostname)
        try settings.validate(localPort: configuration.port)
        let addresses = address == "auto" ? Self.networkAddresses() : [address]
        guard !addresses.isEmpty else {
            throw PlatformError.invalid("No private IPv4 address is available. Connect the server to a network and try again.")
        }
        let scheme = input.requireAuthentication ? "https" : "http"
        let preferred = input.requireAuthentication ? [legacy?.passkeyHost].compactMap { $0 } : []
        let directURLs = (preferred + addresses).map { "\(scheme)://\($0):\(input.port)" }
        let proxyURL = settings.proxyHostname.map { "https://\($0)" }
        return (try PhoneAccess(settings: settings, webRoot: configuration.webRoot, addresses: addresses),
                [proxyURL].compactMap { $0 } + directURLs)
    }

    private func passkeyURL(in urls: [String]) -> String? {
        let direct = configuration.phoneAccess?.passkeyHost
        return urls.first { url in
            guard url.hasPrefix("https://"), let host = URL(string: url)?.host else { return false }
            return URL(string: url)?.port == nil || host == direct
        }
    }

    private static func networkAddresses() -> [String] {
        let route = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        let primary = route?[kSCDynamicStorePropNetPrimaryInterface as String] as? String
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return [] }
        defer { freeifaddrs(first) }
        var addresses: [(address: String, priority: Int)] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = entry.pointee
            guard let address = interface.ifa_addr, address.pointee.sa_family == AF_INET,
                  interface.ifa_flags & UInt32(IFF_UP) != 0,
                  interface.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            guard PhoneAccessConfiguration.isTrustedPeer(ip) else { continue }
            let name = String(cString: interface.ifa_name)
            addresses.append((ip, name == primary ? 0 : name.hasPrefix("en") ? 1 : 2))
        }
        var seen = Set<String>()
        return addresses.sorted { ($0.priority, $0.address) < ($1.priority, $1.address) }
            .map(\.address).filter { seen.insert($0).inserted }
    }

    private func report(_ error: any Error) {
        problem = error.localizedDescription
        logger.warning("Network listener: \(error.localizedDescription)")
    }

    func broadcast() async {
        if let application { await broadcastChanges(on: application) }
    }

    func shutdown() async {
        pending?.cancel()
        await pending?.value
        pending = nil
        await stop()
    }

    private func stop() async {
        guard let current = application else { return }
        application = nil
        urls = []
        await stopHTTPListener(on: current)
        try? await current.asyncShutdown()
    }
}
