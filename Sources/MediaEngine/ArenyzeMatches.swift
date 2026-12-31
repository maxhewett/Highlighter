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
    public enum KeyScope: Hashable, Sendable { case personal, team }
    public enum LookupError: Error, Equatable { case unauthorized, forbidden, quota, busy, missingKey, unknownPlayer, unavailable }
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
        struct Rank: Decodable { let score: Int?; let leagueName: String?; let rankIndex: Int?; let capturedAt: Date? }
        struct Club: Decodable { let clubId: String? }
        let username: String?
        let ranked: Rank?
        let rankScoreHidden: Bool
        let club: Club?
    }

    private struct FinalsClubRoster: Decodable {
        struct Member: Decodable {
            let username: String?
            let displayName: String
            let score: Int?
        }
        let clubId: String?
        let tag: String?
        let refreshedAt: Date?
        let members: [Member]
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
    private let environmentKeys: [KeyScope: String]
    private let keyFiles: [KeyScope: URL]
    private var savedKeys: [KeyScope: String] = [:]
    private var loadedKeys: Set<KeyScope> = []
    private var savedPlayerKeys: [String: String]?
    private var playerKeyFile: URL? {
        guard service == .finalsID else { return nil }
        return keyFiles[.personal]?.deletingLastPathComponent().appendingPathComponent(".finals-id-player-keys.json")
    }
    private static let playerKeyFileLimit = 128 * 1024
    private let send: Transport
    private let clock = ContinuousClock()
    private var cache: [HistoryKey: Cached] = [:]
    private var profiles: [String: (storedAt: ContinuousClock.Instant, player: RankedPlayerLookup)] = [:]
    private var account: (storedAt: ContinuousClock.Instant, identity: AccountIdentity?)?
    private var clubRoster: (storedAt: ContinuousClock.Instant, roster: FinalsClubRoster?)?
    private var loading = false
    private var nextAllowed: ContinuousClock.Instant?

    public init?(apiKey: String?, transport: @escaping Transport = ArenyzeMatches.fetch) {
        guard let key = Self.validatedKey(apiKey, service: .arenyze) else { return nil }
        service = .arenyze
        environmentKeys = [.personal: key]
        keyFiles = [:]
        send = transport
    }

    public init(storage: URL, webRoot: URL, environmentKey: String?, service: Service = .arenyze,
                environmentTeamKey: String? = nil,
                transport: @escaping Transport = ArenyzeMatches.fetch) {
        self.service = service
        var keys: [KeyScope: String] = [:]
        keys[.personal] = Self.validatedKey(environmentKey, service: service)
        if service == .finalsID { keys[.team] = Self.validatedKey(environmentTeamKey, service: service) }
        environmentKeys = keys
        let directory = storage.resolvingSymlinksInPath().standardizedFileURL
        let publicPath = webRoot.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        let storagePath = directory.path.lowercased()
        var files: [KeyScope: URL] = [:]
        if storagePath != publicPath && !storagePath.hasPrefix(publicPath == "/" ? "/" : publicPath + "/") {
            files[.personal] = directory.appendingPathComponent(service.keyFile)
            if service == .finalsID { files[.team] = directory.appendingPathComponent(".finals-id-team-api-key") }
        }
        keyFiles = files
        send = transport
    }

    public func settings(scope: KeyScope = .personal) throws -> ArenyzeSettingsStatus {
        let configured = try key(scope) != nil
        let playerLookupAvailable = configured || (scope == .personal && service == .finalsID &&
            ((try? key(.team)) != nil || (try? playerKeys().isEmpty) == false))
        return ArenyzeSettingsStatus(keySource: savedKeys[scope] != nil ? .settings : environmentKeys[scope] != nil ? .environment : .none,
                                     canSaveKey: keyFiles[scope] != nil, lookupAvailable: playerLookupAvailable)
    }

    public func updateKey(_ value: String?, scope: KeyScope = .personal) throws -> ArenyzeSettingsStatus {
        guard !loading else { throw LookupError.busy }
        guard let keyFile = keyFiles[scope] else {
            throw PlatformError.invalid("Keep the app’s storage outside the public WebUI directory to save an API key.")
        }
        if let value {
            guard let validated = Self.validatedKey(value, service: service) else {
                throw PlatformError.invalid("Enter a valid \(service.name) API key.")
            }
            try writePrivateFile(Data(validated.utf8), to: keyFile)
            savedKeys[scope] = validated
        } else {
            try removePrivateFile(keyFile)
            savedKeys[scope] = nil
        }
        loadedKeys.insert(scope)
        invalidateCredentialCaches()
        return try settings(scope: scope)
    }

    public func playerKeySettings(roster: [String]) throws -> FinalsPlayerKeysStatus {
        let keys = try playerKeys()
        let savedPlayers = WatchRoster.lookupIDs(roster)
        let identifiers = Set(savedPlayers.map { $0.lowercased() })
        let players = savedPlayers.map {
            FinalsPlayerKeyStatus(embarkID: $0, configured: keys[$0.lowercased()] != nil, savedPlayer: true)
        } + keys.keys.filter { !identifiers.contains($0) }.map {
            FinalsPlayerKeyStatus(embarkID: $0, configured: true, savedPlayer: false)
        }
        return FinalsPlayerKeysStatus(canSaveKey: playerKeyFile != nil,
                                      players: players.sorted { $0.embarkID.localizedStandardCompare($1.embarkID) == .orderedAscending })
    }

    public func updatePlayerKey(_ value: String?, for embarkID: String, roster: [String]) async throws -> FinalsPlayerKeysStatus {
        guard !loading else { throw LookupError.busy }
        guard let keyFile = playerKeyFile else {
            throw PlatformError.invalid("Keep the app’s storage outside the public WebUI directory to save a player key.")
        }
        let player = try MatchSnapshot.validatedEmbarkID(embarkID).lowercased()
        var keys = try playerKeys()
        if let value {
            guard WatchRoster.lookupIDs(roster).contains(where: { $0.lowercased() == player }) else {
                throw PlatformError.invalid("Save the player’s full Embark ID in Saved players first.")
            }
            guard let validated = Self.validatedKey(value, service: .finalsID) else {
                throw PlatformError.invalid("Enter a valid finals.id personal API key.")
            }
            guard keys[player] != nil || keys.count < 80 else {
                throw PlatformError.invalid("Remove an unused player key before adding another.")
            }
            if let nextAllowed, clock.now < nextAllowed { throw LookupError.quota }
            loading = true
            defer { loading = false }
            let data = try await fetchPath("/v1/me", using: validated)
            let identity = try JSONDecoder().decode(FinalsAccount.self, from: data)
            guard let username = identity.username, (try? MatchSnapshot.validatedEmbarkID(username).lowercased()) == player else {
                throw PlatformError.invalid("This personal key must belong to the selected Embark ID. Check the player and key.")
            }
            try Task.checkCancellation()
            keys[player] = validated
        } else {
            keys[player] = nil
        }
        if keys.isEmpty {
            try removePrivateFile(keyFile)
        } else {
            let data = try JSONEncoder().encode(keys)
            guard data.count <= Self.playerKeyFileLimit else { throw PlatformError.invalid("Too many player keys.") }
            try writePrivateFile(data, to: keyFile)
        }
        savedPlayerKeys = keys
        invalidateCredentialCaches()
        return try playerKeySettings(roster: roster)
    }

    private func playerKeys() throws -> [String: String] {
        if let savedPlayerKeys { return savedPlayerKeys }
        guard let playerKeyFile, let data = try readPrivateFile(playerKeyFile, limit: Self.playerKeyFileLimit) else {
            savedPlayerKeys = [:]
            return [:]
        }
        guard let keys = try? JSONDecoder().decode([String: String].self, from: data), keys.count <= 80,
              keys.allSatisfy({ id, token in
                  (try? MatchSnapshot.validatedEmbarkID(id).lowercased()) == id &&
                  Self.validatedKey(token, service: .finalsID) == token
              }) else {
            throw PlatformError.database("The private finals.id player key file is invalid.")
        }
        savedPlayerKeys = keys
        return keys
    }

    private func invalidateCredentialCaches() {
        cache.removeAll()
        profiles.removeAll()
        account = nil
        clubRoster = nil
        nextAllowed = nil
    }

    private static func validatedKey(_ input: String?, service: Service) -> String? {
        guard let key = input?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
              service != .finalsID || (key.hasPrefix("ftk_") && key.count > 4),
              key.utf8.count <= 512, key.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return key
    }

    private func key(_ scope: KeyScope) throws -> String? {
        if !loadedKeys.contains(scope), let keyFile = keyFiles[scope] {
            if let data = try readPrivateFile(keyFile, limit: 512) {
                guard let valid = Self.validatedKey(String(data: data, encoding: .utf8), service: service) else {
                    throw PlatformError.database("The private \(service.name) API key file is invalid.")
                }
                savedKeys[scope] = valid
            }
            loadedKeys.insert(scope)
        }
        return savedKeys[scope] ?? environmentKeys[scope]
    }

    private func readPrivateFile(_ url: URL, limit: Int) throws -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if descriptor < 0 {
            guard errno == ENOENT else { throw PlatformError.database("Cannot open the private \(service.name) key file.") }
            return nil
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o077 == 0, info.st_uid == geteuid(), info.st_size > 0, info.st_size <= Int64(limit),
              let data = try file.read(upToCount: limit + 1), data.count == info.st_size else {
            throw PlatformError.database("The \(service.name) API key needs a private regular file owned by the server user.")
        }
        return data
    }

    private func writePrivateFile(_ data: Data, to url: URL) throws {
        let staging = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent)-\(UUID().uuidString).tmp")
        let descriptor = open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw PlatformError.database("Cannot create the private \(service.name) key file.") }
        defer { _ = unlink(staging.path) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.synchronize()
        try file.close()
        guard rename(staging.path, url.path) == 0 else { throw PlatformError.database("Cannot save the private \(service.name) key file.") }
    }

    private func removePrivateFile(_ url: URL) throws {
        guard unlink(url.path) == 0 || errno == ENOENT else {
            throw PlatformError.database("Cannot remove the private \(service.name) key file.")
        }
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
            let page = try await decoder.decode(Page.self,
                from: fetchPlayer(name, suffix: "/matches?limit=50", using: personalKey()))
            let canonicalName = try MatchSnapshot.validatedEmbarkID(page.embarkName)
            matches = try page.matches.prefix(50).map { entry in
                try MatchSnapshot(source: .arenyze, providerID: entry.id,
                                  url: URL(string: "https://thefinals.arenyze.com/match/\(entry.id.uuidString.lowercased())"),
                                  embarkID: canonicalName, map: entry.map, mode: entry.mode.name,
                                  startedAt: entry.startedAt, endedAt: entry.endedAt, placement: entry.placement,
                                  stats: entry.stats ?? .init(), recordedByPlayer: entry.recordedByPlayer).validated()
            }
        case .finalsID:
            matches = try await withFinalsPlayerKey(for: name, usable: { !$0.isEmpty }) { key in
                if let earliestDay {
                    return try await finalsHistory(for: name, since: earliestDay, decoder: decoder, using: key)
                }
                let page = try await decoder.decode(FinalsPage.self, from: fetchPlayer(name, suffix: "/matches?limit=12", using: key))
                return page.results.prefix(12).compactMap { Self.finalsMatch($0, username: name) }
            }
        }
        cache = cache.filter { clock.now - $0.value.storedAt < .seconds(90) }
        if cache.count >= 16, let oldest = cache.min(by: { $0.value.storedAt < $1.value.storedAt })?.key {
            cache[oldest] = nil
        }
        cache[identifier] = Cached(storedAt: clock.now, matches: matches)
        return matches
    }

    private func finalsHistory(for name: String, since earliestDay: Date, decoder: JSONDecoder,
                               using key: String) async throws -> [MatchSnapshot] {
        var matches: [MatchSnapshot] = []
        var seenMatches = Set<String>()
        var cursor: String?
        var seenCursors = Set<String>()
        for _ in 0..<3 {
            var path = "/matches?limit=25&season=lifetime"
            if let cursor { path += "&cursor=" + (try Self.encodedName(cursor)) }
            let page = try await decoder.decode(FinalsPage.self, from: fetchPlayer(name, suffix: path, using: key))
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
        let result: RankedPlayerLookup
        switch service {
        case .arenyze:
            let data = try await fetchPlayer(name, suffix: "", using: personalKey())
            let player = try JSONDecoder().decode(Player.self, from: data)
            let ranked = player.currentRankFormer != true && player.currentScore.map { (0...999_999_999).contains($0) } == true
            result = try RankedPlayerLookup(embarkID: MatchSnapshot.validatedEmbarkID(player.embarkName),
                                            score: ranked ? player.currentScore : nil,
                                            league: ranked ? player.currentLeague : nil, clubTag: player.clubTag, source: .arenyze)
        case .finalsID:
            do {
                let card: FinalsCard = try await withFinalsPlayerKey(for: name, usable: { !$0.rankScoreHidden && $0.ranked?.score != nil }) { key in
                    try await Self.providerDecoder().decode(FinalsCard.self, from: fetchPlayer(name, suffix: "", using: key))
                }
                let ranked = !card.rankScoreHidden && card.ranked?.score.map { (0...999_999_999).contains($0) } == true
                let crest = card.ranked?.rankIndex.flatMap(FinalsRankCrest.init(providerIndex:))
                result = try RankedPlayerLookup(embarkID: MatchSnapshot.validatedEmbarkID(card.username ?? name),
                                                score: ranked ? card.ranked?.score : nil,
                                                league: ranked ? crest?.label ?? card.ranked?.leagueName : nil, clubTag: nil, source: .finalsID,
                                                capturedAt: ranked ? card.ranked?.capturedAt : nil, scoreHidden: card.rankScoreHidden)
            } catch let error as LookupError where error == .forbidden || error == .unknownPlayer {
                guard let fallback = try await clubRank(for: name) else { throw error }
                result = fallback
            }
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
            return try await withFinalsPlayerKey(for: name, usable: { $0 != nil }) { key in
                let row = try await Self.providerDecoder().decode(FinalsPage.Row.self,
                    from: fetchPlayer(name, suffix: "/matches/" + Self.encodedName(id), using: key))
                guard row.matchId == id else { return nil }
                return Self.finalsMatch(row, username: name)
            }
        } catch LookupError.unknownPlayer { return nil }
    }

    public func bracket(for match: MatchSnapshot) async throws -> FinalsRankedBracket? {
        guard service == .finalsID, match.source == .finalsID, match.isRanked, match.rankBracketAvailable == true,
              let matchID = match.providerMatchID else { return nil }
        guard !loading else { throw LookupError.busy }
        if let nextAllowed, clock.now < nextAllowed { throw LookupError.quota }
        loading = true
        defer { loading = false }
        return try await withFinalsPlayerKey(for: match.embarkID, usable: { $0.startScore(for: match.embarkID) != nil }) { key in
            let path = "/matches/" + (try Self.encodedName(matchID)) + "/bracket"
            let data = try await fetchPlayer(match.embarkID, suffix: path, using: key)
            return try JSONDecoder().decode(FinalsRankedBracket.self, from: data)
        }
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
        return try await loadPersonalAccount(using: personalKey())
    }

    private func loadPersonalAccount(using key: String) async throws -> AccountIdentity? {
        if let account, clock.now - account.storedAt < .seconds(90) { return account.identity }
        let data = try await fetchPath("/v1/me", using: key)
        let result = try JSONDecoder().decode(FinalsAccount.self, from: data)
        let valid = result.username.flatMap { try? MatchSnapshot.validatedEmbarkID($0) }.map {
            AccountIdentity(embarkID: $0, discordUserID: result.discord?.id, discordUsername: result.discord?.username,
                            discordAvatar: result.discord?.avatar)
        }
        account = (clock.now, valid)
        return valid
    }

    private func visibleClubRoster() async throws -> FinalsClubRoster? {
        guard let key = try key(.personal) else { return nil }
        // This endpoint exposes only the canonical roster scores visible to the personal key.
        // A roster score is a snapshot and carries no match result.
        let roster: FinalsClubRoster?
        if let cached = clubRoster, clock.now - cached.storedAt < .seconds(300) {
            roster = cached.roster
        } else {
            guard let owner = try await loadPersonalAccount(using: key) else { return nil }
            let card = try await Self.providerDecoder().decode(FinalsCard.self,
                from: fetchPlayer(owner.embarkID, suffix: "", using: key))
            if let id = card.club?.clubId, id.hasPrefix("c-"), (3...160).contains(id.utf8.count) {
                let data = try await fetchPath("/v1/clubs/" + Self.encodedName(id), using: key)
                let fetched = try Self.providerDecoder().decode(FinalsClubRoster.self, from: data)
                guard fetched.clubId == nil || fetched.clubId == id, fetched.members.count <= 100 else { throw LookupError.unavailable }
                roster = fetched
            } else {
                roster = nil
            }
            clubRoster = (clock.now, roster)
        }
        return roster
    }

    func clubPlayerIDs() async throws -> [String] {
        let members = try await visibleClubRoster()?.members ?? []
        return WatchRoster.lookupIDs(members.compactMap { member in
            (try? MatchSnapshot.validatedEmbarkID(member.username ?? "")) ??
                (try? MatchSnapshot.validatedEmbarkID(member.displayName))
        })
    }

    private func clubRank(for name: String) async throws -> RankedPlayerLookup? {
        guard let roster = try await visibleClubRoster() else { return nil }
        let matching = roster.members.filter { member in
            let identity = try? MatchSnapshot.validatedEmbarkID(member.username ?? member.displayName)
            return identity?.caseInsensitiveCompare(name) == .orderedSame
        }
        guard matching.count == 1, let member = matching.first else { return nil }
        let score = member.score.flatMap { (0...999_999_999).contains($0) ? $0 : nil }
        return RankedPlayerLookup(embarkID: name, score: score,
            league: FinalsRankCrest(league: nil, score: score)?.label, clubTag: roster.tag,
            source: .finalsID, capturedAt: roster.refreshedAt, scoreHidden: score == nil, clubRoster: true)
    }

    private static func encodedName(_ name: String) throws -> String {
        let pathCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let path = name.addingPercentEncoding(withAllowedCharacters: pathCharacters) else {
            throw PlatformError.invalid("The Embark ID could not be encoded.")
        }
        return path
    }

    private func personalKey() throws -> String {
        guard let personal = try key(.personal) else { throw LookupError.missingKey }
        return personal
    }

    private func withFinalsPlayerKey<Value>(for player: String, usable: (Value) -> Bool,
                                           lookup: (String) async throws -> Value) async throws -> Value {
        let personal = try key(.personal)
        let team = try key(.team)
        let playerKey = try playerKeys()[player.lowercased()]
        let ownAccount = account?.identity?.embarkID.caseInsensitiveCompare(player) == .orderedSame
        let candidates = [playerKey] + (ownAccount ? [personal, team] : [team, personal])
        var keys = Set<String>()
        var limited: Value?
        var refusal = LookupError.missingKey
        for value in candidates.compactMap({ $0 }) where keys.insert(value).inserted {
            do {
                let result = try await lookup(value)
                if usable(result) { return result }
                if limited == nil { limited = result }
            } catch let error as LookupError where [.unauthorized, .forbidden, .unknownPlayer].contains(error) {
                refusal = error
            }
        }
        if let limited { return limited }
        throw refusal
    }

    private func fetchPlayer(_ name: String, suffix: String, using key: String) async throws -> Data {
        let prefix = service == .arenyze ? "/thefinals/api/player/" : "/v1/profiles/"
        return try await fetchPath(prefix + Self.encodedName(name) + suffix, using: key)
    }

    private func fetchPath(_ path: String, using apiKey: String) async throws -> Data {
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
            let leagueRankIndex: Int?

            var score: Int? { rankScore.flatMap { (0...999_999_999).contains($0) ? $0 : nil } }
        }
        let teamIndex: Int
        let players: [Player]
    }
    let teams: [Team]

    private func owner(_ embarkID: String) -> (team: Int, score: Int, league: String?)? {
        let matches = teams.flatMap { team in
            team.players.filter { $0.name?.caseInsensitiveCompare(embarkID) == .orderedSame }.map { (team.teamIndex, $0) }
        }
        guard matches.count == 1, let score = matches[0].1.score else { return nil }
        let league = matches[0].1.leagueRankIndex.flatMap(FinalsRankCrest.init(providerIndex:))?.label
        return (matches[0].0, score, league)
    }

    public func startScore(for embarkID: String) -> Int? { owner(embarkID)?.score }

    public func startLeague(for embarkID: String) -> String? { owner(embarkID)?.league }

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
