import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Foundation
import GamePluginKit
import SharedModels
import Vision

public struct OCRObservation: Codable, Sendable {
    public var timestamp: Double
    public var regionID: String
    public var text: String
    public var confidence: Double
}

public struct AnalysisTimeline: Codable, Sendable {
    public var schemaVersion: Int = 1
    public var source: String
    public var profileID: String
    public var calibrated: Bool
    public var samplingRate: Double
    public var duration: Double
    public var elapsedSeconds: Double
    public var decodedFrames: Int
    public var sampledFrames: Int
    public var regionsAnalyzed: Int
    public var ocrSeconds: Double
    public var events: [GameplayEvent]
    public var observations: [OCRObservation]
    public var warnings: [String]
    public var realTimeRatio: Double
}

public struct GameplayScan: Sendable {
    public let timeline: AnalysisTimeline
    public let range: ScanRange
    public let cues: [HUDCue]
}

public struct GameplayScanUpdate: Sendable {
    public let range: ScanRange
    public let time: Double
    public let markers: [ReelProgressMarker]
    public let jpeg: Data?

    public var fraction: Double { min(1, max(0, (time - range.start) / range.duration)) }
}

public enum FrameAnalyzer {
    public static func analyze(
        url: URL, rate: Double, profile: HUDProfile, maxObservations: Int = 100_000
    ) async throws -> AnalysisTimeline {
        try await scan(
            url: url, rate: rate, profile: profile, range: nil, maxObservations: maxObservations,
            gameplay: false, progress: nil
        ).timeline
    }

    public static func analyzeFinals(
        url: URL, range: ScanRange? = nil, rate: Double = 2.5, maxObservations: Int = 0,
        progress: (@Sendable (GameplayScanUpdate) async throws -> Void)? = nil
    ) async throws -> GameplayScan {
        try await scan(
            url: url, rate: rate, profile: TheFinalsHUDTracker.profile, range: range,
            maxObservations: maxObservations, gameplay: true, progress: progress
        )
    }

    private static func scan(
        url: URL, rate: Double, profile: HUDProfile, range: ScanRange?, maxObservations: Int, gameplay: Bool,
        progress: (@Sendable (GameplayScanUpdate) async throws -> Void)?
    ) async throws -> GameplayScan {
        guard rate.isFinite, rate > 0, rate <= 30 else { throw PlatformError.invalid("Sampling rate must be >0 and <=30") }
        try profile.validate()
        let asset = AVURLAsset(url: url)
        let assetDuration = try await asset.load(.duration).seconds
        guard assetDuration.isFinite, assetDuration > 0,
              let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw PlatformError.media("No AVFoundation-readable video. Remux unsupported containers before analysis.")
        }
        let timeRange = try (range ?? ScanRange(start: 0, end: assetDuration)).validated(for: assetDuration)
        let transform = try await track.load(.preferredTransform)
        let orientation = orientation(for: transform)
        if gameplay {
            let size = try await track.load(.naturalSize)
            guard orientation == .up, size.height > 0, abs(size.width / size.height - 16.0 / 9) < 0.07 else {
                throw PlatformError.media("The experimental HUD profile requires a landscape 16:9 recording.")
            }
        }

