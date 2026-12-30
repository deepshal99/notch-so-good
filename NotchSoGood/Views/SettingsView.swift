import SwiftUI
import Sparkle
import ServiceManagement

/// Settings, in the island's language: an identity header with Done, icon
/// tabs, and grouped rows of icon, explanation and control.
struct SettingsView: View {
    @ObservedObject var notificationManager: NotificationManager
    let updater: SPUUpdater?
    var onDone: () -> Void = {}

    enum Tab: String, CaseIterable, Identifiable {
        case general, alerts, character, about
        var id: String { rawValue }
        var title: String {
            switch self {
            case .general: return "General"
            case .alerts: return "Alerts"
            case .character: return "Character"
            case .about: return "About"
            }
        }
    }

    @State private var tab: Tab

    init(notificationManager: NotificationManager, updater: SPUUpdater?, tab: Tab = .general, onDone: @escaping () -> Void = {}) {
        self.notificationManager = notificationManager
        self.updater = updater
        self.onDone = onDone
        _tab = State(initialValue: tab)
    }

    static let width: CGFloat = 460

    /// The tallest the window may get, and what it needs now: it's exactly as
    /// tall as the tab showing, and scrolls only on a screen too short for it.
    var maxHeight: CGFloat = .infinity
    var onHeight: (CGFloat) -> Void = { _ in }
    @State private var paneHeight: CGFloat = 0
    @State private var topHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                header
                PanelSegmented(options: Tab.allCases.map { ($0, $0.title) }, selection: $tab, fills: true)
                    .padding(.horizontal, 20)
            }
            .background(measure($topHeight))
            ScrollView(.vertical) {
                pane.fixedSize(horizontal: false, vertical: true).background(measure($paneHeight))
            }
            .scrollIndicators(.never)
            .scrollDisabled(topHeight + paneHeight <= maxHeight)
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Panel.background)
        .environment(\.colorScheme, .dark)
        .toggleStyle(PanelToggleStyle())
        .onChange(of: topHeight + paneHeight) { _, height in
            if topHeight > 0, paneHeight > 0 { onHeight(min(height, maxHeight)) }
        }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: Self.showTab)) { note in
            if let wanted = (note.object as? String).flatMap(Tab.init) { tab = wanted }
        }
        #endif
    }

    #if DEBUG
    /// The state check turns the tabs with this.
    static let showTab = Notification.Name("SettingsView.showTab")
    #endif

    private func measure(_ height: Binding<CGFloat>) -> some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { height.wrappedValue = geo.size.height }
                .onChange(of: geo.size.height) { _, now in height.wrappedValue = now }
        }
    }

    private var pane: some View {
        Group {
            switch tab {
            case .general: GeneralPane(notificationManager: notificationManager)
            case .alerts: AlertsPane(notificationManager: notificationManager)
            case .character: CharacterPane()
            case .about: AboutPane(notificationManager: notificationManager, updater: updater)
            }
        }
        .padding(20)
    }

    private var header: some View {
        HStack(spacing: 12) {
            NotchTile(state: .work, size: 40, radius: 11, framing: .badge, live: false)
            VStack(alignment: .leading, spacing: 2) {
                Text("Notch So Good")
                    .font(Island.title)
                    .foregroundColor(Panel.primary)
                Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–")")
                    .font(Panel.subtitle)
                    .foregroundColor(Panel.secondary)
            }
            Spacer()
            Button("Done", action: onDone)
                .buttonStyle(PanelButtonStyle(kind: .secondary))
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 16)
    }
}

// MARK: - General

