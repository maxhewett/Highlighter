import AVFoundation
import Foundation
import SharedModels

public enum DiscordAttachment {
    // Leave room for request framing under Discord's default per-file limit.
    public static let maxBytes = 19 * 1024 * 1024

    public static func prepare(source: URL, artifact: ReelArtifact, destination: URL) async throws -> URL {
        let original = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard original.isRegularFile == true, original.isSymbolicLink != true,
              let size = original.fileSize, Int64(size) == artifact.fileSize else {
            throw PlatformError.media("The rendered reel is missing or has changed.")
        }
        if size <= maxBytes { return source }
        let asset = AVURLAsset(url: source)
        for preset in [AVAssetExportPresetMediumQuality, AVAssetExportPresetLowQuality] {
            try Task.checkCancellation()
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            guard let export = AVAssetExportSession(asset: asset, presetName: preset),
                  export.supportedFileTypes.contains(.mp4) else { continue }
            let result = try await ReelExporter.finish(export, destination: destination, duration: artifact.duration,
                                                       clipCount: 1, hasAudio: artifact.audioTracks > 0)
            if result.fileSize <= maxBytes { return destination }
        }
        throw PlatformError.media("The Discord copy is still too large. Build a shorter daily reel and try again.")
    }
}