        let task = Task.detached(priority: .utility) {
            let clock = ContinuousClock()
            let started = clock.now
            let reader = try AVAssetReader(asset: asset)
            let video = AVAssetReaderTrackOutput(
                track: track,
                outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            )
            video.alwaysCopiesSampleData = false
            guard reader.canAdd(video) else { throw PlatformError.media("Cannot attach video reader output") }
            reader.add(video)
            if range != nil {
                reader.timeRange = CMTimeRange(
                    start: CMTime(seconds: timeRange.start, preferredTimescale: 60_000),
                    end: CMTime(seconds: timeRange.end, preferredTimescale: 60_000)
                )
            }
            guard reader.startReading() else { throw PlatformError.media(reader.error?.localizedDescription ?? "Cannot start frame reader") }
            defer { reader.cancelReading() }

            var nextTime = timeRange.start
            var decoded = 0
            var sampled = 0
            var analyzed = 0
            var ocrTime = 0.0
            var observations: [OCRObservation] = []
            var events: [GameplayEvent] = []
            var lastMatch: [String: Double] = [:]
            var lastSeen: [String: Double] = [:]
            var tracker = TheFinalsHUDTracker()
            var lastCenterCue = -Double.infinity
            var truncated = false
            var lastProgress: ContinuousClock.Instant?
            var lastPreview: ContinuousClock.Instant?
            let previewContext = progress == nil ? nil : CIContext(options: [.cacheIntermediates: false])
            let regionRequests = profile.regions.map { region in
                (region, OCRRegionReader(region: region, languages: profile.languages, crop: gameplay))
            }

            while true {
                try Task.checkCancellation()
                // Drain decoded sample buffers every iteration so long recordings cannot retain frame memory.
                let frame = try autoreleasepool { () -> (Double, [String: HUDReading], Data?)? in
                    guard let sample = video.copyNextSampleBuffer() else { return nil }
                    decoded += 1
                    let timestamp = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                    guard timestamp.isFinite, timestamp + 0.00001 >= nextTime else { return (-1, [:], nil) }
                    sampled += 1
                    let followBanner = gameplay && timestamp - lastCenterCue <= 1.4
                    nextTime = timestamp + 1 / (followBanner ? max(rate, 5) : rate)
                    guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return (timestamp, [:], nil) }
                    var reading: [String: HUDReading] = [:]
                    let periodicAudit = sampled == 1 || sampled.isMultiple(of: 3)
                    for (region, scanner) in regionRequests {
                        if gameplay {
                            if region.id == TheFinalsHUDTracker.spectatedPlayer,
                               !TheFinalsHUDTracker.isSpectatorFooter(reading[TheFinalsHUDTracker.spectator]) { continue }
                            if region.id == TheFinalsHUDTracker.activePlayer, sampled.isMultiple(of: 2) { continue }
                            if region.id == TheFinalsHUDTracker.scoreboard, sampled.isMultiple(of: 2), !followBanner {
                                let banner = reading[TheFinalsHUDTracker.center].flatMap { TheFinalsHUDTracker.centerKind($0.text) }
                                if banner?.isObjective != true { continue }
                            }
                        }
                        let began = clock.now
                        let specialized = gameplay && scanner.isContextRegion
                        let precise = specialized || periodicAudit || timestamp - lastCenterCue <= 1.25
                        if let value = try scanner.read(buffer, orientation: orientation, precise: precise) {
                            reading[region.id] = value
                            if gameplay, region.id == TheFinalsHUDTracker.center,
                               TheFinalsHUDTracker.centerKind(value.text) != nil {
                                lastCenterCue = timestamp
                                nextTime = timestamp + 1 / max(rate, 5)
                            }
                        }
                        ocrTime += seconds(began.duration(to: clock.now))
                        analyzed += 1
                    }
                    var preview: Data?
                    if let previewContext, lastPreview.map({ $0.duration(to: clock.now) >= .seconds(8) }) ?? true {
                        lastPreview = clock.now
                        preview = progressJPEG(buffer, context: previewContext)
                    }
                    return (timestamp, reading, preview)
                }
                guard let (timestamp, readings, preview) = frame else { break }
                guard timestamp >= 0 else { continue }
                if gameplay { tracker.observe(at: timestamp, readings: readings) }
                for (region, _) in regionRequests {
                    guard let reading = readings[region.id] else { continue }
                    if observations.count < maxObservations {
                        observations.append(OCRObservation(timestamp: timestamp, regionID: region.id, text: reading.text, confidence: reading.confidence))
                    } else if maxObservations > 0 {
                        truncated = true
                    }
                    for rule in profile.rules where rule.regionID == region.id
                        && reading.confidence >= rule.minimumConfidence && reading.text.localizedCaseInsensitiveContains(rule.contains) {
                        let key = region.id + ":" + rule.eventKind + ":" + rule.contains
                        if timestamp - (lastSeen[key] ?? -.infinity) > max(1, 2 / rate),
                           timestamp - (lastMatch[key] ?? -.infinity) > 2 {
                            events.append(GameplayEvent(kind: rule.eventKind, timestamp: timestamp, confidence: reading.confidence, evidence: reading.text))
                            lastMatch[key] = timestamp
                        }
                        lastSeen[key] = timestamp
                    }
                }
                if let progress, preview != nil || (lastProgress.map({ $0.duration(to: clock.now) >= .seconds(1) }) ?? true) {
                    let cues = tracker.cues.filter { $0.suitableForReel }
                    let markers = cues.count <= 100 ? cues : (0..<100).map { cues[$0 * (cues.count - 1) / 99] }
                    try await progress(GameplayScanUpdate(range: timeRange, time: timestamp,
                                                          markers: markers.map(ReelProgressMarker.init), jpeg: preview))
                    lastProgress = clock.now
                }
            }

