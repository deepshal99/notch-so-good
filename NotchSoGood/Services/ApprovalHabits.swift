import Foundation

/// How often you've allowed the same thing in the same project, so the card
/// can offer "Always allow" when it would really save you something. Counted
/// on this Mac only, and only for rules Claude Code itself suggests.
@MainActor
enum ApprovalHabits {
    private static let key = "approvalHabits"
    /// From this many, the card mentions it.
    static let worthMentioning = 3

    static func note(_ response: CardResponse, on notification: NotchNotification) {
        guard let rule = notification.alwaysRule else { return }
        let id = identity(rule, notification)
        var counts = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]
        switch response {
        case .allow: counts[id, default: 0] += 1
        case .allowAlways, .allowSession, .deny: counts[id] = nil
        default: return
        }
        // A handful of rules per project: far under this, unless something's off.
        if counts.count > 300 { counts = counts.filter { $0.value > 1 } }
        UserDefaults.standard.set(counts, forKey: key)
    }

    static func timesAllowed(_ notification: NotchNotification) -> Int {
        guard let rule = notification.alwaysRule else { return 0 }
        return (UserDefaults.standard.dictionary(forKey: key) as? [String: Int])?[identity(rule, notification)] ?? 0
    }

    private static func identity(_ rule: CardInteraction.AlwaysRule, _ notification: NotchNotification) -> String {
        let session = NotificationManager.shared.activeSessions.first { $0.id == notification.sessionId }
        return "\(session?.repoName ?? session?.cwd ?? "-")|\(rule.label)"
    }
}
