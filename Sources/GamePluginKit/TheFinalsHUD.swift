import Foundation
import SharedModels

public struct HUDReading: Sendable {
    public let text: String
    public let confidence: Double
    public let lines: [HUDTextLine]

    public init(text: String, confidence: Double, lines: [HUDTextLine] = []) {
        self.text = text
        self.confidence = confidence
        self.lines = lines
    }
}

public struct HUDTextLine: Sendable {
    public let text: String
    public let x: Double
    public let y: Double
    public let confidence: Double

    public init(text: String, x: Double, y: Double, confidence: Double) {
        self.text = text
        self.x = x
        self.y = y
        self.confidence = confidence
    }
}

public enum CashoutProjection: Sendable, Equatable {
    case pending, contested
}

extension TheFinalsHUDTracker {
    /// Observed on the supplied 1080p Cashout sample. This subtitle crop is experimental.
    public static let cashoutCommentaryRegion = HUDRegion(id: "cashout-commentary", x: 0.28, y: 0.85,
                                                          width: 0.52, height: 0.047)

    public static func resolvedCashout(payout: Double, samples: [(time: Double, state: CashoutProjection)]) -> CashoutSequence? {
        let before = samples.filter { $0.time.isFinite && $0.time < payout }.sorted { $0.time < $1.time }
        guard let last = before.last, last.state == .pending, payout - last.time <= 2 else { return nil }
        var projectionStart = last.time
        for sample in before.dropLast().reversed() {
            guard projectionStart - sample.time <= 2.25 else { break }
            projectionStart = sample.time
        }
        var contestStart: Double?
        var lastContest: Double?
        var pendingStart: Double?
        var confirmed: ScanRange?
        for sample in before where sample.time >= projectionStart {
            switch sample.state {
            case .contested:
                if contestStart == nil { contestStart = sample.time }
                lastContest = sample.time
                pendingStart = nil
            case .pending:
                guard let start = contestStart, let lastContest else { continue }
                if let cleared = pendingStart, sample.time - cleared >= 0.2 {
                    if lastContest - start >= 0.75, cleared - lastContest <= 1.5 {
                        confirmed = ScanRange(start: start, end: cleared)
                    }
                    contestStart = nil
                    pendingStart = nil
                } else if pendingStart == nil {
                    pendingStart = sample.time
                }
            }
        }
        guard contestStart == nil, let confirmed, (0...8).contains(payout - confirmed.end) else { return nil }
        return CashoutSequence(projectionStart: projectionStart, contest: confirmed)
    }
}

public struct TheFinalsHUDTracker: Sendable {
    public static let center = "center-banner"
    public static let death = "death-card-heading"
    public static let spectator = "spectator-footer"
    public static let spectatedPlayer = "spectator-name"
    public static let activePlayer = "player-health-and-name"
    public static let scoreboard = "cash-scoreboard"
    /// Lower-left role label measured in the supplied 1080p Point Break recording.
    public static let pointBreakRole = HUDRegion(id: "point-break-role", x: 0.027, y: 0.698, width: 0.13, height: 0.068)

    public static func isPointBreakRole(_ text: String, confidence: Double) -> Bool {
        guard confidence.isFinite, confidence >= 0.65 else { return false }
        let label = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return label == "ATTACKERS" || label == "DEFENDERS"
    }

    /// Bounds measured against the 720p and 1080p user's recordings. This English HUD preset is experimental.
    public static let profile = HUDProfile(
        id: "the-finals-english-hud",
        version: 6,
        gameVersion: "2025–2026 sample recordings",
        regions: [
            HUDRegion(id: center, x: 0.32, y: 0.628, width: 0.37, height: 0.081),
            HUDRegion(id: death, x: 0.70, y: 0.245, width: 0.29, height: 0.065),
            HUDRegion(id: spectator, x: 0.365, y: 0.93, width: 0.28, height: 0.065),
            HUDRegion(id: spectatedPlayer, x: 0.895, y: 0.933, width: 0.102, height: 0.034),
            HUDRegion(id: activePlayer, x: 0.014, y: 0.80, width: 0.21, height: 0.15),
            HUDRegion(id: scoreboard, x: 0.018, y: 0.04, width: 0.165, height: 0.24)
        ]
    )

