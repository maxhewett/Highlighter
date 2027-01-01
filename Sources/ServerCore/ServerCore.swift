import Foundation
import AsyncHTTPClient
import Vapor
import SharedModels
import StorageEngine
import MediaIngestion
import MediaEngine
import JobEngine
import VideoEngine
import VisionEngine

extension Recording: @retroactive Content {}
extension RecordingTimeline: @retroactive Content {}
extension PersistentJob: @retroactive Content {}
extension LibrarySnapshot: @retroactive Content {}
extension ServerStatus: @retroactive Content {}
extension WatchedFolder: @retroactive Content {}
extension AddWatchedFolder: @retroactive Content {}
extension FolderMonitor: @retroactive Content {}
extension FolderProcessingSettings: @retroactive Content {}
extension ClipExportSettings: @retroactive Content {}
extension HighlightSelection: @retroactive Content {}
extension VoiceSettings: @retroactive Content {}
extension VoiceLibrary: @retroactive Content {}
extension RecordingVoice: @retroactive Content {}
extension HardwareCapabilities: @retroactive Content {}
extension ReelReport: @retroactive Content {}
extension ClipReview: @retroactive Content {}
extension ClipReviewItem: @retroactive Content {}
extension MontageReport: @retroactive Content {}
extension DailyMontageRequest: @retroactive Content {}
extension GameLibrary: @retroactive Content {}
extension SharedGameLibrary: @retroactive Content {}
extension DiscordSettingsUpdate: @retroactive Content {}
extension DiscordStatus: @retroactive Content {}
extension DiscordDelivery: @retroactive Content {}
extension SwiftBotReplyTargets: @retroactive Content {}
extension SwiftBotMembers: @retroactive Content {}
extension VoicePeople: @retroactive Content {}
extension VoicePeopleRequest: @retroactive Content {}
extension VoicePeopleStatus: @retroactive Content {}
extension SwiftBotReplyScan: @retroactive Content {}
extension SwiftBotReplyReview: @retroactive Content {}
extension DiscordWebhookConnection: @retroactive Content {}
extension DiscordPlayerLinks: @retroactive Content {}
extension HUDProfile: @retroactive Content {}
extension HUDInspectionRequest: @retroactive Content {}
extension HUDInspection: @retroactive Content {}
extension MatchReview: @retroactive Content {}
extension MatchSnapshot: @retroactive Content {}
extension MatchCandidate: @retroactive Content {}
extension RankedPlayerSnapshot: @retroactive Content {}
extension RankedPlayerLookup: @retroactive Content {}
extension ArenyzeSettingsStatus: @retroactive Content {}
extension FinalsPlayerKeysStatus: @retroactive Content {}
extension CoachingStatus: @retroactive Content {}
extension CoachingExternalEstimate: @retroactive Content {}
extension CoachingMatchNote: @retroactive Content {}
extension InstanceTaskCommand: @retroactive Content {}
extension InstanceTaskResult: @retroactive Content {}
extension FinalsRoster: @retroactive Content {}
extension FinalsContextSettings: @retroactive Content {}
extension PlayScopeSettings: @retroactive Content {}
extension PlayScopeConnection: @retroactive Content {}
extension PlayScopeCandidate: @retroactive Content {}
extension PlayScopeRound: @retroactive Content {}
extension InstanceStatus: @retroactive Content {}
extension SharedHighlightSession: @retroactive Content {}
extension SharedRecordingPage: @retroactive Content {}
extension ChildRecordingPage: @retroactive Content {}
extension RecordingRecheckDay: @retroactive Content {}
extension RecordingRecheckResult: @retroactive Content {}
extension SharedRecordingDetail: @retroactive Content {}
extension InstanceTroubleshooting: @retroactive Content {}
extension TroubleshootingReport: @retroactive Content {}
extension DiagnosticEntry: @retroactive Content {}
extension RecordingMatchSpan: @retroactive Content {}
extension NetworkAccessOptions: @retroactive Content {}
extension NetworkAccessStatus: @retroactive Content {}

public struct NetworkAccessControl: Sendable {
    let status: @Sendable () async -> NetworkAccessStatus
    let update: @Sendable (NetworkAccessOptions) async throws -> NetworkAccessStatus

    public init(status: @escaping @Sendable () async -> NetworkAccessStatus,
                update: @escaping @Sendable (NetworkAccessOptions) async throws -> NetworkAccessStatus) {
        self.status = status; self.update = update
    }
}

private struct ReelRequest: Content {
    let range: ScanRange?
    let analysisSourceID: UUID?
    let rescan: Bool?
}
private struct FolderPauseRequest: Content { let paused: Bool }
private struct FolderSubfoldersRequest: Content { let includeSubfolders: Bool }
private struct MatchLookupRequest: Content { let embarkID: String? }
private struct PlayScopeRoundRequest: Content { let id: String }
private struct InstanceRoleUpdate: Content { let role: InstanceRole }
private struct InstanceChildInput: Content { let name: String; let address: URL; let key: String }
private struct InstanceShareKey: Content { let key: String }
private struct ArenyzeKeyUpdate: Content { let apiKey: String }
private struct FinalsPlayerKeyUpdate: Content { let embarkID: String; let apiKey: String }
private struct FinalsPlayerKeyRemoval: Content { let embarkID: String }
private struct CoachingQueueRequest: Content { let recordingIDs: [UUID]; let regenerate: Bool?; let renderVideo: Bool? }
private struct CoachingEstimateRequest: Content { let reviewIDs: [UUID]; let model: String?; let visual: Bool? }
private struct CoachingRecordingEstimateRequest: Content { let recordingID: UUID; let model: String?; let renderVideo: Bool? }
private struct CoachingVideoRequest: Content { let reviewID: UUID; let confirm: Bool; let regenerate: Bool? }
private struct CoachingNoteRequest: Content { let text: String }
private struct ClipReviewRequest: Content { let rating: Int; let comment: String? }
private struct VoiceScanRequest: Content { let recordingID: UUID?; let expectedVoices: Int? }
private struct VoiceScanResult: Content { let queued: Int }
/// A player can be linked with a Discord member in the same answer.
private struct VoiceAnswerRequest: Content {
    let voiceIDs: Set<UUID>
    let name: String?
    let discordUserID: String?
    let embarkID: String?
    let sameAs: UUID?
    let gameAnnouncer: Bool?
    let unknown: Bool?
}
private struct CoachingSampleRequest: Content { let recordingID: UUID; let range: ScanRange; let frameTimes: [Double] }
private struct CoachingApprovalRequest: Content { let confirm: Bool }
private struct FinalsRosterUpdate: Content { let players: [String]; let clubURL: String? }
private struct PlayerLinkUpdate: Content { let embarkID: String; let discordUserID: String? }
private struct SwiftBotControlRequest: Content {
    let action: InstanceTaskAction
    let guildID: String
    let channelID: String
    let selection: InstanceTaskSelection?
}
private struct SwiftBotControlOptions: Content { let enabled: Bool }
private struct FinalsAccountStatus: Content { let embarkID: String? }
private struct RecordingTitleRequest: Content { let title: String }
private struct DiscordCheckRequest: Content { let webhook: String? }
private struct SwiftBotPairingKey: Content { let key: String }
private struct HUDProfiles: Content {
    let reference: HUDProfile
    let drafts: [HUDProfile]
}

private func providerFailure(_ error: any Error, service: ArenyzeMatches.Service = .arenyze) -> any Error {
    let name = service.name
    return switch error {
    case let PlatformError.invalid(reason): Abort(.badRequest, reason: reason)
    case ArenyzeMatches.LookupError.missingKey: Abort(.serviceUnavailable, reason: "Save a provider API key in Settings → THE FINALS integrations.")
    case ArenyzeMatches.LookupError.unauthorized: Abort(.badGateway, reason: "\(name) rejected the configured API key.")
    case ArenyzeMatches.LookupError.forbidden: Abort(.forbidden, reason: "The finals.id key cannot read this data. Check its access scope and the player’s privacy settings.")
    case ArenyzeMatches.LookupError.unknownPlayer: Abort(.notFound, reason: "\(name) couldn’t find a player with that Embark ID.")
    case ArenyzeMatches.LookupError.quota: Abort(.tooManyRequests, reason: "\(name) reached its request limit. Try again later.")
    case ArenyzeMatches.LookupError.busy: Abort(.conflict, reason: "A \(name) lookup is already in progress.")
    case is CancellationError: error
    default: Abort(.badGateway, reason: "\(name) data couldn’t be read. Try again later.")
    }
}

private func playScopeFailure(_ error: any Error) -> any Error {
    switch error {
    case PlayScopeMatches.LookupError.accessDenied:
        Abort(.badGateway, reason: "PlayScope refused the connection. Check dashboard access from the Highlighter server.")
    case PlayScopeMatches.LookupError.finalsDisconnected:
        Abort(.conflict, reason: "Connect finals.id in PlayScope to look up rounds.")
    case PlayScopeMatches.LookupError.syncing:
        Abort(.conflict, reason: "PlayScope is syncing its finals.id history. Try again after the sync completes.")
    case PlayScopeMatches.LookupError.syncFailed:
        Abort(.badGateway, reason: "PlayScope could not sync with finals.id. Check the connection in PlayScope Settings.")
    case is CancellationError: error
    default: Abort(.badGateway, reason: "PlayScope data couldn’t be read. Check the dashboard address and try again.")
    }
}

private struct PlaybackAccount: StorageKey { typealias Value = Bool }
private struct SignedInRemotely: StorageKey { typealias Value = Bool }
private struct AuthorizedInstanceShare: StorageKey { typealias Value = Bool }

private struct AccessMiddleware: AsyncMiddleware {
    let phone: PhoneAccess?
    let store: LibraryStore
    let instances: InstanceHub

