import Foundation

/// One step of an agent's checklist.
struct PlanStep: Equatable {
    var id: String
    var title: String
    /// "pending", "in_progress" or "completed" (empty: unchanged, in an update).
    var status: String

    init(id: String, title: String, status: String) {
        self.id = id; self.title = title; self.status = status
    }

    init?(json: [String: Any], index: Int) {
        guard let title = json["title"] as? String else { return nil }
        self.init(id: json["id"] as? String ?? "\(index)", title: title, status: json["status"] as? String ?? "pending")
    }
}

/// What a waiting card asks of the user, and how they can answer.
enum CardInteraction: Equatable {
    /// A tool call the agent wants to run. `always` is the rule "Always allow"
    /// would save, exactly as Claude Code suggests it ("Bash(npm test)"), with
    /// where it goes; nil when there's nothing to save (Codex, or no suggestion).
    case permission(always: AlwaysRule?)
    /// A plan waiting for approval before the agent leaves plan mode.
    case plan
    /// One to four multiple-choice questions.
    case question([AgentQuestion])

    struct AlwaysRule: Equatable {
        let label: String
        /// "localSettings", "projectSettings", "userSettings", "session", or
        /// "mixed" when its rules go to different places (the label says where).
        let destination: String

        /// "this project" / "all projects" / "this session".
        var scope: String {
            switch destination {
            case "userSettings": return "all projects"
            case "session": return "this session"
            default: return "this project"
            }
        }

        /// "Saves Bash(npm test) for this project".
        var summary: String { destination == "mixed" ? "Saves \(label)" : "Saves \(label) for \(scope)" }

        /// The button: how far "always" reaches.
        var button: String {
            switch destination {
            case "userSettings": return "Always, everywhere"
            case "session": return "This session"
            case "mixed": return "Always allow"
            default: return "Always in this project"
            }
        }

        /// The rule without its wrapper: "Bash(npm test:*)" → "npm test:*",
        /// "WebFetch(domain:example.com)" → "example.com". Several rules stay as they are.
        var short: String {
            guard label.hasSuffix(")"), let open = label.firstIndex(of: "("),
                  !label[..<open].contains(" "), !label.dropLast().contains("), ") else { return label }
            let inner = String(label[label.index(after: open)...].dropLast())
            return inner.hasPrefix("domain:") ? String(inner.dropFirst("domain:".count)) : inner
        }
    }
}

/// What else the hook said about a request, beyond the text on the card.
struct RequestFacts: Equatable {
    /// What "This session" would allow ("file edits"), as Claude Code suggests; nil: not offered.
    var sessionLabel: String? = nil
    /// Characters of the request too long to show.
    var cut = 0
    /// The command asks to run outside the agent's sandbox.
    var unsandboxed = false
    /// A Write over a file that's already there.
    var replacesFile = false
}

/// Why a card asks twice before allowing.
enum Caution: Equatable {
    case hardToUndo, noSandbox, cutShort

    var label: String {
        switch self {
        case .hardToUndo: return "Hard to undo"
        case .noSandbox: return "No sandbox"
        case .cutShort: return "Cut short"
        }
    }

    /// On the card, under its buttons: one short line.
    var note: String {
        switch self {
        case .hardToUndo: return "Deletes, publishes or overwrites. Asks twice."
        case .noSandbox: return "Runs outside the sandbox. Asks twice."
        case .cutShort: return "Too long to show. The rest is in the terminal."
        }
    }

    /// Spoken, and shown on hover.
    var explanation: String {
        switch self {
        case .hardToUndo: return "This deletes, publishes or overwrites something. Allow asks twice."
        case .noSandbox: return "This runs outside the agent's sandbox. Allow asks twice."
        case .cutShort: return "It's too long to show in full here. Read the rest in the terminal. Allow asks twice."
        }
    }
}

/// An `AskUserQuestion` question, as the card shows it.
struct AgentQuestion: Equatable {
    struct Option: Equatable {
        let label: String
        let description: String
    }

    let question: String
    let header: String
    let multiSelect: Bool
    let options: [Option]

