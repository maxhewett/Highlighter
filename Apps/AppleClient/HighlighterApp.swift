import AppKit
import Darwin
import SystemConfiguration
import SharedModels
import SwiftUI

@main
struct HighlighterApp: App {
    @NSApplicationDelegateAdaptor(ServerController.self) private var controller

    var body: some Scene {
        MenuBarExtra {
            ServerMenu(controller: controller)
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

    var body: some View {
        Text(controller.state.title)
        if let address = controller.address {
            Text(address.absoluteString)
        }
        Button("Open WebUI") { controller.openWebUI() }
            .disabled(!controller.isReady)
        Menu("Network Access") {
            Toggle("Enable Network Access", isOn: Binding(
                get: { controller.phoneSettings?.accessEnabled ?? false },
                set: { controller.setNetworkAccess($0) }
            ))
            .disabled(controller.configurationURL == nil || controller.state == .starting || controller.state == .stopping)
            if let settings = controller.phoneSettings, settings.accessEnabled {
                if let address = controller.phoneAddress {
                    Text(address)
                    Button("Copy Network Link") { controller.copyPhoneLink() }
                    if settings.authenticationRequired {
                        Button("Copy Access Code") { controller.copyPhoneCode() }
                        if settings.trustProfilePath != nil {
                            Button("Show iPhone Setup Profile") { controller.revealPhoneProfile() }
                        }
                    }
                } else if controller.isReady {
                    Text("Network access unavailable. See server log.")
                }
                if !settings.authenticationRequired {
                    Button("Use Current Network Address") { controller.refreshNetworkAddress() }
                        .disabled(!controller.isReady)
                }
                if settings.certificatePath != nil && settings.privateKeyPath != nil && settings.passwordPath != nil {
                    Toggle("Require Access Code", isOn: Binding(
                        get: { controller.phoneSettings?.authenticationRequired ?? false },
                        set: { controller.setPhoneAuthentication($0) }
                    ))
                    .disabled(!controller.isReady)
                }
            }
            if let message = controller.phoneSettingMessage { Text(message) }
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
        Button("Quit Highlighter") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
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
    @Published private(set) var phoneSettingMessage: String?

    @Published private var child: Process?
    private var monitor: Task<Void, Never>?
    private var quitting = false
    private var restartAfterStop = false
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
        monitor = Task {
            await startServer()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(state == .starting ? 1 : 5))
                guard !Task.isCancelled else { return }
                await refreshStatus()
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
                if status.phoneURL == phoneSettings?.url { phoneAddress = status.phoneURL }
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
        phoneAddress = status?.phoneURL == phoneSettings?.url ? status?.phoneURL : nil
        if status != nil {
            state = child == nil ? .external : .running
        } else if child != nil {
            state = .starting
        } else if state == .external {
            state = .stopped
        }
    }

    private func serverStatus(_ address: URL) async -> ServerStatus? {
        let endpoint = address.appendingPathComponent("api/v1/status")
        guard let (data, response) = try? await session.data(from: endpoint),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let status = try? JSONCoding.decoder().decode(ServerStatus.self, from: data) else { return nil }
        return status.name == "Highlighter" && status.localOnly ? status : nil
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
        let restart = restartAfterStop
        restartAfterStop = false
        if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
        else if restart { Task { await startServer() } }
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

    func setNetworkAccess(_ enabled: Bool) {
        guard (phoneSettings?.accessEnabled ?? false) != enabled else { return }
        updateNetworkSettings { phone, localPort in
            if enabled && phone["address"] == nil {
                phone["address"] = try Self.currentNetworkAddress()
                phone["port"] = localPort == 8798 ? 8799 : 8798
                phone["requireAuthentication"] = false
            }
            phone["enabled"] = enabled
        }
    }

    func refreshNetworkAddress() {
        guard let phoneSettings, phoneSettings.accessEnabled, !phoneSettings.authenticationRequired else { return }
        updateNetworkSettings { phone, _ in phone["address"] = try Self.currentNetworkAddress() }
    }

    func setPhoneAuthentication(_ required: Bool) {
        guard isReady, let phoneSettings, phoneSettings.authenticationRequired != required else { return }
        updateNetworkSettings { phone, _ in phone["requireAuthentication"] = required }
    }

    private func updateNetworkSettings(_ update: (inout [String: Any], Int) throws -> Void) {
        guard let configurationURL, state != .starting, state != .stopping else { return }
        do {
            let original = try Data(contentsOf: configurationURL)
            guard var config = try JSONSerialization.jsonObject(with: original) as? [String: Any],
                  let localPort = config["port"] as? Int else {
                throw PlatformError.invalid("The server configuration is unavailable.")
            }
            var phone = config["phoneAccess"] as? [String: Any] ?? [:]
            try update(&phone, localPort)
            guard !NSDictionary(dictionary: phone).isEqual(to: config["phoneAccess"] as? [String: Any] ?? [:]) else {
                phoneSettingMessage = nil
                return
            }
            config["phoneAccess"] = phone
            let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            let settings = try JSONCoding.decoder().decode(ServerConfiguration.self, from: data)
            try settings.validate()
            try (data + Data([10])).write(to: configurationURL, options: .atomic)
            phoneSettings = settings.phoneAccess
            phoneAddress = nil
            if ownsServer {
                phoneSettingMessage = nil
                restartAfterStop = true
                stopServer()
            } else if isReady {
                phoneSettingMessage = "Restart the independently running server to apply."
            } else {
                phoneSettingMessage = "Start the server to apply."
            }
        } catch {
            phoneSettingMessage = error.localizedDescription
        }
    }

    private static func currentNetworkAddress() throws -> String {
        let route = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        let primary = route?[kSCDynamicStorePropNetPrimaryInterface as String] as? String
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else {
            throw PlatformError.invalid("Could not read the Mac's network interfaces.")
        }
        defer { freeifaddrs(first) }
        var candidate: String?
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = entry.pointee
            guard let address = interface.ifa_addr, address.pointee.sa_family == AF_INET,
                  interface.ifa_flags & UInt32(IFF_UP) != 0,
                  interface.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: interface.ifa_name)
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            guard PhoneAccessConfiguration.isPrivateIPv4(ip) else { continue }
            if name == primary { return ip }
            if candidate == nil && name.hasPrefix("en") { candidate = ip }
        }
        guard let candidate else {
            throw PlatformError.invalid("Connect the Mac to a private IPv4 network and try again.")
        }
        return candidate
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
