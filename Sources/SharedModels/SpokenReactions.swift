import Foundation

/// One phrase from the on-device transcript, in seconds from the start of the recording.
public struct SpokenPhrase: Codable, Sendable, Equatable {
    public let start: Double
    public let end: Double
    public let text: String
    public let confidence: Double

    public init(start: Double, end: Double, text: String, confidence: Double = 1) {
        self.start = start; self.end = end; self.text = text; self.confidence = confidence
    }
}

/// Only timings and broad evidence survive the local speech pass. Never persist the words.
public struct DialogueContext: Codable, Sendable, Equatable {
    public enum Topic: String, Codable, Sendable { case conversation, voiceEffect, banter, response }
    public let reactionTime: Double
    public let start: Double
    public let end: Double
    public let topic: Topic

    /// Join nearby turns around a reaction. A high transcription confidence alone cannot identify a speaker.
    public static func around(_ laugh: VoiceReaction, in phrases: [SpokenPhrase]) -> Self? {
        guard laugh.kind == .laughter else { return nil }
        return conversation(around: laugh, in: phrases)
    }

    public static func conversation(around reaction: VoiceReaction, in phrases: [SpokenPhrase]) -> Self? {
        let time = reaction.time
        let lines = phrases.filter {
            $0.start.isFinite && $0.end.isFinite && $0.end > $0.start && $0.confidence >= 0.35 &&
            $0.start >= time - 30 && $0.start <= time + 8 && !$0.text.isEmpty
        }.sorted { $0.start < $1.start }
        let before = lines.filter { $0.start <= time }
        let after = lines.filter { $0.start > time }
        var lead: [SpokenPhrase] = []
        var cursor = time
        for line in before.reversed() {
            if cursor - line.end > (lead.isEmpty ? 8 : 3.5) || isBroadcast(line.text) { break }
            lead.insert(line, at: 0)
            cursor = line.start
        }
        var reply: [SpokenPhrase] = []
        cursor = time
        for line in after {
            if line.start - cursor > (reply.isEmpty ? 5 : 3.5) || isBroadcast(line.text) { break }
            reply.append(line)
            cursor = line.end
        }
        let reliable = (lead + reply).filter { $0.confidence >= 0.45 }
        let words = reliable.map { $0.text.lowercased() }.joined(separator: " ")
        let topic: Topic
        if reaction.kind == .raisedVoice {
            // A shout alone is weak evidence. Require an earlier intelligible turn.
            guard lead.contains(where: { $0.end <= time - 1 && $0.confidence >= 0.5 && $0.text.split(separator: " ").count >= 3 }) else { return nil }
            topic = .conversation
        } else if words.contains("voice changer") || words.contains("voice filter") { topic = .voiceEffect }
        else if words.contains("just joking") || words.contains("just kidding") { topic = .banter }
        else if lead.contains(where: { $0.confidence >= 0.5 && $0.text.split(separator: " ").count >= 3 }) {
            topic = .conversation
        } else if reply.contains(where: { $0.confidence >= 0.6 && $0.text.split(separator: " ").count >= 3 }) {
            topic = .response
        } else { return nil }
        return Self(reactionTime: time, start: min(time, lead.first?.start ?? time),
                    end: min(time + 9, max(time, reply.last?.end ?? time)), topic: topic)
    }

    private static func isBroadcast(_ text: String) -> Bool {
        let value = text.lowercased()
        return ["scotty", "the powerhouses", "the boundless", "the tough shells", "viewers,",
                "in the arena", "of the match", "the live wires", "the agents are coming"].contains { value.contains($0) }
    }
}

/// Wording that shows a complaint or regret. Swearing alone never counts, because friends also swear when they are
/// surprised, happy or joking. The transcript cannot tell who spoke, and the game's announcer is in it too.
public enum FrustrationWording: String, Codable, Sendable, Equatable {
    case regret, complaint

