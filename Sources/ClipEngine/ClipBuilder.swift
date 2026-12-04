import Foundation
import SharedModels
import EventEngine

public enum ClipBuilder {
    public static func build(events: [GameplayEvent], duration: Double, preferences p: ClippingPreferences = .init()) throws -> [VirtualClip] {
        try p.validate(); guard duration.isFinite, duration > 0 else { throw PlatformError.invalid("Invalid source duration") }
        var seen = Set<UUID>()
        let valid = events.filter { $0.timestamp.isFinite && (0...duration).contains($0.timestamp) && (0...1).contains($0.confidence) && $0.confidence >= p.minimumConfidence && seen.insert($0.id).inserted }.sorted { $0.timestamp < $1.timestamp }
        var groups: [[GameplayEvent]] = []
        for event in valid {
            if let last = groups.last?.last, event.timestamp - last.timestamp <= max(p.groupingInterval, p.before + p.after), event.timestamp - groups.last!.first!.timestamp + p.before + p.after <= p.maximumDuration { groups[groups.count - 1].append(event) }
            else { groups.append([event]) }
        }
        let clips: [VirtualClip] = groups.compactMap { group in
            let score = HighlightScoring.score(group, preferences: p)
            guard score >= p.minimumScore else { return nil }
            var start = max(0, group.first!.timestamp - p.before)
            var end = min(duration, group.last!.timestamp + p.after)
            if end - start < p.minimumDuration { start = max(0, min(start, duration - p.minimumDuration)); end = min(duration, max(end, start + p.minimumDuration)) }
            end = min(end, start + p.maximumDuration)
            return VirtualClip(start: start, end: end, score: score, events: group)
        }
        return Array(clips.sorted { $0.score > $1.score }.prefix(p.maximumHighlights)).sorted { $0.start < $1.start }
    }
    public static func canDeleteSource(retainedVirtualClips: Int, validatedIndependentReplacements: Int) -> Bool { retainedVirtualClips == 0 || validatedIndependentReplacements >= retainedVirtualClips }
}
