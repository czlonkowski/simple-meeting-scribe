import Foundation
import AVFoundation

/// Re-encodes a transcribed recording's WAV stems as AAC (`.m4a`) to save
/// disk space: a 16 kHz mono stem drops from ~115 MB to ~14 MB per hour.
///
/// The work is split so the caller can commit safely: `compress` only writes
/// the new files next to the originals, the caller points the transcript at
/// them and saves it, and only then calls `removeOriginals`. If anything in
/// between fails, `discard` removes the new files and the WAVs stay in use.
enum RecordingCompressor {

    /// AAC bitrate for speech at 16 kHz mono.
    static let bitRate = 32_000

    struct Result: Sendable {
        /// New basename for the transcript's `audioFileName`.
        let voiceFileName: String
        /// Files written by `compress`.
        let created: [URL]
        /// WAV files the new files replace.
        let originals: [URL]

        func discard() {
            for url in created { try? FileManager.default.removeItem(at: url) }
        }

        func removeOriginals() {
            for url in originals { try? FileManager.default.removeItem(at: url) }
        }
    }

    enum CompressError: LocalizedError {
        case lengthMismatch(String)

        var errorDescription: String? {
            switch self {
            case .lengthMismatch(let name):
                return "The compressed copy of \(name) is shorter than the original."
            }
        }
    }

    /// The `.m4a` name for a `.wav` basename, or nil when it isn't a WAV.
    static func compressedName(for wavName: String) -> String? {
        guard (wavName as NSString).pathExtension.lowercased() == "wav" else { return nil }
        return (wavName as NSString).deletingPathExtension + ".m4a"
    }

    /// Encode the voice WAV `voiceFileName` in `directory`, plus its paired
    /// `<base>.system.wav` when it is a live recording that has one. Returns
    /// nil when the voice file is not a WAV (already compressed) or missing.
    static func compress(voiceFileName: String, in directory: URL) throws -> Result? {
        guard let voiceM4A = compressedName(for: voiceFileName) else { return nil }
        let voiceWAV = directory.appendingPathComponent(voiceFileName)
        guard FileManager.default.fileExists(atPath: voiceWAV.path) else { return nil }

        var pairs = [(voiceWAV, directory.appendingPathComponent(voiceM4A))]
        if let systemName = TranscriptStore.systemFileName(forVoiceFilename: voiceFileName, ext: "wav") {
            let systemWAV = directory.appendingPathComponent(systemName)
            if FileManager.default.fileExists(atPath: systemWAV.path),
               let systemM4A = compressedName(for: systemName) {
                pairs.append((systemWAV, directory.appendingPathComponent(systemM4A)))
            }
        }

        var created: [URL] = []
        do {
            for (source, destination) in pairs {
                try? FileManager.default.removeItem(at: destination)   // stale partial
                created.append(destination)
                try encode(source, to: destination)
            }
        } catch {
            for url in created { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        return Result(voiceFileName: voiceM4A,
                      created: created,
                      originals: pairs.map(\.0))
    }

    /// Stream `source` into an AAC file at `destination`, then check the copy
    /// decodes to (nearly) the same length.
    static func encode(_ source: URL, to destination: URL) throws {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVEncoderBitRateKey: bitRate
        ]
        let output = try AVAudioFile(forWriting: destination,
                                     settings: settings,
                                     commonFormat: format.commonFormat,
                                     interleaved: format.isInterleaved)
        let chunk: AVAudioFrameCount = 65_536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
            throw NSError(domain: "RecordingCompressor", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "buffer alloc failed"])
        }
        while input.framePosition < input.length {
            try input.read(into: buffer, frameCount: chunk)
            if buffer.frameLength == 0 { break }
            try output.write(from: buffer)
        }
        output.close()

        let check = try AVAudioFile(forReading: destination)
        let sourceSeconds = Double(input.length) / format.sampleRate
        let copySeconds = Double(check.length) / check.fileFormat.sampleRate
        if sourceSeconds - copySeconds > 0.5 {
            throw CompressError.lengthMismatch(source.lastPathComponent)
        }
    }
}