            try Task.checkCancellation()
            guard reader.status == .completed else {
                throw PlatformError.media(reader.error?.localizedDescription ?? "Frame reader did not complete")
            }
            guard sampled > 0 else { throw PlatformError.media("No video frames were available in this time range.") }
            let elapsed = seconds(started.duration(to: clock.now))
            var warnings = ["Sequential reader decodes intervening frames. Hardware use has not been measured for this recording."]
            if gameplay { warnings.append("THE FINALS HUD cues are experimental. Player tags and objective cash changes require repeated HUD readings.") }
            else if !profile.calibrated { warnings.append("Profile is uncalibrated. No gameplay event rules are enabled.") }
            else { warnings.append("OCR rule matches are candidates for review.") }
            if truncated { warnings.append("OCR observations were truncated.") }
            let timeline = AnalysisTimeline(
                source: url.path, profileID: profile.id, calibrated: profile.calibrated, samplingRate: rate,
                duration: assetDuration, elapsedSeconds: elapsed, decodedFrames: decoded, sampledFrames: sampled,
                regionsAnalyzed: analyzed, ocrSeconds: ocrTime, events: events, observations: observations,
                warnings: warnings, realTimeRatio: elapsed / timeRange.duration
            )
            return GameplayScan(timeline: timeline, range: timeRange, cues: tracker.cues)
        }

        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func progressJPEG(_ buffer: CVPixelBuffer, context: CIContext) -> Data? {
        let source = CIImage(cvPixelBuffer: buffer)
        let ratio = min(1, 320 / source.extent.width)
        let preview = source.transformed(by: CGAffineTransform(scaleX: ratio, y: ratio))
        guard let image = context.createCGImage(preview, from: preview.extent.integral) else { return nil }
        let data = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
        return CGImageDestinationFinalize(writer) ? data as Data : nil
    }

    private static func orientation(for transform: CGAffineTransform) -> CGImagePropertyOrientation {
        if transform.b == 1 && transform.c == -1 { return .right }
        if transform.b == -1 && transform.c == 1 { return .left }
        if transform.a == -1 && transform.d == -1 { return .down }
        return .up
    }

    private static func seconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}

private final class OCRRegionReader {
    let region: HUDRegion
    let request: VNRecognizeTextRequest
    let scout: VNRecognizeTextRequest?
    let crop: Bool
    var isContextRegion: Bool {
        [TheFinalsHUDTracker.spectatedPlayer, TheFinalsHUDTracker.activePlayer, TheFinalsHUDTracker.scoreboard].contains(region.id)
    }

    init(region: HUDRegion, languages: [String], crop: Bool) {
        self.region = region
        self.crop = crop
        request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = languages
        if crop { request.minimumTextHeight = 0.11 }
        if crop {
            let fast = VNRecognizeTextRequest()
            fast.recognitionLevel = .fast
            fast.usesLanguageCorrection = false
            fast.recognitionLanguages = languages
            fast.minimumTextHeight = 0.11
            scout = fast
        } else {
            scout = nil
        }
    }

