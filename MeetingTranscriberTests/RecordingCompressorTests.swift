import AVFoundation
import XCTest
@testable import MeetingTranscriber

final class RecordingCompressorTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RecordingCompressorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testCompressedNameOnlyForWAV() {
        XCTAssertEqual(RecordingCompressor.compressedName(for: "2026-01-02_090000.voice.wav"),
                       "2026-01-02_090000.voice.m4a")
        XCTAssertEqual(RecordingCompressor.compressedName(for: "import_1_call.WAV"), "import_1_call.m4a")
        XCTAssertNil(RecordingCompressor.compressedName(for: "2026-01-02_090000.voice.m4a"))
    }

    func testCompressesBothStemsKeepingLengthAndShrinkingSize() throws {
        try makeTone("2026-01-02_090000.voice.wav", seconds: 30)
        try makeTone("2026-01-02_090000.system.wav", seconds: 30)

        let result = try XCTUnwrap(RecordingCompressor.compress(
            voiceFileName: "2026-01-02_090000.voice.wav", in: dir))

        XCTAssertEqual(result.voiceFileName, "2026-01-02_090000.voice.m4a")
        XCTAssertEqual(result.created.map(\.lastPathComponent),
                       ["2026-01-02_090000.voice.m4a", "2026-01-02_090000.system.m4a"])
        for (wav, m4a) in zip(result.originals, result.created) {
            let original = try AVAudioFile(forReading: wav)
            let copy = try AVAudioFile(forReading: m4a)
            XCTAssertEqual(copy.fileFormat.sampleRate, 16_000)
            XCTAssertEqual(Double(copy.length), Double(original.length), accuracy: 16_000 * 0.1)
            XCTAssertLessThan(try size(m4a), try size(wav) / 4)
        }
        // Nothing is removed until the caller commits.
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.originals[0].path))
        result.removeOriginals()
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.originals[0].path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.originals[1].path))
    }

    func testImportedFileHasNoSystemStemAndDiscardRemovesCopies() throws {
        try makeTone("import_1790000000_call.wav", seconds: 2)
        let result = try XCTUnwrap(RecordingCompressor.compress(
            voiceFileName: "import_1790000000_call.wav", in: dir))
        XCTAssertEqual(result.created.map(\.lastPathComponent), ["import_1790000000_call.m4a"])
        result.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.created[0].path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.originals[0].path))
    }

    func testSkipsAlreadyCompressedOrMissing() throws {
        XCTAssertNil(try RecordingCompressor.compress(voiceFileName: "x.voice.m4a", in: dir))
        XCTAssertNil(try RecordingCompressor.compress(voiceFileName: "missing.voice.wav", in: dir))
    }

    func testCompressedStemDecodesBackToWAVForEngines() throws {
        try makeTone("a.voice.wav", seconds: 3)
        let result = try XCTUnwrap(RecordingCompressor.compress(voiceFileName: "a.voice.wav", in: dir))

        let passthrough = try AudioMixdown.wavForProcessing(result.originals[0])
        XCTAssertFalse(passthrough.isTemporary)

        let decoded = try AudioMixdown.wavForProcessing(result.created[0])
        defer { try? FileManager.default.removeItem(at: decoded.url) }
        XCTAssertTrue(decoded.isTemporary)
        XCTAssertEqual(decoded.url.pathExtension, "wav")
        let samples = try AudioMixdown.loadSamples(from: decoded.url)
        XCTAssertEqual(Double(samples.count), 3 * 16_000, accuracy: 16_000 * 0.1)
        XCTAssertGreaterThan(samples.map(abs).max() ?? 0, 0.1)
    }

    func testRecordingFilesListsEveryFormatOfARecording() throws {
        for name in ["b.voice.m4a", "b.voice.wav", "b.system.m4a", "b.video.mp4", "other.voice.wav"] {
            try Data([0]).write(to: dir.appendingPathComponent(name))
        }
        let doc = TranscriptDocument(
            id: "t", title: "T", date: Date(), duration: 1, language: .polish,
            modelShortName: "m", sourceKind: .live, speakers: [], segments: [],
            audioFileName: "b.voice.m4a")
        let names = Set(TranscriptStore.recordingFiles(for: doc, in: dir).map(\.lastPathComponent))
        XCTAssertEqual(names, ["b.voice.m4a", "b.voice.wav", "b.system.m4a", "b.video.mp4"])
    }

    func testLeftoverWAVOfCompressedTranscriptIsNotPending() {
        let doc = TranscriptDocument(
            id: "t", title: "T", date: Date(), duration: 1, language: .polish,
            modelShortName: "m", sourceKind: .live, speakers: [], segments: [],
            audioFileName: "2026-01-02_090000.voice.m4a")
        let referenced = PendingRecordingStore.referencedVoiceFiles(in: [doc])
        XCTAssertTrue(referenced.contains("2026-01-02_090000.voice.wav"))
    }

    // MARK: - Helpers

    /// A 16 kHz mono 16-bit WAV with a 440 Hz tone, like a recorded stem.
    private func makeTone(_ name: String, seconds: Int) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false
        ]
        let file = try AVAudioFile(forWriting: dir.appendingPathComponent(name), settings: settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(seconds * 16_000)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        for i in 0..<Int(frames) {
            channel[i] = 0.5 * sin(2 * .pi * 440 * Float(i) / 16_000)
        }
        try file.write(from: buffer)
        file.close()
    }

    private func size(_ url: URL) throws -> Int {
        try XCTUnwrap(url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    }
}
