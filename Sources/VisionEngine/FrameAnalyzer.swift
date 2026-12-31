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

public struct FrameReadFailure: LocalizedError, Sendable {
    public let cause: (any Error)?
    public let filename: String
    public let lastDecodedTime: Double

    public var errorDescription: String? {
        let time = lastDecodedTime.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).precision(.fractionLength(2)))
        return "\(filename) near \(time)s. \(cause?.localizedDescription ?? "Frame reader did not complete.")"
    }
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
            guard reader.startReading() else {
                throw FrameReadFailure(cause: reader.error, filename: url.lastPathComponent, lastDecodedTime: timeRange.start)
            }
            defer { reader.cancelReading() }

            var nextTime = timeRange.start
            var lastDecodedTime = timeRange.start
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
            var lastElimination = -Double.infinity
            var lastSpectatorHUD = -Double.infinity
            var truncated = false
            var lastProgress: ContinuousClock.Instant?
            var lastPreview: ContinuousClock.Instant?
            let previewContext = progress == nil ? nil : CIContext(options: [.cacheIntermediates: false])
            let colorContext = gameplay ? CIContext(options: [.cacheIntermediates: false]) : nil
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
                    if timestamp.isFinite { lastDecodedTime = timestamp }
                    guard timestamp.isFinite, timestamp + 0.00001 >= nextTime else { return (-1, [:], nil) }
                    sampled += 1
                    let followBanner = gameplay && timestamp - lastCenterCue <= 1.4
                    let reviewFirstPerson = gameplay && timestamp - lastSpectatorHUD > 1.4
                    nextTime = timestamp + 1 / (reviewFirstPerson && timestamp - lastElimination <= 1.35
                        ? max(rate, 8) : followBanner ? max(rate, 5) : rate)
                    guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return (timestamp, [:], nil) }
                    var reading: [String: HUDReading] = [:]
                    let periodicAudit = sampled == 1 || sampled.isMultiple(of: 3)
                    for (region, scanner) in regionRequests {
                        if gameplay {
                            if region.id == TheFinalsHUDTracker.spectatedPlayer,
                               !TheFinalsHUDTracker.isSpectatorFooter(reading[TheFinalsHUDTracker.spectator]) { continue }
                            if region.id == TheFinalsHUDTracker.activePlayer, sampled.isMultiple(of: 2),
                               timestamp - lastElimination > 0.7 { continue }
                            if region.id == TheFinalsHUDTracker.scoreboard, sampled.isMultiple(of: 2), !followBanner {
                                let banner = reading[TheFinalsHUDTracker.center].flatMap { TheFinalsHUDTracker.centerKind($0.text) }
                                if banner?.isObjective != true { continue }
                            }
                        }
                        let began = clock.now
                        let specialized = gameplay && scanner.isContextRegion
                        let precise = specialized || periodicAudit || timestamp - lastCenterCue <= 1.25
                        var value = try scanner.read(buffer, orientation: orientation, precise: precise)
                        if reviewFirstPerson, region.id == TheFinalsHUDTracker.center, let colorContext {
                            let kind = value.flatMap { TheFinalsHUDTracker.centerKind($0.text) }
                            if (kind == nil || kind == .elimination), timestamp - lastElimination <= 1.35 ||
                                value?.text.localizedCaseInsensitiveContains("eliminat") == true {
                                value = try scanner.readVisibleElimination(buffer, context: colorContext) ?? value
                            }
                        }
                        if let value {
                            reading[region.id] = value
                            if gameplay, region.id == TheFinalsHUDTracker.spectator, TheFinalsHUDTracker.isSpectatorFooter(value) {
                                lastSpectatorHUD = timestamp
                            }
                            if gameplay, region.id == TheFinalsHUDTracker.center,
                               let kind = TheFinalsHUDTracker.centerKind(value.text) {
                                lastCenterCue = timestamp
                                if kind == .elimination { lastElimination = timestamp }
                                nextTime = timestamp + 1 / max(rate, reviewFirstPerson && kind == .elimination ? 8 : 5)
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
                throw FrameReadFailure(cause: reader.error, filename: url.lastPathComponent, lastDecodedTime: lastDecodedTime)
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
        let lines = Self.lines(results)
        guard !lines.isEmpty else { return nil }
        let text = lines.map(\.text).joined(separator: " ")
        let confidence = lines.reduce(0.0) { $0 + $1.confidence } / Double(lines.count)
        return HUDReading(text: text, confidence: confidence,
                          lines: isContextRegion || region.id == TheFinalsHUDTracker.center ? lines : [])
    }

    func readVisibleElimination(_ buffer: CVPixelBuffer, context: CIContext) throws -> HUDReading? {
        let image = CIImage(cvPixelBuffer: buffer)
        let bounds = image.extent
        let crop = CGRect(x: bounds.minX + bounds.width * region.x,
                          y: bounds.maxY - bounds.height * (region.y + region.height),
                          width: bounds.width * region.width, height: bounds.height * region.height).integral
        guard let color = context.createCGImage(image, from: crop) else { return nil }
        request.regionOfInterest = CGRect(x: 0, y: 0, width: 1, height: 1)
        request.minimumTextHeight = 0.08
        try VNImageRequestHandler(cgImage: color).perform([request])
        let lines = Self.lines(request.results ?? [])
        // The center banner photographed in both samples places the headline on the upper row.
        guard let headline = lines.first(where: {
            $0.confidence >= 0.75 && (0.18...0.55).contains($0.y) &&
                TheFinalsHUDTracker.centerKind($0.text) == .elimination
        }) else { return nil }
        return HUDReading(text: headline.text, confidence: headline.confidence, lines: lines)
    }

    private static func lines(_ observations: [VNRecognizedTextObservation]) -> [HUDTextLine] {
        observations.compactMap { observation in
            guard let line = observation.topCandidates(1).first else { return nil }
            return HUDTextLine(text: line.string, x: observation.boundingBox.minX,
                               y: 1 - observation.boundingBox.midY, confidence: Double(line.confidence))
        }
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
    /// Bounded review of the cyan team's projected payout bar on the sampled Cashout layout.
    public static func cashoutSequences(source: URL, payouts: [HUDCue], within range: ScanRange) async throws -> [UUID: CashoutSequence] {
        guard !payouts.isEmpty, let scoreboard = TheFinalsHUDTracker.profile.regions.first(where: {
            $0.id == TheFinalsHUDTracker.scoreboard
        }) else { return [:] }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1920, height: 1080)
        generator.requestedTimeToleranceBefore = CMTime(value: 40, timescale: 1_000)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = true
        var result: [UUID: CashoutSequence] = [:]
        for payout in payouts.prefix(6) {
            var samples: [(time: Double, state: CashoutProjection)] = []
            let start = max(range.start, payout.firstSeen - 37)
            for time in stride(from: start, to: payout.firstSeen, by: 0.25) {
                try Task.checkCancellation()
                if let frame = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)),
                   let state = projectedCashout(in: frame.image, region: scoreboard) {
                    samples.append((frame.actualTime.seconds, state))
                }
            }
            guard var sequence = TheFinalsHUDTracker.resolvedCashout(payout: payout.firstSeen, samples: samples) else { continue }
            let subtitle = TheFinalsHUDTracker.cashoutCommentaryRegion
            var confirmedCalls: [Double] = []
            let reviewEnd = min(sequence.contest.start, sequence.projectionStart + 7)
            for time in stride(from: sequence.projectionStart + 0.5, to: reviewEnd, by: 0.5) {
                try Task.checkCancellation()
                guard let frame = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)),
                      let image = bannerCrop(frame.image, region: subtitle),
                      (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { continue }
                let text = (request.results ?? []).compactMap { $0.topCandidates(1).first }
                    .filter { $0.confidence >= 0.6 }.map(\.string).joined(separator: " ").uppercased()
                let lines = text.split { !$0.isLetter }.joined(separator: " ")
                if ["STEAL A CASHOUT", "STEALS A CASHOUT", "STOLE A CASHOUT"].contains(where: lines.contains),
                   !["TRYING", "ABOUT TO", "ATTEMPT"].contains(where: lines.contains) {
                    confirmedCalls.append(frame.actualTime.seconds)
                    if confirmedCalls.count == 2 {
                        sequence.teamStealCall = confirmedCalls.first
                        break
                    }
                }
            }
            result[payout.id] = sequence
        }
        return result
    }

    private static func projectedCashout(in image: CGImage, region: HUDRegion) -> CashoutProjection? {
        // Coordinates are in the measured scoreboard crop, scaled to the sample's 1080p pixel grid.
        let width = 318, height = 260, stride = width * 4
        let bounds = CGRect(x: Double(image.width) * region.x, y: Double(image.height) * region.y,
                            width: Double(image.width) * region.width, height: Double(image.height) * region.height).integral
        guard let crop = image.cropping(to: bounds),
              let pixels = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: stride,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = pixels.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        pixels.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        enum Paint: Equatable { case cyan, yellow, orange, other }
        func paint(at offset: Int) -> Paint {
            let red = Int(data[offset]), green = Int(data[offset + 1]), blue = Int(data[offset + 2])
            if blue >= 135, green >= 94, min(green, blue) - red >= 33, blue - green >= 3 { return .cyan }
            guard red >= 150, green >= 48, red - blue >= 70, green - blue > 15 else { return .other }
            if red - green <= 61, green >= 112 { return .yellow }
            return red - green >= 70 ? .orange : .other
        }
        var pending = 0
        var contested = 0
        var previous: (row: Int, column: Int, state: CashoutProjection)?
        for row in Swift.stride(from: 42, to: 170, by: 2) {
            let colors = (0..<width).map { paint(at: row * stride + $0 * 4) }
            for column in Swift.stride(from: 151, to: 235, by: 2) {
                let edge = colors[column..<(column + 4)].filter { $0 == .yellow || $0 == .orange }.count
                guard edge >= 3, colors[(column - 24)..<(column - 3)].filter({ $0 == .cyan }).count >= 15 else { continue }
                let bar = colors[column..<(column + 26)]
                let yellow = bar.filter { $0 == .yellow }.count
                let orange = bar.filter { $0 == .orange }.count
                guard yellow + orange >= 17, max(yellow, orange) >= 14 else { continue }
                let state: CashoutProjection = orange > yellow ? .contested : .pending
                if let previous, row - previous.row <= 4, abs(column - previous.column) <= 8, state == previous.state {
                    if state == .contested { contested += 1 } else { pending += 1 }
                }
                previous = (row, column, state)
                break
            }
        }
        guard pending + contested > 0 else { return nil }
        return contested >= pending ? .contested : .pending
    }

    /// Recheck weak, named action readings immediately before a confirmed cashout using the color center banner.
    public static func corroborateCashoutLeadIn(source: URL, cues: [HUDCue], within range: ScanRange) async throws -> [HUDCue] {
        let payouts = cues.filter { $0.kind == .cashoutComplete && $0.suitableForReel }
        let candidates = cues.indices.filter { index in
            let cue = cues[index]
            return cue.isWeakCashoutAction && payouts.contains { (0...8).contains($0.firstSeen - cue.firstSeen) }
        }
        guard !candidates.isEmpty, let region = TheFinalsHUDTracker.profile.regions.first(where: {
            $0.id == TheFinalsHUDTracker.center
        }) else { return cues }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 2560, height: 1440)
        generator.requestedTimeToleranceBefore = CMTime(value: 35, timescale: 1_000)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = false
        var revised = cues
        for index in candidates.prefix(8) {
            let cue = cues[index]
            var readings: [String: [(time: Double, evidence: String, confidence: Double)]] = [:]
            for frameIndex in -6...1 {
                try Task.checkCancellation()
                let time = cue.firstSeen + 0.16 * Double(frameIndex)
                guard time >= range.start, time < range.end,
                      let frame = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 60_000)),
                      let image = bannerCrop(frame.image, region: region),
                      (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { continue }
                let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first }.filter { $0.confidence >= 0.5 }
                let words = lines.map(\.string).joined(separator: " ").uppercased().split { !$0.isLetter && !$0.isNumber }
                let evidence: String
                let key: String
                if cue.kind == .elimination, let banner = words.firstIndex(of: "ELIMINATED") {
                    let target = Array(words.dropFirst(banner + 1).prefix(2))
                    guard target.first != "BY", let last = target.last, last.count >= 4, last.contains(where: \.isLetter) else { continue }
                    key = String(last)
                    evidence = "ELIMINATED " + target.joined(separator: " ")
                } else if cue.kind == .stealStopped,
                          words.joined().contains("STOPPEDASTEAL") || words.joined().contains("STEALSTOPPED") {
                    key = "STEAL STOPPED"
                    evidence = key
                } else {
                    continue
                }
                let actual = frame.actualTime.seconds
                guard let confidence = lines.map(\.confidence).max(), actual.isFinite,
                      readings[key, default: []].allSatisfy({ abs($0.time - actual) >= 0.08 }) else { continue }
                readings[key, default: []].append((actual, evidence, Double(confidence)))
            }
            // If a second target also has repeated readings, don't assign either to the original weak cue.
            let supported = readings.values.filter { $0.count >= 2 }
            guard supported.count == 1, let matches = supported.first, let first = matches.first, let last = matches.last else { continue }
            let time = min(first.time, cue.firstSeen)
            let duplicates = revised.contains {
                $0.id != cue.id && $0.kind == cue.kind && $0.suitableForReel && abs($0.firstSeen - time) <= 1.25
                    && $0.player?.lowercased() == cue.player?.lowercased()
            }
            guard !duplicates else { continue }
            var recovered = HUDCue(kind: cue.kind, timestamp: time, evidence: first.evidence,
                                   ocrConfidence: max(cue.ocrConfidence, first.confidence),
                                   perspective: cue.perspective, deathOverlay: cue.deathOverlay, player: cue.player,
                                   cashGain: cue.cashGain)
            recovered.id = cue.id
            recovered.lastSeen = max(cue.lastSeen, last.time)
            recovered.samples = matches.count
            recovered.cashGainObservedAt = cue.cashGainObservedAt
            recovered.roundSecondsRemaining = cue.roundSecondsRemaining
            revised[index] = recovered
        }
        return revised.sorted { $0.firstSeen < $1.firstSeen }
    }

    private static func bannerCrop(_ image: CGImage, region: HUDRegion) -> CGImage? {
        let width = Double(image.width), height = Double(image.height)
        let bounds = CGRect(x: width * region.x, y: height * region.y,
                            width: width * region.width, height: height * region.height).integral
        guard let crop = image.cropping(to: bounds),
              let context = CGContext(data: nil, width: crop.width * 2, height: crop.height * 2, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(crop, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        return context.makeImage()
    }

    /// Probe only the proposed coaching window using the existing Finals HUD regions.
    /// Unknown or spectator samples break the playable interval.
    public static func coachingWindow(source: URL, anchor: Double, kind: CoachingCandidate.Kind,
                                     bounds: ScanRange, player: String) async throws -> (range: ScanRange, frameTimes: [Double])? {
        let start = max(bounds.start, anchor - (kind == .death ? 9 : 7))
        let end = min(bounds.end - 0.05, anchor + (kind == .death ? -0.15 : 5))
        guard start.isFinite, end.isFinite, end - start >= 1.25 else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1920, height: 1080)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let regions = TheFinalsHUDTracker.profile.regions.filter {
            [TheFinalsHUDTracker.activePlayer, TheFinalsHUDTracker.spectator, TheFinalsHUDTracker.death].contains($0.id)
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        var samples: [(time: Double, perspective: HUDPerspective)] = []
        var times = Array(stride(from: start, through: end, by: 0.65))
        if let last = times.last, end - last > 0.25 { times.append(end) }
        for time in times {
            try Task.checkCancellation()
            guard let frame = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 60000)),
                  frame.actualTime.seconds.isFinite, abs(frame.actualTime.seconds - time) <= 0.12 else {
                samples.append((time, .unknown)); continue
            }
            var readings: [String: HUDReading] = [:]
            for region in regions {
                guard let crop = bannerCrop(frame.image, region: region) else { continue }
                try VNImageRequestHandler(cgImage: crop).perform([request])
                let lines = (request.results ?? []).compactMap { observation -> HUDTextLine? in
                    guard let text = observation.topCandidates(1).first else { return nil }
                    return .init(text: text.string, x: observation.boundingBox.minX, y: 1 - observation.boundingBox.midY,
                                 confidence: Double(text.confidence))
                }
                readings[region.id] = HUDReading(text: lines.map(\.text).joined(separator: " "), confidence: lines.first?.confidence ?? 0, lines: lines)
            }
            let perspective = TheFinalsHUDTracker.coachingPerspective(active: readings[TheFinalsHUDTracker.activePlayer],
                footer: readings[TheFinalsHUDTracker.spectator], death: readings[TheFinalsHUDTracker.death], player: player)
            samples.append((frame.actualTime.seconds, perspective))
        }
        guard let run = CoachingCandidate.firstPersonRun(samples, near: anchor, kind: kind),
              let first = run.first, let last = run.last else { return nil }
        return (ScanRange(start: first, end: last), [first, run[run.count / 2], last])
    }

    /// Experimental loadout labels from the 1080p first-person and spectator samples.
    public static func observedLoadouts(source: URL, within range: ScanRange, cues: [HUDCue],
                                        configuredPlayer: String) async throws -> [LoadoutSighting] {
        let combat = cues.filter { ($0.kind == .elimination || $0.kind == .assist) && $0.player != nil &&
            $0.perspective != .unknown && !$0.deathOverlay && $0.suitableForReel }
        let stride = max(1, (combat.count + 11) / 12)
        var samples = combat.enumerated().compactMap { index, cue -> (Double, String?, HUDPerspective)? in
            guard index % stride == 0, let player = cue.player else { return nil }
            return (cue.firstSeen, player, cue.perspective)
        }
        let recordingPlayer = WatchRoster.handle(configuredPlayer)
            ?? combat.first(where: { $0.perspective == .firstPerson })?.player.flatMap(WatchRoster.handle)
        if let recordingPlayer {
            let count = Int(min(12, max(1, range.duration / 7)))
            for index in 0..<count {
                let timestamp = range.start + range.duration * (Double(index) + 0.5) / Double(count)
                samples.append((timestamp, recordingPlayer, .firstPerson))
            }
        }
        return try await readLoadouts(source: source, within: range, samples: samples).loadouts
    }

    /// Check selected child footage against the named HUD inside its gameplay viewport.
    public static func cameraContext(source: URL, within range: ScanRange, player: String?, actionTimes: [Double],
                                     gameplayViewport: CGRect?, alternatePlayer: String? = nil)
        async throws -> (loadouts: [LoadoutSighting], player: String?) {
        let eligible = actionTimes.filter { $0 >= range.start + 0.15 && $0 < range.end - 0.53 }.sorted()
        let anchors = eligible.isEmpty ? [] : [eligible[0], eligible[eligible.count / 2], eligible[eligible.count - 1]]
        let leadIn = eligible.first.map { [$0 - 1] } ?? []
        let timestamps = Set(anchors + leadIn + [range.start + range.duration * 0.25, range.start + range.duration * 0.75])
        let samples = timestamps.flatMap { time in [(time, player, HUDPerspective.firstPerson), (time, player, .spectator)] }
        return try await readLoadouts(source: source, within: range, samples: samples,
                                      gameplayViewport: gameplayViewport, alternatePlayer: alternatePlayer)
    }

    private static func readLoadouts(source: URL, within range: ScanRange, samples: [(Double, String?, HUDPerspective)],
                                     gameplayViewport: CGRect? = nil, alternatePlayer: String? = nil)
        async throws -> (loadouts: [LoadoutSighting], player: String?) {
        let regions = TheFinalsHUDTracker.profile.regions
        guard range.duration >= 2,
              let active = regions.first(where: { $0.id == TheFinalsHUDTracker.activePlayer }),
              let footer = regions.first(where: { $0.id == TheFinalsHUDTracker.spectator }),
              let death = regions.first(where: { $0.id == TheFinalsHUDTracker.death }) else { return ([], nil) }
        let playerWeapon = HUDRegion(id: "equipped-weapon", x: 0.786, y: 0.801, width: 0.139, height: 0.043)
        // These first-person captures show the weapon label above the controller equipment row.
        let controllerWeapon = HUDRegion(id: "controller-equipped-weapon", x: 0.792, y: 0.697, width: 0.122, height: 0.049)
        let spectatorWeapon = HUDRegion(id: "spectated-weapon", x: 0.792, y: 0.722, width: 0.136, height: 0.043)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1920, height: 1080)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.10, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]

        func reading(_ source: CGImage, _ region: HUDRegion) throws -> HUDReading? {
            guard let image = bannerCrop(source, region: region) else { return nil }
            try VNImageRequestHandler(cgImage: image).perform([request])
            let lines = (request.results ?? []).compactMap { observation -> HUDTextLine? in
                guard let text = observation.topCandidates(1).first else { return nil }
                return .init(text: text.string, x: observation.boundingBox.minX, y: 1 - observation.boundingBox.midY,
                             confidence: Double(text.confidence))
            }
            return HUDReading(text: lines.map(\.text).joined(separator: " "), confidence: lines.first?.confidence ?? 0, lines: lines)
        }

        func gameplay(in image: CGImage) -> CGImage? {
            guard let viewport = gameplayViewport else { return image }
            let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            let rect = viewport.applying(CGAffineTransform(scaleX: bounds.width, y: bounds.height))
            return image.cropping(to: rect.integral.intersection(bounds))
        }

        var found: [LoadoutSighting] = []
        for (timestamp, player, perspective) in samples.sorted(by: { $0.0 < $1.0 }) {
            try Task.checkCancellation()
            guard timestamp - 0.15 >= range.start, timestamp + 0.53 < range.end else { continue }
            var observations: [(player: String, loadout: DetectedLoadout)] = []
            let equipment = perspective == .spectator ? spectatorWeapon : playerWeapon
            for time in [timestamp - 0.15, timestamp + 0.53] {
                guard let frame = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)),
                      let image = gameplay(in: frame.image), image.width >= 1280,
                      abs(Double(image.width) / Double(image.height) - 16 / 9) < 0.02,
                      let playerHUD = try reading(image, active), !playerHUD.lines.isEmpty,
                      let footerHUD = try reading(image, footer),
                      let deathHUD = try reading(image, death),
                      let equipped = try reading(image, equipment),
                      let name = player ?? TheFinalsHUDTracker.firstPersonPlayer(playerHUD).flatMap(WatchRoster.handle),
                      let loadout = TheFinalsHUDTracker.loadoutReading(active: playerHUD, footer: footerHUD,
                          death: deathHUD, equipment: equipped, player: name, perspective: perspective,
                          alternatePlayer: alternatePlayer) else { break }
                let controllerLoadout: DetectedLoadout?
                if loadout.weapon == nil, perspective == .firstPerson, let label = try reading(image, controllerWeapon) {
                    controllerLoadout = TheFinalsHUDTracker.loadoutReading(active: playerHUD, footer: footerHUD,
                        death: deathHUD, equipment: label, player: name, perspective: perspective, alternatePlayer: alternatePlayer)
                } else { controllerLoadout = nil }
                observations.append((name, controllerLoadout ?? loadout))
            }
            guard observations.count == 2, observations[0].player == observations[1].player,
                  observations[0].loadout.build == observations[1].loadout.build else { continue }
            let first = observations[0]
            let weapon = first.loadout.weapon == observations[1].loadout.weapon ? first.loadout.weapon : nil
            found.append(.init(time: timestamp, player: first.player, perspective: perspective,
                               loadout: .init(build: first.loadout.build, weapon: weapon)))
        }
        guard found.isEmpty, samples.first?.1 == nil else { return (found, nil) }
        // A qualification banner can hide the HUD less than a second into a shot.
        // Confirm the player before it appears, independently of the weapon label.
        var names: [String] = []
        for offset in [0.10, 0.24, 0.40, 0.56] {
            try Task.checkCancellation()
            let time = range.start + offset
            guard time < range.end,
                  let frame = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)),
                  let image = gameplay(in: frame.image),
                  let hud = try reading(image, active), let name = TheFinalsHUDTracker.firstPersonPlayer(hud),
                  TheFinalsHUDTracker.coachingPerspective(active: hud, footer: try reading(image, footer),
                      death: try reading(image, death), player: name) == .firstPerson,
                  let handle = WatchRoster.handle(name) else { continue }
            names.append(handle)
        }
        return (found, names.count >= 2 && Set(names).count == 1 ? names.first : nil)
    }

    /// A bounded probe independent of cue selection so saved analyses can acquire a mode on re-edit.
    public static func hasPointBreakHUD(source: URL, within range: ScanRange) async throws -> Bool {
        guard range.duration >= 4 else { return false }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1920, height: 1080)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 60_000)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
        let times = [0.08, 0.22, 0.38, 0.54, 0.70, 0.86].map { range.start + $0 * range.duration }
        var lastHit: Double?
        for time in times {
            try Task.checkCancellation()
            guard let result = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 60_000)),
                  abs(Double(result.image.width) / Double(result.image.height) - 16.0 / 9) < 0.07,
                  let crop = bannerCrop(result.image, region: TheFinalsHUDTracker.pointBreakRole) else { continue }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: crop).perform([request])
            let hit = request.results?.compactMap { $0.topCandidates(1).first }.contains { reading in
                TheFinalsHUDTracker.isPointBreakRole(reading.string, confidence: Double(reading.confidence))
            } == true
            guard hit else { continue }
            if let lastHit, result.actualTime.seconds - lastHit >= 2 { return true }
            lastHit = lastHit ?? result.actualTime.seconds
        }
        return false
    }

    /// Read just the existing scoreboard crop. A pending payout can sit next to a
    /// balance, so only the first amount on each team row is useful for alignment.
    public static func scoreboardSamples(source: URL, times: [Double], gameplayViewport: CGRect? = nil)
        async throws -> [(time: Double, balances: Set<Int>)] {
        guard let region = TheFinalsHUDTracker.profile.regions.first(where: { $0.id == TheFinalsHUDTracker.scoreboard })
        else { return [] }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 2560, height: 1440)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        var result: [(time: Double, balances: Set<Int>)] = []
        for time in times.prefix(12) {
            try Task.checkCancellation()
            guard time.isFinite, time >= 0,
                  let frame = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)) else { continue }
            var image = frame.image
            if let viewport = gameplayViewport {
                let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                let rect = viewport.applying(CGAffineTransform(scaleX: bounds.width, y: bounds.height))
                guard let gameplay = image.cropping(to: rect.integral.intersection(bounds)) else { continue }
                image = gameplay
            }
            guard let crop = bannerCrop(image, region: region) else { continue }
            try VNImageRequestHandler(cgImage: crop).perform([request])
            let values = (request.results ?? []).compactMap { observation -> Int? in
                guard let best = observation.topCandidates(1).first, best.confidence >= 0.65,
                      let match = best.string.range(of: #"\$\s*(?:[0-9]{1,3}(?:[.,;][0-9]{3})+|[0-9]{1,7})(?![0-9.,;])"#,
                                                    options: .regularExpression),
                      let value = Int(best.string[match].filter(\.isASCII).filter(\.isNumber)),
                      (1...2_000_000).contains(value) else { return nil }
                return value
            }
            if values.count >= 3 { result.append((frame.actualTime.seconds, Set(values))) }
        }
        return result
    }

    /// Read the clock beside selected action cues. Weak or inconsistent readings leave it empty.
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
