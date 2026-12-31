import AppKit
import AVFoundation
import CoreImage
import CoreText
import DesignTokens
import Foundation
import ImageIO
import QuartzCore
import SharedModels

public struct ReelTheme: Sendable {
    public let artwork: URL?
    public let logo: URL?
    public let wordmark: URL?
    public let glyph: URL?
    public let embarkArtwork: URL?
    public let thumbnails: URL?
    public let fonts: URL?

    public init(artwork: URL? = nil, logo: URL? = nil, wordmark: URL? = nil, glyph: URL? = nil,
                embarkArtwork: URL? = nil, thumbnails: URL? = nil, fonts: URL? = nil) {
        self.artwork = artwork
        self.logo = logo
        self.wordmark = wordmark
        self.glyph = glyph
        self.embarkArtwork = embarkArtwork
        self.thumbnails = thumbnails
        self.fonts = fonts
    }

    public func arenaArtwork(_ arena: ReelArena?) -> URL? {
        guard let map = arena?.map, let embarkArtwork else { return nil }
        var slug = map.lowercased().split { !$0.isASCII || (!$0.isLetter && !$0.isNumber) }.joined(separator: "-")
        if slug == "kyoto-1568" { slug = "kyoto" }
        guard !slug.isEmpty else { return nil }
        let file = embarkArtwork.appendingPathComponent("arenas").appendingPathComponent(slug + ".jpg")
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    public func recordingThumbnail(_ id: UUID) -> Data? {
        guard let file = thumbnails?.appendingPathComponent(id.uuidString + ".jpg"),
              let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 2_097_153), data.count <= 2_097_152 else { return nil }
        return data
    }
}

enum ReelGraphics {
    private static let accent = CGColor(red: 0.95, green: 0.12, blue: 0.26, alpha: 1)
    private static let charcoal = CGColor(red: 0.065, green: 0.055, blue: 0.065, alpha: 1)
    private static let arenaInk = CGColor(red: 0.97, green: 0.95, blue: 0.91, alpha: 1)
    private static let arenaMuted = CGColor(red: 0.80, green: 0.75, blue: 0.73, alpha: 1)
    private static let arenaBase = CGColor(red: 0.098, green: 0.063, blue: 0.078, alpha: 1)
    private static let arenaRailX: CGFloat = 1512
    private static let arenaRailWidth: CGFloat = 344

    struct Typography {
        let upright: CGFont?
        let italic: CGFont?

        init(_ theme: ReelTheme) {
            func load(_ name: String) -> CGFont? {
                guard let url = theme.fonts?.appendingPathComponent("BarlowCondensed-ExtraBold\(name).ttf"),
                      let data = CGDataProvider(url: url as CFURL) else { return nil }
                return CGFont(data)
            }
            upright = load("")
            italic = load("Italic") ?? upright
        }
    }

    private static func texture(_ name: String, theme: ReelTheme) -> CGImage? {
        loadImage(theme.artwork?.deletingLastPathComponent().appendingPathComponent(name + ".png"), maxPixels: 1920)
    }

    static func addMotionCard(_ title: String, subtitle: String, to parent: CALayer, canvas: CGSize,
                              begin: Double, duration: Double, theme: ReelTheme) {
        let unit = canvas.width / 1920
        let type = Typography(theme)
        let card = CALayer()
        card.frame = CGRect(origin: .zero, size: canvas)
        card.backgroundColor = charcoal
        card.contents = texture("opening-grid", theme: theme)
        card.contentsGravity = .resizeAspectFill
        card.opacity = 0
        card.masksToBounds = true
        parent.addSublayer(card)
        let height = canvas.height
        let edge = canvas.width

        for (offset, width, transparency) in [(0.0, 340.0, 0.92), (365.0, 82.0, 0.60), (470.0, 14.0, 0.95)] {
            let band = CAShapeLayer()
            let x = edge * 0.65 + offset * unit
            band.frame = card.bounds
            band.path = polygon([CGPoint(x: x - 490 * unit, y: 0), CGPoint(x: x + (width - 490) * unit, y: 0),
                                 CGPoint(x: x + width * unit, y: height), CGPoint(x: x, y: height)])
            band.fillColor = accent.copy(alpha: transparency)
            card.addSublayer(band)
            band.add(animation("transform.translation.x", values: [edge * 0.65, 0, -36 * unit, -edge * 0.75],
                               keys: [0, 0.32, 0.84, 1], begin: begin, duration: duration), forKey: "travel")
        }

        let panel = CALayer()
        panel.frame = CGRect(x: 116 * unit, y: 180 * unit, width: 1200 * unit, height: 560 * unit)
        card.addSublayer(panel)
        let logo = CALayer()
        logo.frame = CGRect(x: 0, y: 368 * unit, width: 415 * unit, height: 100 * unit)
        if let image = loadImage(theme.logo, maxPixels: 960) ?? loadImage(theme.wordmark, maxPixels: 960) {
            logo.contents = image
            logo.contentsGravity = .resizeAspect
        } else {
            logo.contents = textImage("HIGHLIGHTER", pointSize: 69 * unit, size: logo.frame.size, typeface: type.italic)
        }
        panel.addSublayer(logo)
        let rule = CALayer()
        rule.frame = CGRect(x: 0, y: 313 * unit, width: 156 * unit, height: 8 * unit)
        rule.backgroundColor = accent
        panel.addSublayer(rule)
        addText(title.uppercased(), to: panel, x: 0, y: 142, width: 1190, height: 151,
                size: 114, unit: unit, typeface: type.italic)
        if !subtitle.isEmpty {
            addText(subtitle.uppercased(), to: panel, x: 0, y: 60, width: 1090, height: 66, size: 42, unit: unit,
                    typeface: type.upright)
        }
        panel.add(animation("transform.translation.x", values: [-85 * unit, 0, 11 * unit, 45 * unit],
                            keys: [0, 0.25, 0.85, 1], begin: begin, duration: duration), forKey: "travel")
        card.add(animation("opacity", values: [1, 1, 1, 0], keys: [0, 0.24, 0.94, 1],
                           begin: begin, duration: duration), forKey: "visibility")
    }

    static func addReelOpener(_ identity: ReelIdentity, to parent: CALayer, canvas: CGSize, duration: Double, theme: ReelTheme) {
        guard duration > 0 else { return }
        let unit = canvas.width / 1920
        let panel = CALayer()
        panel.frame = CGRect(x: 64 * unit, y: 140 * unit, width: 788 * unit, height: 174 * unit)
        panel.opacity = 0
        parent.addSublayer(panel)

        let width = panel.bounds.width
        let height = panel.bounds.height
        let plate = CAShapeLayer()
        plate.frame = panel.bounds
        plate.path = polygon([.zero, CGPoint(x: width - 88 * unit, y: 0), CGPoint(x: width, y: height),
                              CGPoint(x: 17 * unit, y: height)])
        plate.fillColor = charcoal.copy(alpha: 0.93)
        plate.strokeColor = CGColor(gray: 1, alpha: 0.29)
        plate.lineWidth = unit
        panel.addSublayer(plate)

        let blade = CAShapeLayer()
        blade.frame = panel.bounds
        blade.path = polygon([.zero, CGPoint(x: 11 * unit, y: 0), CGPoint(x: 30 * unit, y: height),
                              CGPoint(x: 17 * unit, y: height)])
        blade.fillColor = accent
        panel.addSublayer(blade)

        let slashes = CGMutablePath()
        for offset in [CGFloat(0), 16, 32] {
            slashes.move(to: CGPoint(x: (654 + offset) * unit, y: 35 * unit))
            slashes.addLine(to: CGPoint(x: (702 + offset) * unit, y: 138 * unit))
        }
        let marks = CAShapeLayer()
        marks.frame = panel.bounds
        marks.path = slashes
        marks.strokeColor = accent.copy(alpha: 0.75)
        marks.lineWidth = 3 * unit
        panel.addSublayer(marks)
        if let logo = loadImage(theme.logo, maxPixels: 960) ?? loadImage(theme.wordmark, maxPixels: 960) {
            let wordmark = CALayer()
            wordmark.frame = CGRect(x: 54 * unit, y: 76 * unit, width: 392 * unit, height: 76 * unit)
            wordmark.contents = logo
            wordmark.contentsGravity = .resizeAspect
            panel.addSublayer(wordmark)
        } else {
            addText("HIGHLIGHTER", to: panel, x: 54, y: 76, width: 452, height: 76, size: 62, unit: unit)
        }
        addText("\(identity.mode.uppercased())  /  \(identity.date.uppercased())", to: panel,
                x: 55, y: 19, width: 566, height: 45, size: 33, unit: unit)

        panel.add(animation("opacity", values: [0, 1, 1, 0], keys: [0, 0.16, 0.81, 1],
                            begin: 0, duration: duration), forKey: "visibility")
        panel.add(animation("transform.translation.x", values: [-130 * unit, 0, 0, -64 * unit], keys: [0, 0.21, 0.79, 1],
                            begin: 0, duration: duration), forKey: "travel")
        marks.add(animation("strokeEnd", values: [0, 1], keys: [0, 1], begin: 0, duration: duration * 0.42),
                  forKey: "reveal")
    }

    static func addStingers(to parent: CALayer, canvas: CGSize, ranges: [CMTimeRange], theme: ReelTheme) {
        guard !ranges.isEmpty else { return }
        let picture = texture("impact-halftone", theme: theme) ?? loadImage(theme.artwork, maxPixels: 1920)
        let logo = loadImage(theme.logo, maxPixels: 960) ?? loadImage(theme.wordmark, maxPixels: 960)
        let scale = canvas.width / 1920
        let wordmark = logo == nil ? textImage("HIGHLIGHTER", pointSize: 76 * scale,
                                               size: CGSize(width: 550 * scale, height: 100 * scale)) : nil
        for range in ranges {
            let width = canvas.width * 1.39
            let outside = width / 2 + canvas.width
            let plate = CALayer()
            plate.bounds = CGRect(x: 0, y: 0, width: width, height: canvas.height)
            plate.position = CGPoint(x: outside, y: canvas.height / 2)
            plate.contents = picture
            plate.contentsGravity = .resizeAspectFill
            plate.backgroundColor = charcoal
            let diagonal: CGFloat = canvas.width * 0.14
            let shape = CAShapeLayer()
            shape.frame = plate.bounds
            shape.path = polygon([
                CGPoint(x: 0, y: 0), CGPoint(x: width - diagonal, y: 0),
                CGPoint(x: width, y: canvas.height), CGPoint(x: diagonal, y: canvas.height),
            ])
            plate.mask = shape
            parent.addSublayer(plate)

            let glint = CAShapeLayer()
            glint.frame = plate.bounds
            glint.path = polygon([
                CGPoint(x: 0, y: 0), CGPoint(x: 18 * scale, y: 0),
                CGPoint(x: diagonal + 18 * scale, y: canvas.height), CGPoint(x: diagonal, y: canvas.height),
            ])
            glint.fillColor = accent
            plate.addSublayer(glint)
            plate.add(animation("position.x", values: [outside, canvas.width * 0.47, canvas.width * 0.53, -width / 2],
                                keys: [0, 0.29, 0.69, 1], begin: range.start.seconds, duration: range.duration.seconds),
                      forKey: "stingerSweep")

            let brand = CALayer()
            brand.bounds = CGRect(x: 0, y: 0, width: 672 * scale, height: 155 * scale)
            brand.position = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
            brand.opacity = 0
            if let logo {
                brand.contents = logo
                brand.contentsGravity = .resizeAspect
            } else {
                let lockup = CALayer()
                lockup.frame = CGRect(x: 61 * scale, y: 34 * scale, width: 550 * scale, height: 100 * scale)
                lockup.contents = wordmark
                brand.addSublayer(lockup)
                let underline = CALayer()
                underline.frame = CGRect(x: 70 * scale, y: 25 * scale, width: 532 * scale, height: 6 * scale)
                underline.backgroundColor = accent
                brand.addSublayer(underline)
            }
            parent.addSublayer(brand)
            brand.add(animation("opacity", values: [0, 0, 1, 1, 0, 0], keys: [0, 0.25, 0.37, 0.62, 0.75, 1],
                                begin: range.start.seconds, duration: range.duration.seconds), forKey: "brandOpacity")
            brand.add(animation("transform.scale", values: [0.86, 0.86, 1.02, 1.0, 1.09, 1.09],
                                keys: [0, 0.24, 0.4, 0.62, 0.76, 1],
                                begin: range.start.seconds, duration: range.duration.seconds), forKey: "brandScale")
        }
    }

    static func addPlayCuts(to parent: CALayer, canvas: CGSize, times: [Double]) {
        let unit = canvas.width / 1920
        let width = canvas.width * 0.37
        let slant = canvas.width * 0.18
        let height = canvas.height
        for time in times {
            let sweep = CALayer()
            sweep.bounds = CGRect(x: 0, y: 0, width: width, height: height)
            sweep.position = CGPoint(x: -width, y: height / 2)
            sweep.opacity = 0
            for (offset, thickness, color) in [
                (0.0, width * 0.43, charcoal.copy(alpha: 0.58) ?? charcoal),
                (width * 0.44, 40 * unit, accent),
                (width * 0.44 + 45 * unit, 7 * unit, CGColor(gray: 1, alpha: 0.88)),
            ] {
                let band = CAShapeLayer()
                band.frame = sweep.bounds
                band.path = polygon([
                    CGPoint(x: offset, y: 0), CGPoint(x: offset + thickness, y: 0),
                    CGPoint(x: offset + thickness + slant, y: height), CGPoint(x: offset + slant, y: height),
                ])
                band.fillColor = color
                sweep.addSublayer(band)
            }
            parent.addSublayer(sweep)
            let begin = max(0, time - 0.20)
            sweep.add(animation("position.x", values: [-width / 2, canvas.width + width / 2], keys: [0, 1],
                                begin: begin, duration: 0.40), forKey: "sweep")
            sweep.add(animation("opacity", values: [0, 1, 1, 0], keys: [0, 0.18, 0.86, 1],
                                begin: begin, duration: 0.40), forKey: "visibility")
        }
    }

    private enum MetricIcon: CaseIterable {
        case target, assist, squad, cash, revive, clock, reaction, laugh, frown

        init?(cue: HUDCueKind) {
            switch cue {
            case .elimination: self = .target
            case .assist: self = .assist
            case .teamWipe: self = .squad
            case .cashoutComplete, .cashoutSteal, .stealStopped: self = .cash
            case .revive: self = .revive
            case .reaction: self = .reaction
            case .laughter: self = .laugh
            case .frustration: self = .frown
            case .death, .revivePrompt: return nil
            }
        }

        var counterColor: CGColor {
            switch self {
            case .target, .clock: NSColor(DesignTokens.text).cgColor
            case .assist, .revive: NSColor(DesignTokens.success).cgColor
            case .squad, .laugh, .frown: NSColor(DesignTokens.accent).cgColor
            case .cash, .reaction: NSColor(DesignTokens.eventsCashoutSteal).cgColor
            }
        }
    }

    static func addActivityCounter(_ cues: [ReelActivityCue], to parent: CALayer, canvas: CGSize,
                                   from start: Double = 0, until end: Double,
                                   framed: Bool = false, typeface: CGFont? = nil, style: ReelFrameStyle? = nil,
                                   hasPlayerCard: Bool = false) {
        let unit = canvas.width / 1920
        let layout = style.map(FrameLayout.init)
        let events = cues.filter { $0.time < end }
        let counters = MetricIcon.allCases.compactMap { icon -> (MetricIcon, [Double])? in
            let times = events.filter { MetricIcon(cue: $0.kind) == icon }.map(\.time).sorted()
            return times.isEmpty ? nil : (icon, times)
        }
        let standalone = counters.count == 1 && counters.first?.0 == .reaction
        let visible = framed ? Array(counters.prefix(4)) : counters
        for (slot, entry) in visible.enumerated() {
            let (icon, times) = entry
            for (index, time) in times.enumerated() {
                let isLast = index == times.count - 1
                let span = (isLast ? end : times[index + 1]) - time
                guard span > 0 else { continue }
                let badgeUnit = framed ? unit * 0.64 : unit
                let origin = layout?.counter(slot) ?? CGPoint(x: 1658 - CGFloat(slot) * 112, y: 68)
                let frame = framed
                    ? CGRect(x: origin.x * unit, y: origin.y * unit,
                             width: 158 * badgeUnit, height: 64 * badgeUnit)
                    : CGRect(x: canvas.width - (202 + CGFloat(slot) * 170) * unit,
                             y: canvas.height - 244 * unit, width: 158 * unit, height: 64 * unit)
                if icon == .reaction {
                    let samples = events.first { $0.kind == .reaction && $0.time == time }?.waveform ?? []
                    let begin = max(start, time - 0.75)
                    var waveFrame = frame
                    if standalone, !hasPlayerCard, let layout, layout.style != .scorebar {
                        let width = min(420, layout.player.width)
                        let height = width * 64 / 158
                        waveFrame = CGRect(x: layout.player.midX - width / 2, y: layout.player.midY - height / 2,
                                           width: width, height: height).applying(CGAffineTransform(scaleX: unit, y: unit))
                    }
                    addWaveform(samples, to: parent, frame: waveFrame, unit: waveFrame.width / 158, begin: begin,
                                duration: min(end, time + 0.75) - begin)
                } else {
                    addCounterStep(icon, count: index + 1, to: parent, frame: frame, unit: badgeUnit,
                                   begin: time, duration: span, last: isLast, typeface: typeface)
                }
            }
        }
    }

