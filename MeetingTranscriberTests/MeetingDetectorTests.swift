import Foundation
import XCTest
@testable import MeetingTranscriber

final class MeetingDetectorTests: XCTestCase {
    private let arc = BrowserDescriptor(
        name: "Arc",
        bundleID: "company.thebrowser.Browser",
        scriptSource: ""
    )
    private let safari = BrowserDescriptor(
        name: "Safari",
        bundleID: "com.apple.Safari",
        scriptSource: ""
    )
    private let chrome = BrowserDescriptor(
        name: "Chrome",
        bundleID: "com.google.Chrome",
        scriptSource: ""
    )

    @MainActor
    func testDiaIsDetectedAndScriptedLikeArc() {
        let dia = MeetingDetector.defaultBrowsers.first { $0.bundleID == "company.thebrowser.dia" }
        XCTAssertNotNil(dia)
        XCTAssertTrue(dia?.scriptSource.contains("tell application \"Dia\"") ?? false)
        XCTAssertTrue(dia?.scriptSource.contains("URL of active tab of front window") ?? false)
    }

    /// A browser the detector polls but the screen recorder doesn't know
    /// records audio with no video ("No meeting window found").
    @MainActor
    func testScreenRecorderCoversEveryDetectedBrowser() {
        let recordable = Set(ScreenRecorder.browserBundleIDs)
        for browser in MeetingDetector.defaultBrowsers {
            XCTAssertTrue(recordable.contains(browser.bundleID), "\(browser.name) has no screen capture")
        }
    }

    @MainActor
    func testTimedOutSafariDoesNotBlockChromeDetection() async throws {
        let query = FakeBrowserQuery(results: [
            arc.bundleID: .noURL,
            safari.bundleID: .timedOut,
            chrome.bundleID: .url("https://meet.google.com/abc-defg-hij"),
        ])
        let detected = expectation(description: "Chrome meeting detected")
        let detector = makeDetector(query: query)
        detector.onMeetingDetected = { meeting in
            XCTAssertEqual(meeting.browserBundleID, self.chrome.bundleID)
            detected.fulfill()
        }

        detector.start()
        await fulfillment(of: [detected], timeout: 1)
        detector.stop()
    }

    @MainActor
    func testConfiguredBrowserPriorityWinsConcurrentMatches() async throws {
        let query = FakeBrowserQuery(results: [
            arc.bundleID: .url("https://meet.google.com/arc-room"),
            safari.bundleID: .url("https://meet.google.com/safari-room"),
            chrome.bundleID: .url("https://meet.google.com/chrome-room"),
        ])
        let detected = expectation(description: "Highest-priority meeting detected")
        let detector = makeDetector(query: query)
        detector.onMeetingDetected = { meeting in
            XCTAssertEqual(meeting.browserBundleID, self.arc.bundleID)
            detected.fulfill()
        }

        detector.start()
        await fulfillment(of: [detected], timeout: 1)
        detector.stop()
    }

    @MainActor
    func testPollingCyclesNeverOverlap() async throws {
        let query = FakeBrowserQuery(
            results: [arc.bundleID: .noURL],
            delays: [arc.bundleID: 50_000_000]
        )
        let detector = makeDetector(
            browsers: [arc],
            query: query,
            pollIntervalNanoseconds: 5_000_000
        )

        detector.start()
        try await Task.sleep(nanoseconds: 140_000_000)
        detector.stop()

        let maximumConcurrency = await query.maximumConcurrentQueries
        XCTAssertEqual(maximumConcurrency, 1)
    }

    @MainActor
    func testStopSuppressesLateCallbacks() async throws {
        let query = FakeBrowserQuery(
            results: [arc.bundleID: .url("https://meet.google.com/late-room")],
            delays: [arc.bundleID: 200_000_000]
        )
        let detector = makeDetector(browsers: [arc], query: query)
        var callbackCount = 0
        detector.onMeetingDetected = { _ in callbackCount += 1 }

        detector.start()
        try await Task.sleep(nanoseconds: 20_000_000)
        detector.stop()
        try await Task.sleep(nanoseconds: 240_000_000)

        XCTAssertEqual(callbackCount, 0)
    }

    @MainActor
    func testDuplicateURLIsEmittedOnlyOnce() async throws {
        let query = FakeBrowserQuery(
            results: [arc.bundleID: .url("https://meet.google.com/same-room")]
        )
        let firstDetection = expectation(description: "First detection")
        let detector = makeDetector(
            browsers: [arc],
            query: query,
            pollIntervalNanoseconds: 5_000_000
        )
        var callbackCount = 0
        detector.onMeetingDetected = { _ in
            callbackCount += 1
            firstDetection.fulfill()
        }

        detector.start()
        await fulfillment(of: [firstDetection], timeout: 1)
        try await Task.sleep(nanoseconds: 50_000_000)
        detector.stop()

        XCTAssertEqual(callbackCount, 1)
    }

