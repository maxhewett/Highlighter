import AVFoundation
import Foundation
import SharedModels

public enum DiscordAttachment {
    public static func prepare(source: URL, artifact: ReelArtifact, destination: URL, maxBytes: Int) async throws -> URL {
        let original = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard original.isRegularFile == true, original.isSymbolicLink != true,
              let size = original.fileSize, Int64(size) == artifact.fileSize else {
            throw PlatformError.media("The rendered reel is missing or has changed.")
        }
        if size <= maxBytes { return source }
        guard maxBytes > 0, artifact.duration.isFinite, artifact.duration > 0 else {
            throw PlatformError.invalid("The Discord upload budget or reel duration is invalid.")
        }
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
                    return destination
                }
                target = Int64(Double(target) * Double(maxBytes) / Double(result.fileSize) * 0.92)
            }
        }
        if let exportFailure { throw exportFailure }
        throw PlatformError.media("The full reel could not fit the Discord upload limit. Use a shorter reel or a higher limit supported by the channel.")
    }
}
