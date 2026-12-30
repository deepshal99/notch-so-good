import AppKit

struct TerminalLauncher {
    /// Focus the app that owns an agent session, then raise the window whose
    /// title best matches the session's working directory.
    ///
    /// Resolution is ordered most-precise-first:
    ///  1. the hook process's ancestry — the terminal or IDE that literally
    ///     spawned the agent, resolved live via sysctl;
    ///  2. the bundle id the hook reported (`__CFBundleIdentifier`), which is
    ///     empty under tmux / ssh / most login shells;
    ///  3. a walk of known terminals and IDEs, as a last guess.
    ///
    /// If none of those is running we do nothing. Launching an unrelated
    /// Terminal window — the old fallback — looks exactly like "it took me
    /// somewhere that isn't my session".
    static func focusClaudeCode(
        sessionId: String? = nil,
        sourceBundleId: String? = nil,
        cwd: String? = nil,
        sourcePid: pid_t? = nil
    ) {
        #if DEBUG
        if StateCheck.isOn { return }          // never pull an app forward in a test
        #endif
        // The agent's terminal device pins the exact tab, even when several
        // sessions share a folder.
        let tty = sourcePid.flatMap(ProcessTree.tty(of:))
        guard let sourcePid, let paneTTY = tty, ProcessTree.isUnderTmux(sourcePid) else {
            bringForward(ownerPid: sourcePid, bundleId: sourceBundleId, tty: tty, cwd: cwd)
            return
        }
        // Under tmux, the pane gets selected and the terminal showing that tmux
        // session is the one to bring forward. tmux is asked off the main
        // thread: a stuck server must never freeze the notch.
        targetingQueue.async {
            let client = selectTmuxPane(tty: paneTTY)
            DispatchQueue.main.async {
                bringForward(ownerPid: client?.pid ?? sourcePid, bundleId: sourceBundleId, tty: client?.tty ?? paneTTY, cwd: cwd)
            }
        }
    }

    private static func bringForward(ownerPid: pid_t?, bundleId: String?, tty: String?, cwd: String?) {
        guard let app = resolveApp(sourcePid: ownerPid, sourceBundleId: bundleId) else { return }

        // Activate immediately so the click feels instant, then do the slower
        // tab/window targeting off the main thread.
        if !app.activate() {
            // A single retry covers the common "app was mid-launch" race.
            app.activate(options: [.activateAllWindows])
        }

        let bundleId = app.bundleIdentifier ?? ""
        let folder = NotchNotification.nonEmpty(cwd)
        targetingQueue.async {
            if let tty, focusTab(bundleId: bundleId, tty: tty) { return }
            guard let folder else { return }
            if !deepLinkToTab(bundleId: bundleId, cwd: folder) {
                raiseMatchingWindow(app: app, cwd: folder)
            }
        }
    }

    /// AppleScript and CLI round-trips can take hundreds of milliseconds; never
    /// run them on the main thread where they'd freeze the notch.
    private static let targetingQueue = DispatchQueue(label: "com.notchsogood.focus", qos: .userInitiated)

    // MARK: - Which app owns this session

    private static func resolveApp(sourcePid: pid_t?, sourceBundleId: String?) -> NSRunningApplication? {
        // 1. Live process ancestry — the strongest signal available.
        if let sourcePid, let owner = ProcessTree.owningApp(of: sourcePid), !owner.isTerminated {
            return owner
        }

        // 2. The bundle id the hook captured from the environment.
        if let bundleId = NotchNotification.nonEmpty(sourceBundleId),
           let app = runningApp(bundleId: bundleId) {
            return app
        }

        // 3. Known terminals and IDEs, most-specific first.
        for bundleId in knownApps {
            if let app = runningApp(bundleId: bundleId) { return app }
        }

        return nil
    }

