import Foundation
import AppKit
import SwiftUI

@MainActor
class NotificationManager: ObservableObject {
    static let shared = NotificationManager()

    @Published var soundEnabled: Bool {
        didSet {
            UserDefaults.standard.set(soundEnabled, forKey: "soundEnabled")
            SoundManager.shared.isEnabled = soundEnabled
        }
    }
    /// Sound only for what blocks an agent (approvals, questions, errors).
    @Published var soundOnlyWhenBlocked: Bool {
        didSet {
            UserDefaults.standard.set(soundOnlyWhenBlocked, forKey: "soundOnlyWhenBlocked")
            SoundManager.shared.onlyWhenBlocked = soundOnlyWhenBlocked
        }
    }
    /// Keep the notch UI out of screen shares, recordings and screenshots.
    @Published var hideFromCapture: Bool {
        didSet {
            UserDefaults.standard.set(hideFromCapture, forKey: "hideFromCapture")
            windowController.applyCaptureVisibility()
            MenuBarController.shared.applyCaptureVisibility()
        }
    }
    nonisolated static var hiddenFromCapture: Bool { UserDefaults.standard.bool(forKey: "hideFromCapture") }
    @Published var showOnComplete: Bool {
        didSet { UserDefaults.standard.set(showOnComplete, forKey: "showOnComplete") }
    }
    @Published var showOnQuestion: Bool {
        didSet { UserDefaults.standard.set(showOnQuestion, forKey: "showOnQuestion") }
    }
    @Published var showOnPermission: Bool {
        didSet { UserDefaults.standard.set(showOnPermission, forKey: "showOnPermission") }
    }
    @Published var showSessionPill: Bool {
        didSet {
            UserDefaults.standard.set(showSessionPill, forKey: "showSessionPill")
            if !showSessionPill {
                windowController.hideSessionPill()
            } else if hasActiveSession {
                refreshPill()
            }
        }
    }
    @Published var nudgeEnabled: Bool {
        didSet { UserDefaults.standard.set(nudgeEnabled, forKey: "nudgeEnabled") }
    }
    @Published var telemetryEnabled: Bool {
        didSet { UserDefaults.standard.set(telemetryEnabled, forKey: "telemetryEnabled") }
    }
    /// Show a session's notch UI on the display its terminal is on. Off pins
    /// everything to the built-in notch screen (the old behaviour).
    @Published var followActiveDisplay: Bool {
        didSet {
            UserDefaults.standard.set(followActiveDisplay, forKey: "followActiveDisplay")
            displayCache.removeAll()
            refreshPill()
        }
    }

    /// Don't announce a finished turn when its window is already in front of you.
    @Published var quietWhenWatching: Bool {
        didSet { UserDefaults.standard.set(quietWhenWatching, forKey: "quietWhenWatching") }
    }
    /// Over another app's full screen, show only what needs an answer.
    @Published var quietInFullScreen: Bool {
        didSet { UserDefaults.standard.set(quietInFullScreen, forKey: "quietInFullScreen") }
    }
    /// "Quiet for an hour": no sounds and no finished cards until then.
    /// Approvals and questions still show, silently.
    @Published var quietUntil: Date? {
        didSet {
            SoundManager.shared.quietUntil = quietUntil
            quietTimer?.invalidate()
            quietTimer = quietUntil.map { until in
                Timer.scheduledTimer(withTimeInterval: max(0, until.timeIntervalSinceNow), repeats: false) { [weak self] _ in
                    Task { @MainActor in self?.quietUntil = nil }
                }
            }
        }
    }
    private var quietTimer: Timer?
    var isQuiet: Bool { quietUntil.map { $0 > Date() } ?? false }

    /// True when any session is waiting on the user (drives menu bar attention state).
    var needsAttention: Bool {
        activeSessions.contains { $0.status == .needsInput || $0.status == .needsPermission }
    }

    // Active session tracking — supports multiple concurrent sessions
    struct SubagentInfo: Identifiable, Equatable {
        let id: String             // subagent/task ID
        let parentSessionId: String
        var description: String    // short task description
        var status: SessionStatus
        let startTime: Date
    }

    /// How a session's last turn ended, kept until you've seen it or it moves on.
    struct FinishedTurn: Equatable {
        let message: String
        let at: Date
        let canReply: Bool
        /// You've opened, answered or read its card.
        var seen = false
    }

    struct SessionInfo: Identifiable, Equatable {
        let id: String
        let startTime: Date
        var projectName: String   // sanitized cwd or short UUID fallback
        /// The repository it works in, so a repo's worktrees group together.
        var repoName: String?
        var status: SessionStatus
        var lastMessage: String?
        var sourceBundleId: String?  // bundle ID of the terminal/IDE that owns this session
        var sourcePid: pid_t?        // a hook pid, for resolving the owning app by ancestry
        var cwd: String?             // working directory for window matching
        var activeToolName: String?  // currently running tool (for phase label)
        var activeToolDetail: String? // short detail about the tool (file path, command)
        var subagents: [SubagentInfo] = []
        var agentSource: AgentSource = .claude
        var permissionMode: PermissionMode = .standard
        /// What it's working on, from the user's prompts (see TaskTitle).
        var taskTitle: String?
        /// This turn's work, for the finished card: files written, and how the
        /// last test run went ("passed" / "failed").
        var turnEdited: Set<String> = []
        var turnTests: String?
        /// The agent's own checklist (Codex's plan, Claude's task list), when it keeps one.
        var plan: [PlanStep] = []
        /// Since when it's been waiting on you.
        var waitingSince: Date?
        /// It's asking in its own terminal, not on a card (the card was sent
        /// there, or ran out of time).
        var waitingInTerminal = false
        var finished: FinishedTurn?
        /// A finished turn you haven't looked at yet.
        var isUnread: Bool { status == .completed && finished?.seen == false }
        /// How full its context is (tokens used, window), and whether the
        /// window is known or assumed (200k).
        var context: ContextUsage?
        var contextPercent: Int? { context.map { min(100, Int((Double($0.used) / Double(max($0.window, 1)) * 100).rounded())) } }

