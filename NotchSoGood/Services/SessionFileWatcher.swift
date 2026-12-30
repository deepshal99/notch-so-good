import Foundation

/// Watches Claude Code's JSONL conversation files for interrupt signals.
/// When someone presses Esc during a turn, Claude Code writes a line it only
/// ever uses for that ("[Request interrupted by user…"), as its own message or
/// as a failed tool's result. A command that merely prints the word
/// "interrupted" isn't one. We use it to take the session's waiting cards down.
class SessionFileWatcher {
    static let shared = SessionFileWatcher()

    private let queue = DispatchQueue(label: "com.notchsogood.filewatcher", qos: .utility)
    private var watchers: [String: FileWatcherState] = [:]  // sessionId -> state
    private let lock = NSLock()

    private struct FileWatcherState {
        let sessionId: String
        let filePath: String
        var fileOffset: UInt64
        var source: DispatchSourceFileSystemObject?
        var fileDescriptor: Int32
    }

    private let projectsDir = (ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 }
                               ?? NSHomeDirectory() + "/.claude") + "/projects"

    // MARK: - Public API

    /// Start watching a session's JSONL file for interrupts
    func startWatching(sessionId: String, cwd: String?) {
        queue.async { [weak self] in
            self?.setupWatcher(sessionId: sessionId, cwd: cwd)
        }
    }

    /// Stop watching a session
    func stopWatching(sessionId: String) {
        queue.async { [weak self] in
            self?.teardownWatcher(sessionId: sessionId)
        }
    }

    /// Stop all watchers
    func stopAll() {
        lock.lock()
        let ids = Array(watchers.keys)
        lock.unlock()
        for id in ids {
            teardownWatcher(sessionId: id)
        }
    }

    // MARK: - Private

    private func setupWatcher(sessionId: String, cwd: String?) {
        // Already watching this session
        lock.lock()
        if watchers[sessionId] != nil {
            lock.unlock()
            return
        }
        lock.unlock()

        // Find the JSONL file — try direct path construction first, then glob.
        // The file may not exist yet; retry with backoff (2s, 4s, 8s, 16s, 32s).
        guard let filePath = findJsonlFile(sessionId: sessionId, cwd: cwd) else {
            retryWatch(sessionId: sessionId, cwd: cwd, attempt: 1)
            return
        }

        beginWatching(sessionId: sessionId, filePath: filePath)
    }

    private func retryWatch(sessionId: String, cwd: String?, attempt: Int) {
        guard attempt <= 5 else { return }
        queue.asyncAfter(deadline: .now() + Double(1 << attempt)) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let alreadyWatching = self.watchers[sessionId] != nil
            self.lock.unlock()
            guard !alreadyWatching else { return }
            if let path = self.findJsonlFile(sessionId: sessionId, cwd: cwd) {
                self.beginWatching(sessionId: sessionId, filePath: path)
            } else {
                self.retryWatch(sessionId: sessionId, cwd: cwd, attempt: attempt + 1)
            }
        }
    }

    private func beginWatching(sessionId: String, filePath: String) {
        let fd = open(filePath, O_RDONLY | O_EVTONLY)
        guard fd >= 0 else { return }

        // Start from end of file — we only care about new writes
        let fileSize = lseek(fd, 0, SEEK_END)
        let offset = fileSize >= 0 ? UInt64(fileSize) : 0

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend],
            queue: queue
        )

        let state = FileWatcherState(
            sessionId: sessionId,
            filePath: filePath,
            fileOffset: offset,
            source: source,
            fileDescriptor: fd
        )

        source.setEventHandler { [weak self] in
            self?.handleFileChange(sessionId: sessionId)
        }

        source.setCancelHandler {
            close(fd)
        }

        lock.lock()
        watchers[sessionId] = state
        lock.unlock()

        source.resume()
    }

    private func teardownWatcher(sessionId: String) {
        lock.lock()
        guard var state = watchers.removeValue(forKey: sessionId) else {
            lock.unlock()
            return
        }
        lock.unlock()

        state.source?.cancel()
        state.source = nil
    }

    private func handleFileChange(sessionId: String) {
        lock.lock()
        guard let state = watchers[sessionId] else {
            lock.unlock()
            return
        }
        lock.unlock()

        // Read new bytes from the file
        guard let fileHandle = FileHandle(forReadingAtPath: state.filePath) else { return }
        defer { fileHandle.closeFile() }

        // Handle truncation/rewrite — if the file shrank, start over from the top
        let endOffset = fileHandle.seekToEndOfFile()
        var readFrom = state.fileOffset
        if endOffset < readFrom {
            readFrom = 0
        }
        fileHandle.seek(toFileOffset: readFrom)
        let newData = fileHandle.readDataToEndOfFile()
        guard !newData.isEmpty else { return }

        // Only whole lines: one still being written is read next time.
        guard let lastNewline = newData.lastIndex(of: 0x0A) else {
            if newData.count > 8_000_000 {
                lock.lock(); watchers[sessionId]?.fileOffset = readFrom + UInt64(newData.count); lock.unlock()
            }
            return
        }
        let whole = newData[newData.startIndex...lastNewline]
        let newOffset = readFrom + UInt64(whole.count)

        // Update offset
        lock.lock()
        watchers[sessionId]?.fileOffset = newOffset
        lock.unlock()

        // Parse new lines for interrupt signals. Transcripts carry whole tool
        // results; only lines that could be an interrupt are worth parsing.
        guard whole.range(of: Data("[Request interrupted".utf8)) != nil,
              let text = String(data: whole, encoding: .utf8) else { return }

        for line in text.split(separator: "\n") where line.contains("[Request interrupted") {
            guard let data = line.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            guard json["type"] as? String == "user", let message = json["message"] as? [String: Any] else { continue }
            if let text = message["content"] as? String, Self.isInterrupt(text) {
                handleInterrupt(sessionId: sessionId)
                return
            }
            for block in message["content"] as? [[String: Any]] ?? [] {
                let failed = block["type"] as? String == "tool_result" && block["is_error"] as? Bool == true
                let said = block["type"] as? String == "text"
                if (failed && Self.isInterrupt(block["content"] as? String ?? ""))
                    || (said && Self.isInterrupt(block["text"] as? String ?? "")) {
                    handleInterrupt(sessionId: sessionId)
                    return
                }
            }
        }
    }

    static func isInterrupt(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[Request interrupted by user")
    }

    private func handleInterrupt(sessionId: String) {
        DispatchQueue.main.async {
            NotificationManager.shared.handleInterrupt(sessionId: sessionId)
        }
    }

    // MARK: - File discovery

    private func findJsonlFile(sessionId: String, cwd: String?) -> String? {
        // Strategy 1: If we know the cwd, construct the path directly
        if let cwd = cwd, !cwd.isEmpty {
            let encoded = cwd.replacingOccurrences(of: "/", with: "-")
            let directPath = "\(projectsDir)/\(encoded)/\(sessionId).jsonl"
            if FileManager.default.fileExists(atPath: directPath) {
                return directPath
            }
            // Also try with spaces replaced by hyphens
            let encodedHyphens = encoded.replacingOccurrences(of: " ", with: "-")
            let hyphenPath = "\(projectsDir)/\(encodedHyphens)/\(sessionId).jsonl"
            if FileManager.default.fileExists(atPath: hyphenPath) {
                return hyphenPath
            }
        }

        // Strategy 2: Glob for the session ID across all project dirs
        let fm = FileManager.default
        guard let projectDirs = try? fm.contentsOfDirectory(atPath: projectsDir) else { return nil }

        for dir in projectDirs {
            let candidate = "\(projectsDir)/\(dir)/\(sessionId).jsonl"
            if fm.fileExists(atPath: candidate) {
                return candidate
            }
        }

        return nil
    }
}
