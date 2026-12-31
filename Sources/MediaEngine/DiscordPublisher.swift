import ClipEngine
import CryptoKit
import Darwin
import Foundation
import NaturalLanguage
import SharedModels
import StorageEngine
import VideoEngine

struct DiscordReel: Sendable {
    let kind: DiscordReelKind
    let title: String
    let day: String
    let caption: String
    let filename: String
    let artifact: ReelArtifact
    let opening: Double
}

public actor DiscordPublisher {
    public enum SwiftBotAccessError: Error { case invalidPairing }
    private enum SessionPlan {
        case waiting(String)
        case ready(DailyMontagePlan)
    }
    private struct Preferences: Codable {
        var schedule = DiscordSchedule()
        var webhook: String?
        var enabledSince = Date.distantFuture
        var cadenceEnabledSince: [String: Date]?
        var swiftBot: SwiftBotPairing?
        var swiftBotControls: Bool?
        var playerLinks: SavedPlayerLinks?
    }
    private struct SavedPlayerLinks: Codable {
        let channelURL: String
        var players: [String: SharedMember]
    }
    private struct SharedMember: Codable, Equatable, Sendable {
        let member: DiscordPlayerMember
        let avatarHash: String?
        let replyID: UInt64
    }
    private struct SwiftBotPairing: Codable, Equatable {
        let digest: Data
        let webhookID: String
        let guildID: String
        let channelID: String
        var channelURL: String { "https://discord.com/channels/\(guildID)/\(channelID)" }
        var scope: String { "\(webhookID)/\(guildID)/\(channelID)" }
    }
    private static let swiftBotKeyPrefix = "hl_bot_"

    private let store: LibraryStore
    private let storage: URL
    private let outputs: ClipOutputs
    private let preferencesFile: URL
    private let privateStorage: Bool
    private let transport: DiscordTransport
    private let ffmpeg: String?
    private let instances: InstanceHub?
    private let finalsLookup: ArenyzeMatches?
    private var cached: Preferences?
    private var waiting: [ReelCadence: String] = [:]
    private var nextPlanCheck: [ReelCadence: Date] = [:]
    private var lastScheduleCheck = Date.distantPast
    private var ticking = false
    private var problem: String?
    private var lastCheckedAt: Date?
    private var preparingDelivery: String?
    private var childrenWantPeople = false
    private var nextPeopleShare = Date.distantPast
    private var checkingReactions: Set<String> = []
    private lazy var replyEmbedding = NLEmbedding.sentenceEmbedding(for: .english)

    public init(store: LibraryStore, storage: URL, webRoot: URL, sharedOutputs: ClipOutputs? = nil,
                transport: DiscordTransport = .live, instances: InstanceHub? = nil, finalsLookup: ArenyzeMatches? = nil,
                ffmpeg: String? = nil) {
        self.store = store
        self.storage = storage
        outputs = sharedOutputs ?? ClipOutputs(store: store, storage: storage, webRoot: webRoot)
        preferencesFile = storage.appendingPathComponent(".discord-publishing.json")
        let publicPath = webRoot.resolvingSymlinksInPath().standardizedFileURL.path
        let storagePath = storage.resolvingSymlinksInPath().standardizedFileURL.path
        privateStorage = storagePath != publicPath && !storagePath.hasPrefix(publicPath == "/" ? "/" : publicPath + "/")
        self.transport = transport
        self.ffmpeg = ffmpeg
        self.instances = instances
        self.finalsLookup = finalsLookup
    }

    public func status(now: Date = Date(), reelID: UUID? = nil) async throws -> DiscordStatus {
        let settings = try preferences()
        let child = try await instances?.status().role == .child
        let deliveries: [DiscordDelivery]
        if let reelID {
            let destination = try endpoint()?.destination
            deliveries = try await store.discordDeliveries(for: reelID).filter { $0.webhookID == destination }
        } else {
            deliveries = try await store.discordDeliveries()
        }
        var builds: [DiscordBuildStatus] = []
        for delivery in deliveries where [.queued, .failed].contains(delivery.state) {
            if let job = try await store.job(delivery.reelID) { builds.append(DiscordBuildStatus(job)) }
        }
        let next = child ? nil : settings.schedule.selectedCadences.compactMap { settings.schedule.next($0, after: now) }
            .min { $0.post < $1.post }
        let latest = settings.schedule.latestCompletedSession(at: now)
        var status = DiscordStatus(schedule: settings.schedule, configured: settings.webhook != nil, nextPost: next?.post,
                             waiting: settings.schedule.enabled && !child ? waiting[.daily] : nil, deliveries: deliveries,
                             latestSession: latest.map { DiscordSessionWindow(day: $0.day, window: $0.window) },
                             nextSession: next.map { DiscordSessionWindow(day: $0.period.day, window: $0.period.window) },
                             builds: builds)
        status.problem = problem
        status.lastCheckedAt = lastCheckedAt
        status.preparingDelivery = preparingDelivery
        status.managedByParent = child ? true : nil
        if reelID == nil { status.latestPost = try await store.latestDiscordPost() }
        if !child {
            status.periods = ReelCadence.allCases.map { cadence in
                let latest = settings.schedule.latestCompleted(cadence, at: now)
                return DiscordCadenceStatus(cadence: cadence,
                    latest: latest.map { DiscordSessionWindow(day: $0.day, window: $0.window) },
                    next: settings.schedule.next(cadence, after: now)?.post,
                    waiting: settings.schedule.enabled ? waiting[cadence] : nil)
            }
        }
        return status
    }

    public func refreshReactions(_ deliveryID: String, now: Date = Date()) async throws -> DiscordDelivery {
        guard var delivery = try await store.discordDelivery(deliveryID), delivery.state == .posted,
              let messageID = delivery.messageID else {
            throw PlatformError.missing("Select a confirmed Discord post to read its reactions.")
        }
        guard let webhook = try endpoint(), webhook.destination == delivery.webhookID else {
            throw PlatformError.invalid("Reconnect the webhook used for this post to refresh its reactions.")
        }
        if let saved = delivery.feedback, now.timeIntervalSince(saved.checkedAt) < 30 { return delivery }
        guard checkingReactions.insert(deliveryID).inserted else { return delivery }
        defer { checkingReactions.remove(deliveryID) }
        let request = try webhook.reactionsRequest(messageID: messageID)
        let (data, response): (Data, HTTPURLResponse)
        do { (data, response) = try await transport.send(request, nil) }
        catch {
            try Task.checkCancellation()
            throw PlatformError.invalid("Couldn’t reach Discord to check reactions. Try again shortly.")
        }
        let post = try webhook.confirmedReactions(data, response: response, messageID: messageID, now: now)
        delivery.feedback = post.feedback
        if delivery.messageURL == nil, let channel = post.channelID ?? webhook.thread,
           let connection = try? await transport.send(webhook.connectionRequest, nil),
           let verified = try? webhook.confirmedConnection(data: connection.0, response: connection.1),
           let guild = verified.channelURL.flatMap({ URL(string: $0) })?.pathComponents.dropLast().last,
           DiscordWebhook.snowflake(guild) {
            delivery.messageURL = "https://discord.com/channels/\(guild)/\(channel)/\(messageID)"
        }
        try await store.updateDiscordDelivery(delivery)
        return delivery
    }

    public func rotateSwiftBotKey() async throws -> String {
        try await requirePublisher()
        guard privateStorage, let webhook = try endpoint(), webhook.thread == nil else {
            throw PlatformError.invalid("Connect a Discord text-channel webhook before pairing SwiftBot.")
        }
        let connection = try await checkWebhook(nil)
        guard let channelURL = connection.channelURL, let url = URL(string: channelURL),
              url.pathComponents.count == 4, try endpoint() == webhook else {
            throw PlatformError.invalid("Check the webhook’s Discord channel and try again.")
        }
        let parts = url.pathComponents
        let key = Self.swiftBotKeyPrefix + (UUID().uuidString + UUID().uuidString)
            .replacingOccurrences(of: "-", with: "").lowercased()
        var settings = try preferences()
        let pairing = SwiftBotPairing(digest: Data(SHA256.hash(data: Data(key.utf8))), webhookID: webhook.destination,
                                      guildID: parts[2], channelID: parts[3])
        if settings.swiftBot?.scope != pairing.scope { settings.swiftBotControls = nil }
        settings.swiftBot = pairing
        try writePreferences(settings)
        cached = settings
        return key
    }

    public func revokeSwiftBotKey() async throws {
        var settings = try preferences()
        guard settings.swiftBot != nil else { return }
        settings.swiftBot = nil
        settings.swiftBotControls = nil
        try writePreferences(settings)
        cached = settings
        try await store.deleteVoicePeople()
    }

    private func swiftBotPairing() throws -> SwiftBotPairing? {
        guard let pairing = try preferences().swiftBot, try endpoint()?.destination == pairing.webhookID else { return nil }
        return pairing
    }

    private func authorizeSwiftBot(key: String?, guildID: String, channelID: String) throws -> SwiftBotPairing {
        guard let key, key.hasPrefix(Self.swiftBotKeyPrefix), key.utf8.count == Self.swiftBotKeyPrefix.count + 64,
              let pairing = try swiftBotPairing(), pairing.guildID == guildID, pairing.channelID == channelID,
              pairing.digest.count == SHA256.Digest.byteCount else { throw SwiftBotAccessError.invalidPairing }
        let digest = SHA256.hash(data: Data(key.utf8))
        guard zip(pairing.digest, digest).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0 else { throw SwiftBotAccessError.invalidPairing }
        return pairing
    }

    public func setSwiftBotControls(_ enabled: Bool) throws {
        guard try swiftBotPairing() != nil else {
            throw PlatformError.invalid("Pair SwiftBot before enabling Discord commands.")
        }
        var settings = try preferences()
        settings.swiftBotControls = enabled
        try writePreferences(settings)
        cached = settings
    }

    public func authorizeSwiftBotControl(key: String?, guildID: String, channelID: String, write: Bool) throws {
        _ = try authorizeSwiftBot(key: key, guildID: guildID, channelID: channelID)
        if write, try preferences().swiftBotControls != true {
            throw PlatformError.invalid("Enable SwiftBot commands in Highlighter’s Publishing settings.")
        }
    }

    private func replyPosts(_ pairing: SwiftBotPairing, now: Date) async throws -> [DiscordDelivery] {
        try await store.recentDiscordPosts(webhookID: pairing.webhookID, since: now.addingTimeInterval(-14 * 86_400))
    }

    public func swiftBotReplyTargets(key: String?, guildID: String, channelID: String,
                                     now: Date = Date()) async throws -> SwiftBotReplyTargets {
        let pairing = try authorizeSwiftBot(key: key, guildID: guildID, channelID: channelID)
        let people = try await store.voicePeople(scope: pairing.scope)
        if now >= nextPeopleShare { startSharingPeople(now: now) }
        let stale = people.map { now.timeIntervalSince($0.checkedAt) > 3_600 } ?? true
        let voices = try await store.voiceSettings().enabled
        return try await .init(postIDs: replyPosts(pairing, now: now).compactMap(\.messageID),
                               membersWanted: stale && (voices || childrenWantPeople))
    }

    public func acceptSwiftBotMembers(_ input: SwiftBotMembers, key: String?, now: Date = Date()) async throws {
        let pairing = try authorizeSwiftBot(key: key, guildID: input.guildID, channelID: input.channelID)
        let voices = try await store.voiceSettings().enabled
        guard voices || childrenWantPeople else {
            throw PlatformError.invalid("Voice recognition is off, so Highlighter does not need Discord members.")
        }
        try await store.saveVoicePeople(VoicePeople(checkedAt: now, cleaning: input.members), scope: pairing.scope)
        guard try swiftBotPairing() == pairing else { return try await store.deleteVoicePeople() }
        startSharingPeople(now: now)
    }

    /// Runs every ten minutes while SwiftBot checks in, and when a new list arrives. A child that is slow to answer must
    /// not hold up SwiftBot.
    private func startSharingPeople(now: Date) {
        nextPeopleShare = now.addingTimeInterval(600)
        Task { await sharePeople() }
    }

    /// Asks children whether they recognize voices and sends them the current list.
    func sharePeople() async {
        guard let instances, let pairing = try? swiftBotPairing() else { return }
        let people = try? await store.voicePeople(scope: pairing.scope)
        childrenWantPeople = await instances.sharePeople(people)
    }

    public func voicePeople(includeAvatars: Bool = false) async throws -> VoicePeopleStatus {
        let child = try await instances?.status().role == .child
        let pairing = child ? nil : try swiftBotPairing()
        let scope = child ? InstanceHub.peopleScope : pairing?.scope
        let profiles = try await store.voiceProfiles()
        let accounts = try await playerLinks()
        var links = accounts.links + [accounts.automatic].compactMap { $0 }
        for profile in profiles {
            guard scope != nil, let id = profile.embarkID, let member = profile.discord,
                  !links.contains(where: { $0.embarkID.caseInsensitiveCompare(id) == .orderedSame || $0.member.id == member.id })
            else { continue }
            links.append(.init(embarkID: id, member: member))
        }
        let club = (try? await finalsLookup?.clubPlayerIDs()) ?? []
        let players = WatchRoster.lookupIDs(accounts.players + links.map(\.embarkID) + club + profiles.compactMap(\.embarkID))
        var members = links.map(\.member)
        var hashes: [String: String] = [:]
        if let scope {
            let directory = try await store.voicePeople(scope: scope)?.members ?? []
            members = directory + members
            for member in directory { hashes[member.id] = member.avatarHash }
        }
        if let pairing {
            let replies = try await store.swiftBotInbox(scope: pairing.scope)?.replies ?? []
            for (id, shared) in Self.sharedMembers(replies) {
                members.append(shared.member)
                if let hash = shared.avatarHash { hashes[id] = hash }
            }
            if let saved = try preferences().playerLinks, saved.channelURL == pairing.channelURL {
                for shared in saved.players.values where hashes[shared.member.id] == nil {
                    hashes[shared.member.id] = shared.avatarHash
                }
            }
        }
        if let verified = await verifiedPlayer(), hashes[verified.profile.member.id] == nil {
            hashes[verified.profile.member.id] = verified.profile.avatarHash
        }
        guard try child || pairing == swiftBotPairing() else { return .init(source: nil) }
        let source: VoicePeopleStatus.Source? = child ? .parent : pairing == nil ? nil : .swiftBot
        var people = VoicePeopleStatus(source: source, members: VoicePeople(checkedAt: Date(), cleaning: members).members,
                                       players: players, links: links)
        if includeAvatars {
            let ids = Set(profiles.compactMap { profile in
                profile.discord?.id ?? links.first { $0.embarkID.caseInsensitiveCompare(profile.embarkID ?? "") == .orderedSame }?.member.id
            }).union(links.map { $0.member.id })
            let transport = self.transport
            people.avatars = await withTaskGroup(of: (String, Data?).self) { group in
                for id in ids.sorted().prefix(32) {
                    let hash = hashes[id]
                    group.addTask { (id, await Self.discordAvatar(userID: id, hash: hash, transport: transport)) }
                }
                var images: [String: Data] = [:]
                for await (id, image) in group { images[id] = image }
                return images
            }
        }
        return people
    }

    func speakers(in recordings: Set<UUID>) async -> [UUID: [SpeakingPerson]] {
        guard (try? await store.voiceSettings().enabled) == true, !recordings.isEmpty else { return [:] }
        let people = (try? await voicePeople(includeAvatars: true)) ?? .init(source: nil)
        return (try? await store.speakers(in: recordings, people: people)) ?? [:]
    }

    public func acceptSwiftBotScan(_ scan: SwiftBotReplyScan, key: String?, now: Date = Date()) async throws {
        let pairing = try authorizeSwiftBot(key: key, guildID: scan.guildID, channelID: scan.channelID)
        let oldest = scan.oldestSeenID.flatMap(UInt64.init)
        guard scan.postIDs.count <= 40, scan.replies.count <= 40,
              scan.oldestSeenID == nil || scan.oldestSeenID.map(DiscordWebhook.snowflake) == true && oldest != nil else {
            throw PlatformError.invalid("Send at most 40 confirmed posts and replies in a SwiftBot scan.")
        }
        let current = try await Set(replyPosts(pairing, now: now).compactMap(\.messageID))
        let scanned = Set(scan.postIDs)
        guard scanned.isSubset(of: current), try swiftBotPairing() == pairing else {
            throw PlatformError.invalid("Refresh the SwiftBot post list and try again.")
        }
        var seen = Set<String>()
        let replies = try scan.replies.compactMap { reply -> SwiftBotReply? in
            guard DiscordWebhook.snowflake(reply.id), let id = UInt64(reply.id), let postID = UInt64(reply.postID),
                  id > postID, oldest.map({ id >= $0 }) ?? true, scanned.contains(reply.postID), seen.insert(reply.id).inserted else {
                throw PlatformError.invalid("A SwiftBot reply must point to a confirmed post in this scan.")
            }
            if reply.relation == .nearby, (id >> 22) - (postID >> 22) > 180_000 {
                throw PlatformError.invalid("A nearby Discord message must be within three minutes of its post.")
            }
            guard let cleaned = try? MontageComment(time: 0, author: reply.author, text: reply.text, reactions: reply.reactions).sanitized(),
                  let text = cleaned.text else { return nil }
            let username = reply.username.flatMap { value in
                value.range(of: #"^[a-z0-9_.]{2,32}$"#, options: .regularExpression) == nil ? nil : value
            }
            let userID = reply.userID.flatMap { DiscordWebhook.snowflake($0) ? $0 : nil }
            let avatar = reply.avatarHash.flatMap { value in
                value.range(of: #"^(a_)?[a-f0-9]{32}$"#, options: .regularExpression) == nil ? nil : value
            }
            return SwiftBotReply(id: reply.id, postID: reply.postID, text: text, author: cleaned.author,
                                 reactions: cleaned.reactions ?? [], relation: reply.relation ?? .direct, username: username,
                                 userID: userID, avatarHash: userID == nil ? nil : avatar)
        }
        try await store.recordSwiftBotScan(scope: pairing.scope, currentPostIDs: current, scannedPostIDs: scanned,
                                          oldestSeenID: oldest, unreadable: scan.unreadableReplies == true, replies: replies, now: now)
        if try swiftBotPairing() == pairing {
            var settings = try preferences()
            if var linked = settings.playerLinks, linked.channelURL == pairing.channelURL {
                let members = Self.sharedMembers(replies)
                let refreshed = linked.players.mapValues { saved in
                    members[saved.member.id].flatMap { $0.replyID > saved.replyID ? $0 : nil } ?? saved
                }
                if refreshed != linked.players {
                    linked.players = refreshed
                    settings.playerLinks = linked
                    try writePreferences(settings)
                    cached = settings
                }
            }
        }
    }

    private static func sharedMembers(_ replies: [SwiftBotReply]) -> [String: SharedMember] {
        Dictionary(replies.compactMap { reply -> (String, SharedMember)? in
            guard let id = reply.userID, let sent = UInt64(reply.id),
                  let name = reply.author ?? reply.username else { return nil }
            return (id, .init(member: .init(id: id, displayName: name, username: reply.username),
                              avatarHash: reply.avatarHash, replyID: sent))
        }, uniquingKeysWith: { $0.replyID >= $1.replyID ? $0 : $1 })
    }

    public func playerLinks() async throws -> DiscordPlayerLinks {
        let verified = await verifiedPlayer()
        let automatic = verified.map { DiscordPlayerLinks.Link(embarkID: $0.id, member: $0.profile.member) }
        let roster = try finalsRoster().lookupIDs
        guard let pairing = try swiftBotPairing() else { return .init(paired: false, players: roster, automatic: automatic) }
        let inbox = try await store.swiftBotInbox(scope: pairing.scope)
        guard try swiftBotPairing() == pairing else { return .init(paired: false, players: roster, automatic: automatic) }
        let links = try preferences().playerLinks
        let current = links?.channelURL == pairing.channelURL ? links?.players ?? [:] : [:]
        let saved = roster.compactMap { id -> DiscordPlayerLinks.Link? in
            guard id.caseInsensitiveCompare(verified?.id ?? "") != .orderedSame,
                  let profile = current[id.lowercased()], profile.member.id != verified?.profile.member.id else { return nil }
            return DiscordPlayerLinks.Link(embarkID: id, member: profile.member)
        }
        let members = Self.sharedMembers(inbox?.replies ?? []).values.map(\.member)
            .filter { $0.id != verified?.profile.member.id }
            .sorted { ($0.displayName.lowercased(), $0.id) < ($1.displayName.lowercased(), $1.id) }
        return .init(paired: true, players: roster.filter { $0.caseInsensitiveCompare(verified?.id ?? "") != .orderedSame },
                     members: members, links: saved, automatic: automatic)
    }

    public func updatePlayerLink(embarkID: String, memberID: String?) async throws -> DiscordPlayerLinks {
        let id = embarkID.lowercased()
        let pairing = try swiftBotPairing()
        var member: SharedMember?
        if let memberID {
            let verified = await verifiedPlayer()
            guard verified?.id.lowercased() != id, verified?.profile.member.id != memberID else {
                throw PlatformError.invalid("The connected finals.id account already links this Discord profile.")
            }
            guard let pairing, DiscordWebhook.snowflake(memberID) else {
                throw PlatformError.invalid("Choose a profile shared by SwiftBot in the paired channel.")
            }
            let inbox = try await store.swiftBotInbox(scope: pairing.scope)
            member = Self.sharedMembers(inbox?.replies ?? [])[memberID]
            guard member != nil, try swiftBotPairing() == pairing else {
                throw PlatformError.invalid("That Discord profile is unavailable. Refresh the list and choose again.")
            }
        }
        guard privateStorage, try finalsRoster().lookupIDs.contains(where: { $0.lowercased() == id }) else {
            throw PlatformError.invalid("Choose a full Embark ID from your saved players.")
        }
        var settings = try preferences()
        if let member, let pairing {
            var links = settings.playerLinks.flatMap { $0.channelURL == pairing.channelURL ? $0 : nil }
                ?? SavedPlayerLinks(channelURL: pairing.channelURL, players: [:])
            guard !links.players.contains(where: { $0.key != id && $0.value.member.id == member.member.id }) else {
                throw PlatformError.invalid("This Discord profile is already linked to another saved player.")
            }
            links.players[id] = member
            settings.playerLinks = links
        } else {
            settings.playerLinks?.players[id] = nil
        }
        try writePreferences(settings)
        cached = settings
        return try await playerLinks()
    }

    private func verifiedPlayer() async -> (id: String, profile: SharedMember)? {
        guard let account = try? await finalsLookup?.accountIdentity(), let userID = account.discordUserID,
              DiscordWebhook.snowflake(userID) else { return nil }
        let username = account.discordUsername.flatMap { value in
            value.range(of: #"^[a-z0-9_.]{2,32}$"#, options: .regularExpression) == nil ? nil : value
        }
        let supplied = account.discordAvatar ?? ""
        let url = URL(string: supplied)
        let cdnHash: String?
        if let url, url.scheme == "https", url.host == "cdn.discordapp.com",
           url.pathComponents.dropLast() == ["/", "avatars", userID] {
            cdnHash = url.deletingPathExtension().lastPathComponent
        } else {
            cdnHash = supplied
        }
        let display = username ?? String(account.embarkID.prefix(while: { $0 != "#" }))
        return (account.embarkID, .init(member: .init(id: userID, displayName: display, username: username),
                                        avatarHash: cdnHash, replyID: 0))
    }

    public func cardsWithPlayerProfiles(_ input: [MontagePlayerCard?]) async throws -> [MontagePlayerCard?] {
        let cards = input.map { card in
            var card = card
            card?.discord = nil
            return card
        }
        guard cards.contains(where: { $0 != nil }) else { return cards }
        let verified = await verifiedPlayer()
        let pairing = try swiftBotPairing()
        let saved = try preferences().playerLinks
        var links = saved?.channelURL == pairing?.channelURL ? saved?.players ?? [:] : [:]
        if let verified {
            links = links.filter { $0.value.member.id != verified.profile.member.id }
            links[verified.id.lowercased()] = verified.profile
        }
        let voices = try await store.voiceProfiles()
        let scope = try await instances?.status().role == .child ? InstanceHub.peopleScope : pairing?.scope
        let directory = try await store.voicePeople(scope: scope ?? "")?.members ?? []
        let replies = try await store.swiftBotInbox(scope: pairing?.scope ?? "")?.replies ?? []
        let sharedMembers = Self.sharedMembers(replies)
        for voice in voices {
            guard scope != nil, let id = voice.embarkID?.lowercased(), let member = voice.discord, links[id] == nil,
                  !links.values.contains(where: { $0.member.id == member.id }) else { continue }
            let hash = sharedMembers[member.id]?.avatarHash ?? directory.first { $0.id == member.id }?.avatarHash
            links[id] = .init(member: member, avatarHash: hash, replyID: 0)
        }
        guard !links.isEmpty else { return cards }
        let roster = WatchRoster.lookupIDs(try finalsRoster().lookupIDs + [verified?.id].compactMap { $0 } + voices.compactMap(\.embarkID))
        let byHandle = Dictionary(grouping: roster, by: { WatchRoster.handle($0) ?? "" })
        let ids = cards.map { card -> String? in
            guard let card else { return nil }
            if let explicit = card.embarkID ?? card.matchRank?.embarkID ?? card.rank?.embarkID {
                return WatchRoster.lookupIDs([explicit]).first
            }
            guard let handle = WatchRoster.handle(card.name), let matching = byHandle[handle],
                  matching.count == 1 else { return nil }
            return matching.first
        }
        var seen = Set<String>()
        let matched = ids.compactMap { $0?.lowercased() }.filter { links[$0] != nil && seen.insert($0).inserted }
        let transport = self.transport
        let profiles = await withTaskGroup(of: (String, MontagePlayerCard.DiscordProfile).self) { group in
            for id in matched.prefix(16) {
                guard let shared = links[id] else { continue }
                group.addTask {
                    let avatar = await Self.discordAvatar(userID: shared.member.id, hash: shared.avatarHash, transport: transport)
                    return (id, .init(displayName: shared.member.displayName, username: shared.member.username, avatarPNG: avatar))
                }
            }
            var result: [String: MontagePlayerCard.DiscordProfile] = [:]
            for await (id, profile) in group { result[id] = profile }
            return result
        }
        try Task.checkCancellation()
        let automaticID = verified?.id.lowercased()
        let currentAccount = automaticID.map { profiles[$0] != nil } == true ? await verifiedPlayer() : nil
        let current = try preferences().playerLinks
        let currentVoices = try await store.voiceProfiles()
        let samePairing = try swiftBotPairing() == pairing
        return zip(cards, ids).map { card, id in
            guard var card, let id, let profile = profiles[id.lowercased()] else { return card }
            let key = id.lowercased()
            if key == automaticID {
                guard currentAccount?.id.lowercased() == key, currentAccount?.profile == links[key] else { return card }
            } else {
                let voiceLink = scope != nil && currentVoices.contains {
                    $0.embarkID?.lowercased() == key && $0.discord?.id == links[key]?.member.id
                }
                let savedLink = current?.channelURL == pairing?.channelURL && current?.players[key] == links[key]
                guard samePairing, savedLink || (current?.players[key] == nil && voiceLink) else { return card }
            }
            card.embarkID = id
            card.discord = profile
            return card
        }
    }

    public func swiftBotReview(reelID: UUID? = nil, now: Date = Date()) async throws -> SwiftBotReplyReview {
        let plan: DailyMontagePlan?
        if let reelID { plan = try await store.montage(reelID)?.plan } else { plan = nil }
        return try await swiftBotReview(for: plan, now: now)
    }

    private func swiftBotReview(for plan: DailyMontagePlan?, now: Date) async throws -> SwiftBotReplyReview {
        guard let pairing = try swiftBotPairing() else { return .init() }
        let snapshot = try await store.swiftBotInbox(scope: pairing.scope)
        let posts = try await replyPosts(pairing, now: now)
        let replies = (snapshot?.replies ?? []).compactMap { reply -> SwiftBotReplyReview.Entry? in
            guard let post = posts.first(where: { $0.messageID == reply.postID }) else { return nil }
            let suggestion: (index: Int, evidence: SwiftBotReplyReview.Entry.Evidence)?
            if let plan {
                guard post.day >= plan.request.day, post.day <= (plan.request.throughDay ?? plan.request.day) else { return nil }
                suggestion = suggestPlay(for: reply, post: post, plan: plan)
            } else { suggestion = nil }
            return .init(reply: reply, day: post.day, reelID: post.reelID, title: post.title,
                         sourceURL: pairing.channelURL + "/" + reply.id, suggestedClip: suggestion?.index, evidence: suggestion?.evidence)
        }
        return .init(channelURL: pairing.channelURL, checkedAt: snapshot?.checkedAt,
                     unreadableReplies: snapshot?.unreadableReplies == true, replies: replies,
                     controlsEnabled: try preferences().swiftBotControls == true)
    }

    public func attachWeeklyCommentary(to plan: DailyMontagePlan, now: Date = Date()) async throws -> DailyMontagePlan {
        guard plan.request.cadence == .weekly || plan.request.isCalendarWeek,
              plan.request.cueOverlays != false, plan.presentation != .fullFrame else { return plan }
        let inbox = try await swiftBotReview(for: plan, now: now)
        let candidates = inbox.replies.filter { entry in
            switch entry.evidence {
            case .sourceHighlight, .matchingDetails: return true
            case .similarDescription: return entry.reply.relation != .nearby
            case nil: return false
            }
        }.sorted {
            func rank(_ entry: SwiftBotReplyReview.Entry) -> (Int, Int, Date) {
                let source = entry.evidence == .sourceHighlight ? 3 : entry.reply.relation == .nearby ? 1 : 2
                return (source, entry.reply.reactions.reduce(0) { $0 + $1.count }, entry.reply.sentAt ?? .distantPast)
            }
            return rank($0) > rank($1)
        }
        var revised = plan
        var added = 0
        for entry in candidates {
            try Task.checkCancellation()
            guard added < 3 else { break }
            guard let index = entry.suggestedClip, revised.clips.indices.contains(index) else { continue }
            let clip = revised.clips[index]
            guard clip.comments?.isEmpty != false, clip.cameraCut != true, clip.alternateAngle != true, clip.duration >= 2.5 else { continue }
            let displayOffset = min(1, clip.duration * 0.2)
            let time = clip.streak?.sourceTime(at: displayOffset, from: clip.start) ?? clip.start + displayOffset
            let credited = entry.reply.author != nil || entry.reply.username != nil
            let comment = await swiftBotComment(entry.reply, time: time, credited: credited, automatic: true)
            revised = try revised.addingComment(.init(clipIndex: index, comment: comment))
            added += 1
        }
        return revised
    }

    public func approvedDiscordComment(_ id: String, for reelID: UUID, draft: MontageComment) async throws -> MontageComment {
        let inbox = try await swiftBotReview(reelID: reelID)
        guard let reply = inbox.replies.first(where: { $0.reply.id == id })?.reply, reply.text == draft.text,
              reply.reactions == (draft.reactions ?? []) else {
            throw PlatformError.invalid("This Discord reply changed. Refresh the reply list before approving it.")
        }
        return await swiftBotComment(reply, time: draft.time, credited: draft.author != nil)
    }

    private func swiftBotComment(_ reply: SwiftBotReply, time: Double, credited: Bool, automatic: Bool? = nil) async -> MontageComment {
        let avatar = credited ? await Self.discordAvatar(userID: reply.userID, hash: reply.avatarHash, transport: transport) : nil
        return .init(time: time, author: credited ? reply.author : nil, text: reply.text, reactions: reply.reactions,
                     discord: .init(username: credited ? reply.username : nil, avatarPNG: avatar), automatic: automatic)
    }

    private static func discordAvatar(userID: String?, hash: String?, transport: DiscordTransport) async -> Data? {
        guard let userID, DiscordWebhook.snowflake(userID),
              let hash, hash.range(of: #"^(a_)?[a-f0-9]{32}$"#, options: .regularExpression) != nil,
              let url = URL(string: "https://cdn.discordapp.com/avatars/\(userID)/\(hash).png?size=64") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        guard let result = try? await transport.send(request, nil), result.1.statusCode == 200,
              result.0.count <= 32_768, result.0.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { return nil }
        return result.0
    }

    private func suggestPlay(for reply: SwiftBotReply, post: DiscordDelivery,
                             plan: DailyMontagePlan) -> (index: Int, evidence: SwiftBotReplyReview.Entry.Evidence)? {
        let linked = plan.clips.indices.filter { plan.clips[$0].sourceReelID == post.reelID }
        if reply.relation != .nearby, linked.count == 1, let index = linked.first { return (index, .sourceHighlight) }
        let noise: Set<String> = ["nice", "great", "good", "lol", "lmao", "this", "that", "there", "they", "team",
                                  "with", "from", "clip", "reel", "your", "were", "have", "look", "what", "about", "just"]
        func terms(_ text: String) -> Set<String> {
            Set(text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
                .filter { $0.count >= 3 }).subtracting(noise)
        }
        let words = terms(reply.text)
        guard words.count >= 2 else { return nil }
        let date = DateFormatter()
        date.calendar = Calendar(identifier: .gregorian)
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = TimeZone(identifier: plan.request.timeZone)
        date.dateFormat = "yyyy-MM-dd"
        let sameDay = plan.clips.indices.filter { index in
            plan.clips[index].capturedAt.map { date.string(from: $0) == post.day } ?? false
        }
        let candidates = linked.isEmpty ? (sameDay.isEmpty ? Array(plan.clips.indices) : sameDay) : linked
        let ranked = candidates.prefix(40).compactMap { index -> (index: Int, words: Int, distance: Double)? in
            let clip = plan.clips[index]
            let description = [clip.caption?.story?.title, clip.caption?.player, clip.arena?.map,
                               clip.arena?.mode, clip.playerCard?.loadout?.weapon, clip.recordingTitle]
                .compactMap { $0 }.joined(separator: " ")
            let overlap = terms(description).intersection(words).count
            guard overlap > 0 else { return nil }
            let distance = replyEmbedding?.distance(between: reply.text, and: description) ?? 2
            return (index, overlap, distance.isFinite ? distance : 2)
        }.sorted { ($0.words, -$0.distance) > ($1.words, -$1.distance) }
        guard let best = ranked.first else { return nil }
        let runner = ranked.dropFirst().first
        if best.words >= 2, best.words > (runner?.words ?? 0) { return (best.index, .matchingDetails) }
        if words.count >= 3, best.distance <= 0.36, (runner?.distance ?? 2) - best.distance >= 0.09 {
            return (best.index, .similarDescription)
        }
        return nil
    }

    public func update(_ change: DiscordSettingsUpdate, now: Date = Date()) async throws -> DiscordStatus {
        guard privateStorage else { throw PlatformError.invalid("Keep Discord settings in storage outside the public WebUI directory.") }
        var settings = try preferences()
        let previousWebhook = settings.webhook
        var schedule = change.schedule
        if change.keepRoster == true {
            schedule.players = settings.schedule.players
            schedule.clubURL = settings.schedule.clubURL
        }
        _ = try schedule.validated()
        if change.clearWebhook == true {
            settings.webhook = nil
            schedule.enabled = false
        } else if let webhook = change.webhook, !webhook.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = try DiscordWebhook(webhook)
            settings.webhook = webhook
        }
        guard !schedule.enabled || settings.webhook != nil else {
            throw PlatformError.invalid("Connect a Discord webhook before enabling automatic posts.")
        }
        if previousWebhook != settings.webhook {
            settings.swiftBot = nil
            settings.swiftBotControls = nil
        }
        if schedule.enabled, !settings.schedule.enabled || schedule.time != settings.schedule.time ||
            schedule.timeZone != settings.schedule.timeZone || schedule.dateBasis != settings.schedule.dateBasis ||
            schedule.sessionStart != settings.schedule.sessionStart || schedule.sessionEnd != settings.schedule.sessionEnd {
            settings.enabledSince = now
            settings.cadenceEnabledSince = nil
        } else if schedule.enabled {
            for cadence in schedule.selectedCadences where !settings.schedule.selectedCadences.contains(cadence) ||
                (cadence == .rankedSeason && schedule.rankedSeason != settings.schedule.rankedSeason) {
                var dates = settings.cadenceEnabledSince ?? [:]
                dates[cadence.rawValue] = now
                settings.cadenceEnabledSince = dates
            }
        }
        settings.schedule = schedule
        try save(settings)
        return try await status(now: now)
    }

    public func finalsRoster() throws -> FinalsRoster {
        let schedule = try preferences().schedule
        return FinalsRoster(players: schedule.players, clubURL: schedule.clubURL)
    }

    public func updateFinalsRoster(players: [String], clubURL: String?) throws -> FinalsRoster {
        guard privateStorage else { throw PlatformError.invalid("Keep player settings in storage outside the public WebUI directory.") }
        var settings = try preferences()
        let cleaned = players.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        _ = try WatchRoster.handles(cleaned)
        var seen = Set<String>()
        settings.schedule.players = cleaned.filter { seen.insert($0.lowercased()).inserted }
        let club = clubURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.schedule.clubURL = club?.isEmpty == false ? club : nil
        _ = try settings.schedule.validated()
        let ids = Set(WatchRoster.lookupIDs(settings.schedule.players).map { $0.lowercased() })
        if var links = settings.playerLinks {
            links.players = links.players.filter { ids.contains($0.key) }
            settings.playerLinks = links
        }
        try save(settings)
        return try finalsRoster()
    }

    private func save(_ settings: Preferences) throws {
        try writePreferences(settings)
        cached = settings
        waiting = [:]
        nextPlanCheck = [:]
        lastScheduleCheck = .distantPast
    }

    public func queue(reelID: UUID) async throws -> DiscordDelivery {
        try await requirePublisher()
        guard let endpoint = try endpoint() else { throw PlatformError.invalid("Connect a Discord webhook in Publishing first.") }
        guard let reel = try await reel(reelID) else { throw PlatformError.missing("The finished reel is unavailable.") }
        return try await store.enqueueDiscordDelivery(DiscordDelivery(reelID: reelID, day: reel.day,
                                                                       webhookID: endpoint.destination, scheduled: false,
                                                                       kind: reel.kind, title: reel.title))
    }

    public func runLatestSession(now: Date = Date(), cadence: ReelCadence = .daily) async throws -> DiscordDelivery {
        try await requirePublisher()
        let settings = try preferences()
        guard let webhook = try endpoint() else { throw PlatformError.invalid("Save a Discord webhook first.") }
        guard let session = settings.schedule.latestCompleted(cadence, at: now) else {
            throw PlatformError.invalid("There is no completed period for this schedule.")
        }
        if let existing = try await store.discordSessionDelivery(day: session.day, webhookID: webhook.destination,
                                                                  requestedManually: true, cadence: cadence) {
            return existing
        }
        switch try await planSession(request: session.request, window: session.window) {
        case .waiting(let reason): throw PlatformError.invalid(reason)
        case .ready(let plan):
            try await requirePublisher()
            guard try preferences().schedule == settings.schedule, try endpoint()?.destination == webhook.destination else {
                throw PlatformError.invalid("The publishing settings changed. Review them and try again.")
            }
            return try await store.scheduleDiscordMontage(plan, day: session.day, webhookID: webhook.destination, now: now,
                                                           requestedManually: true, cadence: cadence)
        }
    }

    public func checkWebhook(_ draft: String?) async throws -> DiscordWebhookConnection {
        let webhook = try draft.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : try DiscordWebhook($0) }
            ?? endpoint()
        guard let webhook else { throw PlatformError.invalid("Paste or save a Discord webhook first.") }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(webhook.connectionRequest, nil)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PlatformError.invalid("Discord could not be reached. Try checking the webhook again.")
        }
        return try webhook.confirmedConnection(data: data, response: response)
    }

    public func retry(_ id: String) async throws -> DiscordDelivery {
        try await requirePublisher()
        guard var delivery = try await store.discordDelivery(id), delivery.state == .failed else {
            throw PlatformError.invalid("Only a confirmed failed delivery can be retried.")
        }
        guard try endpoint()?.destination == delivery.webhookID else {
            throw PlatformError.invalid("The Discord destination has changed. Queue the reel for the new destination.")
        }
        if try await reel(delivery.reelID) == nil {
            guard delivery.scheduled, let job = try await store.job(delivery.reelID),
                  job.type == .dailyMontage, [.failed, .cancelled].contains(job.state) else {
                throw PlatformError.invalid("Finish or retry the reel build first.")
            }
            try await store.retry(job.id)
        }
        let recoveryLimit = try legacyRecoveryLimit(for: delivery)
        delivery.state = .queued
        delivery.detail = nil
        delivery.retryAfter = nil
        delivery.attempts = 0
        delivery.fallbackLimitMB = recoveryLimit
        if delivery.scheduled { delivery.requestedManually = true }
        try await store.updateDiscordDelivery(delivery)
        return delivery
    }

    private func legacyRecoveryLimit(for delivery: DiscordDelivery) throws -> Int? {
        // Version 1.0.4 stored a single size rejection with the actual rejected file size.
        guard delivery.detail?.hasPrefix("Discord rejected the attachment size.") == true,
              let bytes = delivery.attachmentBytes else { return nil }
        let limit = try preferences().schedule.configuredUploadLimitMB
        guard DiscordSchedule.attachmentBudget(limitMB: limit) >= bytes else { return nil }
        return smallerUploadLimit(than: limit, forAttachmentOf: bytes)
    }

    private func smallerUploadLimit(than limit: Int, forAttachmentOf bytes: Int) -> Int? {
        [500, 250, 100, 50, 20, 10, 5].first {
            $0 < limit && DiscordSchedule.attachmentBudget(limitMB: $0) < bytes
        }
    }

    public func tick(now: Date = Date()) async throws {
        guard !ticking else { return }
        ticking = true
        defer { ticking = false }
        lastCheckedAt = now
        do {
            try await advance(now: now)
            problem = nil
        } catch {
            try Task.checkCancellation()
            problem = error.localizedDescription
            try? await store.appendDiagnostic(.init(area: .publishing, level: .error, message: error.localizedDescription), repeatAfter: 300)
            throw error
        }
    }

    private func advance(now: Date) async throws {
        guard try await instances?.status().role != .child else { return }
        let settings = try preferences()
        guard let webhook = try settings.webhook.map(DiscordWebhook.init) else { return }
        if now.timeIntervalSince(lastScheduleCheck) >= 15 {
            lastScheduleCheck = now
            try await schedule(settings, webhook: webhook, now: now)
        }
        for delivery in try await store.discordDeliveries(pending: true) {
            if let retry = delivery.retryAfter, retry > now { continue }
            guard canSend(delivery, schedule: settings.schedule) else { continue }
            guard delivery.webhookID == webhook.destination else {
                try await finish(delivery, state: .failed, detail: "The Discord destination changed after this post was queued.")
                continue
            }
            if let reel = try await reel(delivery.reelID) {
                if let instances {
                    try await instances.withDiscordDelivery { try await self.deliver(delivery, reel: reel, now: now) }
                } else {
                    try await deliver(delivery, reel: reel, now: now)
                }
                break
            }
            guard let job = try await store.job(delivery.reelID) else {
                try await finish(delivery, state: .failed, detail: "The reel job is missing. Build the reel again and post the new result.")
                continue
            }
            if job.reelRemovedAt != nil {
                try await finish(delivery, state: .failed, detail: "This reel was removed from Highlights.")
            } else if job.state == .failed || job.state == .cancelled {
                try await finish(delivery, state: .failed, detail: job.error ?? "The reel build did not finish.")
            } else if job.state == .completed {
                try await finish(delivery, state: .failed, detail: "The finished job has no reel to post.")
            }
        }
    }

    private func reel(_ id: UUID) async throws -> DiscordReel? {
        if let video = try await store.coachingVideo(id), let job = try await store.job(id), job.state == .completed,
           let recording = try await store.recording(video.recordingID) {
            let day = String(recording.recordedAt.ISO8601Format().prefix(10))
            return DiscordReel(kind: .coaching, title: video.title, day: day,
                caption: "Coaching review for \(video.player) · \(recording.recordedAt.formatted(date: .long, time: .omitted))",
                filename: "highlighter-coaching-\(day).mp4", artifact: video.artifact, opening: 0)
        }
        if let report = try await store.montage(id) {
            let request = report.plan.request
            return DiscordReel(kind: .daily, title: request.title ?? request.defaultTitle, day: request.dateLabel,
                               caption: montageCaption(request), filename: request.downloadName + ".mp4",
                               artifact: report.artifact, opening: request.title == nil ? 0 : DailyMontageRequest.openingSeconds)
        }
        guard let report = try await store.visibleReel(id), let artifact = report.artifact,
              let recording = try await store.recording(report.recordingID) else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = .current
        format.dateFormat = "yyyy-MM-dd"
        let day = format.string(from: recording.recordedAt)
        format.locale = Locale(identifier: "en_NZ")
        format.dateStyle = .long
        let identity = report.identity ?? ReelIdentity(recording: recording, cues: report.cues, segments: report.segments)
        return DiscordReel(kind: .individual, title: identity.title, day: day,
                           caption: "Recorded \(format.string(from: recording.recordedAt))",
                           filename: "highlighter-\(day).mp4", artifact: artifact, opening: 0)
    }

    private func montageCaption(_ request: DailyMontageRequest) -> String {
        let highlights = switch request.cadence {
        case .monthly: "Monthly highlights"
        case .rankedSeason: "Ranked season highlights"
        default: request.isCalendarWeek ? "Weekly highlights" : "Highlights"
        }
        let prefix = request.dateBasis == .recorded ? "\(highlights) from " : "\(highlights) from recordings imported on "
        guard let timeZone = TimeZone(identifier: request.timeZone) else { return prefix + request.dateLabel }
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = timeZone
        date.dateFormat = "yyyy-MM-dd"
        guard let start = date.date(from: request.day), let end = date.date(from: request.throughDay ?? request.day) else {
            return prefix + request.dateLabel
        }
        let interval = DateIntervalFormatter()
        interval.locale = Locale(identifier: "en_NZ")
        interval.timeZone = timeZone
        interval.dateStyle = .long
        interval.timeStyle = .none
        return prefix + interval.string(from: start, to: end)
    }

    private func schedule(_ settings: Preferences, webhook: DiscordWebhook, now: Date) async throws {
        for cadence in settings.schedule.selectedCadences {
            let enabled = settings.cadenceEnabledSince?[cadence.rawValue] ?? settings.enabledSince
            guard let due = settings.schedule.due(cadence, on: now, enabledSince: enabled),
                  try await store.discordDelivery(cadence.deliveryID(day: due.day)) == nil else {
                waiting[cadence] = nil
                continue
            }
            guard (nextPlanCheck[cadence] ?? .distantPast) <= now else { continue }
            switch try await planSession(request: due.request, window: due.window) {
            case .waiting(let reason):
                waiting[cadence] = reason
                if cadence != .daily { nextPlanCheck[cadence] = now.addingTimeInterval(120) }
            case .ready(let plan):
                guard try await instances?.status().role != .child else { return }
                let unchanged = try preferences()
                guard unchanged.schedule == settings.schedule, unchanged.enabledSince == settings.enabledSince,
                      unchanged.cadenceEnabledSince == settings.cadenceEnabledSince,
                      try endpoint()?.destination == webhook.destination else { return }
                _ = try await store.scheduleDiscordMontage(plan, day: due.day, webhookID: webhook.destination,
                                                            now: now, cadence: cadence)
                waiting[cadence] = nil
            }
        }
    }

    private func planSession(request: DailyMontageRequest, window: DateInterval) async throws -> SessionPlan {
        if try await store.sessionProcessingPending(in: window, dateBasis: request.dateBasis) {
            return .waiting("Waiting for this session’s recordings to finish analysis.")
        }
        let plan: DailyMontagePlan
        do { plan = try await DailyMontagePipeline.plan(request, in: store, instances: instances, roster: finalsRoster().lookupIDs) }
        catch let issue as InstanceHub.ConnectionIssue {
            return .waiting(issue.localizedDescription)
        }
        guard !plan.clips.isEmpty else {
            if request.rankedOnly { return .waiting("No finished highlights had a confirmed Ranked mode in this season.") }
            return .waiting(request.players?.isEmpty == false
                ? "No clips matched the saved players. Check the roster or turn off the player filter."
                : "No usable highlights in this period. Check the dates and Activity.")
        }
        return .ready(plan)
    }

    private func requirePublisher() async throws {
        if try await instances?.status().role == .child {
            throw PlatformError.invalid("This instance shares clips as a Child. Use the parent’s Publishing page to post to Discord.")
        }
    }

    private func canSend(_ delivery: DiscordDelivery, schedule: DiscordSchedule) -> Bool {
        !delivery.scheduled || delivery.requestedManually == true ||
            (schedule.enabled && schedule.selectedCadences.contains(delivery.cadence ?? .daily))
    }

    private func deliver(_ pending: DiscordDelivery, reel: DiscordReel, now: Date) async throws {
        let staging = storage.appendingPathComponent("temporary")
        let stem = "discord-\(UUID().uuidString)"
        let destination = staging.appendingPathComponent(stem + ".mp4")
        let multipart = staging.appendingPathComponent(stem + ".upload")
        let coverFile = staging.appendingPathComponent(stem + ".jpg")
        defer {
            preparingDelivery = nil
            try? FileManager.default.removeItem(at: destination)
            try? FileManager.default.removeItem(at: multipart)
            try? FileManager.default.removeItem(at: coverFile)
        }
        preparingDelivery = pending.id
        let request: URLRequest
        let attachmentBytes: Int
        let attachmentCompressed: Bool
        let configuredLimit: Int
        let limitMB: Int
        do {
            let settings = try preferences()
            configuredLimit = settings.schedule.configuredUploadLimitMB
            limitMB = min(configuredLimit, pending.fallbackLimitMB ?? configuredLimit)
            let budget = DiscordSchedule.attachmentBudget(limitMB: limitMB)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            let source = try await outputs.locate(jobID: pending.reelID, size: reel.artifact.fileSize).url
            let attachment = try await DiscordAttachment.prepare(source: source, artifact: reel.artifact,
                destination: destination, maxBytes: budget, ffmpeg: ffmpeg) { [store] reason in
                    try? await store.appendDiagnostic(.init(area: .publishing, level: .warning, reference: pending.id,
                        message: "Native Discord encoding failed. Retrying with FFmpeg. \(reason)"))
                }
            var cover: Data?
            if settings.schedule.includeCoverImage == true {
                let poster: URL?
                if reel.kind == .daily {
                    poster = await outputs.prepareMontagePoster(jobID: pending.reelID, source: source,
                                                              duration: reel.artifact.duration, opening: reel.opening)
                } else if let saved = outputs.poster(jobID: pending.reelID, montage: false) {
                    poster = saved
                } else {
                    try? await VideoProcessor().reelCover(url: source, duration: reel.artifact.duration,
                                                          opening: reel.opening, destination: coverFile)
                    poster = coverFile
                }
                cover = poster.flatMap { try? Data(contentsOf: $0) }
            }
            try Task.checkCancellation()
            let current = try preferences()
            guard let webhook = try endpoint(), webhook.destination == pending.webhookID,
                  canSend(pending, schedule: current.schedule), current.schedule.configuredUploadLimitMB == configuredLimit else { return }
            request = try DiscordPost.makeRequest(webhook: webhook, source: attachment, reel: reel, maxBytes: budget,
                                                  multipart: multipart, cover: current.schedule.includeCoverImage == true ? cover : nil)
            attachmentBytes = try attachment.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            attachmentCompressed = attachment != source
        } catch {
            if Task.isCancelled { throw CancellationError() }
            try await finish(pending, state: .failed, detail: "Could not prepare the Discord attachment. \(error.localizedDescription)")
            return
        }

        try Task.checkCancellation()
        var delivery = pending
        delivery.state = .sending
        delivery.attempts += 1
        delivery.attachmentBytes = attachmentBytes
        delivery.attachmentCompressed = attachmentCompressed
        delivery.detail = pending.fallbackLimitMB.map { "Retrying with a \($0) MB limit after Discord rejected the larger upload." }
        preparingDelivery = nil
        try await store.updateDiscordDelivery(delivery)

        let outcome: DiscordPost
        do {
            let (data, response) = try await transport.send(request, multipart)
            outcome = try DiscordPost.confirmed(data: data, response: response)
        } catch DiscordSendError.rateLimit(let delay) {
            if delivery.attempts < 5 {
                delivery.state = .queued
                delivery.retryAfter = max(Date(), now).addingTimeInterval(delay)
                delivery.detail = "Discord rate limited this post. Waiting to retry."
                try await store.updateDiscordDelivery(delivery)
            } else {
                try await finish(delivery, state: .failed, detail: "Discord repeatedly rate limited this post.")
            }
            return
        } catch DiscordSendError.attachmentTooLarge {
            if let lower = smallerUploadLimit(than: limitMB, forAttachmentOf: attachmentBytes) {
                delivery.state = .queued
                delivery.fallbackLimitMB = lower
                delivery.retryAfter = nil
                delivery.detail = "Discord rejected the attachment size. Preparing a smaller copy at \(lower) MB."
                try await store.updateDiscordDelivery(delivery)
            } else {
                try await finish(delivery, state: .failed, detail: "Discord rejected the attachment even at this size. Try a shorter reel or check the webhook’s channel.")
            }
            return
        } catch DiscordSendError.rejected(let detail) {
            try await finish(delivery, state: .failed, detail: detail)
            return
        } catch {
            try await finish(delivery, state: .uncertain, detail: "The upload result could not be confirmed. Check the Discord channel for the post.")
            return
        }
        delivery.messageID = outcome.messageID
        delivery.messageURL = outcome.messageURL
        delivery.postedAt = Date()
        try await finish(delivery, state: .posted, detail: nil)
    }

    private func finish(_ input: DiscordDelivery, state: DiscordDeliveryState, detail: String?) async throws {
        var delivery = input
        delivery.state = state
        delivery.detail = detail
        delivery.retryAfter = nil
        try await store.updateDiscordDelivery(delivery)
    }

    private func endpoint() throws -> DiscordWebhook? {
        try preferences().webhook.map(DiscordWebhook.init)
    }

    private func preferences() throws -> Preferences {
        if let cached { return cached }
        guard privateStorage, FileManager.default.fileExists(atPath: preferencesFile.path) else { return Preferences() }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: preferencesFile.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let mode = attributes[.posixPermissions] as? NSNumber, mode.intValue & 0o077 == 0 else {
                throw PlatformError.invalid("Discord settings require a private regular file.")
            }
            let decoded = try JSONCoding.decoder().decode(Preferences.self, from: Data(contentsOf: preferencesFile))
            _ = try decoded.schedule.validated()
            _ = try decoded.webhook.map(DiscordWebhook.init)
            cached = decoded
            return decoded
        } catch {
            throw PlatformError.invalid("Could not read the private Discord settings file.")
        }
    }

    private func writePreferences(_ settings: Preferences) throws {
        let data = try JSONCoding.encoder().encode(settings)
        let staging = storage.appendingPathComponent(".discord-\(UUID().uuidString).tmp")
        let descriptor = open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw PlatformError.database("Cannot create the private Discord settings file.") }
        defer { try? FileManager.default.removeItem(at: staging) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.synchronize()
        try file.close()
        guard rename(staging.path, preferencesFile.path) == 0 else {
            throw PlatformError.database("Cannot save the private Discord settings file.")
        }
    }
}
