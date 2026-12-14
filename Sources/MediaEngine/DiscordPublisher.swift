import ClipEngine
import Darwin
import Foundation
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
}

public actor DiscordPublisher {
    private enum SessionPlan {
        case waiting(String)
        case ready(DailyMontagePlan)
    }
    private struct Preferences: Codable {
        var schedule = DiscordSchedule()
        var webhook: String?
        var enabledSince = Date.distantFuture
        var acceptedFallbackMB: Int?
    }

    private let store: LibraryStore
    private let storage: URL
    private let outputs: ClipOutputs
    private let preferencesFile: URL
    private let privateStorage: Bool
    private let transport: DiscordTransport
    private let instances: InstanceHub?
    private var cached: Preferences?
    private var waiting: String?
    private var lastScheduleCheck = Date.distantPast
    private var ticking = false
    private var problem: String?
    private var lastCheckedAt: Date?
    private var preparingDelivery: String?

    public init(store: LibraryStore, storage: URL, webRoot: URL, sharedOutputs: ClipOutputs? = nil,
                transport: DiscordTransport = .live, instances: InstanceHub? = nil) {
        self.store = store
        self.storage = storage
        outputs = sharedOutputs ?? ClipOutputs(store: store, storage: storage, webRoot: webRoot)
        preferencesFile = storage.appendingPathComponent(".discord-publishing.json")
        let publicPath = webRoot.resolvingSymlinksInPath().standardizedFileURL.path
        let storagePath = storage.resolvingSymlinksInPath().standardizedFileURL.path
        privateStorage = storagePath != publicPath && !storagePath.hasPrefix(publicPath == "/" ? "/" : publicPath + "/")
        self.transport = transport
        self.instances = instances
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
        let nextPost = child ? nil : settings.schedule.nextPost(after: now)
        let next = nextPost.flatMap { settings.schedule.session(forPostingOn: $0) }
        let latest = settings.schedule.latestCompletedSession(at: now)
        var status = DiscordStatus(schedule: settings.schedule, configured: settings.webhook != nil, nextPost: nextPost,
                             waiting: settings.schedule.enabled && !child ? waiting : nil, deliveries: deliveries,
                             latestSession: latest.map { DiscordSessionWindow(day: $0.day, window: $0.window) },
                             nextSession: next.map { DiscordSessionWindow(day: $0.day, window: $0.window) }, builds: builds)
        status.problem = problem
        status.lastCheckedAt = lastCheckedAt
        status.preparingDelivery = preparingDelivery
        status.effectiveUploadLimitMB = settings.acceptedFallbackMB
        status.managedByParent = child ? true : nil
        return status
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
        if previousWebhook != settings.webhook || schedule.configuredUploadLimitMB != settings.schedule.configuredUploadLimitMB {
            settings.acceptedFallbackMB = nil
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
        try await requirePublisher()
        guard let endpoint = try endpoint() else { throw PlatformError.invalid("Connect a Discord webhook in Publishing first.") }
        guard let reel = try await reel(reelID) else { throw PlatformError.missing("The finished reel is unavailable.") }
        return try await store.enqueueDiscordDelivery(DiscordDelivery(reelID: reelID, day: reel.day,
                                                                       webhookID: endpoint.destination, scheduled: false,
                                                                       kind: reel.kind, title: reel.title))
    }

    public func runLatestSession(now: Date = Date()) async throws -> DiscordDelivery {
        try await requirePublisher()
        let settings = try preferences()
        guard let webhook = try endpoint() else { throw PlatformError.invalid("Save a Discord webhook first.") }
        guard let session = settings.schedule.latestCompletedSession(at: now) else {
            throw PlatformError.invalid("There is no completed session for the saved schedule.")
        }
        if let existing = try await store.discordSessionDelivery(day: session.day, webhookID: webhook.destination, requestedManually: true) {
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
                                                            requestedManually: true)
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
        let settings = try preferences()
        let configured = settings.schedule.configuredUploadLimitMB
        let limit = min(configured, settings.acceptedFallbackMB ?? configured)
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
        if let report = try await store.montage(id) {
            let request = report.plan.request
            return DiscordReel(kind: .daily, title: request.title ?? request.defaultTitle, day: request.dateLabel,
                               caption: montageCaption(request), filename: request.downloadName + ".mp4",
                               artifact: report.artifact)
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
                           filename: "highlighter-\(day).mp4", artifact: artifact)
    }

    private func montageCaption(_ request: DailyMontageRequest) -> String {
        let prefix = request.dateBasis == .recorded ? "Highlights from " : "Highlights from recordings imported on "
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
        guard let due = settings.schedule.due(on: now, enabledSince: settings.enabledSince),
              try await store.discordDelivery("daily-" + due.day) == nil else {
            waiting = nil
            return
        }
        switch try await planSession(request: due.request, window: due.window) {
        case .waiting(let reason):
            waiting = reason
        case .ready(let plan):
            guard try await instances?.status().role != .child else { return }
            let unchanged = try preferences()
            guard unchanged.schedule == settings.schedule, unchanged.enabledSince == settings.enabledSince,
                  try endpoint()?.destination == webhook.destination else { return }
            _ = try await store.scheduleDiscordMontage(plan, day: due.day, webhookID: webhook.destination, now: now)
            waiting = nil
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
            return .waiting(request.players?.isEmpty == false
                ? "No clips matched the saved players within the reel length. Check the roster, turn off the player filter, or increase the reel length."
                : "No usable highlights fit this session. Check the session window, reel length and Activity.")
        }
        return .ready(plan)
    }

    private func requirePublisher() async throws {
        if try await instances?.status().role == .child {
            throw PlatformError.invalid("This instance shares clips as a Child. Use the parent’s Publishing page to post to Discord.")
        }
    }

    private func canSend(_ delivery: DiscordDelivery, schedule: DiscordSchedule) -> Bool {
        !delivery.scheduled || delivery.requestedManually == true || schedule.enabled
    }

    private func deliver(_ pending: DiscordDelivery, reel: DiscordReel, now: Date) async throws {
        let staging = storage.appendingPathComponent("temporary")
        let stem = "discord-\(UUID().uuidString)"
        let destination = staging.appendingPathComponent(stem + ".mp4")
        let multipart = staging.appendingPathComponent(stem + ".upload")
        defer {
            preparingDelivery = nil
            try? FileManager.default.removeItem(at: destination)
            try? FileManager.default.removeItem(at: multipart)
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
            limitMB = min(configuredLimit, settings.acceptedFallbackMB ?? configuredLimit, pending.fallbackLimitMB ?? configuredLimit)
            let budget = DiscordSchedule.attachmentBudget(limitMB: limitMB)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            let source = try await outputs.locate(jobID: pending.reelID, size: reel.artifact.fileSize).url
            let attachment = try await DiscordAttachment.prepare(source: source, artifact: reel.artifact,
                                                                  destination: destination, maxBytes: budget)
            let current = try preferences()
            guard let webhook = try endpoint(), webhook.destination == pending.webhookID,
                  canSend(pending, schedule: current.schedule), current.schedule.configuredUploadLimitMB == configuredLimit else { return }
            request = try DiscordPost.makeRequest(webhook: webhook, source: attachment, reel: reel, maxBytes: budget,
                                                  multipart: multipart)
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
        if delivery.fallbackLimitMB != nil {
            var settings = try preferences()
            if settings.schedule.configuredUploadLimitMB == configuredLimit, try endpoint()?.destination == delivery.webhookID {
                settings.acceptedFallbackMB = limitMB
                try writePreferences(settings)
                cached = settings
            }
        }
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
