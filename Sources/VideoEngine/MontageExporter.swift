import AVFoundation
import CoreText
import Foundation
import QuartzCore
import SharedModels

public struct MontageInput: Sendable {
    public let source: URL
    public let range: ScanRange
    public let caption: ReelCaption?
    public let activity: [ReelActivityCue]?

    public init(source: URL, range: ScanRange, caption: ReelCaption? = nil, activity: [ReelActivityCue]? = nil) {
        self.source = source
        self.range = range
        self.caption = caption
        self.activity = activity
    }
}

public enum MontageExporter {
    private struct Source {
        let asset: AVURLAsset
        let video: AVAssetTrack
        let videoRange: CMTimeRange
        let audio: AVAssetTrack?
        let audioRange: CMTimeRange?
        let size: CGSize
        let transform: CGAffineTransform
    }

    private struct Piece {
        let track: AVMutableCompositionTrack
        let start: CMTime
        let length: CMTime
        let fadeIn: CMTime
        let transform: CGAffineTransform
        let caption: ReelCaption?
        let activity: [ReelActivityCue]?
        let sourceStart: Double
        var end: CMTime { start + length }
    }

    public static func render(inputs: [MontageInput], options: DailyMontageRequest, destination: URL,
                              theme: ReelTheme = .init(), progress: (@Sendable (Double) async -> Void)? = nil) async throws -> ReelArtifact {
        try await render(inputs: inputs, transition: options.transition,
                         transitionSeconds: options.transition == .cut ? 0 : options.transitionSeconds,
                         title: options.title, destination: destination, theme: theme, frameRate: 30, progress: progress)
    }

    public static func renderHighlight(source: URL, segments: [ReelSegment], identity: ReelIdentity, destination: URL,
                                       theme: ReelTheme = .init(), progress: (@Sendable (Double) async -> Void)? = nil) async throws -> ReelArtifact {
        let inputs = segments.map {
            MontageInput(source: source, range: ScanRange(start: $0.start, end: $0.end), activity: $0.activity ?? [])
        }
        let track = try await AVURLAsset(url: source).loadTracks(withMediaType: .video).first
        let nominalRate = try await track?.load(.nominalFrameRate) ?? 0
        let frameRate: CMTimeScale = nominalRate >= 50 ? 60 : 30
        return try await render(inputs: inputs, transition: .cut, transitionSeconds: 0, title: nil, openingIdentity: identity,
                                destination: destination, theme: theme, frameRate: frameRate, progress: progress)
    }

