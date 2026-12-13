import Foundation
import SharedModels
import StorageEngine

public enum MediaPaths {
    public static let extensions: Set<String> = ["mp4", "mov", "mkv", "m4v"]
    public static func contained(_ path: String, root: String) -> Bool {
        let p = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        let r = URL(fileURLWithPath: root).resolvingSymlinksInPath().standardizedFileURL.path
        return p.hasPrefix(r + "/")
    }
    public static func fingerprint(_ url: URL) throws -> String {
        try MediaFingerprint.sha256(url)
    }
    public static func signature(_ url: URL) throws -> (Int64, Double) {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attrs[.size] as? NSNumber, let date = attrs[.modificationDate] as? Date, attrs[.type] as? FileAttributeType == .typeRegular else { throw PlatformError.invalid("Not a regular media file") }
        return (size.int64Value, date.timeIntervalSince1970)
    }
    public static func authorized(_ recording: Recording, folders: [WatchedFolder]) throws -> URL {
        guard let folder = folders.first(where: { $0.id == recording.folderID }), contained(recording.sourcePath, root: folder.path) else { throw PlatformError.invalid("Source is outside its configured root") }
        let url = URL(fileURLWithPath: recording.sourcePath)
        let signature = try signature(url)
        guard signature.0 == recording.fileSize, abs(signature.1 - recording.sourceModified) < 0.001 else { throw PlatformError.media("Source changed after import; restore it before playback or retry") }
        return url
    }
}
public actor FolderIngestor {
    private let store: LibraryStore
    private let configuration: ServerConfiguration
    private var scans: [String: FolderScanStatus] = [:]
    private var notificationFolders: [WatchedFolder] = []
    private var notifications: FolderNotifications?
    private var hashing: (folderID: String, task: Task<String, Error>)?
    public private(set) var errors: [String] = []
    private var scanning = false
    private var stopped = false
    public init(store: LibraryStore, configuration: ServerConfiguration) { self.store = store; self.configuration = configuration }

    public func folders() async throws -> [WatchedFolder] {
        try await store.watchedFolders(configured: configuration.watchedFolders)
    }

    public func settings() async throws -> FolderProcessingSettings {
        try await store.folderProcessingSettings(defaults: FolderProcessingSettings(
            stabilitySeconds: configuration.stabilitySeconds, scanIntervalSeconds: configuration.scanIntervalSeconds,
            automaticHighlights: configuration.automaticHighlights != false))
    }

    public func monitor() async throws -> FolderMonitor {
        let processing = try await settings()
        return try await FolderMonitor(folders: status(), stabilitySeconds: processing.stabilitySeconds,
                                       scanIntervalSeconds: processing.scanIntervalSeconds, automaticHighlights: processing.automaticHighlights)
    }

    public func status() async throws -> [FolderScanStatus] {
        try await folders().map { folder in
            if folder.paused == true {
                return FolderScanStatus(folder: folder, state: .paused, lastScanAt: scans[folder.id]?.lastScanAt)
            }
            guard let result = scans[folder.id], result.folder == folder else {
                return FolderScanStatus(folder: folder, state: .waiting)
            }
            return result
        }
    }

    public func add(_ input: AddWatchedFolder) async throws -> WatchedFolder {
        let entered = input.path.trimmingCharacters(in: .whitespacesAndNewlines)
        let player = input.player.trimmingCharacters(in: .whitespacesAndNewlines)
        guard entered.hasPrefix("/"), entered.utf8.count <= 4_096, !entered.utf8.contains(0),
              (1...80).contains(player.count), !player.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              ["the-finals", "other"].contains(input.game) else {
            throw PlatformError.invalid("Enter an absolute folder path, a player name, and a game.")
        }
        let root = URL(fileURLWithPath: entered).resolvingSymlinksInPath().standardizedFileURL.path
        guard root != "/", Self.accessibleDirectory(root) else {
            throw PlatformError.invalid("Choose a readable folder on this Mac or mount the share first.")
        }
        for configured in [configuration.storagePath, configuration.webRoot] {
            let protected = URL(fileURLWithPath: configured).resolvingSymlinksInPath().standardizedFileURL.path
            guard root != protected, !root.hasPrefix(protected + "/"), !protected.hasPrefix(root + "/") else {
                throw PlatformError.invalid("Choose a recordings folder outside Highlighter storage and the WebUI.")
            }
        }
        let folder = WatchedFolder(id: UUID().uuidString, path: root, game: input.game, player: player,
                                   includeSubfolders: input.includeSubfolders)
        try await store.addWatchedFolder(folder, configured: configuration.watchedFolders)
        Task(priority: .utility) { await self.scan() }
        return folder
    }

    public func setPaused(_ id: String, paused: Bool) async throws {
        try await store.setFolderPaused(id, paused: paused, configured: configuration.watchedFolders)
        if paused, hashing?.folderID == id { hashing?.task.cancel() }
        if !paused, scans[id]?.state == .paused { scans[id] = nil }
        Task(priority: .utility) { await self.scan() }
    }

    public func setSubfolders(_ id: String, include: Bool) async throws {
        try await store.setFolderSubfolders(id, include: include, configured: configuration.watchedFolders)
        if !include, hashing?.folderID == id { hashing?.task.cancel() }
        scans[id] = nil
        Task(priority: .utility) { await self.scan() }
    }

    public func scan(now: Date = Date()) async {
        guard !stopped, !scanning, !Task.isCancelled else { return }
        scanning = true
        defer { scanning = false }
        do {
            let current = try await folders()
            let processing = try await settings()
            guard !stopped else { return }
            let active = current.filter { $0.paused != true }
            let reachable = active.filter { Self.accessibleDirectory($0.path) }
            updateNotifications(reachable)
            var results: [String: FolderScanStatus] = [:]
            for folder in active {
                try Task.checkCancellation()
                results[folder.id] = try await scan(folder, reachable: reachable.contains(folder), now: now,
                                                    stabilitySeconds: processing.stabilitySeconds)
            }
            for folder in current where folder.paused == true {
                results[folder.id] = FolderScanStatus(folder: folder, state: .paused, lastScanAt: scans[folder.id]?.lastScanAt)
            }
            scans = results
            errors = current.flatMap { results[$0.id]?.issues ?? [] }
            for (id, status) in results {
                for issue in status.issues {
                    try? await store.appendDiagnostic(.init(area: .folders, level: .warning, reference: id, message: issue), repeatAfter: 300)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            errors = [error.localizedDescription]
            try? await store.appendDiagnostic(.init(area: .folders, level: .error, message: error.localizedDescription), repeatAfter: 300)
        }
    }

    public func stopNotifications() {
        stopped = true
        hashing?.task.cancel()
        notifications = nil
        notificationFolders = []
    }

    private func updateNotifications(_ folders: [WatchedFolder]) {
        guard notificationFolders != folders else { return }
        notificationFolders = folders
        notifications = FolderNotifications(folders: folders) { [weak self] in
            Task { await self?.scan() }
        }
    }

    private static func accessibleDirectory(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) &&
            directory.boolValue && FileManager.default.isReadableFile(atPath: path)
    }

    private func scan(_ folder: WatchedFolder, reachable: Bool, now: Date, stabilitySeconds: Double) async throws -> FolderScanStatus {
        var issues: [String] = []
        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        if folder.includeSubfolders == false { options.insert(.skipsSubdirectoryDescendants) }
        guard reachable, let enumerator = FileManager.default.enumerator(
            at: URL(fileURLWithPath: folder.path), includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: options,
            errorHandler: { url, error in
                if issues.count < 5 { issues.append("\(url.path): \(error.localizedDescription)") }
                return true
            }
        ) else {
            return FolderScanStatus(folder: folder, state: .offline, lastScanAt: now,
                                    issues: ["Watched folder unavailable: \(folder.path)"])
        }
        var waiting = 0
        while let url = enumerator.nextObject() as? URL {
            try Task.checkCancellation()
            if url.lastPathComponent.caseInsensitiveCompare(ClipExportSettings.subfolderName) == .orderedSame,
               (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                enumerator.skipDescendants()
                continue
            }
            guard MediaPaths.extensions.contains(url.pathExtension.lowercased()),
                  PublishedClip.exportID(for: url.lastPathComponent) == nil,
                  MediaPaths.contained(url.path, root: folder.path) else { continue }
            do {
                if try await store.contains(path: url.path) { continue }
                let before = try MediaPaths.signature(url)
                if try await store.knownUnchanged(path: url.path, size: before.0, modified: before.1) { continue }
                guard try await store.observe(path: url.path, size: before.0, modified: before.1,
                                              now: now.timeIntervalSince1970, stability: stabilitySeconds) else {
                    waiting += 1
                    continue
                }
                let fingerprint = try await fingerprint(url, folderID: folder.id)
                let after = try MediaPaths.signature(url)
                guard before == after, MediaPaths.contained(url.path, root: folder.path) else { continue }
                let recording = Recording(path: url.path, folder: folder, fingerprint: fingerprint,
                                          fileSize: after.0, modified: after.1)
                try await store.importFromWatch(recording, configured: configuration.watchedFolders)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if issues.count < 5 { issues.append("\(url.lastPathComponent): \(error.localizedDescription)") }
            }
        }
        return FolderScanStatus(folder: folder, state: issues.isEmpty ? .watching : .partial,
                                lastScanAt: now, waitingForStability: waiting, issues: issues)
    }

    private func fingerprint(_ url: URL, folderID: String) async throws -> String {
        let task = Task.detached(priority: .utility) { try MediaPaths.fingerprint(url) }
        hashing = (folderID, task)
        defer { hashing = nil }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
