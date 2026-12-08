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
        let selection = try await store.highlightSelection()
        let presentation = try await store.clipExportSettings().presentation ?? .framed
        return DailyMontagePlanner.plan(request: request, sources: sources, selection: selection, presentation: presentation)
    }

    public func process(_ job: PersistentJob) async throws {
        guard let plan = try await store.montagePlan(job.id), !plan.clips.isEmpty else {
            throw PlatformError.invalid("The daily reel plan is unavailable.")
        }
        if let saved = try await store.renderCheckpoint(job.id) {
            try await finish(saved, jobID: job.id, plan: plan)
            return
        }
        try await store.setReelProgress(job.id, phase: .planning)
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
            inputs.append(MontageInput(source: url, range: range, caption: plan.request.cueOverlays == false ? nil : clip.caption,
                                       activity: plan.request.cueOverlays == false ? nil : clip.activity,
                                       streak: clip.streak))
        }

        let local = try outputs.beginRender(job.id)
        var retained = false
        defer { if !retained { outputs.discardRender(job.id) } }
        try await store.setReelProgress(job.id, phase: .rendering)
        let rendered = try await MontageExporter.render(inputs: inputs, options: plan.request,
                                                        destination: local, theme: theme,
                                                        presentation: plan.presentation ?? .fullFrame) { fraction in
            try? await store.setReelProgress(job.id, phase: .rendering, fraction: fraction)
        }
        for recording in recordings.values { _ = try await validateSource(recording) }
        let checkpoint = try await outputs.retainRender(rendered, jobID: job.id,
            title: plan.request.title ?? plan.request.defaultTitle, sources: Array(paths.values))
        retained = true
        try await finish(checkpoint, jobID: job.id, plan: plan)
    }

    private func finish(_ checkpoint: ReelRenderCheckpoint, jobID: UUID, plan: DailyMontagePlan) async throws {
        let artifact = try await outputs.publish(checkpoint, jobID: jobID)
        try await store.completeMontage(MontageReport(jobID: jobID, plan: plan, artifact: artifact))
        outputs.discardRender(jobID)
    }
}
