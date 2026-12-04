import ClipEngine
import Foundation
import SharedModels
import StorageEngine
import VideoEngine

public struct DailyMontagePipeline: Sendable {
    private let store: LibraryStore
    private let outputs: ClipOutputs
    private let theme: ReelTheme
    private let validateSource: @Sendable (Recording) async throws -> URL

    public init(store: LibraryStore, outputs: ClipOutputs, theme: ReelTheme = .init(),
                validateSource: @escaping @Sendable (Recording) async throws -> URL) {
        self.store = store
        self.outputs = outputs
        self.theme = theme
        self.validateSource = validateSource
    }

    public static func enqueue(_ input: DailyMontageRequest, in store: LibraryStore) async throws -> PersistentJob {
        try await store.enqueueMontage(plan(input, in: store))
    }

    public static func plan(_ input: DailyMontageRequest, in store: LibraryStore) async throws -> DailyMontagePlan {
        let (request, window) = try input.validated()
        let sources = try await store.montageSources(in: window, dateBasis: request.dateBasis)
        return DailyMontagePlanner.plan(request: request, sources: sources)
    }

    public func process(_ job: PersistentJob) async throws {
        guard let plan = try await store.montagePlan(job.id), !plan.clips.isEmpty else {
            throw PlatformError.invalid("The daily reel plan is unavailable.")
        }
        var recordings: [UUID: Recording] = [:]
        var paths: [UUID: URL] = [:]
        var inputs: [MontageInput] = []
        for clip in plan.clips {
            try Task.checkCancellation()
            if recordings[clip.recordingID] == nil {
                recordings[clip.recordingID] = try await store.recording(clip.recordingID)
            }
            guard let recording = recordings[clip.recordingID], recording.state == .ready,
                  let metadata = recording.metadata, recording.fingerprint == clip.sourceFingerprint else {
                throw PlatformError.media("A montage source recording changed or is unavailable.")
            }
            if paths[recording.id] == nil { paths[recording.id] = try await validateSource(recording) }
            guard let url = paths[recording.id] else { throw PlatformError.media("A montage source path is unavailable.") }
            let range = try ScanRange(start: clip.start, end: clip.end).validated(for: metadata.duration)
            inputs.append(MontageInput(source: url, range: range, caption: clip.caption))
        }

        let file = try await outputs.stage(jobID: job.id, title: plan.request.title ?? "Daily Highlights \(plan.request.day)",
                                          sources: Array(paths.values))
        defer { file.discardTemporary() }
        let artifact: ReelArtifact
        if let recovered = file.recovered {
            artifact = recovered
        } else {
            try await store.setJobProgress(job.id, 0.85)
            let rendered = try await MontageExporter.render(inputs: inputs, options: plan.request,
                                                            destination: file.temporary, theme: theme)
            for recording in recordings.values { _ = try await validateSource(recording) }
            artifact = try await file.publish(rendered, jobID: job.id, store: store)
        }
        try await store.completeMontage(MontageReport(jobID: job.id, plan: plan, artifact: artifact))
    }
}
