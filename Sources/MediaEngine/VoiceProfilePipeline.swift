import CryptoKit
import Foundation
import SharedModels
import StorageEngine
import VideoEngine

/// The voice models, downloaded once from a pinned public release. Recordings and voiceprints stay on this Mac.
public struct VoiceModel: Sendable {
    struct File { let path: String; let size: Int; let digest: String }

    static let revision = "556fc52a13327837688f02289457cded017802e9"
    private static let source = URL(string: "https://huggingface.co/argmaxinc/speakerkit-coreml/resolve/\(revision)/")!
    private let directory: URL

    public init(storage: URL) { directory = storage.appendingPathComponent("Speech/SpeakerKit", isDirectory: true) }

    /// Every file is checked against its digest before the receipt is written.
    public var isInstalled: Bool {
        (try? String(contentsOf: directory.appendingPathComponent(".receipt"), encoding: .utf8)) == Self.revision &&
        Self.files.allSatisfy { FileManager.default.isReadableFile(atPath: directory.appendingPathComponent($0.path).path) }
    }

    func install(fetch: @Sendable (URL) async throws -> Data = VoiceModel.download) async throws -> URL {
        if isInstalled { return directory }
        let manager = FileManager.default
        let parent = directory.deletingLastPathComponent()
        try manager.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staging = parent.appendingPathComponent(".install-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }
        for file in Self.files {
            try Task.checkCancellation()
            let data = try await fetch(Self.source.appendingPathComponent(file.path))
            guard data.count == file.size, SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == file.digest else {
                throw PlatformError.media("The downloaded voice model did not pass checksum verification.")
            }
            let destination = staging.appendingPathComponent(file.path)
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: destination)
        }
        try Self.revision.write(to: staging.appendingPathComponent(".receipt"), atomically: true, encoding: .utf8)
        // Only an incomplete or older copy of this download can be here.
        if manager.fileExists(atPath: directory.path) { try manager.removeItem(at: directory) }
        try manager.moveItem(at: staging, to: directory)
        return directory
    }

    @Sendable private static func download(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw PlatformError.media("The voice model could not be downloaded.")
        }
        return data
    }

    static let files: [File] = [
        .init(path: "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/analytics/coremldata.bin",
              size: 243, digest: "3e13c8f4df77ea27cbbcdd6d083c63f5e7b3f32566cc5bf223fab92d40b81b8b"),
        .init(path: "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/coremldata.bin",
              size: 327, digest: "6f6820ccf221d4cc7c107101d0ae4d716eb224e4fdffaf8f7ca36af70ae64c40"),
        .init(path: "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/metadata.json",
              size: 1_766, digest: "acc86b4a4f542d8e7eaf84fc290fe72bd8629b0ffcc16e5b1a9e13d777abd9d8"),
        .init(path: "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/model.mil",
              size: 8_128, digest: "209e641bf4d9c3868c9dc43ab8705094997917eb2df5f5d8c8fda09fed54b1d4"),
        .init(path: "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/weights/weight.bin",
              size: 199_040, digest: "a1dbbb651a0a67fcfe5334672f459df090fa960917a6ee3a5423245a7ab92ced"),
        .init(path: "speaker_clusterer/pyannote-v4/W32A32/README.txt",
              size: 98, digest: "1714fe351f449b3e0d54f9b5be5219d4168fa2a56e1ab2cae509d5c38a7af915"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/README.txt",
              size: 122, digest: "c6ac9e9755ca881df5d0493e425a1841b398f7efdfa8c5a5175914587ee45310"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/analytics/coremldata.bin",
              size: 243, digest: "ba8405dfc9b9348ade705e052888b4bdc7fb8d079ef3ff71108a5f692d0209f2"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/coremldata.bin",
              size: 370, digest: "1597d6c037ac52436b5c2e1abc47e6c68483c19eeac75267dfb8795a78ec07c5"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/metadata.json",
              size: 2_367, digest: "29ea3421161c8344f6ea95db9b472217638a869f686f2494d10e5d11f11f4cda"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/model.mil",
              size: 451_487, digest: "5eee9f6aa380aef88fee604d75c5deaa23adc83c9480cb8f6dedc72803973e77"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/weights/weight.bin",
              size: 6_661_888, digest: "a02861969f47cf3a67e3b0d276e54b3c8bc3a6e43d40d77d1cccbd57da0e5795"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/analytics/coremldata.bin",
              size: 243, digest: "ce9bef9fb3125a5401300b5c5998c5d8f211094692cae780645d3e2757410f2c"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/coremldata.bin",
              size: 330, digest: "b4ebd0b9ce5a84768672663aff426eb19f9648d4b9f74286f0e19fc753ad76ba"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/metadata.json",
              size: 1_979, digest: "789f81c17dc04d469611d253684e534565fb4a008e54c722b925f1608bf87fce"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/model.mil",
              size: 14_224, digest: "42e552ebd7efb12ea813eceb474018dd0f46168e84ad3a1c54945bfc47be7a82"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/weights/weight.bin",
              size: 2_181_696, digest: "5f2c284bd22f1f7ab76901c1c6e57f82d4ebbf057fa0b924aad057f124f77a89"),
        .init(path: "speaker_segmenter/pyannote-v3/W8A16/README.txt",
              size: 105, digest: "b84da4b3cdd7619435f45833d88cad15530a93fb99ef56ee6c4786d7f4664016"),
        .init(path: "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/analytics/coremldata.bin",
              size: 243, digest: "40637aa0cb2a073bc303c7ca9ee79da35fa81d2cad1ead180e93b134005b95de"),
        .init(path: "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/coremldata.bin",
              size: 497, digest: "6c356ed983b2a3332ce51299ca0f9747a35cb6c2a67b0ac24c69dbef3f989634"),
        .init(path: "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/metadata.json",
              size: 3_757, digest: "2fd6aaf6beb17b3758f5d0c5b2cf5feeacb0cc0c9267dbcd7536b247b1a5860e"),
        .init(path: "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/model.mil",
              size: 193_092, digest: "423c358915acab0d440c99f5162c17456936c2c02f7394b05ab226b9a34c122a"),
        .init(path: "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/weights/weight.bin",
              size: 1_520_986, digest: "75ff1725ef4e58dacf9176466ec274a8a13a6132c296d6b571fb78ddad5455c4")
    ]
}