    @MainActor
    func testStopAndRestartResetsDuplicateSuppression() async throws {
        let query = FakeBrowserQuery(
            results: [arc.bundleID: .url("https://meet.google.com/reopened-room")]
        )
        let detections = expectation(description: "Detection after each start")
        detections.expectedFulfillmentCount = 2
        let detector = makeDetector(browsers: [arc], query: query)
        detector.onMeetingDetected = { _ in detections.fulfill() }

        detector.start()
        try await Task.sleep(nanoseconds: 40_000_000)
        detector.stop()
        detector.start()
        await fulfillment(of: [detections], timeout: 1)
        detector.stop()
    }

    @MainActor
    func testCompletedOldPollCannotDetachRestartedPollingTask() async throws {
        let query = RestartRaceQuery()
        let detector = makeDetector(
            browsers: [arc],
            query: query,
            pollIntervalNanoseconds: 5_000_000
        )
        var callbackCount = 0
        detector.onMeetingDetected = { _ in callbackCount += 1 }

        detector.start()
        try await Task.sleep(nanoseconds: 10_000_000)
        detector.stop()
        detector.start()
        try await Task.sleep(nanoseconds: 150_000_000)
        detector.stop()

        let countAtStop = callbackCount
        XCTAssertGreaterThan(countAtStop, 0)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(callbackCount, countAtStop)
    }

    @MainActor
    func testFailuresAndEmptyResultsDoNotEmitMeetings() async throws {
        let query = FakeBrowserQuery(results: [
            arc.bundleID: .failed("Automation denied"),
            safari.bundleID: .noURL,
            chrome.bundleID: .cancelled,
        ])
        let detector = makeDetector(
            query: query,
            pollIntervalNanoseconds: 5_000_000
        )
        var callbackCount = 0
        detector.onMeetingDetected = { _ in callbackCount += 1 }

        detector.start()
        try await Task.sleep(nanoseconds: 50_000_000)
        detector.stop()

        XCTAssertEqual(callbackCount, 0)
    }

    @MainActor
    func testPausedDetectorDoesNotQueryBrowsers() async throws {
        let query = FakeBrowserQuery(results: [
            chrome.bundleID: .url("https://meet.google.com/abc-defg-hij"),
        ])
        let detector = makeDetector(query: query, pollIntervalNanoseconds: 10_000_000)
        var callbackCount = 0
        detector.onMeetingDetected = { _ in callbackCount += 1 }

        detector.setPaused(true)
        detector.start()
        try await Task.sleep(nanoseconds: 100_000_000)
        let pausedQueries = await query.queryCount
        XCTAssertEqual(pausedQueries, 0)
        XCTAssertEqual(callbackCount, 0)

        let detected = expectation(description: "meeting detected after resume")
        detector.onMeetingDetected = { _ in detected.fulfill() }
        detector.setPaused(false)
        await fulfillment(of: [detected], timeout: 1)
        detector.stop()
    }

    /// Dia's floating windows are invisible to AppleScript: the meeting is
    /// found by its window title instead.
    @MainActor
    func testFloatingMeetWindowIsDetectedByTitle() async throws {
        let dia = BrowserDescriptor(name: "Dia", bundleID: "company.thebrowser.dia", scriptSource: "")
        let query = FakeBrowserQuery(results: [dia.bundleID: .url("https://calendar.google.com/")])
        let title = "Meet – Weekly sync / Spotkanie zespołu"
        let detected = expectation(description: "floating meeting detected")
        let detector = makeDetector(
            browsers: [dia],
            query: query,
            pollIntervalNanoseconds: 5_000_000,
            windowTitles: { ids in
                XCTAssertEqual(ids, [dia.bundleID])
                return [
                    BrowserWindowTitle(bundleID: dia.bundleID, title: "Calendar – Week of 7 December"),
                    BrowserWindowTitle(bundleID: dia.bundleID, title: title),
                ]
            }
        )
        var meetings: [DetectedMeeting] = []
        detector.onMeetingDetected = { meeting in
            meetings.append(meeting)
            detected.fulfill()
        }

        detector.start()
        await fulfillment(of: [detected], timeout: 1)
        try await Task.sleep(nanoseconds: 50_000_000)
        detector.stop()

        XCTAssertEqual(meetings.count, 1, "the same window is reported once")
        XCTAssertEqual(meetings.first?.platform, "Google Meet")
        XCTAssertEqual(meetings.first?.title, title)
        XCTAssertEqual(meetings.first?.windowTitle, title)
        XCTAssertEqual(meetings.first?.browserBundleID, dia.bundleID)
        XCTAssertEqual(meetings.first?.url, MeetingDetector.windowURL(bundleID: dia.bundleID, title: title))
        XCTAssertTrue(meetings.first?.url.hasPrefix("window://") ?? false)
    }

