import AVFoundation
import CoreGraphics
import Foundation
import GamePluginKit
import ImageIO
import SharedModels
import UniformTypeIdentifiers
import Vision

/// Single-frame diagnostics for the calibration bench.
public actor HUDInspector {
    public enum InspectionError: Error { case busy }
    public static let referenceProfile = TheFinalsHUDTracker.profile
    private var inspecting = false

    public init() {}

    public func inspect(_ input: HUDInspectionRequest, at url: URL) async throws -> HUDInspection {
        guard !inspecting else { throw InspectionError.busy }
        inspecting = true
        defer { inspecting = false }
        let task = Task.detached(priority: .utility) { try await Self.read(input, from: url) }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func read(_ input: HUDInspectionRequest, from url: URL) async throws -> HUDInspection {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 3840, height: 2160)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let stamp = CMTime(seconds: input.time, preferredTimescale: 60000)
        let (image, actualTime) = try await generator.image(at: stamp)
        try Task.checkCancellation()
        let frame = try preview(image, limit: 1280)
        guard let region = input.region else {
            return HUDInspection(time: actualTime.seconds, frame: frame, crop: nil, lines: [])
        }

        let width = Double(image.width), height = Double(image.height)
        let bounds = CGRect(x: region.x * width, y: region.y * height,
                            width: region.width * width, height: region.height * height).integral
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard let crop = image.cropping(to: bounds) else { throw PlatformError.invalid("The crop is empty on this frame.") }
        let processed = input.luminance == true
            ? try render(crop, width: crop.width, height: crop.height, grayscale: true) : crop

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let languages = input.languages ?? ["en-US"]
        let supported = try request.supportedRecognitionLanguages()
        guard languages.allSatisfy(supported.contains) else {
            let unavailable = languages.filter { !supported.contains($0) }
            throw PlatformError.invalid("Vision OCR language unavailable: \(unavailable.joined(separator: ", ")).")
        }
        request.recognitionLanguages = languages
        try VNImageRequestHandler(cgImage: processed).perform([request])
        try Task.checkCancellation()
        let lines = (request.results ?? []).compactMap { observation -> HUDInspection.Line? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let box = observation.boundingBox
            return HUDInspection.Line(text: candidate.string, confidence: Double(candidate.confidence),
                                      x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        }
        return HUDInspection(time: actualTime.seconds, frame: frame, crop: try preview(processed, limit: 960), lines: lines)
    }

    private static func preview(_ image: CGImage, limit: Int) throws -> HUDInspection.Image {
        let scale = min(1, Double(limit) / Double(max(image.width, image.height)))
        let output = scale < 1
            ? try render(image, width: max(1, Int(Double(image.width) * scale)),
                         height: max(1, Int(Double(image.height) * scale)), grayscale: false) : image
        let data = NSMutableData()
        guard let jpeg = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw PlatformError.invalid("The frame could not be encoded.")
        }
        CGImageDestinationAddImage(jpeg, output, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(jpeg) else { throw PlatformError.invalid("The frame could not be encoded.") }
        return HUDInspection.Image(width: output.width, height: output.height, jpeg: data as Data)
    }

    private static func render(_ image: CGImage, width: Int, height: Int, grayscale: Bool) throws -> CGImage {
        let colorSpace = grayscale ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
        let bitmap = grayscale ? CGImageAlphaInfo.none : CGImageAlphaInfo.noneSkipLast
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace, bitmapInfo: bitmap.rawValue) else {
            throw PlatformError.invalid("The frame could not be converted.")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw PlatformError.invalid("The frame could not be converted.") }
        return result
    }
}
