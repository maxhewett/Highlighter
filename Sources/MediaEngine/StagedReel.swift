import Darwin
import Foundation
import SharedModels
import StorageEngine
import VideoEngine

/// Resolve the owner's destination for new exports and the recorded location for finished ones.
public struct ClipOutputs: Sendable {
    private let store: LibraryStore
    private let storage: URL
    private let webRoot: URL
    private let revalidation = ExportRevalidation()
    private var managed: URL { storage.appendingPathComponent("exports", isDirectory: true) }
    private var montagePosters: URL { storage.appendingPathComponent("montage-posters", isDirectory: true) }

    public init(store: LibraryStore, storage: URL, webRoot: URL) {
        self.store = store
        self.storage = storage.resolvingSymlinksInPath().standardizedFileURL
        self.webRoot = webRoot.resolvingSymlinksInPath().standardizedFileURL
    }

    public func poster(jobID: UUID, montage: Bool) -> URL? {
        let root = montage ? montagePosters : storage.appendingPathComponent("reel-posters", isDirectory: true)
        let file = root.appendingPathComponent(jobID.uuidString + ".jpg")
        guard Self.canonical(file).path == file.path,
              let size = try? Self.signature(file).size, (1...524_288).contains(size) else { return nil }
        return file
    }

    func prepareMontagePoster(jobID: UUID, source: URL, duration: Double, opening: Double) async -> URL? {
        if let existing = poster(jobID: jobID, montage: true) { return existing }
        guard Self.canonical(montagePosters).path == montagePosters.path else { return nil }
        let file = montagePosters.appendingPathComponent(jobID.uuidString + ".jpg")
        do {
            try FileManager.default.createDirectory(at: montagePosters, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try await VideoProcessor().reelCover(url: source, duration: duration, opening: opening, destination: file)
        } catch { return nil }
        return poster(jobID: jobID, montage: true)
    }

    public func update(_ settings: ClipExportSettings) async throws -> ClipExportSettings {
        let checked: ClipExportSettings
        if settings.destination == .custom {
            let entered = settings.customPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard entered.hasPrefix("/"), entered.utf8.count <= 4096, !entered.utf8.contains(0) else {
                throw PlatformError.invalid("Enter the absolute path to an existing folder on this Mac or a mounted share.")
            }
            let folder = URL(fileURLWithPath: entered).resolvingSymlinksInPath().standardizedFileURL
            guard folder.path != "/", !isInside(folder, webRoot), !isInside(folder, storage) else {
                throw PlatformError.invalid("Choose a folder outside the public WebUI and the app's storage.")
            }
            try Self.requireDirectory(folder)
            checked = ClipExportSettings(destination: .custom, customPath: folder.path, presentation: settings.presentation,
                                         frameStyle: settings.frameStyle)
        } else {
            checked = ClipExportSettings(destination: settings.destination, presentation: settings.presentation,
                                         frameStyle: settings.frameStyle)
        }
        return try await store.saveClipExportSettings(checked)
    }

    private var renderCache: URL { storage.appendingPathComponent("reel-renders", isDirectory: true) }

    private func renderFile(_ id: UUID) -> URL {
        renderCache.appendingPathComponent(id.uuidString + ".mp4")
    }

    func beginRender(_ id: UUID) throws -> URL {
        try FileManager.default.createDirectory(at: renderCache, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard Self.canonical(renderCache).path == renderCache.path else {
            throw PlatformError.media("The local render cache was redirected.")
        }
        let file = renderFile(id)
        if unlink(file.path) != 0, errno != ENOENT {
            throw Self.fileError("Could not clear the incomplete local render", path: file, code: errno)
        }
        return file
    }

    func discardRender(_ id: UUID) {
        guard Self.canonical(renderCache).path == renderCache.path else { return }
        _ = unlink(renderFile(id).path)
    }

    func retainRender(_ artifact: ReelArtifact, jobID: UUID, title: String, sources: [URL],
                      reel: ReelReport? = nil) async throws -> ReelRenderCheckpoint {
        let file = renderFile(jobID)
        guard try Self.signature(file).size == artifact.fileSize else {
            throw PlatformError.media("The local MP4 changed before it could be retained.")
        }
        let checkpoint = ReelRenderCheckpoint(
            artifact: artifact, fingerprint: try MediaFingerprint.sha256(file),
            sourceFolders: Array(Set(sources.map { Self.canonical($0).deletingLastPathComponent().path })),
            title: title, reel: reel
        )
        try await store.saveRenderCheckpoint(checkpoint, jobID: jobID)
        return checkpoint
    }

    func destination(jobID: UUID, checkpoint: ReelRenderCheckpoint) async throws -> URL {
        let settings = try await store.clipExportSettings()
        let parent = checkpoint.sourceFolders.count == 1 ? checkpoint.sourceFolders.first.map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } : nil
        let folder: URL
        switch settings.destination {
        case .custom:
            guard let path = settings.customPath else { throw PlatformError.invalid("Choose a custom export folder.") }
            folder = URL(fileURLWithPath: path)
        case .alongside:
            folder = parent ?? managed
        case .subfolder:
            if let parent {
                folder = parent.appendingPathComponent(ClipExportSettings.subfolderName, isDirectory: true)
                guard !isInside(folder, webRoot), !isInside(folder, storage),
                      Self.canonical(folder).path == folder.path else {
                    throw PlatformError.invalid("The Highlighter Clips folder must be a regular folder beside the recording.")
                }
                if !FileManager.default.fileExists(atPath: folder.path) {
                    do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
                    catch { throw PlatformError.media("Could not create \(folder.path). \(error.localizedDescription)") }
                }
            } else {
                folder = managed
            }
        }
        guard !isInside(folder, webRoot), Self.canonical(folder).path == folder.path else {
            throw PlatformError.invalid("The export folder was redirected or overlaps the public WebUI.")
        }
        try Self.requireDirectory(folder)
        return folder.appendingPathComponent(PublishedClip.exportName(for: checkpoint.title, jobID: jobID))
    }

    func publish(_ checkpoint: ReelRenderCheckpoint, jobID: UUID,
                 exclusiveRename: Bool? = nil) async throws -> ReelArtifact {
        try await store.setReelProgress(jobID, phase: .saving)
        if let previous = try await store.publishedClip(jobID),
           let path = try? registeredURL(previous, jobID: jobID),
           let signature = try? Self.signature(path),
           signature.size == checkpoint.artifact.fileSize,
           try MediaFingerprint.sha256(path) == checkpoint.fingerprint {
            return try await register(checkpoint, at: path, modified: signature.modified, jobID: jobID)
        }

        let local = renderFile(jobID)
        guard Self.canonical(local).path == local.path,
              (try? Self.signature(local).size) == checkpoint.artifact.fileSize,
              try MediaFingerprint.sha256(local) == checkpoint.fingerprint else {
            throw PlatformError.media("The retained MP4 is missing or changed. Build a new reel to render it again.")
        }
        do {
            let path = try await destination(jobID: jobID, checkpoint: checkpoint)
            // Register ownership before publishing so the watcher can reject copies and a retry
            // can recognize a file saved just before the server stopped.
            _ = try await register(checkpoint, at: path, modified: 0, jobID: jobID)
            try Self.transfer(local, to: path, exclusiveRename: exclusiveRename)
            let signature = try Self.signature(path)
            guard signature.size == checkpoint.artifact.fileSize else {
                throw PlatformError.media("The saved MP4 size differs from the retained render.")
            }
            return try await register(checkpoint, at: path, modified: signature.modified, jobID: jobID)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PlatformError.media("\(error.localizedDescription) The rendered MP4 is retained on the Mac for retry.")
        }
    }

    private func register(_ checkpoint: ReelRenderCheckpoint, at path: URL, modified: Double,
                          jobID: UUID) async throws -> ReelArtifact {
        var artifact = checkpoint.artifact
        artifact.savedPath = path.path
        try await store.registerClip(PublishedClip(directory: path.deletingLastPathComponent().path,
                                                   filename: path.lastPathComponent, fingerprint: checkpoint.fingerprint,
                                                   modified: modified, artifact: artifact), jobID: jobID)
        return artifact
    }

    private static func transfer(_ local: URL, to path: URL, exclusiveRename: Bool?) throws {
        let folder = path.deletingLastPathComponent()
        let supportsRename = exclusiveRename
            ?? (try? folder.resourceValues(forKeys: [.volumeSupportsExclusiveRenamingKey]))?.volumeSupportsExclusiveRenaming
        if supportsRename != false {
            let staging = folder.appendingPathComponent(".Highlighter-\(UUID().uuidString).pending.mp4")
            try copyExclusively(local, to: staging)
            defer { if canonical(folder).path == folder.path { _ = unlink(staging.path) } }
            try Task.checkCancellation()
            guard canonical(folder).path == folder.path else {
                throw PlatformError.media("The destination folder was redirected during the export.")
            }
            if renamex_np(staging.path, path.path, UInt32(RENAME_EXCL)) == 0 { return }
            let code = errno
            guard [ENOTSUP, ENOSYS, EACCES, EPERM].contains(code) else {
                throw fileError("Could not rename the staged MP4", path: path, code: code)
            }
        }
        // Some volumes support exclusive creation but not exclusive rename. Never
        // replace an existing file, including an export from an interrupted attempt.
        try copyExclusively(local, to: path)
    }

    private static func copyExclusively(_ source: URL, to path: URL) throws {
        try Task.checkCancellation()
        let folder = path.deletingLastPathComponent()
        guard canonical(folder).path == folder.path else {
            throw PlatformError.media("The destination folder was redirected during the export.")
        }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let descriptor = open(path.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o666)
        guard descriptor >= 0 else { throw fileError("Could not create the MP4", path: path, code: errno) }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var written = stat()
        let hasIdentity = fstat(descriptor, &written) == 0
        do {
            while let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty {
                try Task.checkCancellation()
                try output.write(contentsOf: data)
            }
            try output.synchronize()
            try output.close()
        } catch {
            try? output.close()
            var current = stat()
            if hasIdentity, canonical(folder).path == folder.path, lstat(path.path, &current) == 0,
               current.st_dev == written.st_dev, current.st_ino == written.st_ino {
                _ = unlink(path.path)
            }
            if error is CancellationError { throw error }
            let cause = error as NSError
            throw PlatformError.media("Could not write the MP4 at \(path.path). \(cause.localizedDescription) (\(cause.domain) \(cause.code))")
        }
    }

    private static func fileError(_ action: String, path: URL, code: Int32) -> PlatformError {
        PlatformError.media("\(action) at \(path.path). \(String(cString: strerror(code))) (errno \(code))")
    }

    public func removeManagedMontage(_ id: UUID) async throws {
        guard let report = try await store.montage(id), let clip = try await store.publishedClip(id) else {
            throw PlatformError.missing("The finished reel is unavailable.")
        }
        let url = try registeredURL(clip, jobID: id)
        guard url.deletingLastPathComponent().path == managed.path,
              try Self.signature(url).size == report.artifact.fileSize,
              try MediaFingerprint.sha256(url) == clip.fingerprint else {
            throw PlatformError.invalid("Only unchanged reels in Highlighter’s own exports folder can be deleted.")
        }
        try FileManager.default.removeItem(at: url)
        try await store.removeMontage(id)
        if let image = poster(jobID: id, montage: true) { try? FileManager.default.removeItem(at: image) }
    }

    public func locate(jobID: UUID, size: Int64) async throws -> (url: URL, modified: Double) {
        let registered = try await store.publishedClip(jobID)
        let file: URL
        if let registered {
            file = try registeredURL(registered, jobID: jobID)
        } else {
            file = managed.appendingPathComponent(ReelReport.filename(jobID: jobID))
            guard Self.canonical(file).path == file.path else { throw PlatformError.missing("The reel is unavailable.") }
        }
        let measured = try Self.signature(file)
        guard measured.size == size else {
            throw PlatformError.missing("The exported file changed or is unavailable.")
        }
        if let registered, abs(registered.modified - measured.modified) >= 0.001 {
            try await revalidation.verify(jobID: jobID, clip: registered, file: file, modified: measured.modified, store: store)
        }
        return (file, measured.modified)
    }

    private func registeredURL(_ record: PublishedClip, jobID: UUID) throws -> URL {
        let directory = URL(fileURLWithPath: record.directory, isDirectory: true)
        let url = directory.appendingPathComponent(record.filename, isDirectory: false)
        guard PublishedClip.exportID(for: record.filename) == jobID, !isInside(directory, webRoot),
              Self.canonical(url).path == url.path else { throw PlatformError.missing("The reel is outside its saved location.") }
        return url
    }

    private func isInside(_ path: URL, _ root: URL) -> Bool {
        let value = Self.canonical(path).path.lowercased()
        let prefix = root.path.lowercased()
        return value == prefix || value.hasPrefix(prefix == "/" ? "/" : prefix + "/")
    }

    static func canonical(_ url: URL) -> URL { url.resolvingSymlinksInPath().standardizedFileURL }

    private static func requireDirectory(_ folder: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw PlatformError.invalid("The export folder is unavailable at \(folder.path). Check that the share is mounted or change the clip destination in Settings.")
        }
    }