        /// "Step 3 of 7 · Writing tests" while a plan is under way.
        var planLine: String? {
            guard plan.count > 1, plan.contains(where: { $0.status != "completed" }) else { return nil }
            let done = plan.filter { $0.status == "completed" }.count
            let current = plan.first { $0.status == "in_progress" } ?? plan.first { $0.status != "completed" }
            return "Step \(min(done + 1, plan.count)) of \(plan.count)" + (current.map { " · \($0.title)" } ?? "")
        }

        /// (steps done, steps) while a plan is under way.
        var planProgress: (done: Int, total: Int)? {
            guard planLine != nil else { return nil }
            return (plan.filter { $0.status == "completed" }.count, plan.count)
        }
    }

    @Published var activeSessions: [SessionInfo] = []

    /// Sessions ordered by how much they need the user. The collapsed pill shows
    /// only `first`, so a session waiting on approval has to outrank one that's
    /// merely working — otherwise the notch cheerfully reports "Working" while
    /// another session sits blocked.
    var orderedSessions: [SessionInfo] {
        activeSessions.enumerated()
            .sorted { lhs, rhs in
                let l = lhs.element.status.attentionPriority
                let r = rhs.element.status.attentionPriority
                if l != r { return l > r }
                return lhs.offset < rhs.offset   // stable: keep arrival order within a tier
            }
            .map(\.element)
    }

    var primarySession: SessionInfo? { orderedSessions.first }

    /// The live permission mode for a session, defaulting to standard when we
    /// have never seen an event for it.
    func permissionMode(for sessionId: String?) -> PermissionMode {
        guard let sid = NotchNotification.nonEmpty(sessionId),
              let session = activeSessions.first(where: { $0.id == sid }) else { return .standard }
        return session.permissionMode
    }

    /// Resolved display per session. The AX query behind this is far too costly
    /// to repeat on every hook event, and the answer only changes when the user
    /// drags a window to another screen.
    /// Nil: asked, and couldn't tell (then the notch's own screen is used).
    private var displayCache: [String: (id: CGDirectDisplayID?, at: Date)] = [:]
    /// A window moving to another display almost always goes with switching
    /// apps, which clears the cache (see init); between switches the answer
    /// holds, and asking costs Accessibility round trips on the main thread.
    private let displayCacheTTL: TimeInterval = 30

    /// Which screen a session's notch UI should appear on, or nil to use the
    /// built-in notch screen.
    func targetScreen(for session: SessionInfo?) -> NSScreen? {
        guard followActiveDisplay, let session else { return nil }

        if let hit = displayCache[session.id], Date().timeIntervalSince(hit.at) < displayCacheTTL {
            return hit.id.flatMap(NotchGeometry.screen(withDisplayID:))
        }
        // One screen: nothing to work out, and nothing to ask Accessibility.
        let screen = NSScreen.screens.count < 2 ? nil : DisplayRouter.screen(
            sourcePid: session.sourcePid,
            sourceBundleId: session.sourceBundleId
        )
        displayCache[session.id] = (screen?.displayID, Date())
        return screen
    }

    /// Display arrangement changed — every cached answer is suspect.
    func invalidateDisplayCache() {
        displayCache.removeAll()
    }

    private var endSessionWorkItems: [String: DispatchWorkItem] = [:]
    private var sessionTimeoutTimers: [String: Timer] = [:]
    private let sessionTimeoutInterval: TimeInterval = 3600 // 1 hour without any activity
    private var nudgeTimers: [String: Timer] = [:]
    /// Shortened by the state check (see StateCheck.swift).
    static var nudgeInterval: TimeInterval = 120
    /// Sessions that ended a moment ago: their last background events can still
    /// arrive, and must not bring them back.
    private var recentlyEnded: [String: Date] = [:]

    // Anti-spam: Claude Code re-fires idle/permission Notification events every
    // ~60s while waiting. Without this, every re-fire is a fresh popup + sound.
    private var lastPopupAt: [String: Date] = [:]      // "sid|type" -> last time we showed it
    private var mutedKeys: Set<String> = []            // muted after the user addressed one
    private let repeatPopupCooldown: TimeInterval = 180
    let windowController = NotchWindowController()

