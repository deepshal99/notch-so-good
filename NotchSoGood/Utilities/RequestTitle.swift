import Foundation

/// What an agent is asking to do, as the end of a sentence: "Claude wants to
/// run", "… edit store.ts", "… fetch example.com". The card's body shows the
/// request itself in full; this is only its headline.
enum RequestTitle {
    static func action(tool: String, detail: String?, replacesFile: Bool = false) -> String {
        let first = (detail ?? "").components(separatedBy: "\n").first?.trimmingCharacters(in: .whitespaces) ?? ""
        let file = first.isEmpty ? "a file" : (first as NSString).lastPathComponent
        switch tool {
        case "Bash": return "run"
        case "Edit", "MultiEdit": return "edit \(file)"
        case "NotebookEdit": return "edit \(file)"
        case "Write": return "\(replacesFile ? "replace" : "create") \(file)"
        case "apply_patch": return "change files"
        case "Read": return "read \(first.isEmpty ? "a file" : file)"
        case "WebFetch": return "fetch \(URL(string: first)?.host ?? "a page")"
        case "WebSearch": return "search the web"
        case "CronCreate": return "schedule a task"
        case "CronDelete": return "cancel a scheduled task"
        case "Skill": return "use a skill"
        case "Agent", "Task": return "start a subagent"
        default:
            if let server = server(of: tool) { return "use \(server)" }
            return tool.isEmpty ? "use a tool" : "use \(words(tool))"
        }
    }

    /// The tool a connected app offers, in words: `mcp__github__create_issue` → "create issue".
    static func toolWords(_ tool: String) -> String? {
        let parts = tool.components(separatedBy: "__")
        guard parts.count >= 3, parts[0] == "mcp" else { return nil }
        return words(parts[2...].joined(separator: " "))
    }

    /// "claude_ai_Google_Drive" → "Google Drive", "github" → "GitHub".
    static func server(of tool: String) -> String? {
        let parts = tool.components(separatedBy: "__")
        guard parts.count >= 2, parts[0] == "mcp", !parts[1].isEmpty else { return nil }
        var name = parts[1]
        if name.hasPrefix("plugin_") {
            // "plugin_<plugin>_<server>": the server is the part that says something.
            name = name.split(separator: "_").last.map(String.init) ?? name
        }
        if name.hasPrefix("claude_ai_") { name = String(name.dropFirst("claude_ai_".count)) }
        let known = ["github": "GitHub", "gitlab": "GitLab", "aws": "AWS", "ide": "your editor", "magicpath": "MagicPath", "posthog": "PostHog"]
        if let nice = known[name.lowercased()] { return nice }
        return name.split(whereSeparator: { $0 == "_" || $0 == "-" }).map { word in
            word.first?.isUppercase == true ? String(word) : word.prefix(1).uppercased() + word.dropFirst()
        }.joined(separator: " ")
    }

    /// "batch_design" / "getDocument" → "batch design" / "get document".
    private static func words(_ raw: String) -> String {
        var out = ""
        for ch in raw {
            if ch == "_" || ch == "-" { out.append(" ") }
            else if ch.isUppercase, let last = out.last, last.isLowercase { out += " " + ch.lowercased() }
            else { out.append(ch) }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }
}