    func read(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, precise: Bool) throws -> HUDReading? {
        if crop, let image = lumaCrop(buffer) {
            let handler = VNImageRequestHandler(cgImage: image)
            request.regionOfInterest = CGRect(x: 0, y: 0, width: 1, height: 1)
            request.minimumTextHeight = isContextRegion ? 0.045 : 0.11
            if !precise, let scout {
                try handler.perform([scout])
                let text = (scout.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
                guard TheFinalsHUDTracker.needsPreciseRead(text, regionID: region.id) else { return nil }
            }
            try handler.perform([request])
        } else {
            request.minimumTextHeight = 0.03125
            request.regionOfInterest = CGRect(x: region.x, y: 1 - region.y - region.height, width: region.width, height: region.height)
            try VNImageRequestHandler(cvPixelBuffer: buffer, orientation: orientation).perform([request])
        }
        let results = request.results ?? []
        if crop, region.id == TheFinalsHUDTracker.scoreboard { return cashReading(results, buffer: buffer) }
        let lines = results.compactMap { observation -> HUDTextLine? in
            guard let line = observation.topCandidates(1).first else { return nil }
            return HUDTextLine(text: line.string, x: observation.boundingBox.minX,
                               y: 1 - observation.boundingBox.midY, confidence: Double(line.confidence))
        }
        guard !lines.isEmpty else { return nil }
        let text = lines.map(\.text).joined(separator: " ")
        let confidence = lines.reduce(0.0) { $0 + $1.confidence } / Double(lines.count)
        return HUDReading(text: text, confidence: confidence, lines: isContextRegion ? lines : [])
    }

    private func cashReading(_ observations: [VNRecognizedTextObservation], buffer: CVPixelBuffer) -> HUDReading? {
        let rows = observations.compactMap { observation -> (Int, CGPoint, Double)? in
            guard let best = observation.topCandidates(1).first, best.confidence >= 0.65,
                  let match = best.string.range(of: #"\$\s*(?:[0-9]{1,3}(?:[.,;][0-9]{3})+|[0-9]{1,7})(?![0-9.,;])"#,
                                                options: .regularExpression),
                  let value = Int(best.string[match].filter(\.isASCII).filter(\.isNumber)), value <= 2_000_000,
                  let box = try? best.boundingBox(for: match), (0.19...0.48).contains(box.boundingBox.minX) else {
                return nil
            }
            return (value, CGPoint(x: box.boundingBox.minX, y: 1 - box.boundingBox.midY), Double(best.confidence))
        }
        // The preview layouts mark the player's team with a cyan icon immediately left of its cash total.
        // The first dollar figure on that row is the balance. Later figures can be money still in play.
        guard rows.count >= 2 else { return nil }
        let team = rows.filter { hasCyanBadge(near: $0.1, in: buffer) }
        guard team.count == 1, let row = team.first else { return nil }
        return HUDReading(text: String(row.0), confidence: row.2)
    }

    private func hasCyanBadge(near amount: CGPoint, in buffer: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPlaneCount(buffer) == 2,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)?.assumingMemoryBound(to: UInt8.self) else { return false }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 1)
        let height = CVPixelBufferGetHeightOfPlane(buffer, 1)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        let x = region.x + (amount.x - 0.075) * region.width
        let y = region.y + amount.y * region.height
        let dx = max(1, Int(Double(width) * 0.003))
        let dy = max(1, Int(Double(height) * 0.003))
        let column = min(width - dx - 1, max(dx, Int(x * Double(width))))
        let line = min(height - dy - 1, max(dy, Int(y * Double(height))))
        var cyan = 0
        for row in [line - dy, line, line + dy] {
            for sample in [column - dx, column, column + dx] {
                let offset = row * stride + sample * 2
                if chroma[offset] > 142, chroma[offset + 1] < 107 { cyan += 1 }
            }
        }
        return cyan >= 5
    }

    private func lumaCrop(_ buffer: CVPixelBuffer) -> CGImage? {
        guard CVPixelBufferGetPlaneCount(buffer) >= 1,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let frameWidth = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let frameHeight = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let x = Int(region.x * Double(frameWidth))
        let y = Int(region.y * Double(frameHeight))
        let width = min(frameWidth - x, Int(ceil(region.width * Double(frameWidth))))
        let height = min(frameHeight - y, Int(ceil(region.height * Double(frameHeight))))
        guard width > 0, height > 0 else { return nil }
        var pixels = Data(count: width * height)
        pixels.withUnsafeMutableBytes { destination in
            guard let first = destination.baseAddress else { return }
            for row in 0..<height {
                memcpy(first.advanced(by: row * width), base.advanced(by: (y + row) * stride + x), width)
            }
        }
        guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }
}

