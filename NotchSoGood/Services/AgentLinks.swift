import Foundation

/// The agents the app connects to, and which the user has switched off. An
/// agent that's off gets our hooks taken out, and nothing puts them back.
enum AgentLink: String, CaseIterable, Identifiable {
    case claude, codex, gemini

    var id: String { rawValue }

    var name: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .gemini: return "Gemini CLI"
        }
    }

    /// Its installer in the app bundle.
    var script: String {
        switch self {
        case .claude: return "install-hooks"
        case .codex: return "install-codex-hooks"
        case .gemini: return "install-gemini-hooks"
        }
    }

    /// Where it keeps its settings.
    var folder: String {
        switch self {
        case .claude:
            return ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory() + "/.claude"
        case .codex: return NSHomeDirectory() + "/.codex"
        case .gemini: return NSHomeDirectory() + "/.gemini"
        }
    }

    var hooksFile: String { folder + (self == .codex ? "/hooks.json" : "/settings.json") }

    /// It's on this Mac (it has made its folder).
    var isHere: Bool { FileManager.default.fileExists(atPath: folder) }

    private static let offKey = "agentsOff"

    var isOn: Bool {
        get { !(UserDefaults.standard.stringArray(forKey: Self.offKey) ?? []).contains(rawValue) }
        nonmutating set {
            var off = Set(UserDefaults.standard.stringArray(forKey: Self.offKey) ?? [])
            if newValue { off.remove(rawValue) } else { off.insert(rawValue) }
            UserDefaults.standard.set(off.sorted(), forKey: Self.offKey)
        }
    }
}

/// Why the hooks didn't go in.
enum HookProblem: Equatable {
    /// No python3 that runs: Apple's Command Line Tools aren't installed.
    case needsTools
    case failed([AgentLink])

    var title: String {
        switch self {
        case .needsTools: return "One thing to install first"
        case .failed(let agents): return "Couldn't connect to \(agents.map(\.name).joined(separator: " and "))"
        }
    }

    var detail: String {
        switch self {
        case .needsTools: return "The hooks run on Python, from Apple's free Command Line Tools."
        case .failed: return "Its settings file may be broken. Sessions won't show up until this works."
        }
    }
}