    init() {
        let defaults = UserDefaults.standard

        if defaults.object(forKey: "soundEnabled") == nil {
            defaults.set(true, forKey: "soundEnabled")
        }
        if defaults.object(forKey: "showOnComplete") == nil {
            defaults.set(true, forKey: "showOnComplete")
        }
        if defaults.object(forKey: "showOnQuestion") == nil {
            defaults.set(true, forKey: "showOnQuestion")
        }
        if defaults.object(forKey: "showOnPermission") == nil {
            defaults.set(true, forKey: "showOnPermission")
        }
        if defaults.object(forKey: "showSessionPill") == nil {
            defaults.set(true, forKey: "showSessionPill")
        }
        if defaults.object(forKey: "nudgeEnabled") == nil {
            defaults.set(true, forKey: "nudgeEnabled")
        }
        if defaults.object(forKey: "telemetryEnabled") == nil {
            defaults.set(true, forKey: "telemetryEnabled")
        }
        if defaults.object(forKey: "followActiveDisplay") == nil {
            defaults.set(true, forKey: "followActiveDisplay")
        }

        if defaults.object(forKey: "quietWhenWatching") == nil {
            defaults.set(true, forKey: "quietWhenWatching")
        }

        quietWhenWatching = defaults.bool(forKey: "quietWhenWatching")
        quietInFullScreen = defaults.bool(forKey: "quietInFullScreen")
        soundEnabled = defaults.bool(forKey: "soundEnabled")
        soundOnlyWhenBlocked = defaults.bool(forKey: "soundOnlyWhenBlocked")
        hideFromCapture = defaults.bool(forKey: "hideFromCapture")
        showOnComplete = defaults.bool(forKey: "showOnComplete")
        showOnQuestion = defaults.bool(forKey: "showOnQuestion")
        showOnPermission = defaults.bool(forKey: "showOnPermission")
        showSessionPill = defaults.bool(forKey: "showSessionPill")
        nudgeEnabled = defaults.bool(forKey: "nudgeEnabled")
        telemetryEnabled = defaults.bool(forKey: "telemetryEnabled")
        followActiveDisplay = defaults.bool(forKey: "followActiveDisplay")

        SoundManager.shared.isEnabled = soundEnabled
        SoundManager.shared.onlyWhenBlocked = soundOnlyWhenBlocked

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { _ in Task { @MainActor in NotificationManager.shared.invalidateDisplayCache() } }

        // Sessions whose terminal is gone (tab closed, agent killed) send no
        // SessionEnd; drop them as soon as their session leader exits.
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            Task { @MainActor in NotificationManager.shared.sweepEndedSessions() }
        }
    }

    private func sweepEndedSessions() {
        for session in activeSessions {
            guard let pid = session.sourcePid, pid > 1 else { continue }
            if kill(pid, 0) != 0 && errno == ESRCH { endSession(sessionId: session.id) }
        }
    }

    // MARK: - Session lifecycle

    // Names that aren't useful as session labels
    private static let unhelpfulNames: Set<String> = [
        "/", "~", "tmp", "var", "etc", "usr", "bin", "opt", "home", "root",
        "Desktop", "Documents", "Downloads",
    ]

    // Generic container folders that shouldn't appear as parent context
    private static let genericParents: Set<String> = [
        "Documents", "Desktop", "Downloads", "Projects", "repos", "Repos",
        "code", "Code", "dev", "Dev", "src", "workspace", "workspaces",
        "Workspace", "Workspaces", "Sites", "sites", "home", "Home",
        "Users", "tmp", "var", "opt",
    ]

    private func sanitizedProjectName(_ raw: String?, sessionId: String) -> String {
        guard let raw, !raw.isEmpty else {
            return String(sessionId.prefix(6))
        }
        // Walk up from the last component, skipping generic/unhelpful folders
        let components = raw.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let home = NSHomeDirectory()
        let homeBase = (home as NSString).lastPathComponent

        // Get the project folder (last component)
        guard let project = components.last,
              !Self.unhelpfulNames.contains(project),
              project != homeBase else {
            return String(sessionId.prefix(6))
        }

        // Find a meaningful parent (skip generic containers)
        if components.count >= 2 {
            let parent = components[components.count - 2]
            if !Self.genericParents.contains(parent) && parent != homeBase {
                return "\(parent) / \(project)"
            }
        }

        return project
    }

    /// Single ingress for every hook event.
    ///
    /// Creates the session if we've never seen it — the app may have launched
    /// mid-session, or SessionStart may have been missed — and otherwise merges
    /// in whatever metadata this event carries. Previously every handler bailed
    /// out on an unknown session id, so a session that started before the app
    /// did stayed invisible and all its status updates were silently dropped.
    ///
    /// Sessions are tracked even when the pill is switched off: the menu bar
    /// card, the attention dot and permission routing all depend on this state.
    @discardableResult
    func adoptSession(
        sessionId: String?,
        cwd: String? = nil,
        sourceBundleId: String? = nil,
        sourcePid: pid_t? = nil,
        permissionMode: PermissionMode? = nil,
        sourceApp: String? = nil,
        model: String? = nil,
        startsSession: Bool = false
    ) -> Int? {
        guard let sid = NotchNotification.nonEmpty(sessionId) else { return nil }
        if let ended = recentlyEnded[sid] {
            if !startsSession, Date().timeIntervalSince(ended) < 10 { return nil }
            recentlyEnded[sid] = nil
        }

        // Cancel any pending end for this session
        endSessionWorkItems[sid]?.cancel()
        endSessionWorkItems.removeValue(forKey: sid)

        let resolvedCwd = NotchNotification.nonEmpty(cwd)

        if let idx = activeSessions.firstIndex(where: { $0.id == sid }) {
            if let resolvedCwd {
                // Every hook event lands here: read the repo only when the folder changes.
                if activeSessions[idx].cwd != resolvedCwd || activeSessions[idx].repoName == nil {
                    activeSessions[idx].repoName = GitBranch.repoName(in: resolvedCwd)
                }
                activeSessions[idx].cwd = resolvedCwd
                activeSessions[idx].projectName = sanitizedProjectName(resolvedCwd, sessionId: sid)
            }
            if let bundleId = NotchNotification.nonEmpty(sourceBundleId) {
                activeSessions[idx].sourceBundleId = bundleId
            }
            if let sourcePid, sourcePid > 0 {
                activeSessions[idx].sourcePid = sourcePid
            }
            if let permissionMode {
                activeSessions[idx].permissionMode = permissionMode
            }
            // Only overwrite the agent when this event actually identifies one —
            // detect() defaults to .claude, which would clobber a known Codex session.
            if sourceApp != nil || model != nil {
                activeSessions[idx].agentSource = AgentSource.detect(sourceApp: sourceApp, model: model)
            }
            resetSessionTimeout(sessionId: sid)
            return idx
        }

        var session = SessionInfo(
            id: sid,
            startTime: Date(),
            projectName: sanitizedProjectName(resolvedCwd, sessionId: sid),
            status: .running,
            sourceBundleId: NotchNotification.nonEmpty(sourceBundleId),
            sourcePid: sourcePid,
            cwd: resolvedCwd,
            agentSource: AgentSource.detect(sourceApp: sourceApp, model: model)
        )
        if let permissionMode { session.permissionMode = permissionMode }
        session.repoName = GitBranch.repoName(in: resolvedCwd)
        activeSessions.append(session)
        Telemetry.shared.noteSession(agent: session.agentSource)

        // Claude's transcript says when a turn was interrupted.
        if session.agentSource == .claude { SessionFileWatcher.shared.startWatching(sessionId: sid, cwd: resolvedCwd) }

        // Safety timeout — auto-end session after 1 hour of silence to prevent zombie pills
        resetSessionTimeout(sessionId: sid)
        return activeSessions.count - 1
    }

    func startSession(
        sessionId: String?,
        displayName: String? = nil,
        sourceBundleId: String? = nil,
        sourcePid: pid_t? = nil,
        permissionMode: PermissionMode? = nil,
        sourceApp: String? = nil,
        model: String? = nil
    ) {
        adoptSession(
            sessionId: sessionId ?? UUID().uuidString,
            cwd: displayName,
            sourceBundleId: sourceBundleId,
            sourcePid: sourcePid,
            permissionMode: permissionMode,
            sourceApp: sourceApp,
            model: model,
            startsSession: true
        )
        refreshPill()
    }

    /// (Re)arm the zombie-pill timeout. Called on every event so long active sessions survive.
    private func resetSessionTimeout(sessionId sid: String) {
        sessionTimeoutTimers[sid]?.invalidate()
        sessionTimeoutTimers[sid] = Timer.scheduledTimer(withTimeInterval: sessionTimeoutInterval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // A session whose agent we can see is alive isn't a zombie, however
                // quiet (a long build, a wait on you): the sweep ends it when the
                // agent exits. The timeout is only for sessions we can't check.
                if let pid = self.activeSessions.first(where: { $0.id == sid })?.sourcePid, pid > 1, kill(pid, 0) == 0 {
                    self.resetSessionTimeout(sessionId: sid)
                } else {
                    self.endSession(sessionId: sid)
                }
            }
        }
    }

    /// End exactly one session. A missing or empty id is ignored rather than
    /// treated as "end everything" — hooks send `""` for unknown fields, and one
    /// malformed SessionEnd used to be able to wipe every tracked session.
    func endSession(sessionId: String?) {
        guard let sid = NotchNotification.nonEmpty(sessionId) else { return }

        if activeSessions.contains(where: { $0.id == sid }) { recentlyEnded[sid] = Date() }
        recentlyEnded = recentlyEnded.filter { Date().timeIntervalSince($0.value) < 10 }
        activeSessions.removeAll { $0.id == sid }
        contextWarned.remove(sid)
        endSessionWorkItems.removeValue(forKey: sid)
        sessionTimeoutTimers[sid]?.invalidate()
        sessionTimeoutTimers.removeValue(forKey: sid)
        nudgeTimers[sid]?.invalidate()
        nudgeTimers.removeValue(forKey: sid)
        clearPopupState(sessionId: sid)
        displayCache.removeValue(forKey: sid)
        SessionFileWatcher.shared.stopWatching(sessionId: sid)

        if activeSessions.isEmpty {
            windowController.hideSessionPill()
            // The last session is over: a good moment for "update ready".
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { Updates.shared.announceIfQuiet() }
        } else {
            refreshPill()
        }
    }

    func limitsDidChange() {
        if hasActiveSession { refreshPill() }
    }

    private func refreshPill() {
        guard showSessionPill, let primary = primarySession else {
            if windowController.isShowingPill { windowController.hideSessionPill() }
            return
        }
        windowController.showSessionPill(
            sessions: orderedSessions,
            primaryStartTime: primary.startTime,
            screen: targetScreen(for: primary)
        )
    }

    var hasActiveSession: Bool {
        !activeSessions.isEmpty
    }

    // MARK: - Notifications

    /// `blocked` is false when it's waiting because you stopped it: true to say
    /// so, but nothing to remind you about.
    func updateSessionStatus(sessionId: String?, status: SessionStatus, message: String? = nil, blocked: Bool = true) {
        guard let sid = NotchNotification.nonEmpty(sessionId),
              let idx = adoptSession(sessionId: sid) else { return }
        let oldStatus = activeSessions[idx].status
        setStatus(status, at: idx)
        // Session moved on — the previous waiting spell is over, unmute its alerts
        if status == .running || status == .completed {
            clearPopupState(sessionId: sid)
        }
        if let msg = message {
            activeSessions[idx].lastMessage = msg
        }
        // Clear transient state when session completes or goes idle
        if status == .completed || status == .needsInput {
            activeSessions[idx].activeToolName = nil
            activeSessions[idx].activeToolDetail = nil
        }
        if status == .completed {
            activeSessions[idx].subagents.removeAll()
        }
        resetSessionTimeout(sessionId: sid)
        // Only arm the nudge when ENTERING a waiting state — repeated same-status
        // events (Claude re-fires them every minute) must not re-arm it.
        if oldStatus != status {
            scheduleNudgeIfNeeded(sessionId: sid, status: blocked ? status : .running)
        }
        refreshPill()
    }

    /// Every status change goes through here, so what hangs off it (how long
    /// it's waited, whether it's unread) can't be forgotten.
    private func setStatus(_ status: SessionStatus, at idx: Int) {
        let waiting = status == .needsInput || status == .needsPermission
        if !waiting {
            activeSessions[idx].waitingSince = nil
            activeSessions[idx].waitingInTerminal = false
        } else if activeSessions[idx].waitingSince == nil {
            activeSessions[idx].waitingSince = Date()
        }
        if status != .completed { activeSessions[idx].finished = nil }
        activeSessions[idx].status = status
    }

    /// You've read (or answered, or gone to) a finished session: no longer unread.
    func markSeen(sessionId: String?) {
        guard let idx = activeSessions.firstIndex(where: { $0.id == sessionId }),
              activeSessions[idx].finished?.seen == false else { return }
        activeSessions[idx].finished?.seen = true
        refreshPill()
    }

    /// Bring a finished session's card back, to read it again or reply.
    func reopenFinished(sessionId: String) {
        guard let session = activeSessions.first(where: { $0.id == sessionId }), let finished = session.finished else { return }
        windowController.showNotification(
            NotchNotification(type: .complete, message: finished.message, sessionId: sessionId,
                              canReply: finished.canReply && Replies.shared.listening.contains(sessionId)),
            sessionSourceBundleId: session.sourceBundleId, sessionCwd: session.cwd,
            sessionSourcePid: session.sourcePid, screen: targetScreen(for: session), asked: true
        )
    }

    /// Go to where a session runs.
    func open(session: SessionInfo) {
        markSeen(sessionId: session.id)
        TerminalLauncher.focusClaudeCode(sessionId: session.id, sourceBundleId: session.sourceBundleId,
                                         cwd: session.cwd, sourcePid: session.sourcePid)
    }

    // MARK: - Popup dedupe / mute

    private func popupKey(_ sessionId: String?, _ type: NotificationType) -> String {
        "\(sessionId ?? "-")|\(type.rawValue)"
    }

    private func clearPopupState(sessionId: String) {
        mutedKeys = mutedKeys.filter { !$0.hasPrefix("\(sessionId)|") }
        lastPopupAt = lastPopupAt.filter { !$0.key.hasPrefix("\(sessionId)|") }
    }

    /// User clicked or explicitly dismissed a popup — stay quiet about this
    /// session+type until the session actually moves on.
    func muteRepeats(sessionId: String?, type: NotificationType) {
        guard sessionId != nil else { return }
        mutedKeys.insert(popupKey(sessionId, type))
    }

    /// One of a session's cards is gone: answered, withdrawn, or (with
    /// `stillWaitingInTerminal`) now asking in the agent's own prompt. The
    /// session is only running again once nothing of its is waiting.
    func permissionResolved(sessionId: String?, stillWaitingInTerminal: Bool = false) {
        guard let sid = NotchNotification.nonEmpty(sessionId),
              let idx = activeSessions.firstIndex(where: { $0.id == sid }) else { return }
        guard !PermissionServer.shared.hasPending(sessionId: sid) else { return }
        if stillWaitingInTerminal, [.needsPermission, .running].contains(activeSessions[idx].status) {
            setStatus(.needsPermission, at: idx)
            activeSessions[idx].waitingInTerminal = true
            scheduleNudgeIfNeeded(sessionId: sid, status: .needsPermission)
            refreshPill()
            return
        }
        if activeSessions[idx].status == .needsPermission { setStatus(.running, at: idx) }
        nudgeTimers[sid]?.invalidate()
        nudgeTimers.removeValue(forKey: sid)
        clearPopupState(sessionId: sid)
        refreshPill()
    }

    /// Should this popup be suppressed as a repeat of one already shown/addressed?
    private func isRepeatPopup(_ notification: NotchNotification) -> Bool {
        // Interactive permission cards are always distinct real requests, and
        // the app's own heads-ups (no session) are each distinct news: muting
        // one must never silence the next ("80% used", then "used up").
        guard !notification.isInteractivePermission, notification.sessionId != nil else { return false }
        let key = popupKey(notification.sessionId, notification.type)
        if mutedKeys.contains(key) { return true }
        if let last = lastPopupAt[key], Date().timeIntervalSince(last) < repeatPopupCooldown {
            return true
        }
        return false
    }

    // MARK: - Nudge (gentle re-alert when a session waits too long)

    private func scheduleNudgeIfNeeded(sessionId sid: String, status: SessionStatus) {
        nudgeTimers[sid]?.invalidate()
        nudgeTimers.removeValue(forKey: sid)
        guard nudgeEnabled, status == .needsInput || status == .needsPermission else { return }

        nudgeTimers[sid] = Timer.scheduledTimer(withTimeInterval: Self.nudgeInterval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      let session = self.activeSessions.first(where: { $0.id == sid }),
                      session.status == .needsInput || session.status == .needsPermission else { return }
                // Its card is already up (or next in line): a second one saying
                // so would only pile on. Sound it again instead.
                if PermissionServer.shared.hasPending(sessionId: sid) {
                    SoundManager.shared.play(for: .permission)
                    return
                }
                guard !self.isQuiet else { return }
                let notification = NotchNotification(
                    type: .general,
                    message: session.waitingInTerminal
                        ? "\(session.projectName) is asking in its own window, and can't continue until you answer."
                        : "\(session.projectName) can't continue until you answer.",
                    title: NotchNotification.nudgeTitle,
                    sessionId: sid
                )
                self.windowController.showNotification(
                    notification,
                    sessionSourceBundleId: session.sourceBundleId,
                    sessionCwd: session.cwd,
                    sessionSourcePid: session.sourcePid,
                    screen: self.targetScreen(for: session)
                )
            }
        }
    }

    /// Claude Code's "waiting for your input", a minute after a turn ends. The
    /// finished card already said that, so it only means something for a
    /// session we thought was still working.
    func handleIdlePrompt(_ notification: NotchNotification) {
        guard let session = activeSessions.first(where: { $0.id == notification.sessionId }),
              session.status == .running, session.activeToolName == nil,
              session.subagents.allSatisfy({ $0.status != .running }) else { return }
        handleNotification(notification)
    }

    func handleNotification(_ notification: NotchNotification) {
        Tour.shared.yield()
        // A session whose agent decides for itself (bypass / auto / plan) never
        // needs a permission gate from us. Claude Code still fires its own
        // Notification event in those modes, and echoing it here is the
        // double-prompt users see after switching to bypass mode.
        if notification.type == .permission,
           permissionMode(for: notification.sessionId).suppressesPrompts {
            return
        }

        let isRepeat = isRepeatPopup(notification)

        // Track the session even if we missed its SessionStart. (Nil: it has
        // just ended, and this is one of its last events landing late.)
        if notification.sessionId != nil, adoptSession(sessionId: notification.sessionId) == nil { return }

        // Update session status based on notification type
        if let sid = notification.sessionId {
            switch notification.type {
            case .question:
                updateSessionStatus(sessionId: sid, status: .needsInput, message: notification.message)
            case .permission:
                updateSessionStatus(sessionId: sid, status: .needsPermission, message: notification.message)
                if !notification.isInteractivePermission, !PermissionServer.shared.hasPending(sessionId: sid),
                   let idx = activeSessions.firstIndex(where: { $0.id == sid }) {
                    activeSessions[idx].waitingInTerminal = true
                }
            case .complete:
                if let idx = activeSessions.firstIndex(where: { $0.id == sid }) {
                    activeSessions[idx].finished = FinishedTurn(message: notification.message, at: notification.timestamp,
                                                                canReply: notification.canReply)
                }
                updateSessionStatus(sessionId: sid, status: .completed, message: notification.message)
            case .error:
                updateSessionStatus(sessionId: sid, status: .failed, message: notification.message)
            case .general:
                break
            }
        }

        switch notification.type {
        case .complete:
            guard showOnComplete else { return }
        case .question:
            guard showOnQuestion else { return }
        case .permission:
            guard showOnPermission else { return }
        case .error, .general:
            // A stopped session can't carry on without you: always say so.
            break
        }

        // Suppress repeats of an alert the user has already seen or addressed
        guard !isRepeat else { return }

        // A hook-level permission event while our interactive card is up (or queued)
        // would double-alert for the same approval — the card already covers it.
        if notification.type == .permission,
           !notification.isInteractivePermission,
           PermissionServer.shared.hasPending(sessionId: notification.sessionId) {
            return
        }

        // Quiet for an hour: only what an agent is stuck on gets a card.
        if isQuiet, notification.type == .complete || notification.type == .general { return }

        // You're looking at it: you saw it finish.
        if notification.type == .complete, quietWhenWatching,
           let session = activeSessions.first(where: { $0.id == notification.sessionId }),
           SessionVisibility.isInFront(session, among: activeSessions) {
            markSeen(sessionId: session.id)
            return
        }

        if notification.sessionId != nil {
            lastPopupAt[popupKey(notification.sessionId, notification.type)] = Date()
        }

        let session = activeSessions.first(where: { $0.id == notification.sessionId })
        windowController.showNotification(
            notification,
            sessionSourceBundleId: session?.sourceBundleId,
            sessionCwd: session?.cwd,
            sessionSourcePid: session?.sourcePid,
            screen: targetScreen(for: session)
        )

        // Session end is handled by the SessionEnd hook — no auto-end timer needed.
        // The pill stays visible (showing "Done") until SessionEnd arrives.
    }

    func showTestNotification(type: NotificationType) {
        let messages: [NotificationType: String] = [
            .complete: "Finished implementing the notification system!",
            .question: "Should I refactor the animation module?",
            .permission: "Claude wants to edit AppDelegate.swift",
            .general: "Hey! Claude Code is ready for you",
            .error: "Hit the usage limit. Resets in 1h 12m.",
        ]

        let notification = NotchNotification(
            type: type,
            message: messages[type] ?? "Test notification",
            title: nil,
            sessionId: "test-session",
            sourceBundleId: nil
        )

        // Start a test session pill too
        if !hasActiveSession {
            startSession(sessionId: "test-session", displayName: "Test Project")
        }

        windowController.showNotification(notification)

        // For test sessions, auto-end after 8s since there's no real SessionEnd hook
        if type == .complete {
            let sid = "test-session"
            endSessionWorkItems[sid]?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                self?.endSession(sessionId: sid)
            }
            endSessionWorkItems[sid] = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: workItem)
        }
    }

    // MARK: - New event handlers (from socket server)

    /// PreToolUse: tool about to run — track active tool name for phase label
    func handlePreToolUse(
        sessionId: String?,
        toolName: String,
        toolDetail: String?,
        cwd: String? = nil,
        sourcePid: pid_t? = nil,
        permissionMode: PermissionMode? = nil,
        at: Date = Date()
    ) {
        guard let sid = NotchNotification.nonEmpty(sessionId),
              let idx = adoptSession(
                sessionId: sid,
                cwd: cwd,
                sourcePid: sourcePid,
                permissionMode: permissionMode
              ) else { return }
        // Reporting hooks run in the background, so one can land after the
        // turn it belongs to is over.
        if let finished = activeSessions[idx].finished, at < finished.at { return }
        activeSessions[idx].activeToolName = toolName
        activeSessions[idx].activeToolDetail = toolDetail
        if !PermissionServer.shared.hasPending(sessionId: sid) { setStatus(.running, at: idx) }
        refreshPill()
    }

    /// PostToolUse: tool finished running — clear active tool, update status,
    /// and note what it changed for the finished card.
    func handlePostToolUse(sessionId: String?, toolName: String, cwd: String? = nil,
                           edited: [String] = [], tests: String? = nil,
                           plan: [PlanStep]? = nil, taskAdd: PlanStep? = nil, taskUpdate: PlanStep? = nil) {
        guard let sid = NotchNotification.nonEmpty(sessionId),
              let idx = adoptSession(sessionId: sid, cwd: cwd) else { return }
        if let plan { activeSessions[idx].plan = plan }
        if let taskAdd, !activeSessions[idx].plan.contains(where: { $0.id == taskAdd.id }) {
            activeSessions[idx].plan.append(taskAdd)
        }
        if let taskUpdate, let i = activeSessions[idx].plan.firstIndex(where: { $0.id == taskUpdate.id }) {
            if taskUpdate.status == "deleted" {
                activeSessions[idx].plan.remove(at: i)
            } else {
                if !taskUpdate.status.isEmpty { activeSessions[idx].plan[i].status = taskUpdate.status }
                if !taskUpdate.title.isEmpty { activeSessions[idx].plan[i].title = taskUpdate.title }
            }
        }
        if !edited.isEmpty { checkRadar(sessionId: sid, edited: edited) }
        activeSessions[idx].activeToolName = nil
        activeSessions[idx].activeToolDetail = nil
        if !edited.isEmpty { activeSessions[idx].turnEdited.formUnion(edited.prefix(200)) }
        if tests == "passed" || tests == "failed" { activeSessions[idx].turnTests = tests }
        let current = activeSessions[idx].status
        // A question answered in the host app ends with its tool returning. Another
        // tool finishing says nothing about a card that's still waiting.
        if (current == .needsPermission && !PermissionServer.shared.hasPending(sessionId: sid)) || current == .compacting
            || (current == .needsInput && toolName.hasSuffix("AskUserQuestion")) {
            setStatus(.running, at: idx)
        }
        refreshPill()
    }

    /// SubagentStart: a subagent was spawned
    func handleSubagentStart(sessionId: String?, subagentId: String?, description: String?) {
        guard let sid = NotchNotification.nonEmpty(sessionId),
              let idx = adoptSession(sessionId: sid) else { return }
        let agentId = subagentId ?? UUID().uuidString
        // Don't add duplicates
        if activeSessions[idx].subagents.contains(where: { $0.id == agentId }) { return }
        let sub = SubagentInfo(
            id: agentId,
            parentSessionId: sid,
            description: description ?? "Agent task",
            status: .running,
            startTime: Date()
        )
        activeSessions[idx].subagents.append(sub)
        refreshPill()
    }

    /// SubagentStop: a subagent finished
    func handleSubagentStop(sessionId: String?, subagentId: String?) {
        guard let sid = NotchNotification.nonEmpty(sessionId),
              let idx = activeSessions.firstIndex(where: { $0.id == sid }) else { return }
        if let subId = subagentId,
           let subIdx = activeSessions[idx].subagents.firstIndex(where: { $0.id == subId }) {
            activeSessions[idx].subagents[subIdx].status = .completed
        }
        // Remove completed subagents after a brief delay
        let capturedSid = sid
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, let idx = self.activeSessions.firstIndex(where: { $0.id == capturedSid }) else { return }
            self.activeSessions[idx].subagents.removeAll { $0.status == .completed }
            self.refreshPill()
        }
        refreshPill()
    }

    /// UserPromptSubmit: user sent a message — session is active, clear stale tool state
    func handleUserPromptSubmit(
        sessionId: String?,
        cwd: String? = nil,
        sourcePid: pid_t? = nil,
        permissionMode: PermissionMode? = nil,
        promptTitle: String? = nil
    ) {
        guard let sid = NotchNotification.nonEmpty(sessionId),
              let idx = adoptSession(
                sessionId: sid,
                cwd: cwd,
                sourcePid: sourcePid,
                permissionMode: permissionMode,
                startsSession: true
              ) else { return }

        activeSessions[idx].taskTitle = TaskTitle.update(current: activeSessions[idx].taskTitle, prompt: promptTitle)

        // New user turn — clear previous tool state and any popup mutes
        activeSessions[idx].activeToolName = nil
        activeSessions[idx].activeToolDetail = nil
        activeSessions[idx].turnEdited = []
        activeSessions[idx].turnTests = nil
        // Claude writes the transcript on the first prompt; if the watcher gave
        // up waiting for it, this starts it (a no-op when already watching).
        if activeSessions[idx].agentSource == .claude {
            SessionFileWatcher.shared.startWatching(sessionId: sid, cwd: activeSessions[idx].cwd)
        }
        clearPopupState(sessionId: sid)

        updateSessionStatus(sessionId: sid, status: .running)
    }

    /// A question an app asks in its own window (Conductor): shown here with
    /// its options, answered there. Clicking the card takes you to it.
    func showHostQuestion(sessionId: String?, questions: [AgentQuestion], host: String?) {
        guard let first = questions.first else { return }
        let options = first.options.map(\.label).joined(separator: " · ")
        let more = questions.count > 1 ? " (+\(questions.count - 1) more)" : ""
        handleNotification(NotchNotification(
            type: .question,
            message: "\(first.question)\(more)  \(options)",
            title: host.map { "\(first.header.isEmpty ? "Question" : first.header) · answer in \($0)" }
                ?? (first.header.isEmpty ? "Question" : first.header),
            sessionId: sessionId
        ))
    }

    // MARK: - Agent radar

    /// Who last wrote each file, and when; and which collisions we've already
    /// raised. Separate worktrees are separate paths, so they never collide.
    private var lastWriter: [String: (session: String, at: Date)] = [:]
    private var radarRaised: [String: Date] = [:]

    /// Two live sessions writing the same file within a few minutes of each
    /// other will undo each other's work: say so, once per file per half hour.
    private func checkRadar(sessionId sid: String, edited: [String]) {
        let now = Date()
        for path in edited {
            defer { lastWriter[path] = (sid, now) }
            guard let previous = lastWriter[path], previous.session != sid,
                  now.timeIntervalSince(previous.at) < 15*60,
                  let other = activeSessions.first(where: { $0.id == previous.session }),
                  let mine = activeSessions.first(where: { $0.id == sid }),
                  now.timeIntervalSince(radarRaised[path] ?? .distantPast) > 30*60 else { continue }
            radarRaised[path] = now
            let name = { (s: SessionInfo) in s.taskTitle ?? s.projectName }
            handleNotification(NotchNotification(
                type: .general,
                message: "\((path as NSString).lastPathComponent) is being edited by \(name(other)) and \(name(mine)). One may undo the other.",
                title: NotchNotification.radarTitle,
                sessionId: sid
            ))
        }
        if lastWriter.count > 500 {
            lastWriter = lastWriter.filter { now.timeIntervalSince($0.value.at) < 15*60 }
        }
    }

    /// Compaction is over (PostCompact, or the SessionStart that follows /compact).
    /// Sessions already told their context is nearly full (until it compacts).
    private var contextWarned: Set<String> = []

    /// New token counts for a session. Once, at 90% of a known window, a
    /// heads-up: compaction is near, so it's a good moment to wrap up or /compact.
    func updateContext(sessionId: String?, used: Int, window: Int, known: Bool) {
        guard let sid = NotchNotification.nonEmpty(sessionId),
              let idx = activeSessions.firstIndex(where: { $0.id == sid }) else { return }
        activeSessions[idx].context = ContextUsage(used: used, window: window, known: known)
        let percent = activeSessions[idx].contextPercent ?? 0
        if percent < 80 { contextWarned.remove(sid) }
        guard known, percent >= 90, !contextWarned.contains(sid) else { return }
        contextWarned.insert(sid)
        handleNotification(NotchNotification(
            type: .general,
            message: "\(percent)% used · compacts soon",
            title: NotchNotification.contextTitle,
            sessionId: sid
        ))
    }

    func compactionFinished(sessionId: String?) {
        guard let sid = NotchNotification.nonEmpty(sessionId),
              let idx = activeSessions.firstIndex(where: { $0.id == sid }),
              activeSessions[idx].status == .compacting else { return }
        updateSessionStatus(sessionId: sid, status: .running)
    }

    /// The user pressed Esc on a running turn: drop its waiting cards (the
    /// agent has already cancelled them) and show it waiting on you.
    func handleInterrupt(sessionId: String?) {
        guard let sid = NotchNotification.nonEmpty(sessionId),
              activeSessions.contains(where: { $0.id == sid }) else { return }
        for reqId in PermissionServer.shared.pendingRequestIds(for: sid) {
            PermissionServer.shared.withdraw(requestId: reqId)
        }
        updateSessionStatus(sessionId: sid, status: .needsInput, blocked: false)
    }

    // MARK: - Auto-setup

    /// Bump when the hook bridge's wire format or command line changes, so an
    /// upgrade reinstalls hooks even if the app version didn't move.
    private static let hooksSchemaVersion = 14

    /// Install hooks on first launch, on version updates, and whenever the hook
    /// bridge itself changes shape.
    func installHooksIfNeeded() {
        let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        let stamp = "\(currentVersion)#\(Self.hooksSchemaVersion)"
        let installed = UserDefaults.standard.string(forKey: "hooksInstalledVersion") ?? ""

        if installed != stamp || Health.hooksMissing() {
            // Recorded only once the install actually succeeded, so a failure
            // (no python3, unreadable settings) is retried on the next launch.
            installHooks { ok in
                if ok { UserDefaults.standard.set(stamp, forKey: "hooksInstalledVersion") }
            }
        }
    }

    /// Why the last hook install didn't work, if it didn't; the menu says so.
    @Published var hookProblem: HookProblem?

    /// One install at a time: launch, a repair and a click can overlap.
    private static let installQueue = DispatchQueue(label: "com.notchsogood.hooks", qos: .utility)

    /// Puts the hooks in for every agent that's on, and takes them out for any
    /// that's off, away from the main thread. An agent that isn't on this Mac
    /// is skipped by its installer.
    func installHooks(completion: ((Bool) -> Void)? = nil) {
        let jobs = AgentLink.allCases.map { (agent: $0, script: Bundle.main.path(forResource: $0.script, ofType: "sh")) }
        Self.installQueue.async {
            var problem: HookProblem?
            var failed: [AgentLink] = []
            for job in jobs {
                guard let script = job.script else { failed.append(job.agent); continue }
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/bin/bash")
                task.arguments = [script] + (job.agent.isOn ? [] : ["--remove"])
                task.standardOutput = FileHandle.nullDevice
                task.standardError = FileHandle.nullDevice
                do {
                    try task.run()
                    task.waitUntilExit()
                    if task.terminationStatus == 3 { problem = .needsTools; break }
                    if task.terminationStatus != 0 { failed.append(job.agent) }
                } catch {
                    failed.append(job.agent)
                }
            }
            if problem == nil, !failed.isEmpty { problem = .failed(failed) }
            DispatchQueue.main.async {
                self.hookProblem = problem
                completion?(problem == nil)
            }
        }
    }

    /// Connect or disconnect one agent, and keep it that way.
    func setAgent(_ agent: AgentLink, on: Bool) {
        agent.isOn = on
        objectWillChange.send()
        installHooks()
        UsageLimitsStore.shared.refresh(force: true)
    }

    /// Opens Apple's own installer for the Command Line Tools.
    func installTools() {
        _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/xcode-select"), arguments: ["--install"])
    }

    // MARK: - Permission requests (from PermissionServer)

    /// A card that waits for an answer: a tool to approve, a plan, a question.
    func showWaitingCard(requestId: String, toolName: String, interaction: CardInteraction,
                         detail: String?, description: String?, sessionId: String?, facts: RequestFacts = RequestFacts()) {
        Tour.shared.yield()
        let agent = activeSessions.first { $0.id == sessionId }?.agentSource ?? .claude
        let enabled: Bool
        let title: String
        let message: String
        var body = detail
        switch interaction {
        case .permission:
            enabled = showOnPermission
            title = "\(agent == .unknown ? "Your agent" : agent.displayName) wants to \(RequestTitle.action(tool: toolName, detail: detail, replacesFile: facts.replacesFile))"
            message = NotchNotification.nonEmpty(description) ?? NotchNotification.nonEmpty(detail) ?? "It didn't say more than that."
            if body == nil { body = message }
        case .plan:
            enabled = showOnQuestion
            let summary = CardText.planSummary(detail ?? "")
            title = "Plan ready"
            message = summary.title ?? "Ready to start"
            body = summary.body.isEmpty ? nil : summary.body
        case .question(let questions):
            enabled = showOnQuestion
            title = questions.first.map { $0.header.isEmpty ? "Question" : $0.header } ?? "Question"
            message = questions.first?.question ?? "A question for you"
        }

        guard enabled else {
            // Cards are off: the agent asks in its own terminal, as if we weren't here.
            PermissionServer.shared.handOffToTerminal(requestId: requestId)
            return
        }

        // Only now is the session genuinely blocked on the user.
        if sessionId != nil {
            updateSessionStatus(sessionId: sessionId, status: .needsPermission, message: title)
        }

        var notification = NotchNotification(
            type: .permission,
            message: message,
            title: title,
            sessionId: sessionId,
            permissionRequestId: requestId,
            toolName: toolName,
            detail: body,
            interaction: interaction
        )
        notification.facts = facts
        let session = activeSessions.first(where: { $0.id == sessionId })
        windowController.showNotification(
            notification,
            sessionSourceBundleId: session?.sourceBundleId,
            sessionCwd: session?.cwd,
            sessionSourcePid: session?.sourcePid,
            screen: targetScreen(for: session)
        )
    }
}

/// Tokens in a session's context, and the window they fill.
struct ContextUsage: Equatable {
    let used: Int
    let window: Int
    let known: Bool
}
