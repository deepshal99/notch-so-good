import Foundation
import Security

/// Live rate-limit status for the menu bar — mirrors the iOS "Limits" widget,
/// extended to also cover OpenAI Codex CLI. For Claude Code it reads the OAuth
/// token from the login Keychain and polls the (undocumented) usage endpoint
/// that powers `/usage` in the CLI:
/// GET https://api.anthropic.com/api/oauth/usage
/// → {"five_hour":{"utilization":37.0,"resets_at":"ISO8601"},"seven_day":{...},
///    "seven_day_opus":{...}, ...} where utilization is percent used (0–100).
/// For Codex CLI it reads the OAuth token from ~/.codex/auth.json and polls
/// the (undocumented) endpoint that powers the ChatGPT web usage dashboard:
/// GET https://chatgpt.com/backend-api/wham/usage
/// → {"rate_limit":{"primary_window":{"used_percent":9,"reset_at":<epoch>,
///    "limit_window_seconds":18000},"secondary_window":{...}}} where
/// primary_window is the rolling 5-hour "Session" window and secondary_window
/// is the rolling weekly "Weekly" window.
/// Everything is best-effort. A source that fails keeps its last numbers,
/// marked with their age; a window whose reset time passes is treated as fresh
/// at once and re-fetched.
@MainActor
final class UsageLimitsStore: ObservableObject {
    static let shared = UsageLimitsStore()

    struct LimitWindow: Identifiable {
        let label: String        // "Session", "Weekly", "Weekly · Opus", ...
        let percentLeft: Int     // 0–100
        var resetsAt: Date?
        var source: AgentSource = .claude
        /// When these numbers were read: the menu says so once they're old.
        var fetchedAt = Date()
        var id: String { "\(source.rawValue)_\(label)" }

        /// Older than two refreshes: shown, but marked with its age.
        var isStale: Bool { Date().timeIntervalSince(fetchedAt) > 25*60 }
    }

    /// Why the card has nothing to show. Surfaced in the menu instead of hiding
    /// the card entirely — silently vanishing is indistinguishable from "the
    /// feature isn't there", which is how this looked when a fetch failed.
    enum Status: Equatable {
        case loading
        case ready
        case signedOut        // no OAuth token we can read (or an API-key / cloud setup)
        case expired          // the sign-in was rejected: Claude Code will refresh it
        case unavailable      // network error, non-200, or unparseable response
    }

    @Published var windows: [LimitWindow] = []
    @Published var lastUpdated: Date?
    @Published var status: Status = .loading