    @MainActor
    func testURLMatchWinsOverWindowTitle() async throws {
        let query = FakeBrowserQuery(results: [arc.bundleID: .url("https://meet.google.com/abc-defg-hij")])
        let detected = expectation(description: "meeting detected")
        let detector = makeDetector(
            browsers: [arc],
            query: query,
            pollIntervalNanoseconds: 5_000_000,
            windowTitles: { _ in [BrowserWindowTitle(bundleID: self.arc.bundleID, title: "Meet – abc-defg-hij")] }
        )
        var meetings: [DetectedMeeting] = []
        detector.onMeetingDetected = { meeting in
            meetings.append(meeting)
            detected.fulfill()
        }

        detector.start()
        await fulfillment(of: [detected], timeout: 1)
        try await Task.sleep(nanoseconds: 50_000_000)
        detector.stop()

        XCTAssertEqual(meetings.map(\.url), ["https://meet.google.com/abc-defg-hij"])
        XCTAssertNil(meetings.first?.windowTitle)
    }

    @MainActor
    func testUnrelatedWindowTitlesAreIgnored() async throws {
        let query = FakeBrowserQuery(results: [arc.bundleID: .noURL])
        let detector = makeDetector(
            browsers: [arc],
            query: query,
            pollIntervalNanoseconds: 5_000_000,
            windowTitles: { _ in [
                BrowserWindowTitle(bundleID: self.arc.bundleID, title: "Google Meet"),
                BrowserWindowTitle(bundleID: self.arc.bundleID, title: "Meeting notes – Google Docs"),
                BrowserWindowTitle(bundleID: "com.other.app", title: "Meet – abc-defg-hij"),
            ] }
        )
        var callbackCount = 0
        detector.onMeetingDetected = { _ in callbackCount += 1 }

        detector.start()
        try await Task.sleep(nanoseconds: 60_000_000)
        detector.stop()

        XCTAssertEqual(callbackCount, 0)
    }

    /// The bundled patterns carry the Meet title rule the fallback relies on.
    func testBundledMeetTitlePattern() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "meeting-patterns", withExtension: "json"))
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        let patterns = try XCTUnwrap(json["patterns"] as? [[String: Any]])
        let meet = try XCTUnwrap(patterns.first { $0["name"] as? String == "Google Meet" })
        let regex = try NSRegularExpression(pattern: try XCTUnwrap(meet["titleRegex"] as? String))
        func matches(_ title: String) -> Bool {
            regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) != nil
        }
        XCTAssertTrue(matches("Meet – Weekly sync / Spotkanie zespołu"))
        XCTAssertTrue(matches("Meet - abc-defg-hij"))
        XCTAssertFalse(matches("Google Meet"))
        XCTAssertFalse(matches("Meeting notes – Google Docs"))
    }

    @MainActor
    private func makeDetector(
        browsers: [BrowserDescriptor]? = nil,
        query: any BrowserURLQuerying,
        pollIntervalNanoseconds: UInt64 = 1_000_000_000,
        windowTitles: @escaping MeetingDetector.WindowTitleProvider = { _ in [] }
    ) -> MeetingDetector {
        let selectedBrowsers = browsers ?? [arc, safari, chrome]
        let ids = Set(selectedBrowsers.map(\.bundleID))
        return MeetingDetector(
            browsers: selectedBrowsers,
            patterns: [
                MeetingDetector.Pattern(
                    name: "Google Meet",
                    regex: try! NSRegularExpression(pattern: #"meet\.google\.com/"#),
                    titleRegex: try! NSRegularExpression(pattern: "^Meet [–—-] \\S")
                ),
            ],
            query: query,
            pollIntervalNanoseconds: pollIntervalNanoseconds,
            runningBrowserIDs: { ids },
            windowTitles: windowTitles,
            workspaceNotificationCenter: nil
        )
    }
}

private actor FakeBrowserQuery: BrowserURLQuerying {
    private let results: [String: BrowserURLQueryResult]
    private let delays: [String: UInt64]
    private var concurrentQueries = 0
    private(set) var maximumConcurrentQueries = 0
    private(set) var queryCount = 0

    init(
        results: [String: BrowserURLQueryResult],
        delays: [String: UInt64] = [:]
    ) {
        self.results = results
        self.delays = delays
    }

    func activeURL(for browser: BrowserDescriptor) async -> BrowserURLQueryResult {
        queryCount += 1
        concurrentQueries += 1
        maximumConcurrentQueries = max(maximumConcurrentQueries, concurrentQueries)
        defer { concurrentQueries -= 1 }

        if let delay = delays[browser.bundleID] {
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                return .cancelled
            }
        }
        return results[browser.bundleID] ?? .noURL
    }
}

private actor RestartRaceQuery: BrowserURLQuerying {
    private var invocationCount = 0

    func activeURL(for browser: BrowserDescriptor) async -> BrowserURLQueryResult {
        invocationCount += 1
        let invocation = invocationCount
        if invocation == 1 {
            // Deliberately simulate a dependency that finishes after cancellation.
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return .url("https://meet.google.com/restart-room-\(invocation)")
    }
}