    init(question: String, header: String, multiSelect: Bool, options: [Option]) {
        self.question = question
        self.header = header
        self.multiSelect = multiSelect
        self.options = options
    }

    /// From the hook's cleaned JSON; nil if it isn't a usable question.
    init?(json: [String: Any]) {
        guard let question = json["question"] as? String, !question.isEmpty,
              let raw = json["options"] as? [[String: Any]] else { return nil }
        let options = raw.compactMap { option -> Option? in
            guard let label = option["label"] as? String, !label.isEmpty else { return nil }
            return Option(label: label, description: option["description"] as? String ?? "")
        }
        guard !options.isEmpty else { return nil }
        self.init(question: question, header: json["header"] as? String ?? "",
                  multiSelect: json["multiSelect"] as? Bool ?? false, options: Array(options.prefix(6)))
    }

    /// The answer string Claude Code expects: the label, or labels joined with
    /// commas for multi-select.
    static func answer(_ labels: [String]) -> String { labels.joined(separator: ", ") }
}

/// How the user answered a waiting card.
enum CardResponse: Equatable {
    case allow
    /// Allow, and keep allowing the same thing until the session ends.
    case allowSession
    case allowAlways
    /// Don't run it. The note, if there is one, tells the agent what to do instead.
    case deny(note: String?)
    /// Keep planning: what the user wants changed first.
    case revisePlan(String)
    /// Approve a plan; `acceptEdits` also switches the session to auto-accept edits.
    case approvePlan(acceptEdits: Bool)
    /// Question text → chosen answer.
    case answer([String: String])
    /// Give the decision back to the agent's own prompt in the terminal.
    case handOff

    /// The reply the hook bridge turns into the agent's own format.
    var reply: [String: Any]? {
        switch self {
        case .allow: return ["decision": "allow"]
        case .allowSession: return ["decision": "allow", "session": true]
        case .allowAlways: return ["decision": "allow", "always": true]
        case .deny(let note):
            guard let note = note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty else {
                return ["decision": "deny", "reason": "Denied from Notch So Good"]
            }
            return ["decision": "deny", "reason": "The user declined this and said: \(note)"]
        case .revisePlan(let changes): return ["decision": "deny", "reason": changes]
        case .approvePlan(let acceptEdits): return ["decision": "allow", "mode": acceptEdits ? "acceptEdits" : "default"]
        case .answer(let answers): return ["answers": answers]
        case .handOff: return nil
        }
    }
}

/// A command or plan shown in full on a card: control characters out (they
/// could hide what's really there), newlines and tabs kept, length capped.
enum CardText {
    /// The hook already stops at 20,000 and says how much is missing; this only
    /// guards against something that isn't our hook.
    static let limit = 24_000

    /// The start of a long text: enough to tell how many lines it needs,
    /// without laying out all of it.
    static func opening(_ text: String, lines: Int) -> String {
        guard text.count > 2000 else { return text }
        var kept = 0, end = text.startIndex
        while end < text.endIndex, kept <= lines, text.distance(from: text.startIndex, to: end) < 2000 {
            guard let newline = text[end...].firstIndex(of: "\n") else { return String(text.prefix(2000)) }
            end = text.index(after: newline); kept += 1
        }
        return String(text[..<end])
    }

    static func clean(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let scalars = raw.unicodeScalars.filter { scalar in
            scalar == "\n" || scalar == "\t" || !CharacterSet.controlCharacters.contains(scalar)
        }
        var text = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        // Tabs read as wide gaps in a narrow well.
        text = text.replacingOccurrences(of: "\t", with: "  ")
        guard !text.isEmpty else { return nil }
        return text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
    }

    /// A plan's opening: its first heading (as the card's subtitle) and the rest.
    static func planSummary(_ plan: String) -> (title: String?, body: String) {
        var lines = plan.components(separatedBy: "\n")
        var title: String?
        if let first = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
           lines[first].trimmingCharacters(in: .whitespaces).hasPrefix("#") {
            title = lines[first].trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespaces))
            lines.remove(at: first)
        }
        let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (title?.isEmpty == true ? nil : title, body)
    }
}
