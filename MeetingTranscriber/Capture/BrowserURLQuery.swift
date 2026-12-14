import Foundation

struct BrowserDescriptor: Hashable, Sendable {
    let name: String
    let bundleID: String
    let scriptSource: String
}

enum BrowserURLQueryResult: Equatable, Sendable {
    case url(String)
    case noURL
    case timedOut
    case failed(String)
    case cancelled
}

protocol BrowserURLQuerying: Sendable {
    func activeURL(for browser: BrowserDescriptor) async -> BrowserURLQueryResult
}

/// Asks browsers for their active tab URL by running AppleScript inside this
/// process, never by launching `/usr/bin/osascript`.
///
/// Each osascript launch registered a new client with WindowServer, which
/// never freed all of it. Polling three browsers every 2 seconds exhausted
/// WindowServer's ports after about three days and took the login session
/// down with it. In-process scripts add no WindowServer clients.
///
/// Each browser gets its own serial queue and a script compiled once, so a
/// hung browser stalls only its own queue, never AppKit or the other browsers.
final class InProcessBrowserURLQuery: BrowserURLQuerying, @unchecked Sendable {
    private let appleEventTimeoutSeconds: Int
    private let timeoutNanoseconds: UInt64
    private let lock = NSLock()
    private var runners: [String: AppleScriptRunner] = [:]

    init(appleEventTimeoutSeconds: Int = 1, timeoutNanoseconds: UInt64 = 1_500_000_000) {
        self.appleEventTimeoutSeconds = appleEventTimeoutSeconds
        self.timeoutNanoseconds = timeoutNanoseconds
    }

    func activeURL(for browser: BrowserDescriptor) async -> BrowserURLQueryResult {
        let startedAt = CFAbsoluteTimeGetCurrent()
        let result = await runner(for: browser).run(timeoutNanoseconds: timeoutNanoseconds)
        let elapsedMilliseconds = (CFAbsoluteTimeGetCurrent() - startedAt) * 1_000
        Log.browserDetection.debug(
            "query \(browser.name, privacy: .public) finished in \(elapsedMilliseconds, format: .fixed(precision: 1), privacy: .public)ms"
        )

        switch result {
        case .output(let output):
            let url = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return url.isEmpty ? .noURL : .url(url)
        case .timedOut, .busy:
            return .timedOut
        case .failed(let message):
            return .failed(message)
        case .cancelled:
            return .cancelled
        }
    }

    /// The runner for a browser, created on first use. Compiling the script
    /// waits for that first query: the detector only queries running
    /// browsers, and compiling `tell application` for an app that is not
    /// installed would ask the user where it is.
    func runner(for browser: BrowserDescriptor) -> AppleScriptRunner {
        lock.lock()
        defer { lock.unlock() }
        if let runner = runners[browser.bundleID] { return runner }
        let runner = AppleScriptRunner(
            label: browser.name,
            source: """
            with timeout of \(appleEventTimeoutSeconds) seconds
            \(browser.scriptSource)
            end timeout
            """
        )
        runners[browser.bundleID] = runner
        return runner
    }
}

enum AppleScriptRunResult: Equatable, Sendable {
    case output(String)
    /// The previous run has not finished; nothing was started.
    case busy
    case timedOut
    case failed(String)
    case cancelled
}

/// One AppleScript, compiled once and always run on the same serial queue.
/// A run that outlives its timeout keeps the runner busy, and later runs
/// return `.busy` at once instead of piling up behind it.
final class AppleScriptRunner: @unchecked Sendable {
    private let source: String
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var isRunning = false
    private var compiledScriptCount = 0
    /// Touched only on `queue`.
    private var script: NSAppleScript?

    init(label: String, source: String) {
        self.source = source
        self.queue = DispatchQueue(
            label: "MeetingTranscriber.AppleScript.\(label)",
            qos: .utility
        )
    }

    /// How many times the source was compiled; one once a run succeeds.
    var compileCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return compiledScriptCount
    }

    func run(timeoutNanoseconds: UInt64) async -> AppleScriptRunResult {
        if Task.isCancelled { return .cancelled }
        guard claim() else { return .busy }

        let resumer = ResumeOnce<AppleScriptRunResult>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                resumer.install(continuation)
                queue.async { [self] in
                    let result = execute()
                    release()
                    resumer.resume(result)
                }
                DispatchQueue.global(qos: .utility).asyncAfter(
                    deadline: .now() + .nanoseconds(Int(clamping: timeoutNanoseconds))
                ) {
                    resumer.resume(.timedOut)
                }
            }
        } onCancel: {
            resumer.resume(.cancelled)
        }
    }

    private func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isRunning else { return false }
        isRunning = true
        return true
    }

    private func release() {
        lock.lock()
        isRunning = false
        lock.unlock()
    }

    private func execute() -> AppleScriptRunResult {
        dispatchPrecondition(condition: .onQueue(queue))
        let compiled: NSAppleScript
        if let script {
            compiled = script
        } else {
            guard let fresh = NSAppleScript(source: source) else {
                return .failed("Could not create the script")
            }
            var compileError: NSDictionary?
            guard fresh.compileAndReturnError(&compileError) else {
                // Not cached: the next run compiles again, e.g. once the
                // browser has finished launching.
                return .failed(Self.message(from: compileError))
            }
            script = fresh
            lock.lock()
            compiledScriptCount += 1
            lock.unlock()
            compiled = fresh
        }

        var runError: NSDictionary?
        let descriptor = compiled.executeAndReturnError(&runError)
        if let runError {
            return .failed(Self.message(from: runError))
        }
        return .output(descriptor.stringValue ?? "")
    }

    private static func message(from errorInfo: NSDictionary?) -> String {
        let message = errorInfo?[NSAppleScript.errorMessage] as? String ?? "AppleScript error"
        if let number = errorInfo?[NSAppleScript.errorNumber] as? Int {
            return "\(message) (\(number))"
        }
        return message
    }
}

/// Resumes a continuation once, with whichever result comes first, even if
/// that result arrives before the continuation is installed.
private final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?
    private var pending: Value?
    private var isFinished = false

    func install(_ continuation: CheckedContinuation<Value, Never>) {
        lock.lock()
        if let pending {
            self.pending = nil
            lock.unlock()
            continuation.resume(returning: pending)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resume(_ value: Value) {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        guard let continuation else {
            pending = value
            lock.unlock()
            return
        }
        self.continuation = nil
        lock.unlock()
        continuation.resume(returning: value)
    }
}
