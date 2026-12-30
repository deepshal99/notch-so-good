#if DEBUG
import AppKit

/// `NotchSoGood --statecheck` runs the app's real logic for the tests in
/// HookInstaller/test_app.py: real hooks, real server, real windows, driven
/// over stdin and reporting as JSON. It keeps out of the way of an installed
/// copy (its own socket from NOTCHSOGOOD_SOCKET, no shortcuts, no sounds, no
/// updater, no hook installs) and of whoever is using the Mac (its windows are
/// see-through and let clicks pass, unless `--visible`). Debug builds only.
@MainActor
enum StateCheck {
    nonisolated static let isOn = CommandLine.arguments.contains("--statecheck")
    nonisolated static let isGhost = isOn && !CommandLine.arguments.contains("--visible")

    static func run() {
        // Never the installed app's socket.
        guard ProcessInfo.processInfo.environment["NOTCHSOGOOD_SOCKET"] != nil else {
            print("NOTCHSOGOOD_SOCKET isn't set"); exit(2)
        }
        let manager = NotificationManager.shared
        manager.soundEnabled = false
        PermissionServer.shared.start()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { manager.windowController.handleSpaceChange() }
        }
        // A driver that dies must not leave this running.
        DispatchQueue.main.asyncAfter(deadline: .now() + 240) { exit(3) }
        DispatchQueue.global().async {
            while let line = readLine() {
                guard let command = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                DispatchQueue.main.async { MainActor.assumeIsolated { perform(command) } }
            }
            exit(0)
        }
    }

    private static func perform(_ command: [String: Any]) {
        let manager = NotificationManager.shared, windows = manager.windowController
        switch command["do"] as? String {
        case "allow": windows.approveActivePermission()
        case "deny": windows.denyActivePermission()
        case "session": windows.allowActiveForSession()
        case "next": windows.showNextWaitingCard()
        case "respond":
            // What the card's own buttons send.
            guard let id = windows.activeRequestId else { break }
            switch command["with"] as? String {
            case "always": windows.respondFromCard(id, .allowAlways)
            case "note": windows.respondFromCard(id, .deny(note: command["text"] as? String))
            case "revise": windows.respondFromCard(id, .revisePlan(command["text"] as? String ?? ""))
            case "auto-accept": windows.respondFromCard(id, .approvePlan(acceptEdits: true))
            case "answer": windows.respondFromCard(id, .answer(command["answers"] as? [String: String] ?? [:]))
            default: break
            }
        case "late":
            // The request ends, and the click lands before its card is taken down.
            guard let id = windows.activeRequestId else { break }
            PermissionServer.shared.withdraw(requestId: id)
            windows.respondFromCard(id, .allow)
        case "reply":
            windows.reply(command["text"] as? String ?? "", to: command["session"] as? String ?? "") {}
        case "dismiss": windows.dismiss()
        case "settings":
            if let tab = command["tab"] as? String { NotificationCenter.default.post(name: SettingsView.showTab, object: tab) }
            else if command["close"] as? Bool == true { SettingsWindowController.shared.close() }
            else { SettingsWindowController.shared.showUnseen() }
        case "set":
            if let value = command["quietWhenWatching"] as? Bool { manager.quietWhenWatching = value }
            if let value = command["showOnPermission"] as? Bool { manager.showOnPermission = value }
            if let value = command["quiet"] as? Bool { manager.quietUntil = value ? Date().addingTimeInterval(3600) : nil }
            if let value = command["nudge"] as? Double { NotificationManager.nudgeInterval = value }
            if let value = command["wait"] as? Double { PermissionServer.defaultWait = value }
        case "state": report(state()); return
        default: break
        }
        report([:])
    }

    private static func state() -> [String: Any] {
        let manager = NotificationManager.shared, windows = manager.windowController
        var out: [String: Any] = [
            "listening": PermissionServer.shared.isListening,
            "sessions": manager.activeSessions.map { session in
                ["id": session.id, "status": session.status.rawValue, "line": SessionRowParts.line(for: session),
                 "inTerminal": session.waitingInTerminal, "unread": session.isUnread, "waiting": session.waitingSince != nil,
                 "title": session.taskTitle ?? ""] as [String: Any]
            },
            "queued": windows.queuedTitles,
            "gesture": windows.lastGesture, "receipt": windows.receiptText ?? "",
            "pill": windows.isShowingPill,
            "fullScreen": FullScreenSpace.isShowing(on: NotchGeometry.notchScreen ?? NSScreen.main),
            "windows": windows.visiblePanels.map { ["onThisSpace": $0.isOnActiveSpace, "number": $0.windowNumber] as [String: Any] },
        ]
        if let frame = SettingsWindowController.shared.frameForCheck {
            out["settings"] = ["height": frame.height, "top": frame.maxY, "bottom": frame.minY, "width": frame.width]
        }
        if let card = windows.cardOnScreen {
            out["card"] = ["title": card.title ?? "", "message": card.message, "detail": card.detail ?? "", "session": card.sessionId ?? "",
                           "type": "\(card.type)", "caution": card.caution?.label ?? "", "canReply": card.canReply,
                           "confirming": windows.isConfirming, "offersSession": card.offersSession, "always": card.alwaysRule?.label ?? ""]
        }
        return out
    }

    private static func report(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }
}
#endif
