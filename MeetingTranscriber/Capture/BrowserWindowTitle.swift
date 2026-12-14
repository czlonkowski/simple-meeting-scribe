import AppKit
import CoreGraphics

/// An on-screen browser window and its title.
struct BrowserWindowTitle: Equatable, Sendable {
    let bundleID: String
    let title: String

    /// On-screen windows of the given apps, front to back, with their titles.
    /// Titles are only readable with Screen Recording permission, which the
    /// app already needs to record meetings; without it this returns nothing.
    /// Small windows (palettes, popovers) are skipped.
    @MainActor
    static func onScreen(of bundleIDs: Set<String>) -> [BrowserWindowTitle] {
        var bundleByPID: [pid_t: String] = [:]
        for app in NSWorkspace.shared.runningApplications {
            if let id = app.bundleIdentifier, bundleIDs.contains(id) {
                bundleByPID[app.processIdentifier] = id
            }
        }
        guard !bundleByPID.isEmpty,
              let list = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID
              ) as? [[String: Any]]
        else { return [] }

        return list.compactMap { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let bundleID = bundleByPID[pid],
                  let title = info[kCGWindowName as String] as? String,
                  !title.isEmpty,
                  let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo),
                  bounds.width > 300, bounds.height > 200
            else { return nil }
            return BrowserWindowTitle(bundleID: bundleID, title: title)
        }
    }
}
