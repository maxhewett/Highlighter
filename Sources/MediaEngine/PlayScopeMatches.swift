import Foundation
import SharedModels

public actor PlayScopeMatches {
    public enum LookupError: Error { case unavailable, accessDenied, finalsDisconnected, syncing, syncFailed }

    private struct Dashboard: Decodable {
        let on: Bool
        let player: String?
        let syncing: Bool
        let error: String?
        let rounds: [Row]

        var hasSyncError: Bool { error?.isEmpty == false }
        var embarkID: String? { player.flatMap { try? MatchSnapshot.validatedEmbarkID($0) } }
    }

    private struct Row: Decodable {
        struct ID: Decodable {
            let value: String

            init(from decoder: any Decoder) throws {
                let value = try decoder.singleValueContainer()
                self.value = if let text = try? value.decode(String.self) { text } else { try String(value.decode(Int.self)) }
            }
        }

        struct RoundTiming: Decodable {
            let version: Int
            let id: String
            let match: String
            let start: Double
            let end: Double
            let overlap: Double
            let mode: String?
        }

        let round_timing: RoundTiming?
        let id: ID
        let start: Double
        let end: Double
        let pc: String
        let map: String?
        let mode: String?
        let round_no: Int?
        let match: String?
        let fps: Double?
        let low: Double?
        let latency: Double?
        let lost: Int?

        func snapshot(dashboard: URL, embarkID: String?) -> PlayScopeRound? {
            guard start > 0, end > start, end - start <= 86_400,
                  let pc = Self.label(pc), let id = Self.label(id.value, maximumBytes: 256),
                  var link = URLComponents(url: dashboard, resolvingAgainstBaseURL: false) else { return nil }
            let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            guard let segment = id.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
            link.percentEncodedFragment = "/match/" + segment
            guard let url = link.url else { return nil }
            let matchID = match.flatMap { try? MatchSnapshot.validatedFinalsMatchID($0) }
            return PlayScopeRound(id: id, url: url, startedAt: Date(timeIntervalSince1970: start),
                                  endedAt: Date(timeIntervalSince1970: end), pc: pc,
                                  map: Self.label(map), mode: Self.label(mode), roundNumber: round_no,
                                  averageFPS: fps.flatMap(Self.metric), lowFPS: low.flatMap(Self.metric),
                                  pcLatencyMS: latency.flatMap(Self.metric), lostPackets: lost.flatMap { $0 >= 0 ? $0 : nil },
                                  embarkID: matchID == nil ? nil : embarkID, finalsMatchID: matchID)
        }

        func verifiedRound() -> (match: String, window: FinalsRoundWindow, mode: String?, pc: String)? {
            guard let timing = round_timing, timing.version == 1, (0.8...1).contains(timing.overlap),
                  timing.start > 0, timing.end > timing.start, timing.end - timing.start <= 86_400,
                  start > 0, end > start, end - start <= 86_400,
                  min(end, timing.end) - max(start, timing.start) >= 0.8 * min(end - start, timing.end - timing.start),
                  match == nil || match == timing.match,
                  let pc = Self.label(pc), let id = try? MatchSnapshot.validatedFinalsMatchID(timing.id),
                  let match = try? MatchSnapshot.validatedFinalsMatchID(timing.match) else { return nil }
            let window = FinalsRoundWindow(id: id, startedAt: Date(timeIntervalSince1970: timing.start),
                endedAt: Date(timeIntervalSince1970: timing.end), map: Self.label(map))
            return (match, window, Self.label(timing.mode), pc)
        }

        private static func label(_ text: String?, maximumBytes: Int = 96) -> String? {
            guard let text, (1...maximumBytes).contains(text.utf8.count),
                  !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
            return text
        }

        private static func metric(_ value: Double) -> Double? { value.isFinite && value >= 0 ? value : nil }
    }

    private struct Cached {
        let url: URL
        let storedAt: ContinuousClock.Instant
        let dashboard: Dashboard
    }

    private let send: ArenyzeMatches.Transport
    private let clock = ContinuousClock()
    private var cached: Cached?

    public init(transport: @escaping ArenyzeMatches.Transport = {
        try await ArenyzeMatches.fetch($0, maximumBytes: 2 * 1024 * 1024)
    }) {
        send = transport
    }

    public func check(dashboard: URL) async throws -> PlayScopeConnection {
        let result = try await fetch(dashboard, days: 1, refresh: true)
        return PlayScopeConnection(finalsConnected: result.on, embarkID: result.embarkID,
                                   syncing: result.syncing, syncFailed: result.hasSyncError)
    }

    public func candidates(dashboard: URL, recording: RecordingMatchClock) async throws -> [PlayScopeCandidate] {
        guard let result = try await dashboardForRecording(dashboard, recording) else { return [] }
        let matches = result.rounds.compactMap { row -> PlayScopeCandidate? in
            guard let round = row.snapshot(dashboard: dashboard, embarkID: result.embarkID),
                  let timing = recording.compare(startedAt: round.startedAt, endedAt: round.endedAt),
                  timing.overlapSeconds > 0 else { return nil }
            return PlayScopeCandidate(round: round, timing: timing)
        }.sorted {
            if $0.timing.overlapSeconds != $1.timing.overlapSeconds {
                return $0.timing.overlapSeconds > $1.timing.overlapSeconds
            }
            return $0.round.id < $1.round.id
        }
        if matches.isEmpty, result.syncing { throw LookupError.syncing }
        if matches.isEmpty, result.hasSyncError { throw LookupError.syncFailed }
        return Array(matches.prefix(8))
    }

    private func dashboardForRecording(_ url: URL, _ recording: RecordingMatchClock) async throws -> Dashboard? {
        let elapsed = Date().timeIntervalSince(recording.timestamp) + recording.duration
        guard elapsed.isFinite, recording.duration > 0 else { return nil }
        let days = max(1, ceil(elapsed / 86_400) + 1)
        let result = try await fetch(url, days: days, refresh: false)
        guard result.on else { throw LookupError.finalsDisconnected }
        return result
    }

    /// Only accept a single placement of the video. A PC session is evidence for
    /// the round, never the start of the video. Keep disjoint rounds in one match.
    func alignedRounds(dashboard: URL, recording: RecordingMatchClock, player: String?,
                       activity: [RecordingMatchTimeline.Observation]) async throws -> [RecordingMatchSpan] {
        guard let data = try await dashboardForRecording(dashboard, recording), !data.syncing, !data.hasSyncError,
              let id = data.embarkID, let handle = WatchRoster.handle(id),
              player == nil || player?.caseInsensitiveCompare(id) == .orderedSame else { return [] }
        let times = activity.filter { WatchRoster.handle($0.player) == handle }.map(\.time)
        guard !times.isEmpty else { return [] }
        let rounds = data.rounds.compactMap { $0.verifiedRound() }
        func spans(from origin: Date) -> [RecordingMatchSpan] {
            let eligible = rounds.filter { row in
                let start = max(0, row.window.startedAt.timeIntervalSince(origin))
                let end = min(recording.duration, row.window.endedAt.timeIntervalSince(origin))
                let shorter = min(recording.duration, row.window.endedAt.timeIntervalSince(row.window.startedAt))
                return end - start >= max(2, shorter * 0.8) && times.contains { start <= $0 && $0 < end }
            }.sorted { $0.window.startedAt < $1.window.startedAt }
            for (first, second) in zip(eligible, eligible.dropFirst()) where first.window.endedAt > second.window.startedAt {
                return []
            }
            return Dictionary(grouping: eligible, by: \.match).compactMap { match, rows in
                guard let first = rows.first, let last = rows.last,
                      rows.allSatisfy({ $0.pc == first.pc && $0.mode == first.mode }) else { return nil }
                let start = max(0, first.window.startedAt.timeIntervalSince(origin))
                let end = min(recording.duration, last.window.endedAt.timeIntervalSince(origin))
                var span = RecordingMatchSpan(id: match, mode: first.mode, embarkID: id, captureStart: origin,
                    range: .init(start: start, end: end), rounds: rows.map(\.window))
                span.playScopePC = first.pc
                return span
            }.sorted { $0.range.start < $1.range.start }
        }
        let forward = spans(from: recording.timestamp)
        let backward = spans(from: recording.timestamp.addingTimeInterval(-recording.duration))
        guard forward.isEmpty || backward.isEmpty else { return [] }
        return forward + backward
    }

    private func fetch(_ dashboard: URL, days: Double, refresh: Bool) async throws -> Dashboard {
        guard let origin = try PlayScopeSettings(dashboardURL: dashboard).validated().dashboardURL,
              var components = URLComponents(url: origin, resolvingAgainstBaseURL: false) else { throw LookupError.unavailable }
        components.path = "/api/finals"
        components.queryItems = [URLQueryItem(name: "days", value: String(days))]
        guard let url = components.url else { throw LookupError.unavailable }
        if !refresh, let cached, cached.url == url, clock.now - cached.storedAt < .seconds(30) { return cached.dashboard }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (body, response) = try await send(request)
        if response.statusCode == 401 || response.statusCode == 403 { throw LookupError.accessDenied }
        guard response.statusCode == 200 else { throw LookupError.unavailable }
        let result = try JSONDecoder().decode(Dashboard.self, from: body)
        cached = result.on && !result.syncing && !result.hasSyncError
            ? Cached(url: url, storedAt: clock.now, dashboard: result) : nil
        return result
    }
}
