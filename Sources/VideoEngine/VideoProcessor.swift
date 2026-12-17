import Foundation
import AVFoundation
import VideoToolbox
import ImageIO
import UniformTypeIdentifiers
import SharedModels

public struct HardwareCapabilities: Codable, Sendable {
    public let operatingSystem: String
    public let architecture: String
    public let h264HardwareDecode: Bool
    public let hevcHardwareDecode: Bool
    public let h264HardwareEncode: Bool
    public let hevcHardwareEncode: Bool
    public let note: String
    private static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }
    public static func current() -> Self {
        func encoding(_ codec: CMVideoCodecType) -> Bool {
            var session: VTCompressionSession?
            let status = VTCompressionSessionCreate(allocator: nil, width: 1920, height: 1080, codecType: codec, encoderSpecification: [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary, imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session)
            if let session { VTCompressionSessionInvalidate(session) }
            return status == noErr
        }
        return Self(operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString, architecture: Self.architecture, h264HardwareDecode: VTIsHardwareDecodeSupported(kCMVideoCodecType_H264), hevcHardwareDecode: VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC), h264HardwareEncode: encoding(kCMVideoCodecType_H264), hevcHardwareEncode: encoding(kCMVideoCodecType_HEVC), note: "Capability queries only; not proof of hardware use or performance for any particular file.")
    }
}
public struct VideoProcessor: Sendable {
    public let ffprobe: String?
    public let ffmpeg: String?
    public init(ffprobe: String? = nil, ffmpeg: String? = nil) { self.ffprobe = ffprobe; self.ffmpeg = ffmpeg }