    /// Whether the frontmost app is where agents run: a terminal, an editor,
    /// Conductor, or the app any live session belongs to.
    static func frontmostRunsAgents(sessionPids: [pid_t]) -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication else { return true }
        if let id = front.bundleIdentifier, knownApps.contains(id) { return true }
        return sessionPids.contains { ProcessTree.owningApp(of: $0)?.processIdentifier == front.processIdentifier }
    }

    private static func runningApp(bundleId: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
            .first { !$0.isTerminated }
    }

    private static let knownApps = [
        "com.google.antigravity",        // Antigravity IDE
        "com.conductor.app",             // Conductor
        "com.cursor.Cursor",             // Cursor
        "com.microsoft.VSCode",          // VS Code
        "com.todesktop.230313mzl4w4u92", // Cursor (alt ID)
        "com.mitchellh.ghostty",         // Ghostty
        "com.googlecode.iterm2",         // iTerm2
        "net.kovidgoyal.kitty",          // Kitty
        "dev.warp.Warp-Stable",          // Warp
        "io.alacritty",                  // Alacritty
        "com.github.wez.wezterm",        // WezTerm
        "co.zeit.hyper",                 // Hyper
        "com.raphaelamorim.rio",         // Rio
        "com.apple.Terminal",            // Terminal.app (last resort)
    ]

    // MARK: - Exact tab by terminal device

    /// Terminal and iTerm2 know each tab's tty: the one the agent runs on is
    /// the right tab, whatever its title or folder.
    private static func focusTab(bundleId: String, tty: String) -> Bool {
        let device = appleScriptString(tty)
        switch bundleId {
        case "com.apple.Terminal":
            return runAppleScript("""
            tell application "Terminal"
                repeat with w in windows
                    repeat with t from 1 to count of tabs of w
                        if tty of tab t of w is \(device) then
                            set selected tab of w to tab t of w
                            set index of w to 1
                            return true
                        end if
                    end repeat
                end repeat
            end tell
            return false
            """)
        case "com.googlecode.iterm2":
            return runAppleScript("""
            tell application "iTerm2"
                repeat with w in windows
                    tell w
                        repeat with t in tabs
                            repeat with s in sessions of t
                                if tty of s is \(device) then
                                    tell t to select
                                    tell s to select
                                    select w
                                    return true
                                end if
                            end repeat
                        end repeat
                    end tell
                end repeat
            end tell
            return false
            """)
        default:
            return false
        }
    }

    /// Select the tmux pane on `tty` and return the client (terminal) showing
    /// its session: its tty and pid, so that terminal and tab come forward.
    private static func selectTmuxPane(tty: String) -> (tty: String, pid: pid_t)? {
        guard let tmux = executablePath("tmux") else { return nil }
        let panes = String(decoding: run(tmux, ["list-panes", "-a", "-F", "#{pane_tty} #{session_name} #{window_id} #{pane_id}"]).output, as: UTF8.self)
        guard let pane = panes.split(separator: "\n").map({ $0.split(separator: " ").map(String.init) })
            .first(where: { $0.count == 4 && $0[0] == tty }) else { return nil }
        _ = run(tmux, ["select-window", "-t", pane[2]])
        _ = run(tmux, ["select-pane", "-t", pane[3]])
        let clients = String(decoding: run(tmux, ["list-clients", "-F", "#{client_tty} #{client_pid} #{client_session}"]).output, as: UTF8.self)
        guard let client = clients.split(separator: "\n").map({ $0.split(separator: " ").map(String.init) })
            .first(where: { $0.count == 3 && $0[2] == pane[1] }), let pid = pid_t(client[1]) else { return nil }
        return (client[0], pid)
    }

    // MARK: - Terminal-specific deep-linking

    /// Focus the exact tab/pane matching the cwd using terminal-specific APIs.
    /// Returns true only when the terminal confirmed a match.
    private static func deepLinkToTab(bundleId: String, cwd: String) -> Bool {
        switch bundleId {
        case "com.googlecode.iterm2":
            return focusITerm2Tab(cwd: cwd)
        case "com.apple.Terminal":
            return focusTerminalTab(cwd: cwd)
        case "net.kovidgoyal.kitty":
            return focusKittyWindow(cwd: cwd)
        case "com.github.wez.wezterm":
            return focusWezTermTab(cwd: cwd)
        case "com.mitchellh.ghostty":
            return focusGhosttyTerminal(cwd: cwd)
        default:
            return false
        }
    }

    // MARK: - iTerm2: AppleScript tab focus by cwd

    private static func focusITerm2Tab(cwd: String) -> Bool {
        // iTerm2 exposes each session's working directory as the "path" variable.
        let escaped = appleScriptString(cwd)
        let script = """
        tell application "iTerm2"
            repeat with w in windows
                tell w
                    repeat with t in tabs
                        tell t
                            repeat with s in sessions
                                tell s
                                    set p to variable named "path"
                                    if p is equal to \(escaped) then
                                        select
                                        tell t to select
                                        return true
                                    end if
                                end tell
                            end repeat
                        end tell
                    end repeat
                end tell
            end repeat
        end tell
        return false
        """
        return runAppleScript(script)
    }

    // MARK: - Terminal.app: AppleScript tab focus by cwd

    private static func focusTerminalTab(cwd: String) -> Bool {
        // Terminal.app puts the directory (or its leaf) in the tab's name.
        let escapedPath = appleScriptString(cwd)
        let escapedProject = appleScriptString((cwd as NSString).lastPathComponent)
        let script = """
        tell application "Terminal"
            repeat with w in windows
                repeat with t from 1 to count of tabs of w
                    set tabName to name of tab t of w
                    if tabName contains \(escapedPath) or tabName contains \(escapedProject) then
                        set selected tab of w to tab t of w
                        set index of w to 1
                        return true
                    end if
                end repeat
            end repeat
        end tell
        return false
        """
        return runAppleScript(script)
    }

    // MARK: - Ghostty: AppleScript terminal focus by working directory (1.3+)

    private static func focusGhosttyTerminal(cwd: String) -> Bool {
        // The session's folder exactly, else a terminal inside it.
        let exact = appleScriptString(cwd)
        let inside = appleScriptString(cwd.hasSuffix("/") ? cwd : cwd + "/")
        let script = """
        tell application "Ghostty"
            set matches to every terminal whose working directory is \(exact)
            if (count of matches) = 0 then
                set matches to every terminal whose working directory starts with \(inside)
            end if
            if (count of matches) = 0 then return false
            focus (item 1 of matches)
            return true
        end tell
        """
        return runAppleScript(script)
    }

    // MARK: - Kitty: remote control window focus by cwd

    private static func focusKittyWindow(cwd: String) -> Bool {
        // `kitty @ focus-window --match cwd:…` needs the real binary path: a
        // GUI-launched app inherits a bare PATH, so `/usr/bin/env kitty` — what
        // this used to do — never resolved and the deep link silently never ran.
        guard let kitty = executablePath(
            "kitty",
            extraCandidates: ["/Applications/kitty.app/Contents/MacOS/kitty"]
        ) else { return false }
        return run(kitty, ["@", "focus-window", "--match", "cwd:\(cwd)"]).status == 0
    }

    // MARK: - WezTerm: CLI pane activation by cwd

    private static func focusWezTermTab(cwd: String) -> Bool {
        guard let wezterm = executablePath(
            "wezterm",
            extraCandidates: ["/Applications/WezTerm.app/Contents/MacOS/wezterm"]
        ) else { return false }

        let listed = run(wezterm, ["cli", "list", "--format", "json"])
        guard listed.status == 0,
              let panes = try? JSONSerialization.jsonObject(with: listed.output) as? [[String: Any]] else {
            return false
        }

        var bestPaneId: Int?
        var bestScore = 0
        for pane in panes {
            guard let paneCwd = pane["cwd"] as? String,
                  let paneId = pane["pane_id"] as? Int else { continue }
            // WezTerm reports cwd as a file:// URL on some versions.
            let normalized = URL(string: paneCwd)?.path ?? paneCwd
            let score = WindowMatcher.score(candidate: normalized, cwd: cwd)
            if score > bestScore {
                bestScore = score
                bestPaneId = paneId
            }
        }

        guard let paneId = bestPaneId else { return false }
        return run(wezterm, ["cli", "activate-pane", "--pane-id", "\(paneId)"]).status == 0
    }

    // MARK: - Window-level targeting via Accessibility API

    /// Find and raise the window whose title best matches the session's cwd.
    /// Silently does nothing without Accessibility access — the menu bar shows a
    /// prompt for that.
    private static func raiseMatchingWindow(app: NSRunningApplication, cwd: String) {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)

        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else {
            return
        }

        var bestWindow: AXUIElement?
        var bestScore = 0

        for window in windows {
            var titleRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success,
                  let title = titleRef as? String else {
                continue
            }
            let score = WindowMatcher.score(candidate: title, cwd: cwd)
            if score > bestScore {
                bestScore = score
                bestWindow = window
            }
        }

        guard let window = bestWindow else { return }
        // Raise alone often leaves the window unfocused; make it main too.
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
    }

    // MARK: - Process helpers

    /// Locate a CLI tool without relying on PATH, which is near-empty for
    /// GUI-launched apps.
    private static func executablePath(_ name: String, extraCandidates: [String] = []) -> String? {
        let dirs = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            NSHomeDirectory() + "/.local/bin",
            NSHomeDirectory() + "/bin",
        ]
        let candidates = dirs.map { $0 + "/" + name } + extraCandidates
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Run a tool and read its output, giving up after `timeout`: these talk
    /// to other apps, and one that hangs would block every jump after it.
    private static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 2) -> (status: Int32, output: Data) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
        } catch {
            return (-1, Data())
        }
        let limit = DispatchWorkItem { if task.isRunning { task.terminate() } }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout, execute: limit)
        // Read before waiting so a chatty tool can't fill the pipe and deadlock.
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        limit.cancel()
        return (task.terminationReason == .exit ? task.terminationStatus : -1, output)
    }

    /// Quote and escape a value for embedding in AppleScript source.
    private static func appleScriptString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// Runs an AppleScript and returns true if the script returned `true`.
    /// Through `osascript`, because NSAppleScript isn't safe off the main
    /// thread and these run on the targeting queue.
    private static func runAppleScript(_ source: String) -> Bool {
        // Longer: the first time, macOS asks whether we may control the app.
        let result = run("/usr/bin/osascript", ["-e", source], timeout: 60)
        guard result.status == 0 else { return false }
        return String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }
}
