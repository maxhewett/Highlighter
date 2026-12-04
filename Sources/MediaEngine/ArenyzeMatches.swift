import Darwin
import Foundation
import SharedModels

/// Provider clients use separate credentials and caches. Lookups are initiated by the owner.
public actor ArenyzeMatches {
    public enum Service: Sendable {
        case arenyze, finalsID
        public var name: String { self == .arenyze ? "Arenyze" : "finals.id" }
        var keyFile: String { self == .arenyze ? ".arenyze-api-key" : ".finals-id-api-key" }
    }
    public enum LookupError: Error { case unauthorized, forbidden, quota, busy, missingKey, unknownPlayer, unavailable }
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

    private struct FinalsAccount: Decodable {
        let username: String?
    }

    private struct FinalsCard: Decodable {
        struct Rank: Decodable { let score: Int?; let leagueName: String? }
        let username: String?
        let ranked: Rank?
        let rankScoreHidden: Bool
    }

    private struct FinalsPage: Decodable {
        struct Row: Decodable {
            struct Round: Decodable { let map: String? }
            struct Finish: Decodable { let place: Int; let exact: Bool }
            let matchId: String
            let mode: String
            let gameMode: String?
            let startedAt: Date?
            let endedAt: Date?
            let kills: Int?
            let deaths: Int?
            let finish: Finish?
            let rounds: [Round]?
            let `private`: Bool?
        }
        let results: [Row]
    }

    public nonisolated let service: Service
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
        guard let key = Self.validatedKey(apiKey, service: .arenyze) else { return nil }
        service = .arenyze
        environmentKey = key
        keyFile = nil
        send = transport
    }

    public init(storage: URL, webRoot: URL, environmentKey: String?, service: Service = .arenyze,
                transport: @escaping Transport = ArenyzeMatches.fetch) {
        self.service = service
        self.environmentKey = Self.validatedKey(environmentKey, service: service)
        let directory = storage.resolvingSymlinksInPath().standardizedFileURL
        let publicPath = webRoot.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        let storagePath = directory.path.lowercased()
        keyFile = storagePath == publicPath || storagePath.hasPrefix(publicPath == "/" ? "/" : publicPath + "/")
            ? nil : directory.appendingPathComponent(service.keyFile)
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
            guard let validated = Self.validatedKey(value, service: service) else {
                throw PlatformError.invalid("Enter a valid \(service.name) API key.")
            }
            let staging = keyFile.deletingLastPathComponent().appendingPathComponent("\(service.keyFile)-\(UUID().uuidString).tmp")
            let descriptor = open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard descriptor >= 0 else { throw PlatformError.database("Cannot create the private \(service.name) key file.") }
            defer { _ = unlink(staging.path) }
            let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try file.write(contentsOf: Data(validated.utf8))
            try file.synchronize()
            try file.close()
            guard rename(staging.path, keyFile.path) == 0 else { throw PlatformError.database("Cannot save the private \(service.name) key file.") }
            savedKey = validated
        } else {
            guard unlink(keyFile.path) == 0 || errno == ENOENT else {
                throw PlatformError.database("Cannot remove the private \(service.name) key file.")
            }
            savedKey = nil
        }
        loadedKey = true
        cache.removeAll()
        profiles.removeAll()
        nextAllowed = nil
        return try settings()
    }

    private static func validatedKey(_ input: String?, service: Service) -> String? {
        guard let key = input?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
              service != .finalsID || (key.hasPrefix("ftk_") && key.count > 4),
              key.utf8.count <= 512, key.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return key
    }

    private func key() throws -> String? {
        if !loadedKey, let keyFile {
            let descriptor = open(keyFile.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            if descriptor < 0 {
                guard errno == ENOENT else { throw PlatformError.database("Cannot open the private \(service.name) key file.") }
            } else {
                let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                defer { try? file.close() }
                var info = stat()
                guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                      info.st_mode & 0o077 == 0, info.st_uid == geteuid(), (1...512).contains(info.st_size),
                      let data = try file.read(upToCount: 513), data.count == info.st_size,
                      let valid = Self.validatedKey(String(data: data, encoding: .utf8), service: service) else {
                    throw PlatformError.database("The \(service.name) API key needs a private regular file owned by the server user.")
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

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            if let parsed = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value) { return parsed }
            return try Date.ISO8601FormatStyle().parse(value)
        }
        let matches: [MatchSnapshot]
        switch service {
        case .arenyze:
            let page = try await decoder.decode(Page.self, from: fetchPlayer(name, suffix: "/matches?limit=50"))
            let canonicalName = try MatchSnapshot.validatedEmbarkID(page.embarkName)
            matches = try page.matches.prefix(50).map { entry in
                try MatchSnapshot(source: .arenyze, providerID: entry.id,
                                  url: URL(string: "https://thefinals.arenyze.com/match/\(entry.id.uuidString.lowercased())"),
                                  embarkID: canonicalName, map: entry.map, mode: entry.mode.name,
                                  startedAt: entry.startedAt, endedAt: entry.endedAt, placement: entry.placement,
                                  stats: entry.stats ?? .init(), recordedByPlayer: entry.recordedByPlayer).validated()
            }
        case .finalsID:
            let page = try await decoder.decode(FinalsPage.self, from: fetchPlayer(name, suffix: "/matches?limit=12"))
            let sourceURL = try URL(string: "https://finals.id/player/\(Self.encodedName(name))")
            matches = page.results.prefix(12).compactMap { row in
                guard row.private != true else { return nil }
                let maps = Set((row.rounds ?? []).compactMap(\.map))
                let dated = row.startedAt != nil && row.endedAt != nil
                return try? MatchSnapshot(source: .finalsID, url: sourceURL, embarkID: name,
                    map: maps.count == 1 ? maps.first : nil, mode: row.gameMode ?? row.mode,
                    startedAt: dated ? row.startedAt : nil, endedAt: dated ? row.endedAt : nil,
                    placement: row.finish?.exact == true ? row.finish?.place : nil,
                    stats: MatchStats(eliminations: row.kills, deaths: row.deaths), providerMatchID: row.matchId).validated()
            }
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
        let data = try await fetchPlayer(name, suffix: "")
        let result: RankedPlayerLookup
        switch service {
        case .arenyze:
            let player = try JSONDecoder().decode(Player.self, from: data)
            let ranked = player.currentRankFormer != true && player.currentScore.map { (0...999_999_999).contains($0) } == true
            result = try RankedPlayerLookup(embarkID: MatchSnapshot.validatedEmbarkID(player.embarkName),
                                            score: ranked ? player.currentScore : nil,
                                            league: ranked ? player.currentLeague : nil, clubTag: player.clubTag, source: .arenyze)
        case .finalsID:
            let card = try JSONDecoder().decode(FinalsCard.self, from: data)
            let ranked = !card.rankScoreHidden && card.ranked?.score.map { (0...999_999_999).contains($0) } == true
            result = try RankedPlayerLookup(embarkID: MatchSnapshot.validatedEmbarkID(card.username ?? name),
                                            score: ranked ? card.ranked?.score : nil,
                                            league: ranked ? card.ranked?.leagueName : nil, clubTag: nil, source: .finalsID)
        }
        profiles = profiles.filter { clock.now - $0.value.storedAt < .seconds(90) }
        if profiles.count >= 16, let oldest = profiles.min(by: { $0.value.storedAt < $1.value.storedAt })?.key {
            profiles[oldest] = nil
        }
        profiles[identifier] = (clock.now, result)
        return result
    }

    public func accountUsername() async throws -> String? {
        guard service == .finalsID else { throw LookupError.unavailable }
        guard !loading else { throw LookupError.busy }
        if let nextAllowed, clock.now < nextAllowed { throw LookupError.quota }
        loading = true
        defer { loading = false }
        let data = try await fetchPath("/v1/me")
        let username = try JSONDecoder().decode(FinalsAccount.self, from: data).username
        return username.flatMap { try? MatchSnapshot.validatedEmbarkID($0) }
    }

    private static func encodedName(_ name: String) throws -> String {
        let pathCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let path = name.addingPercentEncoding(withAllowedCharacters: pathCharacters) else {
            throw PlatformError.invalid("The Embark ID could not be encoded.")
        }
        return path
    }

    private func fetchPlayer(_ name: String, suffix: String) async throws -> Data {
        let prefix = service == .arenyze ? "/thefinals/api/player/" : "/v1/profiles/"
        return try await fetchPath(prefix + Self.encodedName(name) + suffix)
    }

    private func fetchPath(_ path: String) async throws -> Data {
        guard let apiKey = try key() else { throw LookupError.missingKey }
        let host = service == .arenyze ? "https://public-api.arenyze.com" : "https://api.finals.id"
        guard let url = URL(string: host + path) else { throw LookupError.unavailable }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        if service == .finalsID { request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization") }
        else { request.setValue(apiKey, forHTTPHeaderField: "api-key") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await send(request)
        switch response.statusCode {
        case 200: return data
        case 401: throw LookupError.unauthorized
        case 403: throw service == .finalsID ? LookupError.forbidden : LookupError.unauthorized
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