private struct GeneralPane: View {
    @ObservedObject var notificationManager: NotificationManager
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    private enum HookState { case idle, working, done, failed
        var label: String {
            switch self {
            case .idle: return "Reconnect"
            case .working: return "Connecting…"
            case .done: return "Connected"
            case .failed: return "Failed, retry"
            }
        }
    }
    @State private var hookState = HookState.idle
    @ObservedObject private var character = CharacterSettings.shared
    private var characterName: String { character.kind.displayName }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PanelSection {
                PanelRow(title: "Show \(characterName) while agents work") {
                    Toggle("", isOn: $notificationManager.showSessionPill).labelsHidden()
                }
                PanelDivider()
                PanelRow(title: "Follow me between displays") {
                    Toggle("", isOn: $notificationManager.followActiveDisplay).labelsHidden()
                }
                PanelDivider()
                PanelRow(title: "Hide from screen sharing") {
                    Toggle("", isOn: $notificationManager.hideFromCapture).labelsHidden()
                }
                .help("Recordings and screenshots too")
                PanelDivider()
                PanelRow(title: "Open at login") {
                    Toggle("", isOn: Binding(
                        get: { launchAtLogin },
                        set: { enable in
                            do {
                                if enable { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            } catch {}
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    )).labelsHidden()
                }
            }

            PanelSection("Agents") {
                ForEach(AgentLink.allCases.filter { $0 == .claude || $0.isHere }) { agent in
                    PanelRow(title: agent.name, subtitle: agent == .gemini ? "Watches only. Approve in the terminal." : nil) {
                        Toggle("", isOn: Binding(get: { agent.isOn }, set: { notificationManager.setAgent(agent, on: $0) })).labelsHidden()
                    }
                    PanelDivider()
                }
                PanelRow(title: "Cards not showing up?") {
                    Button(hookState.label) {
                        hookState = .working
                        notificationManager.installHooks { ok in hookState = ok ? .done : .failed }
                    }
                    .buttonStyle(PanelButtonStyle(kind: hookState == .done ? .quiet : .secondary))
                    .disabled(hookState == .working || hookState == .done)
                }
            }
        }
        .onAppear { launchAtLogin = SMAppService.mainApp.status == .enabled }
    }
}

// MARK: - Alerts

private struct AlertsPane: View {
    @ObservedObject var notificationManager: NotificationManager

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PanelSection("Show a card when") {
                PanelRow(title: "An agent needs permission", subtitle: "Off, it asks in the terminal as usual.") {
                    Toggle("", isOn: $notificationManager.showOnPermission).labelsHidden()
                }
                PanelDivider()
                PanelRow(title: "An agent asks a question") {
                    Toggle("", isOn: $notificationManager.showOnQuestion).labelsHidden()
                }
                PanelDivider()
                PanelRow(title: "An agent finishes") {
                    Toggle("", isOn: $notificationManager.showOnComplete).labelsHidden()
                }
            }

            PanelSection("Manners") {
                PanelRow(title: "Stay quiet if I'm already looking", subtitle: "No finished card for the window in front of me.") {
                    Toggle("", isOn: $notificationManager.quietWhenWatching).labelsHidden()
                }
                PanelDivider()
                PanelRow(title: "In full screen, only what needs me") {
                    Toggle("", isOn: $notificationManager.quietInFullScreen).labelsHidden()
                }
                PanelDivider()
                PanelRow(title: "Nudge me once if I forget") {
                    Toggle("", isOn: $notificationManager.nudgeEnabled).labelsHidden()
                }
                PanelDivider()
                PanelRow(title: "Sound") {
                    PanelSegmented(options: [("all", "All"), ("blocked", "When blocked"), ("off", "Off")], selection: Binding(
                        get: { notificationManager.soundEnabled ? (notificationManager.soundOnlyWhenBlocked ? "blocked" : "all") : "off" },
                        set: { mode in
                            notificationManager.soundEnabled = mode != "off"
                            notificationManager.soundOnlyWhenBlocked = mode == "blocked"
                        }
                    ))
                    .fixedSize()
                }
            }

            PanelSection("Hold ⌃⌥ on a card to see its keys") {
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 10) {
                    GridRow { shortcut("A", "Allow"); shortcut("D", "Deny") }
                    GridRow { shortcut("S", "Allow this session"); shortcut("R", "Reply or add a note") }
                    GridRow { shortcut("1–6", "Pick an answer"); shortcut("N", "Next card") }
                    GridRow { shortcut("O", "Open its window"); Color.clear.frame(height: 1) }
                }
                .padding(.horizontal, Panel.rowPadding)
                .padding(.vertical, 14)
            }
        }
    }
}