    private static func addWaveform(_ samples: [UInt8], to parent: CALayer, frame: CGRect,
                                    unit: CGFloat, begin: Double, duration: Double) {
        let values = Array(samples.prefix(30))
        guard duration > 0, values.count >= 2 else { return }
        let card = CALayer()
        card.frame = frame
        card.backgroundColor = charcoal.copy(alpha: 0.94)
        card.cornerRadius = frame.height / 2
        card.borderColor = MetricIcon.reaction.counterColor
        card.borderWidth = 2 * unit
        card.opacity = 0
        parent.addSublayer(card)
        card.add(animation("opacity", values: [0, 1, 1, 0], keys: [0, 0.09, 0.88, 1],
                           begin: begin, duration: duration), forKey: "pulse")
        let keys = values.indices.map { NSNumber(value: Double($0) / Double(values.count - 1)) }
        for bar in 0..<17 {
            let line = CALayer()
            line.frame = CGRect(x: (CGFloat(bar) * 7.5 + 17) * unit, y: 9 * unit, width: 4.5 * unit, height: 46 * unit)
            line.cornerRadius = 2 * unit
            line.backgroundColor = bar == 8 ? arenaInk : MetricIcon.reaction.counterColor
            card.addSublayer(line)
            let heights = values.indices.map { index -> CGFloat in
                let sample = index + bar - 8
                guard values.indices.contains(sample) else { return 0.1 }
                let taper = 1 - CGFloat(abs(bar - 8)) * 0.07
                return max(0.1, CGFloat(values[sample]) / 255 * taper)
            }
            line.add(animation("transform.scale.y", values: heights, keys: keys, begin: begin, duration: duration),
                     forKey: "audio")
        }
    }

    private static func addCounterStep(_ icon: MetricIcon, count: Int, to parent: CALayer, frame: CGRect,
                                       unit: CGFloat, begin: Double, duration: Double, last: Bool, typeface: CGFont?) {
        let color = icon.counterColor
        let card = CALayer()
        card.frame = frame
        card.backgroundColor = charcoal.copy(alpha: 0.93)
        card.cornerRadius = frame.height / 2
        card.borderColor = color.copy(alpha: 0.86)
        card.borderWidth = 2 * unit
        card.masksToBounds = true
        card.opacity = 0
        parent.addSublayer(card)

        let badge = CALayer()
        badge.frame = CGRect(x: 8 * unit, y: 8 * unit, width: 48 * unit, height: 48 * unit)
        badge.cornerRadius = badge.bounds.height / 2
        badge.backgroundColor = color.copy(alpha: 0.20)
        card.addSublayer(badge)

        let flash = CALayer()
        flash.frame = card.bounds
        flash.backgroundColor = color
        flash.opacity = 0
        card.addSublayer(flash)

        let mark = CAShapeLayer()
        mark.frame = CGRect(x: 13 * unit, y: 13 * unit, width: 38 * unit, height: 38 * unit)
        mark.path = metricPath(icon, size: mark.bounds.width)
        mark.fillColor = nil
        mark.strokeColor = color
        mark.lineCap = .round
        mark.lineJoin = .round
        mark.lineWidth = 3.5 * unit
        card.addSublayer(mark)
        addText(String(count), to: card, x: 60, y: 0, width: 88, height: 64, size: 43, unit: unit, centered: true, typeface: typeface)

        let visibility = last
            ? animation("opacity", values: [1, 1, 0], keys: [0, NSNumber(value: 1 - min(0.13 / duration, 0.5)), 1],
                        begin: begin, duration: duration)
            : animation("opacity", values: [1, 1], keys: [0, 1], begin: begin, duration: duration)
        card.add(visibility, forKey: "step")
        let pulse = min(duration, 0.32)
        card.add(animation("transform.scale", values: [0.9, 1.07, 1], keys: [0, 0.32, 1],
                           begin: begin, duration: pulse), forKey: "pulse")
        flash.add(animation("opacity", values: [0.36, 0.21, 0], keys: [0, 0.24, 1],
                            begin: begin, duration: pulse), forKey: "flash")
    }

    static func addKillStreak(_ steps: [(time: Double, count: Int)], to parent: CALayer, canvas: CGSize, until end: Double,
                              framed: Bool = false, typeface: CGFont? = nil, style: ReelFrameStyle? = nil) {
        let unit = canvas.width / 1920
        let gold = NSColor(DesignTokens.eventsKillStreak).cgColor
        let origin = style.map { FrameLayout($0).streak } ?? CGPoint(x: 1548, y: 12)
        for index in steps.indices where steps[index].count >= 3 {
            let (begin, count) = steps[index]
            let span = (index + 1 < steps.count ? steps[index + 1].time : end) - begin
            guard span > 0 else { continue }
            let panel = CALayer()
            panel.frame = CGRect(x: (framed ? origin.x : 1664) * unit, y: framed ? origin.y * unit : canvas.height - 311 * unit,
                                 width: 212 * unit, height: 47 * unit)
            panel.backgroundColor = charcoal.copy(alpha: 0.93)
            panel.cornerRadius = 5 * unit
            panel.borderColor = gold.copy(alpha: 0.85)
            panel.borderWidth = 1.5 * unit
            panel.opacity = 0
            parent.addSublayer(panel)
            let bolt = CAShapeLayer()
            bolt.path = polygon([CGPoint(x: 28, y: 36), CGPoint(x: 16, y: 21), CGPoint(x: 24, y: 21),
                                 CGPoint(x: 21, y: 10), CGPoint(x: 35, y: 26), CGPoint(x: 27, y: 26)])
            bolt.setAffineTransform(CGAffineTransform(scaleX: unit, y: unit))
            bolt.fillColor = gold
            panel.addSublayer(bolt)
            addText("\(count) KILL STREAK", to: panel, x: 43, y: 0, width: 156, height: 47, size: 26, unit: unit, typeface: typeface)
            panel.add(animation("opacity", values: [1, 1], keys: [0, 1], begin: begin, duration: span), forKey: "streak")
            panel.add(animation("transform.scale", values: [0.84, 1.06, 1], keys: [0, 0.36, 1],
                                begin: begin, duration: min(span, 0.28)), forKey: "rise")
        }
    }

    static func addFastForward(to parent: CALayer, canvas: CGSize, begin: Double, duration: Double, framed: Bool = false,
                               typeface: CGFont? = nil, style: ReelFrameStyle? = nil) {
        let unit = canvas.width / 1920
        let cyan = NSColor(DesignTokens.eventsFastForward).cgColor
        let effect = CALayer()
        effect.frame = parent.bounds
        effect.opacity = 0
        parent.addSublayer(effect)
        effect.add(animation("opacity", values: [0, 1, 1, 0], keys: [0, 0.10, 0.90, 1],
                             begin: begin, duration: duration), forKey: "cue")

        for y in framed ? [] : [24.0, 33, 42] {
            let scanline = CALayer()
            scanline.frame = CGRect(x: 0, y: y * unit, width: canvas.width, height: unit)
            scanline.backgroundColor = cyan.copy(alpha: 0.32)
            effect.addSublayer(scanline)
        }
        let panel = CALayer()
        let origin = style.map { FrameLayout($0).speed } ?? CGPoint(x: 1316, y: 12)
        panel.frame = CGRect(x: framed ? origin.x * unit : (canvas.width - 218 * unit) / 2,
                             y: (framed ? origin.y : 98) * unit, width: 218 * unit, height: 51 * unit)
        panel.backgroundColor = charcoal.copy(alpha: 0.91)
        panel.borderColor = cyan.copy(alpha: 0.80)
        panel.borderWidth = 1.5 * unit
        panel.cornerRadius = 4 * unit
        effect.addSublayer(panel)
        for x in [14.0, 31] {
            let arrow = CAShapeLayer()
            arrow.path = polygon([CGPoint(x: x, y: 14), CGPoint(x: x + 16, y: 25.5), CGPoint(x: x, y: 37)])
            arrow.setAffineTransform(CGAffineTransform(scaleX: unit, y: unit))
            arrow.fillColor = cyan
            panel.addSublayer(arrow)
        }
        addText("FF   2×", to: panel, x: 53, y: 0, width: 60, height: 51, size: 24, unit: unit, typeface: typeface)
        let track = CALayer()
        track.frame = CGRect(x: 125 * unit, y: 23 * unit, width: 75 * unit, height: 4 * unit)
        track.backgroundColor = cyan.copy(alpha: 0.25)
        track.masksToBounds = true
        panel.addSublayer(track)
        let progress = CALayer()
        progress.frame = track.bounds
        progress.backgroundColor = cyan
        track.addSublayer(progress)
        progress.add(animation("position.x", values: [-track.bounds.midX, track.bounds.midX], keys: [0, 1],
                               begin: begin, duration: duration), forKey: "progress")
    }

    private struct Metric {
        let icon: MetricIcon
        let value: String
        let label: String
    }

    static func addLegacyPlayIntro(_ caption: ReelCaption, to parent: CALayer, canvas: CGSize, begin: Double,
                             duration: Double, fullFrame: Bool, title: String?, theme: ReelTheme) {
        let unit = canvas.width / 1920
        let headline = playHeadline(caption)
        let metrics = playMetrics(caption)
        let view = caption.perspective == .spectator ? "SPECTATING" : nil

        let layer = CALayer()
        layer.frame = fullFrame
            ? CGRect(origin: .zero, size: canvas)
            : CGRect(x: 70 * unit, y: canvas.height * 0.22, width: 1020 * unit, height: 142 * unit)
        layer.opacity = 0
        if fullFrame {
            addPlayBackdrop(to: layer, canvas: canvas, unit: unit, begin: begin, duration: duration,
                            artwork: texture(caption.kind.isObjective ? "objective-hatch" : "closing-reticle", theme: theme))
            if let logo = loadImage(theme.logo, maxPixels: 600) ?? loadImage(theme.wordmark, maxPixels: 600) {
                let mark = CALayer()
                mark.frame = CGRect(x: 126 * unit, y: 855 * unit, width: 232 * unit, height: 45 * unit)
                mark.contents = logo
                mark.contentsGravity = .resizeAspect
                layer.addSublayer(mark)
            }
            if let title {
                addText(title.uppercased(), to: layer, x: 126, y: 799, width: 1060, height: 42, size: 34, unit: unit)
            }

            if caption.kind.isObjective, let story = caption.story {
                let phrases = [" against ", " just before ", " before ", " with "]
                if let split = phrases.compactMap({ story.title.range(of: $0) }).first {
                    let action = String(story.title[..<split.lowerBound]).uppercased()
                    let outcome = story.title[split.lowerBound...].trimmingCharacters(in: .whitespaces).uppercased()
                    addText(action, to: layer, x: 122, y: 490, width: 1490, height: 165, size: 118, unit: unit)
                    addText(outcome, to: layer, x: 126, y: 416, width: 1370, height: 76, size: 60, unit: unit)
                } else {
                    addText(story.title.uppercased(), to: layer, x: 122, y: 414, width: 1510, height: 210, size: 132, unit: unit)
                }
            } else if let player = caption.player {
                addText([view, headline].compactMap { $0 }.joined(separator: "  /  "), to: layer,
                        x: 122, y: 629, width: 1200, height: 69, size: 51, unit: unit)
                addText(player.uppercased(), to: layer,
                        x: 112, y: 385, width: 1630, height: 254, size: 211, unit: unit)
            } else {
                addText(headline, to: layer,
                        x: 112, y: 407, width: 1550, height: 210, size: 159, unit: unit)
            }
            let underline = CALayer()
            underline.frame = CGRect(x: 125 * unit, y: 385 * unit, width: 161 * unit, height: 9 * unit)
            underline.backgroundColor = accent
            layer.addSublayer(underline)
            underline.add(animation("transform.scale.x", values: [0.1, 1.15, 1, 1],
                                    keys: [0, 0.29, 0.48, 1], begin: begin, duration: duration), forKey: "underline")
            addMetrics(metrics, to: layer, at: CGPoint(x: 126, y: 235), unit: unit, compact: false)
            if let rank = rankLine(caption) {
                let badge = rankBadge(caption.rankedPlayer, displayedScore: caption.matchRank?.scoreAtStart,
                                      matchLeague: caption.matchRank?.leagueAtStart, theme: theme)
                addRankBadge(badge, to: layer, x: 124, y: 169, size: 47, unit: unit)
                addLegacyRankLine(rank, delta: caption.matchRank?.delta, to: layer, x: badge == nil ? 125 : 178,
                                  y: 170, width: 1140, height: 46, size: 32, unit: unit)
            }
        } else {
            let width = layer.bounds.width
            let height = layer.bounds.height
            let background = CAShapeLayer()
            background.frame = layer.bounds
            background.path = polygon([.zero, CGPoint(x: width - 85 * unit, y: 0), CGPoint(x: width, y: height),
                                       CGPoint(x: 36 * unit, y: height)])
            background.fillColor = charcoal.copy(alpha: 0.85)
            layer.addSublayer(background)
            let strike = CAShapeLayer()
            strike.frame = layer.bounds
            strike.path = polygon([.zero, CGPoint(x: 9 * unit, y: 0), CGPoint(x: 45 * unit, y: height),
                                   CGPoint(x: 36 * unit, y: height)])
            strike.fillColor = accent
            layer.addSublayer(strike)
            let subheading = [view, title?.uppercased() ?? headline].compactMap { $0 }.joined(separator: "  /  ")
            if caption.cashoutSequence != nil, let story = caption.story {
                addText(story.title.uppercased(), to: layer, x: 58, y: 40, width: 900, height: 65, size: 48, unit: unit)
            } else if let player = caption.player {
                addText(subheading, to: layer, x: 60, y: 92, width: 482, height: 36, size: 28, unit: unit)
                addText(player.uppercased(), to: layer, x: 57, y: 33, width: 475, height: 62, size: 58, unit: unit)
            } else {
                addText(headline, to: layer, x: 58, y: 44, width: 548, height: 66, size: 53, unit: unit)
                if let title {
                    addText(title.uppercased(), to: layer, x: 60, y: 95, width: 470, height: 29, size: 24, unit: unit)
                }
            }
            if let rank = rankLine(caption) {
                let badge = rankBadge(caption.rankedPlayer, displayedScore: caption.matchRank?.scoreAtStart,
                                      matchLeague: caption.matchRank?.leagueAtStart, theme: theme)
                addRankBadge(badge, to: layer, x: 60, y: 3, size: 29, unit: unit)
                addLegacyRankLine(rank, delta: caption.matchRank?.delta, to: layer, x: badge == nil ? 60 : 96,
                                  y: 3, width: 452, height: 29, size: 25, unit: unit)
            }
            let compact = metrics.count > 3 ? metrics.filter { $0.icon != .squad } : metrics
            if caption.cashoutSequence == nil || caption.story == nil {
                addMetrics(compact, to: layer, at: CGPoint(x: 545, y: 47), unit: unit, compact: true)
            }
            layer.add(animation("transform.translation.x", values: [-65 * unit, 0, 0, 38 * unit],
                                keys: [0, 0.19, 0.76, 1], begin: begin, duration: duration), forKey: "travel")
        }
        parent.addSublayer(layer)
        layer.add(animation("opacity", values: [0, 1, 1, 0], keys: [0, 0.13, 0.78, 1],
                            begin: begin, duration: duration), forKey: "appearance")
    }

    private static func playHeadline(_ caption: ReelCaption) -> String {
        if let story = caption.story {
            if let player = caption.player, story.title.hasPrefix(player + " ") {
                return story.title.dropFirst(player.count + 1).uppercased()
            }
            return story.title.uppercased()
        }
        let count = caption.play?.eliminations ?? 0
        if caption.kind.isObjective {
            return caption.kind.caption.uppercased()
        }
        if count >= 2 {
            return "MULTIKILL"
        }
        return caption.kind.caption.uppercased()
    }

