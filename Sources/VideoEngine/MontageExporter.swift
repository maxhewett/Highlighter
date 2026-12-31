import AVFoundation
import CoreText
import Foundation
import QuartzCore
import SharedModels

public struct CoachingPreviewCard: Sendable {
    public let engine: String
    public let player: String
    public let range: ScanRange
    public let assessment: CoachingSampleAssessment
    public let heading: String
    public let evidenceLabel: String
    public init(engine: String, player: String, range: ScanRange, assessment: CoachingSampleAssessment,
                heading: String = "CLIP REVIEW", evidenceLabel: String = "3 SOURCE STILLS") {
        self.engine = engine; self.player = player; self.range = range; self.assessment = assessment
        self.heading = heading; self.evidenceLabel = evidenceLabel
    }
}

public struct NarratedCoachingInput: Sendable {
    public let chapter: CoachingVideoChapter
    public let narration: URL
    public init(chapter: CoachingVideoChapter, narration: URL) { self.chapter = chapter; self.narration = narration }
}

public struct MontageInput: Sendable {
    public let source: URL
    public let range: ScanRange
    public let caption: ReelCaption?
    public let activity: [ReelActivityCue]?
    public let streak: ReelStreak?
    public let playerCard: MontagePlayerCard?
    public let alternateAngle: Bool
    public let sourceFramed: Bool
    public let sourceGraphicsVersion: Int?
    public let cameraCut: Bool
    public let arena: ReelArena?
    public let thumbnail: Data?
    public let comments: [MontageComment]?
    public let speakers: [SpeakingPerson]

    public init(source: URL, range: ScanRange, caption: ReelCaption? = nil, activity: [ReelActivityCue]? = nil,
                streak: ReelStreak? = nil, playerCard: MontagePlayerCard? = nil,
                alternateAngle: Bool = false, sourceFramed: Bool = false, cameraCut: Bool = false,
                arena: ReelArena? = nil, thumbnail: Data? = nil, sourceGraphicsVersion: Int? = nil,
                comments: [MontageComment]? = nil, speakers: [SpeakingPerson] = []) {
        self.source = source
        self.range = range
        self.caption = caption
        self.activity = activity
        self.streak = streak
        self.playerCard = playerCard
        self.alternateAngle = alternateAngle
        self.sourceFramed = sourceFramed
        self.sourceGraphicsVersion = sourceGraphicsVersion
        self.cameraCut = cameraCut
        self.arena = arena
        self.thumbnail = thumbnail
        self.comments = comments
        self.speakers = speakers
    }
}

public enum MontageExporter {
    public static let arenaGraphicsVersion = 16

    // The paired export protocol uses this number to recover the original gameplay aperture.
    private static let styledGraphicsVersions: [ReelFrameStyle: Int] = [.sideline: 17, .scorebar: 18, .contactSheet: 19, .replayDesk: 20]

    public static func graphicsVersion(for style: ReelFrameStyle?) -> Int {
        style.flatMap { styledGraphicsVersions[$0] } ?? arenaGraphicsVersion
    }

