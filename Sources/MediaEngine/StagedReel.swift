import Darwin
import Foundation
import SharedModels
import StorageEngine

/// Resolve the owner's destination for new exports and the recorded location for finished ones.
public struct ClipOutputs: Sendable {
    private let store: LibraryStore
    private let storage: URL
    private let webRoot: URL
    private var managed: URL { storage.appendingPathComponent("exports", isDirectory: true) }

    public init(store: LibraryStore, storage: URL, webRoot: URL) {
        self.store = store
        self.storage = storage.resolvingSymlinksInPath().standardizedFileURL
        self.webRoot = webRoot.resolvingSymlinksInPath().standardizedFileURL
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
            try Self.requireWritableDirectory(folder)
            checked = ClipExportSettings(destination: .custom, customPath: folder.path)
        } else {
            checked = ClipExportSettings(destination: settings.destination)
        }
        try await store.saveClipExportSettings(checked)
        return checked
    }

    func stage(jobID: UUID, title: String, sources: [URL]) async throws -> StagedReel {
        if let previous = try await store.publishedClip(jobID) {
            let destination = try registeredURL(previous, jobID: jobID)
            if FileManager.default.fileExists(atPath: destination.path) {
                let signature = try Self.signature(destination)
                guard signature.size == previous.artifact.fileSize,
                      try MediaFingerprint.sha256(destination) == previous.fingerprint else {
                    throw PlatformError.media("A different file occupies the recorded export path. Move it or build a new reel.")
                }
                return StagedReel(destination: destination, recovered: previous.artifact)
            }
        }

        let settings = try await store.clipExportSettings()
        let parents = Set(sources.map {
            $0.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent()
        })
        let parent = parents.count == 1 ? parents.first : nil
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
                    catch { throw PlatformError.media("Could not create \(folder.path). Choose another clip destination in Settings.") }
                }
            } else {
                folder = managed
            }
        }
        guard !isInside(folder, webRoot), Self.canonical(folder).path == folder.path else {
            throw PlatformError.invalid("The export folder was redirected or overlaps the public WebUI.")
        }
        try Self.requireWritableDirectory(folder)
        return StagedReel(destination: folder.appendingPathComponent(PublishedClip.exportName(for: title, jobID: jobID)))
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
        guard measured.size == size,
              registered.map({ abs($0.modified - measured.modified) < 0.001 }) ?? true else {
            throw PlatformError.missing("The exported file changed or is unavailable.")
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

    private static func requireWritableDirectory(_ folder: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue,
              FileManager.default.isWritableFile(atPath: folder.path) else {
            throw PlatformError.invalid("The export folder is unavailable or read-only: \(folder.path). Choose another destination in Settings.")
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

struct StagedReel {
    let temporary: URL
    let destination: URL
    let recovered: ReelArtifact?

    init(destination: URL, recovered: ReelArtifact? = nil) {
        self.destination = destination
        self.recovered = recovered
        temporary = destination.deletingLastPathComponent().appendingPathComponent(".Highlighter-\(UUID().uuidString).pending.mp4")
    }

    func publish(_ rendered: ReelArtifact, jobID: UUID, store: LibraryStore) async throws -> ReelArtifact {
        var artifact = rendered
        let directory = destination.deletingLastPathComponent()
        let signature = try ClipOutputs.signature(temporary)
        guard signature.size == artifact.fileSize else { throw PlatformError.media("The staged export changed before saving.") }
        let hash = try MediaFingerprint.sha256(temporary)
        artifact.savedPath = destination.path
        // Record the expected output before the rename, so a retry can recover a
        // published file and the watcher can reject copies by content.
        try await store.registerClip(PublishedClip(directory: directory.path, filename: destination.lastPathComponent,
                                                   fingerprint: hash, modified: signature.modified, artifact: artifact), jobID: jobID)
        try Task.checkCancellation()
        guard ClipOutputs.canonical(directory).path == directory.path,
              renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw PlatformError.media("Could not save the reel at \(destination.path). Check the destination and permissions.")
        }
        return artifact
    }

    func discardTemporary() { try? FileManager.default.removeItem(at: temporary) }
}