    static func signature(_ file: URL) throws -> (size: Int64, modified: Double) {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let bytes = attributes[.size] as? NSNumber, let time = attributes[.modificationDate] as? Date else {
            throw PlatformError.media("The exported clip is unavailable.")
        }
        return (bytes.int64Value, time.timeIntervalSince1970)
    }
}

private actor ExportRevalidation {
    private struct Key: Hashable {
        let jobID: UUID
        let path: String
        let fingerprint: String
        let modified: Double
    }

    private var pending: [Key: Task<Void, Error>] = [:]

    func verify(jobID: UUID, clip: PublishedClip, file: URL, modified: Double, store: LibraryStore) async throws {
        let key = Key(jobID: jobID, path: file.path, fingerprint: clip.fingerprint, modified: modified)
        if let task = pending[key] { return try await task.value }
        let task = Task.detached(priority: .utility) {
            guard try MediaFingerprint.sha256(file) == clip.fingerprint else {
                throw PlatformError.missing("The exported file changed after publication.")
            }
            let after = try ClipOutputs.signature(file)
            guard ClipOutputs.canonical(file).path == file.path, after.size == clip.artifact.fileSize,
                  after.modified == modified else {
                throw PlatformError.missing("The exported file changed while being verified.")
            }
            try await store.refreshClipModified(jobID, verified: clip, modified: modified)
        }
        pending[key] = task
        defer { pending[key] = nil }
        try await task.value
    }
}
