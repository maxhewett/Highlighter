import Darwin
import Foundation
import SharedModels

/// Provider clients use separate credentials and caches.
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

    private struct HistoryKey: Hashable {
        let player: String
        let earliestDay: Date?
    }

    private struct Player: Decodable {
        let embarkName: String
        let currentScore: Int?
        let currentLeague: String?
        let currentRankFormer: Bool?
        let clubTag: String?
    }

    private struct FinalsAccount: Decodable {
        struct Discord: Decodable {
            let id: String
            let username: String?
            let avatar: String?
        }
        let username: String?
        let discord: Discord?
    }

    struct AccountIdentity: Sendable {
        let embarkID: String
        let discordUserID: String?
        let discordUsername: String?
        let discordAvatar: String?
    }

    private struct FinalsCard: Decodable {
        struct Rank: Decodable { let score: Int?; let leagueName: String?; let capturedAt: Date? }
        let username: String?
        let ranked: Rank?
        let rankScoreHidden: Bool
    }

    private struct FinalsPage: Decodable {
        struct Row: Decodable {
            struct Round: Decodable {
                let map: String?
                let roundId: String?
                let startedAt: Date?
                let endedAt: Date?
                let `private`: Bool?
            }
            struct Finish: Decodable { let place: Int; let exact: Bool }
            struct Tournament: Decodable { let live: Bool; let bracketAvailable: Bool; let rsDelta: Int? }
            let matchId: String
            let mode: String
            let gameMode: String?
            let startedAt: Date?
            let endedAt: Date?
            let kills: Int?
            let deaths: Int?
            let finish: Finish?
            let rounds: [Round]?
            let tournament: Tournament?
            let `private`: Bool?
        }
        let results: [Row]
        let nextCursor: String?
    }

    public nonisolated let service: Service
    private let environmentKey: String?
    private let keyFile: URL?
    private var savedKey: String?
    private var loadedKey = false
    private let send: Transport
    private let clock = ContinuousClock()
    private var cache: [HistoryKey: Cached] = [:]
    private var profiles: [String: (storedAt: ContinuousClock.Instant, player: RankedPlayerLookup)] = [:]
    private var account: (storedAt: ContinuousClock.Instant, identity: AccountIdentity?)?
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
        account = nil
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

    public func recent(for embarkID: String, covering recording: RecordingMatchClock? = nil,
                       since minimum: Date? = nil) async throws -> [MatchSnapshot] {
        let name = try MatchSnapshot.validatedEmbarkID(embarkID)
        let lowerBound = minimum ?? recording.map { $0.timestamp.addingTimeInterval(-$0.duration) }
        let earliestDay = service == .finalsID ? lowerBound.map {
            let earliest = $0.timeIntervalSince1970
            return Date(timeIntervalSince1970: floor(earliest / 86_400) * 86_400)
        } : nil
        let identifier = HistoryKey(player: name.lowercased(), earliestDay: earliestDay)
        if let saved = cache[identifier], clock.now - saved.storedAt < .seconds(90) {
            return saved.matches
        }
        guard !loading else { throw LookupError.busy }
        if let nextAllowed, clock.now < nextAllowed { throw LookupError.quota }
        loading = true
        defer { loading = false }

        let decoder = Self.providerDecoder()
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
            if let earliestDay {
                matches = try await finalsHistory(for: name, since: earliestDay, decoder: decoder)
            } else {
                let page = try await decoder.decode(FinalsPage.self, from: fetchPlayer(name, suffix: "/matches?limit=12"))
                matches = page.results.prefix(12).compactMap { Self.finalsMatch($0, username: name) }
            }
        }
        cache = cache.filter { clock.now - $0.value.storedAt < .seconds(90) }
        if cache.count >= 16, let oldest = cache.min(by: { $0.value.storedAt < $1.value.storedAt })?.key {
            cache[oldest] = nil
        }
        cache[identifier] = Cached(storedAt: clock.now, matches: matches)
        return matches
    }

    private func finalsHistory(for name: String, since earliestDay: Date, decoder: JSONDecoder) async throws -> [MatchSnapshot] {
        var matches: [MatchSnapshot] = []
        var seenMatches = Set<String>()
        var cursor: String?
        var seenCursors = Set<String>()
        for _ in 0..<3 {
            var path = "/matches?limit=25&season=lifetime"
            if let cursor { path += "&cursor=" + (try Self.encodedName(cursor)) }
            let page = try await decoder.decode(FinalsPage.self, from: fetchPlayer(name, suffix: path))
            matches += page.results.compactMap { row in
                guard let match = Self.finalsMatch(row, username: name), seenMatches.insert(row.matchId).inserted else { return nil }
                return match
            }
            if page.results.contains(where: { $0.endedAt.map { $0 < earliestDay } == true }) { break }
            guard let next = page.nextCursor, !next.isEmpty, seenCursors.insert(next).inserted else { break }
            cursor = next
        }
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
            let card = try Self.providerDecoder().decode(FinalsCard.self, from: data)
            let ranked = !card.rankScoreHidden && card.ranked?.score.map { (0...999_999_999).contains($0) } == true
            result = try RankedPlayerLookup(embarkID: MatchSnapshot.validatedEmbarkID(card.username ?? name),
                                            score: ranked ? card.ranked?.score : nil,
                                            league: ranked ? card.ranked?.leagueName : nil, clubTag: nil, source: .finalsID,
                                            capturedAt: ranked ? card.ranked?.capturedAt : nil, scoreHidden: card.rankScoreHidden)
        }
        profiles = profiles.filter { clock.now - $0.value.storedAt < .seconds(90) }
        if profiles.count >= 16, let oldest = profiles.min(by: { $0.value.storedAt < $1.value.storedAt })?.key {
            profiles[oldest] = nil
        }
        profiles[identifier] = (clock.now, result)
        return result
    }

    private static func providerDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            if let parsed = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value) { return parsed }
            return try Date.ISO8601FormatStyle().parse(value)
        }
        return decoder
    }

    private static func finalsMatch(_ row: FinalsPage.Row, username: String) -> MatchSnapshot? {
        guard row.private != true, let encoded = try? encodedName(username) else { return nil }
        let mode = row.gameMode ?? row.mode
        let ranked = mode.caseInsensitiveCompare("ranked") == .orderedSame && row.tournament?.live == false
        let visibleRounds = (row.rounds ?? []).filter { $0.private != true }
        let maps = Set(visibleRounds.compactMap(\.map))
        let rounds = visibleRounds.compactMap { round -> FinalsRoundWindow? in
            guard let id = round.roundId, let start = round.startedAt, let end = round.endedAt,
                  end > start, end.timeIntervalSince(start) <= 86_400, (try? MatchSnapshot.validatedFinalsMatchID(id)) != nil else { return nil }
            return FinalsRoundWindow(id: id, startedAt: start, endedAt: end, map: round.map)
        }
        let dated = row.startedAt != nil && row.endedAt != nil
        return try? MatchSnapshot(source: .finalsID, url: URL(string: "https://finals.id/player/\(encoded)"), embarkID: username,
            map: maps.count == 1 ? maps.first : nil, mode: mode, startedAt: dated ? row.startedAt : nil,
            endedAt: dated ? row.endedAt : nil, placement: row.finish?.exact == true ? row.finish?.place : nil,
            stats: MatchStats(eliminations: row.kills, deaths: row.deaths), providerMatchID: row.matchId,
            rankedScoreDelta: ranked ? row.tournament?.rsDelta : nil,
            rankBracketAvailable: ranked ? row.tournament?.bracketAvailable : nil,
            rounds: rounds.isEmpty ? nil : Array(rounds.prefix(32))).validated()
    }

    public func finalsMatch(confirmed match: MatchSnapshot) async throws -> MatchSnapshot? {
        guard match.source == .finalsID, let matchID = match.providerMatchID else { return nil }
        return try await finalsMatch(for: match.embarkID, id: matchID)
    }

    public func finalsMatch(for embarkID: String, id matchID: String) async throws -> MatchSnapshot? {
        guard service == .finalsID else { return nil }
        let name = try MatchSnapshot.validatedEmbarkID(embarkID)
        let id = try MatchSnapshot.validatedFinalsMatchID(matchID)
        guard !loading else { throw LookupError.busy }
        if let nextAllowed, clock.now < nextAllowed { throw LookupError.quota }
        loading = true
        defer { loading = false }
        do {
            let row = try await Self.providerDecoder().decode(FinalsPage.Row.self,
                from: fetchPlayer(name, suffix: "/matches/" + Self.encodedName(id)))
            guard row.matchId == id else { return nil }
            return Self.finalsMatch(row, username: name)
        } catch LookupError.unknownPlayer { return nil }
    }

    public func bracket(for match: MatchSnapshot) async throws -> FinalsRankedBracket? {
        guard service == .finalsID, match.source == .finalsID, match.isRanked, match.rankBracketAvailable == true,
              let matchID = match.providerMatchID else { return nil }
        guard !loading else { throw LookupError.busy }
        if let nextAllowed, clock.now < nextAllowed { throw LookupError.quota }
        loading = true
        defer { loading = false }
        let data = try await fetchPlayer(match.embarkID, suffix: "/matches/" + Self.encodedName(matchID) + "/bracket")
        return try JSONDecoder().decode(FinalsRankedBracket.self, from: data)
    }

    public func accountUsername() async throws -> String? {
        try await accountIdentity()?.embarkID
    }

    func accountIdentity() async throws -> AccountIdentity? {
        guard service == .finalsID else { throw LookupError.unavailable }
        if let account, clock.now - account.storedAt < .seconds(90) { return account.identity }
        guard !loading else { throw LookupError.busy }
        if let nextAllowed, clock.now < nextAllowed { throw LookupError.quota }
        loading = true
        defer { loading = false }
        let data = try await fetchPath("/v1/me")
        let result = try JSONDecoder().decode(FinalsAccount.self, from: data)
        let valid = result.username.flatMap { try? MatchSnapshot.validatedEmbarkID($0) }.map {
            AccountIdentity(embarkID: $0, discordUserID: result.discord?.id, discordUsername: result.discord?.username,
                            discordAvatar: result.discord?.avatar)
        }
        account = (clock.now, valid)
        return valid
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
        try await fetch(request, maximumBytes: 512 * 1024)
    }

    public static func fetch(_ request: URLRequest, maximumBytes: Int) async throws -> (Data, HTTPURLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 18
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration, delegate: RejectMatchRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw LookupError.unavailable }
        guard http.statusCode == 200 else { return (Data(), http) }
        guard http.expectedContentLength <= maximumBytes else { throw LookupError.unavailable }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maximumBytes else { throw LookupError.unavailable }
            data.append(byte)
        }
        return (data, http)
    }
}

