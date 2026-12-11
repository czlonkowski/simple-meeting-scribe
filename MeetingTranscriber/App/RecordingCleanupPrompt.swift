import AppKit

/// Confirms, then deletes the audio and video of every transcribed meeting.
/// An `NSAlert` rather than a SwiftUI dialog so the menu command works even
/// when the main window is closed.
@MainActor
enum RecordingCleanupPrompt {
    static func run(state: AppState) {
        let files = state.transcribedRecordingFiles()
        let alert = NSAlert()
        guard !files.isEmpty else {
            alert.messageText = "No recordings to delete"
            alert.informativeText = "None of your transcribed meetings has a recording on disk."
            alert.runModal()
            return
        }
        let bytes = files.reduce(Int64(0)) { total, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return total + Int64(size)
        }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        alert.alertStyle = .warning
        alert.messageText = "Delete \(files.count) recording files (\(size))?"
        alert.informativeText = """
            Removes the audio and screen recordings of every meeting that has a transcript. \
            Transcripts, summaries and untranscribed recordings stay. \
            Playback and re-transcription won't be possible for these meetings. This cannot be undone.
            """
        alert.addButton(withTitle: "Delete Recordings")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { await state.deleteTranscribedRecordings() }
    }
}
