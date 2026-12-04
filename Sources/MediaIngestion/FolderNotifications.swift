import Foundation
import Dispatch
import Darwin
import SharedModels

/// Immutable collection; Dispatch sources are thread safe. Reconciliation remains authoritative.
public final class FolderNotifications: @unchecked Sendable {
    private let sources: [any DispatchSourceFileSystemObject]
    public init(folders: [WatchedFolder], changed: @escaping @Sendable () -> Void) {
        sources = folders.compactMap { folder in
            let descriptor = open(folder.path, O_EVTONLY)
            guard descriptor >= 0 else { return nil } // Scanner reports unavailable roots and retries them.
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .extend, .rename, .delete, .attrib], queue: .global(qos: .utility))
            source.setEventHandler(handler: changed)
            source.setCancelHandler { close(descriptor) }
            source.resume()
            return source
        }
    }
    public func stop() { sources.forEach { $0.cancel() } }
    deinit { sources.forEach { $0.cancel() } }
}
