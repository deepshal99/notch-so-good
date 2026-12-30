import Foundation

/// Commands that are hard to undo: they delete, overwrite, publish, rewrite
/// history or run something straight off the internet. The card asks twice for
/// these. It's a hint, not a guarantee: the full command always shows too.
enum CommandRisk {
    /// Where a command can start: the line, a separator, a quote (`bash -c "rm …"`),
    /// a path (`/bin/rm`) or a backslash (`\rm`).
    private static let start = #"(?:^|[\s;&|(`"'{/\\])"#
    /// The rest of the same command, up to the next separator.
    private static let rest = #"[^;&|\n]*"#
    /// `git`, with any global options before its subcommand (`git -C api push`).
    private static let git = start + #"git(?:\s+-[Cc]\s+\S+|\s+--?[\w-]+(?:=\S+)?)*\s+"#

    /// Matched case-insensitively.
    private static let patterns: [NSRegularExpression] = [
        // git: history and uncommitted work
        git + "push" + rest + #"\s(?:--force\S*|-[a-z]*f[a-z]*|--delete|-d|--mirror|\+\S+)(?=\s|$|["'])"#,
        git + "reset" + rest + #"\s--hard\b"#,
        git + "clean" + #"(?!"# + rest + #"\s(?:-[a-z]*n|--dry-run))"# + rest + #"\s(?:-[a-z]*f|--force)"#,
        git + #"checkout\s+(?:"# + rest + #"\s)?(?:--\s+\S|\.(?:\s|$)|-f\b|--force\b)"#,
        git + #"restore\b(?!"# + rest + #"--staged(?!"# + rest + #"--worktree))"# + rest + #"\s\S"#,
        git + #"stash\s+(?:drop|clear)\b"#,
        git + #"(?:filter-branch|filter-repo)\b"#,
        git + #"(?:reflog\s+expire|update-ref\s+-d|worktree\s+remove"# + rest + #"\s(?:-f|--force))\b"#,
        // files and disks
        #"\bsudo\s+(?:\S*/)?rm\b"#,
        start + "find" + #"\s[^;|\n]*\s(?:-delete\b|-exec(?:dir)?\s+(?:\S*/)?rm\b)"#,
        start + "(?:shred|srm|mkfs(?:\\.\\w+)?|fdisk|newfs\\w*)" + #"\s"#,
        start + "truncate" + rest + #"\s(?:-s|--size)"#,
        start + "dd" + rest + #"\s(?:if|of)="#,
        start + #"diskutil\s+(?:erase\w*|partitiondisk|reformat|zerodisk|secureerase|apfs\s+delete\w*)"#,
        start + "chmod" + rest + #"\s(?:-r\s+0?777|0?777\s+-r|-[a-z]*r[a-z]*\s+0?777)\b"#,
        start + "rsync" + rest + #"\s--delete"#,
        #">\s*/dev/(?:r?disk|sd|nvme)"#,
        start + #"crontab\s+-r\b"#,
        // straight off the internet, into a shell
        #"\|\s*(?:sudo\s+)?(?:\S*/)?(?:ba|z|da|k)?sh(?=\s+-|\s*(?:$|[;&|)\n]))"#,
        #"(?:ba|z)?sh\s+<\(\s*(?:curl|wget)\b"#,
        #"(?:\beval|sh\s+-c)\s+["']?(?:\$\(|`)\s*(?:curl|wget)\b"#,
        // infrastructure and cloud
        start + "(?:terraform|tofu|terragrunt|pulumi|cdk)" + rest + #"\s(?:destroy|-destroy|-auto-approve|--auto-approve)\b"#,
        start + "kubectl" + rest + #"\sdelete\b"#,
        start + "helm" + rest + #"\s(?:uninstall|delete)\b"#,
        start + #"aws\s"# + rest + #"\b(?:s3\s+(?:rb\b|rm\b"# + rest + #"--recursive|sync\b"# + rest + #"--delete)|(?:delete|terminate|purge)-\w+)"#,
        start + "(?:gcloud|az|doctl|flyctl|fly|heroku|vercel|wrangler|netlify|railway)" + rest + #"\s(?:\S+:)?(?:delete|destroy|remove|rm)\b"#,
        start + "gsutil" + rest + #"\srm\b"#,
        start + #"docker\s+(?:\w+\s+)?prune\b"#,
        start + #"docker\s+volume\s+rm\b"#,
        start + #"docker(?:-compose|\s+compose)"# + rest + #"\sdown\b"# + rest + #"\s(?:-v|--volumes)\b"#,
        start + #"gh\s+(?:repo|release|secret|gist)\s+delete\b"#,
        start + "(?:curl|gh\\s+api)" + rest + #"\s(?:-x|--request|--method)[\s=]*["']?delete\b"#,
        // published for everyone
        start + #"(?:npm|pnpm|yarn|bun|cargo|poetry)\s+(?:npm\s+)?(?:un)?publish\b"#,
        start + #"(?:twine\s+upload|gem\s+push|pod\s+trunk\s+push)\b"#,
        // databases
        start + #"(?:dropdb|dropuser)\s"#,
        start + #"supabase\s+db\s+reset\b"#,
        #"\bprisma\s+(?:migrate\s+reset|db\s+push\b"# + rest + #"--(?:force-reset|accept-data-loss))"#,
        #"\bdb:(?:drop|reset|purge)\b|\bmigrate:(?:fresh|reset)\b|\bmanage\.py\s+(?:flush|reset_db)\b"#,
        start + "redis-cli" + rest + #"\bflush(?:all|db)\b"#,
        start + #"(?:psql|mysql|mariadb|sqlite3|duckdb|mongosh?|cockroach|clickhouse(?:-client)?|bq|wrangler\s+d1|turso)\b[\s\S]*\b(?:drop\s+(?:table|database|schema|view|column|index)|truncate\b|delete\s+from|dropdatabase|deletemany)"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    /// `git branch -D` force-deletes; `-d` refuses unmerged work, so case matters.
    private static let forceBranchDelete = try! NSRegularExpression(
        pattern: git + #"branch\s+(?:\S+\s+)*(?:-[a-zA-Z]*D\b|--delete\s+--force\b|--force\s+--delete\b)"#)

    /// `rm` and everything after it in the same command. `git rm` is left out:
    /// it only removes what git can bring back.
    private static let rm = try! NSRegularExpression(pattern: #"(?<!git)"# + start + #"rm((?:\s+[^\s;&|]+)+)"#)

    static func looksDestructive(_ command: String) -> Bool {
        let c = withoutProse(command)
        let range = NSRange(c.startIndex..., in: c)
        if isRecursiveRemove(c, range) { return true }
        if forceBranchDelete.firstMatch(in: c, range: range) != nil { return true }
        return patterns.contains { $0.firstMatch(in: c, range: range) != nil }
    }

    /// A connected app's tool whose name says it deletes something
    /// (`mcp__github__delete_repository`).
    static func toolLooksDestructive(_ toolName: String) -> Bool {
        guard toolName.hasPrefix("mcp__") else { return false }
        let action = toolName.components(separatedBy: "__").dropFirst(2).joined(separator: "_").lowercased()
        let words = action.split(whereSeparator: { !$0.isLetter })
        return words.contains { ["delete", "destroy", "drop", "purge", "truncate", "wipe", "erase", "trash"].contains($0) }
    }

    /// Any `rm` that recurses: `-r`, `-R`, `-rf`, `-rfv`, `-f -r`, `docs -rf`, `--recursive`.
    private static func isRecursiveRemove(_ command: String, _ range: NSRange) -> Bool {
        for match in rm.matches(in: command, range: range) {
            guard let words = Range(match.range(at: 1), in: command) else { continue }
            for token in command[words].split(whereSeparator: \.isWhitespace) {
                if token == "--" { break }
                if token == "--recursive" { return true }
                if token.hasPrefix("-"), !token.hasPrefix("--"), token.dropFirst().contains(where: { $0 == "r" || $0 == "R" }) {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Words that aren't commands

    /// Commands whose quoted arguments are only text: a commit message about
    /// `rm -rf` removes nothing.
    private static let prose = try! NSRegularExpression(
        pattern: #"^\s*(?:\w+=\S*\s+)*(?:echo|printf|[ef]?grep|rg|ag|git\s+(?:commit|grep|log|tag)|gh\s+(?:pr|issue)\s+\w+)\b"#)
    /// `cat <<'EOF' … EOF`: a document, not commands.
    private static let document = try! NSRegularExpression(
        pattern: #"\b(?:cat|tee)\b[^\n]*<<-?\s*["']?(\w+)["']?[^\n]*\n[\s\S]*?\n\s*\1\b"#)

    private static func withoutProse(_ command: String) -> String {
        var text = command
        while let match = document.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) {
            text.replaceSubrange(range, with: "cat")
        }
        var out = "", segment = "", quoted = "", quote: Character?
        func isProse() -> Bool { prose.firstMatch(in: segment, range: NSRange(segment.startIndex..., in: segment)) != nil }
        var escaped = false
        for ch in text {
            if let open = quote {
                quoted.append(ch)
                if ch == open && !(escaped && open == "\"") {
                    // A substitution inside double quotes still runs.
                    let runs = open == "\"" && (quoted.contains("$(") || quoted.contains("`"))
                    segment += isProse() && !runs ? "''" : quoted
                    quote = nil; quoted = ""
                }
            } else if (ch == "\"" || ch == "'") && !escaped {
                quote = ch; quoted = String(ch)
            } else if ch == ";" || ch == "&" || ch == "|" || ch == "\n" {
                out += segment + String(ch); segment = ""
            } else {
                segment.append(ch)
            }
            escaped = ch == "\\" && !escaped
        }
        return out + segment + quoted
    }
}