    public func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        let host = request.headers.first(name: .host)?.lowercased() ?? ""
        let origin = request.headers.first(name: .origin)
        let isRead = [.GET, .HEAD].contains(request.method)
        let swiftBot = request.url.path == "/api/v1/swiftbot/replies" && [.GET, .PUT].contains(request.method)
            || request.url.path == "/api/v1/swiftbot/members" && request.method == .PUT
            || request.url.path == "/api/v1/swiftbot/control" && request.method == .POST
        let librarySharing = request.url.path.hasPrefix("/api/v1/instance-share/library/")
        let sharing = isRead && request.url.path.hasPrefix("/api/v1/instance-share/") || request.method == .POST && librarySharing
        if let phone {
            guard phone.allowedHosts.contains(host) else {
                throw Abort(.forbidden, reason: "Use one of the Highlighter addresses shown in Network access.")
            }
            let proxyHost = phone.settings.proxyHostname
            let peer = request.remoteAddress?.ipAddress
            if host == proxyHost {
                guard peer == "127.0.0.1" || peer == "::1" || peer == "::ffff:127.0.0.1",
                      request.headers["X-Forwarded-Proto"] == ["https"] else {
                    throw Abort(.forbidden, reason: "The HTTPS hostname requires a reverse proxy on this Mac that preserves Host and forwards HTTPS.")
                }
            } else if proxyHost != nil, peer == "127.0.0.1" || peer == "::1" || peer == "::ffff:127.0.0.1" {
                // A loopback proxy must never fall back to the anonymous LAN entry point.
                throw Abort(.forbidden, reason: "Open the HTTPS hostname through the local proxy.")
            }
            let sessions = phone.sessions(for: host)
            let expectedOrigin = (sessions == nil ? "http://" : "https://") + host
            if swiftBot {
                guard origin == nil, sessions != nil else {
                    throw Abort(.forbidden, reason: "Use a loopback or HTTPS address for the SwiftBot connection.")
                }
                return headers(try await next.respond(to: request))
            }
            guard origin == expectedOrigin || (origin == nil && (isRead || sharing)) else {
                throw Abort(.forbidden, reason: "Same-origin access required.")
            }
            if sharing {
                guard sessions != nil || peer.map(PhoneAccessConfiguration.isTrustedPeer) == true ||
                      request.application.environment.name == "testing" else {
                    throw Abort(.forbidden, reason: "Use HTTPS or a trusted private network for sharing.")
                }
                return try await shareResponse(request, next: next)
            }
            if let sessions {
                let path = request.url.path
                let supportsPasskeys = PhoneAccess.hasPasskeys(request, authority: phone.passkeyAuthority)
                let passkeyRoutes = ["/phone/passkeys/sign-in/options", "/phone/passkeys/sign-in/finish",
                                     "/phone/passkeys/enroll/options", "/phone/passkeys/enroll/finish"]
                let passkeyPage = path == "/phone/enroll" || path == "/auth/passkeys.js"
                if !supportsPasskeys, passkeyPage || passkeyRoutes.contains(path) { throw Abort(.notFound) }
                let signInAssets = ["/brand/wordmark.png", "/brand/icon.png", "/auth/appearance.js",
                                   "/auth/sign-in.css", "/auth/afterimage.css",
                                   "/fonts/BarlowCondensed-ExtraBold.ttf", "/embark/arenas/skyway-stadium.jpg"]
                let publicRoute = request.method == .POST && ((phone.hasAccessCode && path == "/phone/sign-in") || passkeyRoutes.contains(path)) ||
                    isRead && (passkeyPage || signInAssets.contains(path))
                if !publicRoute, let identity = await sessions.identity(PhoneAccess.token(request)) {
                    request.storage[SignedInRemotely.self] = true
                    if case .account(let id) = identity {
                        guard let account = try await store.accessAccount(id) else {
                            if let token = PhoneAccess.token(request) { await sessions.signOut(token) }
                            if request.method == .GET, path == "/" {
                                return headers(PhoneAccess.signInPage(passkeys: supportsPasskeys, accessCode: phone.hasAccessCode))
                            }
                            throw Abort(.unauthorized, reason: "Sign in to Highlighter.")
                        }
                        let playbackOnly = account.role == .viewer
                        request.storage[PlaybackAccount.self] = playbackOnly
                        if playbackOnly, !isRead, path != "/phone/sign-out" {
                            throw Abort(.forbidden, reason: "This account has playback access.")
                        }
                    }
                } else if !publicRoute {
                    if request.method == .GET, request.url.path == "/" {
                        return headers(PhoneAccess.signInPage(passkeys: supportsPasskeys, accessCode: phone.hasAccessCode))
                    }
                    throw Abort(.unauthorized, reason: "Sign in to Highlighter.")
                }
            } else if request.url.path.hasPrefix("/phone/") {
                throw Abort(.notFound)
            } else if peer.map(PhoneAccessConfiguration.isTrustedPeer) != true,
                      request.application.environment.name != "testing" {
                throw Abort(.forbidden, reason: "Trusted network access requires a private network or VPN connection.")
            }
        } else {
            let local = ["localhost", "127.0.0.1", "[::1]"]
            guard local.contains(host) || local.contains(where: { host.hasPrefix($0 + ":") }) else {
                throw Abort(.forbidden, reason: "Local Host required.")
            }
            if let peer = request.remoteAddress?.ipAddress, peer != "127.0.0.1", peer != "::1" {
                throw Abort(.forbidden, reason: "Local connection required.")
            }
            guard origin == nil || origin == "http://" + host || origin == "https://" + host else {
                throw Abort(.forbidden, reason: "Cross-origin access denied.")
            }
            if swiftBot, origin != nil { throw Abort(.forbidden, reason: "Use the SwiftBot integration for this route.") }
            if sharing { return try await shareResponse(request, next: next) }
        }
        return headers(try await next.respond(to: request))
    }

    private func shareResponse(_ request: Request, next: any AsyncResponder) async throws -> Response {
        guard try await instances.authorizeShare(key: request.headers.bearerAuthorization?.token) else {
            throw Abort(.unauthorized, reason: "A valid child share key is required.")
        }
        request.storage[AuthorizedInstanceShare.self] = true
        let response = headers(try await next.respond(to: request))
        response.headers.replaceOrAdd(name: .cacheControl, value: "private, no-store")
        return response
    }

    private func headers(_ response: Response) -> Response {
        let socket = phone.map { entry in
            entry.allowedHosts.map { "\(entry.sessions(for: $0) == nil ? "ws" : "wss")://\($0)" }.joined(separator: " ")
        }
            ?? "ws://localhost:* ws://127.0.0.1:*"
        response.headers.replaceOrAdd(name: "X-Content-Type-Options", value: "nosniff")
        response.headers.replaceOrAdd(name: "Referrer-Policy", value: "same-origin")
        response.headers.replaceOrAdd(name: "Content-Security-Policy", value: "default-src 'self'; img-src 'self' data: https://cdn.discordapp.com/avatars/ https://images.squarespace-cdn.com/content/62d66fa29e72c560f8efc020/; media-src 'self' blob:; connect-src 'self' \(socket); style-src 'self' 'unsafe-inline'; font-src 'self'; script-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'")
        if phone != nil { response.headers.replaceOrAdd(name: .cacheControl, value: "private, no-store") }
        return response
    }
}
actor ChangeHub {
    private struct Connection {
        let socket: WebSocket
        let authorized: @Sendable () async -> Bool
    }
    private var sockets: [UUID: Connection] = [:]
    private var closing = false

    func add(_ socket: WebSocket, authorized: @escaping @Sendable () async -> Bool) async {
        let allowed = await authorized()
        guard !closing, allowed else {
            socket.close(promise: nil)
            return
        }
        let id = UUID(); sockets[id] = Connection(socket: socket, authorized: authorized)
        socket.onClose.whenComplete { _ in Task { await self.remove(id) } }
    }
    private func remove(_ id: UUID) { sockets[id] = nil }
    func broadcast() async {
        let data = try? JSONCoding.encoder().encode(LibraryChange())
        let message = String(decoding: data ?? Data(), as: UTF8.self)
        for (id, connection) in sockets {
            let allowed = await connection.authorized()
            if connection.socket.isClosed || !allowed {
                sockets[id] = nil
                try? await connection.socket.close()
            } else {
                try? await connection.socket.send(message)
            }
        }
    }

    func close() async {
        closing = true
        let connected = sockets.values
        sockets.removeAll()
        for connection in connected { try? await connection.socket.close() }
    }
}
private struct ChangeHubKey: StorageKey {
    typealias Value = ChangeHub
}
private struct ChangeHubLifecycle: LifecycleHandler {
    let hub: ChangeHub
    func shutdownAsync(_ application: Application) async {
        await hub.close()
    }
}
/// Normalize a single inclusive byte range before delegating the file stream to Vapor.
/// This clamps overlong ends/suffixes and returns RFC 9110's 416 for unsatisfied ranges.
private func prepareRange(_ request: Request, size: Int64, modified: Double) throws -> Response? {
    guard let raw = request.headers.first(name: .range) else { return nil }
    if let validator = request.headers.first(name: "If-Range"), validator != "\"\(Int64(modified))-\(size)\"" {
        request.headers.remove(name: .range); return nil
    }
    let parts = raw.split(separator: "=", omittingEmptySubsequences: false)
    guard parts.count == 2 else { throw Abort(.badRequest, reason: "Malformed Range header") }
    guard parts[0].lowercased() == "bytes", !parts[1].contains(",") else {
        // Multiple ranges and other units are ignored; multipart byte responses are not implemented.
        request.headers.remove(name: .range); return nil
    }
    let bounds = parts[1].split(separator: "-", omittingEmptySubsequences: false)
    guard bounds.count == 2 else { throw Abort(.badRequest, reason: "Malformed byte range") }
    func number(_ value: Substring) throws -> Int64? {
        guard !value.isEmpty else { return nil }
        guard value.utf8.allSatisfy({ (48...57).contains($0) }), let parsed = Int64(value) else { throw Abort(.badRequest, reason: "Invalid range offset") }
        return parsed
    }
    let first = try number(bounds[0]), last = try number(bounds[1])
    guard first != nil || last != nil else { throw Abort(.badRequest, reason: "Empty byte range") }
    let start: Int64, end: Int64
    if let first { start = first; end = min(last ?? (size - 1), size - 1) }
    else { start = max(0, size - (last ?? 0)); end = size - 1 }
    guard size > 0, start < size, start <= end else {
        return Response(status: .rangeNotSatisfiable, headers: ["Content-Range": "bytes */\(size)", "Accept-Ranges": "bytes", "Cache-Control": "private, no-store"])
    }
    request.headers.range = HTTPHeaders.Range(unit: .bytes, ranges: [.within(start: Int(start), end: Int(end))])
    return nil
}

private func streamExport(_ req: Request, outputs: ClipOutputs, id: UUID, size expectedSize: Int64,
                          downloadName: String) async throws -> Response {
    guard let export = try? await outputs.locate(jobID: id, size: expectedSize) else { throw Abort(.notFound) }
    if let response = try prepareRange(req, size: expectedSize, modified: export.modified) { return response }
    let response = try await req.fileio.asyncStreamFile(at: export.url.path)
    response.headers.replaceOrAdd(name: .cacheControl, value: "private, no-store")
    if req.query[Bool.self, at: "download"] == true {
        let safe = String(downloadName.prefix(128).map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "-" })
        response.headers.replaceOrAdd(name: .contentDisposition, value: "attachment; filename=\"\(safe).mp4\"")
    }
    return response
}

private func streamChildVideo(_ req: Request, upstream: URLRequest) async throws -> Response {
    guard let url = upstream.url else { throw Abort(.badGateway, reason: "The child playback address is unavailable.") }
    var outgoing = HTTPClientRequest(url: url.absoluteString)
    if let authorization = upstream.value(forHTTPHeaderField: "Authorization") {
        outgoing.headers.replaceOrAdd(name: .authorization, value: authorization)
    }
    for name in [HTTPHeaders.Name.range, .ifRange] {
        if let value = req.headers.first(name: name) { outgoing.headers.replaceOrAdd(name: name, value: value) }
    }
    outgoing.headers.replaceOrAdd(name: .acceptEncoding, value: "identity")
    let response: HTTPClientResponse
    do { response = try await req.application.http.client.shared.execute(outgoing, timeout: .seconds(7_200)) }
    catch {
        try Task.checkCancellation()
        throw Abort(.badGateway, reason: "The child did not respond to the playback request.")
    }
    var headers: HTTPHeaders = ["Cache-Control": "private, no-store", "X-Content-Type-Options": "nosniff"]
    for name in [HTTPHeaders.Name.acceptRanges, .contentRange, .eTag, .lastModified] {
        if let value = response.headers.first(name: name) { headers.replaceOrAdd(name: name, value: value) }
    }
    switch response.status {
    case .rangeNotSatisfiable: return Response(status: .rangeNotSatisfiable, headers: headers)
    case .notFound: throw Abort(.notFound, reason: "This video is unavailable on the child. Check its Highlighter version and recording status.")
    case .conflict: throw Abort(.conflict, reason: "The child could not open the recording. Check its file or watched folder.")
    case .ok, .partialContent: break
    default: throw Abort(.badGateway, reason: "The child refused playback (HTTP \(response.status.code)).")
    }
    let type = response.headers.first(name: .contentType)?.split(separator: ";").first?.lowercased()
    guard let type, type.hasPrefix("video/") || type == "application/octet-stream" else {
        throw Abort(.badGateway, reason: "The child returned a non-video response.")
    }
    headers.replaceOrAdd(name: .contentType, value: type)
    let byteCount = response.headers.first(name: .contentLength).flatMap(Int.init)
    if response.status == .partialContent, (byteCount ?? 0) <= 0 || headers.first(name: .contentRange) == nil {
        throw Abort(.badGateway, reason: "The child returned an incomplete video range.")
    }
    let body = Response.Body(managedAsyncStream: { writer in
        for try await chunk in response.body {
            try await writer.writeBuffer(chunk)
        }
    }, count: byteCount.flatMap { $0 >= 0 ? $0 : nil } ?? -1)
    return Response(status: response.status, headers: headers, body: body)
}

private func privateJSON<Value: Content>(_ value: Value) throws -> Response {
    let response = Response(headers: ["Cache-Control": "private, no-store"])
    try response.content.encode(value)
    return response
}

