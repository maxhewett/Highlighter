import AVFoundation
import Foundation
import VideoEngine
import VisionEngine
import GamePluginKit
import SharedModels

@main struct MediaAnalyzer {
    static func main() async {
        do {
            let arguments = Array(CommandLine.arguments.dropFirst())
            if arguments == ["--capabilities"] { try emit(HardwareCapabilities.current()); return }
            if arguments.isEmpty || arguments.contains("--help") {
                print("""
                Usage: media-analyzer <video-path> [--fps rate] [--profile profile.json] [--output timeline.json]
                       media-analyzer <video-path> --reel [--fps rate] [--range start:end] [--output cues.json]
                       media-analyzer <video-path> --dialogue --range start:end
                       media-analyzer <video-path> --laughter [--range start:end] [--output laughter.json]
                       media-analyzer <video-path> --frustration [--range start:end] [--output frustration.json]
                       media-analyzer --capabilities
                --reel emits the experimental HUD cues used by the server. Times are source-relative seconds.
                --dialogue prints private, on-device speech recognition for up to 60 seconds.
                --laughter emits classifier windows for the first audio track and the laughs built from them.
                --frustration emits the on-device transcript of that track and the complaints and regret found in it.
                """); return
            }
            let source = arguments[0]
            var rate: Double?
            var profile: HUDProfile?
            var range: ScanRange?
            var destination: String?
            var reel = false
            var dialogue = false
            var laughter = false
            var frustration = false
            var index = 1
            while index < arguments.count {
                if arguments[index] == "--reel" { reel = true; index += 1; continue }
                if arguments[index] == "--dialogue" { dialogue = true; index += 1; continue }
                if arguments[index] == "--laughter" { laughter = true; index += 1; continue }
                if arguments[index] == "--frustration" { frustration = true; index += 1; continue }
                guard index + 1 < arguments.count else { throw PlatformError.invalid("Missing value for \(arguments[index])") }
                let value = arguments[index + 1]
                switch arguments[index] {
                case "--fps": guard let parsed = Double(value) else { throw PlatformError.invalid("Invalid fps") }; rate = parsed
                case "--profile": profile = try JSONCoding.decoder().decode(HUDProfile.self, from: Data(contentsOf: URL(fileURLWithPath: value)))
                case "--range":
                    let bounds = value.split(separator: ":", omittingEmptySubsequences: false)
                    guard bounds.count == 2, let start = Double(bounds[0]), let end = Double(bounds[1]) else {
                        throw PlatformError.invalid("Supply the range as start:end in seconds.")
                    }
                    range = ScanRange(start: start, end: end)
                case "--output": destination = value
                default: throw PlatformError.invalid("Unknown option \(arguments[index])")
                }
                index += 2
            }
            let encoder = JSONCoding.encoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let sourceURL = URL(fileURLWithPath: source)
            if dialogue {
                guard !reel, !laughter, !frustration, rate == nil, profile == nil, destination == nil, let range,
                      range.start.isFinite, range.end.isFinite, range.start >= 0,
                      range.duration > 0, range.duration <= 60 else {
                    throw PlatformError.invalid("Use --dialogue with a source range of up to 60 seconds.")
                }
                try emit(await VoiceTranscriber.phrases(source: sourceURL, within: range))
                return
            }
            let data: Data
            if laughter || frustration {
                guard laughter != frustration, !reel, profile == nil, rate == nil else {
                    throw PlatformError.invalid("--laughter and --frustration accept only --range and --output.")
                }
                let duration = try await AVURLAsset(url: sourceURL).load(.duration).seconds
                let checked = try (range ?? ScanRange(start: 0, end: duration)).validated(for: duration)
                if frustration {
                    let phrases = try await VoiceTranscriber.phrases(source: sourceURL, within: checked)
                    data = try encoder.encode(FrustrationReport(range: checked, moments: HUDCue.frustration(in: phrases), phrases: phrases))
                } else {
                    let windows = try await LaughterDetector.windows(source: sourceURL, within: checked)
                    data = try encoder.encode(LaughterReport(range: checked, laughs: HUDCue.laughter(in: windows),
                                                             windows: windows.filter { $0.confidence >= 0.1 }))
                }
            } else if reel {
                guard profile == nil else { throw PlatformError.invalid("--reel uses the built-in HUD preset.") }
                let result = try await FrameAnalyzer.analyzeFinals(url: sourceURL, range: range, rate: rate ?? 2.5, maxObservations: 20_000)
                data = try encoder.encode(ScoutReport(
                    detectorVersion: TheFinalsHUDTracker.profile.version, timeline: result.timeline,
                    range: result.range, cues: result.cues
                ))
            } else {
                guard range == nil else { throw PlatformError.invalid("--range requires --reel, --dialogue, --laughter or --frustration.") }
                data = try await encoder.encode(FrameAnalyzer.analyze(url: sourceURL, rate: rate ?? 3, profile: profile ?? HUDProfile()))
            }
            if let destination { try data.write(to: URL(fileURLWithPath: destination), options: .atomic) } else { FileHandle.standardOutput.write(data); print("") }
        } catch { FileHandle.standardError.write(Data(("media-analyzer: \(error.localizedDescription)\n").utf8)); exit(1) }
    }
    static func emit<T: Encodable>(_ value: T) throws { let e = JSONCoding.encoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; FileHandle.standardOutput.write(try e.encode(value)); print("") }
}

private struct LaughterReport: Codable {
    let range: ScanRange
    let laughs: [HUDCue]
    let windows: [LaughterWindow]
}

private struct FrustrationReport: Codable {
    let range: ScanRange
    let moments: [HUDCue]
    let phrases: [SpokenPhrase]
}

private struct ScoutReport: Codable {
    let detectorVersion: Int
    let timeline: AnalysisTimeline
    let range: ScanRange
    let cues: [HUDCue]
}
