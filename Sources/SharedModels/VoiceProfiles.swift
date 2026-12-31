import Foundation

/// A voice found in one recording. The voiceprint is a list of numbers that is close for the same person.
/// It stays in the database of the Mac that scanned the recording.
public struct DetectedVoice: Codable, Sendable, Equatable {
    public let print: [Float]
    public let segments: [ScanRange]
    public var seconds: Double { segments.reduce(0) { $0 + $1.duration } }

    public init(print: [Float], segments: [ScanRange]) {
        self.print = print
        self.segments = segments
    }
}

public struct VoiceProfile: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let number: Int
    public var name: String?
    /// The Discord member this voice was tagged with, if it was not named by hand.
    public var discord: DiscordPlayerMember?
    public var embarkID: String?
    /// One of the game's announcers. It is still recognized, so it does not come back as a new voice.
    public var ignored: Bool?

    public init(id: UUID = UUID(), number: Int, name: String? = nil) {
        self.id = id
        self.number = number
        self.name = name
    }

    /// Nil removes the name, so the voice goes back to its number.
    public static func validatedName(_ input: String?) throws -> String? {
        let name = input?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard name.count <= 40, name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw PlatformError.invalid("Use a name of up to 40 characters.")
        }
        return name.isEmpty ? nil : name
    }
}

/// Who the owner says a voice is. Several voices can be the same person.
public enum VoiceAnswer: Sendable, Equatable {
    case name(String)
    case discord(DiscordPlayerMember)
    case player(embarkID: String, member: DiscordPlayerMember?)
    /// The person another voice was already given.
    case sameAs(UUID)
    case gameAnnouncer
    case unknown
}

/// When one voice talks in a recording.
public struct RecordingVoice: Codable, Sendable, Equatable {
    public let voiceID: UUID
    public let segments: [ScanRange]
    public init(voiceID: UUID, segments: [ScanRange]) { self.voiceID = voiceID; self.segments = segments }
}

public struct VoiceSettings: Codable, Sendable, Equatable {
    public var enabled: Bool
    public init(enabled: Bool = false) { self.enabled = enabled }
}

public struct VoiceAppearance: Codable, Sendable, Equatable {
    public let recordingID: UUID
    public let seconds: Double
    public init(recordingID: UUID, seconds: Double) { self.recordingID = recordingID; self.seconds = seconds }
}

public struct VoiceSummary: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let number: Int
    public let name: String?
    public let discord: DiscordPlayerMember?
    public let embarkID: String?
    public let ignored: Bool
    public let appearances: [VoiceAppearance]
    public let samples: Int

    public init(profile: VoiceProfile, appearances: [VoiceAppearance], samples: Int) {
        id = profile.id
        number = profile.number
        name = profile.name
        discord = profile.discord
        embarkID = profile.embarkID
        ignored = profile.ignored == true
        self.appearances = appearances
        self.samples = samples
    }
}

/// Everything the WebUI shows about voices. Voiceprints are never part of it.
public struct VoiceLibrary: Codable, Sendable {
    public let enabled: Bool
    public let available: Bool
    public let detail: String?
    public let modelInstalled: Bool
    public let voices: [VoiceSummary]
    public let checkedRecordings: [UUID]
    public let uncheckedRecordings: Int
    /// Whether the last answer can still be undone.
    public let canUndo: Bool

    public init(enabled: Bool, detail: String?, modelInstalled: Bool, voices: [VoiceSummary], checkedRecordings: [UUID],
                uncheckedRecordings: Int, canUndo: Bool) {
        self.enabled = enabled
        available = detail == nil
        self.detail = detail
        self.modelInstalled = modelInstalled
        self.voices = voices
        self.checkedRecordings = checkedRecordings
        self.uncheckedRecordings = uncheckedRecordings
        self.canUndo = canUndo
    }
}

/// Discord members the owner can tag voices with. SwiftBot sends them to the instance it is paired with, and a parent
/// passes them on to its children.
public struct VoicePeople: Codable, Sendable, Equatable {
    public static let limit = 1_000

    public let checkedAt: Date
    public let members: [DiscordPlayerMember]

    public init(checkedAt: Date, members: [DiscordPlayerMember]) {
        self.checkedAt = checkedAt
        self.members = members
    }