    private static func playMetrics(_ caption: ReelCaption) -> [Metric] {
        let eliminations = caption.play?.eliminations ?? (caption.kind == .elimination ? 1 : 0)
        let wipes = caption.play?.teamWipes ?? (caption.kind == .teamWipe ? 1 : 0)
        var result: [Metric] = []
        if eliminations > 0 {
            result.append(Metric(icon: .target, value: "×\(eliminations)", label: eliminations == 1 ? "ELIMINATION" : "ELIMINATIONS"))
        }
        if wipes > 0 {
            result.append(Metric(icon: .squad, value: "×\(wipes)", label: wipes == 1 ? "TEAM WIPE" : "TEAM WIPES"))
        }
        let gain = caption.play == nil ? caption.cashGain : caption.play?.teamCashGain
        if let gain {
            result.append(Metric(icon: .cash, value: "+$\(formatted(gain))", label: "TEAM GAIN"))
        }
        if let clock = caption.play?.roundSecondsRemaining {
            let time = "\(clock / 60):\(String(format: "%02d", clock % 60))"
            result.append(Metric(icon: .clock, value: time, label: "ROUND CLOCK"))
        }
        return result
    }

    private static func rankLine(_ caption: ReelCaption) -> String? {
        if let match = caption.matchRank {
            let score = match.scoreAtStart.map { "\(formatted($0)) RS AT MATCH START" }
            return [score, "FINALS.ID"].compactMap { $0 }.joined(separator: "  /  ")
        }
        guard let stats = caption.rankedPlayer else { return nil }
        var parts = ["\(formatted(stats.score)) RS"]
        if let date = stats.capturedAt {
            let stamp = date.formatted(.dateTime.day().month(.abbreviated).locale(Locale(identifier: "en_NZ")))
            parts.append("AS OF \(stamp.uppercased())")
        }
        if stats.source == .finalsID { parts.append("FINALS.ID") }
        return parts.joined(separator: "  /  ")
    }

    private static func addLegacyRankLine(_ score: String, delta: Int?, to parent: CALayer, x: CGFloat, y: CGFloat,
                                          width: CGFloat, height: CGFloat, size: CGFloat, unit: CGFloat) {
        let scoreWidth = delta == nil ? width : width * 0.56
        addText(score, to: parent, x: x, y: y, width: scoreWidth - 3, height: height, size: size, unit: unit)
        if let delta {
            addText(signedScore(delta) + " THIS MATCH", to: parent, x: x + scoreWidth + 3, y: y,
                    width: width - scoreWidth - 3, height: height, size: size, unit: unit, color: matchChangeColor(delta))
        }
    }

    private static func addPlayBackdrop(to layer: CALayer, canvas: CGSize, unit: CGFloat, begin: Double,
                                        duration: Double, artwork: CGImage?) {
        if let artwork {
            let texture = CALayer()
            texture.frame = layer.bounds
            texture.contents = artwork
            texture.contentsGravity = .resizeAspectFill
            layer.addSublayer(texture)
        }
        let shade = CAGradientLayer()
        shade.frame = layer.bounds
        shade.startPoint = CGPoint(x: 0, y: 0.42)
        shade.endPoint = CGPoint(x: 1, y: 0.55)
        shade.colors = [charcoal.copy(alpha: 0.98) ?? charcoal, charcoal.copy(alpha: 0.89) ?? charcoal,
                        charcoal.copy(alpha: 0.47) ?? charcoal]
        shade.locations = [0, 0.58, 1]
        layer.addSublayer(shade)

        let slash = CAShapeLayer()
        slash.frame = layer.bounds
        slash.path = polygon([
            CGPoint(x: 1088 * unit, y: 0), CGPoint(x: 1190 * unit, y: 0),
            CGPoint(x: 1720 * unit, y: canvas.height), CGPoint(x: 1618 * unit, y: canvas.height),
        ])
        slash.fillColor = accent.copy(alpha: 0.74)
        layer.addSublayer(slash)
        slash.add(animation("transform.translation.x", values: [390 * unit, 0, -22 * unit, -370 * unit],
                            keys: [0, 0.28, 0.75, 1], begin: begin, duration: duration), forKey: "slash")

        let contour = CGMutablePath()
        for radius in [CGFloat(233), 276, 340] {
            contour.addEllipse(in: CGRect(x: (1508 - radius) * unit, y: (552 - radius) * unit,
                                          width: radius * 2 * unit, height: radius * 2 * unit))
        }
        for segment in [([1200, 1800], 552), ([1320, 1710], 586)] {
            contour.move(to: CGPoint(x: CGFloat(segment.0[0]) * unit, y: CGFloat(segment.1) * unit))
            contour.addLine(to: CGPoint(x: CGFloat(segment.0[1]) * unit, y: CGFloat(segment.1) * unit))
        }
        let lines = CAShapeLayer()
        lines.frame = layer.bounds
        lines.path = contour
        lines.fillColor = nil
        lines.strokeColor = CGColor(gray: 0.94, alpha: 0.38)
        lines.lineWidth = 2 * unit
        layer.addSublayer(lines)
        lines.add(animation("strokeEnd", values: [0.08, 1, 1], keys: [0, 0.48, 1],
                            begin: begin, duration: duration), forKey: "contour")
    }

    private static func addMetrics(_ metrics: [Metric], to layer: CALayer, at origin: CGPoint,
                                   unit: CGFloat, compact: Bool) {
        let count = CGFloat(max(metrics.count, 1))
        let spacing = compact ? min(165, 417 / count) : min(303, 1190 / count)
        for (index, metric) in metrics.enumerated() {
            let x = origin.x + CGFloat(index) * spacing
            let y = origin.y
            let size: CGFloat = compact ? 27 : 46
            let mark = CAShapeLayer()
            mark.frame = CGRect(x: x * unit, y: (y + (compact ? 26 : 39)) * unit, width: size * unit, height: size * unit)
            mark.path = metricPath(metric.icon, size: size * unit)
            mark.strokeColor = CGColor(gray: 0.97, alpha: 1)
            mark.fillColor = nil
            mark.lineWidth = (compact ? 2.4 : 3.6) * unit
            mark.lineCap = .round
            mark.lineJoin = .round
            layer.addSublayer(mark)
            addText(metric.value, to: layer, x: x + size + 7, y: y + (compact ? 15 : 17),
                    width: spacing - size - 17, height: compact ? 48 : 73, size: compact ? 35 : 61, unit: unit)
            addText(metric.label, to: layer, x: x, y: y - 6, width: spacing - 9,
                    height: compact ? 25 : 35, size: compact ? 22 : 28, unit: unit)
        }
    }

    private static func metricPath(_ icon: MetricIcon, size: CGFloat) -> CGPath {
        let path = CGMutablePath()
        func trace(_ vertices: [CGPoint]) { path.addLines(between: vertices) }
        switch icon {
        case .target:
            path.addEllipse(in: CGRect(x: size * 0.22, y: size * 0.22, width: size * 0.56, height: size * 0.56))
            trace([CGPoint(x: size * 0.5, y: size * 0.07), CGPoint(x: size * 0.5, y: size * 0.36)])
            trace([CGPoint(x: size * 0.5, y: size * 0.64), CGPoint(x: size * 0.5, y: size * 0.93)])
            trace([CGPoint(x: size * 0.07, y: size * 0.5), CGPoint(x: size * 0.36, y: size * 0.5)])
            trace([CGPoint(x: size * 0.64, y: size * 0.5), CGPoint(x: size * 0.93, y: size * 0.5)])
        case .squad:
            for x in [CGFloat(0.24), 0.76] {
                path.addEllipse(in: CGRect(x: size * (x - 0.12), y: size * 0.58, width: size * 0.24, height: size * 0.24))
                trace([CGPoint(x: size * (x - 0.18), y: size * 0.48), CGPoint(x: size * x, y: size * 0.19),
                       CGPoint(x: size * (x + 0.18), y: size * 0.48)])
            }
        case .assist:
            trace([CGPoint(x: size * 0.11, y: size * 0.52), CGPoint(x: size * 0.33, y: size * 0.24),
                   CGPoint(x: size * 0.64, y: size * 0.72)])
            trace([CGPoint(x: size * 0.44, y: size * 0.33), CGPoint(x: size * 0.60, y: size * 0.15),
                   CGPoint(x: size * 0.93, y: size * 0.68)])
        case .cash:
            path.addRoundedRect(in: CGRect(x: size * 0.07, y: size * 0.26, width: size * 0.86, height: size * 0.49),
                                cornerWidth: size * 0.06, cornerHeight: size * 0.06)
            path.addEllipse(in: CGRect(x: size * 0.39, y: size * 0.38, width: size * 0.22, height: size * 0.22))
        case .clock:
            path.addEllipse(in: CGRect(x: size * 0.10, y: size * 0.10, width: size * 0.80, height: size * 0.80))
            trace([CGPoint(x: size * 0.5, y: size * 0.74), CGPoint(x: size * 0.5, y: size * 0.5),
                   CGPoint(x: size * 0.67, y: size * 0.38)])
        case .revive:
            trace([CGPoint(x: size * 0.11, y: size * 0.50), CGPoint(x: size * 0.89, y: size * 0.50)])
            trace([CGPoint(x: size * 0.50, y: size * 0.11), CGPoint(x: size * 0.50, y: size * 0.89)])
        case .reaction:
            for (index, height) in [0.25, 0.6, 0.95, 0.5, 0.3].enumerated() {
                let x = size * (0.1 + CGFloat(index) * 0.2)
                let half = CGFloat(height) * size / 2
                trace([CGPoint(x: x, y: size / 2 - half), CGPoint(x: x, y: size / 2 + half)])
            }
        case .laugh:
            path.addEllipse(in: CGRect(x: size * 0.08, y: size * 0.08, width: size * 0.84, height: size * 0.84))
            for x in [CGFloat(0.34), 0.66] {
                trace([CGPoint(x: size * (x - 0.09), y: size * 0.58), CGPoint(x: size * x, y: size * 0.68),
                       CGPoint(x: size * (x + 0.09), y: size * 0.58)])
            }
            trace([CGPoint(x: size * 0.28, y: size * 0.44), CGPoint(x: size * 0.72, y: size * 0.44)])
            path.move(to: CGPoint(x: size * 0.28, y: size * 0.44))
            path.addQuadCurve(to: CGPoint(x: size * 0.72, y: size * 0.44), control: CGPoint(x: size * 0.50, y: size * 0.04))
        case .frown:
            path.addEllipse(in: CGRect(x: size * 0.08, y: size * 0.08, width: size * 0.84, height: size * 0.84))
            trace([CGPoint(x: size * 0.25, y: size * 0.70), CGPoint(x: size * 0.42, y: size * 0.60)])
            trace([CGPoint(x: size * 0.75, y: size * 0.70), CGPoint(x: size * 0.58, y: size * 0.60)])
            path.move(to: CGPoint(x: size * 0.30, y: size * 0.27))
            path.addQuadCurve(to: CGPoint(x: size * 0.70, y: size * 0.27), control: CGPoint(x: size * 0.50, y: size * 0.55))
        }
        return path
    }

    private static func addText(_ text: String, to panel: CALayer, x: CGFloat, y: CGFloat, width: CGFloat,
                                height: CGFloat, size: CGFloat, unit: CGFloat, centered: Bool = false, color: CGColor? = nil,
                                typeface: CGFont? = nil) {
        let label = CALayer()
        label.frame = CGRect(x: x * unit, y: y * unit, width: width * unit, height: height * unit)
        label.contents = textImage(text, pointSize: size * unit, size: label.bounds.size, centered: centered, color: color, typeface: typeface)
        panel.addSublayer(label)
    }

    private static func formatted(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_NZ")))
    }

    static func cornerGlyph(_ theme: ReelTheme) -> CGImage? {
        loadImage(theme.glyph, maxPixels: 180)
    }

    private struct FrameLayout {
        let style: ReelFrameStyle
        let gameplay: CGRect
        let brand: CGRect
        let map: CGRect
        let player: CGRect
        let rank: CGRect
        let headline: CGRect
        let reply: CGRect
        let streak: CGPoint
        let speed: CGPoint

        var light: Bool { style == .contactSheet }
        var ink: CGColor { light ? NSColor(DesignTokens.afterimageInk).cgColor : arenaInk }
        var muted: CGColor { light ? NSColor(DesignTokens.afterimageSecondaryText).cgColor : arenaMuted }
        var tint: CGColor {
            if light { return NSColor(DesignTokens.afterimageAccent).cgColor }
            return style == .replayDesk ? NSColor(DesignTokens.eventsCashoutSteal).cgColor : accent
        }

        init(_ style: ReelFrameStyle) {
            self.style = style
            switch style {
            case .sideline:
                gameplay = CGRect(x: 54, y: 211, width: 1332, height: 749.25)
                brand = CGRect(x: 45, y: 1000, width: 214, height: 49)
                map = CGRect(x: 1428, y: 956, width: 427, height: 97)
                player = CGRect(x: 1428, y: 476, width: 420, height: 414)
                rank = CGRect(x: 1428, y: 357, width: 420, height: 105)
                headline = CGRect(x: 61, y: 110, width: 1110, height: 78)
                reply = CGRect(x: 1428, y: 118, width: 420, height: 145)
                streak = CGPoint(x: 298, y: 23)
                speed = CGPoint(x: 61, y: 23)
            case .scorebar:
                gameplay = CGRect(x: 180, y: 155, width: 1560, height: 877.5)
                brand = CGRect(x: 43, y: 950, width: 74, height: 74)
                map = CGRect(x: 29, y: 795, width: 130, height: 124)
                player = CGRect(x: 33, y: 53, width: 689, height: 94)
                rank = CGRect(x: 767, y: 54, width: 459, height: 92)
                headline = CGRect(x: 37, y: 13, width: 693, height: 38)
                reply = CGRect(x: 1262, y: 19, width: 607, height: 119)
                streak = CGPoint(x: 1001, y: 5)
                speed = CGPoint(x: 762, y: 5)
            case .contactSheet:
                gameplay = CGRect(x: 66, y: 167, width: 1200, height: 675)
                brand = CGRect(x: 65, y: 998, width: 207, height: 48)
                map = CGRect(x: 1317, y: 677, width: 533, height: 184)
                player = CGRect(x: 1317, y: 334, width: 533, height: 314)
                rank = CGRect(x: 1317, y: 217, width: 533, height: 96)
                headline = CGRect(x: 64, y: 872, width: 1171, height: 102)
                reply = CGRect(x: 1317, y: 36, width: 533, height: 142)
                streak = CGPoint(x: 301, y: 23)
                speed = CGPoint(x: 66, y: 23)
            case .replayDesk:
                gameplay = CGRect(x: 437, y: 207, width: 1432, height: 805.5)
                brand = CGRect(x: 45, y: 943, width: 211, height: 54)
                map = CGRect(x: 45, y: 267, width: 325, height: 165)
                player = CGRect(x: 45, y: 461, width: 325, height: 427)
                rank = CGRect(x: 45, y: 135, width: 325, height: 104)
                headline = CGRect(x: 443, y: 112, width: 557, height: 63)
                reply = CGRect(x: 1460, y: 25, width: 409, height: 112)
                streak = CGPoint(x: 901, y: 9)
                speed = CGPoint(x: 666, y: 9)
            }
        }

        func counter(_ slot: Int) -> CGPoint {
            let index = CGFloat(slot)
            return switch style {
            case .sideline: CGPoint(x: 1254 - index * 112, y: 65)
            case .scorebar: CGPoint(x: 42, y: 475 - index * 57)
            case .contactSheet: CGPoint(x: 1160 - index * 112, y: 71)
            case .replayDesk: CGPoint(x: 1363 - index * 112, y: 145)
            }
        }
    }

    static func gameplayFrame(_ canvas: CGSize, legacy: Bool = false, style: ReelFrameStyle? = nil) -> CGRect {
        if let style {
            return FrameLayout(style).gameplay.applying(CGAffineTransform(scaleX: canvas.width / 1920, y: canvas.height / 1080))
        }
        if legacy {
            return CGRect(x: canvas.width * 0.08, y: canvas.height * 0.13, width: canvas.width * 0.84, height: canvas.height * 0.84)
        }
        return CGRect(x: canvas.width * 0.033, y: canvas.height * 0.134, width: canvas.width * 0.738, height: canvas.height * 0.738)
    }

    static func frameTransitionLayer(in parent: CALayer, canvas: CGSize, style: ReelFrameStyle? = nil) -> CALayer {
        let layer = CALayer()
        layer.frame = parent.bounds
        layer.mask = frameMask(canvas, style: style)
        parent.addSublayer(layer)
        return layer
    }

