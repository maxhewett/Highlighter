import Foundation
import SharedModels

/// The documented recent-match endpoint. Requests are initiated by the owner.
public actor ArenyzeMatches {
    public enum LookupError: Error { case unauthorized, quota, busy, unavailable }
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private struct Page: Decodable {
        let embarkName: String
        let matches: [Entry]
    }

    private struct Entry: Decodable {
        struct Mode: Decodable { let name: String }
        let id: UUID
        let mode: Mode
        let map: String?
        let startedAt: Date
        let endedAt: Date
        let placement: Int?
        let stats: MatchStats?
        let recordedByPlayer: Bool?
    }

    private struct Cached {
        let storedAt: ContinuousClock.Instant
        let matches: [MatchSnapshot]
    }

    private let apiKey: String
    private let send: Transport
    private let clock = ContinuousClock()
    private var cache: [String: Cached] = [:]
    private var loading = false
    private var nextAllowed: ContinuousClock.Instant?

    public init?(apiKey: String?, transport: @escaping Transport = ArenyzeMatches.fetch) {
        guard let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
              key.utf8.count <= 512, key.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        self.apiKey = key
        send = transport
    }

    public func recent(for embarkID: String) async throws -> [MatchSnapshot] {
        let name = try MatchSnapshot.validatedEmbarkID(embarkID)
        let identifier = name.lowercased()
        if let saved = cache[identifier], clock.now - saved.storedAt < .seconds(90) {
            return saved.matches
        }
        guard !loading else { throw LookupError.busy }
        if let nextAllowed, clock.now < nextAllowed { throw LookupError.quota }
        loading = true
        defer { loading = false }

        let pathCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let pathName = name.addingPercentEncoding(withAllowedCharacters: pathCharacters),
              let url = URL(string: "https://public-api.arenyze.com/thefinals/api/player/\(pathName)/matches?limit=50") else {
            throw PlatformError.invalid("The Embark ID could not be encoded.")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue(apiKey, forHTTPHeaderField: "api-key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await send(request)

        switch response.statusCode {
        case 200:
            break
        case 401, 403:
            throw LookupError.unauthorized
        case 429:
            let requested = response.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init) ?? 60
            nextAllowed = clock.now + .seconds(max(1, min(requested, 3600)))
            throw LookupError.quota
        default:
            throw LookupError.unavailable
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            if let parsed = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value) { return parsed }
            return try Date.ISO8601FormatStyle().parse(value)
        }
        let page = try decoder.decode(Page.self, from: data)
        let canonicalName = try MatchSnapshot.validatedEmbarkID(page.embarkName)
        let matches = try page.matches.prefix(50).map { entry in
            try MatchSnapshot(source: .arenyze, providerID: entry.id,
                              url: URL(string: "https://thefinals.arenyze.com/match/\(entry.id.uuidString.lowercased())"),
                              embarkID: canonicalName, map: entry.map, mode: entry.mode.name,
                              startedAt: entry.startedAt, endedAt: entry.endedAt, placement: entry.placement,
                              stats: entry.stats ?? .init(), recordedByPlayer: entry.recordedByPlayer).validated()
        }
        cache = cache.filter { clock.now - $0.value.storedAt < .seconds(90) }
        if cache.count >= 16, let oldest = cache.min(by: { $0.value.storedAt < $1.value.storedAt })?.key {
            cache[oldest] = nil
        }
        cache[identifier] = Cached(storedAt: clock.now, matches: matches)
        return matches
    }

    public static func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 18
        let session = URLSession(configuration: configuration, delegate: RejectMatchRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw LookupError.unavailable }
        guard http.statusCode == 200 else { return (Data(), http) }
        let limit = 512 * 1024
        guard http.expectedContentLength <= limit else { throw LookupError.unavailable }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw LookupError.unavailable }
            data.append(byte)
        }
        return (data, http)
    }
}

private final class RejectMatchRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
