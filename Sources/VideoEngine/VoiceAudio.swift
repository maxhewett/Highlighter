import AVFoundation
import SharedModels

/// Audio for voice recognition. Reads the first track, which is the one Highlighter plays and exports.
public enum VoiceAudio {
    /// Writes 16 kHz mono 32-bit float samples for the voice helper. Returns false when the recording has no audio.
    public static func write(source: URL, within range: ScanRange, to destination: URL) async throws -> Bool {
        guard let audio = try await RecordingAudio(source: source) else { return false }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw PlatformError.media("Cannot prepare audio for voice recognition.")
        }
        let file = try FileHandle(forWritingTo: destination)
        defer { try? file.close() }
        try audio.read(range, as: format(.pcmFormatFloat32, rate: 16_000)) { buffer, position in
            guard let samples = buffer.floatChannelData?[0] else { return }
            // Seeking past the end leaves silence, so later times still match the recording after a gap.
            try file.seek(toOffset: UInt64(position) * UInt64(MemoryLayout<Float>.size))
            try file.write(contentsOf: Data(bytes: samples, count: Int(buffer.frameLength) * MemoryLayout<Float>.size))
        }
        return true
    }

    /// A short WAV cut from the recording. Nothing is saved.
    public static func clip(source: URL, range: ScanRange) async throws -> Data {
        guard let audio = try await RecordingAudio(source: source) else {
            throw PlatformError.media("This recording has no audio.")
        }
        let rate = 24_000
        var samples = Data()
        try audio.read(range, as: format(.pcmFormatInt16, rate: Double(rate))) { buffer, _ in
            guard let data = buffer.int16ChannelData?[0] else { return }
            samples.append(Data(bytes: data, count: Int(buffer.frameLength) * 2))
        }
        var wav = Data()
        func append(_ text: String) { wav.append(contentsOf: text.utf8) }
        func append<Value: FixedWidthInteger>(_ value: Value) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
        append("RIFF"); append(UInt32(36 + samples.count)); append("WAVEfmt "); append(UInt32(16))
        append(UInt16(1)); append(UInt16(1)); append(UInt32(rate)); append(UInt32(rate * 2)); append(UInt16(2)); append(UInt16(16))
        append("data"); append(UInt32(samples.count))
        return wav + samples
    }

    private static func format(_ format: AVAudioCommonFormat, rate: Double) throws -> AVAudioFormat {
        guard let format = AVAudioFormat(commonFormat: format, sampleRate: rate, channels: 1, interleaved: true) else {
            throw PlatformError.media("Cannot prepare audio for voice recognition.")
        }
        return format
    }
}
