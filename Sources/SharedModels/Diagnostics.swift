import Foundation

public struct DiagnosticEntry: Codable, Sendable, Identifiable {
    public enum Area: String, Codable, Sendable { case processing, folders, publishing, instances, server }
    public enum Level: String, Codable, Sendable { case info, warning, error }
    public let id: UUID
    public let time: Date
    public let area: Area
    public let level: Level
    public let reference: String?
    public let message: String

    public init(area: Area, level: Level, reference: String? = nil, message: String, time: Date = Date()) {
        id = UUID()
        self.time = time
        self.area = area
        self.level = level
        self.reference = reference
        self.message = Self.redact(message)
    }

    public static func redact(_ value: String) -> String {
        let patterns = [
            #"(?i)https?://[^\s/]+/api(?:/v\d+)?/webhooks/[^\s]+"#,
            #"(?i)\b(?:Bearer\s+|hl_peer_|ftk_)[A-Za-z0-9._~+/=-]+"#,
            #"(?i)https?://[^/\s]+:[^@\s]+@[^/\s]+"#,
        ]
        var text = value
        for pattern in patterns { text = text.replacingOccurrences(of: pattern, with: "[redacted]", options: .regularExpression) }
        return String(text.prefix(3_000))
    }
}
