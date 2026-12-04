import Foundation

public struct HUDRegion: Codable, Sendable, Equatable {
    public var id: String; public var x: Double; public var y: Double; public var width: Double; public var height: Double
    public init(id: String, x: Double, y: Double, width: Double, height: Double) { self.id = id; self.x = x; self.y = y; self.width = width; self.height = height }
    public func validate() throws {
        let tolerance = 1e-9
        guard !id.isEmpty, [x,y,width,height].allSatisfy(\.isFinite), x >= 0, y >= 0, width > 0, height > 0,
              x < 1, y < 1, x + width <= 1 + tolerance, y + height <= 1 + tolerance else {
            throw PlatformError.invalid("HUD region \(id) is outside normalized top-left bounds")
        }
    }
}
public struct OCRRule: Codable, Sendable {
    public var regionID: String; public var contains: String; public var eventKind: String; public var minimumConfidence: Double
}
public struct HUDProfile: Codable, Sendable {
    public var id: String; public var version: Int; public var game: String; public var gameVersion: String
    public var calibrated: Bool; public var languages: [String]; public var regions: [HUDRegion]; public var rules: [OCRRule]
    public init(id: String = "the-finals-uncalibrated", version: Int = 1, game: String = "the-finals", gameVersion: String = "unknown", calibrated: Bool = false, languages: [String] = ["en-US"], regions: [HUDRegion] = [], rules: [OCRRule] = []) { self.id = id; self.version = version; self.game = game; self.gameVersion = gameVersion; self.calibrated = calibrated; self.languages = languages; self.regions = regions; self.rules = rules }
    public func validate() throws {
        guard version > 0, Set(regions.map(\.id)).count == regions.count else { throw PlatformError.invalid("Invalid profile version or duplicate region IDs") }
        try regions.forEach { try $0.validate() }
        for rule in rules {
            guard regions.contains(where: { $0.id == rule.regionID }), !rule.contains.isEmpty, !rule.eventKind.isEmpty, (0...1).contains(rule.minimumConfidence) else { throw PlatformError.invalid("Invalid OCR rule") }
        }
        guard calibrated || rules.isEmpty else { throw PlatformError.invalid("Uncalibrated profiles cannot emit gameplay events") }
    }

    public func validateDraft() throws {
        guard !calibrated, rules.isEmpty, version > 0, game == "the-finals",
              id.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}$"#, options: .regularExpression) != nil,
              gameVersion.utf8.count <= 120, regions.count <= 32,
              !languages.isEmpty, languages.count <= 3, languages.allSatisfy({
                  $0.range(of: #"^[a-zA-Z]{2,3}(?:-[a-zA-Z0-9]{2,8}){0,2}$"#, options: .regularExpression) != nil
              }), regions.allSatisfy({ $0.id.utf8.count <= 64 }) else {
            throw PlatformError.invalid("Use a draft THE FINALS profile with a short ID, valid language codes, and up to 32 regions.")
        }
        try validate()
    }
}

public struct HUDInspectionRequest: Codable, Sendable {
    public let time: Double
    public let region: HUDRegion?
    public let languages: [String]?
    public let luminance: Bool?

    public init(time: Double, region: HUDRegion? = nil, languages: [String]? = nil, luminance: Bool? = nil) {
        self.time = time; self.region = region; self.languages = languages; self.luminance = luminance
    }
}

public struct HUDInspection: Codable, Sendable {
    public struct Image: Codable, Sendable {
        public let width: Int
        public let height: Int
        public let jpeg: Data
        public init(width: Int, height: Int, jpeg: Data) { self.width = width; self.height = height; self.jpeg = jpeg }
    }

    public struct Line: Codable, Sendable {
        public let text: String
        public let confidence: Double
        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double

        public init(text: String, confidence: Double, x: Double, y: Double, width: Double, height: Double) {
            self.text = text; self.confidence = confidence
            self.x = x; self.y = y; self.width = width; self.height = height
        }
    }

    public let time: Double
    public let frame: Image
    public let crop: Image?
    public let lines: [Line]

    public init(time: Double, frame: Image, crop: Image?, lines: [Line]) {
        self.time = time; self.frame = frame; self.crop = crop; self.lines = lines
    }
}