    private static let bridge = 1.2
    private struct TargetReading {
        let name: String
        let start: Double
        let reading: HUDReading
    }
    private var active: [HUDCueKind: HUDCue] = [:]
    private var completed: [HUDCue] = []
    private var pendingTargets: [HUDCueKind: TargetReading] = [:]
    private var lastSpectator = -Double.infinity
    private var lastDeath = -Double.infinity
    private var lastUnalive = -Double.infinity
    private var life = 0
    private var activeName = RepeatedReading<String>()
    private var spectatorName = RepeatedReading<String>()
    private var recentHealth: [(time: Double, health: HUDHealth)] = []
    private var teamCash = RepeatedReading<Int>()
    private var balance: (amount: Int, timestamp: Double)?
    private var cashChange: (amount: Int, timestamp: Double)?

    public init() {}

    public mutating func observe(at timestamp: Double, readings: [String: HUDReading]) {
        let deathHeading = readings[Self.death]
        let words = Self.tokens(deathHeading?.text ?? "")
        let hasDeath = words.joined().hasPrefix("ELIMINATEDBY")
        let footer = Self.tokens(readings[Self.spectator]?.text ?? "")
        let hasSpectator = Self.isSpectatorFooter(footer)
        if hasSpectator { lastSpectator = timestamp }
        if hasDeath { lastDeath = timestamp }
        if hasDeath || hasSpectator {
            recentHealth.removeAll(keepingCapacity: true)
            if timestamp - lastUnalive > Self.bridge {
                life += 1
                activeName = RepeatedReading()
            }
            lastUnalive = timestamp
        }
        let isSpectator = timestamp - lastSpectator <= Self.bridge
        if hasSpectator, let reading = readings[Self.spectatedPlayer], let name = Self.spectatorPlayer(reading) {
            spectatorName.observe(name, at: timestamp)
        }
        if !isSpectator, timestamp - lastDeath > Self.bridge, let reading = readings[Self.activePlayer] {
            if let name = Self.firstPersonPlayer(reading) { activeName.observe(name, at: timestamp) }
            if let line = Self.healthLine(reading), line.confidence >= 0.8 {
                let values = line.text.split(separator: "/").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                if values.count == 2, values[0] <= values[1] {
                    recentHealth.append((timestamp, HUDHealth(current: values[0], maximum: values[1])))
                }
            }
        }
        recentHealth.removeAll { timestamp - $0.time > 1.4 }
        if let reading = readings[Self.scoreboard], let amount = Int(reading.text) {
            observeCash(amount, at: timestamp)
        }
        let player = isSpectator ? spectatorName.confirmed(at: timestamp) : activeName.confirmed(at: timestamp)

        for kind in Array(active.keys) {
            guard var cue = active[kind] else { continue }
            // Let context observed one sample later qualify a newly seen banner.
            let age = timestamp - cue.lastSeen
            if age <= Self.bridge {
                if kind != .death, timestamp - cue.firstSeen <= 0.55 {
                    if hasSpectator {
                        if cue.perspective != .spectator { cue.player = nil }
                        cue.perspective = .spectator
                        cue.player = cue.player ?? player
                        cue.life = nil
                    } else if cue.perspective == .unknown, !hasDeath, !cue.deathOverlay, let player {
                        cue.perspective = .firstPerson
                        cue.player = player
                        cue.life = life
                    }
                    if hasDeath { cue.deathOverlay = true; cue.life = nil }
                    if cue.perspective == .spectator || cue.deathOverlay { cue.lowHealth = nil }
                }
                if kind != .death, cue.perspective == .spectator, isSpectator, cue.player == nil, timestamp - cue.firstSeen <= 1.2 {
                    cue.player = player
                }
                if kind.isObjective, cue.cashGain == nil, let change = cashNear(cue.firstSeen) {
                    cue.cashGain = change.amount
                    cue.cashGainObservedAt = change.timestamp
                }
                active[kind] = cue
            } else {
                completed.append(cue)
                active[kind] = nil
                pendingTargets[kind] = nil
            }
        }

        if let deathHeading, hasDeath {
            record(.death, at: timestamp, reading: deathHeading, player: nil)
        }
        if let center = readings[Self.center], let kind = Self.centerKind(center.text) {
            record(kind, at: timestamp, reading: center, player: player)
        }
        if var kill = active[.elimination], kill.lowHealth == nil, kill.perspective == .firstPerson, !kill.deathOverlay,
           timestamp - kill.firstSeen <= 0.55 {
            let samples = recentHealth.filter { (-0.85...0.45).contains($0.time - kill.firstSeen) }
            if let last = samples.last, let previous = samples.dropLast().last,
               last.health.isLow, previous.health.isLow, last.health.maximum == previous.health.maximum,
               last.time - previous.time >= 0.1, previous.time <= kill.firstSeen {
                kill.lowHealth = last.time <= kill.firstSeen ? last.health : previous.health
                active[.elimination] = kill
            }
        }
    }