extension AlertsPane {
    fileprivate func shortcut(_ key: String, _ label: String) -> some View {
        HStack(spacing: 8) {
            KeyCaps(keys: [key])
            Text(label).font(Panel.subtitle).foregroundColor(Panel.secondary).lineLimit(1)
        }
    }
}

private struct KeyCaps: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(keys, id: \.self) { key in
                Text(key)
                    .font(Island.meta)
                    .foregroundColor(Panel.primary)
                    .padding(.horizontal, key.count > 1 ? 5 : 0)
                    .frame(minWidth: 22, minHeight: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
                    )
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(keys.joined(separator: " "))
    }
}

// MARK: - Character

private struct CharacterPane: View {
    @ObservedObject private var settings = CharacterSettings.shared
    /// What a click on the portrait does next.
    @State private var trick: PeekTrick?
    private static let tricks: [PeekTrick] = [.wave, .twirl, .peekaboo, .pullUp, .slip, .monkeyBars]

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PanelSection {
                if CharacterKind.available.count > 1 {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 0) {
                            ForEach(CharacterKind.available) { kind in
                                choice(kind)
                                if kind != CharacterKind.available.last { Spacer(minLength: 0) }
                            }
                        }
                        Text(settings.kind.tagline)
                            .font(Panel.subtitle)
                            .foregroundColor(Panel.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(Panel.rowPadding)
                } else {
                    // One character: a portrait, not a picker with one option.
                    HStack(spacing: 16) {
                        // Give it a poke.
                        Button { trick = Self.tricks[(Self.tricks.firstIndex(of: trick ?? .doze).map { $0 + 1 } ?? 0) % Self.tricks.count] } label: {
                            NotchTile(state: .work, size: 96, radius: 20, celebrate: trick)
                        }
                        .buttonStyle(IslandPressStyle())
                        .help("Say hi")
                        .accessibilityLabel("Say hi to \(settings.kind.displayName)")
                        VStack(alignment: .leading, spacing: 5) {
                            Text(settings.kind.displayName)
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundColor(Panel.primary)
                            Text(settings.kind.tagline)
                                .font(Panel.subtitle)
                                .foregroundColor(Panel.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(Panel.rowPadding)
                }
            }

            PanelSection {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Finish").font(Panel.title).foregroundColor(Panel.primary)
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(settings.kind.finishes) { finish in
                            swatch(finish)
                        }
                    }
                    // the finish's colours, when it has any
                    let tones = settings.finish.tones
                    if !tones.isEmpty {
                        HStack(spacing: 10) {
                            ForEach(tones) { tone in toneSwatch(tone) }
                            Text(settings.tone?.name ?? "")
                                .font(Island.meta)
                                .foregroundColor(Panel.secondary)
                                .padding(.leading, 2)
                        }
                        .transition(.opacity)
                    }
                }
                .padding(.horizontal, Panel.rowPadding)
                .padding(.vertical, 13)
                PanelDivider()
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Motion").font(Panel.title).foregroundColor(Panel.primary)
                        Text(settings.motion.note).font(Panel.subtitle).foregroundColor(Panel.secondary)
                    }
                    PanelSegmented(options: CharacterMotion.allCases.map { ($0, $0.displayName) }, selection: $settings.motion)
                        .fixedSize()
                }
                .padding(.horizontal, Panel.rowPadding)
                .padding(.vertical, 13)
                PanelDivider()
                PanelRow(title: "Practice run", subtitle: "30 seconds in the notch, together.") {
                    Button("Start") { Tour.shared.start() }
                        .buttonStyle(PanelButtonStyle(kind: .secondary))
                }
            }
        }
    }

    private func choice(_ kind: CharacterKind) -> some View {
        let selected = settings.kind == kind
        return Button {
            withAnimation(Island.press) { settings.kind = kind }
        } label: {
            VStack(spacing: 8) {
                NotchTile(state: selected ? .need : .work, kind: kind, size: 80, radius: 16)
                    .overlay(
                        RoundedRectangle(cornerRadius: 19, style: .continuous)
                            .strokeBorder(Color.white.opacity(selected ? 0.9 : 0), lineWidth: 1.5)
                            .padding(-3)
                    )
                Text(kind.displayName)
                    .font(Island.meta.weight(selected ? .semibold : .medium))
                    .foregroundColor(selected ? Panel.primary : Panel.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
        .accessibilityLabel(kind.displayName)
        .accessibilityHint(kind.tagline)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func toneSwatch(_ tone: CharacterTone) -> some View {
        let selected = settings.tone == tone
        return Button {
            withAnimation(Island.press) { settings.setTone(tone, for: settings.finish) }
        } label: {
            Circle()
                .fill(tone.swatch)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                .frame(width: 18, height: 18)
                .padding(2.5)
                .overlay(Circle().strokeBorder(Color.white.opacity(selected ? 0.9 : 0), lineWidth: 1.5))
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
        .accessibilityLabel(tone.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func swatch(_ finish: CharacterFinish) -> some View {
        let selected = settings.finish == finish
        let name = finish.displayName(for: settings.kind)
        return Button {
            withAnimation(Island.press) { settings.finish = finish }
        } label: {
            VStack(spacing: 6) {
                Circle()
                    .fill(finish.swatch(for: settings.kind))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                    .frame(width: 26, height: 26)
                    .padding(3)
                    .overlay(Circle().strokeBorder(Color.white.opacity(selected ? 0.9 : 0), lineWidth: 1.5))
                Text(name)
                    .font(Island.caption.weight(selected ? .semibold : .medium))
                    .foregroundColor(selected ? Panel.primary : Panel.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - About

private struct AboutPane: View {
    @ObservedObject var notificationManager: NotificationManager
    let updater: SPUUpdater?

    @State private var checks: [Health.Check] = []
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PanelSection("Health") {
                ForEach(Array(checks.enumerated()), id: \.element.id) { index, check in
                    if index > 0 { PanelDivider() }
                    HStack(spacing: 10) {
                        StatusDot(color: check.level == .good ? CharacterState.done.color
                                  : (check.level == .warning ? CharacterState.need.color : Panel.tertiary), size: 7)
                            .frame(width: 14)
                        Text(check.title).font(Panel.title).foregroundColor(Panel.primary)
                        Spacer(minLength: 12)
                        Text(check.detail)
                            .font(Panel.subtitle)
                            .foregroundColor(Panel.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                    .padding(.horizontal, Panel.rowPadding)
                    .padding(.vertical, 11)
                    .accessibilityElement(children: .combine)
                }
                PanelDivider()
                HStack {
                    Spacer()
                    Button(copied ? "Copied" : "Copy report") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Health.report(), forType: .string)
                        copied = true
                    }
                    .buttonStyle(PanelButtonStyle(kind: .quiet))
                    .help("Copies these checks as text, for a bug report")
                }
                .padding(.horizontal, Panel.rowPadding)
                .padding(.vertical, 9)
            }
            .onAppear { checks = Health.checks() }

            PanelSection {
                PanelRow(title: "Updates", subtitle: "They download quietly. Restart when it suits you.") {
                    Button("Check now") { updater?.checkForUpdates() }
                        .buttonStyle(PanelButtonStyle(kind: .secondary))
                        .disabled(updater == nil)
                }
                PanelDivider()
                PanelRow(title: "Share anonymous counts",
                         subtitle: "Installs, days open, days used with an agent, how cards get answered, and update restarts. No IDs, never your code or prompts.") {
                    Toggle("", isOn: $notificationManager.telemetryEnabled).labelsHidden()
                }
            }

            HStack {
                Spacer()
                Link("Made by Deepak Maurya", destination: URL(string: "https://x.com/deepshal99")!)
                    .font(Panel.subtitle)
                    .foregroundColor(Panel.tertiary)
                Spacer()
            }
        }
    }
}
