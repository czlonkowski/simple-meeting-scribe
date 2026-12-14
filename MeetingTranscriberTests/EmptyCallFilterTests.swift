import XCTest
@testable import MeetingTranscriber

/// 2026-12-14: an iPhone call rang on the Mac for ~20 s without a
/// conversation. The detector recorded it and an empty "Phone call"
/// transcript was saved. These tests pin which call recordings are dropped.
final class EmptyCallFilterTests: XCTestCase {

    private func segment(_ text: String, at start: Double = 0) -> TranscriptSegment {
        TranscriptSegment(start: start, end: start + 1, speakerId: 0, text: text)
    }

    func testShortCallWithoutWordsIsEmpty() {
        XCTAssertTrue(EmptyCallFilter.isEmpty(isCall: true, duration: 19, segments: []))
    }

    func testShortCallWithAFewWordsIsEmpty() {
        let segments = [segment("Halo?"), segment("Halo, halo?", at: 3)]
        XCTAssertTrue(EmptyCallFilter.isEmpty(isCall: true, duration: 25, segments: segments))
    }

    func testShortCallWithAConversationIsKept() {
        let segments = [segment("Cześć, dzwonię w sprawie jutrzejszego spotkania."),
                        segment("Jasne, o której?", at: 4)]
        XCTAssertFalse(EmptyCallFilter.isEmpty(isCall: true, duration: 40, segments: segments))
    }

    /// A long call that came back without words points at a transcription
    /// problem, not a missed call: its audio must survive.
    func testLongCallWithoutWordsIsKept() {
        XCTAssertFalse(EmptyCallFilter.isEmpty(isCall: true,
                                               duration: EmptyCallFilter.maxDuration + 1,
                                               segments: []))
    }

    func testMeetingsAreNeverDropped() {
        XCTAssertFalse(EmptyCallFilter.isEmpty(isCall: false, duration: 10, segments: []))
    }

    func testWordCountIgnoresExtraWhitespace() {
        let segments = [segment("  jeden   dwa\n trzy "), segment("")]
        XCTAssertEqual(EmptyCallFilter.wordCount(segments), 3)
    }
}