    private static func arenaShade(in parent: CALayer, slate: Bool = false) {
        let shade = CAGradientLayer()
        shade.frame = parent.bounds
        shade.startPoint = slate ? CGPoint(x: 0.14, y: 0.35) : CGPoint(x: 0.48, y: 0.05)
        shade.endPoint = slate ? CGPoint(x: 1, y: 0.8) : CGPoint(x: 0.9, y: 1)
        shade.colors = [
            arenaBase.copy(alpha: 0.99) ?? arenaBase,
            arenaBase.copy(alpha: slate ? 0.88 : 0.69) ?? arenaBase,
            arenaBase.copy(alpha: slate ? 0.42 : 0.26) ?? arenaBase,
        ]
        shade.locations = [0, 0.56, 1]
        parent.addSublayer(shade)
    }

    private static func arenaSlash(in parent: CALayer, frame: CGRect, lean: CGFloat, tint: CGColor,
                                   texture image: CGImage? = nil) {
        let layer = CALayer()
        layer.frame = frame
        layer.backgroundColor = tint
        layer.contents = image
        layer.contentsGravity = .resizeAspectFill
        let mask = CAShapeLayer()
        mask.frame = layer.bounds
        mask.path = polygon([CGPoint(x: 0, y: 0), CGPoint(x: frame.width - lean, y: 0),
                             CGPoint(x: frame.width, y: frame.height), CGPoint(x: lean, y: frame.height)])
        layer.mask = mask
        parent.addSublayer(layer)
    }

    private static func arenaRule(in parent: CALayer, x: CGFloat, y: CGFloat, width: CGFloat,
                                  unit: CGFloat, tint: CGColor) {
        let rule = CALayer()
        rule.frame = CGRect(x: x * unit, y: y * unit, width: width * unit, height: unit)
        rule.backgroundColor = tint
        parent.addSublayer(rule)
    }

    static func addFrame(to parent: CALayer, canvas: CGSize, theme: ReelTheme, type: Typography,
                         style: ReelFrameStyle? = nil) -> CALayer {
        let unit = canvas.width / 1920
        let frame = gameplayFrame(canvas, style: style)
        let layout = style.map(FrameLayout.init)
        let shell = frameTransitionLayer(in: parent, canvas: canvas, style: style)
        shell.backgroundColor = arenaBase
        let backdrops = CALayer()
        backdrops.frame = shell.bounds
        shell.addSublayer(backdrops)
        if let layout {
            decorateFrame(layout, in: shell, theme: theme, unit: unit)
        } else {
            arenaShade(in: shell)
            let print = CALayer()
            print.frame = shell.bounds
            print.opacity = 0.34
            arenaSlash(in: print, frame: CGRect(x: 1130 * unit, y: 0, width: 782 * unit, height: canvas.height),
                        lean: 487 * unit, tint: accent, texture: texture("impact-halftone", theme: theme))
            shell.addSublayer(print)
            let floor = CAGradientLayer()
            floor.frame = shell.bounds
            floor.colors = [arenaBase, arenaBase.copy(alpha: 0.83) ?? arenaBase, arenaBase.copy(alpha: 0) ?? arenaBase]
            floor.locations = [0, 0.20, 0.64]
            shell.addSublayer(floor)
        }

        let cast = CALayer()
        cast.frame = frame
        cast.shadowPath = CGPath(rect: cast.bounds.insetBy(dx: -10 * unit, dy: -6 * unit), transform: nil)
        cast.shadowColor = CGColor(gray: 0, alpha: 1)
        cast.shadowOpacity = 0.94
        cast.shadowRadius = 34 * unit
        cast.shadowOffset = CGSize(width: 14 * unit, height: -13 * unit)
        shell.addSublayer(cast)

        let trim = CAShapeLayer()
        trim.frame = shell.bounds
        trim.path = CGPath(rect: frame.insetBy(dx: -2 * unit, dy: -2 * unit), transform: nil)
        trim.fillColor = nil
        trim.strokeColor = (layout?.muted ?? arenaInk).copy(alpha: 0.64)
        trim.lineWidth = 2 * unit
        shell.addSublayer(trim)

        // Long corner shoes pick up the same red slant as the opener and the cut.
        for (x, y) in [(frame.minX, frame.maxY), (frame.maxX - 98 * unit, frame.minY - 7 * unit)] {
            arenaSlash(in: shell, frame: CGRect(x: x, y: y, width: 98 * unit, height: 7 * unit),
                        lean: 10 * unit, tint: layout?.tint ?? accent)
        }
        let wordmark = CALayer()
        let brand = layout?.brand ?? CGRect(x: 63, y: 978, width: 231, height: 53)
        wordmark.frame = brand.applying(CGAffineTransform(scaleX: unit, y: unit))
        wordmark.contentsGravity = .resizeAspect
        if layout?.light == true {
            let label = frameBox(brand.insetBy(dx: -9, dy: -5), in: shell, unit: unit, fill: arenaBase)
            label.cornerRadius = 3 * unit
        }
        let official = style == .scorebar ? cornerGlyph(theme) : loadImage(theme.wordmark, maxPixels: 600)
        wordmark.contents = loadImage(theme.logo, maxPixels: 600) ?? official
        if wordmark.contents == nil {
            addText(style == .scorebar ? "H" : "HIGHLIGHTER", to: wordmark, x: 0, y: 0, width: brand.width, height: brand.height, size: 48, unit: unit,
                    color: arenaInk, typeface: type.italic)
        }
        shell.addSublayer(wordmark)
        if style == nil || style == .sideline || style == .contactSheet {
            arenaRule(in: shell, x: 285, y: brand.midY, width: 990, unit: unit, tint: (layout?.muted ?? arenaInk).copy(alpha: 0.30) ?? arenaInk)
        }
        let versionX: CGFloat = style == .scorebar ? 1810 : 45
        addText("v\(HighlighterVersion.current)", to: shell, x: versionX, y: 10, width: 74, height: 18, size: 15,
                unit: unit, color: layout?.muted ?? arenaMuted, typeface: type.upright)
        return backdrops
    }

    @discardableResult
    private static func frameBox(_ box: CGRect, in parent: CALayer, unit: CGFloat, fill: CGColor? = nil,
                                 image: CGImage? = nil) -> CALayer {
        let layer = CALayer()
        layer.frame = box.applying(CGAffineTransform(scaleX: unit, y: unit))
        layer.backgroundColor = fill
        layer.contents = image
        layer.contentsGravity = .resizeAspectFill
        parent.addSublayer(layer)
        return layer
    }

    private static func decorateFrame(_ layout: FrameLayout, in shell: CALayer, theme: ReelTheme, unit: CGFloat) {
        let print = texture("impact-halftone", theme: theme)
        switch layout.style {
        case .sideline:
            arenaShade(in: shell)
            let rail = frameBox(CGRect(x: 1399, y: 0, width: 521, height: 1080), in: shell, unit: unit, fill: arenaBase.copy(alpha: 0.70))
            arenaSlash(in: rail, frame: CGRect(x: 105 * unit, y: 0, width: 459 * unit, height: 1080 * unit),
                       lean: 245 * unit, tint: accent.copy(alpha: 0.52) ?? accent, texture: print)
        case .scorebar:
            arenaShade(in: shell, slate: true)
            let footer = frameBox(CGRect(x: 0, y: 0, width: 1920, height: 151), in: shell, unit: unit, fill: arenaBase)
            arenaSlash(in: footer, frame: CGRect(x: -45 * unit, y: 0, width: 776 * unit, height: 151 * unit),
                       lean: 64 * unit, tint: NSColor(DesignTokens.afterimageAccent).cgColor, texture: print)
            arenaRule(in: shell, x: 0, y: 151, width: 1920, unit: unit, tint: accent)
        case .contactSheet:
            let paper = NSColor(DesignTokens.afterimageBackground).cgColor
            frameBox(CGRect(x: 0, y: 0, width: 1920, height: 1080), in: shell, unit: unit, fill: paper.copy(alpha: 0.95))
            let printLayer = CALayer()
            printLayer.frame = shell.bounds
            printLayer.opacity = 0.18
            shell.addSublayer(printLayer)
            arenaSlash(in: printLayer, frame: CGRect(x: 1360 * unit, y: 0, width: 610 * unit, height: 1080 * unit),
                       lean: 150 * unit, tint: layout.tint, texture: print)
            arenaRule(in: shell, x: 66, y: 111, width: 1200, unit: unit, tint: layout.muted.copy(alpha: 0.55) ?? layout.muted)
        case .replayDesk:
            arenaShade(in: shell, slate: true)
            frameBox(CGRect(x: 0, y: 0, width: 396, height: 1080), in: shell, unit: unit, fill: arenaBase.copy(alpha: 0.92))
            arenaSlash(in: shell, frame: CGRect(x: -22 * unit, y: 1049 * unit, width: 414 * unit, height: 31 * unit),
                       lean: 18 * unit, tint: accent, texture: print)
            arenaRule(in: shell, x: 45, y: 922, width: 325, unit: unit, tint: arenaInk.copy(alpha: 0.21) ?? arenaInk)
        }
    }

    static func addArenaOpening(_ title: String, detail: String, stats: [(value: Int, label: String)],
                                arena: ReelArena?, still: CGImage?, backdrop: CGImage?, players: [MontagePlayerCard], to parent: CALayer,
                                canvas: CGSize, duration: Double, theme: ReelTheme, type: Typography, style: ReelFrameStyle? = nil) {
        let unit = canvas.width / 1920
        let layout = style.map(FrameLayout.init)
        let tint = layout?.tint ?? accent
        let ink = layout?.ink ?? arenaInk
        let muted = layout?.muted ?? arenaMuted
        let card = CALayer()
        card.frame = parent.bounds
        card.backgroundColor = arenaBase
        card.contents = backdrop
        card.contentsGravity = .resizeAspectFill
        card.masksToBounds = true
        card.opacity = 0
        parent.addSublayer(card)
        arenaShade(in: card, slate: true)
        if layout?.light == true {
            frameBox(CGRect(x: 0, y: 0, width: 1017, height: 1080), in: card, unit: unit,
                     fill: NSColor(DesignTokens.afterimageBackground).cgColor)
            frameBox(CGRect(x: 92, y: 802, width: 290, height: 76), in: card, unit: unit, fill: arenaBase)
        }

        let graphic = CALayer()
        graphic.frame = card.bounds
        graphic.opacity = 0.64
        card.addSublayer(graphic)
        arenaSlash(in: graphic, frame: CGRect(x: 910 * unit, y: 0, width: 922 * unit, height: canvas.height),
                    lean: 422 * unit, tint: tint, texture: texture("impact-halftone", theme: theme))
        let grid = CALayer()
        grid.frame = card.bounds
        grid.contents = texture("opening-grid", theme: theme)
        grid.contentsGravity = .resizeAspectFill
        grid.opacity = 0.16
        card.addSublayer(grid)

        let width: CGFloat = still == nil ? 1570 : 856
        let panel = CALayer()
        panel.frame = CGRect(x: 102 * unit, y: 210 * unit, width: width * unit, height: 678 * unit)
        card.addSublayer(panel)

        let logo = CALayer()
        logo.frame = CGRect(x: 0, y: 600 * unit, width: 266 * unit, height: 58 * unit)
        logo.contents = loadImage(theme.logo, maxPixels: 600) ?? loadImage(theme.wordmark, maxPixels: 600)
        logo.contentsGravity = .resizeAspect
        if logo.contents == nil {
            addText("HIGHLIGHTER", to: logo, x: 0, y: 0, width: 266, height: 58, size: 57, unit: unit,
                    color: arenaInk, typeface: type.italic)
        }
        panel.addSublayer(logo)

        let headerRule = CALayer()
        headerRule.frame = CGRect(x: 0, y: 567 * unit, width: width * unit, height: 1.5 * unit)
        headerRule.backgroundColor = ink.copy(alpha: 0.25)
        panel.addSublayer(headerRule)

        let blade = CAShapeLayer()
        blade.frame = panel.bounds
        blade.path = polygon([CGPoint(x: 0, y: 507 * unit), CGPoint(x: 78 * unit, y: 507 * unit),
                              CGPoint(x: 66 * unit, y: 493 * unit), CGPoint(x: 0, y: 493 * unit)])
        blade.fillColor = tint
        panel.addSublayer(blade)

        let words = title.uppercased().split(whereSeparator: \.isWhitespace)
        let lines = openingLines(words, in: width, typeface: type.italic)
        for (row, line) in lines.enumerated() {
            addText(line, to: panel, x: 0, y: 357 - CGFloat(row) * 112, width: width, height: 151,
                    size: 135, unit: unit, color: ink, typeface: type.italic)
        }
        if !detail.isEmpty {
            addText(detail.uppercased(), to: panel, x: 3, y: 170, width: width - 7, height: 48,
                    size: 40, unit: unit, color: muted, typeface: type.upright)
        }

        for (index, stat) in stats.prefix(3).enumerated() {
            let x = CGFloat(index) * 196
            let rule = CALayer()
            rule.frame = CGRect(x: (x + 3) * unit, y: 143 * unit, width: 162 * unit, height: 2 * unit)
            rule.backgroundColor = (index == 0 ? tint : ink.copy(alpha: 0.36))
            panel.addSublayer(rule)
            addText(formatted(stat.value), to: panel, x: x + 2, y: 54, width: 163, height: 78, size: 69, unit: unit,
                    color: ink, typeface: type.italic)
            addText(stat.label, to: panel, x: x + 3, y: 22, width: 163, height: 30, size: 29, unit: unit,
                    color: muted, typeface: type.upright)
        }
        if let still {
            addOpeningShot(still, arena: arena, to: card, unit: unit, type: type)
        }
        if !players.isEmpty {
            addOpeningCast(players, to: card, unit: unit, theme: theme,
                           type: type, duration: duration)
        }

        panel.add(animation("transform.translation.x", values: [-42 * unit, 0], keys: [0, 1],
                            begin: 0, duration: min(0.22, duration)), forKey: "entry")
        graphic.add(animation("transform.translation.x", values: [118 * unit, 0], keys: [0, 1],
                              begin: 0, duration: min(0.27, duration)), forKey: "entry")
        card.add(animation("opacity", values: [1, 1], keys: [0, 1], begin: 0, duration: duration), forKey: "card")
    }

    private static func addOpeningCast(_ players: [MontagePlayerCard], to card: CALayer, unit: CGFloat,
                                       theme: ReelTheme, type: Typography, duration: Double) {
        let cast = CALayer()
        cast.frame = CGRect(x: 1017 * unit, y: 79 * unit, width: 825 * unit, height: 158 * unit)
        card.addSublayer(cast)
        let label = players.count > 3 ? "FEATURING  ·  \(players.count) PLAYERS" : "FEATURING"
        addText(label, to: cast, x: 0, y: 124, width: 825, height: 36, size: 28, unit: unit,
                color: arenaInk, typeface: type.upright)
        arenaRule(in: cast, x: 0, y: 116, width: 825, unit: unit, tint: arenaInk.copy(alpha: 0.45) ?? arenaInk)
        for (index, player) in players.prefix(3).enumerated() {
            let line = CALayer()
            let width: CGFloat = players.count == 1 ? 476 : players.count == 2 ? 378 : 260
            line.frame = CGRect(x: CGFloat(index) * (width + 22) * unit, y: 0, width: width * unit, height: 106 * unit)
            cast.addSublayer(line)
            let pictured = addDiscordAvatar(player.discord?.avatarPNG, to: line, x: 0, y: 23, size: 69, unit: unit)
            let labelX: CGFloat = pictured ? 82 : 0
            let score = player.matchRank?.scoreAtStart ?? player.rank?.score
            let badge = rankBadge(player.rank, displayedScore: score, matchLeague: player.matchRank?.leagueAtStart, theme: theme)
            let available = width - labelX
            addText(player.name, to: line, x: labelX, y: 59, width: available, height: 45, size: 43,
                    unit: unit, color: arenaInk, typeface: type.italic)
            if let profile = player.discord {
                addText(profile.displayName, to: line, x: labelX + 1, y: 33, width: available, height: 26, size: 23,
                        unit: unit, color: arenaMuted, typeface: type.upright)
            }
            addRankBadge(badge, to: line, x: labelX, y: 3, size: 31, unit: unit)
            if let score {
                let offset: CGFloat = badge == nil ? 1 : 35
                addText("\(formatted(score)) RS", to: line, x: labelX + offset, y: 6, width: available - offset, height: 29, size: 25,
                        unit: unit, color: arenaInk, typeface: type.upright)
            }
        }
        let reveal = min(0.22, duration)
        cast.add(animation("transform.translation.y", values: [-22 * unit, -2 * unit, 0], keys: [0, 0.66, 1],
                           begin: 0, duration: reveal), forKey: "entry")
    }

