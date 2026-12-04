import Darwin
import Foundation
import SharedModels

struct StagedReel {
    let temporary: URL
    let destination: URL

    init(exports: URL, jobID: UUID) throws {
        destination = exports.appendingPathComponent(ReelReport.filename(jobID: jobID))
        temporary = exports.appendingPathComponent(jobID.uuidString + ".pending.mp4")
        if FileManager.default.fileExists(atPath: temporary.path) {
            try FileManager.default.removeItem(at: temporary)
        }
    }

    func publish() throws {
        try Task.checkCancellation()
        // Same-directory rename atomically replaces a file left by an interrupted publication.
        guard rename(temporary.path, destination.path) == 0 else {
            throw PlatformError.media("Cannot publish the finished highlight reel.")
        }
    }

    func discardTemporary() { try? FileManager.default.removeItem(at: temporary) }
    func discardPublished() { try? FileManager.default.removeItem(at: destination) }
}
