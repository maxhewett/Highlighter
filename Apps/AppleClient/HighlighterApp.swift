import AppKit
import Combine
import Darwin
import SharedModels
import Sparkle
import SwiftUI

@main
struct HighlighterApp: App {
    @NSApplicationDelegateAdaptor(ServerController.self) private var controller

    var body: some Scene {
        MenuBarExtra {
            ServerMenu(controller: controller, updates: controller.updates)
        } label: {
            Image(nsImage: Self.menuGlyph)
                .accessibilityLabel("Highlighter")
        }
    }

    private static let menuGlyph: NSImage = {
        let url = Bundle.main.resourceURL?.appendingPathComponent("dist/brand/glyph.png")
        guard let url, let image = NSImage(contentsOf: url) else {
            return NSImage(systemSymbolName: "h.square", accessibilityDescription: "Highlighter") ?? NSImage()
        }
        image.size = NSSize(width: 14 * image.size.width / image.size.height, height: 14)
        image.isTemplate = true
        return image
    }()
}

private struct ServerMenu: View {
    @ObservedObject var controller: ServerController
    @ObservedObject var updates: UpdateController

    var body: some View {
        Text(controller.state.title)
        if let address = controller.address {
            Text(address.absoluteString)
        }
        Button("Open WebUI") { controller.openWebUI() }
            .disabled(!controller.isReady)
        Menu("Network Access") {
            Button("Open Network Settings") { controller.openNetworkSettings() }
                .disabled(!controller.isReady)
            Button("Manage Passkey Accounts…") { controller.openPasskeyAccounts() }
            .disabled(!controller.isReady)
            if controller.phoneSettings?.trustProfilePath != nil {
                Button("Show iPhone Setup Profile") { controller.revealPhoneProfile() }
            }
            if let address = controller.phoneAddress {
                Text(address)
                Button("Copy Network Link") { controller.copyPhoneLink() }
                if address.hasPrefix("https://"), controller.phoneSettings?.passwordPath != nil {
                    Button("Copy Access Code") { controller.copyPhoneCode() }
                }
            }
        }
        Divider()
        if controller.ownsServer {
            Button("Stop Server") { controller.stopServer() }
                .disabled(controller.state == .stopping)
        } else {
            Button("Start Server") { Task { await controller.startServer() } }
                .disabled(!controller.canStart)
        }
        Button("Open Configuration…") { controller.openConfiguration() }
            .disabled(controller.configurationURL == nil)
        Button("Open Reel Branding Folder") { controller.openBranding() }
            .disabled(controller.brandingURL == nil || !controller.isReady)
        Button("Open Server Log") { controller.openLog() }
            .disabled(controller.logURL == nil)
        Divider()
        Button("Check for Updates…") { updates.checkForUpdates() }
            .disabled(!updates.canCheckForUpdates)
        Button("Quit Highlighter") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

@MainActor
private final class UpdateController: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published private(set) var canCheckForUpdates = false
    private lazy var sparkle = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
    private var observation: AnyCancellable?
    private var installUpdate: (() -> Void)?

    var hasAutomaticUpdate: Bool { installUpdate != nil && sparkle.updater.automaticallyDownloadsUpdates }

    func start() {
        observation = sparkle.updater.publisher(for: \.canCheckForUpdates).sink { [weak self] available in
            Task { @MainActor [weak self] in self?.canCheckForUpdates = available }
        }
        sparkle.startUpdater()
    }

    func checkForUpdates() {
        NSApp.activate()
        sparkle.checkForUpdates(nil)
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock install: @escaping () -> Void) -> Bool {
        installUpdate = install
        return true
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        installUpdate = nil
    }

    func installAutomaticUpdate() {
        guard hasAutomaticUpdate, let install = installUpdate else { return }
        installUpdate = nil
        install()
    }
}

@MainActor
private final class ServerController: NSObject, NSApplicationDelegate, ObservableObject {
    enum State: Equatable {
        case stopped, starting, running, external, stopping
        case failed(String)

        var title: String {
            switch self {
            case .stopped: "Server stopped"
            case .starting: "Waiting for server…"
            case .running: "Server running"
            case .external: "Server running independently"
            case .stopping: "Stopping server…"
            case .failed(let message): message
            }
        }
    }

