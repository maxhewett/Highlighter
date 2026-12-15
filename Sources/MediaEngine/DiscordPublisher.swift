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
    let opening: Double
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
        var cadenceEnabledSince: [String: Date]?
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
    private var waiting: [ReelCadence: String] = [:]
    private var nextPlanCheck: [ReelCadence: Date] = [:]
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
        status.effectiveUploadLimitMB = settings.acceptedFallbackMB
        status.managedByParent = child ? true : nil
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
            limitMB = min(configuredLimit, settings.acceptedFallbackMB ?? configuredLimit, pending.fallbackLimitMB ?? configuredLimit)
            let budget = DiscordSchedule.attachmentBudget(limitMB: limitMB)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            let source = try await outputs.locate(jobID: pending.reelID, size: reel.artifact.fileSize).url
            let attachment = try await DiscordAttachment.prepare(source: source, artifact: reel.artifact,
                                                                  destination: destination, maxBytes: budget)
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
            let cover = poster.flatMap { try? Data(contentsOf: $0) }
            try Task.checkCancellation()
            let current = try preferences()
            guard let webhook = try endpoint(), webhook.destination == pending.webhookID,
                  canSend(pending, schedule: current.schedule), current.schedule.configuredUploadLimitMB == configuredLimit else { return }
            request = try DiscordPost.makeRequest(webhook: webhook, source: attachment, reel: reel, maxBytes: budget,
                                                  multipart: multipart, cover: cover)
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