    public static func childExportIsFramed(_ media: ChildMontageMedia, source: URL, within range: ScanRange) async throws -> Bool {
        if let presentation = media.presentation { return presentation == .framed }
        // Version 14 could omit the layout even though it supported both presentations.
        guard media.graphicsVersion == 14 else { return false }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 540)
        generator.requestedTimeToleranceBefore = time(0.1)
        generator.requestedTimeToleranceAfter = time(0.1)
        var matches = 0
        for fraction in [0.25, 0.5, 0.75] {
            try Task.checkCancellation()
            let frame = try? await generator.image(at: time(range.start + fraction * range.duration))
            if let frame, hasLegacyFrameBadge(frame.image) { matches += 1 }
            if matches == 2 { return true }
        }
        return false
    }

    public static func normalizedGameplayViewport(graphicsVersion: Int?) -> CGRect {
        sourceGameplay(in: CGRect(x: 0, y: 0, width: 1, height: 1), version: graphicsVersion ?? 0)
    }

    private static func hasLegacyFrameBadge(_ image: CGImage) -> Bool {
        guard abs(Double(image.width) / Double(image.height) - 16.0 / 9.0) < 0.02 else { return false }

        // Sample the fixed red badge fill and the dark footer immediately outside it.
        // Coordinates come from the version 14 renderer on a 960 × 540 canvas.
        func rgb(x: CGFloat, y: CGFloat) -> [UInt8]? {
            let width = CGFloat(image.width) / 960, height = CGFloat(image.height) / 540
            let rect = CGRect(x: (x - 2) * width, y: (y - 2) * height, width: 4 * width, height: 4 * height).integral
            guard let patch = image.cropping(to: rect) else { return nil }
            var color = [UInt8](repeating: 0, count: 4)
            return color.withUnsafeMutableBytes { data in
                guard let context = CGContext(data: data.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                    bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                context.draw(patch, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                return true
            } ? color : nil
        }

        let points: [(CGFloat, CGFloat)] = [(17, 492), (19, 504), (21, 518), (62, 487), (66, 507)]
        let fill = points.compactMap { rgb(x: $0.0, y: $0.1) }
        guard fill.count == points.count, let first = fill.first, let footer = rgb(x: 78, y: 486),
              fill.allSatisfy({ (140...225).contains($0[0]) && $0[1] < 78 && $0[2] < 96 &&
                  zip($0.prefix(3), first.prefix(3)).allSatisfy { abs(Int($0) - Int($1)) <= 16 } }) else { return false }
        return Int(first[0]) - Int(footer[0]) >= 75 && footer[1] < 80 && footer[2] < 90
    }

    private struct Source {
        let asset: AVURLAsset
        let video: AVAssetTrack
        let videoRange: CMTimeRange
        let audio: AVAssetTrack?
        let audioRange: CMTimeRange?
        let size: CGSize
        let transform: CGAffineTransform
    }

    private struct Slice {
        let source: CMTimeRange
        let accelerated: Bool

        func edited(_ duration: CMTime) -> CMTime {
            // Preserve an exact half tick so source splits and adjacent insertions share one boundary.
            accelerated ? CMTime(value: duration.value, timescale: duration.timescale * 2) : duration
        }

        var duration: CMTime { edited(source.duration) }
    }

    private struct OpeningShot {
        let still: CGImage
        let arena: ReelArena?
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
        let streak: ReelStreak?
        let playerCard: MontagePlayerCard?
        let alternateAngle: Bool
        let cameraCut: Bool
        let arena: ReelArena?
        let thumbnail: Data?
        let comments: [MontageComment]?
        let speakers: [SpeakingPerson]
        var end: CMTime { start + length }

        func editTime(_ source: Double) -> Double {
            start.seconds + (streak?.elapsed(at: source, from: sourceStart) ?? (source - sourceStart))
        }
    }

    public static func render(inputs: [MontageInput], options: DailyMontageRequest, destination: URL,
                              theme: ReelTheme = .init(), presentation: ReelPresentation = .framed, frameStyle: ReelFrameStyle? = nil,
                              progress: (@Sendable (Double) async -> Void)? = nil) async throws -> ReelArtifact {
        try await render(inputs: inputs, transition: options.transition,
                         transitionSeconds: options.transition == .cut ? 0 : options.transitionSeconds,
                         title: options.title, openingDate: openingPeriod(options),
                         destination: destination, theme: theme, presentation: presentation, frameStyle: frameStyle,
                         frameRate: 30, progress: progress)
    }

    public static func renderHighlight(source: URL, segments: [ReelSegment], identity: ReelIdentity, destination: URL,
                                       theme: ReelTheme = .init(), presentation: ReelPresentation = .framed, frameStyle: ReelFrameStyle? = nil,
                                       thumbnail: Data? = nil,
                                       playerCards: [MontagePlayerCard?]? = nil, speakers: [SpeakingPerson] = [],
                                       progress: (@Sendable (Double) async -> Void)? = nil) async throws -> ReelArtifact {
        let inputs = segments.enumerated().map { index, segment in
            let projected = playerCards.flatMap { $0.indices.contains(index) ? $0[index] : nil }
            let player = presentation == .framed ? projected ?? MontagePlayerCard(caption: segment.caption) : nil
            return MontageInput(source: source, range: ScanRange(start: segment.start, end: segment.end),
                                caption: segment.caption, activity: segment.activity ?? [], streak: segment.streak,
                                playerCard: player, arena: segment.arena, thumbnail: thumbnail, speakers: speakers)
        }
        let track = try await AVURLAsset(url: source).loadTracks(withMediaType: .video).first
        let nominalRate = try await track?.load(.nominalFrameRate) ?? 0
        let frameRate: CMTimeScale = nominalRate >= 50 ? 60 : 30
        return try await render(inputs: inputs, transition: .cut, transitionSeconds: 0, title: nil, openingIdentity: identity,
                                destination: destination, theme: theme, presentation: presentation, frameStyle: frameStyle,
                                frameRate: frameRate, progress: progress)
    }

    /// Identical Replay Desk treatment for each model, with the original gameplay and audio at source speed.
    public static func renderCoachingPreview(source: URL, card: CoachingPreviewCard, destination: URL,
                                            theme: ReelTheme) async throws -> ReelArtifact {
        try await render(inputs: [MontageInput(source: source, range: card.range)], transition: .cut,
            transitionSeconds: 0, title: nil, destination: destination, theme: theme,
            presentation: .framed, frameStyle: .replayDesk, frameRate: 60, coaching: card, progress: nil)
    }

    /// Original action, then a held decision frame when the local narration needs more time.
    public static func renderNarratedCoaching(source url: URL, player: String, engine: String, evidenceLabel: String,
                                               chapters: [NarratedCoachingInput], destination: URL, theme: ReelTheme,
                                               progress: (@Sendable (Double) async -> Void)? = nil) async throws -> (artifact: ReelArtifact, starts: [Double]) {
        guard !chapters.isEmpty, chapters.count <= 10 else { throw PlatformError.invalid("Choose one to ten coaching chapters.") }
        let source = try await load(url)
        let canvas = CGSize(width: 1920, height: 1080)
        let frame = ReelGraphics.gameplayFrame(canvas, style: .replayDesk)
        let viewport = CGRect(x: frame.minX, y: canvas.height - frame.maxY, width: frame.width, height: frame.height)
        let transform = fit(source, in: viewport)
        let composition = AVMutableComposition()
        let videoTrack = try makeTrack(.video, in: composition)
        let voiceTrack = try makeTrack(.audio, in: composition)
        let gameTrack = source.audio == nil ? nil : try makeTrack(.audio, in: composition)
        let gameMix = gameTrack.map { AVMutableAudioMixInputParameters(track: $0) }
        let voiceMix = AVMutableAudioMixInputParameters(track: voiceTrack)
        voiceMix.setVolume(0.92, at: .zero)
        let (parent, videoLayer) = ReelGraphics.animationLayers(canvas: canvas)
        let type = ReelGraphics.Typography(theme)
        _ = ReelGraphics.addFrame(to: parent, canvas: canvas, theme: theme, type: type, style: .replayDesk)
        var starts: [Double] = []
        var timeline: [AVMutableVideoCompositionInstruction] = []
        var cursor = CMTime.zero
        for (index, input) in chapters.enumerated() {
            try Task.checkCancellation()
            let chapter = input.chapter
            let range = CMTimeRange(start: time(chapter.sourceRange.start), end: time(chapter.sourceRange.end)).intersection(source.videoRange)
            guard range.isValid, range.duration.seconds >= 0.1 else { throw PlatformError.media("A coaching chapter has no readable footage.") }
            let voiceAsset = AVURLAsset(url: input.narration)
            guard let voice = try await voiceAsset.loadTracks(withMediaType: .audio).first else { throw PlatformError.media("A narration chapter has no audio track.") }
            let narrationRange = try await voice.load(.timeRange)
            guard narrationRange.duration.seconds.isFinite, (0.2...240).contains(narrationRange.duration.seconds) else { throw PlatformError.media("The narration duration is invalid.") }
            let lead = min(2, range.duration.seconds / 3)
            let audioStart = cursor + time(lead)
            let length = max(range.duration, time(lead + narrationRange.duration.seconds + 0.6))
            starts.append(cursor.seconds)
            try videoTrack.insertTimeRange(range, of: source.video, at: cursor)
            let hold = length - range.duration
            if hold > .zero {
                let anchor = max(range.start.seconds, min(range.end.seconds - 0.04, chapter.anchor))
                let still = CMTimeRange(start: time(anchor), duration: min(time(1.0 / 30), range.end - time(anchor)))
                _ = try card(on: videoTrack, source: source, from: still, at: cursor + range.duration, length: hold, transform: transform)
                ReelGraphics.addCoachingPause(to: parent, canvas: canvas, type: type, anchor: anchor,
                                             begin: (cursor + range.duration).seconds, duration: hold.seconds)
            }
            try voiceTrack.insertTimeRange(narrationRange, of: voice, at: audioStart)
            if let gameTrack, let sourceAudio = source.audio, let audioRange = source.audioRange, let gameMix {
                let available = range.intersection(audioRange)
                if available.isValid, !available.isEmpty {
                    try gameTrack.insertTimeRange(available, of: sourceAudio, at: cursor + available.start - range.start)
                    gameMix.setVolume(0.78, at: cursor)
                    let rampStart = max(cursor, audioStart - time(0.25))
                    gameMix.setVolumeRamp(fromStartVolume: 0.78, toEndVolume: 0.16,
                        timeRange: CMTimeRange(start: rampStart, end: audioStart))
                    let fade = time(min(0.12, range.duration.seconds / 3))
                    gameMix.setVolumeRamp(fromStartVolume: 0.16, toEndVolume: 0,
                        timeRange: CMTimeRange(start: cursor + range.duration - fade, duration: fade))
                }
            }
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
            layer.setTransform(transform, at: cursor)
            timeline.append(instruction(CMTimeRange(start: cursor, duration: length), layers: [layer]))
            let assessment = CoachingSampleAssessment(observation: chapter.observation, recommendation: chapter.recommendation, uncertainty: chapter.uncertainty)
            ReelGraphics.addCoachingPreview(CoachingPreviewCard(engine: engine, player: player, range: chapter.sourceRange,
                assessment: assessment, heading: "\(String(format: "%02d", index + 1)) / \(chapter.title.uppercased())", evidenceLabel: evidenceLabel),
                to: parent, canvas: canvas, type: type, onscreen: cursor.seconds..<(cursor + length).seconds)
            cursor = cursor + length
        }
        let compositionVideo = AVMutableVideoComposition()
        compositionVideo.renderSize = canvas
        compositionVideo.frameDuration = CMTime(value: 1, timescale: 60)
        compositionVideo.instructions = timeline
        compositionVideo.animationTool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: videoLayer, in: parent)
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPreset1920x1080) else {
            throw PlatformError.media("Could not configure the coaching video exporter.")
        }
        exporter.videoComposition = compositionVideo
        let mix = AVMutableAudioMix()
        mix.inputParameters = [voiceMix] + (gameMix.map { [$0] } ?? [])
        exporter.audioMix = mix
        let artifact = try await ReelExporter.finish(exporter, destination: destination, duration: cursor.seconds,
            clipCount: chapters.count, hasAudio: true, progress: progress)
        return (artifact, starts)
    }

    private static func render(inputs: [MontageInput], transition: MontageTransition, transitionSeconds: Double,
                               title: String?, openingIdentity: ReelIdentity? = nil, openingDate: String? = nil, destination: URL,
                               theme: ReelTheme, presentation: ReelPresentation, frameStyle: ReelFrameStyle?, frameRate: CMTimeScale,
                               coaching: CoachingPreviewCard? = nil,
                               progress: (@Sendable (Double) async -> Void)?) async throws -> ReelArtifact {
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
        let fullFrame = CGRect(origin: .zero, size: canvas)
        let style = presentation == .framed ? frameStyle : nil
        let frame = ReelGraphics.gameplayFrame(canvas, style: style)
        let viewport = presentation == .framed
            ? CGRect(x: frame.minX, y: canvas.height - frame.maxY, width: frame.width, height: frame.height) : fullFrame
        let ranges = try inputs.map { input -> CMTimeRange in
            let proposed = CMTimeRange(start: time(input.range.start), end: time(input.range.end))
            guard let source = sources[input.source] else { throw PlatformError.media("A montage source is unavailable.") }
            let range = proposed.intersection(source.videoRange)
            guard range.isValid, !range.isEmpty else { throw PlatformError.media("A montage clip has no video frames.") }
            return range
        }
        let streaks = zip(inputs, ranges).map { input, range in
            input.streak?.within(ScanRange(start: range.start.seconds, end: range.end.seconds))
        }
        let slicesByClip = zip(ranges, streaks).map { slices(in: $0, streak: $1) }
        let durations = slicesByClip.map { $0.map(\.duration).reduce(CMTime.zero, +) }
        let endFade = title == nil ? 0 : min(0.20, (durations.last?.seconds ?? 0) / 3)
        var teaser: OpeningShot?
        let needsBackdrop = inputs[0].thumbnail == nil && theme.arenaArtwork(inputs[0].arena) == nil
        if presentation == .framed && (title != nil || needsBackdrop) {
            let firstPlay = 0..<(1 + inputs.dropFirst().prefix(while: \.cameraCut).count)
            let featured = title == nil ? 0 : firstPlay.first { index in actionTime(inputs[index], in: ranges[index]) != nil } ?? 0
            let input = inputs[featured]
            if let source = sources[input.source] {
                teaser = try await openingShot(input, source: source, range: ranges[featured])
            }
        }

        let composition = AVMutableComposition()
        let videoTracks = try (0..<2).map { _ in try makeTrack(.video, in: composition) }
        let opening = time(title == nil ? 0 : DailyMontageRequest.openingSeconds)
        let hasSourceAudio = sources.values.contains { $0.audio != nil }
        let audioTracks = hasSourceAudio ? try (0..<2).map { _ in try makeTrack(.audio, in: composition) } : []
        let audioParameters = audioTracks.map { AVMutableAudioMixInputParameters(track: $0) }
        var pieces: [Piece] = []
        var hasSelectedAudio = false
        for (index, input) in inputs.enumerated() {
            try Task.checkCancellation()
            let lane = index % 2
            guard let source = sources[input.source] else { throw PlatformError.media("A montage source is unavailable.") }
            let fadeIn = input.cameraCut ? .zero : overlap(before: index, durations: durations, seconds: transitionSeconds)
            let fadeOut = index + 1 < inputs.count && inputs[index + 1].cameraCut ? .zero
                : overlap(before: index + 1, durations: durations, seconds: transitionSeconds)
            let start = (pieces.last?.end ?? opening) - fadeIn
            let streak = streaks[index]
            let hasAudio = try insert(source: source, slices: slicesByClip[index], at: start,
                                      video: videoTracks[lane], audio: hasSourceAudio ? audioTracks[lane] : nil)
            if hasAudio {
                let ending = index == inputs.count - 1 ? time(endFade) : fadeOut
                configureAudio(audioParameters[lane], start: start, length: durations[index], fadeIn: fadeIn, fadeOut: ending)
                hasSelectedAudio = true
            }
            let frameVersion = input.sourceFramed && presentation == .framed ? input.sourceGraphicsVersion ?? 0 : nil
            pieces.append(Piece(track: videoTracks[lane], start: start, length: durations[index], fadeIn: fadeIn,
                                transform: fit(source, in: viewport, sourceFrameVersion: frameVersion),
                                caption: input.caption, activity: input.activity, sourceStart: ranges[index].start.seconds,
                                streak: streak, playerCard: input.playerCard, alternateAngle: input.alternateAngle,
                                cameraCut: input.cameraCut, arena: input.arena, thumbnail: input.thumbnail, comments: input.comments, speakers: input.speakers))
        }

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = canvas
        videoComposition.frameDuration = CMTime(value: 1, timescale: frameRate)
        var timeline = instructions(for: pieces, width: canvas.width, transition: transition)
        if title != nil, let firstSource = sources[inputs[0].source] {
            let cardTrack = try makeTrack(.video, in: composition)
            let openingCard = try card(on: cardTrack, source: firstSource, from: ranges[0], at: .zero, length: opening,
                                       transform: fit(firstSource, in: fullFrame))
            timeline.insert(openingCard, at: 0)
        }
        videoComposition.instructions = timeline
        let duration = pieces.last?.end.seconds ?? 0
        let boundaries = pieces.dropFirst().map { CMTimeRange(start: $0.start, duration: $0.fadeIn) }
        let glyph = ReelGraphics.cornerGlyph(theme)
        if presentation == .framed || openingIdentity != nil || glyph != nil || title != nil ||
            pieces.contains(where: { $0.caption != nil || $0.activity?.isEmpty == false || $0.streak != nil || $0.playerCard != nil }) ||
            (!boundaries.isEmpty && (transition == .slide || transition == .stinger)) {
            videoComposition.animationTool = overlay(title: title, openingIdentity: openingIdentity,
                                                     openingDate: openingDate, teaser: teaser, pieces: pieces,
                                                     boundaries: boundaries, transition: transition,
                                                     theme: theme, glyph: glyph, size: canvas, duration: duration, endFade: endFade,
                                                     framed: presentation == .framed, style: style, coaching: coaching)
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

    private static func openingPeriod(_ options: DailyMontageRequest) -> String {
        guard let zone = TimeZone(identifier: options.timeZone) else { return options.dateLabel }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = zone
        day.dateFormat = "yyyy-MM-dd"
        guard let start = day.date(from: options.day), let end = day.date(from: options.throughDay ?? options.day) else {
            return options.dateLabel
        }
        let period = DateIntervalFormatter()
        period.locale = Locale(identifier: "en_NZ")
        period.timeZone = zone
        period.dateStyle = .medium
        period.timeStyle = .none
        return period.string(from: start, to: end)
    }

    private static func actionTime(_ input: MontageInput, in range: CMTimeRange) -> Double? {
        let candidates = input.activity ?? input.caption.map { [ReelActivityCue(time: $0.timestamp, kind: $0.kind)] } ?? []
        return candidates.first { $0.time >= range.start.seconds && $0.time < range.end.seconds }?.time
    }

    private static func openingShot(_ input: MontageInput, source: Source, range: CMTimeRange) async throws -> OpeningShot? {
        let generator = AVAssetImageGenerator(asset: source.asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1200, height: 675)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = time(0.05)
        let cue = actionTime(input, in: range) ?? range.start.seconds + min(0.65, range.duration.seconds / 2)
        let timestamp = time(min(cue, range.end.seconds - min(0.05, range.duration.seconds / 2)))
        let result = try? await generator.image(at: timestamp)
        try Task.checkCancellation()
        guard let result, range.containsTime(result.actualTime) else { return nil }
        let still: CGImage
        if input.sourceFramed {
            let raster = CGRect(x: 0, y: 0, width: result.image.width, height: result.image.height)
            let gameplay = sourceGameplay(in: raster, version: input.sourceGraphicsVersion ?? 0)
            guard let cropped = result.image.cropping(to: gameplay.integral.intersection(raster)) else { return nil }
            still = cropped
        } else {
            still = result.image
        }
        return OpeningShot(still: still, arena: input.arena)
    }

    private static func slices(in range: CMTimeRange, streak: ReelStreak?) -> [Slice] {
        let boundaries = [range.start] + (streak?.fastForwards ?? []).flatMap { [time($0.start), time($0.end)] } + [range.end]
        return zip(boundaries, boundaries.dropFirst()).enumerated().compactMap { index, bounds in
            guard bounds.1 > bounds.0 else { return nil }
            return Slice(source: CMTimeRange(start: bounds.0, end: bounds.1), accelerated: !index.isMultiple(of: 2))
        }
    }

    private static func insert(source: Source, slices: [Slice], at start: CMTime,
                               video: AVMutableCompositionTrack, audio: AVMutableCompositionTrack?) throws -> Bool {
        var hasAudio = false
        var destination = start
        for slice in slices {
            try video.insertTimeRange(slice.source, of: source.video, at: destination)
            if slice.accelerated {
                video.scaleTimeRange(CMTimeRange(start: destination, duration: slice.source.duration), toDuration: slice.duration)
            }
            if let audio, let sourceAudio = source.audio, let sourceRange = source.audioRange {
                let available = slice.source.intersection(sourceRange)
                if available.isValid, !available.isEmpty {
                    let audioStart = destination + slice.edited(available.start - slice.source.start)
                    try audio.insertTimeRange(available, of: sourceAudio, at: audioStart)
                    if slice.accelerated {
                        audio.scaleTimeRange(CMTimeRange(start: audioStart, duration: available.duration),
                                             toDuration: slice.edited(available.duration))
                    }
                    hasAudio = true
                }
            }
            destination = destination + slice.duration
        }
        return hasAudio
    }

    private static func card(on track: AVMutableCompositionTrack, source: Source, from range: CMTimeRange,
                             at start: CMTime, length: CMTime, transform: CGAffineTransform) throws -> AVMutableVideoCompositionInstruction {
        let sample = CMTimeRange(start: range.start, duration: min(length, range.duration))
        try track.insertTimeRange(sample, of: source.video, at: start)
        if sample.duration < length {
            track.scaleTimeRange(CMTimeRange(start: start, duration: sample.duration), toDuration: length)
        }
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(transform, at: start)
        return instruction(CMTimeRange(start: start, duration: length), layers: [layer])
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

    private static func overlap(before index: Int, durations: [CMTime], seconds: Double) -> CMTime {
        guard seconds > 0, index > 0, index < durations.count else { return .zero }
        return time(min(seconds, durations[index - 1].seconds / 3, durations[index].seconds / 3))
    }

    private static func fit(_ source: Source, in frame: CGRect, sourceFrameVersion: Int? = nil) -> CGAffineTransform {
        let raster = CGRect(origin: .zero, size: source.size).applying(source.transform).standardized
        let bounds = sourceFrameVersion.map { sourceGameplay(in: raster, version: $0) } ?? raster
        // Keep native-sized clips in the compositor as well, so they use the same
        // rendering path as resized clips and frames with two source tracks.
        let scale = min((frame.width - 2) / bounds.width, (frame.height - 2) / bounds.height)
        return source.transform
            .concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(
                translationX: frame.midX - bounds.width * scale / 2,
                y: frame.midY - bounds.height * scale / 2
            ))
    }

    private static func sourceGameplay(in raster: CGRect, version: Int) -> CGRect {
        let style = styledGraphicsVersions.first { $0.value == version }?.key
        let frame = ReelGraphics.gameplayFrame(raster.size, legacy: version < arenaGraphicsVersion, style: style)
        return CGRect(x: raster.minX + frame.minX, y: raster.maxY - frame.maxY, width: frame.width, height: frame.height)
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

    private static func overlay(title: String?, openingIdentity: ReelIdentity?, openingDate: String?, teaser: OpeningShot?, pieces: [Piece],
                                boundaries: [CMTimeRange], transition: MontageTransition,
                                theme: ReelTheme, glyph: CGImage?, size: CGSize,
                                duration: Double, endFade: Double, framed: Bool, style: ReelFrameStyle?,
                                coaching: CoachingPreviewCard? = nil) -> AVVideoCompositionCoreAnimationTool {
        let (parent, video) = ReelGraphics.animationLayers(canvas: size)
        let type = ReelGraphics.Typography(theme)
        let transitions: CALayer
        var openingBackdrop: CGImage?
        if framed {
            let backdrops = ReelGraphics.addFrame(to: parent, canvas: size, theme: theme, type: type, style: style)
            var previousURL: URL?
            var previousThumbnail: Data?
            var backdrop: CGImage?
            for (index, piece) in pieces.enumerated() {
                let url = theme.arenaArtwork(piece.arena)
                if index == 0 || (!piece.cameraCut && (url != previousURL || piece.thumbnail != previousThumbnail)) {
                    backdrop = ReelGraphics.arenaBackdrop(url, thumbnail: piece.thumbnail, still: index == 0 ? teaser?.still : nil)
                    previousURL = url
                    previousThumbnail = piece.thumbnail
                }
                let end = index < boundaries.count ? boundaries[index].start.seconds : piece.end.seconds
                if let backdrop {
                    if index == 0 { openingBackdrop = backdrop }
                    ReelGraphics.addArenaBackdrop(backdrop, to: backdrops, begin: piece.start.seconds,
                                                  duration: end - piece.start.seconds)
                }
                if let arena = piece.arena {
                    ReelGraphics.addArenaLabel(arena, to: parent, canvas: size,
                                               begin: piece.start.seconds, duration: end - piece.start.seconds, type: type,
                                               style: style, artwork: url)
                }
            }
            transitions = ReelGraphics.frameTransitionLayer(in: parent, canvas: size, style: style)
        } else {
            transitions = parent
        }
        if transition == .slide {
            for slide in boundaries where slide.duration > .zero {
                addSlideAccent(to: transitions, canvas: size, range: slide)
            }
        } else if transition == .stinger {
            let joins = boundaries.filter { $0.duration > .zero }
            if framed {
                ReelGraphics.addArenaTransitions(to: parent, canvas: size, ranges: joins, theme: theme, style: style)
            } else {
                ReelGraphics.addStingers(to: transitions, canvas: size, ranges: joins, theme: theme)
            }
        } else if openingIdentity != nil && !framed {
            ReelGraphics.addPlayCuts(to: transitions, canvas: size, times: boundaries.map { $0.start.seconds })
        }
        var openingStory: String?
        var shownEliminations = 0
        var shownAssists = 0
        var playerKeys = Set<String>()
        var featuredPlayers: [MontagePlayerCard] = []
        var replayStart: Double?
        var replayCues: [ReelActivityCue] = []
        for (index, piece) in pieces.enumerated() {
            let first = (piece.start + piece.fadeIn).seconds
            let last = index < boundaries.count ? boundaries[index].start.seconds : piece.end.seconds
            guard last > first else { continue }
            let visible = visiblePlay(caption: piece.caption, activity: piece.activity, sourceStart: piece.sourceStart,
                                      editStart: piece.start.seconds, onscreen: first..<last, streak: piece.streak)
            if title != nil && framed {
                shownEliminations += visible.activity.filter { $0.kind == .elimination }.count
                shownAssists += visible.activity.filter { $0.kind == .assist }.count
                if let player = piece.playerCard, playerKeys.insert(player.featureKey).inserted { featuredPlayers.append(player) }
            }
            if let streak = piece.streak {
                let numbers = streak.killNumbers ?? Array(1...streak.eliminations.count)
                let steps = zip(streak.eliminations.map(piece.editTime), numbers).filter { (first..<last).contains($0.0) }
                if piece.activity != nil {
                    ReelGraphics.addKillStreak(steps, to: parent, canvas: size, until: last, framed: framed, typeface: type.italic, style: style)
                }
                for gap in streak.fastForwards {
                    let begin = max(first, piece.editTime(gap.start))
                    let end = min(last, piece.editTime(gap.end))
                    if end > begin {
                        ReelGraphics.addFastForward(to: parent, canvas: size, begin: begin, duration: end - begin,
                                                   framed: framed, typeface: type.italic, style: style)
                    }
                }
            }
            let edited = visible.activity.map { ReelActivityCue(time: piece.editTime($0.time), kind: $0.kind, waveform: $0.waveform) }
            if piece.activity != nil {
                ReelGraphics.addActivityCounter(edited, to: parent, canvas: size, from: first, until: last,
                                               framed: framed, typeface: type.italic, style: style,
                                               hasPlayerCard: piece.playerCard != nil)
            }
            if style == .replayDesk {
                if replayStart == nil { replayStart = first }
                if piece.activity != nil { replayCues.append(contentsOf: edited) }
                let nextCameraCut = index + 1 < pieces.count && pieces[index + 1].cameraCut
                if !nextCameraCut, let begin = replayStart {
                    ReelGraphics.addReplayTimeline(replayCues, to: parent, canvas: size, onscreen: begin..<last, type: type)
                    replayStart = nil
                    replayCues.removeAll(keepingCapacity: true)
                }
            }
            if let player = piece.playerCard {
                let changedPlayer = index > 0 && pieces[index - 1].playerCard?.name != player.name
                ReelGraphics.addPlayerCard(player, alternate: piece.alternateAngle && !piece.cameraCut, to: parent, canvas: size,
                                           begin: first, duration: last - first, framed: framed, theme: theme,
                                           switching: changedPlayer, spectating: piece.caption?.perspective == .spectator,
                                           ranked: piece.arena?.isRanked == true, type: type, style: style)
            }
            if framed, let style, piece.comments?.isEmpty != false {
                var occupiedUntil = first
                let speech = piece.speakers.flatMap { speaker in
                    speaker.segments.compactMap { segment -> (SpeakingPerson, ScanRange)? in
                        let start = max(first, piece.editTime(max(piece.sourceStart, segment.start)))
                        let end = min(last, piece.editTime(segment.end))
                        return end - start >= 0.25 ? (speaker, .init(start: start, end: end)) : nil
                    }
                }.sorted { $0.1.start < $1.1.start }
                for (speaker, segment) in speech {
                    let start = max(occupiedUntil, segment.start)
                    guard segment.end - start >= 0.25 else { continue }
                    ReelGraphics.addSpeaker(speaker, to: parent, canvas: size, begin: start,
                                            duration: segment.end - start, style: style, type: type)
                    occupiedUntil = segment.end
                }
            }
            if piece.cameraCut, framed, let style {
                ReelGraphics.addCameraSwitch(piece.playerCard?.name, to: parent, canvas: size, begin: first,
                                             duration: last - first, style: style, type: type)
            }
            if framed {
                let panelEnd = index + 1 < pieces.count ? (pieces[index + 1].start + pieces[index + 1].fadeIn).seconds : last
                if pieces.count == 1, visible.caption?.cashoutSequence != nil {
                    openingStory = visible.caption?.story?.title
                }
                if !piece.cameraCut && (index == 0 || transition == .cut) {
                    ReelGraphics.addFrameEntry(to: transitions, canvas: size, begin: first, duration: last - first, style: style)
                }
                if piece.activity != nil || piece.caption != nil {
                    ReelGraphics.addFramedCaption(visible.caption, activity: visible.activity, to: parent, canvas: size,
                                                  begin: first, duration: panelEnd - first, showsPlayerCard: piece.playerCard != nil,
                                                  theme: theme, type: type, style: style)
                }
                addComments(piece, to: parent, canvas: size, onscreen: first..<last, type: type, style: style)
                continue
            }
            guard !piece.cameraCut, let caption = visible.caption else { continue }
            let pacedStreak = piece.streak?.fastForwards.isEmpty == false
            if (pacedStreak && !caption.kind.isObjective) || (index == 0 && openingIdentity != nil) { continue }
            let defendedCashout = caption.cashoutSequence != nil && caption.story != nil
            if defendedCashout, pieces.count == 1, title != nil {
                openingStory = caption.story?.title
                continue
            }
            let span = last - first
            let firstAction = caption.play?.firstAction ?? caption.timestamp
            let lead = piece.editTime(firstAction) - first
            let eliminations = caption.play?.eliminations ?? 0
            guard caption.kind != .teamWipe || eliminations > 0 else { continue }
            let major = eliminations >= 2 || caption.kind.isObjective || caption.kind == .teamWipe
            let fullFrame = !defendedCashout && major && lead >= 1.3 && span >= 2.2
            if piece.activity != nil, !fullFrame, !defendedCashout { continue }
            let hold = fullFrame ? min(lead - 0.1, 2.15, span * 0.6)
                : min(lead >= 0.6 ? lead - 0.08 : 0.76, 1.4, span * 0.72)
            guard hold >= 0.4 else { continue }
            ReelGraphics.addLegacyPlayIntro(caption, to: parent, canvas: size, begin: first, duration: hold,
                                           fullFrame: fullFrame, title: nil, theme: theme)
        }
        let openingLength = min(duration, boundaries.first?.start.seconds ?? duration)
        if let title {
            let count = pieces.filter { !$0.cameraCut && !$0.alternateAngle }.count
            let subtitle = openingStory != nil ? title : (count == 1 ? "1 PLAY" : "\(count) PLAYS")
            if framed {
                let fields = title.split(separator: " · ", maxSplits: 1)
                let heading = fields.first.map(String.init) ?? title
                let qualifier = fields.dropFirst().first.map(String.init)
                let detail = qualifier == "Ranked Highlights"
                    ? [qualifier, openingDate].compactMap { $0 }.joined(separator: "  /  ")
                    : qualifier ?? openingDate ?? ""
                var stats: [(Int, String)] = []
                if count > 0 { stats.append((count, count == 1 ? "PLAY" : "PLAYS")) }
                if featuredPlayers.count > 1 { stats.append((featuredPlayers.count, "PLAYER VIEWS")) }
                if shownEliminations > 0 {
                    stats.append((shownEliminations, shownEliminations == 1 ? "ELIMINATION" : "ELIMINATIONS"))
                } else if shownAssists > 0 {
                    stats.append((shownAssists, shownAssists == 1 ? "ASSIST" : "ASSISTS"))
                }
                ReelGraphics.addArenaOpening(openingStory ?? heading, detail: detail, stats: stats,
                                             arena: teaser?.arena, still: teaser?.still, backdrop: openingBackdrop,
                                             players: featuredPlayers,
                                             to: parent, canvas: size, duration: DailyMontageRequest.openingSeconds,
                                             theme: theme, type: type, style: style)
            } else {
                ReelGraphics.addMotionCard(openingStory ?? title, subtitle: subtitle,
                                           to: parent, canvas: size, begin: 0, duration: DailyMontageRequest.openingSeconds,
                                           theme: theme)
            }
        }
        if !framed, let openingIdentity, let first = pieces.first {
            let firstCue = first.activity?.map(\.time).min() ?? (first.sourceStart + openingLength)
            let lead = first.editTime(firstCue) - first.start.seconds
            if lead >= 1.4, openingLength >= 1.4, first.caption?.cashoutSequence == nil {
                ReelGraphics.addMotionCard(openingIdentity.headline, subtitle: "\(openingIdentity.mode)  /  \(openingIdentity.date)",
                                           to: parent, canvas: size, begin: 0, duration: 1.15, theme: theme)
            } else {
                ReelGraphics.addReelOpener(openingIdentity, to: parent, canvas: size,
                                           duration: min(openingLength, 1.15), theme: theme)
            }
        }
        if !framed, let glyph { ReelGraphics.addCornerMark(glyph, to: parent, canvas: size) }
        if let coaching { ReelGraphics.addCoachingPreview(coaching, to: parent, canvas: size, type: type) }
        ReelGraphics.addReelFinish(to: parent, ending: duration, fade: endFade)
        return AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: video, in: parent)
    }

    private static func addComments(_ piece: Piece, to parent: CALayer, canvas: CGSize, onscreen: Range<Double>,
                                    type: ReelGraphics.Typography, style: ReelFrameStyle?) {
        let lastCommentStart = onscreen.upperBound - 0.55
        guard onscreen.lowerBound <= lastCommentStart else { return }
        let visible = (piece.comments ?? []).prefix(24).compactMap { comment -> (MontageComment, Double)? in
            guard comment.time.isFinite else { return nil }
            let time = piece.editTime(comment.time)
            guard (piece.start.seconds..<piece.end.seconds).contains(time) else { return nil }
            // Keep a source-timed comment visible when the chosen frame lands in a transition.
            return (comment, min(lastCommentStart, max(onscreen.lowerBound, time)))
        }.sorted { $0.1 < $1.1 }
        for (index, (comment, time)) in visible.prefix(4).enumerated() {
            let next = index + 1 < visible.count ? visible[index + 1].1 : onscreen.upperBound
            ReelGraphics.addArenaComment(comment, to: parent, canvas: canvas, begin: time,
                                         duration: min(4, next - time), type: type, style: style)
        }
    }

    static func visiblePlay(caption: ReelCaption?, activity: [ReelActivityCue]?, sourceStart: Double, editStart: Double,
                            onscreen: Range<Double>, streak: ReelStreak? = nil) -> (caption: ReelCaption?, activity: [ReelActivityCue]) {
        // Older clips only have a timestamp for the primary cue. Other events need timed evidence.
        let evidence = activity ?? caption.map { [ReelActivityCue(time: $0.timestamp, kind: $0.kind)] } ?? []
        let visible = evidence.filter { cue in
            onscreen.contains(editStart + (streak?.elapsed(at: cue.time, from: sourceStart) ?? (cue.time - sourceStart)))
        }
        let eliminations = visible.filter { $0.kind == .elimination }
        let retained = visible.filter { cue in
            cue.kind != .teamWipe || eliminations.contains { kill in
                kill.time >= cue.time - 8 && kill.time <= cue.time + 0.6
            }
        }
        let includesAllObjectives = evidence.filter { $0.kind.isObjective }.count == retained.filter { $0.kind.isObjective }.count
        let sourceWindow = ScanRange(
            start: streak?.sourceTime(at: onscreen.lowerBound - editStart, from: sourceStart) ?? sourceStart + (onscreen.lowerBound - editStart),
            end: streak?.sourceTime(at: onscreen.upperBound - editStart, from: sourceStart) ?? sourceStart + (onscreen.upperBound - editStart)
        )
        return (caption?.withVisibleActivity(retained, includesAllObjectives: includesAllObjectives, visibleSource: sourceWindow), retained)
    }

    private static var accentColor: CGColor { CGColor(red: 0.95, green: 0.12, blue: 0.31, alpha: 1) }

    static func titleImage(_ title: String, font: CTFont, size: CGSize, centered: Bool = false, color: CGColor? = nil) -> CGImage? {
        guard let context = CGContext(data: nil, width: Int(ceil(size.width)), height: Int(ceil(size.height)),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let label = NSAttributedString(string: title, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color ?? CGColor(gray: 1, alpha: 1),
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