    @Published private(set) var state: State = .stopped
    @Published private(set) var address: URL?
    @Published private(set) var configurationURL: URL?
    @Published private(set) var brandingURL: URL?
    @Published private(set) var logURL: URL?
    @Published private(set) var phoneAddress: String?
    @Published private(set) var phoneSettings: PhoneAccessConfiguration?
    let updates = UpdateController()

    @Published private var child: Process?
    private var monitor: Task<Void, Never>?
    private var quitting = false
    private var accountWindow: NSWindow?
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        configuration.timeoutIntervalForResource = 2
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    var ownsServer: Bool { child != nil }
    var isReady: Bool { state == .running || state == .external }
    var canStart: Bool {
        switch state {
        case .stopped, .failed: child == nil
        default: false
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        updates.start()
        monitor = Task {
            await startServer()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(state == .starting ? 1 : 5))
                guard !Task.isCancelled else { return }
                await refreshStatus()
                if updates.hasAutomaticUpdate, await canInstallAutomaticUpdate() {
                    updates.installAutomaticUpdate()
                }
            }
        }
    }

    func startServer() async {
        guard canStart, !quitting else { return }
        state = .starting
        address = nil
        brandingURL = nil
        logURL = nil
        phoneAddress = nil
        phoneSettings = nil

        do {
            let location = try configurationLocation()
            configurationURL = location.file
            let config = try JSONCoding.decoder().decode(ServerConfiguration.self, from: Data(contentsOf: location.file))
            try config.validate()
            phoneSettings = config.phoneAccess
            let host = config.host == "::1" ? "[::1]" : config.host
            guard let endpoint = URL(string: "http://\(host):\(config.port)") else {
                throw PlatformError.invalid("Invalid local server address")
            }
            address = endpoint
            let storage = URL(fileURLWithPath: config.storagePath, relativeTo: location.directory).standardizedFileURL
            brandingURL = storage.appendingPathComponent("branding", isDirectory: true)
            let log = storage.appendingPathComponent("server.log")
            if FileManager.default.fileExists(atPath: log.path) { logURL = log }

            if let status = await serverStatus(endpoint) {
                phoneAddress = status.phoneURL
                state = .external
                return
            }
            guard !Task.isCancelled, !quitting else { return }
            try launchServer(configuration: location.file, directory: location.directory, storage: storage, log: log)
            await refreshStatus()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func launchServer(configuration: URL, directory: URL, storage: URL, log: URL) throws {
        guard let tool = Bundle.main.url(forAuxiliaryExecutable: "highlighter-server") else {
            throw PlatformError.missing("Bundled Highlighter server is missing")
        }
        guard let web = Bundle.main.resourceURL?.appendingPathComponent("dist", isDirectory: true),
              FileManager.default.fileExists(atPath: web.appendingPathComponent("index.html").path) else {
            throw PlatformError.missing("Bundled WebUI is missing")
        }

        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: log.path) {
            _ = FileManager.default.createFile(atPath: log.path, contents: nil)
        }
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        try output.seekToEnd()
        logURL = log

        let process = Process()
        process.executableURL = tool
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["HIGHLIGHTER_CONFIG"] = configuration.path
        environment["HIGHLIGHTER_WEB_ROOT"] = web.path
        environment["HIGHLIGHTER_DEFAULT_NETWORK"] = "1"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        process.terminationHandler = { [weak self] process in
            let pid = process.processIdentifier
            let code = process.terminationStatus
            Task { @MainActor [weak self] in self?.serverExited(pid: pid, code: code) }
        }
        try process.run()
        child = process
    }

    private func refreshStatus() async {
        guard let address, state != .stopping, state != .starting || child != nil else { return }
        let previousState = state
        let pid = child?.processIdentifier
        let status = await serverStatus(address)
        guard address == self.address, pid == child?.processIdentifier, previousState == state else { return }
        phoneAddress = status?.phoneURL
        if status != nil {
            state = child == nil ? .external : .running
        } else if child != nil {
            state = .starting
        } else if state == .external {
            state = .stopped
        }
    }

    private func serverStatus(_ address: URL) async -> ServerStatus? {
        guard let status: ServerStatus = await readServer(address.appendingPathComponent("api/v1/status")) else { return nil }
        return status.name == "Highlighter" && status.localOnly ? status : nil
    }

    private func readServer<Value: Decodable & Sendable>(_ endpoint: URL) async -> Value? {
        guard let (data, response) = try? await session.data(from: endpoint),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        return try? JSONCoding.decoder().decode(Value.self, from: data)
    }

    private func canInstallAutomaticUpdate() async -> Bool {
        guard !quitting, state != .starting, state != .stopping else { return false }
        guard let child else { return true }
        guard state == .running, let address else { return false }
        async let jobStatus: [PersistentJob]? = readServer(address.appendingPathComponent("api/v1/jobs"))
        async let deliveryStatus: DiscordStatus? = readServer(address.appendingPathComponent("api/v1/publishing/discord"))
        let (jobs, discord) = await (jobStatus, deliveryStatus)
        guard let jobs, let discord, !quitting, self.child === child, state == .running else {
            return false
        }
        return !jobs.contains { $0.state == .running || $0.state == .queued } &&
            discord.preparingDelivery == nil && !discord.deliveries.contains { $0.state == .sending || $0.state == .queued }
    }

    func stopServer() {
        guard let child, child.isRunning, state != .stopping else { return }
        state = .stopping
        child.terminate()
    }

    private func serverExited(pid: Int32, code: Int32) {
        guard child?.processIdentifier == pid else { return }
        child = nil
        phoneAddress = nil
        state = state == .stopping ? .stopped : .failed("Server exited (\(code)). See server log.")
        if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        quitting = true
        monitor?.cancel()
        guard child != nil else { return .terminateNow }
        stopServer()
        return .terminateLater
    }

    func openWebUI() {
        if isReady, let address { NSWorkspace.shared.open(address) }
    }

    func copyPhoneLink() {
        if let phoneAddress { copy(phoneAddress) }
    }

    func openNetworkSettings() {
        guard isReady, let address, var target = URLComponents(url: address, resolvingAgainstBaseURL: false) else { return }
        target.fragment = "settings?section=network"
        if let url = target.url { NSWorkspace.shared.open(url) }
    }

    func openPasskeyAccounts() {
        guard isReady, let address else { return }
        let view = PasskeyAccountsView(address: address) { [weak self] in self?.openNetworkSettings() }
        let window: NSWindow
        if let accountWindow {
            window = accountWindow
        } else {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "Passkey Accounts"
            window.isReleasedWhenClosed = false
            window.center()
            self.accountWindow = window
        }
        window.contentViewController = NSHostingController(rootView: view)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func copyPhoneCode() {
        if let path = phoneSettings?.passwordPath, phoneAddress != nil,
           let code = try? String(contentsOfFile: path, encoding: .utf8) {
            copy(code.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func revealPhoneProfile() {
        if let path = phoneSettings?.trustProfilePath {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }

    func openConfiguration() {
        if let configurationURL { NSWorkspace.shared.open(configurationURL) }
    }

    func openBranding() {
        if let brandingURL { NSWorkspace.shared.open(brandingURL) }
    }

    func openLog() {
        if let logURL { NSWorkspace.shared.open(logURL) }
    }

    private func configurationLocation() throws -> (file: URL, directory: URL) {
        let files = FileManager.default
        let cwd = URL(fileURLWithPath: files.currentDirectoryPath, isDirectory: true)
        if let override = ProcessInfo.processInfo.environment["HIGHLIGHTER_CONFIG"] {
            return (URL(fileURLWithPath: override, relativeTo: cwd).standardizedFileURL, cwd)
        }

        let local = cwd.appendingPathComponent("Configuration/local.json")
        if files.fileExists(atPath: local.path),
           files.fileExists(atPath: cwd.appendingPathComponent("Highlighter.xcodeproj").path) {
            return (local, cwd)
        }

        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Highlighter", isDirectory: true)
        try files.createDirectory(at: support, withIntermediateDirectories: true)
        let file = support.appendingPathComponent("Configuration.json")
        if !files.fileExists(atPath: file.path) {
            var config = ServerConfiguration()
            config.storagePath = "./Library"
            if let path = config.ffprobePath, !files.isExecutableFile(atPath: path) { config.ffprobePath = nil }
            if let path = config.ffmpegPath, !files.isExecutableFile(atPath: path) { config.ffmpegPath = nil }
            let encoder = JSONCoding.encoder()
            encoder.outputFormatting.insert(.prettyPrinted)
            try encoder.encode(config).write(to: file, options: .atomic)
        }
        return (file, support)
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
