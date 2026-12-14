import Foundation
import UserNotifications

/// Decides when the "still recording" notification fires. One instance lives
/// per recording session (AppState makes a fresh one on every start), so the
/// notification can fire at most once per recording.
struct LongRecordingAlert {
    /// Seconds of recording before the notice fires. 2 hours by default —
    /// long enough that any normal meeting has ended, short enough to save
    /// most of an accidentally-forgotten overnight recording.
    var thresholdSeconds: Int

    private var didFire = false

    init(thresholdSeconds: Int = 7_200) {
        self.thresholdSeconds = thresholdSeconds
    }

    /// Returns true exactly once, on the first check at or past the threshold.
    mutating func check(elapsedSeconds: Int) -> Bool {
        guard !didFire, elapsedSeconds >= thresholdSeconds else { return false }
        didFire = true
        return true
    }
}

/// Hard cap on one recording. A recording still running at 3 hours is
/// stopped and transcribed, so a forgotten one can't run all night.
enum RecordingLimit {
    static let maxSeconds = 10_800

    static func isReached(elapsedSeconds: Int) -> Bool {
        elapsedSeconds >= maxSeconds
    }
}

/// Posts the user notification behind `LongRecordingAlert`.
///
/// The delegate exists because banners are suppressed by default while the
/// app is frontmost — and someone reviewing transcripts in the main window is
/// exactly who needs to hear that a recording is still running.
final class LongRecordingNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = LongRecordingNotifier()

    static let meetingEndedCategory = "meeting-ended"
    static let stopRecordingAction = "stop-recording"
    private static let meetingEndedID = "meeting-ended"
    private static let recordingStartKey = "recordingStart"

    /// The user chose "Stop Recording" on a meeting-ended prompt. The argument
    /// is the start time of the recording the prompt was about.
    var onStopRequested: ((Date) -> Void)?

    /// Called when a recording starts, so the permission prompt appears in
    /// context the first time and the notification is deliverable by the time
    /// the threshold hits.
    func prepare() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let stop = UNNotificationAction(identifier: Self.stopRecordingAction,
                                        title: "Stop Recording",
                                        options: [])
        let keep = UNNotificationAction(identifier: "keep-recording",
                                        title: "Keep Recording",
                                        options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.meetingEndedCategory,
                                   actions: [stop, keep],
                                   intentIdentifiers: [],
                                   options: [])
        ])
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            if !granted {
                Log.recorder.info("Long-recording notice unavailable: notifications not authorized")
            }
        }
    }

    func postLongRecordingNotice(elapsedSeconds: Int) {
        let hours = elapsedSeconds / 3_600
        let content = UNMutableNotificationContent()
        content.title = "Still recording"
        content.body = "This recording has been running for \(hours) hours. It stops by itself at \(RecordingLimit.maxSeconds / 3_600) hours."
        content.sound = .default
        let request = UNNotificationRequest(identifier: "long-recording",
                                            content: content,
                                            trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// The recording hit `RecordingLimit` and was stopped without the user.
    func postRecordingLimitNotice() {
        let content = UNMutableNotificationContent()
        content.title = "Recording stopped"
        content.body = "Recordings stop automatically after \(RecordingLimit.maxSeconds / 3_600) hours. Transcribing…"
        content.sound = .default
        // Same identifier: replaces the "Still recording" banner.
        let request = UNNotificationRequest(identifier: "long-recording",
                                            content: content,
                                            trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// Auto-started call recordings announce themselves: the app is usually in
    /// the background while a call is answered.
    func postCallRecordingNotice(callName: String) {
        prepare()
        let content = UNMutableNotificationContent()
        content.title = "Recording \(callName)"
        content.body = "Transcription starts when the call ends or you stop the recording."
        let request = UNNotificationRequest(identifier: "call-recording",
                                            content: content,
                                            trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// The call hung up and its recording was stopped without the user.
    func postCallEndedNotice(callName: String) {
        let content = UNMutableNotificationContent()
        content.title = "\(callName) ended"
        content.body = "Recording stopped. Transcribing…"
        // Same identifier: replaces the "Recording …" banner of this call.
        let request = UNNotificationRequest(identifier: "call-recording",
                                            content: content,
                                            trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// The call held no conversation (it rang unanswered or dropped at once),
    /// so its recording was deleted instead of transcribed.
    func postEmptyCallDiscardedNotice(callName: String) {
        let content = UNMutableNotificationContent()
        content.title = "\(callName) skipped"
        content.body = "Nobody spoke on this call, so the recording was deleted."
        // Same identifier: replaces the "… ended, Transcribing…" banner.
        let request = UNNotificationRequest(identifier: "call-recording",
                                            content: content,
                                            trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// The meeting looks over; ask whether to stop. `recordingStart` ties the
    /// answer to this recording so a late click can't stop a newer one.
    func postMeetingEndedPrompt(meetingName: String, reason: MeetingEndTracker.Reason, recordingStart: Date) {
        let content = UNMutableNotificationContent()
        content.title = "\(meetingName) ended?"
        switch reason {
        case .appLeft:
            content.body = "The meeting stopped using the microphone. Stop the recording?"
        case .silence:
            content.body = "No one has spoken for 3 minutes. Stop the recording?"
        }
        content.sound = .default
        content.categoryIdentifier = Self.meetingEndedCategory
        content.userInfo = [Self.recordingStartKey: recordingStart.timeIntervalSince1970]
        let request = UNNotificationRequest(identifier: Self.meetingEndedID,
                                            content: content,
                                            trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// The recording stopped; an unanswered prompt about it is stale.
    func removeMeetingEndedPrompt() {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [Self.meetingEndedID])
        center.removePendingNotificationRequests(withIdentifiers: [Self.meetingEndedID])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if response.actionIdentifier == Self.stopRecordingAction,
           let start = info[Self.recordingStartKey] as? TimeInterval {
            let date = Date(timeIntervalSince1970: start)
            DispatchQueue.main.async { [weak self] in self?.onStopRequested?(date) }
        }
        completionHandler()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler:
                                @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
