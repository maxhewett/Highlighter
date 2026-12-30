import Foundation
import SpeakerKit

/// Finds the separate voices in one recording. Running in its own process returns the models' memory when it exits.
/// Usage: highlighter-voices <model folder> <16 kHz mono float samples> <output.json> [number of voices]
struct Span: Encodable { let start: Float; let end: Float }
struct Voice: Encodable { let print: [Float]; let segments: [Span] }

let arguments = Array(CommandLine.arguments.dropFirst())
let expected = arguments.count == 4 ? Int(arguments[3]) : nil
guard arguments.count == 3 || expected.map({ (1...12).contains($0) }) == true else { throw CocoaError(.fileReadInvalidFileName) }
let samples = try Data(contentsOf: URL(fileURLWithPath: arguments[1]), options: .mappedIfSafe)
    .withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
let kit = try await SpeakerKit(PyannoteConfig(modelFolder: arguments[0], download: false, load: true, verbose: false))
let result = try await kit.diarize(audioArray: samples, options: PyannoteDiarizationOptions(
    numberOfSpeakers: expected, centroidSource: .trainableOnly))
var spans: [Int: [Span]] = [:]
for segment in result.segments {
    if let id = segment.speaker.speakerId { spans[id, default: []].append(Span(start: segment.startTime, end: segment.endTime)) }
}
let voices = spans.sorted { $0.key < $1.key }.compactMap { id, segments in
    result.speakerCentroidEmbeddings[id].map { Voice(print: $0, segments: segments) }
}
try JSONEncoder().encode(voices).write(to: URL(fileURLWithPath: arguments[2]), options: .atomic)
