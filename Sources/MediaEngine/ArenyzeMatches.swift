import Darwin
import Foundation
import SharedModels

/// The documented recent-match endpoint. Requests are initiated by the owner.
public actor ArenyzeMatches {
    public enum LookupError: Error { case unauthorized, quota, busy, missingKey, unknownPlayer, unavailable }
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

    private struct Player: Decodable {
        let embarkName: String
        let currentScore: Int?
        let currentLeague: String?
        let currentRankFormer: Bool?
        let clubTag: String?
    }

    private let environmentKey: String?
    private let keyFile: URL?
    private var savedKey: String?
    private var loadedKey = false
    private let send: Transport
    private let clock = ContinuousClock()
    private var cache: [String: Cached] = [:]
    private var profiles: [String: (storedAt: ContinuousClock.Instant, player: RankedPlayerLookup)] = [:]
    private var loading = false
    private var nextAllowed: ContinuousClock.Instant?

    public init?(apiKey: String?, transport: @escaping Transport = ArenyzeMatches.fetch) {
        guard let key = Self.validatedKey(apiKey) else { return nil }
        environmentKey = key
        keyFile = nil
        send = transport
    }

    public init(storage: URL, webRoot: URL, environmentKey: String?, transport: @escaping Transport = ArenyzeMatches.fetch) {
        self.environmentKey = Self.validatedKey(environmentKey)
        let directory = storage.resolvingSymlinksInPath().standardizedFileURL
        let publicPath = webRoot.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        let storagePath = directory.path.lowercased()
        keyFile = storagePath == publicPath || storagePath.hasPrefix(publicPath == "/" ? "/" : publicPath + "/")
            ? nil : directory.appendingPathComponent(".arenyze-api-key")
        send = transport
    }

    public func settings() throws -> ArenyzeSettingsStatus {
        _ = try key()
        return ArenyzeSettingsStatus(keySource: savedKey != nil ? .settings : environmentKey != nil ? .environment : .none,
                                     canSaveKey: keyFile != nil)
    }

    public func updateKey(_ value: String?) throws -> ArenyzeSettingsStatus {
        guard !loading else { throw LookupError.busy }
        guard let keyFile else { throw PlatformError.invalid("Keep the app’s storage outside the public WebUI directory to save an API key.") }
        if let value {
            guard let validated = Self.validatedKey(value) else { throw PlatformError.invalid("Enter a valid Arenyze API key.") }
            let staging = keyFile.deletingLastPathComponent().appendingPathComponent(".arenyze-\(UUID().uuidString).tmp")
            let descriptor = open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard descriptor >= 0 else { throw PlatformError.database("Cannot create the private Arenyze key file.") }
            defer { _ = unlink(staging.path) }
            let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try file.write(contentsOf: Data(validated.utf8))
            try file.synchronize()
            try file.close()
            guard rename(staging.path, keyFile.path) == 0 else { throw PlatformError.database("Cannot save the private Arenyze key file.") }
            savedKey = validated
        } else {
            guard unlink(keyFile.path) == 0 || errno == ENOENT else {
                throw PlatformError.database("Cannot remove the private Arenyze key file.")
            }
            savedKey = nil
        }
        loadedKey = true
        cache.removeAll()
        profiles.removeAll()
        nextAllowed = nil
        return try settings()
    }

    private static func validatedKey(_ input: String?) -> String? {
        guard let key = input?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
              key.utf8.count <= 512, key.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return key
    }

    private func key() throws -> String? {
        if !loadedKey, let keyFile {
            let descriptor = open(keyFile.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            if descriptor < 0 {
                guard errno == ENOENT else { throw PlatformError.database("Cannot open the private Arenyze key file.") }
            } else {
                let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                defer { try? file.close() }
                var info = stat()
                guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                      info.st_mode & 0o077 == 0, info.st_uid == geteuid(), (1...512).contains(info.st_size),
                      let data = try file.read(upToCount: 513), data.count == info.st_size,
                      let valid = Self.validatedKey(String(data: data, encoding: .utf8)) else {
                    throw PlatformError.database("The Arenyze API key needs a private regular file owned by the server user.")
                }
                savedKey = valid
            }
            loadedKey = true
        }
        return savedKey ?? environmentKey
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

        let data = try await fetchPlayer(name, suffix: "/matches?limit=50")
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

    public func ranked(for embarkID: String) async throws -> RankedPlayerLookup {
        let name = try MatchSnapshot.validatedEmbarkID(embarkID)
        let identifier = name.lowercased()
        if let saved = profiles[identifier], clock.now - saved.storedAt < .seconds(90) { return saved.player }
        guard !loading else { throw LookupError.busy }
        if let nextAllowed, clock.now < nextAllowed { throw LookupError.quota }
        loading = true
        defer { loading = false }
        let player = try await JSONDecoder().decode(Player.self, from: fetchPlayer(name, suffix: ""))
        let ranked = player.currentRankFormer != true && player.currentScore.map { (0...999_999_999).contains($0) } == true
        let result = try RankedPlayerLookup(embarkID: MatchSnapshot.validatedEmbarkID(player.embarkName),
                                            score: ranked ? player.currentScore : nil,
                                            league: ranked ? player.currentLeague : nil, clubTag: player.clubTag)
        profiles = profiles.filter { clock.now - $0.value.storedAt < .seconds(90) }
        if profiles.count >= 16, let oldest = profiles.min(by: { $0.value.storedAt < $1.value.storedAt })?.key {
            profiles[oldest] = nil
        }
        profiles[identifier] = (clock.now, result)
        return result
    }

    private func fetchPlayer(_ name: String, suffix: String) async throws -> Data {
        guard let apiKey = try key() else { throw LookupError.missingKey }
        let pathCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let pathName = name.addingPercentEncoding(withAllowedCharacters: pathCharacters),
              let url = URL(string: "https://public-api.arenyze.com/thefinals/api/player/\(pathName)\(suffix)") else {
            throw PlatformError.invalid("The Embark ID could not be encoded.")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue(apiKey, forHTTPHeaderField: "api-key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await send(request)
        switch response.statusCode {
        case 200: return data
        case 401, 403: throw LookupError.unauthorized
        case 404: throw LookupError.unknownPlayer
        case 429:
            let requested = response.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init) ?? 60
            nextAllowed = clock.now + .seconds(max(1, min(requested, 3600)))
            throw LookupError.quota
        default: throw LookupError.unavailable
        }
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
