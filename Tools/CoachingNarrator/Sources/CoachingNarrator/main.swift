import AVFoundation
import Foundation
import KokoroCoreML

/// A local batch renderer. Keeping Core ML in a subprocess also bounds its lifetime.
struct NarrationLine: Decodable {
    let name: String
    let text: String
}

guard CommandLine.arguments.count == 4 else { throw CocoaError(.fileReadInvalidFileName) }
let model = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let script = URL(fileURLWithPath: CommandLine.arguments[2])
let destination = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
let lines = try JSONDecoder().decode([NarrationLine].self, from: Data(contentsOf: script))
guard (1...10).contains(lines.count), Set(lines.map(\.name)).count == lines.count,
      lines.allSatisfy({ $0.name.range(of: #"^chapter-[0-9]{1,2}$"#, options: .regularExpression) != nil &&
          (1...4_000).contains($0.text.utf8.count) }) else { throw CocoaError(.fileReadCorruptFile) }
let engine = try KokoroEngine(modelDirectory: model)
guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(KokoroEngine.sampleRate), channels: 1) else {
    throw CocoaError(.fileWriteUnknown)
}
for line in lines {
    let result = try engine.synthesize(text: line.text, voice: "af_heart", speed: 0.92)
    guard !result.samples.isEmpty, result.samples.count <= KokoroEngine.sampleRate * 240,
          result.samples.allSatisfy(\.isFinite),
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(result.samples.count)),
          let channel = buffer.floatChannelData?[0] else { throw CocoaError(.fileWriteUnknown) }
    buffer.frameLength = AVAudioFrameCount(result.samples.count)
    let peak = max(0.001, result.samples.map { abs($0) }.max() ?? 0)
    let scale = min(3, 0.88 / peak)
    for index in result.samples.indices { channel[index] = result.samples[index] * scale }
    let file = try AVAudioFile(forWriting: destination.appendingPathComponent(line.name + ".wav"),
        settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Double(KokoroEngine.sampleRate),
                   AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16], commonFormat: .pcmFormatFloat32, interleaved: false)
    try file.write(from: buffer)
}