    public var cues: [HUDCue] {
        (completed + active.values).sorted {
            if $0.firstSeen == $1.firstSeen { return $0.kind.rawValue < $1.kind.rawValue }
            return $0.firstSeen < $1.firstSeen
        }
    }

    private mutating func record(_ kind: HUDCueKind, at time: Double, reading: HUDReading, player: String?) {
        guard reading.confidence.isFinite, reading.confidence >= 0.3 else { return }
        let spectator = time - lastSpectator <= Self.bridge
        let overlay = kind != .death && time - lastDeath <= Self.bridge
        let knownPlayer = spectator || !overlay ? player : nil
        let perspective: HUDPerspective = spectator ? .spectator : (knownPlayer == nil ? .unknown : .firstPerson)
        if let cue = active[kind], time - cue.firstSeen > 0.55,
           (spectator != (cue.perspective == .spectator) ||
            (spectator && knownPlayer != nil && cue.player != nil && knownPlayer != cue.player)) {
            completed.append(cue)
            active[kind] = nil
            pendingTargets[kind] = nil
        }
        let target = Self.combatTarget(reading, kind: kind)
        if var cue = active[kind] {
            if let target {
                let previous = kind == .elimination ? cue.eliminationTarget : cue.assistTarget
                if let previous, Self.sameTarget(previous, target) {
                    if target.hasPrefix(previous) { Self.setTarget(target, on: &cue) }
                    pendingTargets[kind] = nil
                } else if let pending = pendingTargets[kind], time - pending.start <= 0.65, Self.sameTarget(target, pending.name) {
                    if previous != nil {
                        // Keep the first sighting of the new name, even when the banner never disappeared.
                        cue.lastSeen = min(cue.lastSeen, pending.start)
                        completed.append(cue)
                        cue = HUDCue(kind: kind, timestamp: pending.start, evidence: pending.reading.text,
                                     ocrConfidence: pending.reading.confidence, perspective: perspective,
                                     deathOverlay: overlay, player: knownPlayer)
                        cue.life = perspective == .firstPerson ? life : nil
                    }
                    Self.setTarget(pending.name.hasPrefix(target) ? pending.name : target, on: &cue)
                    pendingTargets[kind] = nil
                } else {
                    pendingTargets[kind] = TargetReading(name: target, start: time, reading: reading)
                    if previous != nil { return }
                }
            }
            cue.lastSeen = time
            cue.samples += 1
            if reading.confidence > cue.ocrConfidence {
                cue.ocrConfidence = reading.confidence
                cue.evidence = reading.text
            }
            cue.deathOverlay = cue.deathOverlay || overlay
            if cue.deathOverlay { cue.life = nil; cue.lowHealth = nil }
            active[kind] = cue
        } else {
            let change = kind.isObjective ? cashNear(time) : nil
            var cue = HUDCue(
                kind: kind, timestamp: time, evidence: reading.text, ocrConfidence: reading.confidence,
                perspective: perspective, deathOverlay: overlay, player: knownPlayer,
                cashGain: change?.amount
            )
            cue.cashGainObservedAt = change?.timestamp
            cue.life = perspective == .firstPerson ? life : nil
            if let target { pendingTargets[kind] = TargetReading(name: target, start: time, reading: reading) }
            active[kind] = cue
        }
    }

