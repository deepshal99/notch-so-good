// What a request is called on its card, and which files "Auto-accept" covers.
import Foundation

var failures = 0
func check<T: Equatable>(_ got: T, _ wanted: T, _ what: String) {
    if got != wanted { failures += 1; print("  FAIL \(what): got \(got), wanted \(wanted)") }
}

let titles: [(tool: String, detail: String?, replaces: Bool, wanted: String)] = [
    ("Bash", "npm test", false, "run"),
    ("Edit", "/x/src/store.ts\n- a\n+ b", false, "edit store.ts"),
    ("MultiEdit", "/x/store.ts", false, "edit store.ts"),
    ("Edit", nil, false, "edit a file"),
    ("Write", "/x/new.ts\nhi", false, "create new.ts"),
    ("Write", "/x/new.ts\nhi", true, "replace new.ts"),
    ("Read", "", false, "read a file"),
    ("apply_patch", "*** Begin Patch", false, "change files"),
    ("WebFetch", "https://example.com/a?b=c", false, "fetch example.com"),
    ("WebFetch", "not a link", false, "fetch a page"),
    ("WebSearch", "cats", false, "search the web"),
    ("Task", "Look around", false, "start a subagent"),
    ("mcp__github__create_issue", nil, false, "use GitHub"),
    ("mcp__claude_ai_Google_Drive__search_files", nil, false, "use Google Drive"),
    ("mcp__plugin_paper-desktop_paper__get_tree", nil, false, "use Paper"),
    ("mcp____odd", nil, false, "use mcp    odd"),
    ("getDocument", nil, false, "use get document"),
    ("", nil, false, "use a tool"),
]
for t in titles { check(RequestTitle.action(tool: t.tool, detail: t.detail, replacesFile: t.replaces), t.wanted, t.tool) }
check(RequestTitle.toolWords("mcp__github__create_issue"), "create issue", "tool words")
check(RequestTitle.toolWords("Bash"), nil, "tool words of a built-in")

// A real folder, because links are part of the question.
let fm = FileManager.default
let base = fm.temporaryDirectory.appendingPathComponent("nsg-request-tests-\(getpid())")
let project = base.appendingPathComponent("project"), outside = base.appendingPathComponent("outside")
try! fm.createDirectory(at: project.appendingPathComponent("src"), withIntermediateDirectories: true)
try! fm.createDirectory(at: outside, withIntermediateDirectories: true)
try! "x".write(to: outside.appendingPathComponent("secret"), atomically: true, encoding: .utf8)
try! fm.createSymbolicLink(at: project.appendingPathComponent("away"), withDestinationURL: outside)
try! fm.createSymbolicLink(at: project.appendingPathComponent("link.ts"), withDestinationURL: outside.appendingPathComponent("secret"))
defer { try? fm.removeItem(at: base) }
let root = project.path

for (path, wanted) in [
    ("\(root)/src/a.ts", true), ("src/a.ts", true), ("\(root)/new.ts", true), ("\(root)/src/../a.ts", true),
    ("\(root)/../outside/secret", false), ("/etc/hosts", false), ("\(root)-other/a.ts", false), (root, false),
    ("\(root)/away/secret", false), ("\(root)/link.ts", false),
    ("\(root)/.git/hooks/pre-commit", false), ("\(root)/.GIT/config", false), ("\(root)/.claude/settings.json", false),
    ("\(root)/.env", false), ("\(root)/.env.local", false), ("\(root)/src/.husky/pre-push", false), ("\(root)/.gitignore", true),
] { check(ProjectFile.isOrdinary(path, in: root), wanted, path.replacingOccurrences(of: base.path, with: "…")) }
check(ProjectFile.isOrdinary(NSHomeDirectory() + "/a.ts", in: NSHomeDirectory()), false, "a session in the home folder")
check(ProjectFile.isOrdinary("/etc/hosts", in: "/"), false, "a session at the root")
check(ProjectFile.isOrdinary("a.ts", in: "project"), false, "a folder that isn't a full path")

print(failures == 0 ? "  Requests: all \(titles.count + 22) checks passed" : "  Requests: \(failures) FAILED")
try? fm.removeItem(at: base)
exit(failures == 0 ? 0 : 1)
