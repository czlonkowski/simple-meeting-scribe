import Foundation

/// Decides whether a call recording held no conversation: a call that rang
/// without being answered, or one dropped right after it connected. Such a
/// recording is thrown away instead of being saved as an empty transcript.
///
/// Only short calls qualify. A long call that comes back without words points
/// at a transcription problem, so its audio is kept.
enum EmptyCallFilter {
    /// Calls longer than this are always kept.
    static let maxDuration: TimeInterval = 120
    /// This many words or fewer across the whole transcript ("Halo? Halo?")
    /// count as no conversation.
    static let maxWords = 4

    static func isEmpty(isCall: Bool, duration: TimeInterval, segments: [TranscriptSegment]) -> Bool {
        guard isCall, duration <= maxDuration else { return false }
        return wordCount(segments) <= maxWords
    }

    static func wordCount(_ segments: [TranscriptSegment]) -> Int {
        segments.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
    }
}
