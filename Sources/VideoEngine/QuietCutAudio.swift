import AVFoundation
import Foundation
import SharedModels

/// Looks for a short relative lull in the original audio after the protected action.
public enum QuietCutAudio {
    private static let bucketSeconds = 0.25

    public static func cuts(source: URL, windows: [ScanRange?], preferred: [Double]) async throws -> [Double?] {
        try await cuts(source: source, windows: windows, preferred: preferred, choose: quietTime)
    }

    public static func leadingCuts(source: URL, windows: [ScanRange?], preferred: [Double]) async throws -> [Double?] {
        try await cuts(source: source, windows: windows, preferred: preferred, choose: leadingTime)
    }

    private static func cuts(source: URL, windows: [ScanRange?], preferred: [Double],
                             choose: @escaping @Sendable (ScanRange, [Double?], Double) -> Double?) async throws -> [Double?] {
        let unchanged = Array<Double?>(repeating: nil, count: windows.count)
        guard windows.contains(where: { $0 != nil }), windows.count == preferred.count else { return unchanged }
        let asset = AVURLAsset(url: source)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else {
            try Task.checkCancellation()
            return unchanged
        }
        let task = Task.detached(priority: .utility) {
            try zip(windows, preferred).map { window, target -> Double? in
                try Task.checkCancellation()
                guard let window else { return nil }
                do {
                    let energy = try buckets(in: window, asset: asset, track: track)
                    return choose(window, energy, target)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    return nil
                }
            }
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private static func buckets(in window: ScanRange, asset: AVAsset, track: AVAssetTrack) throws -> [Double?] {
        let reader = try AVAssetReader(asset: asset)
        let audio = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(audio) else { return [] }
        audio.alwaysCopiesSampleData = false
        reader.add(audio)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: window.start, preferredTimescale: 60_000),
                                       end: CMTime(seconds: window.end, preferredTimescale: 60_000))
        guard reader.startReading() else { return [] }
        defer { reader.cancelReading() }
        let count = Int(ceil(window.duration / bucketSeconds))
        var energies = Array(repeating: 0.0, count: count)
        var sizes = Array(repeating: 0, count: count)
        while let sample = audio.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let timestamp = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard timestamp.isFinite, timestamp >= window.start, timestamp < window.end,
                  let buffer = CMSampleBufferGetDataBuffer(sample) else { continue }
            let bytes = CMBlockBufferGetDataLength(buffer)
            guard bytes >= 2, bytes.isMultiple(of: 2) else { continue }
            var pcm = Array(repeating: Int16(0), count: bytes / 2)
            let copied = pcm.withUnsafeMutableBytes { raw in
                CMBlockBufferCopyDataBytes(buffer, atOffset: 0, dataLength: bytes, destination: raw.baseAddress!)
            }
            guard copied == noErr else { continue }
            let index = min(count - 1, Int((timestamp - window.start) / bucketSeconds))
            energies[index] += pcm.reduce(0.0) { total, value in
                let sample = Double(value) / 32768.0
                return total + sample * sample
            }
            sizes[index] += pcm.count
        }
        guard reader.status == .completed else { return [] }
        return zip(energies, sizes).map { energy, samples in samples > 0 ? energy / Double(samples) : nil }
    }

    static func quietTime(in window: ScanRange, energy: [Double?], preferred: Double) -> Double? {
        let present = energy.compactMap { $0 }.sorted()
        guard present.count >= 4, let median = present.dropFirst(present.count / 2).first,
              median > 0.000_001, energy.count >= 3 else { return nil }
        var candidates: [(time: Double, energy: Double)] = []
        for index in 1..<(energy.count - 1) {
            guard let before = energy[index - 1], let center = energy[index], let after = energy[index + 1],
                  max(before, center, after) <= median * 0.45 else { continue }
            let time = window.start + (Double(index) + 0.5) * bucketSeconds
            guard time <= window.end else { continue }
            candidates.append((time, (before + center + after) / 3))
        }
        // Among sustained lulls, favour the edit's original pacing.
        return candidates.min {
            let left = abs($0.time - preferred), right = abs($1.time - preferred)
            return left != right ? left < right : $0.energy < $1.energy
        }?.time
    }

    static func leadingTime(in window: ScanRange, energy: [Double?], preferred: Double) -> Double? {
        // A quiet half-second followed by sustained louder audio suggests a useful lead-in.
        // This detects a change in the soundtrack, without identifying its source.
        guard energy.count >= 5 else { return nil }
        return (2...(energy.count - 3)).reversed().compactMap { index -> Double? in
            let cut = window.start + Double(index - 1) * bucketSeconds
            guard cut < preferred, preferred - cut >= 0.35,
                  let first = energy[index - 2], let second = energy[index - 1],
                  let a = energy[index], let b = energy[index + 1], let c = energy[index + 2],
                  min(a, b, c) >= max(0.000_001, 3 * max(first, second)) else { return nil }
            return cut
        }.first
    }
}
