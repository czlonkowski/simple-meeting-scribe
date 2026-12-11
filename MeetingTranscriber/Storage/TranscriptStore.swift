import Foundation

final class TranscriptStore {
    static let shared = TranscriptStore()

    let rootURL: URL
    let recordingsDir: URL

    /// Resolve the voice-stem audio file for a transcript, if it exists on disk.
    /// Returns nil if the transcript has no recorded audio (imported text-only
    /// or the file was manually deleted).
    func audioURL(for doc: TranscriptDocument) -> URL? {
        guard let name = doc.audioFileName else { return nil }
        let url = recordingsDir.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Resolve the paired system-audio stem for a live recording. Only
    /// transcripts captured through `RecordingCoordinator` (which writes
    /// `<base>.voice.wav` + `<base>.system.wav`, later compressed to `.m4a`)
    /// have one — imported files return nil. The player uses this to layer
    /// the remote party on top of the mic at playback time.
    func systemAudioURL(for doc: TranscriptDocument) -> URL? {
        guard let name = doc.audioFileName else { return nil }
        return Self.systemCandidates(forVoiceFilename: name)
            .map { recordingsDir.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Resolve the screen recording for a transcript, if one exists on disk.
    func videoURL(for doc: TranscriptDocument) -> URL? {
        guard let name = doc.videoFileName else { return nil }
        let url = recordingsDir.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// `<base>.system.<ext>` for a voice filename of the form
    /// `<base>.voice.<anything>`; nil for anything that isn't a live stem.
    static func systemFileName(forVoiceFilename voice: String, ext: String) -> String? {
        stemBase(forVoiceFilename: voice).map { "\($0).system.\(ext)" }
    }

    /// System-stem names to look for, compressed first: a crash between
    /// compressing and removing the WAVs can leave both on disk.
    private static func systemCandidates(forVoiceFilename voice: String) -> [String] {
        ["m4a", "wav"].compactMap { systemFileName(forVoiceFilename: voice, ext: $0) }
    }

    private static func stemBase(forVoiceFilename voice: String) -> String? {
        let withoutExt = (voice as NSString).deletingPathExtension      // "...voice"
        guard withoutExt.hasSuffix(".voice") else { return nil }
        return String(withoutExt.dropLast(".voice".count))
    }

    /// Every audio and video file of a transcript's recording that exists in
    /// `directory`: the voice stem in both formats, the paired system stem,
    /// and the screen recording. The transcript's own JSON/markdown is not
    /// included.
    static func recordingFiles(for doc: TranscriptDocument, in directory: URL) -> [URL] {
        var names: [String] = []
        if let voice = doc.audioFileName {
            names.append(voice)
            let ext = (voice as NSString).pathExtension.lowercased()
            let base = (voice as NSString).deletingPathExtension
            if ext == "m4a" { names.append(base + ".wav") }
            if ext == "wav" { names.append(base + ".m4a") }
            names += systemCandidates(forVoiceFilename: voice)
            if let stem = stemBase(forVoiceFilename: voice) {
                names += ["mp4", "mov"].map { "\(stem).video.\($0)" }
            }
        }
        if let video = doc.videoFileName { names.append(video) }
        var seen = Set<String>()
        return names
            .filter { seen.insert($0).inserted }
            .map { directory.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Remove every file belonging to a transcript — markdown, JSON, and the
    /// paired voice/system stems and video. Missing files are silently
    /// skipped so the call is idempotent.
    func delete(_ doc: TranscriptDocument) {
        let fm = FileManager.default
        let md   = rootURL.appendingPathComponent("\(doc.id).md")
        let json = rootURL.appendingPathComponent("\(doc.id).json")
        try? fm.removeItem(at: md)
        try? fm.removeItem(at: json)
        for url in Self.recordingFiles(for: doc, in: recordingsDir) {
            try? fm.removeItem(at: url)
        }
    }

    private init() {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser
        self.rootURL = docs.appendingPathComponent("MeetingTranscripts", isDirectory: true)
        self.recordingsDir = rootURL.appendingPathComponent("recordings", isDirectory: true)
        try? fm.createDirectory(at: recordingsDir, withIntermediateDirectories: true)
    }

    func save(_ doc: TranscriptDocument, audioSource: URL?) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let jsonData = try encoder.encode(doc)
        let jsonURL = rootURL.appendingPathComponent("\(doc.id).json")
        try jsonData.write(to: jsonURL)

        let md = TranscriptFormatter.renderMarkdown(doc)
        let mdURL = rootURL.appendingPathComponent("\(doc.id).md")
        try md.data(using: .utf8)?.write(to: mdURL)

        // If an audio source was provided and is outside recordings/, copy it in.
        if let audioSource = audioSource {
            if audioSource.deletingLastPathComponent().standardizedFileURL != recordingsDir.standardizedFileURL {
                let dest = recordingsDir.appendingPathComponent(doc.audioFileName ?? audioSource.lastPathComponent)
                if !fm.fileExists(atPath: dest.path) {
                    try? fm.copyItem(at: audioSource, to: dest)
                }
            }
        }
    }

    func loadAll() throws -> [TranscriptDocument] {
        try Self.decodeAll(at: rootURL)
    }

    /// Decode the transcript library rooted at `rootURL`. Kept independent of
    /// the singleton so callers can safely run the filesystem work off-main.
    static func decodeAll(at rootURL: URL) throws -> [TranscriptDocument] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootURL.path) else { return [] }
        let files = try fm.contentsOfDirectory(at: rootURL,
                                               includingPropertiesForKeys: nil,
                                               options: [.skipsHiddenFiles])
            .filter {
                $0.pathExtension == "json" && $0.lastPathComponent != "tags.json"
            }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var docs: [TranscriptDocument] = []
        for f in files {
            do {
                let data = try Data(contentsOf: f)
                let doc = try decoder.decode(TranscriptDocument.self, from: data)
                docs.append(doc)
            } catch {
                NSLog("Skipping malformed transcript \(f.lastPathComponent): \(error)")
            }
        }
        return docs.sorted { $0.displayDate > $1.displayDate }
    }

    func delete(id: String) throws {
        let fm = FileManager.default
        let jsonURL = rootURL.appendingPathComponent("\(id).json")
        let mdURL = rootURL.appendingPathComponent("\(id).md")
        try? fm.removeItem(at: jsonURL)
        try? fm.removeItem(at: mdURL)
    }
}