    private static func openingLines(_ words: [Substring], in width: CGFloat, typeface: CGFont?) -> [String] {
        let full = words.joined(separator: " ")
        guard words.count > 1 else { return [full] }
        let font = typeface.map { CTFontCreateWithGraphicsFont($0, 135, nil, nil) }
            ?? CTFontCreateWithName("HelveticaNeue-CondensedBlack" as CFString, 135, nil)
        func measure(_ text: String) -> CGFloat {
            let label = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(label), nil, nil, nil)
        }
        if measure(full) <= width { return [full] }
        let breaks = (1..<words.count).map { index in
            [words[..<index].joined(separator: " "), words[index...].joined(separator: " ")]
        }
        return breaks.min { left, right in
            (left.map(measure).max() ?? 0) < (right.map(measure).max() ?? 0)
        } ?? [full]
    }

    private static func addOpeningShot(_ still: CGImage, arena: ReelArena?, to card: CALayer,
                                       unit: CGFloat, type: Typography) {
        let shot = CALayer()
        shot.frame = CGRect(x: 1017 * unit, y: 264 * unit, width: 825 * unit, height: 562 * unit)
        card.addSublayer(shot)
        let picture = CALayer()
        picture.frame = CGRect(x: 0, y: 58 * unit, width: 825 * unit, height: 504 * unit)
        picture.contents = still
        picture.contentsGravity = .resizeAspectFill
        picture.masksToBounds = true
        let face = CAShapeLayer()
        face.frame = picture.bounds
        let cut = polygon([CGPoint(x: 0, y: 0), CGPoint(x: 783 * unit, y: 0),
                           CGPoint(x: 825 * unit, y: 45 * unit), CGPoint(x: 825 * unit, y: 504 * unit),
                           CGPoint(x: 45 * unit, y: 504 * unit), CGPoint(x: 0, y: 459 * unit)])
        face.path = cut
        picture.mask = face
        let shadow = CALayer()
        shadow.frame = picture.frame
        shadow.shadowPath = cut
        shadow.shadowOpacity = 0.91
        shadow.shadowRadius = 37 * unit
        shadow.shadowOffset = CGSize(width: 17 * unit, height: -18 * unit)
        shot.addSublayer(shadow)
        shot.addSublayer(picture)

        let rim = CAShapeLayer()
        rim.frame = picture.frame
        rim.path = cut
        rim.fillColor = nil
        rim.strokeColor = arenaInk.copy(alpha: 0.55)
        rim.lineWidth = 2 * unit
        shot.addSublayer(rim)

        let corner = CAShapeLayer()
        corner.frame = picture.frame
        corner.path = polygon([CGPoint(x: 0, y: 460 * unit), CGPoint(x: 45 * unit, y: 504 * unit),
                               CGPoint(x: 103 * unit, y: 504 * unit), CGPoint(x: 44 * unit, y: 445 * unit)])
        corner.fillColor = accent
        shot.addSublayer(corner)

        if let arena {
            let mode = arena.mode == "THE FINALS" ? nil : arena.mode
            let tag = [arena.map, mode].compactMap { $0 }.joined(separator: "   /   ")
            addText(tag.uppercased(), to: shot, x: 0, y: 3, width: 735, height: 45, size: 33, unit: unit,
                    color: arenaInk, typeface: type.upright)
        }
        shot.add(animation("transform.translation.x", values: [56 * unit, -2 * unit, 0], keys: [0, 0.77, 1],
                           begin: 0, duration: 0.29), forKey: "entry")
        shot.add(animation("opacity", values: [0.20, 1, 1], keys: [0, 0.16, 1], begin: 0,
                           duration: DailyMontageRequest.openingSeconds), forKey: "reveal")
    }

    static func addReelFinish(to parent: CALayer, ending: Double, fade: Double) {
        guard fade > 0 else { return }
        let layer = CALayer()
        layer.frame = parent.bounds
        layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        layer.opacity = 0
        parent.addSublayer(layer)
        layer.add(animation("opacity", values: [0, 0.90], keys: [0, 1], begin: ending - fade, duration: fade), forKey: "finish")
    }

    static func arenaBackdrop(_ artwork: URL?, thumbnail: Data?, still: CGImage?) -> CGImage? {
        let source = loadImage(artwork, maxPixels: 1000) ?? thumbnail
            .flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
            .flatMap { decodedImage($0, maxPixels: 960) } ?? still
        guard let source else { return nil }
        let image = CIImage(cgImage: source)
        let blur = image.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.62])
            .clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 5.0])
            .cropped(to: image.extent)
        return CIContext().createCGImage(blur, from: image.extent) ?? source
    }

    static func addArenaBackdrop(_ image: CGImage, to parent: CALayer, begin: Double, duration: Double) {
        guard duration > 0 else { return }
        let layer = CALayer()
        layer.frame = parent.bounds.offsetBy(dx: parent.bounds.width * 0.15, dy: parent.bounds.height * 0.025)
            .insetBy(dx: -parent.bounds.width * 0.18, dy: -parent.bounds.height * 0.12)
        layer.contents = image
        layer.contentsGravity = .resizeAspectFill
        layer.opacity = 0
        parent.addSublayer(layer)
        layer.add(animation("opacity", values: [1, 1], keys: [0, 1], begin: begin, duration: duration), forKey: "arena")
        layer.add(animation("transform.scale", values: [1, 1.07], keys: [0, 1], begin: begin, duration: duration), forKey: "drift")
    }

    static func addArenaLabel(_ arena: ReelArena, to parent: CALayer, canvas: CGSize, begin: Double, duration: Double,
                              type: Typography, style: ReelFrameStyle? = nil, artwork: URL? = nil) {
        let mode = arena.mode == "THE FINALS" ? nil : arena.mode
        guard duration > 0, let title = arena.map ?? mode else { return }
        let unit = canvas.width / 1920
        if let style {
            let layout = FrameLayout(style)
            let poster = style == .contactSheet || style == .replayDesk
            let image = poster ? loadImage(artwork, maxPixels: 650) : nil
            let header = frameBox(layout.map, in: parent, unit: unit, fill: poster ? arenaBase : nil, image: image)
            header.masksToBounds = true
            header.opacity = 0
            if poster {
                let height: CGFloat = 72
                frameBox(CGRect(x: 0, y: 0, width: layout.map.width, height: height), in: header, unit: unit,
                         fill: arenaBase.copy(alpha: 0.92))
                addText(title.uppercased(), to: header, x: 15, y: 30, width: layout.map.width - 30, height: 34,
                        size: 36, unit: unit, color: arenaInk, typeface: type.italic)
                if let mode, arena.map != nil {
                    addText(mode.uppercased(), to: header, x: 16, y: 8, width: layout.map.width - 32, height: 21,
                            size: 19, unit: unit, color: NSColor(DesignTokens.eventsCashoutSteal).cgColor, typeface: type.upright)
                }
            } else {
                let compact = style == .scorebar
                let height: CGFloat = compact ? 71 : 54
                addText(title.uppercased(), to: header, x: 0, y: arena.map != nil && mode != nil ? 29 : 13,
                        width: layout.map.width, height: height, size: compact ? 27 : 53, unit: unit,
                        centered: compact, color: layout.ink, typeface: type.italic)
                if let mode, arena.map != nil {
                    addText(mode.uppercased(), to: header, x: 0, y: 3, width: layout.map.width, height: 24,
                            size: compact ? 19 : 22, unit: unit, centered: compact, color: layout.tint, typeface: type.upright)
                }
            }
            header.add(animation("opacity", values: [1, 1], keys: [0, 1], begin: begin, duration: duration), forKey: "arena")
            return
        }
        let strip = CALayer()
        strip.frame = CGRect(x: arenaRailX * unit, y: 957 * unit, width: arenaRailWidth * unit, height: 98 * unit)
        strip.opacity = 0
        parent.addSublayer(strip)

        strip.shadowColor = CGColor(gray: 0, alpha: 1)
        strip.shadowOpacity = 0.85
        strip.shadowRadius = 11 * unit
        strip.shadowOffset = CGSize(width: 1 * unit, height: -3 * unit)
        addText(title.uppercased(), to: strip, x: 0, y: arena.map != nil && mode != nil ? 29 : 15, width: arenaRailWidth,
                height: 62, size: 55, unit: unit, color: arenaInk, typeface: type.italic)
        if let mode, arena.map != nil {
            addText(mode.uppercased(), to: strip, x: 2, y: 8, width: arenaRailWidth, height: 27, size: 22, unit: unit,
                    color: arenaMuted, typeface: type.upright)
        }
        strip.add(animation("opacity", values: [1, 1], keys: [0, 1], begin: begin, duration: duration), forKey: "arena")
    }

    static func addArenaTransitions(to parent: CALayer, canvas: CGSize, ranges: [CMTimeRange], theme: ReelTheme,
                                    style: ReelFrameStyle? = nil) {
        let unit = canvas.width / 1920
        let halftone = texture("impact-halftone", theme: theme)
        let tint = style.map { FrameLayout($0).tint } ?? accent
        for range in ranges {
            let sweep = CALayer()
            sweep.frame = CGRect(x: 0, y: 0, width: 695 * unit, height: canvas.height)
            sweep.opacity = 0
            parent.addSublayer(sweep)
            arenaSlash(in: sweep, frame: CGRect(x: 0, y: 0, width: 616 * unit, height: canvas.height),
                        lean: 440 * unit, tint: arenaBase)
            arenaSlash(in: sweep, frame: CGRect(x: 53 * unit, y: 0, width: 581 * unit, height: canvas.height),
                        lean: 440 * unit, tint: tint, texture: halftone)
            arenaSlash(in: sweep, frame: CGRect(x: 183 * unit, y: 0, width: 448 * unit, height: canvas.height),
                        lean: 440 * unit, tint: arenaInk)
            sweep.add(animation("transform.translation.x", values: [-645 * unit, -265 * unit, canvas.width + 36 * unit],
                                keys: [0, 0.22, 1], begin: range.start.seconds, duration: range.duration.seconds), forKey: "sweep")
            sweep.add(animation("opacity", values: [0, 0.93, 0.93, 0], keys: [0, 0.14, 0.8, 1],
                                begin: range.start.seconds, duration: range.duration.seconds), forKey: "reveal")
        }
    }

    static func addFrameEntry(to parent: CALayer, canvas: CGSize, begin: Double, duration: Double,
                              style: ReelFrameStyle? = nil) {
        let span = min(0.56, duration)
        guard span > 0 else { return }
        let frame = gameplayFrame(canvas, style: style)
        let unit = canvas.width / 1920
        let tint = style.map { FrameLayout($0).tint } ?? accent
        let low = frame.minY - 96 * unit
        let high = frame.maxY + 96 * unit
        for (x, start, end) in [(frame.minX - 10 * unit, low, high), (frame.maxX + 10 * unit, high, low)] {
            let streak = CAGradientLayer()
            streak.bounds = CGRect(x: 0, y: 0, width: 6 * unit, height: 190 * unit)
            streak.position = CGPoint(x: x, y: start)
            streak.startPoint = CGPoint(x: 0.5, y: 0)
            streak.endPoint = CGPoint(x: 0.5, y: 1)
            streak.colors = [tint.copy(alpha: 0) ?? tint, tint, CGColor(gray: 1, alpha: 0.92), tint.copy(alpha: 0) ?? tint]
            streak.locations = [0, 0.42, 0.57, 1]
            streak.opacity = 0
            parent.addSublayer(streak)
            streak.add(animation("position.y", values: [start, end], keys: [0, 1], begin: begin, duration: span), forKey: "sweep")
            streak.add(animation("opacity", values: [0, 1, 0.92, 0], keys: [0, 0.15, 0.79, 1], begin: begin, duration: span), forKey: "visibility")
        }
    }

    /// A hard cut keeps the game clock moving. The new camera takes over the
    /// player rail briefly, leaving the entire gameplay viewport visible.
    static func addSpeaker(_ person: SpeakingPerson, to parent: CALayer, canvas: CGSize,
                           begin: Double, duration: Double, style: ReelFrameStyle, type: Typography) {
        let slot = FrameLayout(style).reply
        let unit = canvas.width / 1920
        let width = min(405, slot.width)
        let plate = frameBox(CGRect(x: slot.maxX - width, y: slot.midY - 42, width: width, height: 84),
                             in: parent, unit: unit, fill: arenaBase.copy(alpha: 0.94))
        plate.cornerRadius = 42 * unit
        plate.opacity = 0
        let fade = min(0.2, 0.12 / duration)
        plate.add(animation("opacity", values: [0, 1, 1, 0], keys: [0, NSNumber(value: fade), NSNumber(value: 1 - fade), 1],
                            begin: begin, duration: duration), forKey: "speech")
        plate.add(animation("transform.translation.x", values: [28 * unit, 0], keys: [0, 1],
                            begin: begin, duration: min(0.18, duration)), forKey: "entry")
        let portrait = addDiscordAvatar(person.avatar, to: plate, x: 10, y: 10, size: 64, unit: unit)
        let left: CGFloat = portrait ? 88 : 24
        let title = frameBox(CGRect(x: left, y: 9, width: width - left - 74, height: 66), in: plate, unit: unit)
        title.contents = textImage(person.name, pointSize: 48 * unit, size: title.bounds.size,
                                   color: arenaInk, typeface: type.italic)
        for i in 0..<4 {
            let bar = frameBox(CGRect(x: width - 60 + CGFloat(i) * 10, y: 23, width: 6, height: 38),
                               in: plate, unit: unit, fill: accent)
            let pulse = [0.3, 0.72, 1.0, 0.54]
            bar.add(animation("transform.scale.y", values: [pulse[i], pulse[(i + 2) % 4], pulse[i]],
                              keys: [0, 0.5, 1], begin: begin, duration: min(0.46, duration)), forKey: "voice")
        }
    }

    static func addCameraSwitch(_ name: String?, to parent: CALayer, canvas: CGSize, begin: Double,
                                duration: Double, style: ReelFrameStyle, type: Typography) {
        let span = min(1.45, duration)
        guard span > 0 else { return }
        let layout = FrameLayout(style)
        let unit = canvas.width / 1920
        let compact = style == .scorebar
        let height: CGFloat = compact ? 96 : 148
        let width = layout.player.width + (compact ? 12 : 44)
        let x = layout.player.minX - (compact ? 6 : 22)
        let box = CGRect(x: x, y: layout.player.maxY - height, width: width, height: height)
        let plate = frameBox(box, in: parent, unit: unit, fill: accent)
        plate.opacity = 0
        plate.masksToBounds = true
        let side: CGFloat = style == .replayDesk ? -1 : 1
        let slide = compact ? "transform.translation.y" : "transform.translation.x"
        let distance = compact ? -height : side * width
        plate.add(animation(slide, values: [distance * unit, 0, 0, 0.24 * distance * unit],
                            keys: [0, 0.15, 0.82, 1], begin: begin, duration: span), forKey: "entry")
        plate.add(animation("opacity", values: [0, 1, 1, 0], keys: [0, 0.08, 0.82, 1],
                            begin: begin, duration: span), forKey: "visibility")
        let ink = CGColor(gray: 1, alpha: 1)
        let shade = CGColor(gray: 0, alpha: 0.22)
        arenaSlash(in: plate, frame: CGRect(x: (width - 78) * unit, y: 0, width: 116 * unit, height: height * unit),
                   lean: 42 * unit, tint: shade)
        for i in 0..<3 {
            let stripe = frameBox(CGRect(x: 20 + CGFloat(i) * 13, y: height - 31, width: 8, height: 16),
                                  in: plate, unit: unit, fill: ink)
            stripe.setAffineTransform(CGAffineTransform(a: 1, b: 0, c: 0.35, d: 1, tx: 0, ty: 0))
            stripe.add(animation("opacity", values: [0, 1, 1], keys: [0, 0.15, 1],
                                 begin: begin + Double(i) * 0.045, duration: span * 0.7), forKey: "signal")
        }
        addText("CAMERA SWITCH", to: plate, x: 66, y: height - 35, width: width - 90, height: 24,
                size: 20, unit: unit, color: ink, typeface: type.upright)
        let title = frameBox(CGRect(x: 17, y: 9, width: width - 36, height: height - 45), in: plate, unit: unit)
        title.contents = textImage(name ?? "Alternate angle", pointSize: (compact ? 52 : 88) * unit,
                                   size: title.bounds.size, color: ink, typeface: type.italic)
        title.add(animation("transform.scale", values: [0.76, 1.04, 1, 1], keys: [0, 0.14, 0.25, 1],
                            begin: begin, duration: span), forKey: "name")
        let rule = frameBox(CGRect(x: 0, y: 0, width: width, height: 6), in: plate, unit: unit, fill: ink)
        rule.add(animation("transform.translation.x", values: [-width * unit, 0], keys: [0, 1],
                           begin: begin, duration: span * 0.3), forKey: "underline")
    }

    private static func frameMask(_ canvas: CGSize, style: ReelFrameStyle?) -> CAShapeLayer {
        let mask = CAShapeLayer()
        mask.frame = CGRect(origin: .zero, size: canvas)
        let path = CGMutablePath()
        path.addRect(mask.bounds)
        path.addRect(gameplayFrame(canvas, style: style))
        mask.path = path
        mask.fillRule = .evenOdd
        return mask
    }

    static func addPlayerCard(_ player: MontagePlayerCard, alternate: Bool, to parent: CALayer,
                              canvas: CGSize, begin: Double, duration: Double, framed: Bool, theme: ReelTheme,
                              switching: Bool, spectating: Bool, ranked: Bool = false, type: Typography, style: ReelFrameStyle? = nil) {
        guard duration > 0 else { return }
        if let style {
            addStyledPlayer(player, layout: FrameLayout(style), role: spectating ? "SPECTATING" : (alternate ? "ALTERNATE ANGLE" : "PLAYER VIEW"),
                            to: parent, canvas: canvas, begin: begin, duration: duration, theme: theme,
                            switching: switching, ranked: ranked, type: type)
            return
        }
        if framed {
            addArenaPlayer(player, alternate: alternate, to: parent, canvas: canvas, begin: begin, duration: duration,
                           theme: theme, switching: switching, spectating: spectating, ranked: ranked, type: type)
            return
        }
        let unit = canvas.width / 1920
        let card = CALayer()
        card.frame = CGRect(x: 153 * unit, y: 54 * unit, width: 535 * unit, height: 115 * unit)
        card.cornerRadius = 8 * unit
        card.backgroundColor = CGColor(red: 0.047, green: 0.075, blue: 0.104, alpha: 0.96)
        card.borderWidth = unit
        let tint = arenaInk
        card.borderColor = tint.copy(alpha: 0.38)
        card.masksToBounds = true
        card.opacity = 0
        parent.addSublayer(card)
        let reveal = min((switching ? 0.13 : 0.18) / duration, 0.35)
        card.add(animation("opacity", values: [0.28, 1, 1], keys: [0, NSNumber(value: reveal), 1],
                           begin: begin, duration: duration), forKey: "player")
        if switching {
            let span = min(0.34, duration)
            card.add(animation("transform.translation.x", values: [-26 * unit, 3 * unit, 0],
                               keys: [0, 0.72, 1], begin: begin, duration: span), forKey: "camera")
            let scan = CAGradientLayer()
            scan.frame = CGRect(x: -110 * unit, y: 0, width: 105 * unit, height: card.bounds.height)
            scan.startPoint = CGPoint(x: 0, y: 0.5)
            scan.endPoint = CGPoint(x: 1, y: 0.5)
            scan.colors = [tint.copy(alpha: 0) ?? tint, tint.copy(alpha: 0.35) ?? tint, tint.copy(alpha: 0) ?? tint]
            scan.opacity = 0
            card.addSublayer(scan)
            scan.add(animation("transform.translation.x", values: [0, 655 * unit], keys: [0, 1], begin: begin,
                               duration: span), forKey: "sweep")
            scan.add(animation("opacity", values: [0.85, 0.75, 0], keys: [0, 0.55, 1],
                               begin: begin, duration: span), forKey: "visibility")
        }
        let view = spectating ? "SPECTATING" : (alternate ? "ALTERNATE ANGLE" : "PLAYER VIEW")
        addText(view, to: card, x: 18, y: 89, width: 277, height: 19, size: 17, unit: unit, color: tint)
        addText(player.name, to: card, x: 18, y: 41, width: 291, height: 44, size: 37, unit: unit)
        if let id = player.embarkID {
            addText(id, to: card, x: 18, y: 13, width: 291, height: 29, size: 21, unit: unit,
                    color: NSColor(DesignTokens.secondaryText).cgColor)
        }
        let match = player.matchRank
        let score = match?.scoreAtStart ?? player.rank?.score
        guard score != nil || match?.delta != nil else { return }
        let divider = CALayer()
        divider.frame = CGRect(x: 305 * unit, y: 16 * unit, width: unit, height: 83 * unit)
        divider.backgroundColor = CGColor(gray: 1, alpha: 0.22)
        card.addSublayer(divider)
        let badge = rankBadge(player.rank, displayedScore: score, matchLeague: match?.leagueAtStart, theme: theme)
        addRankBadge(badge, to: card, x: 313, y: 23, size: 71, unit: unit)
        let x: CGFloat = badge == nil ? 325 : 386
        let width = 519 - x
        if let score {
            addText("\(formatted(score)) RS", to: card, x: x, y: 38, width: width, height: 44, size: 31, unit: unit)
        }
        if let delta = match?.delta {
            addText(signedScore(delta), to: card, x: x, y: score == nil ? 38 : 17, width: width, height: 23, size: 19,
                    unit: unit, color: matchChangeColor(delta))
        } else if match?.scoreAtStart != nil {
            addText("At match start", to: card, x: x, y: 17, width: width, height: 23, size: 18, unit: unit)
        }
        if player.rank?.source == .finalsID || match != nil {
            addText("finals.id", to: card, x: x, y: 84, width: width, height: 19, size: 16, unit: unit,
                    color: NSColor(DesignTokens.secondaryText).cgColor)
        }
    }

    private static func addArenaPlayer(_ player: MontagePlayerCard, alternate: Bool, to parent: CALayer,
                                       canvas: CGSize, begin: Double, duration: Double, theme: ReelTheme,
                                       switching: Bool, spectating: Bool, ranked: Bool, type: Typography) {
        let unit = canvas.width / 1920
        let score = player.matchRank?.scoreAtStart ?? player.rank?.score
        let badge = rankBadge(player.rank, displayedScore: score, matchLeague: player.matchRank?.leagueAtStart, theme: theme)
        let rail = CALayer()
        rail.frame = CGRect(x: arenaRailX * unit, y: 350 * unit, width: arenaRailWidth * unit, height: 546 * unit)
        rail.opacity = 0
        parent.addSublayer(rail)

        let role = spectating ? "SPECTATING" : (alternate ? "ALTERNATE ANGLE" : "PLAYER VIEW")
        arenaSlash(in: rail, frame: CGRect(x: 0, y: 509 * unit, width: 19 * unit, height: 17 * unit),
                    lean: 9 * unit, tint: accent)
        addText(role, to: rail, x: 27, y: 499, width: 314, height: 34, size: 22, unit: unit,
                color: arenaInk, typeface: type.upright)
        let hasAvatar = addDiscordAvatar(player.discord?.avatarPNG, to: rail, x: 0, y: 416, size: 77, unit: unit)
        let nameX: CGFloat = hasAvatar ? 91 : 0
        addText(player.name, to: rail, x: nameX, y: player.discord == nil ? 430 : 439, width: arenaRailWidth - nameX, height: 70,
                size: 75, unit: unit, color: arenaInk, typeface: type.italic)
        if let id = player.embarkID {
            addText(id, to: rail, x: nameX + 2, y: player.discord == nil ? 407 : 416, width: arenaRailWidth - nameX - 2, height: 27, size: 22, unit: unit,
                    color: arenaMuted, typeface: type.upright)
        }
        if let profile = player.discord {
            let sharedName = profile.displayName.caseInsensitiveCompare(player.name) == .orderedSame
                ? profile.username.map { "@" + $0 } ?? profile.displayName : profile.displayName
            addText(sharedName, to: rail, x: nameX + 2, y: 390, width: arenaRailWidth - nameX - 2, height: 26, size: 24,
                    unit: unit, color: arenaInk, typeface: type.upright)
        }
        if let loadout = player.loadout {
            addArenaLoadout(loadout, to: rail, unit: unit, theme: theme, type: type,
                            begin: begin, duration: duration)
        }
        if score != nil || player.matchRank?.delta != nil || badge != nil || ranked {
            let rank = CALayer()
            rank.frame = CGRect(x: 0, y: (player.loadout == nil ? 257 : 24) * unit,
                                width: arenaRailWidth * unit, height: 103 * unit)
            rail.addSublayer(rank)
            arenaRule(in: rank, x: 0, y: 100, width: arenaRailWidth, unit: unit, tint: arenaInk.copy(alpha: 0.32) ?? arenaInk)
            addRankBadge(badge, to: rank, x: 0, y: 0, size: 94, unit: unit)
            let scoreX: CGFloat = badge == nil ? 2 : 92
            if let score {
                addText("\(formatted(score)) RS", to: rank, x: scoreX, y: 34, width: arenaRailWidth - scoreX, height: 54,
                        size: 44, unit: unit, color: arenaInk, typeface: type.italic)
            }
            if let delta = player.matchRank?.delta {
                let y: CGFloat = score == nil ? 29 : 11
                let mark = CALayer()
                mark.frame = CGRect(x: scoreX * unit, y: (y + 8) * unit, width: 7 * unit, height: 12 * unit)
                mark.backgroundColor = matchChangeColor(delta)
                rank.addSublayer(mark)
                let outcome = delta == 0 ? "0 RS" : signedScore(delta)
                addText("\(outcome) · MATCH", to: rank, x: scoreX + 14, y: y, width: 264 - scoreX - 14, height: 28,
                        size: 23, unit: unit, color: matchChangeColor(delta), typeface: type.upright)
            } else {
                if score != nil {
                    let label = player.matchRank?.scoreAtStart != nil ? "At match start"
                        : (player.rank?.clubRoster == true ? "Club score" : "Profile score")
                    addText(label,
                            to: rank, x: scoreX, y: 11, width: 237 - scoreX, height: 28,
                            size: 23, unit: unit, color: arenaMuted, typeface: type.upright)
                }
                if ranked {
                    addText("RS CHANGE UNAVAILABLE", to: rank, x: scoreX, y: score == nil ? 37 : 78,
                            width: arenaRailWidth - scoreX, height: 23, size: 18, unit: unit,
                            color: arenaMuted, typeface: type.upright)
                }
            }
            if player.rank?.source == .finalsID || player.matchRank != nil {
                addText("finals.id", to: rank, x: 272, y: 11, width: 71, height: 22, size: 17,
                        unit: unit, color: arenaMuted, typeface: type.upright)
            }
        }

        let reveal = min((switching ? 0.17 : 0.13) / duration, 0.48)
        rail.add(animation("opacity", values: [0.30, 1, 1], keys: [0, NSNumber(value: reveal), 1],
                           begin: begin, duration: duration), forKey: "player")
        rail.add(animation("transform.translation.x", values: [(switching ? 62 : 24) * unit, 4 * unit, 0], keys: [0, 0.63, 1],
                           begin: begin, duration: min(0.32, duration)), forKey: "perspective")
    }

    private static func addStyledPlayer(_ player: MontagePlayerCard, layout: FrameLayout, role: String, to parent: CALayer,
                                        canvas: CGSize, begin: Double, duration: Double, theme: ReelTheme,
                                        switching: Bool, ranked: Bool, type: Typography) {
        let unit = canvas.width / 1920
        let group = CALayer()
        group.frame = parent.bounds
        group.opacity = 0
        parent.addSublayer(group)
        let card = frameBox(layout.player, in: group, unit: unit)
        let w = layout.player.width, h = layout.player.height
        let compact = layout.style == .scorebar
        let avatarSize: CGFloat = compact ? 48 : 62
        let hasAvatar = addDiscordAvatar(player.discord?.avatarPNG, to: card, x: 1,
                                         y: compact ? 27 : h - 112, size: avatarSize, unit: unit)
        let x: CGFloat = hasAvatar ? avatarSize + 13 : 0
        let nameWidth = (compact ? 335 : w) - x
        addText(role, to: card, x: x, y: h - 28, width: nameWidth, height: 23, size: compact ? 16 : 22,
                unit: unit, color: compact ? arenaInk : layout.tint, typeface: type.upright)
        let nameY: CGFloat = compact ? 24 : h - 110
        addText(player.name, to: card, x: x, y: nameY, width: nameWidth, height: compact ? 48 : 82,
                size: compact ? 47 : 72, unit: unit, color: layout.ink, typeface: type.italic)
        let discordName = player.discord.flatMap { profile in
            profile.displayName.caseInsensitiveCompare(player.name) == .orderedSame
                ? profile.username.map { "@" + $0 } : profile.displayName
        }
        let names = [player.embarkID, discordName].compactMap { $0 }.joined(separator: "  ·  ")
        if !names.isEmpty {
            addText(names, to: card, x: x, y: nameY - (compact ? 18 : 24), width: nameWidth, height: compact ? 21 : 27,
                    size: compact ? 17 : 21, unit: unit, color: compact ? arenaInk : layout.muted, typeface: type.upright)
        }
        if let loadout = player.loadout {
            let art = weaponImage(loadout, theme: theme)
            let artBox = compact ? CGRect(x: 512, y: 15, width: 170, height: 63)
                : CGRect(x: 0, y: 79, width: w, height: max(75, h - 235))
            if let art {
                if !compact {
                    let plate = artBox.insetBy(dx: 12, dy: 12)
                    let paper = NSColor(DesignTokens.afterimageBackground).cgColor
                    arenaSlash(in: card, frame: plate.applying(CGAffineTransform(scaleX: unit, y: unit)),
                               lean: 27 * unit, tint: layout.light ? layout.tint.copy(alpha: 0.16) ?? layout.tint : paper)
                    arenaSlash(in: card, frame: CGRect(x: (w - 97) * unit, y: plate.minY * unit, width: 58 * unit, height: plate.height * unit),
                               lean: 26 * unit, tint: layout.tint)
                }
                let weapon = frameBox(artBox, in: card, unit: unit, image: art)
                weapon.contentsGravity = .resizeAspect
                weapon.shadowOpacity = 0.72
                weapon.shadowRadius = 7 * unit
                weapon.shadowOffset = CGSize(width: 4 * unit, height: -6 * unit)
                weapon.add(animation("transform.translation.x", values: [24 * unit, -2 * unit, 0], keys: [0, 0.72, 1],
                                     begin: begin, duration: min(0.30, duration)), forKey: "equipment")
            }
            let labelX: CGFloat = compact ? 333 : 0
            let labelWidth = compact && art != nil ? 171 : w - labelX
            addText(loadout.weapon == nil ? "CLASS" : loadout.build.rawValue.uppercased(), to: card, x: labelX,
                    y: compact ? 55 : 52, width: labelWidth, height: 22, size: 19, unit: unit,
                    color: compact ? arenaInk : layout.tint, typeface: type.upright)
            addText(loadout.weapon ?? loadout.build.rawValue, to: card, x: labelX, y: compact ? 18 : 3,
                    width: labelWidth, height: compact ? 35 : 49, size: compact ? 29 : 46,
                    unit: unit, color: layout.ink, typeface: type.italic)
        }
        addStyledRank(player, layout: layout, ranked: ranked, to: group, unit: unit, theme: theme, type: type)
        let settle = min(0.22, duration)
        group.add(animation("opacity", values: [0.32, 1, 1], keys: [0, NSNumber(value: min(settle / duration, 0.85)), 1],
                            begin: begin, duration: duration), forKey: "player")
        let distance: CGFloat = switching ? 48 : 21
        let axis = compact ? "y" : "x"
        let offset = compact || layout.style == .replayDesk ? -distance : distance
        group.add(animation("transform.translation." + axis, values: [offset * unit, 0], keys: [0, 1],
                            begin: begin, duration: settle), forKey: "camera")
    }

    private static func addStyledRank(_ player: MontagePlayerCard, layout: FrameLayout, ranked: Bool, to parent: CALayer,
                                      unit: CGFloat, theme: ReelTheme, type: Typography) {
        let score = player.matchRank?.scoreAtStart ?? player.rank?.score
        let delta = player.matchRank?.delta
        let badge = rankBadge(player.rank, displayedScore: score, matchLeague: player.matchRank?.leagueAtStart, theme: theme)
        guard score != nil || delta != nil || badge != nil || ranked else { return }
        let panel = frameBox(layout.rank, in: parent, unit: unit)
        let w = layout.rank.width, h = layout.rank.height
        arenaRule(in: panel, x: 0, y: h - 2, width: w, unit: unit, tint: layout.muted.copy(alpha: 0.58) ?? layout.muted)
        let pairedValues = score != nil && delta != nil
        let compact = pairedValues && badge != nil && w < 350
        let badgeSize: CGFloat = compact ? 55 : 65
        addRankBadge(badge, to: panel, x: 0, y: 12, size: badgeSize, unit: unit)
        let x: CGFloat = badge == nil ? 1 : badgeSize + 7
        let split = pairedValues ? x + (w - x) * 0.48 : w
        let scoreSize: CGFloat = compact ? 35 : 43
        if let score {
            let value = formatted(score) + (compact ? "" : " RS")
            addText(value, to: panel, x: x, y: 33, width: split - x - 2, height: 47, size: scoreSize,
                    unit: unit, color: layout.ink, typeface: type.italic)
            let label = player.matchRank?.scoreAtStart == nil ? (player.rank?.clubRoster == true ? "CLUB SCORE" : "PROFILE SCORE")
                : (compact ? "STARTING RS" : "AT MATCH START")
            addText(label, to: panel,
                    x: x + 2, y: 10, width: split - x - 3, height: 22, size: 18, unit: unit, color: layout.muted, typeface: type.upright)
        }
        if let delta {
            let start = score == nil ? x : split + 8
            if score != nil {
                frameBox(CGRect(x: split, y: 13, width: 1.5, height: 60), in: panel, unit: unit, fill: layout.muted.copy(alpha: 0.55))
            }
            addText(signedScore(delta), to: panel, x: start, y: 33, width: w - start, height: 47, size: scoreSize,
                    unit: unit, color: matchChangeColor(delta, light: layout.light), typeface: type.italic)
            addText("MATCH CHANGE", to: panel, x: start + 1, y: 10, width: w - start - 1, height: 22,
                    size: 18, unit: unit, color: layout.muted, typeface: type.upright)
        } else if ranked {
            addText("RS CHANGE UNAVAILABLE", to: panel, x: x + 1, y: score == nil ? 32 : h - 26,
                    width: w - x - 2, height: 23, size: 18, unit: unit, color: layout.muted, typeface: type.upright)
        }
    }

    @discardableResult
    private static func addDiscordAvatar(_ data: Data?, to parent: CALayer, x: CGFloat, y: CGFloat,
                                         size: CGFloat, unit: CGFloat) -> Bool {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let avatar = decodedImage(source, maxPixels: 96) else { return false }
        let portrait = CALayer()
        portrait.frame = CGRect(x: x * unit, y: y * unit, width: size * unit, height: size * unit)
        portrait.contents = avatar
        portrait.contentsGravity = .resizeAspectFill
        portrait.cornerRadius = size * unit / 2
        portrait.masksToBounds = true
        parent.addSublayer(portrait)
        return true
    }

    private static func weaponImage(_ loadout: DetectedLoadout, theme: ReelTheme) -> CGImage? {
        loadout.weapon.flatMap { weapon -> String? in
            let name = weapon.lowercased().split { !$0.isASCII || !($0.isLetter || $0.isNumber) }.joined(separator: "-")
            return name.isEmpty ? nil : name
        }.flatMap { name in
            loadImage(theme.embarkArtwork?.appendingPathComponent("weapons/\(name).webp"), maxPixels: 430)
        }
    }

    private static func addArenaLoadout(_ loadout: DetectedLoadout, to rail: CALayer, unit: CGFloat, theme: ReelTheme,
                                        type: Typography, begin: Double, duration: Double) {
        let picture = weaponImage(loadout, theme: theme)
        if let picture {
            let mount = CALayer()
            mount.frame = CGRect(x: 0, y: 245 * unit, width: arenaRailWidth * unit, height: 147 * unit)
            rail.addSublayer(mount)

            let paper = CAShapeLayer()
            paper.frame = mount.bounds
            let path = polygon([CGPoint(x: 0, y: 21 * unit), CGPoint(x: 307 * unit, y: 21 * unit),
                                CGPoint(x: 344 * unit, y: 125 * unit), CGPoint(x: 35 * unit, y: 125 * unit)])
            paper.path = path
            paper.fillColor = arenaInk
            paper.shadowPath = path
            paper.shadowOpacity = 0.64
            paper.shadowRadius = 15 * unit
            paper.shadowOffset = CGSize(width: 6 * unit, height: -8 * unit)
            mount.addSublayer(paper)

            arenaSlash(in: mount, frame: CGRect(x: 255 * unit, y: 21 * unit, width: 60 * unit, height: 104 * unit),
                        lean: 35 * unit, tint: accent.copy(alpha: 0.22) ?? accent)
            arenaSlash(in: mount, frame: CGRect(x: 283 * unit, y: 21 * unit, width: 60 * unit, height: 104 * unit),
                        lean: 35 * unit, tint: accent.copy(alpha: 0.86) ?? accent)

            let weapon = CALayer()
            weapon.frame = CGRect(x: -11 * unit, y: -11 * unit, width: 358 * unit, height: 178 * unit)
            weapon.contents = picture
            weapon.contentsGravity = .resizeAspect
            weapon.shadowOpacity = 0.6
            weapon.shadowRadius = 5 * unit
            weapon.shadowOffset = CGSize(width: 4 * unit, height: -6 * unit)
            mount.addSublayer(weapon)
            weapon.add(animation("transform.translation.x", values: [-19 * unit, -2 * unit, 0], keys: [0, 0.66, 1],
                                 begin: begin, duration: min(0.36, duration)), forKey: "art")
        }

        let titleY: CGFloat = picture == nil ? 283 : 155
        arenaRule(in: rail, x: 0, y: titleY + 79, width: 37, unit: unit, tint: accent)
        addText(loadout.weapon == nil ? "CLASS" : loadout.build.rawValue.uppercased(), to: rail,
                x: 44, y: titleY + 65, width: 298, height: 29, size: 23,
                unit: unit, color: arenaInk, typeface: type.upright)
        addText(loadout.weapon ?? loadout.build.rawValue, to: rail, x: 0, y: titleY, width: arenaRailWidth, height: 65,
                size: 61, unit: unit, color: arenaInk, typeface: type.italic)
    }

    static func addArenaComment(_ comment: MontageComment, to parent: CALayer, canvas: CGSize,
                                begin: Double, duration: Double, type: Typography, style: ReelFrameStyle? = nil) {
        guard duration >= 0.55 else { return }
        let clean: (String?) -> String = { value in
            String((value ?? "").split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ").prefix(66))
        }
        let author = String(clean(comment.author).prefix(24))
        let quote = clean(comment.text)
        let reactions = (comment.reactions ?? []).prefix(8).compactMap { reaction -> String? in
            let symbol = clean(reaction.symbol)
            guard reaction.count > 0, reaction.count <= 9_999, !symbol.isEmpty, symbol.count <= 3 else { return nil }
            return "\(symbol) \(reaction.count)"
        }.prefix(3).joined(separator: "  ·  ")
        guard !quote.isEmpty || !reactions.isEmpty else { return }

        let unit = canvas.width / 1920
        if let style {
            let layout = FrameLayout(style)
            let box = layout.reply
            let card = frameBox(box, in: parent, unit: unit,
                                fill: layout.light ? NSColor(DesignTokens.afterimageSecondaryBackground).cgColor : arenaBase)
            card.cornerRadius = 8 * unit
            card.borderColor = layout.muted.copy(alpha: 0.55)
            card.borderWidth = unit
            card.shadowOpacity = 0.84
            card.shadowRadius = 12 * unit
            card.shadowOffset = CGSize(width: 4 * unit, height: -6 * unit)
            card.opacity = 0
            let avatar = addDiscordAvatar(comment.discord?.avatarPNG, to: card, x: 12, y: box.height - 56, size: 36, unit: unit)
            let x: CGFloat = avatar ? 57 : 15
            let attribution = author.isEmpty ? "Discord reply" : author
            let byline = comment.discord?.username.map { attribution + "  ·  @" + $0 } ?? attribution
            addText(byline, to: card, x: x, y: box.height - 37, width: box.width - x - 16, height: 30,
                    size: 25, unit: unit, color: layout.muted, typeface: type.upright)
            if !quote.isEmpty {
                let quoteY: CGFloat = reactions.isEmpty ? 17 : 34
                addText(quote, to: card, x: x, y: quoteY, width: box.width - x - 16, height: box.height - quoteY - 39,
                        size: 31, unit: unit, color: layout.ink, typeface: type.upright)
            }
            if !reactions.isEmpty {
                addText(reactions, to: card, x: x, y: quote.isEmpty ? 31 : 8, width: box.width - x - 16, height: 25,
                        size: 23, unit: unit, color: layout.ink, typeface: type.upright)
            }
            let fade = min(0.16 / duration, 0.27)
            card.add(animation("opacity", values: [0, 1, 1, 0], keys: [0, NSNumber(value: fade), NSNumber(value: 1 - fade), 1],
                                begin: begin, duration: duration), forKey: "comment")
            card.add(animation("transform.translation.y", values: [-13 * unit, 2 * unit, 0], keys: [0, 0.68, 1],
                                begin: begin, duration: min(0.24, duration)), forKey: "reply")
            return
        }
        let card = CALayer()
        card.frame = CGRect(x: 1480 * unit, y: 150 * unit, width: 381 * unit, height: 174 * unit)
        card.opacity = 0
        parent.addSublayer(card)

        let tint = CGColor(red: 0.67, green: 0.69, blue: 1, alpha: 1)
        let silhouette = polygon([CGPoint(x: 26 * unit, y: 0), CGPoint(x: 360 * unit, y: 0),
                                  CGPoint(x: 381 * unit, y: 22 * unit), CGPoint(x: 381 * unit, y: 174 * unit),
                                  CGPoint(x: 49 * unit, y: 174 * unit), CGPoint(x: 26 * unit, y: 151 * unit),
                                  CGPoint(x: 26 * unit, y: 97 * unit), CGPoint(x: 0, y: 58 * unit),
                                  CGPoint(x: 26 * unit, y: 62 * unit)])
        let face = CAShapeLayer()
        face.frame = card.bounds
        face.path = silhouette
        face.fillColor = CGColor(red: 0.112, green: 0.104, blue: 0.174, alpha: 0.99)
        face.shadowPath = silhouette
        face.shadowOpacity = 0.89
        face.shadowRadius = 19 * unit
        face.shadowOffset = CGSize(width: 7 * unit, height: -8 * unit)
        card.addSublayer(face)
        arenaSlash(in: card, frame: CGRect(x: 294 * unit, y: 170 * unit, width: 87 * unit, height: 4 * unit),
                    lean: 11 * unit, tint: tint)

        if let discord = comment.discord {
            let hasAvatar = addDiscordAvatar(discord.avatarPNG, to: card, x: 48, y: 111, size: 40, unit: unit)
            let x: CGFloat = hasAvatar ? 100 : 47
            if let username = discord.username, !username.isEmpty {
                addText("@" + username, to: card, x: x, y: 108, width: 181, height: 23, size: 17, unit: unit,
                        color: tint, typeface: type.upright)
            }
            addText(author.isEmpty ? "Discord reply" : author, to: card, x: x, y: 128, width: 181, height: 28,
                    size: 25, unit: unit, color: arenaInk, typeface: type.upright)
            addText("DISCORD", to: card, x: 300, y: 132, width: 64, height: 20, size: 16, unit: unit,
                    color: tint, typeface: type.upright)
        } else {
            addText(author.isEmpty ? "DISCORD" : author, to: card, x: 47, y: 119, width: 315, height: 30, size: 24, unit: unit,
                    color: tint, typeface: type.upright)
        }
        if !quote.isEmpty {
            let end = quote.index(quote.startIndex, offsetBy: min(32, quote.count))
            let breakAt = end == quote.endIndex ? end : quote[..<end].lastIndex(of: " ") ?? end
            let firstLine = String(quote[..<breakAt])
            let rest = quote[breakAt...].trimmingCharacters(in: .whitespaces)
            addText(firstLine, to: card, x: 47, y: 74, width: 315, height: 35, size: 31, unit: unit, color: arenaInk,
                    typeface: type.upright)
            if !rest.isEmpty {
                addText(rest, to: card, x: 47, y: 45, width: 315, height: 35, size: 31, unit: unit, color: arenaInk,
                        typeface: type.upright)
            }
        }
        if !reactions.isEmpty {
            addText(reactions, to: card, x: 47, y: quote.isEmpty ? 60 : 12, width: 315, height: 34, size: 27, unit: unit,
                    color: arenaInk, typeface: type.upright)
        }
        let fade = min(0.16 / duration, 0.27)
        card.add(animation("opacity", values: [0, 1, 1, 0], keys: [0, NSNumber(value: fade), NSNumber(value: 1 - fade), 1],
                           begin: begin, duration: duration), forKey: "comment")
        card.add(animation("transform.translation.x", values: [63 * unit, 9 * unit, 0], keys: [0, 0.6, 1],
                           begin: begin, duration: min(0.28, duration)), forKey: "entry")
    }

    static func addFramedCaption(_ caption: ReelCaption?, activity: [ReelActivityCue], to parent: CALayer,
                                 canvas: CGSize, begin: Double, duration: Double, showsPlayerCard: Bool = false,
                                 theme: ReelTheme, type: Typography, style: ReelFrameStyle? = nil) {
        guard duration > 0 else { return }
        let unit = canvas.width / 1920
        let panel = CALayer()
        panel.frame = parent.bounds
        panel.opacity = 0
        parent.addSublayer(panel)
        let reveal = NSNumber(value: min(0.18 / duration, 0.35))
        panel.add(animation("opacity", values: [0.25, 1, 1], keys: [0, reveal, 1], begin: begin, duration: duration), forKey: "play")
        panel.add(animation("transform.translation.x", values: [-16 * unit, 2 * unit, 0], keys: [0, 0.67, 1],
                            begin: begin, duration: min(0.25, duration)), forKey: "entry")

        let count = activity.filter { $0.kind == .elimination }.count
        let shown = count > 1 ? "Eliminations" : activity.first?.kind.caption
        let headline = caption?.story?.title ?? shown ?? caption?.kind.caption
        var context: [String] = []
        if let player = caption?.player, caption?.perspective != .unknown, !showsPlayerCard {
            let named = headline?.lowercased().hasPrefix(player.lowercased() + " ") == true
            if caption?.perspective == .spectator {
                context.append(named ? "Spectator view" : "Spectating \(player)")
            } else if !named {
                context.append(player)
            }
        }
        if let opponent = caption?.rankedElimination {
            context.append("\(opponent.opponent) · \(formatted(opponent.opponentScore)) RS")
        } else if let money = caption?.play?.teamCashGain {
            context.append("Team +$\(formatted(money))")
        }
        if let health = caption?.lowHealth, health.isLow { context.append("\(health.current) HP") }

        if let style {
            guard let headline else { return }
            let layout = FrameLayout(style)
            let box = layout.headline
            let title = caption?.story?.title ?? (count > 1 ? "\(count) takedowns" : headline)
            let compact = style == .scorebar
            let detailHeight: CGFloat = compact || context.isEmpty ? 0 : 24
            addText(title, to: panel, x: box.minX, y: box.minY + detailHeight, width: box.width,
                    height: box.height - detailHeight, size: box.height * (detailHeight == 0 ? 0.95 : 0.73),
                    unit: unit, color: layout.ink, typeface: type.italic)
            if detailHeight > 0 {
                addText(context.joined(separator: "  ·  "), to: panel, x: box.minX + 2, y: box.minY, width: box.width,
                        height: detailHeight + 4, size: 23, unit: unit, color: layout.muted, typeface: type.upright)
            }
            return
        }

        let profile = caption?.rankedPlayer
        let rankedMatch = caption?.matchRank
        let matchScore = rankedMatch?.scoreAtStart ?? caption?.rankedElimination?.playerScore
        let score = matchScore ?? profile?.score
        let hasRank = !showsPlayerCard && (score != nil || rankedMatch?.delta != nil)
        let headlineX: CGFloat = 125
        let headlineWidth: CGFloat = hasRank ? 747 : 1144
        if let headline {
            if let kind = caption?.kind ?? activity.first?.kind, let icon = MetricIcon(cue: kind) {
                let mark = CAShapeLayer()
                mark.frame = CGRect(x: 65 * unit, y: 57 * unit, width: 36 * unit, height: 36 * unit)
                mark.path = metricPath(icon, size: mark.bounds.width)
                mark.strokeColor = icon.counterColor
                mark.fillColor = nil
                mark.lineCap = .round
                mark.lineJoin = .round
                mark.lineWidth = 3 * unit
                panel.addSublayer(mark)
            }
            addText(headline, to: panel, x: headlineX, y: context.isEmpty ? 40 : 58, width: headlineWidth, height: 71,
                    size: 67, unit: unit, color: arenaInk, typeface: type.italic)
        }
        if !context.isEmpty {
            addText(context.joined(separator: "  ·  "), to: panel, x: headlineX + 2, y: 34, width: headlineWidth, height: 32, size: 27,
                    unit: unit, color: arenaMuted, typeface: type.upright)
        }
        if hasRank {
            let divider = CALayer()
            divider.frame = CGRect(x: 917 * unit, y: 29 * unit, width: unit, height: 80 * unit)
            divider.backgroundColor = CGColor(gray: 1, alpha: 0.2)
            panel.addSublayer(divider)
            let badge = rankBadge(profile, displayedScore: score, matchLeague: rankedMatch?.leagueAtStart, theme: theme)
            addRankBadge(badge, to: panel, x: 933, y: 70, size: 45, unit: unit)
            let text = score.map { "\(formatted($0)) RS" } ?? "Ranked result"
            addText(text, to: panel, x: badge == nil ? 940 : 982, y: 71, width: 313, height: 48, size: 42, unit: unit, typeface: type.italic)
            let markContext: String
            if let delta = rankedMatch?.delta {
                markContext = signedScore(delta) + " this match"
            } else if matchScore != nil {
                markContext = "At match start"
            } else {
                markContext = profile?.clubRoster == true ? "Club RS" : "Profile RS"
            }
            addText(markContext, to: panel, x: 940, y: 39, width: 345, height: 33, size: 25, unit: unit,
                    color: rankedMatch?.delta.map { matchChangeColor($0) }, typeface: type.upright)
            if rankedMatch != nil || profile?.source == .finalsID || caption?.rankedElimination != nil {
                addText("Finals.ID · finals.id", to: panel, x: 940, y: 19, width: 285, height: 21, size: 19,
                        unit: unit, color: arenaMuted, typeface: type.upright)
            }
        }
    }

    private static func signedScore(_ points: Int) -> String {
        let sign = points < 0 ? "−" : (points > 0 ? "+" : "")
        return sign + points.magnitude.formatted(.number.locale(Locale(identifier: "en_NZ"))) + " RS"
    }

    private static func matchChangeColor(_ points: Int, light: Bool = false) -> CGColor {
        if points > 0 { return NSColor(light ? DesignTokens.afterimageSuccess : DesignTokens.success).cgColor }
        if points < 0 { return NSColor(light ? DesignTokens.afterimageDanger : DesignTokens.afterimageDarkPrimary).cgColor }
        return light ? NSColor(DesignTokens.afterimageSecondaryText).cgColor : arenaMuted
    }

    static func addReplayTimeline(_ cues: [ReelActivityCue], to parent: CALayer, canvas: CGSize, onscreen: Range<Double>,
                                  type: Typography) {
        let span = onscreen.upperBound - onscreen.lowerBound
        guard span > 0 else { return }
        let unit = canvas.width / 1920
        let rail = frameBox(CGRect(x: 443, y: 27, width: 984, height: 78), in: parent, unit: unit)
        let tint = NSColor(DesignTokens.eventsCashoutSteal).cgColor
        let lineY: CGFloat = 35
        let left: CGFloat = 16, width: CGFloat = 952
        rail.opacity = 0
        rail.add(animation("opacity", values: [1, 1], keys: [0, 1], begin: onscreen.lowerBound, duration: span), forKey: "timeline")
        frameBox(CGRect(x: left, y: lineY, width: width, height: 2), in: rail, unit: unit, fill: arenaMuted.copy(alpha: 0.55))
        let progress = frameBox(CGRect(x: left, y: lineY, width: width, height: 2), in: rail, unit: unit, fill: tint)
        progress.anchorPoint = CGPoint(x: 0, y: 0.5)
        progress.position = CGPoint(x: left * unit, y: (lineY + 1) * unit)
        progress.add(animation("transform.scale.x", values: [0, 1], keys: [0, 1], begin: onscreen.lowerBound, duration: span), forKey: "progress")
        addText("0:00", to: rail, x: 16, y: 6, width: 53, height: 18, size: 16, unit: unit, color: arenaMuted, typeface: type.upright)
        let seconds = max(1, Int(span.rounded()))
        let length = String(format: "%d:%02d", seconds / 60, seconds % 60)
        addText(length, to: rail, x: 915, y: 6, width: 53, height: 18, size: 16, unit: unit,
                centered: true, color: arenaMuted, typeface: type.upright)
        var previous: CGFloat = -100
        var lane: CGFloat = 0
        for cue in cues.sorted(by: { $0.time < $1.time }).prefix(48) {
            guard onscreen.contains(cue.time), let icon = MetricIcon(cue: cue.kind) else { continue }
            let x = left + CGFloat((cue.time - onscreen.lowerBound) / span) * width
            lane = x - previous < 31 ? (lane == 0 ? 19 : 0) : 0
            previous = x
            let badge = frameBox(CGRect(x: x - 14, y: lineY - 13 + lane, width: 28, height: 28),
                                 in: rail, unit: unit, fill: arenaBase)
            badge.cornerRadius = 6 * unit
            badge.borderColor = icon.counterColor.copy(alpha: 0.65)
            badge.borderWidth = unit
            let mark = CAShapeLayer()
            mark.frame = CGRect(x: 6 * unit, y: 6 * unit, width: 16 * unit, height: 16 * unit)
            mark.path = metricPath(icon, size: mark.bounds.width)
            mark.strokeColor = icon.counterColor
            mark.fillColor = nil
            mark.lineCap = .round
            mark.lineWidth = 2 * unit
            badge.addSublayer(mark)
            badge.add(animation("transform.scale", values: [1, 1.35, 1], keys: [0, 0.34, 1], begin: cue.time,
                                duration: min(0.33, onscreen.upperBound - cue.time)), forKey: "event")
        }
    }

    private static func rankBadge(_ player: RankedPlayerSnapshot?, displayedScore: Int?, matchLeague: String? = nil,
                                  theme: ReelTheme) -> CGImage? {
        let score = displayedScore ?? player?.score
        guard let score else { return nil }
        let league = matchLeague ?? (player?.score == score ? player?.league : nil)
        guard let crest = FinalsRankCrest(league: league, score: score),
              let root = theme.embarkArtwork?.appendingPathComponent("ranks") else { return neutralRankBadge() }
        let tier = crest.league
        let asset = tier == "ruby" ? "ruby.png" : "\(tier)-\(crest.division ?? 4).png"
        guard let image = loadImage(root.appendingPathComponent(asset), maxPixels: 192) else { return neutralRankBadge() }
        if tier == "ruby" || crest.division != nil { return image }
        // A tier without a confirmed division keeps the whole crest and gets an unnumbered plaque.
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let side = CGFloat(image.width)
        let scale = side / 192
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: CGFloat(image.height)))
        let plaque = CGRect(x: 82 * scale, y: 35 * scale, width: 28 * scale, height: 27 * scale)
        let patina: CGColor
        switch tier {
        case "gold": patina = CGColor(red: 0.33, green: 0.21, blue: 0.10, alpha: 1)
        case "bronze": patina = CGColor(red: 0.33, green: 0.19, blue: 0.15, alpha: 1)
        default: patina = CGColor(red: 0.22, green: 0.23, blue: 0.29, alpha: 1)
        }
        context.setFillColor(patina)
        context.fillEllipse(in: plaque)
        context.setFillColor(arenaInk.copy(alpha: 0.78) ?? arenaInk)
        context.fill(CGRect(x: 91.5 * scale, y: 47 * scale, width: 9 * scale, height: 3 * scale))
        return context.makeImage()
    }

    private static func neutralRankBadge() -> CGImage? {
        guard let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.addLines(between: [.init(x: 32, y: 6), .init(x: 12, y: 22), .init(x: 12, y: 48), .init(x: 32, y: 57),
                                   .init(x: 52, y: 48), .init(x: 52, y: 22)])
        context.closePath()
        context.setFillColor(CGColor(gray: 0.34, alpha: 0.5))
        context.setStrokeColor(CGColor(gray: 0.76, alpha: 1))
        context.setLineWidth(3)
        context.drawPath(using: .fillStroke)
        context.addLines(between: [.init(x: 22, y: 31), .init(x: 32, y: 41), .init(x: 42, y: 31)])
        context.strokePath()
        return context.makeImage()
    }

    private static func addRankBadge(_ image: CGImage?, to panel: CALayer, x: CGFloat, y: CGFloat, size: CGFloat, unit: CGFloat) {
        guard let image else { return }
        let badge = CALayer()
        badge.frame = CGRect(x: x * unit, y: y * unit, width: size * unit, height: size * unit)
        badge.contentsGravity = .resizeAspect
        badge.contents = image
        panel.addSublayer(badge)
    }

    static func animationLayers(canvas: CGSize) -> (parent: CALayer, video: CALayer) {
        let frame = CGRect(origin: .zero, size: canvas)
        let parent = CALayer()
        parent.frame = frame
        let video = CALayer()
        video.frame = frame
        parent.addSublayer(video)
        return (parent, video)
    }

    /// The comparison keeps the gameplay unobstructed and uses the Replay Desk rail and lower third for model output.
    static func addCoachingPreview(_ card: CoachingPreviewCard, to parent: CALayer, canvas: CGSize, type: Typography,
                                   onscreen: Range<Double>? = nil) {
        let unit = canvas.width / 1920
        let yellow = CGColor(red: 1, green: 0.84, blue: 0.30, alpha: 1)
        let panel = CALayer()
        panel.frame = parent.bounds
        if let onscreen, onscreen.upperBound > onscreen.lowerBound {
            panel.opacity = 0
            panel.add(animation("opacity", values: [1, 1], keys: [0, 1], begin: onscreen.lowerBound,
                                duration: onscreen.upperBound - onscreen.lowerBound), forKey: "chapter")
        }
        parent.addSublayer(panel)
        frameBox(CGRect(x: 35, y: 41, width: 342, height: 887), in: panel, unit: unit,
                 fill: charcoal.copy(alpha: 0.95))
        frameBox(CGRect(x: 437, y: 31, width: 1432, height: 147), in: panel, unit: unit,
                 fill: charcoal.copy(alpha: 0.96))
        arenaRule(in: panel, x: 45, y: 899, width: 320, unit: unit, tint: yellow)
        addText("COACH  /  \(card.heading)", to: panel, x: 45, y: 866, width: 320, height: 33, size: 23,
                unit: unit, color: yellow, typeface: type.upright)
        addText(card.engine.uppercased(), to: panel, x: 45, y: 789, width: 320, height: 70, size: 49,
                unit: unit, color: arenaInk, typeface: type.italic)
        addText(card.player.uppercased(), to: panel, x: 45, y: 752, width: 320, height: 30, size: 25,
                unit: unit, color: arenaMuted, typeface: type.upright)
        addText("OBSERVATION", to: panel, x: 45, y: 704, width: 320, height: 35, size: 25,
                unit: unit, color: yellow, typeface: type.upright)
        coachingParagraph(card.assessment.observation, to: panel, rect: CGRect(x: 45, y: 423, width: 320, height: 275),
                          unit: unit, size: 32, color: arenaInk)
        arenaRule(in: panel, x: 45, y: 411, width: 320, unit: unit, tint: arenaMuted.copy(alpha: 0.36) ?? arenaMuted)
        addText("UNCERTAINTY", to: panel, x: 45, y: 374, width: 320, height: 33, size: 24,
                unit: unit, color: yellow, typeface: type.upright)
        coachingParagraph(card.assessment.uncertainty, to: panel, rect: CGRect(x: 45, y: 123, width: 320, height: 244),
                          unit: unit, size: 28, color: arenaMuted)
        let timestamp = "\(Int(card.range.start))–\(Int(card.range.end))S  /  \(card.evidenceLabel)"
        addText(timestamp, to: panel, x: 45, y: 61, width: 320, height: 40, size: 22,
                unit: unit, color: yellow, typeface: type.upright)
        addText("PRACTICE", to: panel, x: 457, y: 133, width: 240, height: 33, size: 27,
                unit: unit, color: yellow, typeface: type.upright)
        coachingParagraph(card.assessment.recommendation, to: panel,
                          rect: CGRect(x: 457, y: 42, width: 1385, height: 86), unit: unit, size: 32, color: arenaInk)
    }

    static func addCoachingPause(to parent: CALayer, canvas: CGSize, type: Typography, anchor: Double,
                                 begin: Double, duration: Double) {
        guard duration > 0 else { return }
        let unit = canvas.width / 1920
        let panel = CALayer()
        panel.frame = parent.bounds; panel.opacity = 0
        parent.addSublayer(panel)
        let yellow = CGColor(red: 1, green: 0.84, blue: 0.30, alpha: 1)
        frameBox(CGRect(x: 1460, y: 997, width: 410, height: 48), in: panel, unit: unit, fill: charcoal.copy(alpha: 0.94))
        let stamp = "\(Int(anchor) / 60):\(String(format: "%02d", Int(anchor) % 60))"
        addText("PAUSED  /  \(stamp) SOURCE", to: panel, x: 1480, y: 1000, width: 370, height: 42,
                size: 28, unit: unit, color: yellow, typeface: type.upright)
        panel.add(animation("opacity", values: [1, 1], keys: [0, 1], begin: begin, duration: duration), forKey: "pause")
    }

    private static func coachingParagraph(_ text: String, to parent: CALayer, rect: CGRect,
                                          unit: CGFloat, size: CGFloat, color: CGColor) {
        let frame = CGRect(x: rect.minX * unit, y: rect.minY * unit, width: rect.width * unit, height: rect.height * unit)
        let width = max(1, Int(ceil(frame.width))), height = max(1, Int(ceil(frame.height)))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        var point = size * unit
        var setter: CTFramesetter
        repeat {
            let font = CTFontCreateWithName("HelveticaNeue" as CFString, point, nil)
            let value = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
            ])
            setter = CTFramesetterCreateWithAttributedString(value)
            let fitted = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil,
                CGSize(width: frame.width, height: .greatestFiniteMagnitude), nil)
            if fitted.height <= frame.height || point <= 18 * unit { break }
            point -= unit
        } while true
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: frame.width, height: frame.height), transform: nil)
        CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), path, nil), context)
        let layer = CALayer()
        layer.frame = frame; layer.contents = context.makeImage()
        parent.addSublayer(layer)
    }

    static func addCornerMark(_ glyph: CGImage, to parent: CALayer, canvas: CGSize) {
        let scale = min(canvas.width / 1920, canvas.height / 1080)
        let side = 56 * scale
        let margin = 44 * scale
        let panel = CALayer()
        panel.frame = CGRect(x: canvas.width - margin - side, y: canvas.height - margin - side, width: side, height: side)
        panel.backgroundColor = charcoal.copy(alpha: 0.74)
        panel.cornerRadius = 11 * scale
        panel.borderColor = CGColor(gray: 1, alpha: 0.26)
        panel.borderWidth = scale
        let letter = CALayer()
        letter.frame = CGRect(x: 13 * scale, y: 15 * scale, width: 30 * scale, height: 29 * scale)
        letter.contents = glyph
        letter.contentsGravity = .resizeAspect
        panel.addSublayer(letter)
        let underline = CALayer()
        underline.frame = CGRect(x: 13 * scale, y: 9 * scale, width: 30 * scale, height: 3 * scale)
        underline.backgroundColor = accent
        panel.addSublayer(underline)
        parent.addSublayer(panel)

        let version = CALayer()
        version.frame = CGRect(x: panel.frame.minX, y: panel.frame.minY - 21 * scale, width: side, height: 17 * scale)
        version.backgroundColor = charcoal.copy(alpha: 0.55)
        version.cornerRadius = 4 * scale
        version.opacity = 0.72
        version.contents = textImage("v\(HighlighterVersion.current)", pointSize: 12 * scale,
                                     size: version.bounds.size, centered: true)
        parent.addSublayer(version)
    }

    private static func polygon(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points)
        path.closeSubpath()
        return path
    }

    private static func animation(_ path: String, values: [CGFloat], keys: [NSNumber], begin: Double,
                                  duration: Double) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: path)
        animation.values = values.map { NSNumber(value: Double($0)) }
        animation.keyTimes = keys
        animation.beginTime = AVCoreAnimationBeginTimeAtZero + begin
        animation.duration = duration
        animation.isRemovedOnCompletion = false
        return animation
    }

    private static func textImage(_ text: String, pointSize: CGFloat, size: CGSize, centered: Bool = false,
                                  color: CGColor? = nil, typeface: CGFont? = nil) -> CGImage? {
        let font = typeface.map { CTFontCreateWithGraphicsFont($0, pointSize, nil, nil) }
            ?? CTFontCreateWithName("HelveticaNeue-CondensedBlack" as CFString, pointSize, nil)
        let label = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        let width = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(label), nil, nil, nil)
        let fitted = CTFontCreateCopyWithAttributes(font, pointSize * min(1, (size.width - 3) / max(width, 1)), nil, nil)
        return MontageExporter.titleImage(text, font: fitted, size: size, centered: centered, color: color)
    }

    private static func loadImage(_ url: URL?, maxPixels: Int) -> CGImage? {
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return decodedImage(source, maxPixels: maxPixels)
    }

    private static func decodedImage(_ source: CGImageSource, maxPixels: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    }
}
