import Foundation
import SharedModels
import VideoEngine

struct DiscordWebhook: Codable, Sendable, Equatable {
    let url: URL
    let id: String
    let thread: String?

    init(_ value: String) throws {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.utf8.count <= 350,
              let parts = URLComponents(string: raw), parts.scheme == "https",
              ["discord.com", "discordapp.com"].contains(parts.host?.lowercased() ?? ""),
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              parts.percentEncodedPath.range(of: #"^/api(?:/v10)?/webhooks/[0-9]{16,22}/[A-Za-z0-9_-]{20,160}$"#,
                                            options: .regularExpression) != nil else {
            throw PlatformError.invalid("Paste a Discord HTTPS webhook URL from the channel settings.")
        }
        let path = parts.percentEncodedPath.split(separator: "/")
        id = String(path[path.count - 2])
        let token = String(path[path.count - 1])
        let query = parts.queryItems ?? []
        guard query.count <= 1, query.allSatisfy({
            $0.name == "thread_id" && $0.value.map(Self.snowflake) == true
        }) else { throw PlatformError.invalid("The webhook can include one Discord thread ID.") }
        thread = query.first?.value
        var endpoint = URLComponents()
        endpoint.scheme = "https"
        endpoint.host = "discord.com"
        endpoint.path = "/api/v10/webhooks/\(id)/\(token)"
        endpoint.queryItems = [URLQueryItem(name: "wait", value: "true")] + query
        guard let url = endpoint.url else { throw PlatformError.invalid("Invalid Discord webhook URL.") }
        self.url = url
    }

    var destination: String { thread.map { "\(id)-\($0)" } ?? id }

    var connectionRequest: URLRequest {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.query = nil
        var request = URLRequest(url: parts?.url ?? url)
        request.timeoutInterval = 10
        request.httpMethod = "GET"
        return request
    }

    func confirmedConnection(data: Data, response: HTTPURLResponse) throws -> DiscordWebhookConnection {
        if response.statusCode == 429 {
            throw PlatformError.invalid("Discord rate limited the check. Try again shortly.")
        }
        guard response.statusCode == 200,
              let value = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              value["id"] as? String == id, value["type"] as? Int == 1 else {
            throw PlatformError.invalid("Discord did not verify this incoming webhook. Check the URL and channel.")
        }
        let channelLink: String?
        if let guild = value["guild_id"] as? String, Self.snowflake(guild),
           let channel = value["channel_id"] as? String, Self.snowflake(channel) {
            channelLink = "https://discord.com/channels/\(guild)/\(channel)"
        } else {
            channelLink = nil
        }
        return DiscordWebhookConnection(name: (value["name"] as? String).map { String($0.prefix(80)) }, channelURL: channelLink)
    }

    static func snowflake(_ text: String) -> Bool {
        (16...22).contains(text.utf8.count) && text.utf8.allSatisfy { (48...57).contains($0) }
    }
}

public struct DiscordTransport: Sendable {
    public typealias Send = @Sendable (URLRequest, Data) async throws -> (Data, HTTPURLResponse)
    private typealias Upload = @Sendable (URLRequest, URL?) async throws -> (Data, HTTPURLResponse)
    let send: @Sendable (URLRequest, URL?) async throws -> (Data, HTTPURLResponse)

    public init(send: @escaping Send) {
        self.send = { request, file in
            try await send(request, file.map { try Data(contentsOf: $0, options: .mappedIfSafe) } ?? Data())
        }
    }

    private init(upload: @escaping Upload) { self.send = upload }

    public static let live = Self(upload: { request, payload in
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 900
        let session = URLSession(configuration: config, delegate: RejectWebhookRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response): (Data, URLResponse)
        if let payload {
            (data, response) = try await session.upload(for: request, fromFile: payload)
        } else {
            (data, response) = try await session.data(for: request)
        }
        guard let http = response as? HTTPURLResponse else { throw DiscordSendError.uncertain }
        return (data, http)
    })
}

enum DiscordSendError: Error {
    case uncertain
    case rateLimit(Double)
    case rejected(String)
    case attachmentTooLarge
}

