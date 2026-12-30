import AppKit
import ApplicationServices

/// Whether you're already looking at a session: its app is in front, and the
/// window in focus names its folder. Only certain when it's certain: an app
/// that shows several sessions in one window (Conductor, tabs in the same
/// folder) can't be told apart, and then the card shows as usual.
@MainActor
enum SessionVisibility {
    static func isInFront(_ session: NotificationManager.SessionInfo, among sessions: [NotificationManager.SessionInfo]) -> Bool {
        guard AXIsProcessTrusted(), let cwd = session.cwd, let pid = session.sourcePid,
              let front = NSWorkspace.shared.frontmostApplication,
              ProcessTree.owningApp(of: pid)?.processIdentifier == front.processIdentifier,
              // Another session in the same folder would look just the same.
              !sessions.contains(where: { $0.id != session.id && $0.cwd == cwd }) else { return false }
        guard let title = focusedWindowTitle(of: front.processIdentifier) else { return false }
        // Any match on the folder's name alone is too loose for a name like "app".
        let leaf = (cwd as NSString).lastPathComponent
        let score = WindowMatcher.score(candidate: title, cwd: cwd)
        return score >= 70 || (score > 0 && leaf.count >= 5)
    }

    private static func focusedWindowTitle(of pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        // Never let a busy app hold the notch up.
        AXUIElementSetMessagingTimeout(app, 0.15)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success else { return nil }
        return title as? String
    }
}