    /// Leaves out members without a usable ID or name, and cleans up names for use as voice names.
    public init(checkedAt: Date, cleaning members: [DiscordPlayerMember]) {
        var seen = Set<String>()
        self.init(checkedAt: checkedAt, members: members.prefix(Self.limit).compactMap { member in
            let name = String(member.displayName.split {
                $0.isWhitespace || $0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            }.joined(separator: " ").prefix(40))
            guard member.id.range(of: #"^[0-9]{16,22}$"#, options: .regularExpression) != nil, !name.isEmpty,
                  seen.insert(member.id).inserted else { return nil }
            let username = member.username.flatMap { $0.range(of: #"^[a-z0-9_.]{2,32}$"#, options: .regularExpression) == nil ? nil : $0 }
            let avatar = member.avatarHash.flatMap {
                $0.range(of: #"^(a_)?[a-f0-9]{32}$"#, options: .regularExpression) == nil ? nil : $0
            }
            return DiscordPlayerMember(id: member.id, displayName: name, username: username, avatarHash: avatar)
        }.sorted { ($0.displayName.lowercased(), $0.id) < ($1.displayName.lowercased(), $1.id) })
    }
}

/// What the WebUI needs to offer Discord members, or to say why there are none yet.
public struct VoicePeopleStatus: Codable, Sendable, Equatable {
    public enum Source: String, Codable, Sendable { case swiftBot, parent }
    /// Nil until this instance is paired with SwiftBot or is a child.
    public let source: Source?
    public let members: [DiscordPlayerMember]

    public let players: [String]
    public let links: [DiscordPlayerLinks.Link]
    public var avatars: [String: Data] = [:]

    public init(source: Source?, members: [DiscordPlayerMember] = [], players: [String] = [],
                links: [DiscordPlayerLinks.Link] = []) {
        self.source = source
        self.members = members
        self.players = players
        self.links = links
    }
}

public struct SpeakingPerson: Sendable {
    public let name: String
    public let segments: [ScanRange]
    public let avatar: Data?

    public init(name: String, segments: [ScanRange], avatar: Data? = nil) {
        self.name = name
        self.segments = segments
        self.avatar = avatar
    }
}

/// A child's answer when its parent asks whether to send Discord members.
public struct VoicePeopleRequest: Codable, Sendable {
    public let wanted: Bool
    public let checkedAt: Date?

    public init(wanted: Bool, checkedAt: Date?) {
        self.wanted = wanted
        self.checkedAt = checkedAt
    }
}

public struct SwiftBotMembers: Codable, Sendable {
    public let guildID: String
    public let channelID: String
    public let members: [DiscordPlayerMember]
}

public struct VoiceSample: Sendable, Equatable {
    public let recordingID: UUID
    public let range: ScanRange

    public init(recordingID: UUID, range: ScanRange) { self.recordingID = recordingID; self.range = range }

    /// Up to three of the longest stretches of speech, from different recordings where possible.
    public static func pick(from sightings: [(recordingID: UUID, segments: [ScanRange])]) -> [VoiceSample] {
        var remaining = sightings.map { sighting in
            (sighting.recordingID, sighting.segments.filter { $0.duration >= 1.5 }.sorted { ($0.duration, $1.start) > ($1.duration, $0.start) })
        }
        var samples: [VoiceSample] = []
        while samples.count < 3, remaining.contains(where: { !$0.1.isEmpty }) {
            for index in remaining.indices where samples.count < 3 && !remaining[index].1.isEmpty {
                let segment = remaining[index].1.removeFirst()
                samples.append(VoiceSample(recordingID: remaining[index].0,
                                           range: ScanRange(start: segment.start, end: min(segment.end, segment.start + 6))))
            }
        }
        return samples
    }
}

public enum VoiceMatching {
    /// Cosine similarity that counts as the same voice. Set on seven recordings whose voices the owner confirmed: the
    /// same voice scored at least 0.74 across them and two different voices at most 0.61.
    public static let sameVoice: Float = 0.68
    /// Shorter voices are ignored, and a voice needs more speech than that to become a new profile.
    public static let minimumSeconds = 8.0
    public static let newVoiceSeconds = 15.0
    public static let expectedVoices = 1...12

    public struct Match: Sendable, Equatable {
        /// Nil for a voice that has no profile yet.
        public let profile: UUID?
        public let voice: DetectedVoice
    }

    /// Matches the voices of one recording to profiles, best match first. `known` holds each profile's voiceprint from
    /// every recording it was heard in.
    public static func match(_ heard: [DetectedVoice], to known: [UUID: [[Float]]]) -> [Match] {
        let voices = heard.map { DetectedVoice(print: unit($0.print), segments: $0.segments) }
            .filter { $0.seconds >= minimumSeconds && !$0.print.isEmpty }
        let profiles = known.map { (id: $0.key, print: average($0.value.map { ($0, 1) })) }
        let pairs = voices.indices.flatMap { index in
            profiles.map { (voice: index, profile: $0.id, score: similarity(voices[index].print, $0.print)) }
        }.filter { $0.score >= sameVoice }.sorted { ($0.score, $1.voice) > ($1.score, $0.voice) }

        var matched: [Int: UUID] = [:]
        var members: [UUID: [Int]] = [:]
        for pair in pairs where matched[pair.voice] == nil {
            // The scan heard these as separate voices. They only share a profile if they also sound like each other.
            if let first = members[pair.profile]?.first,
               similarity(voices[first].print, voices[pair.voice].print) < sameVoice { continue }
            matched[pair.voice] = pair.profile
            members[pair.profile, default: []].append(pair.voice)
        }
        let recognized = members.sorted { $0.value[0] < $1.value[0] }.map { profile, indices in
            Match(profile: profile, voice: combine(indices.map { voices[$0] }))
        }
        let new = voices.indices.filter { matched[$0] == nil && voices[$0].seconds >= newVoiceSeconds }
            .map { Match(profile: nil, voice: voices[$0]) }
        return recognized + new
    }

    /// One voice from several parts of the same recording, weighted by how long each part spoke.
    public static func combine(_ parts: [DetectedVoice]) -> DetectedVoice {
        DetectedVoice(print: average(parts.map { (unit($0.print), Float($0.seconds)) }),
                      segments: parts.flatMap(\.segments).sorted { $0.start < $1.start })
    }

    /// Zero for voiceprints from different models, which cannot be compared.
    static func similarity(_ a: [Float], _ b: [Float]) -> Float {
        a.count == b.count ? zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } : 0
    }

    private static func average(_ prints: [(print: [Float], weight: Float)]) -> [Float] {
        guard let size = prints.first?.print.count else { return [] }
        var sum = [Float](repeating: 0, count: size)
        for (print, weight) in prints where print.count == size {
            for index in sum.indices { sum[index] += print[index] * weight }
        }
        return unit(sum)
    }

    private static func unit(_ print: [Float]) -> [Float] {
        let length = print.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return length.isFinite && length > 0 ? print.map { $0 / length } : []
    }
}
