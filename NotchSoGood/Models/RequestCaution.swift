import Foundation

/// What a waiting card can offer, worked out from the request itself.
extension NotchNotification {
    /// The request changes a file, so its detail is a path and a diff.
    var changesFile: Bool {
        ["Edit", "MultiEdit", "Write", "NotebookEdit"].contains(toolName ?? "")
    }

    /// Why this card asks twice before allowing, if it should. Judged on the
    /// full command, never a shortened one, and only on what runs: a file that
    /// mentions `rm -rf` removes nothing.
    var caution: Caution? {
        guard isInteractivePermission, tour == nil, case .permission = interaction, let toolName else { return nil }
        if toolName == "Bash", CommandRisk.looksDestructive(detail ?? message) { return .hardToUndo }
        if CommandRisk.toolLooksDestructive(toolName) { return .hardToUndo }
        if facts.unsandboxed { return .noSandbox }
        return facts.cut > 0 ? .cutShort : nil
    }

    /// "This session" is there to skip repeats of something harmless.
    var offersSession: Bool { facts.sessionLabel != nil && caution == nil }

    /// "Always allow", with the rule it would save.
    var alwaysRule: CardInteraction.AlwaysRule? {
        guard caution == nil, case .permission(let rule) = interaction else { return nil }
        return rule
    }

    /// The headline without the file or site, for when that doesn't fit (it's
    /// in the request below anyway): "Claude wants to replace a file".
    var shortTitle: String? {
        guard let title, let toolName, let wants = title.range(of: " wants to ") else { return title }
        return title[..<wants.upperBound] + RequestTitle.action(tool: toolName, detail: nil, replacesFile: facts.replacesFile)
    }

    /// Cards whose "no" can come with a note.
    var takesNote: Bool {
        guard isInteractivePermission, tour == nil else { return false }
        if case .question = interaction { return false }
        return true
    }

    /// The request as the card shows it, saying so if some of it is missing.
    var fullText: String {
        let text = detail ?? message
        return facts.cut > 0 ? text + "\n\n… \(facts.cut.formatted()) more characters. Read the rest in the terminal." : text
    }
}
