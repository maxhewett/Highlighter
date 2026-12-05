import Foundation
import SharedModels
import StorageEngine
import VideoEngine

public struct ImportPipeline: Sendable {
    private let store: LibraryStore
    private let video: VideoProcessor
    private let thumbnails: URL
    private let automaticHighlights: Bool
    private let validateSource: @Sendable (Recording) async throws -> URL
    public init(store: LibraryStore, video: VideoProcessor, thumbnails: URL, automaticHighlights: Bool = false,
                validateSource: @escaping @Sendable (Recording) async throws -> URL) {
        self.store = store; self.video = video; self.thumbnails = thumbnails; self.automaticHighlights = automaticHighlights
        self.validateSource = validateSource
    }
    private func stage(_ job: PersistentJob, progress: Double) async throws {
        if var current = try await store.job(job.id) { current.progress = progress; try await store.save(current) }
    }
    public func process(_ job: PersistentJob) async throws {
        guard let recordingID = job.recordingID, var recording = try await store.recording(recordingID) else { throw PlatformError.missing("Job recording missing") }
        do {
            try Task.checkCancellation()
            let source = try await validateSource(recording)
            recording.state = .processing; recording.error = nil; try await store.save(recording)
            recording.metadata = try await video.metadata(url: source)
            if let date = recording.metadata?.creationDate { recording.recordedAt = date }
            try await stage(job, progress: 0.4)
            try Task.checkCancellation()
            try await video.thumbnail(url: source, duration: recording.metadata!.duration, destination: thumbnails.appendingPathComponent(recording.id.uuidString + ".jpg"))
            try Task.checkCancellation()
            _ = try await validateSource(recording)
            recording.thumbnail = true; recording.state = .ready
            let processing = try await store.folderProcessingSettings(defaults: .init(automaticHighlights: automaticHighlights))
            try await store.finishImport(recording, jobID: job.id, automaticHighlights: processing.automaticHighlights)
        } catch {
            recording.state = .failed; recording.error = error is CancellationError ? "Import cancelled; retry to resume" : error.localizedDescription
            try await store.save(recording); throw error
        }
    }
}