extension FrameAnalyzer {
    /// Inspect retained objective cues only. Weak or inconsistent readings leave the report's clock empty.
    public static func roundClocks(source: URL, cues: [HUDCue], within range: ScanRange) async throws -> [UUID: Int] {
        guard !cues.isEmpty else { return [:] }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 2560, height: 1440)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.035, preferredTimescale: 60_000)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = false
        let region = TheFinalsHUDTracker.roundClockRegion

        func read(_ time: Double) async throws -> (time: Double, seconds: Int, explicitSeparator: Bool)? {
            try Task.checkCancellation()
            guard time >= range.start, time < range.end,
                  let frame = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 60_000)) else { return nil }
            let width = Double(frame.image.width), height = Double(frame.image.height)
            let bounds = CGRect(x: width * region.x, y: height * region.y,
                                width: width * region.width, height: height * region.height).integral
            guard let crop = frame.image.cropping(to: bounds),
                  let context = CGContext(data: nil, width: crop.width * 3, height: crop.height * 3, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.interpolationQuality = .high
            context.draw(crop, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
            guard let image = context.makeImage(),
                  (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return nil }
            let candidates = (request.results ?? []).compactMap { observation -> (seconds: Int, colon: Bool)? in
                guard let line = observation.topCandidates(1).first, line.confidence >= 0.65 else { return nil }
                if let seconds = TheFinalsHUDTracker.roundClockSeconds(line.string) { return (seconds, true) }
                // The red clock's two dots can merge in motion. A dotted reading still needs
                // a corroborating frame with a visible colon before it can reach the report.
                guard line.confidence >= 0.8, line.string.contains("."),
                      let seconds = TheFinalsHUDTracker.roundClockSeconds(line.string.replacingOccurrences(of: ".", with: ":"))
                else { return nil }
                return (seconds, false)
            }
            guard Set(candidates.map(\.seconds)).count == 1, let seconds = candidates.first?.seconds else { return nil }
            return (frame.actualTime.seconds, seconds, candidates.contains { $0.colon })
        }

        var clocks: [UUID: Int] = [:]
        for cue in cues.prefix(48) {
            // The banner's onset can coincide with a bright screen effect that obscures the clock.
            var anchor = try await read(cue.firstSeen)
            if anchor == nil { anchor = try await read(cue.firstSeen - 0.10) }
            guard let anchor else { continue }
            let before = try await read(cue.firstSeen - 0.76)
            let after = try await read(cue.firstSeen + 0.76)
            guard anchor.explicitSeparator || before?.explicitSeparator == true || after?.explicitSeparator == true else { continue }
            clocks[cue.id] = TheFinalsHUDTracker.confirmedRoundClock(
                before: before.map { ($0.time, $0.seconds) }, at: (anchor.time, anchor.seconds),
                after: after.map { ($0.time, $0.seconds) }
            )
        }
        try Task.checkCancellation()
        return clocks
    }
}
