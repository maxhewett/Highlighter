import Darwin
import Foundation
import SharedModels
import StorageEngine
import VideoEngine

struct DiscordReel: Sendable {
    let kind: DiscordReelKind
    let title: String
    let day: String
    let artifact: ReelArtifact
    let clipCount: Int
    let counts: HighlightCounts?
}

public actor DiscordPublisher {
    private struct Preferences: Codable {
        var schedule = DiscordSchedule()
        var webhook: String?
        var enabledSince = Date.distantFuture
    }

    private let store: LibraryStore
    private let storage: URL
    private let outputs: ClipOutputs
    private let preferencesFile: URL
    private let privateStorage: Bool
    private let transport: DiscordTransport
    private var cached: Preferences?
    private var waiting: String?
    private var lastScheduleCheck = Date.distantPast
    private var ticking = false

    public init(store: LibraryStore, storage: URL, webRoot: URL, sharedOutputs: ClipOutputs? = nil,
                transport: DiscordTransport = .live) {
        self.store = store
        self.storage = storage
        outputs = sharedOutputs ?? ClipOutputs(store: store, storage: storage, webRoot: webRoot)
        preferencesFile = storage.appendingPathComponent(".discord-publishing.json")
        let publicPath = webRoot.resolvingSymlinksInPath().standardizedFileURL.path
        let storagePath = storage.resolvingSymlinksInPath().standardizedFileURL.path
        privateStorage = storagePath != publicPath && !storagePath.hasPrefix(publicPath == "/" ? "/" : publicPath + "/")
        self.transport = transport
    }

    public func status(now: Date = Date()) async throws -> DiscordStatus {
        let settings = try preferences()
        return DiscordStatus(schedule: settings.schedule, configured: settings.webhook != nil, nextPost: settings.schedule.nextPost(after: now),
                             waiting: settings.schedule.enabled ? waiting : nil, deliveries: try await store.discordDeliveries())
    }

    public func update(_ change: DiscordSettingsUpdate, now: Date = Date()) async throws -> DiscordStatus {
        guard privateStorage else { throw PlatformError.invalid("Keep Discord settings in storage outside the public WebUI directory.") }
        var settings = try preferences()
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
        if schedule.enabled, !settings.schedule.enabled || schedule.time != settings.schedule.time ||
            schedule.timeZone != settings.schedule.timeZone || schedule.dateBasis != settings.schedule.dateBasis ||
            schedule.sessionStart != settings.schedule.sessionStart || schedule.sessionEnd != settings.schedule.sessionEnd {
            settings.enabledSince = now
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
        try save(settings)
        return try finalsRoster()
    }

    private func save(_ settings: Preferences) throws {
        try writePreferences(settings)
        cached = settings
        waiting = nil
        lastScheduleCheck = .distantPast
    }

    public func queue(reelID: UUID) async throws -> DiscordDelivery {
        guard let endpoint = try endpoint() else { throw PlatformError.invalid("Connect a Discord webhook in Publishing first.") }
        guard let reel = try await reel(reelID) else { throw PlatformError.missing("The finished reel is unavailable.") }
        return try await store.enqueueDiscordDelivery(DiscordDelivery(reelID: reelID, day: reel.day,
                                                                       webhookID: endpoint.destination, scheduled: false,
                                                                       kind: reel.kind, title: reel.title))
    }

    public func checkWebhook(_ draft: String?) async throws -> DiscordWebhookConnection {
        let webhook = try draft.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : try DiscordWebhook($0) }
            ?? endpoint()
        guard let webhook else { throw PlatformError.invalid("Paste or save a Discord webhook first.") }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(webhook.connectionRequest, Data())
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PlatformError.invalid("Discord could not be reached. Try checking the webhook again.")
        }
        return try webhook.confirmedConnection(data: data, response: response)
    }

    public func retry(_ id: String) async throws -> DiscordDelivery {
        guard var delivery = try await store.discordDelivery(id), delivery.state == .failed else {
            throw PlatformError.invalid("Only a confirmed failed delivery can be retried.")
        }
        guard try endpoint()?.destination == delivery.webhookID else {
            throw PlatformError.invalid("The Discord destination has changed. Queue the reel for the new destination.")
        }
        guard try await reel(delivery.reelID) != nil else {
            throw PlatformError.invalid("Finish or retry the reel build first.")
        }
        delivery.state = .queued
        delivery.detail = nil
        delivery.retryAfter = nil
        delivery.attempts = 0
        try await store.updateDiscordDelivery(delivery)
        return delivery
    }

    public func tick(now: Date = Date()) async throws {
        guard !ticking else { return }
        ticking = true
        defer { ticking = false }
        let settings = try preferences()
        guard let webhook = try settings.webhook.map(DiscordWebhook.init) else { return }
        if now.timeIntervalSince(lastScheduleCheck) >= 15 {
            lastScheduleCheck = now
            try await schedule(settings, webhook: webhook, now: now)
        }
        for delivery in try await store.discordDeliveries(pending: true) {
            if let retry = delivery.retryAfter, retry > now { continue }
            if delivery.scheduled, !settings.schedule.enabled { continue }
            guard delivery.webhookID == webhook.destination else {
                try await finish(delivery, state: .failed, detail: "The Discord destination changed after this post was queued.")
                continue
            }
            if let reel = try await reel(delivery.reelID) {
                try await deliver(delivery, reel: reel, now: now)
                break
            }
            guard let job = try await store.job(delivery.reelID) else { continue }
            if job.reelRemovedAt != nil {
                try await finish(delivery, state: .failed, detail: "This reel was removed from Highlights.")
            } else if job.state == .failed || job.state == .cancelled {
                try await finish(delivery, state: .failed, detail: "The reel build did not finish. Retry the build from Activity.")
            }
        }
    }

    private func reel(_ id: UUID) async throws -> DiscordReel? {
        if let report = try await store.montage(id) {
            let request = report.plan.request
            return DiscordReel(kind: .daily, title: request.title ?? request.defaultTitle, day: request.dateLabel,
                               artifact: report.artifact, clipCount: report.plan.clips.count, counts: nil)
        }
        guard let report = try await store.visibleReel(id), let artifact = report.artifact,
              let recording = try await store.recording(report.recordingID) else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = .current
        format.dateFormat = "yyyy-MM-dd"
        let identity = report.identity ?? ReelIdentity(recording: recording, cues: report.cues, segments: report.segments)
        return DiscordReel(kind: .individual, title: identity.title, day: format.string(from: recording.recordedAt),
                           artifact: artifact, clipCount: report.segments.count,
                           counts: HighlightCounts(cues: report.cues, segments: report.segments))
    }

    private func schedule(_ settings: Preferences, webhook: DiscordWebhook, now: Date) async throws {
        guard let due = settings.schedule.due(on: now, enabledSince: settings.enabledSince),
              try await store.discordDelivery("daily-" + due.day) == nil else {
            waiting = nil
            return
        }
        let recordings = try await store.recordings().filter {
            let date = settings.schedule.dateBasis == .recorded ? $0.recordedAt : $0.importedAt
            return date >= due.window.start && date < due.window.end && $0.game == "the-finals"
        }
        let ids = Set(recordings.map(\.id))
        let jobs = try await store.jobs()
        let analyzing = jobs.contains {
            $0.type == .highlightReel && ($0.state == .running || $0.state == .queued) &&
                ($0.recordingID.map { ids.contains($0) } ?? false)
        }
        if analyzing || recordings.contains(where: { $0.state == .queued || $0.state == .processing }) {
            waiting = "Waiting for recordings from \(due.day) to finish analysis."
            return
        }
        let plan = try await DailyMontagePipeline.plan(due.request, in: store)
        let unchanged = try preferences()
        guard unchanged.schedule == settings.schedule, try endpoint()?.destination == webhook.destination else { return }
        guard !plan.clips.isEmpty else {
            waiting = "No eligible clips from \(due.day) yet."
            return
        }
        try await store.scheduleDiscordMontage(plan, day: due.day, webhookID: webhook.destination, now: now)
        waiting = nil
    }

    private func deliver(_ pending: DiscordDelivery, reel: DiscordReel, now: Date) async throws {
        let destination = storage.appendingPathComponent("temporary").appendingPathComponent("discord-\(pending.reelID.uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: destination) }
        let request: URLRequest
        let body: Data
        do {
            let source = try await outputs.locate(jobID: pending.reelID, size: reel.artifact.fileSize).url
            let attachment = try await DiscordAttachment.prepare(source: source, artifact: reel.artifact, destination: destination)
            let settings = try preferences()
            guard let webhook = try endpoint(), webhook.destination == pending.webhookID,
                  !pending.scheduled || settings.schedule.enabled else { return }
            (request, body) = try DiscordPost.makeRequest(webhook: webhook, source: attachment, reel: reel)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            try await finish(pending, state: .failed, detail: "Could not prepare the Discord attachment. \(error.localizedDescription)")
            return
        }

        try Task.checkCancellation()
        var delivery = pending
        delivery.state = .sending
        delivery.attempts += 1
        delivery.detail = nil
        try await store.updateDiscordDelivery(delivery)

        let outcome: DiscordPost
        do {
            let (data, response) = try await transport.send(request, body)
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