    public static func isDecodeFailure(_ error: any Error) -> Bool {
        var details: NSError? = error as NSError
        for _ in 0..<8 {
            guard let detail = details else { return false }
            if detail.domain == AVFoundationErrorDomain && detail.code == AVError.Code.decodeFailed.rawValue ||
                detail.domain == NSOSStatusErrorDomain && detail.code == Int(kVTVideoDecoderBadDataErr) { return true }
            details = detail.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// Re-encode to a private staging file when the native reader encounters damaged frames.
    public func recoverForEditing(source: URL, destination: URL, duration: Double) async throws {
        guard let ffmpeg, FileManager.default.isExecutableFile(atPath: ffmpeg) else {
            throw PlatformError.media("Install FFmpeg or check the configured FFmpeg path to recover this recording.")
        }
        try await Self.runFFmpeg(ffmpeg, arguments: [
            "-nostdin", "-hide_banner", "-loglevel", "error", "-hwaccel", "none",
            "-threads", "2", "-err_detect", "ignore_err", "-i", source.path,
            "-map", "0:v:0", "-map", "0:a?", "-fps_mode", "passthrough",
            "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2", "-c:v", "libx264", "-preset", "veryfast",
            "-crf", "18", "-pix_fmt", "yuv420p", "-threads", "2", "-c:a", "aac", "-b:a", "192k",
            "-n", destination.path,
        ], staging: destination.deletingLastPathComponent(), operation: "recovery")
        let output = try await nativeMetadata(destination)
        guard output.codec == "avc1", abs(output.duration - duration) <= 0.1 else {
            throw PlatformError.media("The recovered video’s duration differs from the source. Its timestamps need review.")
        }
    }

    static func runFFmpeg(_ executable: String, arguments: [String], staging: URL, operation: String) async throws {
        let task = Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let diagnostics = staging.appendingPathComponent("ffmpeg-\(UUID().uuidString).log")
            guard FileManager.default.createFile(atPath: diagnostics.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw PlatformError.media("Couldn’t create the FFmpeg \(operation) log.")
            }
            let stderr = try FileHandle(forWritingTo: diagnostics)
            defer { try? stderr.close(); try? FileManager.default.removeItem(at: diagnostics) }
            process.standardOutput = FileHandle.nullDevice
            process.standardError = stderr
            try Task.checkCancellation()
            try process.run()
            do {
                while process.isRunning { try await Task.sleep(for: .milliseconds(200)) }
                try Task.checkCancellation()
            } catch {
                if process.isRunning { process.terminate(); process.waitUntilExit() }
                throw error
            }
            guard process.terminationStatus == 0 else {
                let log = try FileHandle(forReadingFrom: diagnostics)
                defer { try? log.close() }
                let detail = try log.read(upToCount: 1024) ?? Data()
                throw PlatformError.media("FFmpeg \(operation) exited \(process.terminationStatus). \(String(decoding: detail, as: UTF8.self))")
            }
        }
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    public func metadata(url: URL) async throws -> MediaMetadata {
        do { return try await nativeMetadata(url) }
        catch {
            guard let ffprobe else { throw error }
            return try await Task.detached(priority: .utility) { try Self.probe(url, executable: ffprobe) }.value
        }
    }
    private func nativeMetadata(_ url: URL) async throws -> MediaMetadata {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0, let track = try await asset.loadTracks(withMediaType: .video).first else { throw PlatformError.media("No readable video track") }
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let transformed = CGRect(origin: .zero, size: size).applying(transform)
        let formats = try await track.load(.formatDescriptions)
        let codecType = formats.first.map { CMFormatDescriptionGetMediaSubType($0) } ?? 0
        let bytes: [UInt8] = [24, 16, 8, 0].map { UInt8((codecType >> $0) & 0xff) }
        let codec = String(bytes: bytes, encoding: .ascii) ?? "unknown"
        let creationItem = try await asset.load(.creationDate)
        let creationDate = try await creationItem?.load(.dateValue)
        return MediaMetadata(duration: duration, width: Int(abs(transformed.width)), height: Int(abs(transformed.height)), frameRate: Double(try await track.load(.nominalFrameRate)), codec: codec, bitrate: Double(try await track.load(.estimatedDataRate)), audioTracks: try await asset.loadTracks(withMediaType: .audio).count, creationDate: creationDate, playbackCompatible: ["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased()) && ["avc1", "hvc1", "hev1"].contains(codec))
    }
    public func thumbnail(url: URL, duration: Double, destination: URL) async throws {
        do {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true; generator.maximumSize = CGSize(width: 960, height: 540)
            let result = try await generator.image(at: CMTime(seconds: min(5, duration / 2), preferredTimescale: 600))
            try Self.writeJPEG(result.image, to: destination)
        } catch {
            guard let ffmpeg else { throw error }
            let temporary = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".jpg")
            defer { try? FileManager.default.removeItem(at: temporary) }
            _ = try await Task.detached(priority: .utility) { try Self.run(ffmpeg, ["-nostdin", "-v", "error", "-ss", String(min(5, duration / 2)), "-i", url.path, "-frames:v", "1", "-vf", "scale=960:-2", "-y", temporary.path]) }.value
            let data = try Data(contentsOf: temporary)
            guard !data.isEmpty else { throw PlatformError.media("FFmpeg produced an empty thumbnail") }
            try data.write(to: destination, options: .atomic)
        }
    }

    public func highlightPoster(url: URL, within range: ScanRange, near cue: Double, destination: URL) async throws -> Double {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 540)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 30)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)
        var best: (image: CGImage, time: Double, score: Double)?
        var sampled = Set<Int64>()
        for offset in [0.0, 0.23, -0.28, 0.52, -0.56] {
            try Task.checkCancellation()
            let time = CMTime(seconds: min(range.end - 0.001, max(range.start, cue + offset)), preferredTimescale: 60_000)
            guard sampled.insert(time.value).inserted, let frame = try? await generator.image(at: time),
                  frame.actualTime.seconds >= range.start, frame.actualTime.seconds < range.end else { continue }
            let score = Self.posterQuality(frame.image) - abs(frame.actualTime.seconds - cue) * 12
            if best.map({ score > $0.score }) ?? true { best = (frame.image, frame.actualTime.seconds, score) }
        }
        try Task.checkCancellation()
        guard let best else { throw PlatformError.media("No frame was available inside the highlight.") }
        try Self.writeJPEG(best.image, to: destination)
        return best.time
    }

