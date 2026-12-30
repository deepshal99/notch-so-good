import SwiftUI

/// The request in a card's well, told apart in greys only, so Peek stays the
/// one colour in the notch: what runs is brightest, its flags and quoted text
/// a step down, the joints between commands quietest.
enum CommandText {
    private static let bright = Color.white.opacity(0.96)
    private static let normal = Color.white.opacity(0.8)
    private static let soft = Color.white.opacity(0.62)
    private static let quiet = Color.white.opacity(0.46)

    static func styled(_ text: String, tool: String?) -> AttributedString {
        switch tool {
        case "Bash": return command(text)
        case "Edit", "MultiEdit", "Write", "NotebookEdit": return change(text)
        default: return arguments(text)
        }
    }

    private static func piece(_ text: some StringProtocol, _ color: Color) -> AttributedString {
        var out = AttributedString(String(text))
        out.foregroundColor = color
        return out
    }

    /// A file change: its path, then what goes (quiet, marked −) and what comes.
    private static func change(_ text: String) -> AttributedString {
        var out = AttributedString()
        for (i, line) in text.components(separatedBy: "\n").enumerated() {
            let color = i == 0 ? soft : (line.hasPrefix("- ") ? quiet : (line.hasPrefix("+ ") ? bright : soft))
            let shown = line.hasPrefix("- ") ? "− " + line.dropFirst(2) : line
            out += piece((i > 0 ? "\n" : "") + shown, color)
        }
        return out
    }

    /// "name: value" per line for other tools.
    private static func arguments(_ text: String) -> AttributedString {
        var out = AttributedString()
        for (i, line) in text.components(separatedBy: "\n").enumerated() {
            if i > 0 { out += piece("\n", normal) }
            if let colon = line.range(of: ": "), line[..<colon.lowerBound].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) {
                out += piece(line[..<colon.upperBound], quiet) + piece(line[colon.upperBound...], bright)
            } else {
                out += piece(line, normal)
            }
        }
        return out
    }

    /// A shell command. Only the look changes: every character stays in place.
    private static func command(_ text: String) -> AttributedString {
        // Past this it's a script: plain is just as readable, and quick.
        guard text.count <= 6000 else { return piece(text, normal) }
        var out = AttributedString(), word = "", quote: Character?, startsCommand = true, escaped = false

        func flush() {
            guard !word.isEmpty else { return }
            let color: Color
            if word.first == "\"" || word.first == "'" { color = soft }
            else if startsCommand, !word.contains("=") { color = bright; startsCommand = false }
            else if word.hasPrefix("-") { color = soft }
            else { color = normal }
            out += piece(word, color)
            word = ""
        }

        for ch in text {
            if let open = quote {
                word.append(ch)
                if ch == open, !escaped || open == "'" { quote = nil }
            } else if (ch == "\"" || ch == "'") && !escaped {
                quote = ch
                word.append(ch)
            } else if ch == " " || ch == "\t" {
                flush()
                out += piece(String(ch), normal)
            } else if (";|&\n()".contains(ch)) && !escaped {
                flush()
                out += piece(String(ch), quiet)
                startsCommand = true
            } else {
                word.append(ch)
            }
            escaped = ch == "\\" && !escaped
        }
        flush()
        return out
    }
}