private final class RejectWebhookRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct DiscordPost: Sendable {
    let messageID: String
    let messageURL: String?

    static func makeRequest(webhook: DiscordWebhook, source: URL, reel: DiscordReel, maxBytes: Int,
                            multipart: URL) throws -> URLRequest {
        let count = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard count > 0, count <= maxBytes else {
            throw PlatformError.media("The reel attachment is unavailable or exceeds the upload budget.")
        }
        let boundary = "highlighter-\(UUID().uuidString)"
        let filename = reel.kind == .daily ? "daily-highlights-\(reel.day).mp4" : "highlighter-\(reel.day).mp4"
        var fields: [[String: Any]] = [
            ["name": reel.kind == .daily ? "Clips" : "Plays", "value": String(reel.clipCount), "inline": true],
            ["name": "Duration", "value": "\(Int(reel.artifact.duration.rounded())) sec", "inline": true],
        ]
        if let counts = reel.counts {
            for (label, count) in [("Eliminations", counts.eliminations), ("Team wipes", counts.teamWipes),
                                   ("Objective plays", counts.objectives)] where count > 0 {
                fields.append(["name": label, "value": String(count), "inline": true])
            }
        }
        let payload: [String: Any] = [
            "embeds": [["title": String(reel.title.prefix(180)), "description": reel.day,
                        "color": 0xD21F3C, "fields": fields, "footer": ["text": "Highlighter"]]],
            "allowed_mentions": ["parse": [String]()],
            "attachments": [["id": 0, "filename": filename]],
        ]
        guard FileManager.default.createFile(atPath: multipart.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw PlatformError.media("Could not stage the Discord upload in local storage.")
        }
        let output = try FileHandle(forWritingTo: multipart)
        defer { try? output.close() }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        try output.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"payload_json\"\r\nContent-Type: application/json\r\n\r\n".utf8))
        try output.write(contentsOf: try JSONSerialization.data(withJSONObject: payload))
        try output.write(contentsOf: Data("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"files[0]\"; filename=\"\(filename)\"\r\nContent-Type: video/mp4\r\n\r\n".utf8))
        var written = 0
        while let data = try input.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation()
            written += data.count
            guard written <= count else { throw PlatformError.media("The reel attachment changed before delivery.") }
            try output.write(contentsOf: data)
        }
        guard written == count else { throw PlatformError.media("The reel attachment changed before delivery.") }
        try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        try output.close()
        var request = URLRequest(url: webhook.url)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        return request
    }

    static func confirmed(data: Data, response: HTTPURLResponse) throws -> Self {
        let status = response.statusCode
        if status == 429 {
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let delay = (body?["retry_after"] as? Double) ?? Double(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 30
            throw DiscordSendError.rateLimit(delay.isFinite ? min(24 * 3600, max(delay, 1)) : 30)
        }
        if (400..<500).contains(status) {
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let code = body?["code"] as? Int
            if status == 413 || code == 40005 { throw DiscordSendError.attachmentTooLarge }
            if code == 220001 || code == 220002 {
                throw DiscordSendError.rejected("Discord requires a thread destination. Use a regular text channel or save a webhook URL with the thread ID.")
            }
            let message = switch status {
            case 401, 403, 404: "Discord rejected the webhook. Replace it or check its channel permissions."
            default: "Discord rejected the post (HTTP \(status)\(code.map { ", Discord code \($0)" } ?? ""))."
            }
            throw DiscordSendError.rejected(message)
        }
        guard (200..<300).contains(status),
              let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = body["id"] as? String, DiscordWebhook.snowflake(id) else { throw DiscordSendError.uncertain }
        let link: String?
        if let guild = body["guild_id"] as? String, DiscordWebhook.snowflake(guild),
           let channel = body["channel_id"] as? String, DiscordWebhook.snowflake(channel) {
            link = "https://discord.com/channels/\(guild)/\(channel)/\(id)"
        } else {
            link = nil
        }
        return Self(messageID: id, messageURL: link)
    }
}