private func highlightName(recording: Recording?, report: ReelReport) -> String {
    func component(_ label: String?, limit: Int) -> String? {
        guard let label else { return nil }
        let words = label.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .lowercased().split { !$0.isASCII || !($0.isLetter || $0.isNumber) }
        let safe = String(words.joined(separator: "-").prefix(limit)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return safe.isEmpty ? nil : safe
    }
    let date = ISO8601DateFormatter()
    date.formatOptions = [.withFullDate]
    date.timeZone = .current
    let identity = report.identity ?? recording.map { ReelIdentity(recording: $0, cues: report.cues, segments: report.segments) }
    let count = report.segments.count
    let components: [String?] = [
        recording.map { date.string(from: $0.recordedAt) },
        component(identity?.mode, limit: 36) ?? "the-finals",
        component(identity?.headline, limit: 36) ?? "highlights",
        count == 1 ? "1-play" : "\(count)-plays",
        String(report.jobID.uuidString.prefix(8)).lowercased(),
    ]
    return components.compactMap { $0 }.joined(separator: "-")
}

public func configure(_ app: Application, configuration c: ServerConfiguration, store: LibraryStore, ingestor: FolderIngestor,
                      worker: JobWorker, discord: DiscordPublisher? = nil, phone: PhoneAccess? = nil,
                      phoneURL: String? = nil, inspector: HUDInspector = HUDInspector(),
                      matchLookup: ArenyzeMatches? = nil, finalsLookup: ArenyzeMatches? = nil,
                      sharedOutputs: ClipOutputs? = nil, network: NetworkAccessControl? = nil,
                      playScopeLookup: PlayScopeMatches = PlayScopeMatches(), sharedInstances: InstanceHub? = nil,
                      voiceProblem: String? = VoiceProfilePipeline.problem) throws {
    try c.validate()
    let storage = URL(fileURLWithPath: c.storagePath), webRoot = URL(fileURLWithPath: c.webRoot)
    let outputs = sharedOutputs ?? ClipOutputs(store: store, storage: storage, webRoot: webRoot)
    let instances = sharedInstances ?? InstanceHub(store: store, storage: storage, webRoot: webRoot, finalsLookup: finalsLookup, playScope: playScopeLookup)
    ContentConfiguration.global.use(encoder: JSONCoding.encoder(), for: .json)
    ContentConfiguration.global.use(decoder: JSONCoding.decoder(), for: .json)
    app.http.server.configuration.hostname = phone.map { $0.settings.address == "auto" ? "0.0.0.0" : $0.settings.address } ?? c.host
    app.http.server.configuration.port = phone?.settings.port ?? c.port
    app.http.server.configuration.tlsConfiguration = phone?.tls
    app.http.client.configuration = .init(redirectConfiguration: .disallow,
                                         timeout: .init(connect: .seconds(8), read: .seconds(25)))
    app.routes.defaultMaxBodySize = "16kb"
    app.middleware.use(AccessMiddleware(phone: phone, store: store, instances: instances))
    app.middleware.use(FileMiddleware(publicDirectory: URL(fileURLWithPath: c.webRoot).standardizedFileURL.path))
    phone?.registerAuthentication(on: app)
    let changes = ChangeHub()
    app.storage[ChangeHubKey.self] = changes
    app.lifecycle.use(ChangeHubLifecycle(hub: changes))
    let api = app.grouped("api", "v1")
    if let phone { registerPasskeys(on: app, phone: phone, store: store) }
    else { registerAccountManagement(on: api, store: store, network: network) }
    @Sendable func canManage(_ req: Request) -> Bool {
        req.storage[PlaybackAccount.self] != true &&
            (req.storage[SignedInRemotely.self] == true || phone?.settings.allowsAdministration != false)
    }
    @Sendable func requireManagementAccess(_ req: Request) throws {
        guard canManage(req) else { throw Abort(.forbidden, reason: "This session has playback access.") }
    }
    @Sendable func coachingStatus() async throws -> CoachingStatus {
        let availability = CoachingPipeline.availability()
        return try await CoachingStatus(available: availability.available, reason: availability.reason,
            analyzedRecordings: store.coachingRecordingIDs(), reviews: store.allCoachingReviews(), externalReviews: store.externalCoachingReviews(),
            externalAvailable: ExternalCoachingPipeline.executable != nil, videos: store.coachingVideos(), notes: store.coachingNotes())
    }
    @Sendable func enqueueCoaching(_ input: CoachingQueueRequest) async throws -> [PersistentJob] {
        let availability = CoachingPipeline.availability()
        guard availability.available else { throw Abort(.serviceUnavailable, reason: availability.reason ?? "Local coaching is unavailable.") }
        let ids = Set(input.recordingIDs)
        guard !ids.isEmpty, ids.count <= 20, ids.isSubset(of: Set(try await store.coachingRecordingIDs())) else {
            throw Abort(.badRequest, reason: "Select up to 20 fully analyzed THE FINALS recordings.")
        }
        var jobs: [PersistentJob] = []
        for id in input.recordingIDs where !jobs.contains(where: { $0.recordingID == id }) {
            jobs.append(try await store.enqueueCoaching(recordingID: id, regenerate: input.regenerate == true, renderVideo: input.renderVideo == true))
        }
        return jobs
    }
    @Sendable func enqueueCoachingSample(_ input: CoachingSampleRequest) async throws -> PersistentJob {
        let availability = CoachingPipeline.availability()
        guard availability.available else { throw Abort(.serviceUnavailable, reason: availability.reason ?? "Local coaching is unavailable.") }
        return try await store.enqueueCoachingSample(recordingID: input.recordingID, range: input.range, frameTimes: input.frameTimes)
    }
    let coach = api.grouped("coach")
    coach.get { req async throws -> Response in
        try requireManagementAccess(req)
        return try await privateJSON(coachingStatus())
    }
    coach.post("reviews") { req async throws -> [PersistentJob] in
        try requireManagementAccess(req)
        return try await enqueueCoaching(req.content.decode(CoachingQueueRequest.self))
    }
    coach.post("samples") { req async throws -> PersistentJob in
        try requireManagementAccess(req)
        let input = try req.content.decode(CoachingSampleRequest.self)
        do { return try await enqueueCoachingSample(input) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    coach.post("estimate") { req async throws -> Response in
        try requireManagementAccess(req)
        let input = try req.content.decode(CoachingEstimateRequest.self)
        do { return try await privateJSON(store.estimateExternalCoaching(reviewIDs: input.reviewIDs, model: input.model,
            cliAvailable: ExternalCoachingPipeline.executable != nil, visual: input.visual == true)) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    coach.post("recording-estimate") { req async throws -> Response in
        try requireManagementAccess(req)
        let input = try req.content.decode(CoachingRecordingEstimateRequest.self)
        let roster = (try? await discord?.finalsRoster().lookupIDs) ?? []
        do { return try await privateJSON(store.estimateRecordingCoaching(recordingID: input.recordingID, model: input.model,
            renderVideo: input.renderVideo == true, roster: roster, cliAvailable: ExternalCoachingPipeline.executable != nil)) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    coach.put("notes", ":id") { req async throws -> Response in
        try requireManagementAccess(req)
        do { return try await privateJSON(store.saveCoachingNote(recordingID: id(req), text: req.content.decode(CoachingNoteRequest.self).text)) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    coach.post("videos") { req async throws -> PersistentJob in
        try requireManagementAccess(req)
        let input = try req.content.decode(CoachingVideoRequest.self)
        guard input.confirm else { throw Abort(.badRequest, reason: "Confirm local narrated video production first.") }
        do { return try await store.enqueueCoachingVideo(reviewID: input.reviewID, regenerate: input.regenerate == true) }
        catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
    }
    coach.get("videos", ":id", "video") { req async throws -> Response in
        try requireManagementAccess(req)
        let jobID = try id(req)
        guard let job = try await store.job(jobID), job.state == .completed, job.type == .coachingVideo,
              let report = try await store.coachingVideo(jobID) else { throw Abort(.notFound, reason: "The narrated coaching video is not ready.") }
        let file = try await outputs.locate(jobID: jobID, size: report.artifact.fileSize).url
        let response = try await req.fileio.asyncStreamFile(at: file.path)
        response.headers.replaceOrAdd(name: .cacheControl, value: "private, no-store")
        return response
    }
    coach.post("videos", ":id", "post") { req async throws -> DiscordDelivery in
        try requireManagementAccess(req)
        guard try req.content.decode(CoachingApprovalRequest.self).confirm, let discord else {
            throw Abort(.conflict, reason: "Confirm the Discord post and connect a publishing server first.")
        }
        let jobID = try id(req)
        guard let job = try await store.job(jobID), job.type == .coachingVideo, job.state == .completed else { throw Abort(.notFound) }
        return try await discord.queue(reelID: jobID)
    }
    coach.post("estimate", ":id", "approve") { req async throws -> PersistentJob in
        try requireManagementAccess(req)
        guard try req.content.decode(CoachingApprovalRequest.self).confirm else { throw Abort(.badRequest, reason: "Confirm the estimated external usage first.") }
        guard ExternalCoachingPipeline.executable != nil else { throw Abort(.serviceUnavailable, reason: "Install the supported Codex CLI on the task Mac.") }
        do { return try await store.approveExternalCoaching(id(req)) }
        catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
    }
    coach.delete("estimate", ":id") { req async throws -> HTTPStatus in
        try requireManagementAccess(req)
        try await store.declineExternalCoaching(id(req))
        return .noContent
    }
    coach.get("previews", ":id", "video") { req async throws -> Response in
        try requireManagementAccess(req)
        let jobID = try id(req)
        guard let job = try await store.job(jobID), job.state == .completed,
              job.type == .coachingReview || job.type == .coachingExternal else { throw Abort(.notFound) }
        let root = storage.appendingPathComponent("coaching-previews")
        let file = root.appendingPathComponent(jobID.uuidString + ".mp4")
        guard MediaPaths.contained(file.path, root: root.path), (try? MediaPaths.signature(file)) != nil else {
            throw Abort(.notFound, reason: "This review has no rendered clip preview.")
        }
        let response = try await req.fileio.asyncStreamFile(at: file.path)
        response.headers.replaceOrAdd(name: .cacheControl, value: "private, no-store")
        return response
    }
    // Voices identify people. They need a full-access session, and no route shares them with another Mac or Discord.
    let voices = api.grouped("voices")
    @Sendable func voiceLibrary() async throws -> Response {
        try await privateJSON(store.voiceLibrary(problem: voiceProblem, modelInstalled: VoiceModel(storage: storage).isInstalled))
    }
    @Sendable func voiceChange(_ body: @Sendable () async throws -> Void) async throws -> Response {
        do { try await body() }
        catch PlatformError.missing(let reason) { throw Abort(.notFound, reason: reason) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
        return try await voiceLibrary()
    }
    @Sendable func stopActiveVoiceScan() async throws {
        if let active = await worker.activeJobID(), try await store.job(active)?.type == .voiceScan { try await worker.cancel(active) }
    }
    voices.get { req async throws -> Response in
        try requireManagementAccess(req)
        return try await voiceLibrary()
    }
    api.put("settings", "voices") { req async throws -> Response in
        try requireManagementAccess(req)
        let input = try req.content.decode(VoiceSettings.self)
        if input.enabled, let voiceProblem { throw Abort(.conflict, reason: voiceProblem) }
        return try await voiceChange {
            try await store.updateVoiceSettings(input)
            if !input.enabled { try await stopActiveVoiceScan() }
        }
    }
    voices.post("scan") { req async throws -> VoiceScanResult in
        try requireManagementAccess(req)
        let input = try req.content.decode(VoiceScanRequest.self)
        do {
            guard let recordingID = input.recordingID else { return try await VoiceScanResult(queued: store.enqueueMissingVoiceScans()) }
            _ = try await store.enqueueVoiceScan(recordingID: recordingID, expectedVoices: input.expectedVoices)
            return VoiceScanResult(queued: 1)
        } catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    voices.patch { req async throws -> Response in
        try requireManagementAccess(req)
        let input = try req.content.decode(VoiceAnswerRequest.self)
        return try await voiceChange {
            var answers: [VoiceAnswer] = []
            if let name = input.name { answers.append(.name(name)) }
            if let voiceID = input.sameAs { answers.append(.sameAs(voiceID)) }
            if input.gameAnnouncer == true { answers.append(.gameAnnouncer) }
            if input.unknown == true { answers.append(.unknown) }
            if input.discordUserID != nil || input.embarkID != nil {
                guard let people = try await discord?.voicePeople() else { throw PlatformError.invalid("People are unavailable.") }
                let member = people.members.first { $0.id == input.discordUserID }
                if input.discordUserID != nil && member == nil {
                    throw PlatformError.invalid("That Discord member is no longer on the list. Choose again or type a name.")
                }
                if let id = input.embarkID {
                    guard let player = people.players.first(where: { $0.caseInsensitiveCompare(id) == .orderedSame }) else {
                        throw PlatformError.invalid("Select a player from your roster or club.")
                    }
                    let link = people.links.first { $0.embarkID.caseInsensitiveCompare(player) == .orderedSame }
                    guard member == nil || link == nil || member?.id == link?.member.id,
                          !people.links.contains(where: { $0.member.id == member?.id && $0.embarkID.caseInsensitiveCompare(player) != .orderedSame })
                    else { throw PlatformError.invalid("These accounts belong to different people.") }
                    answers.append(.player(embarkID: player, member: member ?? link?.member))
                } else if let member {
                    if let link = people.links.first(where: { $0.member.id == member.id }) {
                        answers.append(.player(embarkID: link.embarkID, member: member))
                    } else { answers.append(.discord(member)) }
                }
            }
            guard answers.count == 1 else { throw PlatformError.invalid("Say who the voice is in one way.") }
            try await store.answerVoices(input.voiceIDs, answers[0])
        }
    }
    voices.get("recordings", ":id") { req async throws -> Response in
        try requireManagementAccess(req)
        return try await privateJSON(store.recordingVoices(id(req)))
    }
    voices.get("people") { req async throws -> Response in
        try requireManagementAccess(req)
        return try await privateJSON(discord?.voicePeople(includeAvatars: true) ?? VoicePeopleStatus(source: nil))
    }
    voices.post("undo") { req async throws -> Response in
        try requireManagementAccess(req)
        return try await voiceChange { try await store.undoVoiceAnswer() }
    }
    voices.delete(":id") { req async throws -> Response in
        try requireManagementAccess(req)
        let voiceID = try id(req)
        return try await voiceChange { try await store.deleteVoice(voiceID) }
    }
    voices.delete { req async throws -> Response in
        try requireManagementAccess(req)
        return try await voiceChange {
            try await stopActiveVoiceScan()
            try await store.deleteAllVoices()
        }
    }
    voices.get(":id", "samples", ":index") { req async throws -> Response in
        try requireManagementAccess(req)
        let samples = try await store.voiceSamples(id(req))
        guard let index = req.parameters.get("index", as: Int.self), samples.indices.contains(index),
              let recording = try await store.recording(samples[index].recordingID) else { throw Abort(.notFound, reason: "Sample not found.") }
        let range = samples[index].range
        do {
            let source = try await MediaPaths.authorized(recording, folders: ingestor.folders())
            let wav = try await Task.detached(priority: .userInitiated) { try await VoiceAudio.clip(source: source, range: range) }.value
            return Response(headers: ["Content-Type": "audio/wav", "Cache-Control": "private, no-store"], body: .init(data: wav))
        } catch { throw Abort(.conflict, reason: "The recording for this sample cannot be read. \(error.localizedDescription)") }
    }
    @Sendable func taskWindow(_ selection: InstanceTaskSelection?) throws -> DateInterval? {
        let zone = selection?.timeZone ?? TimeZone.current.identifier
        if let day = selection?.day {
            let start = try RecordingRecheckDay(day: day, timeZone: zone).window().start
            let end = try RecordingRecheckDay(day: selection?.throughDay ?? day, timeZone: zone).window().end
            guard end > start, end.timeIntervalSince(start) <= 32 * 86_400 else {
                throw PlatformError.invalid("Choose an inclusive date range of up to 31 days.")
            }
            return DateInterval(start: start, end: end)
        }
        return nil
    }
    @Sendable func taskRecordings(_ selection: InstanceTaskSelection?) async throws -> [Recording] {
        let ids = Set(try await store.coachingRecordingIDs())
        let window = try taskWindow(selection)
        return try await store.recordings().filter { recording in
            ids.contains(recording.id) && (window.map { recording.recordedAt >= $0.start && recording.recordedAt < $0.end } ?? true)
        }.sorted { $0.recordedAt > $1.recordedAt }
    }
    @Sendable func taskPage(_ selection: InstanceTaskSelection?, count: Int) throws -> (offset: Int, next: Int?) {
        let page = selection?.page ?? 0
        guard (0...100_000).contains(page) else { throw PlatformError.invalid("Choose a valid page.") }
        return (page * 20, (page + 1) * 20 < count ? page + 1 : nil)
    }
    @Sendable func taskJobs(_ jobs: [PersistentJob], child: Bool) async throws -> [InstanceTaskJob] {
        let recordings = Dictionary(uniqueKeysWithValues: try await store.recordings().map { ($0.id, $0) })
        let reviews = Dictionary(uniqueKeysWithValues: try await store.allCoachingReviews().map { ($0.jobID, $0) })
        let external = Dictionary(uniqueKeysWithValues: try await store.externalCoachingReviews().map { ($0.jobID, $0) })
        let videos = Dictionary(uniqueKeysWithValues: try await store.coachingVideos().map { ($0.jobID, $0) })
        return jobs.map { job in
            let review = reviews[job.id]
            let comparison = external[job.id]
            let related = (job.coachingReviewID ?? comparison?.reviewIDs.first).flatMap { reviews[$0] }
            let recording = (job.recordingID ?? related?.recordingID).flatMap { recordings[$0] }
            let title = job.reelTitle ?? job.montageRequest?.title ?? job.montageRequest?.defaultTitle ?? review?.title ?? related?.title ?? recording?.displayTitle
            let reel = !child && job.reelRemovedAt == nil && (job.type == .dailyMontage || (job.type == .highlightReel && job.reelOutcome == .exported) || videos[job.id] != nil)
            let publishable = job.state == .completed && (reel || review != nil || comparison != nil)
            return InstanceTaskJob(job, title: title, player: review?.player ?? related?.player ?? recording?.player,
                recordedAt: review?.recordedAt ?? related?.recordedAt ?? recording?.recordedAt,
                publishable: publishable, visualReview: review?.sampleRange != nil && review?.previewAvailable == true,
                recordingID: recording?.id, localReviewID: (review ?? related)?.jobID, canRenderVideo: review.map { !$0.chapters.isEmpty })
        }
    }
    @Sendable func localTask(_ command: InstanceTaskCommand, child: Bool = false,
                             authorize: @Sendable () async throws -> Void = {}) async throws -> InstanceTaskResult {
        let selection = command.selection
        switch command.action {
        case .targets:
            let status = try await instances.status()
            let local = InstanceTaskTarget(id: nil, name: status.role == .parent ? "Parent" : "This server")
            let children = child || status.role != .parent ? [] : status.children.map { InstanceTaskTarget(id: $0.id, name: $0.name) }
            return InstanceTaskResult(message: "Choose a task server.", targets: [local] + children)
        case .status:
            let active = try await store.jobs().filter { ($0.state == .queued || $0.state == .running) && $0.type != .voiceScan }
            let message = active.isEmpty ? "Highlighter v\(HighlighterVersion.current) is online and idle."
                                         : "Highlighter v\(HighlighterVersion.current) is online. Active or queued jobs: \(active.count)."
            return InstanceTaskResult(message: message, jobs: try await taskJobs(Array(active.prefix(20)), child: child))
        case .scan:
            try await authorize()
            Task { await ingestor.scan() }
            return InstanceTaskResult(message: "Highlighter is checking its watched folders.")
        case .recordings:
            let recordings = try await taskRecordings(selection)
            let page = try taskPage(selection, count: recordings.count)
            return InstanceTaskResult(message: "\(recordings.count) recordings have completed gameplay scans.",
                recordings: recordings.dropFirst(page.offset).prefix(20).map(InstanceTaskRecording.init), nextPage: page.next)
        case .catalog:
            let jobs = try await store.jobs().filter { $0.type != .mediaImport && $0.type != .voiceScan }
            let items = try await taskJobs(jobs, child: child)
            let catalog = selection?.catalog ?? .activity
            let window = try taskWindow(selection)
            let recordings = Set(selection?.recordingIDs ?? [])
            let filtered = items.filter { item in
                if let window, let date = item.recordedAt, !window.contains(date) { return false }
                if !recordings.isEmpty, item.recordingID.map(recordings.contains) != true { return false }
                switch catalog {
                case .activity: return true
                case .posts: return item.publishable == true
                case .reels: return item.publishable == true && (item.type == .dailyMontage || item.type == .highlightReel || item.type == .coachingVideo)
                case .localReviews: return item.type == .coachingReview && item.publishable == true && (selection?.visual != true || item.visualReview == true)
                }
            }
            let page = try taskPage(selection, count: filtered.count)
            let noun = switch catalog {
            case .activity: "tasks"
            case .posts: "items ready to share"
            case .reels: "finished reels"
            case .localReviews: "completed local reviews"
            }
            return InstanceTaskResult(message: "\(filtered.count) \(noun).",
                jobs: Array(filtered.dropFirst(page.offset).prefix(20)), nextPage: page.next)
        case .coach:
            let ids: [UUID]
            if let selected = selection?.recordingIDs, !selected.isEmpty { ids = selected }
            else if selection?.day != nil { ids = try await taskRecordings(selection).map(\.id) }
            else { throw PlatformError.invalid("Choose recordings or a recording date first.") }
            try await authorize()
            if selection?.engine == .codex {
                guard ids.count == 1, let recording = ids.first else { throw PlatformError.invalid("Choose one recording for a Codex coaching estimate.") }
                let roster = (try? await discord?.finalsRoster().lookupIDs) ?? []
                let estimate = try await store.estimateRecordingCoaching(recordingID: recording, model: selection?.model,
                    renderVideo: selection?.renderVideo == true, roster: roster, cliAvailable: ExternalCoachingPipeline.executable != nil)
                return InstanceTaskResult(message: "Codex coaching estimate is ready. Confirm the usage to begin.", estimate: estimate)
            }
            let jobs = try await enqueueCoaching(CoachingQueueRequest(recordingIDs: ids, regenerate: false, renderVideo: selection?.renderVideo))
            return InstanceTaskResult(message: selection?.renderVideo == true ? "Coaching review and narrated video requested." : "Coaching review requested.",
                jobs: try await taskJobs(jobs, child: child))
        case .coachingVideo:
            guard selection?.confirm == true, let reviewID = selection?.jobID else { throw PlatformError.invalid("Confirm production of the selected coaching review.") }
            try await authorize()
            let job = try await store.enqueueCoachingVideo(reviewID: reviewID)
            return InstanceTaskResult(message: "Narrated coaching video requested.", jobs: try await taskJobs([job], child: child))
        case .sample:
            guard let ids = selection?.recordingIDs, ids.count == 1, let recordingID = ids.first,
                  let range = selection?.range, range.start.isFinite, range.end.isFinite,
                  range.start >= 0, (2...20).contains(range.duration) else {
                throw PlatformError.invalid("Choose one recording and a 2–20 second clip range.")
            }
            try await authorize()
            let frameTimes = [0.15, 0.5, 0.85].map { range.start + range.duration * $0 }
            let job = try await enqueueCoachingSample(CoachingSampleRequest(recordingID: recordingID, range: range, frameTimes: frameTimes))
            return InstanceTaskResult(message: "Local clip preview queued. Open Coaching on the task server to watch it.", jobs: try await taskJobs([job], child: child))
        case .reel:
            guard let discord else { throw Abort(.serviceUnavailable) }
            let schedule = try await discord.status().schedule
            let cadence = selection?.cadence ?? .daily
            let request: DailyMontageRequest
            if let day = selection?.day {
                request = .automatic(day: day, throughDay: selection?.throughDay,
                    timeZone: selection?.timeZone ?? schedule.timeZone, cadence: cadence, includeChildren: !child)
            } else {
                guard let period = schedule.latestCompleted(cadence, at: Date()) else {
                    throw PlatformError.invalid("There isn’t a finished session to build yet.")
                }
                request = period.request
            }
            let plan = try await DailyMontagePipeline.plan(request, in: store, instances: child ? nil : instances,
                roster: discord.finalsRoster().lookupIDs)
            try await authorize()
            let job = try await store.enqueueMontage(plan)
            return InstanceTaskResult(message: "Reel queued for \(request.dateLabel).", jobs: [InstanceTaskJob(job)])
        case .job:
            guard let id = selection?.jobID, let job = try await store.job(id), job.type != .voiceScan else {
                throw Abort(.notFound, reason: "Job not found.")
            }
            let review = try await store.coachingReview(id)
            let external = job.type == .coachingExternal && job.state == .completed ? try await store.externalCoachingReviews().first { $0.jobID == id } : nil
            let production = review == nil ? nil : try await store.jobs().first { $0.type == .coachingVideo && $0.coachingReviewID == id }
            return InstanceTaskResult(message: "\(job.type.rawValue) is \(job.state.rawValue) (\(Int(job.progress * 100))%).",
                jobs: try await taskJobs([job] + (production.map { [$0] } ?? []), child: child), reviewSummary: review.map { String($0.summary.prefix(1100)) } ?? external.map { String($0.response.prefix(1100)) },
                reviewPost: review.map { InstanceTaskReviewPost(review: $0) } ?? external.map { InstanceTaskReviewPost(external: $0) })
        case .shareReview:
            guard selection?.confirm == true, let id = selection?.jobID else { throw PlatformError.invalid("Confirm the coaching review post first.") }
            guard let job = try await store.job(id), job.state == .completed else { throw PlatformError.invalid("Choose a completed coaching review.") }
            let post: InstanceTaskReviewPost
            if let review = try await store.coachingReview(id) {
                post = InstanceTaskReviewPost(review: review)
            } else if job.type == .coachingExternal, let review = try await store.externalCoachingReviews().first(where: { $0.jobID == id }) {
                post = InstanceTaskReviewPost(external: review)
            } else { throw PlatformError.invalid("Choose a completed coaching review.") }
            try await authorize()
            return InstanceTaskResult(message: "Coaching review ready to post.", reviewPost: post)
        case .post:
            guard !child, let discord else { throw PlatformError.invalid("Post from the parent instance.") }
            guard selection?.confirm == true else { throw PlatformError.invalid("Confirm the Discord post first.") }
            guard let id = selection?.jobID, let job = try await store.job(id), job.state == .completed,
                  job.type == .dailyMontage || job.type == .highlightReel || job.type == .coachingVideo else { throw PlatformError.invalid("Choose a finished reel or coaching video.") }
            try await authorize()
            let delivery = try await discord.queue(reelID: id)
            return InstanceTaskResult(message: "Discord delivery is \(delivery.state.rawValue).",
                deliveryID: delivery.id, deliveryState: delivery.state.rawValue)
        case .delivery:
            guard !child else { throw PlatformError.invalid("Track Discord delivery from the parent instance.") }
            let selected: DiscordDelivery?
            if let id = selection?.deliveryID { selected = try await store.discordDelivery(id) }
            else if let jobID = selection?.jobID, let discord {
                selected = try await discord.status().deliveries.first { $0.reelID == jobID }
            } else { selected = nil }
            guard let delivery = selected else {
                throw Abort(.notFound, reason: "Delivery not found.")
            }
            return InstanceTaskResult(message: "Discord delivery is \(delivery.state.rawValue). \(delivery.detail ?? "")",
                deliveryID: delivery.id, deliveryState: delivery.state.rawValue)
        case .estimate:
            let ids: [UUID]
            if let selected = selection?.reviewIDs, !selected.isEmpty { ids = selected }
            else if selection?.day != nil, selection?.visual != true {
                let recordings = Set(try await taskRecordings(selection).map(\.id))
                var seen = Set<UUID>()
                ids = try await store.coachingReviews().filter { recordings.contains($0.recordingID) && seen.insert($0.recordingID).inserted }.map(\.jobID)
            } else { throw PlatformError.invalid("Choose completed review IDs or a recording date.") }
            try await authorize()
            let estimate = try await store.estimateExternalCoaching(reviewIDs: ids, model: selection?.model,
                cliAvailable: ExternalCoachingPipeline.executable != nil, visual: selection?.visual == true)
            return InstanceTaskResult(message: "External review estimate created. Confirm before running.", estimate: estimate)
        case .approve:
            guard selection?.confirm == true, let quote = selection?.quoteID else { throw PlatformError.invalid("Confirm a specific estimate first.") }
            guard ExternalCoachingPipeline.executable != nil else { throw Abort(.serviceUnavailable, reason: "Install the supported Codex CLI on the task Mac.") }
            try await authorize()
            let job = try await store.approveExternalCoaching(quote)
            return InstanceTaskResult(message: "Approved external review queued.", jobs: [InstanceTaskJob(job)])
        case .decline:
            guard let quote = selection?.quoteID else { throw PlatformError.invalid("Choose an estimate to decline.") }
            try await authorize()
            try await store.declineExternalCoaching(quote)
            return InstanceTaskResult(message: "External estimate declined.")
        }
    }
    @Sendable func serverStatus(_ req: Request) async -> ServerStatus {
        let address = await network?.status().urls.first ?? phoneURL
        let manage = canManage(req)
        let role = manage ? try? await instances.status().role : nil
        return ServerStatus(localOnly: phone == nil, phoneURL: address, canManageSettings: manage, instanceRole: role)
    }
    api.get("status") { req in await serverStatus(req) }
    if let network {
        api.get("settings", "network") { _ in await network.status() }
        api.put("settings", "network") { req async throws -> NetworkAccessStatus in
            try requireManagementAccess(req)
            let input = try req.content.decode(NetworkAccessOptions.self)
            do { return try await network.update(input) }
            catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
        }
    }
    api.get("capabilities") { _ async in await Task.detached(priority: .utility) { HardwareCapabilities.current() }.value }
    api.get("library") { _ async throws -> LibrarySnapshot in
        let recordings = try await store.recordings(); let jobs = try await store.jobs(); let errors = await ingestor.errors
        return try await LibrarySnapshot(recordings: recordings, jobs: jobs, folders: ingestor.folders(), scanErrors: errors)
    }
    api.get("recordings") { _ async throws in try await store.recordings() }
    api.get("jobs") { _ async throws in try await store.jobs() }
    api.get("folders") { _ async throws in try await ingestor.folders() }
    api.get("folders", "monitor") { _ async throws in
        try await ingestor.monitor()
    }
    api.get("settings", "folder-processing") { _ in try await ingestor.settings() }
    api.put("settings", "folder-processing") { req async throws -> FolderProcessingSettings in
        try requireManagementAccess(req)
        let options = try req.content.decode(FolderProcessingSettings.self)
        do { return try await store.updateFolderProcessingSettings(options) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    api.post("folders") { req async throws -> WatchedFolder in
        try requireManagementAccess(req)
        let input = try req.content.decode(AddWatchedFolder.self)
        do { return try await ingestor.add(input) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    api.post("folders", ":folder", "pause") { req async throws -> FolderMonitor in
        guard let folder = req.parameters.get("folder") else { throw Abort(.badRequest) }
        let input = try req.content.decode(FolderPauseRequest.self)
        do {
            try await ingestor.setPaused(folder, paused: input.paused)
            return try await ingestor.monitor()
        } catch PlatformError.missing(let reason) { throw Abort(.notFound, reason: reason) }
    }
    api.post("folders", ":folder", "subfolders") { req async throws -> FolderMonitor in
        guard let folder = req.parameters.get("folder") else { throw Abort(.badRequest) }
        let input = try req.content.decode(FolderSubfoldersRequest.self)
        do {
            try await ingestor.setSubfolders(folder, include: input.includeSubfolders)
            return try await ingestor.monitor()
        } catch PlatformError.missing(let reason) { throw Abort(.notFound, reason: reason) }
    }
    api.get("settings", "clip-exports") { req async throws -> ClipExportSettings in
        let saved = try await store.clipExportSettings()
        return ClipExportSettings(destination: saved.destination, customPath: canManage(req) ? saved.customPath : nil,
                                  presentation: saved.presentation, frameStyle: saved.resolvedFrameStyle)
    }
    api.put("settings", "clip-exports") { req async throws -> ClipExportSettings in
        let input = try req.content.decode(ClipExportSettings.self)
        if input.destination == .custom || input.customPath != nil { try requireManagementAccess(req) }
        do { return try await outputs.update(input) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    api.get("settings", "highlights") { _ async throws -> HighlightSelection in
        try await store.highlightSelection()
    }
    api.put("settings", "highlights") { req async throws -> HighlightSelection in
        let input = try req.content.decode(HighlightSelection.self)
        do { return try await store.updateHighlightSelection(input) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    api.post("scan") { req async throws -> ServerStatus in
        await ingestor.scan()
        return await serverStatus(req)
    }
    let finalsRoster = api.grouped("settings", "finals-roster")
    finalsRoster.get { req async throws -> FinalsRoster in
        try requireManagementAccess(req)
        return try await discord?.finalsRoster() ?? FinalsRoster()
    }
    finalsRoster.put { req async throws -> FinalsRoster in
        try requireManagementAccess(req)
        guard let discord else { throw Abort(.serviceUnavailable) }
        let input = try req.content.decode(FinalsRosterUpdate.self)
        do { return try await discord.updateFinalsRoster(players: input.players, clubURL: input.clubURL) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    let playerLinks = api.grouped("settings", "player-links")
    playerLinks.get { req async throws -> Response in
        try requireManagementAccess(req)
        guard let discord else { throw Abort(.serviceUnavailable) }
        return try await privateJSON(discord.playerLinks())
    }
    playerLinks.put { req async throws -> Response in
        try requireManagementAccess(req)
        guard let discord else { throw Abort(.serviceUnavailable) }
        let link = try req.content.decode(PlayerLinkUpdate.self)
        do { return try await privateJSON(discord.updatePlayerLink(embarkID: link.embarkID, memberID: link.discordUserID)) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    let arenyze = api.grouped("settings", "arenyze")
    arenyze.get { req async throws -> ArenyzeSettingsStatus in
        guard let matchLookup else { return ArenyzeSettingsStatus(keySource: .none, canSaveKey: false) }
        let saved = try await matchLookup.settings()
        return ArenyzeSettingsStatus(keySource: saved.keySource, canSaveKey: canManage(req) && saved.canSaveKey,
                                     lookupAvailable: canManage(req) && saved.lookupAvailable)
    }
    arenyze.put { req async throws -> ArenyzeSettingsStatus in
        try requireManagementAccess(req)
        guard let matchLookup else { throw Abort(.serviceUnavailable) }
        let input = try req.content.decode(ArenyzeKeyUpdate.self)
        do { return try await matchLookup.updateKey(input.apiKey) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
        catch ArenyzeMatches.LookupError.busy { throw providerFailure(ArenyzeMatches.LookupError.busy) }
    }
    arenyze.delete { req async throws -> ArenyzeSettingsStatus in
        try requireManagementAccess(req)
        guard let matchLookup else { throw Abort(.serviceUnavailable) }
        do { return try await matchLookup.updateKey(nil) }
        catch ArenyzeMatches.LookupError.busy { throw providerFailure(ArenyzeMatches.LookupError.busy) }
    }
    let finalsAPI = api.grouped("settings", "finals-id")
    finalsAPI.get { req async throws -> ArenyzeSettingsStatus in
        guard let finalsLookup else { return ArenyzeSettingsStatus(keySource: .none, canSaveKey: false) }
        let saved = try await finalsLookup.settings()
        return ArenyzeSettingsStatus(keySource: saved.keySource, canSaveKey: canManage(req) && saved.canSaveKey,
                                     lookupAvailable: canManage(req) && saved.lookupAvailable)
    }
    finalsAPI.put { req async throws -> ArenyzeSettingsStatus in
        try requireManagementAccess(req)
        guard let finalsLookup else { throw Abort(.serviceUnavailable) }
        let input = try req.content.decode(ArenyzeKeyUpdate.self)
        do { return try await finalsLookup.updateKey(input.apiKey) }
        catch { throw providerFailure(error, service: .finalsID) }
    }
    finalsAPI.delete { req async throws -> ArenyzeSettingsStatus in
        try requireManagementAccess(req)
        guard let finalsLookup else { throw Abort(.serviceUnavailable) }
        do { return try await finalsLookup.updateKey(nil) }
        catch { throw providerFailure(error, service: .finalsID) }
    }
    let finalsTeam = finalsAPI.grouped("team-key")
    finalsTeam.get { req async throws -> ArenyzeSettingsStatus in
        try requireManagementAccess(req)
        guard let finalsLookup else { return ArenyzeSettingsStatus(keySource: .none, canSaveKey: false) }
        return try await finalsLookup.settings(scope: .team)
    }
    finalsTeam.put { req async throws -> ArenyzeSettingsStatus in
        try requireManagementAccess(req)
        guard let finalsLookup else { throw Abort(.serviceUnavailable) }
        let input = try req.content.decode(ArenyzeKeyUpdate.self)
        do { return try await finalsLookup.updateKey(input.apiKey, scope: .team) }
        catch { throw providerFailure(error, service: .finalsID) }
    }
    finalsTeam.delete { req async throws -> ArenyzeSettingsStatus in
        try requireManagementAccess(req)
        guard let finalsLookup else { throw Abort(.serviceUnavailable) }
        do { return try await finalsLookup.updateKey(nil, scope: .team) }
        catch { throw providerFailure(error, service: .finalsID) }
    }
    @Sendable func finalsKeyPlayers() async throws -> [String] {
        let roster = try await discord?.finalsRoster().lookupIDs ?? []
        let recordingPlayers = try await store.recordings().map(\.player)
        return WatchRoster.lookupIDs(roster + recordingPlayers)
    }
    let finalsPlayers = finalsAPI.grouped("player-keys")
    finalsPlayers.get { req async throws -> Response in
        try requireManagementAccess(req)
        guard let finalsLookup else { throw Abort(.serviceUnavailable) }
        return try await privateJSON(finalsLookup.playerKeySettings(roster: finalsKeyPlayers()))
    }
    finalsPlayers.put { req async throws -> Response in
        try requireManagementAccess(req)
        guard let finalsLookup else { throw Abort(.serviceUnavailable) }
        let input = try req.content.decode(FinalsPlayerKeyUpdate.self)
        do {
            return try await privateJSON(finalsLookup.updatePlayerKey(input.apiKey, for: input.embarkID, roster: finalsKeyPlayers()))
        } catch { throw providerFailure(error, service: .finalsID) }
    }
    finalsPlayers.delete { req async throws -> Response in
        try requireManagementAccess(req)
        guard let finalsLookup else { throw Abort(.serviceUnavailable) }
        let input = try req.content.decode(FinalsPlayerKeyRemoval.self)
        do {
            return try await privateJSON(finalsLookup.updatePlayerKey(nil, for: input.embarkID, roster: finalsKeyPlayers()))
        } catch { throw providerFailure(error, service: .finalsID) }
    }
    finalsAPI.post("check") { req async throws -> FinalsAccountStatus in
        try requireManagementAccess(req)
        guard let finalsLookup else { throw Abort(.serviceUnavailable) }
        do { return try await FinalsAccountStatus(embarkID: finalsLookup.accountUsername()) }
        catch { throw providerFailure(error, service: .finalsID) }
    }
    finalsAPI.get("automatic-context") { req async throws -> FinalsContextSettings in
        try requireManagementAccess(req)
        return try await store.finalsContextSettings()
    }
    finalsAPI.put("automatic-context") { req async throws -> FinalsContextSettings in
        try requireManagementAccess(req)
        let input = try req.content.decode(FinalsContextSettings.self)
        try await store.saveFinalsContextSettings(input)
        return input
    }
    @Sendable func playScopeDashboard() async throws -> URL {
        guard let dashboard = try await store.playScopeSettings().dashboardURL else {
            throw Abort(.conflict, reason: "Save a PlayScope dashboard address in Settings → Integrations.")
        }
        return dashboard
    }
    let playScopeSettings = api.grouped("settings", "playscope")
    playScopeSettings.get { req async throws -> PlayScopeSettings in
        try requireManagementAccess(req)
        return try await store.playScopeSettings()
    }
    playScopeSettings.put { req async throws -> PlayScopeSettings in
        try requireManagementAccess(req)
        let settings = try req.content.decode(PlayScopeSettings.self)
        do { return try await store.updatePlayScopeSettings(settings) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    playScopeSettings.post("check") { req async throws -> PlayScopeConnection in
        try requireManagementAccess(req)
        let dashboard = try await playScopeDashboard()
        do { return try await playScopeLookup.check(dashboard: dashboard) }
        catch { throw playScopeFailure(error) }
    }
    let instanceSettings = api.grouped("settings", "instances")
    instanceSettings.get { req async throws -> InstanceStatus in
        try requireManagementAccess(req)
        return try await instances.status()
    }
    instanceSettings.put { req async throws -> InstanceStatus in
        try requireManagementAccess(req)
        let input = try req.content.decode(InstanceRoleUpdate.self)
        do {
            let status = try await instances.setRole(input.role)
            await broadcastChanges(on: req.application)
            return status
        } catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
    }
    instanceSettings.post("key") { req async throws -> Response in
        try requireManagementAccess(req)
        let key: String
        do { key = try await instances.rotateShareKey() }
        catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
        let response = Response(headers: ["Cache-Control": "private, no-store"])
        try response.content.encode(InstanceShareKey(key: key))
        return response
    }
    instanceSettings.post("children") { req async throws -> InstanceStatus in
        try requireManagementAccess(req)
        let input = try req.content.decode(InstanceChildInput.self)
        do { return try await instances.saveChild(name: input.name, address: input.address, key: input.key) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    instanceSettings.delete("children", ":id") { req async throws -> InstanceStatus in
        try requireManagementAccess(req)
        return try await instances.removeChild(id(req))
    }
    instanceSettings.post("children", ":id", "check") { req async throws -> HTTPStatus in
        try requireManagementAccess(req)
        do {
            try await instances.checkChild(id(req))
            return .noContent
        } catch PlatformError.missing(let reason) { throw Abort(.notFound, reason: reason) }
        catch let error as InstanceHub.ConnectionIssue { throw Abort(.badGateway, reason: error.localizedDescription) }
    }
    api.get("logs") { req async throws -> Response in
        try requireManagementAccess(req)
        let area = req.query[DiagnosticEntry.Area.self, at: "area"]
        let reference = req.query[String.self, at: "reference"]
        let entries = try await store.diagnostics(area: area, reference: reference)
        let response = Response(headers: ["Cache-Control": "private, no-store"])
        try response.content.encode(entries)
        return response
    }
    let share = api.grouped("instance-share")
    share.get("session") { req async throws -> SharedHighlightSession in
        guard req.storage[AuthorizedInstanceShare.self] == true else { throw Abort(.unauthorized) }
        guard let start = req.query[Double.self, at: "start"], let end = req.query[Double.self, at: "end"],
              start.isFinite, end.isFinite, end > start, abs(start) < 253_402_300_800, abs(end) < 253_402_300_800,
              let basis = req.query[MontageDateBasis.self, at: "dateBasis"] else {
            throw Abort(.badRequest, reason: "Supply a valid session window and date basis.")
        }
        return try await instances.shareSession(window: DateInterval(start: Date(timeIntervalSince1970: start),
            end: Date(timeIntervalSince1970: end)), dateBasis: basis, includeAngles: req.query[Bool.self, at: "angles"] == true)
    }
    @Sendable func sharedHighlightVideo(_ req: Request, reelID: UUID, recordingID: UUID? = nil) async throws -> Response {
        guard let job = try await store.job(reelID), job.type == .highlightReel, job.state == .completed,
              recordingID == nil || job.recordingID == recordingID,
              job.reelRemovedAt == nil, let export = try await store.publishedClip(reelID),
              let artifact = try await store.reel(reelID)?.artifact, artifact.fileSize == export.artifact.fileSize else {
            throw Abort(.notFound, reason: "The finished highlight is unavailable.")
        }
        return try await streamExport(req, outputs: outputs, id: reelID, size: artifact.fileSize, downloadName: "highlight")
    }
    share.get("reels", ":id") { req async throws -> Response in
        guard req.storage[AuthorizedInstanceShare.self] == true else { throw Abort(.unauthorized) }
        return try await sharedHighlightVideo(req, reelID: id(req))
    }
    @Sendable func supportPaths() async throws -> [String] {
        try await ingestor.folders().map(\.path) + [c.storagePath, NSHomeDirectory()]
    }
    @Sendable func gameWindow(_ req: Request) throws -> DateInterval {
        let end = req.query[Double.self, at: "before"] ?? Date.now.timeIntervalSince1970
        guard end.isFinite, end > 0, end < 253_402_300_800 else { throw Abort(.badRequest, reason: "Choose a valid match history date.") }
        return DateInterval(start: Date(timeIntervalSince1970: end - 14 * 86_400), duration: 14 * 86_400)
    }
    api.get("games") { req async throws -> Response in
        let roster = (try? await discord?.finalsRoster())?.lookupIDs ?? []
        return try await privateJSON(instances.gameLibrary(in: gameWindow(req), roster: roster, includeChildren: canManage(req)))
    }
    @Sendable func localTroubleshooting(shared: Bool = false) async throws -> InstanceTroubleshooting {
        // Voice scans stay on this Mac, and a parent on an older version cannot read them.
        let jobs = try await store.jobs().filter { !shared || $0.type != .voiceScan }
        let workerJobID = await worker.activeJobID()
        let pending = jobs.filter { $0.state == .queued }
        let running = jobs.filter { $0.state == .running }
        let failed = jobs.filter { $0.state == .failed }
        let paths = try await supportPaths()
        let logs = try await store.diagnostics(area: nil, reference: nil)
        return try await InstanceTroubleshooting(role: instances.status().role, workerJobID: workerJobID,
            queuedJobs: pending.count, recentJobs: (running + pending.prefix(8) + failed.prefix(8)).map {
                TroubleshootingJob($0, hiding: paths)
            }, folders: ingestor.status().prefix(32).map(TroubleshootingFolder.init),
            logs: logs.prefix(20).map { $0.forSupport(hiding: paths) })
    }
    api.get("troubleshooting") { req async throws -> Response in
        try requireManagementAccess(req)
        async let local = localTroubleshooting()
        async let children = instances.childTroubleshooting()
        return try await privateJSON(TroubleshootingReport(local: local, children: children))
    }
    @Sendable func recheck(_ recordings: [Recording]) async throws -> RecordingRecheckResult {
        var result = RecordingRecheckResult()
        let folders = try await ingestor.folders()
        for recording in recordings {
            try Task.checkCancellation()
            guard recording.game == "the-finals", recording.highlightProcessingSkipped != true else {
                result.skipped += 1
                continue
            }
            guard recording.state == .ready, recording.metadata != nil,
                  (try? MediaPaths.authorized(recording, folders: folders)) != nil else {
                result.unavailable += 1
                continue
            }
            do {
                if try await store.enqueueRecordingRecheck(recording.id) { result.queued += 1 }
                else { result.alreadyQueued += 1 }
            } catch PlatformError.invalid {
                result.unavailable += 1
            }
        }
        return result
    }
    @Sendable func recheckDay(_ req: Request) async throws -> RecordingRecheckResult {
        let day = try req.content.decode(RecordingRecheckDay.self)
        do { return try await recheck(store.recordingsForRecheck(on: day)) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    @Sendable func beforeRecording(_ req: Request) throws -> UUID? {
        guard let text = req.query[String.self, at: "before"] else { return nil }
        guard let cursor = UUID(uuidString: text) else { throw Abort(.badRequest, reason: "Invalid recording cursor.") }
        return cursor
    }
    @Sendable func childRecordingID(_ req: Request, named parameter: String = "recordingID") throws -> UUID {
        guard let value = req.parameters.get(parameter), let id = UUID(uuidString: value) else { throw Abort(.badRequest) }
        return id
    }
    @Sendable func sharedJobAction(_ req: Request) throws -> SharedJobAction {
        guard let raw = req.parameters.get("action"), let action = SharedJobAction(rawValue: raw) else { throw Abort(.notFound) }
        return action
    }
    @Sendable func childError(_ error: any Error) -> Abort {
        switch error {
        case PlatformError.missing(let reason): Abort(.notFound, reason: reason)
        case PlatformError.invalid(let reason): Abort(.badRequest, reason: reason)
        default: Abort(.badGateway, reason: (error as? InstanceHub.ConnectionIssue)?.localizedDescription ?? "The child library request failed.")
        }
    }
    api.post("library", "recheck-day") { req async throws -> RecordingRecheckResult in
        try requireManagementAccess(req)
        return try await recheckDay(req)
    }
    let childLibrary = api.grouped("instances")
    childLibrary.get("recordings") { req async throws -> [ChildRecordingPage] in
        try requireManagementAccess(req)
        return try await instances.childLibraries()
    }
    childLibrary.get(":id", "recordings") { req async throws -> ChildRecordingPage in
        try requireManagementAccess(req)
        let child = try id(req)
        let before = try beforeRecording(req)
        do { return try await instances.childLibrary(child, before: before) }
        catch { throw childError(error) }
    }
    let childRecording = childLibrary.grouped(":id", "recordings", ":recordingID")
    childRecording.get { req async throws -> Response in
        try requireManagementAccess(req)
        let child = try id(req)
        let recordingID = try childRecordingID(req)
        do { return try await privateJSON(instances.childRecordingDetail(child, recordingID: recordingID)) }
        catch { throw childError(error) }
    }
    childRecording.post("jobs", ":jobID", ":action") { req async throws -> HTTPStatus in
        try requireManagementAccess(req)
        let child = try id(req)
        let recordingID = try childRecordingID(req)
        let jobID = try childRecordingID(req, named: "jobID")
        let action = try sharedJobAction(req)
        do {
            try await instances.manageChildJob(child, recordingID: recordingID, jobID: jobID, action: action)
            return .accepted
        } catch { throw childError(error) }
    }
    @Sendable func pairedVideo(_ req: Request, highlightID: UUID? = nil) async throws -> Response {
        try requireManagementAccess(req)
        let fingerprint = req.query[String.self, at: "fingerprint"]
        if let fingerprint, !(1...128).contains(fingerprint.utf8.count) { throw Abort(.badRequest) }
        let upstream = try await instances.childPlaybackRequest(id(req), recordingID: childRecordingID(req), highlightID: highlightID,
                                                                fingerprint: fingerprint)
        return try await streamChildVideo(req, upstream: upstream)
    }
    childRecording.get("video") { req in try await pairedVideo(req) }
    childRecording.get("highlights", ":highlightID") { req in
        try await pairedVideo(req, highlightID: childRecordingID(req, named: "highlightID"))
    }
    childLibrary.post(":id", "scan") { req async throws -> HTTPStatus in
        try requireManagementAccess(req)
        let child = try id(req)
        do { try await instances.scanChildFolders(child); return .accepted }
        catch { throw childError(error) }
    }
    childLibrary.post(":id", "recordings", ":recordingID", "recheck") { req async throws -> RecordingRecheckResult in
        try requireManagementAccess(req)
        let child = try id(req)
        let recordingID = try childRecordingID(req)
        do { return try await instances.recheckChildRecording(child, recordingID: recordingID) }
        catch { throw childError(error) }
    }
    childLibrary.get(":id", "recordings", ":recordingID", "thumbnail") { req async throws -> Response in
        try requireManagementAccess(req)
        let child = try id(req)
        let recordingID = try childRecordingID(req)
        do {
            let thumbnail = try await instances.childRecordingThumbnail(child, recordingID: recordingID)
            return Response(headers: ["Content-Type": "image/jpeg", "Cache-Control": "private, no-store"], body: .init(data: thumbnail))
        } catch { throw childError(error) }
    }
    childLibrary.post(":id", "recheck-day") { req async throws -> RecordingRecheckResult in
        try requireManagementAccess(req)
        let child = try id(req)
        let day = try req.content.decode(RecordingRecheckDay.self)
        do { return try await instances.recheckChildDay(child, day: day) }
        catch { throw childError(error) }
    }
    let sharedLibrary = share.grouped("library")
    sharedLibrary.post("task") { req async throws -> Response in
        guard req.storage[AuthorizedInstanceShare.self] == true else { throw Abort(.unauthorized) }
        let command = try req.content.decode(InstanceTaskCommand.self)
        do { return try await privateJSON(localTask(command, child: true)) }
        catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
    }
    sharedLibrary.get("people") { req async throws -> Response in
        guard req.storage[AuthorizedInstanceShare.self] == true else { throw Abort(.unauthorized) }
        return try await privateJSON(instances.peopleRequest())
    }
    sharedLibrary.on(.POST, "people", body: .collect(maxSize: "512kb")) { req async throws -> HTTPStatus in
        guard req.storage[AuthorizedInstanceShare.self] == true else { throw Abort(.unauthorized) }
        let people = try req.content.decode(VoicePeople.self)
        do { try await instances.acceptPeople(people) }
        catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
        return .noContent
    }
    sharedLibrary.get("games") { req async throws -> Response in
        guard req.storage[AuthorizedInstanceShare.self] == true else { throw Abort(.unauthorized) }
        let roster = (try? await discord?.finalsRoster())?.lookupIDs ?? []
        return try await privateJSON(instances.sharedGames(in: gameWindow(req), roster: roster))
    }
    sharedLibrary.get("troubleshooting") { req async throws -> Response in
        guard req.storage[AuthorizedInstanceShare.self] == true else { throw Abort(.unauthorized) }
        return try await privateJSON(localTroubleshooting(shared: true))
    }
    sharedLibrary.get("recordings") { req async throws -> SharedRecordingPage in
        guard req.storage[AuthorizedInstanceShare.self] == true else { throw Abort(.unauthorized) }
        return try await store.sharedRecordings(before: beforeRecording(req))
    }
    sharedLibrary.get("recordings", ":id", "thumbnail") { req async throws -> Response in
        guard req.storage[AuthorizedInstanceShare.self] == true else { throw Abort(.unauthorized) }
        return try await recordingThumbnail(req)
    }
    sharedLibrary.get("recordings", ":id") { req async throws -> Response in
        guard req.storage[AuthorizedInstanceShare.self] == true else { throw Abort(.unauthorized) }
        guard let detail = try await store.sharedRecordingDetail(id(req), hiding: supportPaths()) else { throw Abort(.notFound) }
        return try privateJSON(detail)
    }
    sharedLibrary.get("recordings", ":id", "video") { req async throws -> Response in
        guard req.storage[AuthorizedInstanceShare.self] == true else { throw Abort(.unauthorized) }
        return try await recordingVideo(req, shared: true)
    }
    sharedLibrary.get("recordings", ":id", "highlights", ":highlightID") { req async throws -> Response in
        guard req.storage[AuthorizedInstanceShare.self] == true else { throw Abort(.unauthorized) }
        return try await sharedHighlightVideo(req, reelID: childRecordingID(req, named: "highlightID"), recordingID: id(req))
    }
    sharedLibrary.post("recordings", ":id", "jobs", ":jobID", ":action") { req async throws -> HTTPStatus in
        guard req.storage[AuthorizedInstanceShare.self] == true else { throw Abort(.unauthorized) }
        let recordingID = try id(req)
        let jobID = try childRecordingID(req, named: "jobID")
        let action = try sharedJobAction(req)
        guard let job = try await store.job(jobID), job.recordingID == recordingID, job.reelRemovedAt == nil,
              job.type == .highlightReel || job.type == .mediaImport else { throw Abort(.notFound) }
        do {
            switch action {
            case .cancel: try await worker.cancel(jobID)
            case .retry: try await store.retry(jobID)
            }
            return .accepted
        } catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
    }
    sharedLibrary.post("scan") { req async throws -> HTTPStatus in
        guard req.storage[AuthorizedInstanceShare.self] == true else { throw Abort(.unauthorized) }
        Task(priority: .utility) { await ingestor.scan() }
        return .accepted
    }
    sharedLibrary.post("recordings", ":id", "recheck") { req async throws -> RecordingRecheckResult in
        guard req.storage[AuthorizedInstanceShare.self] == true else { throw Abort(.unauthorized) }
        guard let recording = try await store.recording(id(req)) else { throw Abort(.notFound) }
        return try await recheck([recording])
    }
    sharedLibrary.post("recheck-day") { req async throws -> RecordingRecheckResult in
        guard req.storage[AuthorizedInstanceShare.self] == true else { throw Abort(.unauthorized) }
        return try await recheckDay(req)
    }
    @Sendable func configuredLookup(_ req: Request) async throws -> ArenyzeMatches? {
        guard canManage(req) else { return nil }
        for provider in [finalsLookup, matchLookup].compactMap({ $0 }) {
            if try await provider.settings().lookupAvailable { return provider }
        }
        return nil
    }
    @Sendable func id(_ req: Request) throws -> UUID { guard let text = req.parameters.get("id"), let id = UUID(uuidString: text) else { throw Abort(.badRequest, reason: "Invalid UUID") }; return id }
    @Sendable func matchRecording(_ req: Request) async throws -> Recording {
        guard let recording = try await store.recording(id(req)) else { throw Abort(.notFound) }
        guard recording.state == .ready, recording.game == "the-finals" else {
            throw Abort(.conflict, reason: "Match review requires a ready THE FINALS recording.")
        }
        return recording
    }
    @Sendable func matchReview(_ req: Request, recording: Recording) async throws -> MatchReview {
        let provider = try? await configuredLookup(req)
        let manager = canManage(req)
        return try await MatchReview(clock: RecordingMatchClock(recording: recording),
            linkedMatch: store.recordingMatch(recording.id), lookupAvailable: provider != nil,
            lookupSource: provider.map { $0.service == .finalsID ? .finalsID : .arenyze },
            playScopeAvailable: manager ? store.playScopeSettings().dashboardURL != nil : nil,
            playScopeRound: manager ? store.recordingPlayScopeRound(recording.id) : nil)
    }
    let match = api.grouped("recordings", ":id", "match")
    match.get { req async throws -> MatchReview in
        try await matchReview(req, recording: matchRecording(req))
    }
    match.put { req async throws -> MatchSnapshot in
        let recording = try await matchRecording(req)
        let input = try req.content.decode(MatchSnapshot.self)
        do { return try await store.linkMatch(input, to: recording.id) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    match.delete { req async throws -> MatchReview in
        let recording = try await matchRecording(req)
        try await store.unlinkMatch(from: recording.id)
        return try await matchReview(req, recording: recording)
    }
    match.post("lookup") { req async throws -> [MatchCandidate] in
        try requireManagementAccess(req)
        let recording = try await matchRecording(req)
        guard let provider = try await configuredLookup(req) else { throw providerFailure(ArenyzeMatches.LookupError.missingKey) }
        let input = try req.content.decode(MatchLookupRequest.self)
        do {
            let embarkID: String
            if let name = input.embarkID { embarkID = name }
            else if provider.service == .finalsID, let account = try await provider.accountUsername() { embarkID = account }
            else { throw PlatformError.invalid("Choose a player or enter a full Embark ID.") }
            let clock = RecordingMatchClock(recording: recording)
            let matches = try await provider.recent(for: embarkID, covering: clock)
            let ranked = MatchCandidate.ranked(matches, using: clock)
            return provider.service == .finalsID ? Array(ranked.prefix(20)) : ranked
        } catch { throw providerFailure(error, service: provider.service) }
    }
    match.post("timeline") { req async throws -> [RecordingMatchSpan] in
        try requireManagementAccess(req)
        let recording = try await matchRecording(req)
        let input = try req.content.decode(MatchLookupRequest.self)
        let cues = try await store.recordingMatchCues(recording)
        do { return try await instances.matchTimeline(recording: recording, cues: cues, player: input.embarkID) }
        catch { throw providerFailure(error, service: .finalsID) }
    }
    @Sendable func playScopeCandidates(dashboard: URL, recording: Recording) async throws -> [PlayScopeCandidate] {
        do { return try await playScopeLookup.candidates(dashboard: dashboard, recording: RecordingMatchClock(recording: recording)) }
        catch { throw playScopeFailure(error) }
    }
    let playScope = match.grouped("playscope")
    playScope.post("lookup") { req async throws -> [PlayScopeCandidate] in
        try requireManagementAccess(req)
        let recording = try await matchRecording(req)
        return try await playScopeCandidates(dashboard: playScopeDashboard(), recording: recording)
    }
    playScope.put { req async throws -> PlayScopeRound in
        try requireManagementAccess(req)
        let recording = try await matchRecording(req)
        let dashboard = try await playScopeDashboard()
        let input = try req.content.decode(PlayScopeRoundRequest.self)
        guard let candidate = try await playScopeCandidates(dashboard: dashboard, recording: recording).first(where: { $0.round.id == input.id }) else {
            throw Abort(.notFound, reason: "This PlayScope round is no longer a match for the recording. Refresh the lookup.")
        }
        do { return try await store.linkPlayScopeRound(candidate.round, to: recording.id, dashboard: dashboard) }
        catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
    }
    playScope.delete { req async throws -> HTTPStatus in
        try requireManagementAccess(req)
        let recording = try await matchRecording(req)
        try await store.unlinkPlayScopeRound(from: recording.id)
        return .noContent
    }
    playScope.post("finals-id") { req async throws -> MatchSnapshot in
        try requireManagementAccess(req)
        let recording = try await matchRecording(req)
        let input = try req.content.decode(PlayScopeRoundRequest.self)
        guard let round = try await store.recordingPlayScopeRound(recording.id), round.id == input.id,
              let embarkID = round.embarkID, let matchID = round.finalsMatchID else {
            throw Abort(.conflict, reason: "Link a PlayScope round with a finals.id match first.")
        }
        if let existing = try await store.recordingMatch(recording.id), !round.identifies(existing) {
            throw Abort(.conflict, reason: "Unlink the existing match before linking finals.id stats for this round.")
        }
        guard let finalsLookup else { throw providerFailure(ArenyzeMatches.LookupError.missingKey, service: .finalsID) }
        let snapshot: MatchSnapshot?
        do { snapshot = try await finalsLookup.finalsMatch(for: embarkID, id: matchID) }
        catch { throw providerFailure(error, service: .finalsID) }
        guard let snapshot else {
            throw Abort(.notFound, reason: "finals.id didn’t return a visible match for this round. Check the player’s privacy and API key access.")
        }
        if let start = snapshot.startedAt, let end = snapshot.endedAt,
           min(end, round.endedAt) <= max(start, round.startedAt) {
            throw Abort(.conflict, reason: "The date returned by finals.id does not overlap the linked PlayScope round.")
        }
        do { return try await store.linkFinalsMatch(snapshot, via: round, to: recording.id) }
        catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
    }
    api.post("recordings", ":id", "ranked-players", "lookup") { req async throws -> RankedPlayerLookup in
        try requireManagementAccess(req)
        _ = try await matchRecording(req)
        guard let provider = try await configuredLookup(req) else { throw providerFailure(ArenyzeMatches.LookupError.missingKey) }
        let input = try req.content.decode(MatchLookupRequest.self)
        do { return try await provider.ranked(for: input.embarkID ?? "") }
        catch { throw providerFailure(error, service: provider.service) }
    }
    let calibration = api.grouped("calibration")
    calibration.get("profiles") { _ async throws -> HUDProfiles in
        try await HUDProfiles(reference: HUDInspector.referenceProfile, drafts: store.hudProfiles())
    }
    calibration.post("profiles") { req async throws -> HUDProfile in
        let profile = try req.content.decode(HUDProfile.self)
        do { try await store.saveHUDProfile(profile) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
        return profile
    }
    calibration.post("profiles", "validate") { req throws -> HUDProfile in
        let profile = try req.content.decode(HUDProfile.self)
        do { try profile.validateDraft() }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
        return profile
    }
    calibration.post("recordings", ":id", "inspect") { req async throws -> HUDInspection in
        guard let recording = try await store.recording(id(req)) else { throw Abort(.notFound) }
        guard recording.state == .ready, let metadata = recording.metadata else {
            throw Abort(.conflict, reason: "Wait for this recording to finish importing.")
        }
        let input = try req.content.decode(HUDInspectionRequest.self)
        guard input.time.isFinite, input.time >= 0, input.time < metadata.duration else {
            throw Abort(.badRequest, reason: "Choose a time within the recording.")
        }
        do {
            try HUDProfile(languages: input.languages ?? ["en-US"], regions: input.region.map { [$0] } ?? []).validateDraft()
        } catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
        let url: URL
        do { url = try await MediaPaths.authorized(recording, folders: ingestor.folders()) }
        catch { throw Abort(.conflict, reason: error.localizedDescription) }
        do { return try await inspector.inspect(input, at: url) }
        catch HUDInspector.InspectionError.busy {
            throw Abort(.tooManyRequests, reason: "Another frame is loading. Try again in a moment.")
        } catch PlatformError.invalid(let reason) {
            throw Abort(.badRequest, reason: reason)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            req.logger.warning("Calibration frame failed: \(error.localizedDescription)")
            throw Abort(.unprocessableEntity, reason: "This frame could not be decoded or read. Try a nearby time or another recording.")
        }
    }
    api.get("recordings", ":id") { req async throws -> Recording in guard let r = try await store.recording(id(req)) else { throw Abort(.notFound) }; return r }
    api.get("recordings", ":id", "events") { req async throws -> RecordingTimeline in
        guard let timeline = try await store.recordingTimeline(id(req)) else { throw Abort(.notFound) }
        return timeline
    }
    api.put("recordings", ":id", "title") { req async throws -> Recording in
        let input = try req.content.decode(RecordingTitleRequest.self)
        do { return try await store.setRecordingTitle(id(req), title: input.title) }
        catch PlatformError.missing(let reason) { throw Abort(.notFound, reason: reason) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    api.put("recordings", ":id", "ranked-players") { req async throws -> Recording in
        let input = try req.content.decode(RankedPlayerSnapshot.self)
        do { return try await store.updateRankedPlayer(id(req), snapshot: input) }
        catch PlatformError.missing(let reason) { throw Abort(.notFound, reason: reason) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    api.delete("recordings", ":id", "ranked-players") { req async throws -> Recording in
        guard let name = req.query[String.self, at: "name"] else { throw Abort(.badRequest) }
        do { return try await store.updateRankedPlayer(id(req), snapshot: nil, removingName: name) }
        catch PlatformError.missing(let reason) { throw Abort(.notFound, reason: reason) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    api.post("recordings", ":id", "favorite") { req async throws -> Recording in
        guard let value = req.query[Bool.self, at: "value"] else { throw Abort(.badRequest) }; return try await store.setFavorite(id(req), value: value)
    }
    @Sendable func recordingVideo(_ req: Request, shared: Bool = false) async throws -> Response {
        guard let recording = try await store.recording(id(req)) else { throw Abort(.notFound) }
        if shared {
            guard recording.state == .ready else { throw Abort(.notFound) }
            if let expected = req.query[String.self, at: "fingerprint"], expected != recording.fingerprint {
                throw Abort(.conflict, reason: "The paired recording changed after the reel was planned.")
            }
        }
        let path: String
        do {
            path = try await MediaPaths.authorized(recording, folders: ingestor.folders()).path
        } catch { throw Abort(.conflict, reason: error.localizedDescription) }
        if let response = try prepareRange(req, size: recording.fileSize, modified: recording.sourceModified) { return response }
        // Stream bounded chunks without buffering the entire original.
        let response = try await req.fileio.asyncStreamFile(at: path)
        response.headers.replaceOrAdd(name: .cacheControl, value: "private, no-store")
        return response
    }
    api.get("recordings", ":id", "stream") { req async throws -> Response in
        try await recordingVideo(req)
    }
    @Sendable func recordingThumbnail(_ req: Request) async throws -> Response {
        guard let r = try await store.recording(id(req)), r.thumbnail else { throw Abort(.notFound) }
        return try await req.fileio.asyncStreamFile(at: URL(fileURLWithPath: c.storagePath).appendingPathComponent("thumbnails/\(r.id.uuidString).jpg").path)
    }
    api.get("recordings", ":id", "thumbnail") { req async throws -> Response in
        try await recordingThumbnail(req)
    }
    api.post("recordings", ":id", "reels") { req async throws -> PersistentJob in
        let recordingID = try id(req)
        guard let recording = try await store.recording(recordingID) else { throw Abort(.notFound) }
        do { _ = try await MediaPaths.authorized(recording, folders: ingestor.folders()) }
        catch { throw Abort(.conflict, reason: error.localizedDescription) }
        let input = req.body.data?.readableBytes ?? 0 > 0 ? try req.content.decode(ReelRequest.self) : nil
        do {
            return try await store.enqueueReel(recordingID: recordingID, range: input?.range,
                                               analysisSourceID: input?.analysisSourceID, rescan: input?.rescan == true)
        }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    api.get("clip-reviews") { req async throws -> Response in
        try requireManagementAccess(req)
        return try await privateJSON(store.clipReviewQueue())
    }
    api.put("clip-reviews", ":id", ":index") { req async throws -> Response in
        try requireManagementAccess(req)
        guard let index = req.parameters.get("index", as: Int.self) else { throw Abort(.badRequest) }
        let input = try req.content.decode(ClipReviewRequest.self)
        do {
            return try await privateJSON(store.saveClipReview(jobID: id(req), index: index,
                rating: input.rating, comment: input.comment ?? ""))
        } catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
        catch PlatformError.missing(let reason) { throw Abort(.notFound, reason: reason) }
    }
    api.get("reels", ":id") { req async throws -> ReelReport in
        guard let reel = try await store.visibleReel(id(req)) else { throw Abort(.notFound) }
        return reel
    }
    api.put("recordings", ":id", "highlight-processing") { req async throws -> Recording in
        let input = try req.content.decode(HighlightProcessingUpdate.self)
        do { return try await store.setHighlightProcessing(id(req), skipped: input.skipped) }
        catch PlatformError.missing(let reason) { throw Abort(.notFound, reason: reason) }
        catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
    }
    api.delete("reels", ":id") { req async throws -> HTTPStatus in
        let reelID = try id(req)
        let rawAction = req.query[String.self, at: "after"]
        guard let action = HighlightRemovalAction(rawValue: rawAction ?? "delete") else {
            throw Abort(.badRequest, reason: "Choose delete, skip, or reprocess.")
        }
        if action == .reprocess {
            guard let reel = try await store.reel(reelID), let recording = try await store.recording(reel.recordingID) else {
                throw Abort(.notFound)
            }
            do { _ = try await MediaPaths.authorized(recording, folders: ingestor.folders()) }
            catch { throw Abort(.conflict, reason: error.localizedDescription) }
        }
        do { try await store.removeReel(reelID, action: action); return .noContent }
        catch PlatformError.missing(let reason) { throw Abort(.notFound, reason: reason) }
        catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
    }
    api.get("reels", ":id", "poster") { req async throws -> Response in
        let reelID = try id(req)
        guard try await store.visibleReel(reelID)?.posterTime != nil else { throw Abort(.notFound) }
        let root = URL(fileURLWithPath: c.storagePath).appendingPathComponent("reel-posters")
        let poster = root.appendingPathComponent(reelID.uuidString + ".jpg")
        guard MediaPaths.contained(poster.path, root: root.path),
              let (size, _) = try? MediaPaths.signature(poster), size > 0 else { throw Abort(.notFound) }
        return try await req.fileio.asyncStreamFile(at: poster.path)
    }
    api.get("reels", ":id", "video") { req async throws -> Response in
        let reelID = try id(req)
        guard let report = try await store.visibleReel(reelID), let artifact = report.artifact else { throw Abort(.notFound) }
        let recording = try await store.recording(report.recordingID)
        return try await streamExport(req, outputs: outputs, id: reelID,
                                      size: artifact.fileSize, downloadName: highlightName(recording: recording, report: report))
    }
    api.post("montages") { req async throws -> PersistentJob in
        let input = try req.content.decode(DailyMontageRequest.self)
        let roster = canManage(req) ? (try? await discord?.finalsRoster())?.lookupIDs ?? [] : []
        do { return try await DailyMontagePipeline.enqueue(input, in: store, instances: canManage(req) ? instances : nil, roster: roster) }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
        catch let error as InstanceHub.ConnectionIssue { throw Abort(.conflict, reason: error.localizedDescription) }
    }
    api.post("montages", ":id", "rebuild") { req async throws -> PersistentJob in
        let reelID = try id(req)
        guard let request = try await store.job(reelID)?.montageRequest else { throw Abort(.notFound) }
        let previous = try await store.montagePlan(reelID)
        if let plan = previous, plan.hasManualComments {
            try requireManagementAccess(req)
            let style = try await store.clipExportSettings().resolvedFrameStyle
            return try await store.enqueueMontage(plan.refreshingContext(frameStyle: style), rebuilding: true)
        }
        let roster = canManage(req) ? (try? await discord?.finalsRoster())?.lookupIDs ?? [] : []
        do {
            return try await DailyMontagePipeline.enqueue(request.refreshingEdit(), in: store,
                instances: canManage(req) ? instances : nil, roster: roster, rebuilding: true,
                priorPlan: canManage(req) ? previous : nil)
        } catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
        catch let error as InstanceHub.ConnectionIssue { throw Abort(.conflict, reason: error.localizedDescription) }
    }
    api.post("montages", ":id", "comments") { req async throws -> PersistentJob in
        try requireManagementAccess(req)
        guard let report = try await store.montage(id(req)) else { throw Abort(.notFound) }
        let input = try req.content.decode(MontageCommentEdit.self)
        let draft = input.comment
        let comment: MontageComment
        if let replyID = input.discordReplyID {
            guard let discord else { throw Abort(.notFound, reason: "SwiftBot replies are unavailable.") }
            do { comment = try await discord.approvedDiscordComment(replyID, for: report.jobID, draft: draft) }
            catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
        } else {
            comment = .init(time: draft.time, author: draft.author, text: draft.text, reactions: draft.reactions)
        }
        do {
            let revised = try report.plan.refreshingContext().addingComment(.init(clipIndex: input.clipIndex, comment: comment))
            return try await store.enqueueMontage(revised, rebuilding: true)
        }
        catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
    }
    api.delete("montages", ":id") { req async throws -> HTTPStatus in
        try requireManagementAccess(req)
        do {
            try await outputs.removeManagedMontage(id(req))
            return .noContent
        } catch PlatformError.missing(let reason) { throw Abort(.notFound, reason: reason) }
        catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
    }
    api.get("montages", ":id") { req async throws -> MontageReport in
        guard let report = try await store.montage(id(req)) else { throw Abort(.notFound) }
        return report
    }
    api.get("montages", ":id", "video") { req async throws -> Response in
        let montageID = try id(req)
        guard let report = try await store.montage(montageID) else { throw Abort(.notFound) }
        return try await streamExport(req, outputs: outputs, id: montageID,
                                      size: report.artifact.fileSize, downloadName: report.plan.request.downloadName)
    }
    api.get("montages", ":id", "poster") { req async throws -> Response in
        let montageID = try id(req)
        guard try await store.montage(montageID) != nil, let poster = outputs.poster(jobID: montageID, montage: true) else {
            throw Abort(.notFound)
        }
        let response = try await req.fileio.asyncStreamFile(at: poster.path)
        response.headers.replaceOrAdd(name: .cacheControl, value: "private, max-age=3600")
        return response
    }
    if let discord {
        let publishing = api.grouped("publishing", "discord")
        let swiftBot = publishing.grouped("swiftbot")
        swiftBot.get { req async throws -> Response in
            try requireManagementAccess(req)
            return try await privateJSON(discord.swiftBotReview(reelID: req.query[UUID.self, at: "reelID"]))
        }
        swiftBot.post("pair") { req async throws -> Response in
            try requireManagementAccess(req)
            do { return try await privateJSON(SwiftBotPairingKey(key: discord.rotateSwiftBotKey())) }
            catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
        }
        swiftBot.delete("pair") { req async throws -> HTTPStatus in
            try requireManagementAccess(req)
            try await discord.revokeSwiftBotKey()
            return .noContent
        }
        swiftBot.put("controls") { req async throws -> HTTPStatus in
            try requireManagementAccess(req)
            let options = try req.content.decode(SwiftBotControlOptions.self)
            do { try await discord.setSwiftBotControls(options.enabled) }
            catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
            return .noContent
        }
        let bridge = api.grouped("swiftbot")
        bridge.on(.POST, "control", body: .collect(maxSize: "2kb")) { req async throws -> Response in
            let input = try req.content.decode(SwiftBotControlRequest.self)
            let key = req.headers.bearerAuthorization?.token
            do {
                let authorize: @Sendable () async throws -> Void = {
                    try await discord.authorizeSwiftBotControl(key: key, guildID: input.guildID,
                        channelID: input.channelID, write: input.action.requiresWrite)
                }
                try await authorize()
                let command = InstanceTaskCommand(action: input.action, selection: input.selection)
                let result: InstanceTaskResult
                if let target = input.selection?.targetID, input.action != .targets {
                    guard input.action != .post, input.action != .delivery else {
                        throw PlatformError.invalid("Post and track Discord delivery from the parent instance.")
                    }
                    result = try await instances.childTask(target, command: command)
                } else {
                    result = try await localTask(command, authorize: authorize)
                }
                return try privateJSON(result)
            } catch DiscordPublisher.SwiftBotAccessError.invalidPairing {
                throw Abort(.unauthorized, reason: "Pair SwiftBot with this Discord channel in Publishing.")
            } catch PlatformError.invalid(let reason) {
                throw Abort(.conflict, reason: reason)
            } catch let error as InstanceHub.ConnectionIssue {
                throw Abort(.badGateway, reason: error.localizedDescription)
            }
        }
        bridge.get("replies") { req async throws -> Response in
            let guild = req.query[String.self, at: "guildID"] ?? ""
            let channel = req.query[String.self, at: "channelID"] ?? ""
            do { return try await privateJSON(discord.swiftBotReplyTargets(key: req.headers.bearerAuthorization?.token,
                                                                           guildID: guild, channelID: channel)) }
            catch DiscordPublisher.SwiftBotAccessError.invalidPairing {
                throw Abort(.unauthorized, reason: "Pair SwiftBot with this Discord channel in Publishing.")
            }
        }
        bridge.on(.PUT, "replies", body: .collect(maxSize: "32kb")) { req async throws -> HTTPStatus in
            let scan = try req.content.decode(SwiftBotReplyScan.self)
            do { try await discord.acceptSwiftBotScan(scan, key: req.headers.bearerAuthorization?.token) }
            catch DiscordPublisher.SwiftBotAccessError.invalidPairing {
                throw Abort(.unauthorized, reason: "Pair SwiftBot with this Discord channel in Publishing.")
            } catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
            return .noContent
        }
        bridge.on(.PUT, "members", body: .collect(maxSize: "512kb")) { req async throws -> HTTPStatus in
            let input = try req.content.decode(SwiftBotMembers.self)
            do { try await discord.acceptSwiftBotMembers(input, key: req.headers.bearerAuthorization?.token) }
            catch DiscordPublisher.SwiftBotAccessError.invalidPairing {
                throw Abort(.unauthorized, reason: "Pair SwiftBot with this Discord channel in Publishing.")
            } catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
            return .noContent
        }
        publishing.get { req async throws -> Response in
            try requireManagementAccess(req)
            do {
                let status = try await discord.status(reelID: req.query[UUID.self, at: "reelID"])
                let response = Response(headers: ["Cache-Control": "private, no-store"])
                try response.content.encode(status)
                return response
            } catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
        }
        publishing.post("settings") { req async throws -> DiscordStatus in
            try requireManagementAccess(req)
            let input = try req.content.decode(DiscordSettingsUpdate.self)
            do { return try await discord.update(input) }
            catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
        }
        publishing.post("check") { req async throws -> DiscordWebhookConnection in
            try requireManagementAccess(req)
            let input = try req.content.decode(DiscordCheckRequest.self)
            do { return try await discord.checkWebhook(input.webhook) }
            catch PlatformError.invalid(let reason) { throw Abort(.badRequest, reason: reason) }
        }
        publishing.post("run") { req async throws -> DiscordDelivery in
            try requireManagementAccess(req)
            do { return try await discord.runLatestSession() }
            catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
        }
        publishing.post("run", ":cadence") { req async throws -> DiscordDelivery in
            try requireManagementAccess(req)
            guard let value = req.parameters.get("cadence"), let cadence = ReelCadence(rawValue: value) else {
                throw Abort(.badRequest, reason: "Choose a known reel period.")
            }
            do { return try await discord.runLatestSession(cadence: cadence) }
            catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
        }
        publishing.post("reels", ":id") { req async throws -> DiscordDelivery in
            try requireManagementAccess(req)
            do { return try await discord.queue(reelID: id(req)) }
            catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
            catch PlatformError.missing(let reason) { throw Abort(.notFound, reason: reason) }
        }
        publishing.post("deliveries", ":delivery", "retry") { req async throws -> DiscordDelivery in
            try requireManagementAccess(req)
            guard let delivery = req.parameters.get("delivery") else { throw Abort(.badRequest) }
            do { return try await discord.retry(delivery) }
            catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
        }
        publishing.post("deliveries", ":delivery", "reactions") { req async throws -> DiscordDelivery in
            try requireManagementAccess(req)
            guard let delivery = req.parameters.get("delivery") else { throw Abort(.badRequest) }
            do { return try await discord.refreshReactions(delivery) }
            catch PlatformError.missing(let reason) { throw Abort(.notFound, reason: reason) }
            catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
        }
    }
    api.get("jobs", ":id", "preview") { req async throws -> Response in
        let jobID = try id(req)
        guard let job = try await store.job(jobID), job.type == .highlightReel, job.state == .running,
              job.reelProgress?.previewTime != nil else { throw Abort(.notFound) }
        let directory = URL(fileURLWithPath: c.storagePath).appendingPathComponent("reel-scan-previews")
        let path = directory.appendingPathComponent(jobID.uuidString + ".jpg").path
        guard MediaPaths.contained(path, root: directory.path), FileManager.default.fileExists(atPath: path) else {
            throw Abort(.notFound)
        }
        let response = try await req.fileio.asyncStreamFile(at: path)
        response.headers.replaceOrAdd(name: .cacheControl, value: "private, no-store")
        return response
    }
    api.post("jobs", ":id", "retry") { req async throws -> ServerStatus in
        do { try await store.retry(id(req)); return ServerStatus() }
        catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
    }
    api.post("jobs", ":id", "cancel") { req async throws -> ServerStatus in
        do { try await worker.cancel(id(req)); return ServerStatus() }
        catch PlatformError.invalid(let reason) { throw Abort(.conflict, reason: reason) }
    }
    api.webSocket("changes") { request, socket in
        let token = PhoneAccess.token(request)
        let sessions = request.headers.first(name: .host).flatMap { phone?.sessions(for: $0.lowercased()) }
        Task { await changes.add(socket) {
            guard let sessions else { return true }
            switch await sessions.identity(token) {
            case .owner: return true
            case let .account(id): return (try? await store.accessAccount(id)) != nil
            case nil: return false
            }
        } }
    }
    app.get { req async throws -> Response in
        let index = URL(fileURLWithPath: c.webRoot).appendingPathComponent("index.html").path
        guard FileManager.default.fileExists(atPath: index) else { return Response(status: .serviceUnavailable, body: .init(string: "WebUI is not built. See README.md; API is available at /api/v1/status.")) }
        return try await req.fileio.asyncStreamFile(at: index)
    }
}
public func broadcastChanges(on app: Application) async {
    await app.storage[ChangeHubKey.self]?.broadcast()
}

public func stopHTTPListener(on app: Application) async {
    await app.storage[ChangeHubKey.self]?.close()
    await app.server.shutdown()
}