    private static func render(inputs: [MontageInput], transition: MontageTransition, transitionSeconds: Double,
                               title: String?, openingIdentity: ReelIdentity? = nil, destination: URL,
                               theme: ReelTheme, frameRate: CMTimeScale, progress: (@Sendable (Double) async -> Void)?) async throws -> ReelArtifact {
        guard !inputs.isEmpty else { throw PlatformError.invalid("A daily reel requires at least one source clip.") }
        var sources: [URL: Source] = [:]
        for input in inputs where sources[input.source] == nil {
            try Task.checkCancellation()
            sources[input.source] = try await load(input.source)
        }
        let isHD = sources.values.contains { source in
            let bounds = CGRect(origin: .zero, size: source.size).applying(source.transform).standardized
            return bounds.width > 1280 || bounds.height > 720
        }
        let canvas = isHD ? CGSize(width: 1920, height: 1080) : CGSize(width: 1280, height: 720)
        let ranges = try inputs.map { input -> CMTimeRange in
            let proposed = CMTimeRange(start: time(input.range.start), end: time(input.range.end))
            guard let source = sources[input.source] else { throw PlatformError.media("A montage source is unavailable.") }
            let range = proposed.intersection(source.videoRange)
            guard range.isValid, !range.isEmpty else { throw PlatformError.media("A montage clip has no video frames.") }
            return range
        }

        let composition = AVMutableComposition()
        let videoTracks = try (0..<2).map { _ in try makeTrack(.video, in: composition) }
        let hasSourceAudio = sources.values.contains { $0.audio != nil }
        let audioTracks = hasSourceAudio ? try (0..<2).map { _ in try makeTrack(.audio, in: composition) } : []
        let audioParameters = audioTracks.map { AVMutableAudioMixInputParameters(track: $0) }
        var pieces: [Piece] = []
        var hasSelectedAudio = false
        for (index, input) in inputs.enumerated() {
            try Task.checkCancellation()
            let lane = index % 2
            let range = ranges[index]
            guard let source = sources[input.source] else { throw PlatformError.media("A montage source is unavailable.") }
            let fadeIn = overlap(before: index, ranges: ranges, seconds: transitionSeconds)
            let fadeOut = overlap(before: index + 1, ranges: ranges, seconds: transitionSeconds)
            let start = (pieces.last?.end ?? .zero) - fadeIn
            let video = videoTracks[lane]
            try video.insertTimeRange(range, of: source.video, at: start)
            if let audio = source.audio, let audioRange = source.audioRange {
                let available = range.intersection(audioRange)
                if available.isValid, !available.isEmpty {
                    try audioTracks[lane].insertTimeRange(available, of: audio, at: start + (available.start - range.start))
                    configureAudio(audioParameters[lane], start: start, length: range.duration, fadeIn: fadeIn, fadeOut: fadeOut)
                    hasSelectedAudio = true
                }
            }
            pieces.append(Piece(track: video, start: start, length: range.duration, fadeIn: fadeIn,
                                transform: fit(source, to: canvas), caption: input.caption, activity: input.activity,
                                sourceStart: range.start.seconds))
        }

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = canvas
        videoComposition.frameDuration = CMTime(value: 1, timescale: frameRate)
        videoComposition.instructions = instructions(for: pieces, width: canvas.width, transition: transition)
        let duration = pieces.last?.end.seconds ?? 0
        let boundaries = pieces.dropFirst().map { CMTimeRange(start: $0.start, duration: $0.fadeIn) }
        let glyph = ReelGraphics.cornerGlyph(theme)
        if openingIdentity != nil || glyph != nil || title != nil ||
            pieces.contains(where: { $0.caption != nil || $0.activity?.isEmpty == false }) ||
            (!boundaries.isEmpty && (transition == .slide || transition == .stinger)) {
            videoComposition.animationTool = overlay(title: title, openingIdentity: openingIdentity, pieces: pieces,
                                                     boundaries: boundaries, transition: transition,
                                                     theme: theme, glyph: glyph, size: canvas, duration: duration)
        }

        let preset = isHD ? AVAssetExportPreset1920x1080 : AVAssetExportPreset1280x720
        guard let session = AVAssetExportSession(asset: composition, presetName: preset),
              session.supportedFileTypes.contains(.mp4) else {
            throw PlatformError.media("Cannot configure the daily H.264 MP4 exporter.")
        }
        session.videoComposition = videoComposition
        if hasSelectedAudio {
            let mix = AVMutableAudioMix()
            mix.inputParameters = audioParameters
            session.audioMix = mix
        }
        return try await ReelExporter.finish(session, destination: destination, duration: duration,
                                             clipCount: pieces.count, hasAudio: hasSelectedAudio, progress: progress)
    }

