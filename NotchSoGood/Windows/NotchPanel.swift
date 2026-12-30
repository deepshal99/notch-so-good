import AppKit
import SwiftUI

/// NSHostingView subclass that is fully transparent — no default background.
class TransparentHostingView: NSHostingView<AnyView> {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Remove the default opaque background NSHostingView draws
        guard let layer = self.layer else { return }
        layer.backgroundColor = .clear
    }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        // Don't draw any background
        NSColor.clear.setFill()
        dirtyRect.fill()
        super.draw(dirtyRect)
    }
}

class NotchPanel: NSPanel {
    var onCancel: (() -> Void)?

    /// The same panel, made again: a new window with this one's content, place
    /// and behaviour; this one goes.
    ///
    /// The window server adds a panel to every space, full-screen ones
    /// included, only while it's on screen. One that was hidden when an app
    /// went full screen comes back without that space, and nothing short of a
    /// new window puts it there (not showing it again, not setting its
    /// behaviour again): the card is up on the desktop, and missing where you are.
    func renewed() -> NotchPanel {
        let fresh = NotchPanel(contentRect: frame)
        fresh.level = level
        fresh.onCancel = onCancel
        fresh.acceptsTyping = acceptsTyping
        fresh.alphaValue = alphaValue
        let content = contentView
        contentView = nil
        fresh.contentView = content
        orderOut(nil)
        return fresh
    }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .statusBar + 1
        collectionBehavior = [.stationary, .canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        sharingType = NotificationManager.hiddenFromCapture ? .none : .readOnly
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        animationBehavior = .none
        #if DEBUG
        if StateCheck.isGhost { super.alphaValue = 0 }
        #endif
        ignoresMouseEvents = true
        // Needed so local mouseMoved monitors fire while the panel is interactive
        acceptsMouseMovedEvents = true
    }

    #if DEBUG
    /// In the state check a panel is really there, but nobody sees or clicks it.
    private var wantedAlpha: CGFloat = 1
    override var alphaValue: CGFloat {
        get { StateCheck.isGhost ? wantedAlpha : super.alphaValue }
        set { if StateCheck.isGhost { wantedAlpha = newValue } else { super.alphaValue = newValue } }
    }
    override var ignoresMouseEvents: Bool {
        get { super.ignoresMouseEvents }
        set { super.ignoresMouseEvents = newValue || StateCheck.isGhost }
    }
    #endif

    /// A question card takes typing (its "Other" answer). The panel never
    /// activates the app, so focus goes straight back to where it was.
    var acceptsTyping = false
    override var canBecomeKey: Bool { acceptsTyping }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        if let onCancel {
            onCancel()
        } else {
            orderOut(nil)
        }
    }
}

/// Event-driven hover tracking — fires only when the mouse actually moves
/// (no fixed-rate polling). Toggles `ignoresMouseEvents` so the panel
/// is click-through everywhere except the pill area. Drives hover state for SwiftUI.
class PillHoverMonitor: ObservableObject {
    @Published var isHovered = false

    /// A pointer on its way to a menu crosses the notch all day: it opens only
    /// once the pointer has stayed this long.
    private static let intent: TimeInterval = 0.12
    private var opening: DispatchWorkItem?

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private weak var panel: NotchPanel?

    /// Collapsed pill rect in screen coordinates — used to detect hover-in.
    var collapsedScreenRect: NSRect = .zero
    /// Expanded pill rect in screen coordinates — used to detect hover-out (prevents flicker).
    var expandedScreenRect: NSRect = .zero

    func start(panel: NotchPanel) {
        stop()
        self.panel = panel
        panel.ignoresMouseEvents = true

        // Global monitor: mouse moves over other apps (panel is click-through).
        // Local monitor: mouse moves over our own interactive panel.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            self?.update()
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            self?.update()
            return event
        }
        update()
    }

    func stop() {
        if let m = globalMonitor { NSEvent.removeMonitor(m) }
        if let m = localMonitor { NSEvent.removeMonitor(m) }
        globalMonitor = nil
        localMonitor = nil
        opening?.cancel()
        opening = nil
        panel?.ignoresMouseEvents = true
        // Nothing is watching the pointer now, so it can't be told to close later.
        if isHovered { isHovered = false }
    }

    private func update() {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation

        // When not hovered, check collapsed rect (tight to the pill)
        // When hovered, check expanded rect (so dropdown doesn't flicker)
        let checkRect = isHovered
            ? expandedScreenRect.insetBy(dx: -6, dy: -6)
            : collapsedScreenRect.insetBy(dx: -4, dy: -4)
        let inside = checkRect.contains(mouse)

        // Toggle ignoresMouseEvents: only interactive when mouse is over pill area.
        // Only on change: this runs on every mouse move anywhere on screen, and
        // each set is a WindowServer round trip.
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }

        if !inside {
            opening?.cancel()
            opening = nil
            if isHovered { isHovered = false }
        } else if !isHovered, opening == nil {
            let open = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.opening = nil
                if self.collapsedScreenRect.insetBy(dx: -4, dy: -4).contains(NSEvent.mouseLocation) { self.isHovered = true }
            }
            opening = open
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.intent, execute: open)
        }
    }

    func isWatching(_ panel: NotchPanel) -> Bool { self.panel === panel && globalMonitor != nil }

    deinit { stop() }
}

/// Lightweight event-driven hover monitor for the notification panel.
/// Makes the panel click-through except when the mouse is over the visible content.
class NotificationHoverMonitor {
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private weak var panel: NotchPanel?

    /// The visible notification rect in screen coordinates.
    var contentScreenRect: NSRect = .zero
    /// Called when the pointer enters or leaves the card.
    var onHoverChange: ((Bool) -> Void)?
    private(set) var inside = false

    func start(panel: NotchPanel) {
        stop()
        self.panel = panel
        panel.ignoresMouseEvents = true

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            self?.update()
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            self?.update()
            return event
        }
        update()
    }

    /// The card moved to another window; the pointer didn't.
    func move(to panel: NotchPanel) {
        self.panel = panel
        panel.ignoresMouseEvents = !inside
    }

    func stop() {
        if let m = globalMonitor { NSEvent.removeMonitor(m) }
        if let m = localMonitor { NSEvent.removeMonitor(m) }
        globalMonitor = nil
        localMonitor = nil
        panel?.ignoresMouseEvents = true
        inside = false
    }

    private func update() {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        let now = contentScreenRect.insetBy(dx: -4, dy: -4).contains(mouse)
        if panel.ignoresMouseEvents == now { panel.ignoresMouseEvents = !now }
        if now != inside {
            inside = now
            onHoverChange?(now)
        }
    }

    deinit { stop() }
}
