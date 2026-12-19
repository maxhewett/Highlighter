import Foundation
import SharedModels
import StorageEngine

public actor JobWorker {
    private let store: LibraryStore
    private let handler: @Sendable (PersistentJob) async throws -> Void
    private var active: (UUID, Task<Void, Error>)?
    private var ticking = false
    private var stopping = false
    public init(store: LibraryStore, handler: @escaping @Sendable (PersistentJob) async throws -> Void) { self.store = store; self.handler = handler }
    public func tick() async throws {
        guard !ticking, !stopping else { return }; ticking = true; defer { ticking = false }
        try Task.checkCancellation()
        guard var claimed = try await store.claimNext() else { return }
        if stopping || Task.isCancelled { claimed.state = .queued; try await store.save(claimed); return }
        let jobID = claimed.id
        let jobInput = claimed
        let task = Task(priority: .utility) { try await handler(jobInput) }
        active = (jobID, task)
        defer { active = nil }
        let result = await task.result
        // The reel pipeline can commit its report and completion in one transaction.
        guard var job = try await store.job(jobID), job.state == .running else { return }
        let cancelled: Bool
        switch result {
        case .success: cancelled = task.isCancelled
        case .failure(let error):
            cancelled = error is CancellationError || task.isCancelled
            if !cancelled { job.error = error.localizedDescription }
        }
        if cancelled {
            job.state = stopping && job.type != .mediaImport && job.type != .coachingExternal ? .queued : .cancelled
            job.progress = 0
        } else {
            switch result {
            case .success: job.state = .completed; job.progress = 1
            case .failure: job.state = .failed
            }
        }
        job.completedAt = job.state == .queued ? nil : Date()
        if job.state == .queued { job.startedAt = nil }
        try await store.save(job)
    }
    public func cancel(_ id: UUID) async throws {
        if let active, active.0 == id { active.1.cancel(); return }
        try await store.cancelQueuedJob(id)
    }
    public func activeJobID() -> UUID? { active?.0 }
    public func shutdown() async { stopping = true; if let active { active.1.cancel(); _ = await active.1.result } }
}