public struct FinalsRankedBracket: Decodable, Sendable {
    struct Team: Decodable, Sendable {
        struct Player: Decodable, Sendable {
            let name: String?
            let rankScore: Int?

            var score: Int? { rankScore.flatMap { (0...999_999_999).contains($0) ? $0 : nil } }
        }
        let teamIndex: Int
        let players: [Player]
    }
    let teams: [Team]

    private func owner(_ embarkID: String) -> (team: Int, score: Int)? {
        let matches = teams.flatMap { team in
            team.players.filter { $0.name?.caseInsensitiveCompare(embarkID) == .orderedSame }.map { (team.teamIndex, $0) }
        }
        guard matches.count == 1, let score = matches[0].1.score else { return nil }
        return (matches[0].0, score)
    }

    public func startScore(for embarkID: String) -> Int? { owner(embarkID)?.score }

    public func elimination(by embarkID: String, target: String) -> RankedElimination? {
        guard let victor = owner(embarkID) else { return nil }
        let matches = teams.flatMap { team in
            team.players.filter {
                // The v5+ banner tracker stores an uppercase ASCII handle without separators.
                WatchRoster.handle($0.name ?? "")?.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) } == target
            }.map { (team.teamIndex, $0) }
        }
        guard matches.count == 1, matches[0].0 != victor.team, let opponent = matches[0].1.name,
              (try? MatchSnapshot.validatedEmbarkID(opponent)) != nil, let score = matches[0].1.score,
              score > victor.score else { return nil }
        return RankedElimination(opponent: opponent, playerScore: victor.score, opponentScore: score)
    }
}

private final class RejectMatchRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
