import AVFoundation
import Foundation
import SharedModels

public enum DiscordAttachment {
    public static func prepare(source: URL, artifact: ReelArtifact, destination: URL, maxBytes: Int,
                               ffmpeg: String? = nil, onFallback: (@Sendable (String) async -> Void)? = nil) async throws -> URL {
        try await prepare(source: source, artifact: artifact, destination: destination, maxBytes: maxBytes,
                          ffmpeg: ffmpeg, onFallback: onFallback, native: compressWithAVFoundation)
    }

    static func prepare(source: URL, artifact: ReelArtifact, destination: URL, maxBytes: Int, ffmpeg: String?,
                        onFallback: (@Sendable (String) async -> Void)? = nil,
                        native: @Sendable (URL, ReelArtifact, URL, Int) async throws -> Void) async throws -> URL {
        try Task.checkCancellation()
        let original = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard original.isRegularFile == true, original.isSymbolicLink != true,
              let size = original.fileSize, Int64(size) == artifact.fileSize else {
            throw PlatformError.media("The rendered reel is missing or has changed.")
        }
        if size <= maxBytes { return source }
        guard maxBytes > 0, artifact.duration.isFinite, artifact.duration > 0, artifact.width > 0, artifact.height > 0 else {
            throw PlatformError.invalid("The Discord upload budget or reel duration is invalid.")
        }
        do {
            try await native(source, artifact, destination, maxBytes)
        } catch {
            if error is CancellationError { throw error }
            try Task.checkCancellation()
            let nativeFailure = error.localizedDescription
            guard let ffmpeg, FileManager.default.isExecutableFile(atPath: ffmpeg) else {
                throw PlatformError.media("\(nativeFailure) The configured FFmpeg executable is unavailable for Discord fallback.")
            }
            await onFallback?(nativeFailure)
            do {
                try await compressWithFFmpeg(ffmpeg, source: source, artifact: artifact, destination: destination, maxBytes: maxBytes)
            } catch {
                if error is CancellationError { throw error }
                try Task.checkCancellation()
                throw PlatformError.media("Native export failed. \(nativeFailure) FFmpeg fallback failed. \(error.localizedDescription)")
            }
        }
        return destination
    }

    private static func compressWithAVFoundation(source: URL, artifact: ReelArtifact, destination: URL, maxBytes: Int) async throws {
        let asset = AVURLAsset(url: source)
        let bitrate = Double(maxBytes) * 8 / artifact.duration
        let longEdge = max(artifact.width, artifact.height)
        // Spend a tight bitrate on fewer pixels instead of blurring a nominally larger frame.
        let presets = [
            (AVAssetExportPreset1920x1080, 1280, 3_000_000.0),
            (AVAssetExportPreset1280x720, 960, 1_150_000.0),
            (AVAssetExportPreset960x540, 640, 650_000.0),
            (AVAssetExportPreset640x480, 0, 0.0),
        ]
        var exportFailure: Error?
        for (preset, minimumEdge, minimumBitrate) in presets where longEdge > minimumEdge && bitrate >= minimumBitrate {
            // Allow for encoder overshoot, then adjust once using the measured size.
            var target = Int64(Double(maxBytes) * 0.90)
            for _ in 0..<2 {
                try Task.checkCancellation()
                guard let export = AVAssetExportSession(asset: asset, presetName: preset),
                      export.supportedFileTypes.contains(.mp4) else { break }
                export.fileLengthLimit = target
                export.canPerformMultiplePassesOverSourceMediaData = true
                let attempt = destination.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).mp4")
                defer { try? FileManager.default.removeItem(at: attempt) }
                let result: ReelArtifact
                do {
                    result = try await ReelExporter.finish(export, destination: attempt, duration: artifact.duration,
                                                           clipCount: 1, hasAudio: artifact.audioTracks > 0)
                } catch {
                    try Task.checkCancellation()
                    exportFailure = error
                    break
                }
                if result.fileSize <= maxBytes {
                    try FileManager.default.moveItem(at: attempt, to: destination)
                    return
                }
                target = Int64(Double(target) * Double(maxBytes) / Double(result.fileSize) * 0.92)
            }
        }
        if let exportFailure { throw exportFailure }
        throw PlatformError.media("The full reel could not fit the Discord upload limit. Use a shorter reel or a higher limit supported by the channel.")
    }

    private static func compressWithFFmpeg(_ ffmpeg: String, source: URL, artifact: ReelArtifact,
                                           destination: URL, maxBytes: Int) async throws {
        let staging = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: staging) }
        // Leave room for the MP4 container and AAC framing. The second pass spends the rest on video.
        let total = Double(maxBytes) * 0.97 * 8 / artifact.duration
        let hasAudio = artifact.audioTracks > 0
        guard total >= 64_000, total < Double(Int.max) else {
            throw PlatformError.media("The full reel cannot fit the Discord upload budget.")
        }
        let audioBitrate = hasAudio ? min(160_000, max(32_000, Int(total * 0.10))) : 0
        var videoBitrate = Int(total) - audioBitrate
        let audio = hasAudio ? ["-map", "0:a:0", "-c:a", "aac", "-b:a", String(audioBitrate)] : ["-an"]

        for index in 0..<2 {
            // A fresh path also avoids reusing AVFoundation metadata and URL resource values from the previous encode.
            let attempt = staging.appendingPathComponent("attachment-\(index).mp4")
            let stats = staging.appendingPathComponent("pass-\(index)").path
            let height: Int
            switch videoBitrate {
            case 14_000_000...: height = 2160
            case 7_000_000...: height = 1440
            case 3_000_000...: height = 1080
            case 1_150_000...: height = 720
            case 650_000...: height = 540
            default: height = 360
            }
            let edge = height * 16 / 9
            let landscape = artifact.width >= artifact.height
            let widthLimit = min(artifact.width, landscape ? edge : height)
            let heightLimit = min(artifact.height, landscape ? height : edge)
            let scale = "scale=\(widthLimit):\(heightLimit):force_original_aspect_ratio=decrease:force_divisible_by=2"
            let encode = ["-nostdin", "-hide_banner", "-loglevel", "error", "-hwaccel", "none",
                          "-threads", "2", "-i", source.path, "-map", "0:v:0", "-vf", scale,
                          "-c:v", "libx264", "-preset", "fast", "-threads", "2", "-pix_fmt", "yuv420p",
                          "-b:v", String(videoBitrate), "-passlogfile", stats]
            try await VideoProcessor.runFFmpeg(ffmpeg, arguments: encode + ["-pass", "1", "-an", "-f", "null", "-"],
                                               staging: staging, operation: "Discord encode")
            try await VideoProcessor.runFFmpeg(ffmpeg, arguments: encode + ["-pass", "2"] + audio
                                               + ["-movflags", "+faststart", "-n", attempt.path],
                                               staging: staging, operation: "Discord encode")
            let result = try await ReelExporter.verifiedMP4(at: attempt, duration: artifact.duration, hasAudio: hasAudio)
            try Task.checkCancellation()
            if result.fileSize <= maxBytes {
                try FileManager.default.moveItem(at: attempt, to: destination)
                return
            }
            // Short edits can overshoot even with two passes. Use measured size and a wider margin on retry.
            videoBitrate = max(32_000, Int(Double(videoBitrate) * Double(maxBytes) / Double(result.fileSize) * 0.93))
        }
        throw PlatformError.media("The FFmpeg attachment still exceeds the Discord upload budget.")
    }
}