    public init?(_ text: String) {
        let text = text.lowercased().replacingOccurrences(of: "’", with: "'")
        func matches(_ patterns: [String]) -> Bool {
            patterns.contains { text.range(of: $0, options: .regularExpression) != nil }
        }
        if matches(Self.regretPatterns) { self = .regret }
        else if matches(Self.complaintPatterns) { self = .complaint }
        else { return nil }
    }

    private static let swear = #"(?:(?:fuck|shit|damn)\w* )?"#
    private static let adverb = #"(?:(?:probably|really|definitely|honestly|just|never|fucking) )*"#
    private static let regretPatterns = [
        // Regret is about what someone did, so "it should have been" does not count. The subject is often dropped.
        #"(?:\b(?:i|we|you|he|she|they) |(?:^|[,.!?] ?|\bfuck |\bshit |\bdamn ))\#(adverb)should(?:n't| not)? ?(?:have|'ve) (?!to\b)"#,
        #"\bmy (?:bad|fault)\b"#,
        #"\bwhy (?:did|would|do) i\b"#,
        #"\bi (?:messed|fucked|screwed) (?:that |it |this )?up\b"#,
        #"\bhow did i (?:do|miss|die|lose)\b"#,
        #"\b(?:i'm|i am|i was) (?:so |such an? |fucking )*(?:stupid|dumb|useless|terrible|idiot)\b"#,
    ]
    private static let complaintPatterns = [
        #"\bhow (?:am i|is (?:that|he|she|it)|did (?:he|she|they|that)|does (?:he|she|that)|are they|the fuck)\b"#,
        #"\bwhy (?:does|is|are|did) (?:that|this|it|he|she|they)\b.*\b(?:fuck|shit|damn)"#,
        #"\b(?:can't|cannot) (?:even )?make this (?:shit |stuff )?up\b"#,
        #"\b(?:so|that's|this is|it's) \#(swear)(?:unfair|cheap|annoying|ridiculous|bullshit|broken|buggy)\b"#,
        #"\b(?:i hate|sick of (?:this|that|it|him|her|them|these)|pisse[sd] me off)\b"#,
        #"\bthere's \#(swear)(?:three|four|five|six|so many)\b"#,
        #"\bfuck off,? (?:you|he|she|they|that)\b"#,
        #"\bfor fuck'?s?'? sake,? (?:you|he|she|they|that|it|there)\b"#,
    ]
}

extension HUDCue {
    /// Turn transcript phrases into frustrated moments. The wording is not stored, because it is private conversation
    /// and reports can be shared with a parent Mac.
    public static func frustration(in phrases: [SpokenPhrase]) -> [HUDCue] {
        let phrases = phrases.filter { $0.end > $0.start && $0.confidence.isFinite }.sorted { $0.start < $1.start }
        var moments: [HUDCue] = []
        var regret = false
        for index in phrases.indices {
            var phrase = phrases[index]
            var wording = FrustrationWording(phrase.text)
            // The recognizer often splits one sentence in two.
            if wording == nil, phrases.indices.contains(index + 1), phrases[index + 1].start - phrase.end < 1.5,
               FrustrationWording(phrases[index + 1].text) == nil {
                let next = phrases[index + 1]
                let sentence = phrase.text.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) + " " + next.text
                wording = FrustrationWording(sentence)
                phrase = SpokenPhrase(start: phrase.start, end: next.end, text: sentence,
                                      confidence: min(phrase.confidence, next.confidence))
            }
            guard let wording else { continue }
            let joins = moments.last.map { phrase.start - $0.lastSeen <= 6 } ?? false
            regret = joins ? regret || wording == .regret : wording == .regret
            var cue = joins ? moments.removeLast() : HUDCue(kind: .frustration, timestamp: phrase.start, evidence: "",
                                                            ocrConfidence: min(1, max(0, phrase.confidence)))
            cue.evidence = "\(regret ? "Regret" : "A complaint") heard in the recording audio (experimental)"
            cue.lastSeen = max(cue.lastSeen, phrase.end)
            cue.samples = joins ? cue.samples + 1 : 1
            moments.append(cue)
        }
        return moments
    }
}