    private var refreshTimer: Timer?
    /// Fires when the next window resets, so the numbers move at once.
    private var resetTimer: Timer?
    private var lastFetchAt: Date?
    private var isFetching = false
    /// resets_at values we've already alerted for — one low-limit nudge per window.
    /// Heads-ups already shown, kept across launches so a restart doesn't
    /// repeat one. Only the most recent few are kept.
    private var alertedResetKeys: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "usage.alerted") ?? []) {
        didSet { UserDefaults.standard.set(Array(alertedResetKeys.sorted().suffix(24)), forKey: "usage.alerted") }
    }

    private static let minRefreshInterval: TimeInterval = 5 * 60
    private static let autoRefreshInterval: TimeInterval = 10 * 60

    private init() {}

    /// Kick off the first fetch and a 10-minute auto-refresh cycle.
    func start() {
        refresh(force: true)
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: Self.autoRefreshInterval, repeats: true) { _ in
            Task { @MainActor in
                UsageLimitsStore.shared.refresh()
            }
        }
    }

    func refresh(force: Bool = false) {
        guard !isFetching else { return }
        if !force, let last = lastFetchAt, Date().timeIntervalSince(last) < Self.minRefreshInterval {
            return
        }
        lastFetchAt = Date()
        isFetching = true
        if windows.isEmpty { status = .loading }

        Task { [weak self] in
            // Runs off the main actor — first Keychain/file read may prompt once.
            // Claude and Codex are independent sources; fetch concurrently so a
            // slow or failing one never blocks the other.
            async let claudeFetch = Self.fetchWindows()
            async let codexFetch = Self.fetchCodexWindows()
            let claude = await claudeFetch
            let codex = await codexFetch
            guard let self else { return }
            self.isFetching = false

            // Ordering contract: all Claude windows first, then Codex. A source
            // that failed this time keeps what it last showed (marked by age);
            // one that's signed out loses it.
            let previous = self.windows
            let merged = { (result: FetchResult, source: AgentSource) -> [LimitWindow] in
                if let fresh = result.windows { return fresh }
                if result.signedOut || result.expired { return [] }
                return previous.filter { $0.source == source }
            }
            let combined = merged(claude, .claude) + merged(codex, .codex)
            if !combined.isEmpty {
                self.windows = combined
                self.lastUpdated = Date()
                self.status = .ready
                self.scheduleResetTimer()
                self.checkLowSessionLimit()
                // The pill's drop-down grows a runway footer once usage is known.
                NotificationManager.shared.limitsDidChange()
                return
            }

            // Signed out or expired everywhere: the old numbers are wrong now.
            if claude.signedOut || claude.expired || codex.signedOut {
                self.windows = combined
                NotificationManager.shared.limitsDidChange()
            }
            // Nothing came back. Keep whatever we last showed rather than
            // blanking the card because of one flaky request, but record why so
            // the menu can say something instead of silently hiding the card.
            self.status = claude.expired ? .expired : ((claude.signedOut && codex.signedOut) ? .signedOut : .unavailable)
        }
    }

    // MARK: - Resets

    private func scheduleResetTimer() {
        resetTimer?.invalidate()
        guard let next = windows.compactMap(\.resetsAt).filter({ $0 > Date() }).min() else { return }
        resetTimer = Timer.scheduledTimer(withTimeInterval: next.timeIntervalSinceNow + 1, repeats: false) { _ in
            Task { @MainActor in UsageLimitsStore.shared.windowsDidReset() }
        }
    }

    /// A reset time passed: that window starts over at 100% now, whatever the
    /// last fetch said. An exhausted one gets a "usage is back". Then fetch
    /// the real numbers (and the next reset time) a moment later.
    func windowsDidReset(now: Date = Date()) {
        var changed = false
        for i in windows.indices {
            guard let resetsAt = windows[i].resetsAt, resetsAt <= now else { continue }
            if windows[i].label == "Session", windows[i].percentLeft <= 5 {
                let agent = windows[i].source == .claude ? "" : "\(windows[i].source.displayName): "
                NotificationManager.shared.handleNotification(NotchNotification(
                    type: .general,
                    message: "\(agent)Your 5-hour window just reset. Back to it.",
                    title: NotchNotification.limitsBackTitle
                ))
            }
            windows[i] = LimitWindow(label: windows[i].label, percentLeft: 100, resetsAt: nil,
                                     source: windows[i].source, fetchedAt: now)
            changed = true
        }
        if changed { NotificationManager.shared.limitsDidChange() }
        scheduleResetTimer()
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { UsageLimitsStore.shared.refresh(force: true) }
    }

    // MARK: - Low-limit warning

    /// A heads-up when a 5-hour window passes 80% and again at 95% used, once
    /// per level per window (keyed on its reset time). If both are crossed
    /// between two fetches, only the higher one fires.
    private func checkLowSessionLimit() {
        for session in windows where session.label == "Session" {
            guard let level = UsageForecast.headsUpLevel(percentLeft: session.percentLeft) else { continue }
            let window = session.resetsAt.map { String(Int($0.timeIntervalSince1970)) } ?? "unknown"
            let key = "\(session.source.rawValue)-\(window)-\(level)"
            guard !alertedResetKeys.contains(key) else { continue }
            // Mark this level and every lower one as said.
            for lower in UsageForecast.headsUpLevels where lower <= level {
                alertedResetKeys.insert("\(session.source.rawValue)-\(window)-\(lower)")
            }

            let countdown = session.resetsAt.map { Self.resetCountdown($0) } ?? "soon"
            let agent = session.source == .claude ? "" : "\(session.source.displayName): "
            let empty = level == 100
            NotificationManager.shared.handleNotification(NotchNotification(
                type: .general,
                message: empty
                    ? "\(agent)The 5-hour window is used up. Resets in \(countdown)."
                    : "\(agent)\(level)% of the 5-hour window used. Resets in \(countdown).",
                title: empty ? NotchNotification.limitsOutTitle : NotchNotification.limitsTitle
            ))
        }
    }

    /// The 5-hour window for an agent: the one number worth glancing at mid-task.
    func sessionWindow(for source: AgentSource) -> LimitWindow? {
        windows.first { $0.source == source && $0.label == "Session" }
    }

    // MARK: - Formatting

    /// "4h 30m" / "45m" countdown until a window resets.
    static func resetCountdown(_ date: Date) -> String { duration(date.timeIntervalSinceNow) }

    /// "2d 3h" / "4h 30m" / "45m"; a zero is left off.
    static func duration(_ seconds: TimeInterval) -> String {
        let secs = max(0, Int(seconds))
        let days = secs / 86400
        let hours = (secs % 86400) / 3600
        let minutes = (secs % 3600) / 60
        if days > 0 { return hours == 0 ? "\(days)d" : "\(days)d \(hours)h" }
        if hours > 0 { return minutes == 0 ? "\(hours)h" : "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }

    // MARK: - Fetch (off main actor)

    /// Outcome of one fetch. `signedOut` is kept separate from a plain failure so
    /// the menu can say "sign in" rather than the useless "unavailable".
    struct FetchResult {
        var windows: [LimitWindow]?
        var signedOut: Bool = false
        var expired: Bool = false
    }

    nonisolated private static func fetchWindows() async -> FetchResult {
        // An agent that's switched off is left alone: its login isn't read either.
        guard AgentLink.claude.isOn, let token = loadAccessToken() else {
            return FetchResult(windows: nil, signedOut: true)
        }
        guard let url = URL(string: "https://api.anthropic.com/api/oauth/usage") else {
            return FetchResult(windows: nil)
        }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        // Without a claude-code User-Agent the endpoint 429s aggressively.
        request.setValue("claude-code/2.0.0 (external; NotchSoGood)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if (response as? HTTPURLResponse)?.statusCode == 401 {
                return FetchResult(windows: nil, expired: true)
            }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return FetchResult(windows: nil)
            }
            return FetchResult(windows: UsageLimitsParser.parseClaude(json).map {
                LimitWindow(label: $0.label, percentLeft: $0.percentLeft, resetsAt: $0.resetsAt, source: .claude)
            })
        } catch {
            return FetchResult(windows: nil)
        }
    }

    // MARK: - Token

    /// Claude Code stores OAuth creds as a generic password in the login
    /// Keychain (service "Claude Code-credentials"); older installs may use
    /// ~/.claude/.credentials.json. Both hold {"claudeAiOauth":{"accessToken":...}}.
    nonisolated private static func loadAccessToken() -> String? {
        // Read via /usr/bin/security (Apple-signed, stable identity): one
        // "Always Allow" then survives app updates. SecItemCopyMatching from
        // this ad-hoc-signed binary would re-prompt after every re-sign.
        var data: Data?

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        task.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        if (try? task.run()) != nil {
            // A Keychain prompt nobody answers must not hold every later
            // refresh hostage: give up after 20 s and try the file instead.
            let watchdog = DispatchWorkItem { if task.isRunning { task.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: watchdog)
            task.waitUntilExit()
            watchdog.cancel()
            if task.terminationStatus == 0 {
                let out = pipe.fileHandleForReading.readDataToEndOfFile()
                if let raw = String(data: out, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !raw.isEmpty {
                    data = raw.data(using: .utf8)
                }
            }
        }

        if data == nil {
            let fileURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".claude/.credentials.json")
            data = try? Data(contentsOf: fileURL)
        }

        guard let data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String,
              !token.isEmpty else { return nil }
        return token
    }

    // MARK: - Codex (off main actor)

    /// Mirrors `fetchWindows()` above but for OpenAI Codex CLI. Reads the
    /// OAuth token Codex CLI stores at ~/.codex/auth.json and polls the
    /// (undocumented) endpoint that backs the ChatGPT web usage dashboard.
    /// Any failure — missing file, missing token, network error, or an
    /// unexpected response shape — is silent and returns nil; it never crashes.
    nonisolated private static func fetchCodexWindows() async -> FetchResult {
        guard AgentLink.codex.isOn, let credentials = loadCodexCredentials() else {
            return FetchResult(windows: nil, signedOut: true)
        }
        guard let url = URL(string: "https://chatgpt.com/backend-api/wham/usage") else {
            return FetchResult(windows: nil)
        }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("NotchSoGood/1.0", forHTTPHeaderField: "User-Agent")
        if let accountId = credentials.accountId, !accountId.isEmpty {
            request.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-Id")
        }
        request.timeoutInterval = 15

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return FetchResult(windows: nil)
            }
            let parsed = UsageLimitsParser.parseCodex(json)
            return FetchResult(windows: parsed.map {
                LimitWindow(label: $0.label, percentLeft: $0.percentLeft, resetsAt: $0.resetsAt, source: .codex)
            })
        } catch {
            return FetchResult(windows: nil)
        }
    }

    /// Codex CLI stores OAuth creds as JSON at ~/.codex/auth.json:
    /// {"tokens":{"access_token":...,"account_id":...}, ...} (some builds use
    /// camelCase keys instead — both are accepted defensively).
    nonisolated private static func loadCodexCredentials() -> (accessToken: String, accountId: String?)? {
        let fileURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/auth.json")
        guard let data = try? Data(contentsOf: fileURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = json["tokens"] as? [String: Any],
              let accessToken = (tokens["access_token"] as? String) ?? (tokens["accessToken"] as? String),
              !accessToken.isEmpty else { return nil }
        let accountId = (tokens["account_id"] as? String) ?? (tokens["accountId"] as? String)
        return (accessToken, accountId)
    }

}
