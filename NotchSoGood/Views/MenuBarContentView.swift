import SwiftUI
import Combine

/// The menu bar panel is the island, opened from the menu bar: the same black,
/// the same header strip (character left, runway ring right), the same session
/// rows as the notch's list, usage in the permission card's inner surface, and
/// the same equal pill buttons. Built from the island's own components so the
/// two can't drift apart.
struct MenuBarContentView: View {
    @ObservedObject var notificationManager: NotificationManager
    @ObservedObject private var limits = UsageLimitsStore.shared
    @ObservedObject private var updates = Updates.shared
    @ObservedObject private var characterSettings = CharacterSettings.shared

    /// Closes the panel (it's ours, not a menu bar window).
    var onClose: () -> Void = {}
    /// Reports the content's size so the panel can hug it as it changes.
    var onSize: (CGSize) -> Void = { _ in }
    @State private var axTrusted = AXIsProcessTrusted()
    /// Apple's installer was opened; the next press tries the hooks again.
    @State private var toolsAsked = false
    /// Snapshots start with it already open.
    @State var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let axRecheck = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    private static let shape = RoundedRectangle(cornerRadius: Island.radius, style: .continuous)

    /// The island's open width, so the panel reads as the same object.
    static let width: CGFloat = 360
    /// Island edge → text column, as in the notch (inset + card padding).
    private let column: CGFloat = Island.inset + Island.cardPadding

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            sessions
            VStack(spacing: Island.inset) {
                if let version = updates.readyVersion { updateCard(version, ready: true) }
                else if let version = updates.availableVersion { updateCard(version, ready: false) }
                if let problem = notificationManager.hookProblem { hooksCard(problem) }
                if !axTrusted { accessibilityCard }
                usageCard
                footer
            }
            .padding(.horizontal, Island.inset)
            .padding(.top, 6)
            .padding(.bottom, Island.inset)
        }
        .frame(width: Self.width)
        // Hug the content exactly: the window sizes itself from this, so it
        // grows and shrinks with what's shown (a flexible height left empty
        // space when, say, the Accessibility card went away).
        .fixedSize(horizontal: false, vertical: true)
        // The island's shape: black, with the concentric corners of an open
        // card (20 pt inner cards + 10 pt inset = 30), and a faint edge.
        .background(Self.shape.fill(Color.black))
        .overlay(Self.shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
        .clipShape(Self.shape)
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { onSize(geo.size) }
                .onChange(of: geo.size) { _, size in onSize(size) }
        })
        // Drops in like the island opening: a short spring from just above,
        // anchored at the menu bar.
        .scaleEffect(appeared || reduceMotion ? 1 : 0.96, anchor: .top)
        .offset(y: appeared || reduceMotion ? 0 : -8)
        .opacity(appeared ? 1 : 0)
        .environment(\.colorScheme, .dark)
        .onAppear {
            withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Island.spring) { appeared = true }
            axTrusted = AXIsProcessTrusted()
            // Not forced: at most every few minutes, so opening the menu never
            // means a Keychain read and two requests each time.
            limits.refresh()
        }
        .onReceive(axRecheck) { _ in axTrusted = AXIsProcessTrusted() }
    }

    // MARK: - Header strip

    private var sessionsList: [NotificationManager.SessionInfo] { notificationManager.orderedSessions }

    private var waitingCount: Int {
        sessionsList.filter { $0.status == .needsInput || $0.status == .needsPermission }.count
    }

    /// The portrait's pose. Idle tucks the character up into the notch, which
    /// crops badly as a still, so the portrait stays awake; the status line
    /// says it's off duty.
    private var characterState: CharacterState {
        if waitingCount > 0 { return .need }
        if outOfUsage || failedCount > 0 { return .error }
        return .work
    }

    private var failedCount: Int { sessionsList.filter { $0.status == .failed }.count }
    private var outOfUsage: Bool { (runway?.percentLeft ?? 1) <= 0 }

    private var statusLine: String {
        if waitingCount > 0 { return "\(waitingCount) waiting on you" }
        if outOfUsage { return "Out of usage until it resets" }
        if failedCount > 0 { return failedCount == 1 ? "A session stopped on an error" : "\(failedCount) sessions stopped on errors" }
        if let until = notificationManager.quietUntil, notificationManager.isQuiet {
            return "Quiet until \(until.formatted(.dateTime.hour().minute()))"
        }
        if sessionsList.isEmpty { return "\(characterSettings.kind.displayName) is off duty" }
        let working = sessionsList.filter { $0.status == .running || $0.status == .compacting }.count
        let unread = sessionsList.filter(\.isUnread).count
        if unread > 0 { return "\(unread) finished while you were away" }
        if working == 0 { return "All done" }
        return "\(working) session\(working == 1 ? "" : "s") working"
    }

    private var runway: UsageLimitsStore.LimitWindow? {
        limits.sessionWindow(for: sessionsList.first?.agentSource ?? .claude) ?? limits.windows.first { $0.label == "Session" }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            // Peek in its own little box, hanging from a notch of its own.
            NotchTile(state: characterState, size: 44, radius: Island.radius - Island.inset - 6, framing: .badge, live: false)
            VStack(alignment: .leading, spacing: 2) {
                Text("Notch So Good")
                    .font(Island.title)
                    .foregroundColor(Island.primary)
                Text(statusLine)
                    .font(Island.meta)
                    .foregroundColor(characterState == .work ? Island.secondary : characterState.color)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let runway {
                RunwayIndicator(percentLeft: runway.percentLeft)
            }
        }
        .padding(.top, Island.inset + 6)
        .padding(.leading, Island.inset + 6)
        .padding(.trailing, column)
        .padding(.bottom, 6)
    }

    // MARK: - Sessions (the notch's own rows)

    @ViewBuilder
    private var sessions: some View {
        let all = sessionsList
        if !all.isEmpty {
            Group {
                VStack(spacing: 0) {
                    ForEach(all.prefix(6)) { session in
                        Button {
                            onClose()
                            notificationManager.open(session: session)
                        } label: {
                            IslandSessionRow(session: session, onReply: session.finished == nil ? nil : {
                                onClose()
                                notificationManager.reopenFinished(sessionId: session.id)
                            })
                                .padding(.leading, column - Island.inset - 3.5)
                                .padding(.trailing, column - Island.inset)
                                .frame(height: PillLayout.sessionRow)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(IslandRowStyle())
                        .accessibilityLabel(SessionRowParts.accessibilityLabel(session))
                        .accessibilityHint("Opens this session in its terminal")
                    }
                    if all.count > 6 {
                        Text("\(all.count - 6) more in the notch")
                            .font(Island.meta)
                            .foregroundColor(Island.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, column - Island.inset)
                            .frame(height: 30)
                    }
                }
                .padding(.horizontal, Island.inset)
            }
        }
    }

    // MARK: - Usage (the permission card's inner surface)

    private var usageCard: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 12) {
                let windows = limits.windows
                if windows.isEmpty {
                    HStack(spacing: 8) {
                        Text(placeholderText)
                            .font(Island.meta)
                            .foregroundColor(Island.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if limits.status != .loading {
                            Button("Retry") { limits.refresh(force: true) }
                                .buttonStyle(.plain)
                                .font(Island.meta)
                                .foregroundColor(Island.primary)
                        }
                    }
                } else {
                    ForEach(Array(agents(windows).enumerated()), id: \.element) { index, agent in
                        if index > 0 { Color.clear.frame(height: 2) }
                        agentUsage(agent, windows: windows.filter { $0.source == agent }, now: context.date)
                    }
                }
            }
            .padding(Island.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Island.cardRadius, style: .continuous)
                    .fill(Island.card)
                    .overlay(
                        RoundedRectangle(cornerRadius: Island.cardRadius, style: .continuous)
                            .strokeBorder(Island.hairline, lineWidth: 1)
                    )
            )
        }
    }

    /// One agent: a header that labels the columns once, then a line per
    /// limit (ring, name, reset, what's left), and one warning if the pace
    /// won't last.
    private func agentUsage(_ agent: AgentSource, windows: [UsageLimitsStore.LimitWindow], now: Date) -> some View {
        let runout = Self.firstRunout(windows, now: now)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(agent == .claude ? "Claude Code" : agent.displayName)
                // Numbers that couldn't be refreshed lately say how old they are.
                if let oldest = windows.map(\.fetchedAt).min(), now.timeIntervalSince(oldest) > 25*60 {
                    Text("· \(UsageLimitsStore.duration(now.timeIntervalSince(oldest))) ago")
                        .foregroundColor(Island.tertiary.opacity(0.8))
                        .help("Couldn't refresh lately; showing the last numbers")
                }
                Spacer(minLength: 8)
                Text("resets").frame(minWidth: Self.resetColumn, alignment: .trailing)
                Text("left").frame(minWidth: Self.percentColumn, alignment: .trailing)
            }
            .font(Island.caption)
            .foregroundColor(Island.tertiary)

            ForEach(windows) { window in
                let low = window.percentLeft < 25
                HStack(spacing: 10) {
                    UsageRing(percentLeft: window.percentLeft, diameter: 13, lineWidth: 2.6,
                              tint: UsageTint.notch(window.percentLeft), track: Color.white.opacity(0.16))
                    Text(Self.name(window))
                        .font(Island.body.weight(.medium))
                        .foregroundColor(Island.primary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(window.resetsAt.map { UsageLimitsStore.resetCountdown($0) } ?? "–")
                        .font(Island.numeric)
                        .foregroundColor(Island.secondary)
                        .frame(minWidth: Self.resetColumn, alignment: .trailing)
                    Text("\(window.percentLeft)%")
                        .font(Island.heading.monospacedDigit())
                        .foregroundColor(low ? UsageTint.notch(window.percentLeft) : Island.primary)
                        .frame(minWidth: Self.percentColumn, alignment: .trailing)
                }
                .frame(height: 22)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(Self.name(window)), \(window.percentLeft) percent left"
                                    + (window.resetsAt.map { ", resets in \(UsageLimitsStore.resetCountdown($0))" } ?? ""))
            }

            if let runout, let date = runout.runsOut {
                Text("\(Self.name(runout)) runs out \(Self.when(date, now: now)) at this pace")
                    .font(Island.meta)
                    .foregroundColor(CharacterState.need.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
        }
    }

    private static let resetColumn: CGFloat = 52
    private static let percentColumn: CGFloat = 40

    private var placeholderText: String {
        switch limits.status {
        case .loading: return "Checking your limits…"
        case .signedOut: return "Limits show for Claude Pro and Max sign-ins. Run /login in Claude Code."
        case .expired: return "Claude Code's sign-in expired. Open it once to refresh."
        case .unavailable, .ready: return "Couldn't reach the usage service."
        }
    }

    private func agents(_ windows: [UsageLimitsStore.LimitWindow]) -> [AgentSource] {
        var seen: [AgentSource] = []
        for w in windows where !seen.contains(w.source) { seen.append(w.source) }
        return seen
    }

    private static func name(_ window: UsageLimitsStore.LimitWindow) -> String {
        if window.label == "Session" { return "5-hour" }
        if let r = window.label.range(of: "Weekly · ") { return "Weekly · " + window.label[r.upperBound...] }
        return window.label
    }

    private static func firstRunout(_ windows: [UsageLimitsStore.LimitWindow], now: Date) -> UsageLimitsStore.LimitWindow.WithRunout? {
        windows.compactMap { w -> UsageLimitsStore.LimitWindow.WithRunout? in
            guard let resetsAt = w.resetsAt, let length = UsageForecast.windowLength(label: w.label),
                  case .runsOut(let date)? = UsageForecast.outcome(percentLeft: w.percentLeft, resetsAt: resetsAt,
                                                                    windowLength: length, now: now)
            else { return nil }
            return .init(window: w, runsOut: date)
        }.min { ($0.runsOut ?? .distantFuture) < ($1.runsOut ?? .distantFuture) }
    }

    private static func name(_ runout: UsageLimitsStore.LimitWindow.WithRunout) -> String { name(runout.window) }

    /// "at 3:40 PM" today, "on Fri at 10:21 AM" otherwise.
    private static func when(_ date: Date, now: Date) -> String {
        let time = date.formatted(.dateTime.hour().minute())
        if Calendar.current.isDate(date, inSameDayAs: now) { return "at \(time)" }
        return "on \(date.formatted(.dateTime.weekday(.abbreviated))) at \(time)"
    }

    // MARK: - Hooks

    /// Shown only if connecting to the agents failed (no python3, unreadable
    /// settings): without hooks nothing else in the app can work.
    private func updateCard(_ version: String, ready: Bool) -> some View {
        HStack(spacing: 10) {
            StatusDot(color: CharacterState.done.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(ready ? "Update ready" : "Update available")
                    .font(Island.heading)
                    .foregroundColor(Island.primary)
                Text(ready ? "Version \(version) is downloaded. If macOS asks, let it update apps (once)." : "Version \(version) is out.")
                    .font(Island.detail)
                    .foregroundColor(Island.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(ready ? "Restart" : "Install") { ready ? updates.installAndRestart() : updates.showAvailableUpdate() }
                .buttonStyle(.plain)
                .font(Island.button)
                .foregroundColor(.black)
                .padding(.horizontal, 14)
                .frame(height: 28)
                .background(Capsule().fill(Color.white.opacity(0.94)))
                .help("Restarts Notch So Good into the new version")
        }
        .padding(Island.cardPadding)
        .background(
            RoundedRectangle(cornerRadius: Island.cardRadius, style: .continuous)
                .fill(Island.card)
                .overlay(RoundedRectangle(cornerRadius: Island.cardRadius, style: .continuous).strokeBorder(Island.hairline, lineWidth: 1))
        )
    }

    private func hooksCard(_ problem: HookProblem) -> some View {
        HStack(spacing: 10) {
            StatusDot(color: CharacterState.error.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(problem.title)
                    .font(Island.heading)
                    .foregroundColor(Island.primary)
                Text(problem.detail)
                    .font(Island.detail)
                    .foregroundColor(Island.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(problem == .needsTools && !toolsAsked ? "Install" : "Retry") {
                if problem == .needsTools && !toolsAsked { toolsAsked = true; notificationManager.installTools() } else { notificationManager.installHooks() }
            }
                .buttonStyle(.plain)
                .font(Island.button)
                .foregroundColor(.black)
                .padding(.horizontal, 14)
                .frame(height: 28)
                .background(Capsule().fill(Color.white.opacity(0.94)))
        }
        .padding(Island.cardPadding)
        .background(
            RoundedRectangle(cornerRadius: Island.cardRadius, style: .continuous)
                .fill(Island.card)
                .overlay(RoundedRectangle(cornerRadius: Island.cardRadius, style: .continuous).strokeBorder(Island.hairline, lineWidth: 1))
        )
    }

    // MARK: - Accessibility

    private var accessibilityCard: some View {
        HStack(spacing: 10) {
            StatusDot(color: CharacterState.need.color)
            VStack(alignment: .leading, spacing: 2) {
                Text("Allow Accessibility")
                    .font(Island.heading)
                    .foregroundColor(Island.primary)
                Text("So a click jumps to the exact terminal window.")
                    .font(Island.detail)
                    .foregroundColor(Island.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Open") {
                // Registers the app in the Accessibility list and shows the
                // system prompt, so it's there to switch on.
                let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                if !AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary),
                   let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.plain)
            .font(Island.button)
            .foregroundColor(.black)
            .padding(.horizontal, 14)
            .frame(height: 28)
            .background(Capsule().fill(Color.white.opacity(0.94)))
        }
        .padding(Island.cardPadding)
        .background(
            RoundedRectangle(cornerRadius: Island.cardRadius, style: .continuous)
                .fill(Island.card)
                .overlay(RoundedRectangle(cornerRadius: Island.cardRadius, style: .continuous).strokeBorder(Island.hairline, lineWidth: 1))
        )
    }

    // MARK: - Footer

    /// Quiet for an hour, then the two that leave the menu.
    private var footer: some View {
        let quiet = notificationManager.isQuiet
        return HStack(spacing: 8) {
            IslandIconButton(icon: quiet ? "moon.fill" : "moon", help: quiet ? "Turn quiet off" : "Quiet for an hour. Approvals and questions still show, silently.",
                             label: quiet ? "Turn quiet off" : "Quiet for an hour", selected: quiet) {
                notificationManager.quietUntil = quiet ? nil : Date().addingTimeInterval(3600)
            }
            IslandButton(label: "Settings", shortcut: "⌘,", style: .secondary, hint: "Opens Settings") {
                onClose()
                SettingsWindowController.shared.show()
            }
            .keyboardShortcut(",", modifiers: .command)
            IslandButton(label: "Quit", shortcut: "⌘Q", style: .secondary, hint: "Quits Notch So Good") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        }
    }
}

extension UsageLimitsStore.LimitWindow {
    struct WithRunout {
        let window: UsageLimitsStore.LimitWindow
        let runsOut: Date?
        var id: String { window.id }
        var label: String { window.label }
    }
}
