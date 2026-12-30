import AppKit
import SwiftUI
import Sparkle

/// The Settings window: one dark, chromeless panel in the island's language,
/// closed with Done or Escape. A plain titled window keeps the system's rounded
/// corners and shadow; the title bar is hidden so the content owns the top.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    /// Set once at launch by the app delegate.
    var updater: SPUUpdater?
    private var window: NSWindow?
    private var fitted = false

    func show() {
        if window == nil { build() }
        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
    }

    /// Each tab is its own height; the window follows it, top edge still, the
    /// way the system's settings windows do.
    private func fit(_ height: CGFloat) {
        // Not from inside a layout pass, and from wherever the window is by then.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, abs(window.frame.height - height) > 0.5 else { return }
            var frame = window.frame
            frame.origin.y += frame.height - height
            frame.size.height = height
            // Growing never pushes it off the bottom of the screen.
            if let area = window.screen?.visibleFrame { frame.origin.y = min(max(frame.origin.y, area.minY), area.maxY - height) }
            let first = !self.fitted
            self.fitted = true
            let still = first || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            window.setFrame(frame, display: true, animate: !still)
            if first { window.center() }
        }
    }

    #if DEBUG
    /// For the state check: open unseen, without taking the keyboard.
    func showUnseen() {
        if window == nil { build() }
        window?.alphaValue = 0
        window?.ignoresMouseEvents = true
        window?.orderFrontRegardless()
    }
    var frameForCheck: NSRect? { window?.frame }
    #endif

    /// Tear the window down rather than hide it: hidden, its live character
    /// previews and observers would keep running for nothing.
    func close() {
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        fitted = false
    }

    private func build() {
        var view = SettingsView(notificationManager: NotificationManager.shared, updater: updater) { [weak self] in
            self?.close()
        }
        view.maxHeight = (NSScreen.main?.visibleFrame.height ?? 800) - 40
        view.onHeight = { [weak self] in self?.fit($0) }
        let size = NSSize(width: SettingsView.width, height: 600)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        // The hosting view tracks the window exactly; letting a hosting
        // controller size the window left the content 14 pt narrower than it.
        let hosting = NSHostingView(rootView: view.ignoresSafeArea())
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(Panel.background)
        window.isReleasedWhenClosed = false
        window.title = "Notch So Good Settings"
        window.delegate = self
        self.window = window
    }
}