    private static func load(_ url: URL) async throws -> Source {
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw PlatformError.media("A montage source has no readable video track.")
        }
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        return try await Source(asset: asset, video: video, videoRange: video.load(.timeRange), audio: audio,
                                audioRange: audio?.load(.timeRange), size: video.load(.naturalSize),
                                transform: video.load(.preferredTransform))
    }

    private static func makeTrack(_ type: AVMediaType, in composition: AVMutableComposition) throws -> AVMutableCompositionTrack {
        guard let track = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw PlatformError.media("Cannot create a montage track.")
        }
        return track
    }

    private static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 60_000) }

    private static func overlap(before index: Int, ranges: [CMTimeRange], seconds: Double) -> CMTime {
        guard seconds > 0, index > 0, index < ranges.count else { return .zero }
        return time(min(seconds, ranges[index - 1].duration.seconds / 3, ranges[index].duration.seconds / 3))
    }

    private static func fit(_ source: Source, to canvas: CGSize) -> CGAffineTransform {
        let bounds = CGRect(origin: .zero, size: source.size).applying(source.transform).standardized
        // Keep native-sized clips in the compositor as well, so they use the same
        // rendering path as resized clips and frames with two source tracks.
        let scale = min((canvas.width - 2) / bounds.width, (canvas.height - 2) / bounds.height)
        return source.transform
            .concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(
                translationX: (canvas.width - bounds.width * scale) / 2,
                y: (canvas.height - bounds.height * scale) / 2
            ))
    }

    private static func configureAudio(_ parameters: AVMutableAudioMixInputParameters, start: CMTime,
                                       length: CMTime, fadeIn: CMTime, fadeOut: CMTime) {
        if fadeIn > .zero {
            parameters.setVolumeRamp(fromStartVolume: 0, toEndVolume: 1, timeRange: CMTimeRange(start: start, duration: fadeIn))
        } else {
            parameters.setVolume(1, at: start)
        }
        if fadeOut > .zero {
            parameters.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0,
                                     timeRange: CMTimeRange(start: start + length - fadeOut, duration: fadeOut))
        }
    }

    private static func instructions(for pieces: [Piece], width: CGFloat,
                                     transition: MontageTransition) -> [AVMutableVideoCompositionInstruction] {
        var result: [AVMutableVideoCompositionInstruction] = []
        for (index, piece) in pieces.enumerated() {
            let passStart = piece.start + piece.fadeIn
            let passEnd = index + 1 < pieces.count ? pieces[index + 1].start : piece.end
            if passEnd > passStart {
                let range = CMTimeRange(start: passStart, end: passEnd)
                result.append(passthrough(piece, range))
            }
            guard index + 1 < pieces.count, pieces[index + 1].fadeIn > .zero else { continue }
            let next = pieces[index + 1]
            let range = CMTimeRange(start: next.start, duration: next.fadeIn)
            let outgoing = AVMutableVideoCompositionLayerInstruction(assetTrack: piece.track)
            let incoming = AVMutableVideoCompositionLayerInstruction(assetTrack: next.track)
            if transition == .slide {
                var left = piece.transform
                left.tx -= width
                var right = next.transform
                right.tx += width
                outgoing.setTransformRamp(fromStart: piece.transform, toEnd: left, timeRange: range)
                incoming.setTransformRamp(fromStart: right, toEnd: next.transform, timeRange: range)
            } else {
                outgoing.setTransform(piece.transform, at: range.start)
                incoming.setTransform(next.transform, at: range.start)
                outgoing.setOpacityRamp(fromStartOpacity: 1, toEndOpacity: 0, timeRange: range)
            }
            result.append(instruction(range, layers: [outgoing, incoming]))
        }
        return result
    }

    private static func passthrough(_ piece: Piece, _ range: CMTimeRange) -> AVMutableVideoCompositionInstruction {
        let pass = AVMutableVideoCompositionLayerInstruction(assetTrack: piece.track)
        pass.setTransformRamp(fromStart: piece.transform, toEnd: piece.transform, timeRange: range)
        pass.setOpacityRamp(fromStartOpacity: 1, toEndOpacity: 1, timeRange: range)
        return instruction(range, layers: [pass])
    }

    private static func instruction(_ range: CMTimeRange,
                                    layers: [AVVideoCompositionLayerInstruction]) -> AVMutableVideoCompositionInstruction {
        let value = AVMutableVideoCompositionInstruction()
        value.timeRange = range
        value.layerInstructions = layers
        value.backgroundColor = CGColor(gray: 0.03, alpha: 1)
        return value
    }

    private static func overlay(title: String?, openingIdentity: ReelIdentity?, pieces: [Piece],
                                boundaries: [CMTimeRange], transition: MontageTransition,
                                theme: ReelTheme, glyph: CGImage?, size: CGSize,
                                duration: Double) -> AVVideoCompositionCoreAnimationTool {
        let (parent, video) = ReelGraphics.animationLayers(canvas: size)
        if transition == .slide {
            for slide in boundaries { addSlideAccent(to: parent, canvas: size, range: slide) }
        } else if transition == .stinger {
            ReelGraphics.addStingers(to: parent, canvas: size, ranges: boundaries, theme: theme)
        } else if openingIdentity != nil {
            ReelGraphics.addPlayCuts(to: parent, canvas: size, times: boundaries.map { $0.start.seconds })
        }
        var openedWithPlay = false
        for (index, piece) in pieces.enumerated() {
            let first = (piece.start + piece.fadeIn).seconds
            let last = index < boundaries.count ? boundaries[index].start.seconds : piece.end.seconds
            if let activity = piece.activity {
                let edited = activity.filter { $0.time >= piece.sourceStart }.map {
                    ReelActivityCue(time: max(first, piece.start.seconds + $0.time - piece.sourceStart), kind: $0.kind)
                }
                ReelGraphics.addActivityCounter(edited, to: parent, canvas: size, until: last)
                continue
            }
            guard let caption = piece.caption else { continue }
            let span = last - first
            let firstAction = caption.play?.firstAction ?? caption.timestamp
            let lead = piece.start.seconds + firstAction - piece.sourceStart - first
            let eliminations = caption.play?.eliminations ?? 0
            guard caption.kind != .teamWipe || eliminations > 0 else { continue }
            let major = eliminations >= 2 || caption.kind.isObjective || caption.kind == .teamWipe
            let fullFrame = major && lead >= 1.3 && span >= 2.2
            let hold = fullFrame ? min(lead - 0.1, 2.15, span * 0.6)
                : min(lead >= 0.6 ? lead - 0.08 : 0.76, 1.4, span * 0.72)
            guard hold >= 0.4 else { continue }
            ReelGraphics.addLegacyPlayIntro(caption, to: parent, canvas: size, begin: first, duration: hold,
                                           fullFrame: fullFrame, title: index == 0 ? title : nil, theme: theme)
            if index == 0 { openedWithPlay = true }
        }
        let openingLength = min(duration, boundaries.first?.start.seconds ?? duration)
        if !openedWithPlay, let title { addTitle(title, to: parent, size: size, duration: openingLength) }
        if let openingIdentity, let first = pieces.first {
            let firstCue = first.activity?.map(\.time).min() ?? (first.sourceStart + openingLength)
            let lead = firstCue - first.sourceStart
            let hold = min(openingLength, lead >= 0.9 ? min(lead, 2.1) : 1.15)
            ReelGraphics.addReelOpener(openingIdentity, to: parent, canvas: size, duration: hold, theme: theme)
        }
        if let glyph { ReelGraphics.addCornerMark(glyph, to: parent, canvas: size) }
        return AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: video, in: parent)
    }

    private static var accentColor: CGColor { CGColor(red: 0.95, green: 0.12, blue: 0.31, alpha: 1) }

    private static func addTitle(_ title: String, to parent: CALayer, size: CGSize, duration: Double) {
        let scale = size.width / 1920
        let panel = CALayer()
        panel.frame = CGRect(x: 84 * scale, y: 114 * scale, width: 1360 * scale, height: 124 * scale)
        panel.backgroundColor = CGColor(gray: 0.055, alpha: 0.88)
        panel.opacity = 0
        parent.addSublayer(panel)

        let accent = CALayer()
        accent.frame = CGRect(x: 0, y: 0, width: 9 * scale, height: panel.bounds.height)
        accent.backgroundColor = accentColor
        panel.addSublayer(accent)

        let text = CALayer()
        let maxWidth = panel.bounds.width - 92 * scale
        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 60 * scale, nil)
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        let base = NSAttributedString(string: title, attributes: [fontKey: font])
        let textWidth = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(base), nil, nil, nil)
        let pointSize = CTFontGetSize(font) * min(1, maxWidth / max(textWidth, 1))
        text.frame = CGRect(x: 46 * scale, y: 0, width: maxWidth, height: panel.bounds.height)
        text.contents = titleImage(title, font: CTFontCreateCopyWithAttributes(font, pointSize, nil, nil), size: text.frame.size)
        text.contentsGravity = .resize
        panel.addSublayer(text)

        let displayTime = min(3, duration)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.12, 0.8, 1]
        fade.beginTime = AVCoreAnimationBeginTimeAtZero
        fade.duration = displayTime
        fade.isRemovedOnCompletion = false
        panel.add(fade, forKey: "titleVisibility")

        let rise = CABasicAnimation(keyPath: "transform.translation.y")
        rise.fromValue = -22 * scale
        rise.toValue = 0
        rise.beginTime = AVCoreAnimationBeginTimeAtZero
        rise.duration = displayTime * 0.15
        rise.timingFunction = CAMediaTimingFunction(name: .easeOut)
        panel.add(rise, forKey: "titleRise")
    }

    static func titleImage(_ title: String, font: CTFont, size: CGSize, centered: Bool = false) -> CGImage? {
        guard let context = CGContext(data: nil, width: Int(ceil(size.width)), height: Int(ceil(size.height)),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let label = NSAttributedString(string: title, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ])
        let line = CTLineCreateWithAttributedString(label)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        context.textPosition = CGPoint(x: centered ? (size.width - width) / 2 : 2,
                                       y: (size.height - ascent - descent) / 2 + descent)
        CTLineDraw(line, context)
        return context.makeImage()
    }

    private static func addSlideAccent(to parent: CALayer, canvas: CGSize, range: CMTimeRange) {
        let scale = canvas.width / 1920
        let stripe = CALayer()
        stripe.bounds = CGRect(x: 0, y: 0, width: 34 * scale, height: canvas.height)
        stripe.position = CGPoint(x: canvas.width + stripe.bounds.width, y: canvas.height / 2)
        parent.addSublayer(stripe)

        let edge = CALayer()
        edge.frame = CGRect(x: 0, y: 0, width: 19 * scale, height: canvas.height)
        edge.backgroundColor = accentColor
        stripe.addSublayer(edge)
        let glint = CALayer()
        glint.frame = CGRect(x: edge.frame.maxX, y: 0, width: 4 * scale, height: canvas.height)
        glint.backgroundColor = CGColor(gray: 1, alpha: 0.78)
        stripe.addSublayer(glint)

        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = canvas.width
        sweep.toValue = 0
        sweep.beginTime = AVCoreAnimationBeginTimeAtZero + range.start.seconds
        sweep.duration = range.duration.seconds
        sweep.timingFunction = CAMediaTimingFunction(name: .linear)
        stripe.add(sweep, forKey: "slideAccent")
    }
}