    private static func setTarget(_ target: String, on cue: inout HUDCue) {
        if cue.kind == .elimination { cue.eliminationTarget = target }
        else { cue.assistTarget = target }
    }

    private static func combatTarget(_ reading: HUDReading, kind: HUDCueKind) -> String? {
        guard kind == .elimination || kind == .assist else { return nil }
        for line in reading.lines where line.confidence >= 0.75 && (0.18...0.55).contains(line.y) {
            guard centerKind(line.text) == kind else { continue }
            let suffix = line.text.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init)
            let adjacent = reading.lines.filter {
                $0.confidence >= 0.75 && $0.x >= line.x + 0.13 && abs($0.y - line.y) < 0.09
            }.min { $0.x < $1.x }?.text
            if let value = suffix ?? adjacent, let target = targetToken(value) { return target }
        }
        return nil
    }

    private static func targetToken(_ value: String) -> String? {
        // When the team tag is read as another word, the handle comes last on the same line.
        let words = value.uppercased().replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
        guard !words.contains(where: { $0.hasPrefix("ELIMINATI") || $0 == "BY" }),
              let name = words.last?.filter({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              (3...24).contains(name.count), name.contains(where: \.isLetter),
              !name.hasPrefix("ASSIST") else { return nil }
        return String(name)
    }

    private static func sameTarget(_ left: String, _ right: String) -> Bool {
        if left == right { return true }
        // Vision can clip a trailing character as the banner animates.
        if min(left.count, right.count) >= 5, abs(left.count - right.count) == 1,
           left.hasPrefix(right) || right.hasPrefix(left) { return true }
        // A partially occluded tag or leading glyph can shift OCR without changing the visible handle tail.
        let suffix = zip(left.reversed(), right.reversed()).prefix { $0 == $1 }.count
        return suffix >= 6 && min(left.count, right.count) - suffix <= 2 && max(left.count, right.count) - suffix <= 5
    }

    public static func centerKind(_ text: String) -> HUDCueKind? {
        let words = tokens(text)
        guard let first = words.first else { return nil }
        let compact = words.joined()
        if compact.hasPrefix("TEAMWIPE") { return .teamWipe }
        if compact.hasPrefix("CASHOUTCOMPLETE") { return .cashoutComplete }
        if compact.hasPrefix("CASHOUTSTOLEN") || compact.hasPrefix("STOLECASHOUT") { return .cashoutSteal }
        if compact.hasPrefix("STOPPEDASTEAL") || compact.hasPrefix("STEALSTOPPED") { return .stealStopped }
        switch first {
        case "ELIMINATED" where !compact.hasPrefix("ELIMINATEDBY"): return .elimination
        case "ASSIST": return .assist
        case "REVIVED": return .revive
        case "REVIVE":
            // A visible revive marker is an invitation to act. The reward banner can repeat REVIVE on its points line.
            return words.dropFirst().contains("REVIVE") && text.contains("+") ? .revive : .revivePrompt
        default: return nil
        }
    }

    private static func tokens(_ text: String) -> [String] {
        text.uppercased().split { !$0.isLetter }.map(String.init)
    }

    public static func isSpectatorFooter(_ reading: HUDReading?) -> Bool {
        isSpectatorFooter(tokens(reading?.text ?? ""))
    }

    /// Require visible living-player HUD evidence, and give spectator/death indicators priority.
    public static func coachingPerspective(active: HUDReading?, footer: HUDReading?, death: HUDReading?, player: String) -> HUDPerspective {
        if isSpectatorFooter(footer) || tokens(death?.text ?? "").joined().hasPrefix("ELIMINATEDBY") {
            return .spectator
        }
        guard let active, let health = healthLine(active), health.confidence >= 0.75,
              let observed = firstPersonPlayer(active).flatMap(WatchRoster.handle) else { return .unknown }
        let hp = health.text.split(separator: "/").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard hp.count == 2, hp[0] > 0, hp[0] <= hp[1] else { return .unknown }
        if let expected = WatchRoster.handle(player), expected != "local player", expected != observed { return .unknown }
        return .firstPerson
    }

    public static func loadoutReading(active: HUDReading, footer: HUDReading, death: HUDReading,
                                      equipment: HUDReading, player: String, perspective: HUDPerspective,
                                      alternatePlayer: String? = nil) -> DetectedLoadout? {
        let spectating = isSpectatorFooter(footer)
        guard perspective != .unknown, spectating == (perspective == .spectator),
              spectating || !tokens(death.text).joined().hasPrefix("ELIMINATEDBY"),
              let observed = firstPersonPlayer(active).flatMap(WatchRoster.handle),
              observed == WatchRoster.handle(player) || observed == alternatePlayer.flatMap(WatchRoster.handle),
              let health = healthLine(active), health.confidence >= 0.8 else { return nil }
        let hp = health.text.split(separator: "/").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard hp.count == 2, hp[0] > 0, hp[0] <= hp[1] else { return nil }
        let build: DetectedLoadout.Build
        switch hp[1] {
        case 150, 175: build = .light
        case 250: build = .medium
        case 325, 350: build = .heavy
        default: return nil
        }
        let weapons: [DetectedLoadout.Build: [String: String]] = [
            .light: ["XP54": "XP-54", "M11": "M11", "LH1": "LH1", "M26MATTER": "M26 Matter"],
            .medium: ["MODEL1887": "Model 1887", "AKM": "AKM", "FCAR": "FCAR", "FAMAS": "FAMAS",
                      "PIKE556": "Pike-556", "CHIMERAXB": "Chimera-XB"],
            // On bright controller HUD frames the first stroke of LEWIS can disappear.
            .heavy: ["LEWISGUN": "Lewis Gun", "EWISGUN": "Lewis Gun", "KS23": "KS-23", "M60": "M60", "SA1216": "SA1216"],
        ]
        let matches = Set(equipment.lines.filter { $0.confidence >= 0.8 }.compactMap { line in
            weapons[build]?[line.text.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }]
        })
        return DetectedLoadout(build: build, weapon: matches.count == 1 ? matches.first : nil)
    }

    private static func isSpectatorFooter(_ words: [String]) -> Bool {
        words.contains("RESPAWN") || words.joined().contains("RESPAWNAVAILABLE")
    }

    private static func spectatorPlayer(_ reading: HUDReading) -> String? {
        let name = reading.lines.filter { $0.confidence >= 0.65 && $0.x >= 0.15 }.max { $0.x < $1.x }
        return name.flatMap { handle(in: $0.text) }
    }

    public static func firstPersonPlayer(_ reading: HUDReading) -> String? {
        guard let health = healthLine(reading) else { return nil }
        let names = reading.lines.filter {
            $0.confidence >= 0.65 && $0.x < 0.55 && (0.21...0.54).contains($0.y - health.y)
        }
        return names.max { $0.x < $1.x }.flatMap { handle(in: $0.text) }
    }

    private static func healthLine(_ reading: HUDReading) -> HUDTextLine? {
        reading.lines.filter {
            $0.confidence >= 0.65 && $0.x < 0.35 &&
                $0.text.range(of: #"^\s*[0-9]{1,3}\s*/\s*[0-9]{2,3}\s*$"#, options: .regularExpression) != nil
        }.max { $0.y < $1.y }
    }

    private static func handle(in text: String) -> String? {
        guard let last = text.split(whereSeparator: \.isWhitespace).last, (3...24).contains(last.count),
              last.contains(where: \.isLetter),
              last.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }),
              !(last.hasPrefix("-") || last.hasSuffix("-")),
              !["RESPAWN", "REVIVE", "PREV", "NEXT", "Spectating"].contains(where: { last.caseInsensitiveCompare($0) == .orderedSame }) else { return nil }
        return String(last)
    }

    private mutating func observeCash(_ amount: Int, at time: Double) {
        teamCash.observe(amount, at: time)
        if balance?.amount == amount {
            balance?.timestamp = time
            return
        }
        guard teamCash.confirmed(at: time) == amount else { return }
        if let previous = balance, amount != previous.amount, time - previous.timestamp <= 5 {
            let increase = amount - previous.amount
            cashChange = increase >= 1_000 ? (increase, time) : nil
            // The scoreboard often changes one read after the banner appears.
            if let cashChange, let nearby = completed.indices.reversed().first(where: {
                completed[$0].kind.isObjective && completed[$0].cashGain == nil &&
                    (0...3).contains(time - completed[$0].firstSeen)
            }) {
                completed[nearby].cashGain = cashChange.amount
                completed[nearby].cashGainObservedAt = cashChange.timestamp
            }
        }
        balance = (amount, time)
    }

    private func cashNear(_ time: Double) -> (amount: Int, timestamp: Double)? {
        guard let change = cashChange, abs(change.timestamp - time) <= 3 else { return nil }
        return change
    }

    // The round clock is centered under the compass in the inspected 720p and 1080p recordings.
    // Its position is independent of the objective marker and the red respawn footer.
    public static let roundClockRegion = HUDRegion(id: "round-clock", x: 0.465, y: 0.040, width: 0.07, height: 0.043)

    public static func roundClockSeconds(_ text: String) -> Int? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: #"^[0-9]{1,2}:[0-5][0-9]$"#, options: .regularExpression) != nil else { return nil }
        let parts = value.split(separator: ":").compactMap { Int($0) }
        return parts[0] * 60 + parts[1]
    }

    public static func confirmedRoundClock(
        before: (time: Double, seconds: Int)?, at anchor: (time: Double, seconds: Int),
        after: (time: Double, seconds: Int)?
    ) -> Int? {
        let readings = [before, anchor, after].compactMap { $0 }
        guard readings.count >= 2 else { return nil }
        for (earlier, later) in zip(readings, readings.dropFirst()) {
            let elapsed = later.time - earlier.time
            let drop = earlier.seconds - later.seconds
            guard elapsed > 0.2, elapsed < 1.1, drop >= 0, Double(drop) <= ceil(elapsed) else { return nil }
        }
        if let before, let after, after.time - before.time > 1.25,
           before.seconds > 0, before.seconds == after.seconds { return nil }
        return anchor.seconds
    }

    /// A rough OCR match schedules a precise reread. Candidate labels always come from the precise pass.
    public static func needsPreciseRead(_ text: String, regionID: String) -> Bool {
        let words: [String]
        switch regionID {
        case center: words = ["ELIMINATED", "ASSIST", "TEAMWIPE", "CASHOUTCOMPLETE", "CASHOUTSTOLEN",
                              "STOPPEDASTEAL", "STEALSTOPPED", "STOLECASHOUT", "REVIVE"]
        case death: words = ["ELIMINATEDBY"]
        case spectator: words = ["RESPAWN"]
        default: return true
        }
        let letters = Array(text.uppercased().utf8.filter { (65...90).contains($0) }.prefix(20))
        return words.contains { word in
            let tolerance = word.count > 8 ? 3 : 2
            return nearPrefix(letters, target: Array(word.utf8), tolerance: tolerance)
        }
    }

    private static func nearPrefix(_ text: [UInt8], target: [UInt8], tolerance: Int) -> Bool {
        let lower = target.count - tolerance
        let upper = min(text.count, target.count + tolerance)
        guard upper >= lower else { return false }
        var previous = Array(0...upper)
        var current = previous
        for (index, letter) in target.enumerated() {
            current[0] = index + 1
            for column in 1...upper {
                let replacement = text[column - 1] == letter ? 0 : 1
                current[column] = min(previous[column] + 1, current[column - 1] + 1, previous[column - 1] + replacement)
            }
            swap(&previous, &current)
        }
        return previous[lower...upper].contains { $0 <= tolerance }
    }
}

private struct RepeatedReading<Value: Equatable & Sendable>: Sendable {
    private var value: Value?
    private var timestamp = -Double.infinity
    private var count = 0

    mutating func observe(_ reading: Value, at time: Double) {
        count = reading == value && time - timestamp <= 2.1 ? min(count + 1, 2) : 1
        value = reading
        timestamp = time
    }

    func confirmed(at time: Double) -> Value? {
        count >= 2 && time - timestamp <= 2.1 ? value : nil
    }
}
