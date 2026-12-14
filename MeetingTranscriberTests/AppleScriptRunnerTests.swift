import XCTest
@testable import MeetingTranscriber

final class AppleScriptRunnerTests: XCTestCase {
    func testReturnsScriptOutput() async {
        let runner = AppleScriptRunner(label: "test", source: "return \"hello\"")
        let result = await runner.run(timeoutNanoseconds: 2_000_000_000)
        XCTAssertEqual(result, .output("hello"))
    }

    func testCompilesOnceAcrossRuns() async {
        let runner = AppleScriptRunner(label: "test", source: "return \"again\"")
        for _ in 0..<3 {
            let result = await runner.run(timeoutNanoseconds: 2_000_000_000)
            XCTAssertEqual(result, .output("again"))
        }
        XCTAssertEqual(runner.compileCount, 1)
    }

    func testReportsScriptFailure() async {
        let runner = AppleScriptRunner(label: "test", source: "error \"boom\"")
        let result = await runner.run(timeoutNanoseconds: 2_000_000_000)
        guard case .failed(let message) = result else {
            return XCTFail("Expected a failed result, got \(result)")
        }
        XCTAssertTrue(message.contains("boom"))
    }

    func testReportsCompileFailure() async {
        let runner = AppleScriptRunner(label: "test", source: "return (")
        let result = await runner.run(timeoutNanoseconds: 2_000_000_000)
        guard case .failed = result else {
            return XCTFail("Expected a failed result, got \(result)")
        }
        XCTAssertEqual(runner.compileCount, 0)
    }

    func testTimeoutReturnsAndLaterRunsDoNotPileUp() async {
        let runner = AppleScriptRunner(label: "test", source: "delay 1\nreturn \"late\"")
        let startedAt = ContinuousClock.now
        let first = await runner.run(timeoutNanoseconds: 50_000_000)
        XCTAssertEqual(first, .timedOut)
        XCTAssertLessThan(ContinuousClock.now - startedAt, .milliseconds(500))

        // The first script still runs: a second one is refused at once.
        let second = await runner.run(timeoutNanoseconds: 2_000_000_000)
        XCTAssertEqual(second, .busy)

        try? await Task.sleep(nanoseconds: 1_300_000_000)
        let third = await runner.run(timeoutNanoseconds: 2_000_000_000)
        XCTAssertEqual(third, .output("late"))
    }

    func testCancellationReturnsCancelled() async {
        let runner = AppleScriptRunner(label: "test", source: "delay 1\nreturn \"late\"")
        let task = Task { await runner.run(timeoutNanoseconds: 5_000_000_000) }
        try? await Task.sleep(nanoseconds: 20_000_000)
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result, .cancelled)
    }

    func testBrowserQueryMapsOutputToURL() async {
        let query = InProcessBrowserURLQuery()
        let browser = BrowserDescriptor(
            name: "Fake",
            bundleID: "test.fake",
            scriptSource: "return \"https://meet.google.com/abc-defg-hij\""
        )
        let empty = BrowserDescriptor(name: "Empty", bundleID: "test.empty", scriptSource: "return \"\"")

        let url = await query.activeURL(for: browser)
        let none = await query.activeURL(for: empty)
        XCTAssertEqual(url, .url("https://meet.google.com/abc-defg-hij"))
        XCTAssertEqual(none, .noURL)
        XCTAssertTrue(query.runner(for: browser) === query.runner(for: browser))
    }
}
