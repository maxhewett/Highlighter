import AVFoundation
import Foundation
import SharedModels

public enum ReelExporter {
    /// Render a hard-cut MP4 from ranges in one original. The caller supplies a temporary output.
    public static func render(source: URL, segments: [ReelSegment], destination: URL,
                              theme: ReelTheme = .init()) async throws -> ReelArtifact {
        let asset = AVURLAsset(url: source)
        guard let sourceVideo = try await asset.loadTracks(withMediaType: .video).first,
              !segments.isEmpty else {
            throw PlatformError.media("A highlight reel requires readable video and at least one clip.")
        }
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw PlatformError.media("Cannot create the reel video track.")
        }
        let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first
        let sourceAudioRange = try await sourceAudio?.load(.timeRange)
        let audio = sourceAudio.flatMap { _ in
            composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        }
        let sourceVideoRange = try await sourceVideo.load(.timeRange)
        let transform = try await sourceVideo.load(.preferredTransform)
        if sourceAudio != nil, audio == nil {
            throw PlatformError.media("Cannot create the reel audio track.")
        }
        video.preferredTransform = transform
        var cursor = CMTime.zero
        var hasSelectedAudio = false
        for segment in segments {
            try Task.checkCancellation()
            let proposed = CMTimeRange(
                start: CMTime(seconds: segment.start, preferredTimescale: 60_000),
                end: CMTime(seconds: segment.end, preferredTimescale: 60_000)
            )
            let range = proposed.intersection(sourceVideoRange)
            guard range.isValid, !range.isEmpty else {
                throw PlatformError.media("A highlight clip has no source video frames.")
            }
            try video.insertTimeRange(range, of: sourceVideo, at: cursor)
            if let audio, let sourceAudio, let sourceAudioRange {
                let available = range.intersection(sourceAudioRange)
                if available.isValid, !available.isEmpty {
                    try audio.insertTimeRange(available, of: sourceAudio, at: cursor + (available.start - range.start))
                    hasSelectedAudio = true
                }
            }
            cursor = cursor + range.duration
        }
        let size = CGRect(origin: .zero, size: try await sourceVideo.load(.naturalSize)).applying(transform)
        let preset = abs(size.width) <= 1280 && abs(size.height) <= 720
            ? AVAssetExportPreset1280x720 : AVAssetExportPreset1920x1080
        guard let session = AVAssetExportSession(asset: composition, presetName: preset),
              session.supportedFileTypes.contains(.mp4) else {
            throw PlatformError.media("Cannot configure the H.264 MP4 exporter.")
        }
        if let glyph = ReelGraphics.cornerGlyph(theme) {
            let overlay = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: composition)
            let (parent, video) = ReelGraphics.animationLayers(canvas: overlay.renderSize)
            ReelGraphics.addCornerMark(glyph, to: parent, canvas: overlay.renderSize)
            overlay.animationTool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: video, in: parent)
            session.videoComposition = overlay
        }
        return try await finish(session, destination: destination, duration: cursor.seconds,
                                clipCount: segments.count, hasAudio: hasSelectedAudio)
    }

    static func finish(_ session: AVAssetExportSession, destination: URL, duration: Double,
                       clipCount: Int, hasAudio: Bool, progress: (@Sendable (Double) async -> Void)? = nil) async throws -> ReelArtifact {
        session.shouldOptimizeForNetworkUse = true
        try Task.checkCancellation()
        do {
            if #available(macOS 15, *) {
                let monitor = progress.map { update in
                    let states = session.states(updateInterval: 1)
                    return Task {
                        for await state in states {
                            if Task.isCancelled { return }
                            if case .exporting(let progress) = state { await update(progress.fractionCompleted) }
                        }
                    }
                }
                do {
                    try await session.export(to: destination, as: .mp4)
                } catch {
                    monitor?.cancel()
                    _ = await monitor?.value
                    throw error
                }
                monitor?.cancel()
                _ = await monitor?.value
            } else {
                let legacy = LegacyExport(session)
                let monitor = progress.map { update in
                    Task {
                        while !Task.isCancelled {
                            do { try await Task.sleep(for: .seconds(1)) } catch { return }
                            await update(await legacy.fraction())
                        }
                    }
                }
                do {
                    try await legacy.run(to: destination)
                } catch {
                    monitor?.cancel()
                    _ = await monitor?.value
                    throw error
                }
                monitor?.cancel()
                _ = await monitor?.value
            }
        } catch {
            try Task.checkCancellation()
            let failure = error as NSError
            let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError
            let details = [failure.localizedDescription, failure.localizedFailureReason,
                           cause.map { "\($0.domain) \($0.code)" }].compactMap { $0 }.joined(separator: ". ")
            throw PlatformError.media(details)
        }
        try Task.checkCancellation()
        return try await verifiedMP4(at: destination, duration: duration, clipCount: clipCount, hasAudio: hasAudio)
    }

    static func verifiedMP4(at destination: URL, duration: Double, clipCount: Int = 1, hasAudio: Bool) async throws -> ReelArtifact {
        let metadata = try await VideoProcessor().metadata(url: destination)
        let sizeOnDisk = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard sizeOnDisk > 0, metadata.codec == "avc1", !hasAudio || metadata.audioTracks > 0,
              abs(metadata.duration - duration) <= max(0.35, Double(clipCount) * 0.04) else {
            throw PlatformError.media("The generated MP4 did not pass codec and duration verification.")
        }
        return ReelArtifact(
            duration: metadata.duration, width: metadata.width, height: metadata.height,
            videoCodec: metadata.codec, audioTracks: metadata.audioTracks, fileSize: Int64(sizeOnDisk)
        )
    }
}

private final class LegacyExport: @unchecked Sendable {
    private let queue = DispatchQueue(label: "highlighter.legacy-export")
    private let session: AVAssetExportSession
    private var cancelled = false

    init(_ session: AVAssetExportSession) { self.session = session }

    @available(macOS, deprecated: 15)
    func fraction() async -> Double {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: Double(self.session.progress)) }
        }
    }

    func run(to destination: URL) async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                queue.async {
                    guard !self.cancelled else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    self.session.outputURL = destination
                    self.session.outputFileType = .mp4
                    self.session.exportAsynchronously {
                        self.queue.async {
                            switch self.session.status {
                            case .completed: continuation.resume()
                            case .cancelled: continuation.resume(throwing: CancellationError())
                            default:
                                continuation.resume(throwing: self.session.error ?? PlatformError.media("MP4 export did not complete."))
                            }
                        }
                    }
                }
            }
        } onCancel: {
            self.queue.async {
                self.cancelled = true
                self.session.cancelExport()
            }
        }
    }
}
