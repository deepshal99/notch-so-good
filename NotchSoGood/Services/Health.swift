import AppKit
import ApplicationServices

/// Is everything connected? Hooks, events, usage and permissions, each as one
/// line a person can read (Settings → About), plus a plain-text report to paste
/// into a bug report.
@MainActor
enum Health {
    struct Check: Identifiable {
        enum Level { case good, warning, off }
        let id: String
        let title: String
        let detail: String
        let level: Level
    }

    static func checks() -> [Check] {
        [claudeHooks(), codexHooks(), geminiHooks(), events(), usage(), accessibility()].compactMap { $0 }
    }

    static func report() -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let lines = checks().map { "\($0.level == .good ? "✓" : ($0.level == .warning ? "!" : "–")) \($0.title): \($0.detail)" }
        return (["Notch So Good \(version) (\(build)), macOS \(os)"] + lines).joined(separator: "\n")
    }

    // MARK: - Checks

    static var claudeConnected: Bool { ourEvents(in: AgentLink.claude.hooksFile).contains("Stop") }
    static var codexConnected: Bool { !ourEvents(in: AgentLink.codex.hooksFile).isEmpty }

    /// Claude Code is here but our hooks aren't (something rewrote its
    /// settings), or Codex is here without them. An agent that's switched off
    /// isn't missing anything.
    nonisolated static func hooksMissing() -> Bool {
        let claude = AgentLink.claude, codex = AgentLink.codex
        if claude.isOn, claude.isHere, !ourEvents(in: claude.hooksFile).contains("Stop") { return true }
        // Codex only once it has a hooks file (versions without hooks never get one).
        return codex.isOn && FileManager.default.fileExists(atPath: codex.hooksFile) && ourEvents(in: codex.hooksFile).isEmpty
    }

    nonisolated private static func ourEvents(in file: String) -> Set<String> {
        guard let data = FileManager.default.contents(atPath: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = json["hooks"] as? [String: Any] else { return [] }
        var events = Set<String>()
        for (event, groups) in hooks {
            for group in groups as? [[String: Any]] ?? [] {
                for hook in group["hooks"] as? [[String: Any]] ?? []
                where (hook["command"] as? String ?? "").lowercased().contains("notchsogood") {
                    events.insert(event)
                }
            }
        }
        return events
    }

    private static func claudeHooks() -> Check {
        hooks(.claude) { events in
            events.contains("PermissionRequest") ? ("Connected", .good) : ("Connected; update Claude Code to approve from the notch", .warning)
        }
    }

    private static func codexHooks() -> Check {
        guard AgentLink.codex.isHere else {
            return Check(id: "codex", title: "Codex", detail: "Not on this Mac", level: .off)
        }
        return hooks(.codex) { events in
            (events.contains("PermissionRequest") ? "Connected" : "Connected; update Codex to approve from the notch", .good)
        }
    }

    /// Only listed for people who use Gemini CLI.
    private static func geminiHooks() -> Check? {
        guard FileManager.default.fileExists(atPath: AgentLink.gemini.hooksFile) else { return nil }
        if AgentLink.gemini.isOn, ourEvents(in: AgentLink.gemini.hooksFile).isEmpty {
            return Check(id: "gemini", title: "Gemini CLI", detail: "Needs version 0.26 or later", level: .off)
        }
        return hooks(.gemini) { _ in ("Connected (watching; approve in the terminal)", .good) }
    }

    private static func hooks(_ agent: AgentLink, connected: (Set<String>) -> (String, Check.Level)) -> Check {
        guard agent.isOn else {
            return Check(id: agent.rawValue, title: agent.name, detail: "Switched off in General", level: .off)
        }
        let events = ourEvents(in: agent.hooksFile)
        guard !events.isEmpty else {
            return Check(id: agent.rawValue, title: agent.name, detail: "Not connected. Reconnect in General.", level: .warning)
        }
        let (detail, level) = connected(events)
        return Check(id: agent.rawValue, title: agent.name, detail: detail, level: level)
    }

    private static func events() -> Check {
        let server = PermissionServer.shared
        guard server.isListening else {
            return Check(id: "events", title: "Agent events", detail: "Another copy of the app is receiving them", level: .warning)
        }
        guard let last = server.lastEventAt else {
            return Check(id: "events", title: "Agent events", detail: "Listening; none yet this launch", level: .good)
        }
        return Check(id: "events", title: "Agent events", detail: "Last one \(ago(last))", level: .good)
    }

    private static func usage() -> Check {
        let limits = UsageLimitsStore.shared
        switch limits.status {
        case .ready:
            let age = limits.lastUpdated.map(ago) ?? "now"
            return Check(id: "usage", title: "Usage limits", detail: "Updated \(age)",
                         level: (limits.lastUpdated.map { Date().timeIntervalSince($0) < 30*60 } ?? false) ? .good : .warning)
        case .loading: return Check(id: "usage", title: "Usage limits", detail: "Checking…", level: .off)
        case .signedOut: return Check(id: "usage", title: "Usage limits", detail: "Needs a Claude Pro / Max or Codex sign-in", level: .off)
        case .expired: return Check(id: "usage", title: "Usage limits", detail: "Sign-in expired; open Claude Code", level: .warning)
        case .unavailable: return Check(id: "usage", title: "Usage limits", detail: "Couldn't reach the usage service", level: .warning)
        }
    }

    private static func accessibility() -> Check {
        AXIsProcessTrusted()
            ? Check(id: "ax", title: "Accessibility", detail: "Allowed: jumps to the right window", level: .good)
            : Check(id: "ax", title: "Accessibility", detail: "Off: jumps to the app, not the window", level: .warning)
    }

    private static func ago(_ date: Date) -> String {
        let seconds = Date().timeIntervalSince(date)
        return seconds < 60 ? "just now" : "\(UsageLimitsStore.duration(seconds)) ago"
    }
}
