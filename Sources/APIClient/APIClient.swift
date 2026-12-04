import Foundation
import SharedModels

public struct HighlighterAPI: Sendable {
    public let baseURL: URL
    public init(baseURL: URL) { self.baseURL = baseURL }
    public func url(_ path: String) -> URL { path.split(separator: "/").reduce(baseURL) { $0.appendingPathComponent(String($1)) } }
    public func library() async throws -> LibrarySnapshot { try await request("api/v1/library") }
    public func scan() async throws { let _: ServerStatus = try await request("api/v1/scan", method: "POST") }
    public func retry(_ id: UUID) async throws { let _: ServerStatus = try await request("api/v1/jobs/\(id)/retry", method: "POST") }
    public func cancel(_ id: UUID) async throws { let _: ServerStatus = try await request("api/v1/jobs/\(id)/cancel", method: "POST") }
    public func favorite(_ id: UUID, value: Bool) async throws -> Recording { try await request("api/v1/recordings/\(id)/favorite?value=\(value)", method: "POST") }
    public func mediaURL(_ id: UUID) -> URL { url("api/v1/recordings/\(id)/stream") }
    public func thumbnailURL(_ id: UUID) -> URL { url("api/v1/recordings/\(id)/thumbnail") }
    private func request<T: Decodable>(_ path: String, method: String = "GET") async throws -> T {
        let target = URL(string: path, relativeTo: baseURL.appendingPathComponent("/"))!.absoluteURL
        var request = URLRequest(url: target); request.httpMethod = method; request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw PlatformError.media("Server request failed: \(String(decoding: data.prefix(500), as: UTF8.self))") }
        return try JSONCoding.decoder().decode(T.self, from: data)
    }
}