    public func reelCover(url: URL, duration: Double, opening: Double, destination: URL) async throws {
        guard duration.isFinite, duration > 0 else { throw PlatformError.media("The reel duration is unavailable.") }
        let start = min(opening + 0.15, duration / 2)
        let end = min(duration, start + 4)
        _ = try await highlightPoster(url: url, within: .init(start: start, end: end),
                                      near: start + min(1.6, (end - start) / 2), destination: destination)
    }

    private static func writeJPEG(_ image: CGImage, to destination: URL) throws {
        let data = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw PlatformError.media("Cannot create JPEG writer")
        }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw PlatformError.media("Cannot finalize thumbnail") }
        try (data as Data).write(to: destination, options: .atomic)
    }

    private static func posterQuality(_ image: CGImage) -> Double {
        let width = 48, height = 27
        var pixels = [UInt8](repeating: 0, count: width * height)
        return pixels.withUnsafeMutableBytes { data in
            guard let context = CGContext(data: data.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return 0 }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let ordered = data.sorted()
            let contrast = Double(ordered[ordered.count * 9 / 10]) - Double(ordered[ordered.count / 10])
            var detail = 0
            for index in data.indices.dropFirst(width) where index % width != 0 {
                detail += abs(Int(data[index]) - Int(data[index - 1]))
                detail += abs(Int(data[index]) - Int(data[index - width]))
            }
            let clipped = ordered.filter { $0 < 15 || $0 > 241 }.count
            return contrast * 0.38 + Double(detail) / Double(data.count) - Double(clipped) / Double(data.count) * 80
        }
    }
    private static func probe(_ url: URL, executable: String) throws -> MediaMetadata {
        let data = try run(executable, ["-v", "error", "-show_format", "-show_streams", "-of", "json", url.path])
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], let streams = root["streams"] as? [[String: Any]], let video = streams.first(where: { $0["codec_type"] as? String == "video" }), let format = root["format"] as? [String: Any], let duration = Double(format["duration"] as? String ?? ""), duration.isFinite, duration > 0 else { throw PlatformError.media("FFprobe returned no valid video metadata") }
        let rate = (video["avg_frame_rate"] as? String ?? "0/1").split(separator: "/").compactMap { Double($0) }
        return MediaMetadata(duration: duration, width: video["width"] as? Int ?? 0, height: video["height"] as? Int ?? 0, frameRate: rate.count == 2 && rate[1] != 0 ? rate[0] / rate[1] : 0, codec: video["codec_name"] as? String ?? "unknown", bitrate: Double(format["bit_rate"] as? String ?? "0") ?? 0, audioTracks: streams.filter { $0["codec_type"] as? String == "audio" }.count, creationDate: ((format["tags"] as? [String: String])?["creation_time"]).flatMap { ISO8601DateFormatter().date(from: $0) }, playbackCompatible: false)
    }
    /// No shell interpretation. Pipe is drained before waiting to avoid a full stdout deadlock.
    private static func run(_ executable: String, _ arguments: [String]) throws -> Data {
        guard FileManager.default.isExecutableFile(atPath: executable) else { throw PlatformError.media("Missing executable: \(executable)") }
        let process = Process(); process.executableURL = URL(fileURLWithPath: executable); process.arguments = arguments
        let output = Pipe(); process.standardOutput = output
        let errorURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)
        let errors = try FileHandle(forWritingTo: errorURL)
        defer { try? errors.close(); try? FileManager.default.removeItem(at: errorURL) }
        process.standardError = errors
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let detail = String(decoding: (try? Data(contentsOf: errorURL)) ?? Data(), as: UTF8.self)
            throw PlatformError.media("\(URL(fileURLWithPath: executable).lastPathComponent) exited \(process.terminationStatus): \(detail.prefix(1000))")
        }
        return data
    }
}
