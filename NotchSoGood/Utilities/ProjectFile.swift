import Foundation

/// What "Auto-accept" may cover.
enum ProjectFile {
    /// Whether a path is a plain file of this project: inside its folder (by
    /// its real path), and not git's, an agent's or an editor's own settings.
    static func isOrdinary(_ path: String, in folder: String) -> Bool {
        guard folder.hasPrefix("/"), folder != "/" else { return false }
        let full = path.hasPrefix("/") ? path : folder + "/" + path
        // The file may not exist yet, so its folder is what gets resolved.
        let url = URL(fileURLWithPath: full).standardizedFileURL
        let real = url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent)
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: real.path)) != nil { return false }
        let root = URL(fileURLWithPath: folder).standardizedFileURL.resolvingSymlinksInPath().path
        guard root != NSHomeDirectory(), real.path.hasPrefix(root + "/") else { return false }
        let inside = real.path.dropFirst(root.count + 1).split(separator: "/").map { $0.lowercased() }
        let guarded: Set<String> = [".git", ".claude", ".codex", ".gemini", ".vscode", ".idea", ".husky", ".mcp.json", ".envrc"]
        return !inside.contains { guarded.contains($0) || $0.hasPrefix(".env") }
    }
}