/// Finds the voices in one recording and saves which profiles they belong to.
public struct VoiceProfilePipeline: Sendable {
    public typealias Recognizer = @Sendable (_ audio: URL, _ expectedVoices: Int?, _ directory: URL) async throws -> [DetectedVoice]

    private let store: LibraryStore
    private let storage: URL
    private let recognize: Recognizer
    private let validateSource: @Sendable (Recording) async throws -> URL

    public init(store: LibraryStore, storage: URL, recognize: Recognizer? = nil,
                validateSource: @escaping @Sendable (Recording) async throws -> URL) {
        self.store = store
        self.storage = storage
        self.validateSource = validateSource
        self.recognize = recognize ?? { audio, expectedVoices, directory in
            if let problem = Self.problem { throw PlatformError.media(problem) }
            guard let helper = Self.bundledHelper else { throw PlatformError.media("The voice helper is missing.") }
            let model = try await VoiceModel(storage: storage).install()
            let output = directory.appendingPathComponent("voices.json")
            try await LocalHelper.run(helper, [model.path, audio.path, output.path] + (expectedVoices.map { [String($0)] } ?? []),
                                      timeout: 900, task: "Voice recognition")
            return try JSONDecoder().decode([DetectedVoice].self, from: Data(contentsOf: output))
        }
    }

    static var bundledHelper: URL? { LocalHelper.bundled("highlighter-voices", folder: "VoiceFinder") }

    /// Why this Mac cannot recognize voices, or nil when it can.
    public static var problem: String? {
        #if arch(arm64)
        bundledHelper == nil ? "This copy of Highlighter was built without the voice helper." : nil
        #else
        "Recognizing voices needs a Mac with Apple silicon."
        #endif
    }

    public func process(_ job: PersistentJob) async throws {
        guard let recordingID = job.recordingID, let recording = try await store.recording(recordingID),
              recording.state == .ready, let duration = recording.metadata?.duration else {
            throw PlatformError.invalid("The recording is unavailable for voice recognition.")
        }
        guard try await store.voiceSettings().enabled else { throw CancellationError() }
        let source = try await validateSource(recording)
        let directory = storage.appendingPathComponent("temporary/voices-\(job.id.uuidString)", isDirectory: true)
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let audio = directory.appendingPathComponent("audio.f32")
        var voices: [DetectedVoice] = []
        if try await VoiceAudio.write(source: source, within: ScanRange(start: 0, end: duration), to: audio) {
            voices = try await recognize(audio, job.expectedVoices, directory)
        }
        _ = try await validateSource(recording)
        try await store.completeVoiceScan(job.id, fingerprint: recording.fingerprint, heard: voices)
    }
}
