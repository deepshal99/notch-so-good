import SwiftUI
import AppKit

/// Controller→view signal so the exit can mirror the entrance (see PillDataSource pattern).
final class NotificationPhase: ObservableObject {
    @Published var dismissing = false
    /// The pill the card folds back into on its way out (set before `dismissing`);
    /// nil when no pill comes back, and the card goes into the notch.
    var intoPill: NotchNotificationView.PillFrame?
    /// Allow was pressed once on a card that asks twice.
    @Published var confirming = false
    /// The note field is open in place of the buttons.
    @Published var noting = false

    private var confirmEnds: DispatchWorkItem?

    /// Ask again. A few seconds without the second press and it's back to the start.
    func confirm(_ caution: Caution) {
        confirming = true
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: "\(caution.explanation) Press Allow again to confirm.",
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
        confirmEnds?.cancel()
        let ends = DispatchWorkItem { [weak self] in self?.confirming = false }
        confirmEnds = ends
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: ends)
    }
}

/// The cards waiting behind the one on screen, oldest first: the deck that
/// peeks out under a waiting card, so you can see who else needs you.
final class WaitingDeck: ObservableObject {
    struct Entry: Identifiable, Equatable {
        let id: String          // its permission request id
        let agent: AgentSource
        let name: String
        /// What it asks: the tool ("Bash"), "Plan" or "Question".
        let kind: String
        let since: Date
    }

    @Published var entries: [Entry] = []
    /// Bring a waiting card forward (the one on screen goes back in line).
    var onPick: ((String) -> Void)?
}

/// A card that drops out of the notch. It is the open pill's exact shape and
/// top strip (character on the left, runway on the right), so a card reads as
/// the pill opening rather than something new arriving.
///
/// Cards that wait for an answer get an inner card: what's being asked, by
/// whom, the exact command (or the plan, or the question's options), and equal
/// buttons. Everything else is a calm summary.
struct NotchNotificationView: View {
    let notification: NotchNotification
    let hasNotch: Bool
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let onTap: () -> Void
    let onDismiss: () -> Void
    /// How the user answered a waiting card.
    let onRespond: ((CardResponse) -> Void)?
    /// A reply typed on a finished card; returns whether it reached the session.
    var onReply: ((String) -> Void)? = nil
    /// Typing on the card: hold it open while true.
    var onTyping: ((Bool) -> Void)? = nil
    /// Open the note field, or close it again.
    var onNote: ((Bool) -> Void)? = nil
    /// Which question of several is showing, for the number shortcuts.
    var onQuestionShown: ((Int) -> Void)? = nil
    /// The practice tour: its button, and leaving it.
    var onTourNext: (() -> Void)? = nil
    var onTourSkip: (() -> Void)? = nil
    @ObservedObject var phase: NotificationPhase
    @ObservedObject var deck: WaitingDeck

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var limits = UsageLimitsStore.shared
    @State private var expanded = false
    @State private var contentAppeared = false
    @State private var hovered = false
    /// Questions: which one is showing, and what's picked so far.
    @State private var questionIndex = 0
    @State private var picked: [Int: Set<Int>] = [:]
    /// Typed "Other" answers, per question.
    @State private var typed: [Int: String] = [:]
    @State private var reply = ""
    @State private var note = ""
    /// What the quiet button under the pointer would do.
    @State private var quietHint: String?
    /// When the question last moved on, so a double click never answers two.
    @State private var advancedAt = Date.distantPast
    /// The pill this card opens out of (or folds back into): the island starts
    /// and ends as its exact shape, and the character rides between the two spots.
    @State private var pill: PillFrame?
    /// The deck's height as drawn. The panel resizes at once when a card joins
    /// the line; the island springs to meet it instead of jumping.
    @State private var shownDeck: CGFloat

    private let session: NotificationManager.SessionInfo?
    private let branch: String?
    /// How often this same thing was allowed before, in this project.
    private let timesAllowed: Int

    /// The session pill as the card meets it: its size, its corners, and where
    /// its character sits from its own left edge. Pill and card share a centre.
    struct PillFrame: Equatable {
        var size: CGSize
        var topRadius: CGFloat
        var bottomRadius: CGFloat
        var characterX: CGFloat
    }

    init(
        notification: NotchNotification,
        hasNotch: Bool,
        notchWidth: CGFloat,
        notchHeight: CGFloat,
        onTap: @escaping () -> Void,
        onDismiss: @escaping () -> Void,
        onRespond: ((CardResponse) -> Void)? = nil,
        onReply: ((String) -> Void)? = nil,
        onTyping: ((Bool) -> Void)? = nil,
        onNote: ((Bool) -> Void)? = nil,
        onQuestionShown: ((Int) -> Void)? = nil,
        onTourNext: (() -> Void)? = nil,
        onTourSkip: (() -> Void)? = nil,
        phase: NotificationPhase = NotificationPhase(),
        deck: WaitingDeck = WaitingDeck(),
        session: NotificationManager.SessionInfo? = nil,
        fromPill: PillFrame? = nil,
        appearImmediately: Bool = false
    ) {
        self.notification = notification
        self.hasNotch = hasNotch
        self.notchWidth = notchWidth
        self.notchHeight = notchHeight
        self.onTap = onTap
        self.onDismiss = onDismiss
        self.onRespond = onRespond
        self.onReply = onReply
        self.onTyping = onTyping
        self.onNote = onNote
        self.onQuestionShown = onQuestionShown
        self.onTourNext = onTourNext
        self.onTourSkip = onTourSkip
        self.phase = phase
        self.deck = deck
        self.session = session
        self.branch = GitBranch.current(in: session?.cwd)
        self.timesAllowed = MainActor.assumeIsolated { ApprovalHabits.timesAllowed(notification) }
        _pill = State(initialValue: fromPill)
        _shownDeck = State(initialValue: notification.isInteractivePermission ? Metrics.deckHeight(waiting: deck.entries.count) : 0)
        if appearImmediately {
            _expanded = State(initialValue: true)
            _contentAppeared = State(initialValue: true)
        }
    }

    // MARK: - Layout (shared with the window controller)

    /// The window controller sizes the panel before SwiftUI lays anything out,
    /// so both read the card's geometry from here.
    enum Metrics {
        /// The notch shape's concave top fillets put its side walls this far
        /// inside the panel. All content is laid out from the wall, not the panel.
        /// Same as the open pill's, so a card and the hovered pill are one shape.
        static let wall: CGFloat = 9

        /// Exactly the open pill's width on notched displays, so the character
        /// and runway sit where they do when you hover the pill.
        static func panelWidth(notchWidth: CGFloat, hasNotch: Bool) -> CGFloat {
            hasNotch ? notchWidth + 2*PillLayout.wingExpanded : 420
        }

        static func islandWidth(_ panelWidth: CGFloat) -> CGFloat { panelWidth - 2*wall }

        /// The strip level with the notch. Displays without one get a strip of
        /// the same proportions so the card looks identical.
        static func headerHeight(notchHeight: CGFloat, hasNotch: Bool) -> CGFloat {
            hasNotch ? notchHeight : 34
        }

        static let headerGap: CGFloat = 4

        /// Where the character sits in the header strip, from the island wall.
        static let characterSlot = CGRect(x: Island.contentInset - 17, y: 0, width: PillLayout.wingCollapsed, height: 37)
        /// How far the character may hang below the strip.
        static let characterOverhang = PillLayout.characterOverhang
        static let titleRow: CGFloat = 20
        static let metaRow: CGFloat = 20
        static let rowGap: CGFloat = 8
        static let wellPadding: CGFloat = 10
        static let buttonHeight: CGFloat = 32
        /// The full command always shows: up to this many lines, then it scrolls.
        static let maxCommandLines = 6
        static let maxPlanLines = 7
        static let maxMessageLines = 3
        static let maxQuestionLines = 3
        static let captionRow: CGFloat = 16
        static let optionGap: CGFloat = 6
        static func optionHeight(_ option: AgentQuestion.Option) -> CGFloat { option.description.isEmpty ? 34 : 44 }
        static let otherHeight: CGFloat = 34

        /// The next waiting card's edge, showing below this one: who it is.
        static let deckStrip: CGFloat = 32
        /// How far it tucks up under this card (its corners stay hidden).
        static let deckTuck: CGFloat = Island.cardRadius
        /// A second edge behind it when more than one is waiting.
        static let deckEdge: CGFloat = 6
        /// Each card behind is this much narrower on each side.
        static let deckStep: CGFloat = 10

        /// What the deck adds under a waiting card.
        static func deckHeight(waiting: Int) -> CGFloat {
            waiting == 0 ? 0 : deckStrip + (waiting > 1 ? deckEdge : 0)
        }

        static var monoLine: CGFloat { lineHeight(NSFont.monospacedSystemFont(ofSize: Island.monoSize, weight: .regular)) }
        static var bodyLine: CGFloat { lineHeight(NSFont.systemFont(ofSize: Island.bodySize)) + 2 }

        /// Height of everything below the header strip, with `waiting` more
        /// cards in the deck under a waiting one.
        static func contentHeight(for notification: NotchNotification, panelWidth: CGFloat, waiting: Int = 0) -> CGFloat {
            let tour = notification.tour != nil
            if let interaction = notification.interaction {
                // A practice card has no session to name.
                let top = Island.cardPadding + titleRow + (tour ? 0 : rowGap + metaRow)
                var card: CGFloat
                switch interaction {
                case .permission:
                    let well = 2*wellPadding + CGFloat(commandLines(notification, panelWidth: panelWidth).shown)*monoLine
                    card = top + (hasDescription(notification) ? rowGap + bodyLine : 0) + 10 + well + 12 + buttonHeight
                    if hasQuietLine(notification) { card += quietGap + captionRow }
                case .plan:
                    let lines = planLines(notification, panelWidth: panelWidth).shown
                    card = top + rowGap + bodyLine + (lines > 0 ? 10 + 2*wellPadding + CGFloat(lines)*bodyLine : 0) + 12 + buttonHeight
                        + quietGap + captionRow
                case .question(let questions):
                    // Sized for the tallest question, so stepping through never resizes the card.
                    let tallest = questions.map { q -> CGFloat in
                        let lines = CGFloat(questionLines(q.question, panelWidth: panelWidth))
                        let options = q.options.map(optionHeight).reduce(0, +) + CGFloat(q.options.count)*optionGap + (tour ? -optionGap : otherHeight)
                        return rowGap + lines*bodyLine + 10 + options
                            + (hasSend(questions, q) ? 12 + buttonHeight : (tour ? 0 : 10 + captionRow))
                    }.max() ?? 0
                    card = top + tallest
                }
                return headerGap + card + Island.cardPadding + deckHeight(waiting: waiting) + Island.inset
            }
            let lines = messageLines(notification, panelWidth: panelWidth)
            return headerGap + 4 + titleRow + (tour ? 0 : 6 + metaRow) + 8 + CGFloat(lines)*bodyLine + 16
                + (notification.canReply ? 10 + otherHeight : 0)
                + (notification.tour?.primary != nil ? 12 + buttonHeight : 0)
        }

        static let quietGap: CGFloat = 9

        /// The small line under an approval's buttons: what else you can do, or
        /// why it asks twice.
        static func hasQuietLine(_ notification: NotchNotification) -> Bool { notification.takesNote }

        /// Several questions, or several answers to one: nothing goes until Send.
        static func hasSend(_ questions: [AgentQuestion], _ question: AgentQuestion) -> Bool {
            questions.count > 1 || question.multiSelect
        }

        static func wellWidth(_ panelWidth: CGFloat) -> CGFloat {
            islandWidth(panelWidth) - 2*(Island.inset + Island.cardPadding) - 2*wellPadding
        }

        /// Lines shown, and whether there's more (then the well scrolls).
        static func commandLines(_ notification: NotchNotification, panelWidth: CGFloat) -> (shown: Int, overflows: Bool) {
            let text = CardText.opening(notification.fullText, lines: maxCommandLines + 1)
            let lines = lineCount(text, font: NSFont.monospacedSystemFont(ofSize: Island.monoSize, weight: .regular),
                                  width: wellWidth(panelWidth), max: maxCommandLines + 1)
            return (min(lines, maxCommandLines), lines > maxCommandLines)
        }

        static func planLines(_ notification: NotchNotification, panelWidth: CGFloat) -> (shown: Int, overflows: Bool) {
            guard notification.detail != nil else { return (0, false) }
            let plan = CardText.opening(PlainText.plan(notification.fullText), lines: maxPlanLines + 1)
            let lines = lineCount(plan, font: NSFont.systemFont(ofSize: Island.bodySize), width: wellWidth(panelWidth), max: maxPlanLines + 1)
            return (min(lines, maxPlanLines), lines > maxPlanLines)
        }

        static func questionLines(_ question: String, panelWidth: CGFloat) -> Int {
            lineCount(question, font: NSFont.systemFont(ofSize: Island.bodySize),
                      width: islandWidth(panelWidth) - 2*(Island.inset + Island.cardPadding), max: maxQuestionLines)
        }

        /// Claude's own one-line description of the call ("Remove node_modules"), when it adds
        /// something: without one the message is only the request again, on one line.
        static func hasDescription(_ notification: NotchNotification) -> Bool {
            guard let detail = notification.detail else { return false }
            func words(_ text: String) -> String {
                text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
            }
            var message = words(notification.message)
            if message.hasSuffix("…") { message = String(message.dropLast()).trimmingCharacters(in: .whitespaces) }
            return !message.isEmpty && !words(String(detail.prefix(2000))).contains(message)
        }

        static func messageLines(_ notification: NotchNotification, panelWidth: CGFloat) -> Int {
            lineCount(notification.message, font: NSFont.systemFont(ofSize: Island.bodySize),
                      width: islandWidth(panelWidth) - 2*Island.contentInset, max: maxMessageLines)
        }

        private static func lineHeight(_ font: NSFont) -> CGFloat {
            ceil(NSLayoutManager().defaultLineHeight(for: font))
        }

        /// Lines the text wraps to at this width, measured with the same font
        /// SwiftUI will draw it in (a couple of points narrower, to be safe).
        static func lineCount(_ text: String, font: NSFont, width: CGFloat, max maxLines: Int) -> Int {
            let storage = NSTextStorage(string: text, attributes: [.font: font])
            let container = NSTextContainer(size: CGSize(width: Swift.max(40, width - 2), height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            let manager = NSLayoutManager()
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            manager.ensureLayout(for: container)
            var lines = 0
            var index = 0
            while index < manager.numberOfGlyphs, lines < maxLines {
                var range = NSRange()
                manager.lineFragmentRect(forGlyphAt: index, effectiveRange: &range)
                index = NSMaxRange(range)
                lines += 1
            }
            return Swift.min(maxLines, Swift.max(1, lines))
        }
    }

    // MARK: - Derived content

    private var isPermission: Bool { notification.isInteractivePermission }
    private var isTour: Bool { notification.tour != nil }
    private var characterState: CharacterState { CharacterState(notification: notification) }
    private var headerHeight: CGFloat { Metrics.headerHeight(notchHeight: notchHeight, hasNotch: hasNotch) }

    private var title: String {
        switch notification.type {
        case .complete: return notification.title ?? "Finished"
        case .question: return notification.title ?? "Needs your input"
        case .permission: return notification.title ?? "Needs your go-ahead"
        case .error: return notification.title ?? "Stopped"
        case .general: return notification.displayTitle
        }
    }

    private var projectName: String? { session?.projectName }

    /// What a connected app's tool does ("create issue"); the title names the app.
    private var toolChip: String? { notification.toolName.flatMap(RequestTitle.toolWords) }

    /// The session's own place: its workspace or folder, without the parent.
    private var place: String? { projectName.map { $0.components(separatedBy: " / ").last ?? $0 } }

    private var runway: UsageLimitsStore.LimitWindow? {
        let source = session?.agentSource ?? .claude
        return limits.windows.first { $0.source == source && $0.label == "Session" }
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { geo in
            let panelWidth = geo.size.width
            let width = Metrics.islandWidth(panelWidth)
            let height = geo.size.height
            let deckLag = isPermission ? Metrics.deckHeight(waiting: deck.entries.count) - shownDeck : 0
            let size = islandSize(panelWidth: panelWidth, height: height - deckLag)

            ZStack(alignment: .top) {
                // Only the black shape grows out of the notch; text and the
                // character never scale, which would distort them.
                islandShape
                    .fill(Color.black)
                    .overlay(
                        // A faint lit edge at the bottom so the island separates from dark wallpapers.
                        islandShape
                            .stroke(
                                LinearGradient(colors: [.clear, .clear, Color.white.opacity(0.07)],
                                               startPoint: .top, endPoint: .bottom),
                                lineWidth: 1
                            )
                    )
                    .frame(width: size.width, height: size.height)

                VStack(spacing: 0) {
                    header(width: width)
                    Group {
                        if isPermission {
                            VStack(spacing: -Metrics.deckTuck) {
                                waitingCard(panelWidth: panelWidth).zIndex(1)
                                if !deck.entries.isEmpty {
                                    deckView.transition(.opacity.combined(with: .offset(y: -6)))
                                }
                            }
                            .animation(Island.spring, value: deck.entries.map(\.id))
                            .padding(.horizontal, Island.inset)
                                .padding(.top, Metrics.headerGap)
                        } else {
                            summary(panelWidth: panelWidth)
                                .padding(.horizontal, Island.contentInset)
                                .padding(.top, Metrics.headerGap + 4)
                        }
                    }
                    .opacity(contentAppeared ? 1 : 0)
                    .offset(y: contentAppeared || reduceMotion ? 0 : -6)
                    Spacer(minLength: 0)
                }
                .frame(width: width, height: height)
            }
            .frame(width: panelWidth, height: height, alignment: .top)
            // Content never shows outside the island while it's still growing.
            .mask(alignment: .top) { islandShape.frame(width: size.width, height: size.height) }
            // Over the card, so the character can hang across its top edge.
            .overlay(alignment: .topLeading) {
                character(panelWidth: panelWidth)
                    .frame(width: panelWidth, height: height, alignment: .topLeading)
                    // Out of the notch it's inside the island like the rest;
                    // from the pill it's already out, and stays whole.
                    .mask(alignment: .top) {
                        if pill == nil { islandShape.frame(width: size.width, height: size.height) } else { Rectangle() }
                    }
                    .allowsHitTesting(false)
            }
            .contentShape(islandShape)
            .onTapGesture { if !isPermission { onTap() } }
            .onHover { hovered = $0 }
            .accessibilityElement(children: isPermission || notification.canReply ? .contain : .combine)
            .accessibilityLabel("\(title). \(notification.message)")
            .accessibilityHint(accessibilityHint)
            .accessibilityAction(named: "Dismiss") { if !isPermission { onDismiss() } }
        }
        .onAppear(perform: animateIn)
        .onAppear { if isPermission { ShortcutHints.shared.begin() } }
        .onDisappear { if isPermission { ShortcutHints.shared.end() } }
        .onChange(of: deck.entries.count) { _, count in
            guard isPermission else { return }
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : Island.spring) { shownDeck = Metrics.deckHeight(waiting: count) }
        }
        .onChange(of: phase.dismissing) { _, dismissing in
            guard dismissing else { return }
            pill = phase.intoPill
            withAnimation(Island.retract) { expanded = false }
            withAnimation(.easeOut(duration: 0.12)) { contentAppeared = false }
        }
    }

    /// The island's size right now: the whole card once open; before that (and
    /// on the way out) the shape it grows from, the pill when there is one,
    /// else a sliver under the notch. Frame and corners morph, as the pill's
    /// own do on hover, so the corners never squash the way a scale would.
    private func islandSize(panelWidth: CGFloat, height: CGFloat) -> CGSize {
        let width = Metrics.islandWidth(panelWidth)
        if expanded { return CGSize(width: hasNotch ? panelWidth : width, height: height) }
        if let pill { return CGSize(width: pill.size.width, height: min(pill.size.height, height)) }
        return hasNotch ? CGSize(width: notchWidth + 8, height: notchHeight + 2)
                        : CGSize(width: 0.6 * width, height: 0.2 * height)
    }

    private var islandShape: AnyShape {
        let top = expanded ? Metrics.wall : pill?.topRadius ?? Metrics.wall
        let bottom = expanded ? Island.radius : pill?.bottomRadius ?? Island.radius
        return hasNotch
            ? AnyShape(NotchShape(topRadius: top, bottomRadius: bottom))
            : AnyShape(RoundedRectangle(cornerRadius: bottom, style: .continuous))
    }

    /// The character in the header strip, with room below so a pose that
    /// reaches down (and its glow) isn't cut off at the strip's edge. Opening
    /// from the pill it never leaves: it rides from the pill's spot to its own,
    /// and back on the way out.
    private func character(panelWidth: CGFloat) -> some View {
        let home = Metrics.wall + Metrics.characterSlot.minX
        let travel = pill.map { (panelWidth - $0.size.width) / 2 + $0.characterX - home } ?? 0
        return CharacterView(state: characterState, framing: .notch(height: headerHeight), celebrate: notification.tour?.celebrate.flatMap(PeekTrick.init(rawValue:)))
            .frame(width: Metrics.characterSlot.width, height: headerHeight + Metrics.characterOverhang)
            .allowsHitTesting(false)
            .offset(x: expanded || reduceMotion ? 0 : travel)
            .padding(.leading, home)
            .opacity(pill != nil || contentAppeared ? 1 : 0)
    }

    // MARK: - Header strip (level with the notch)

    private func header(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            if let runway {
                RunwayIndicator(percentLeft: runway.percentLeft)
                    .padding(.trailing, Island.contentInset)
            }
        }
        .frame(width: width, height: headerHeight)
        .opacity(contentAppeared ? 1 : 0)
    }

    // MARK: - Waiting cards

    private var accessibilityHint: String {
        switch notification.interaction {
        case .permission: return "Control Option A to allow, Control Option D to deny"
        case .plan: return "Control Option A to approve the plan"
        case .question: return "Choose an answer"
        case nil: return "Opens the session in its terminal"
        }
    }

    private func waitingCard(panelWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            titleRow
            if !isTour { metaRow(width: Metrics.wellWidth(panelWidth) + 2*Metrics.wellPadding).padding(.top, Metrics.rowGap) }
            switch notification.interaction {
            case .plan:
                planBody(panelWidth: panelWidth)
            case .question(let questions):
                questionBody(questions, panelWidth: panelWidth)
            default:
                permissionBody(panelWidth: panelWidth)
            }
        }
        .padding(Island.cardPadding)
        .background(deckCard)
    }

    /// The inner card's surface. Laid on black, as the island is, so a card
    /// tucked behind it in the deck doesn't show through.
    private var deckCard: some View {
        RoundedRectangle(cornerRadius: Island.cardRadius, style: .continuous)
            .fill(Color.black)
            // Lifted off the cards under it: the shadow falls across their tops.
            .shadow(color: .black.opacity(deck.entries.isEmpty ? 0 : 0.9), radius: 6, y: 4)
            .overlay(RoundedRectangle(cornerRadius: Island.cardRadius, style: .continuous).fill(Island.card))
            .overlay(
                RoundedRectangle(cornerRadius: Island.cardRadius, style: .continuous)
                    .strokeBorder(Island.hairline, lineWidth: 1)
            )
    }

    // MARK: - The deck (who else is waiting)

    /// The next waiting card's edge, tucked under this one: who it is, what it
    /// asks and how long it's waited. More behind it show as a second edge and
    /// their agents' marks.
    private var deckView: some View {
        let entries = deck.entries
        return ZStack(alignment: .top) {
            if entries.count > 1 {
                deckLayer(depth: 2)
                    .frame(height: Metrics.deckTuck + Metrics.deckStrip + Metrics.deckEdge)
                    .padding(.horizontal, 2*Metrics.deckStep)
            }
            if let next = entries.first {
                HStack(spacing: 8) {
                    DeckChip(entry: next) { deck.onPick?(next.id) }
                    Spacer(minLength: 4)
                    HStack(spacing: 0) {
                        ForEach(entries.dropFirst().prefix(4)) { entry in
                            DeckDot(entry: entry) { deck.onPick?(entry.id) }
                        }
                        if entries.count > 5 {
                            Text("+\(entries.count - 5)").font(Island.numeric).foregroundColor(Island.tertiary)
                                .padding(.leading, 2)
                        }
                    }
                    Text("⌃⌥N")
                        .font(Island.caption)
                        .foregroundColor(Island.tertiary)
                        .help("Next waiting card (⌃⌥N)")
                        .accessibilityHidden(true)
                }
                .padding(.leading, Island.cardPadding - Metrics.deckStep)
                .padding(.trailing, Island.cardPadding - 2)
                .frame(height: Metrics.deckStrip)
                .padding(.top, Metrics.deckTuck)
                .background(deckLayer(depth: 1))
                .padding(.horizontal, Metrics.deckStep)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(entries.count == 1 ? "1 more waiting" : "\(entries.count) more waiting")
    }

    /// A card further back: narrower with each step, edged like the front
    /// card, opaque so the one behind it doesn't show through. The first sits a
    /// shade lighter than the island so the front card's shadow reads on it.
    private func deckLayer(depth: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: Island.cardRadius, style: .continuous)
        return shape.fill(Color.black)
            .overlay(shape.fill(Color.white.opacity(depth == 1 ? 0.12 : 0.065)))
            .overlay(shape.strokeBorder(Color.white.opacity(depth == 1 ? 0.12 : 0.08), lineWidth: 1))
    }

    /// Who's asking and for what, as a sentence ("✻ Claude wants to run"), and
    /// how long it's been waiting.
    private var titleRow: some View {
        HStack(spacing: 8) {
            if let session {
                AgentMark(agent: session.agentSource, size: 12, color: Island.primary.opacity(0.78))
                    .padding(.horizontal, -1)
            }
            ViewThatFits(in: .horizontal) {
                Text(title).lineLimit(1).fixedSize()
                Text(notification.shortTitle ?? title).lineLimit(1).truncationMode(.middle)
            }
            .font(Island.title)
            .foregroundColor(Island.primary)
            .help(title)
            if let caution = notification.caution {
                Text(caution.label)
                    .font(Island.caption.weight(.semibold))
                    .foregroundColor(Color(hex: "FF8A80"))
                    .fixedSize()
                    .padding(.horizontal, 7)
                    .frame(height: 18)
                    .background(Capsule().fill(CharacterState.error.color.opacity(0.16)))
                    .help(caution.explanation)
            }
            if case .question(let questions) = notification.interaction, questions.count > 1 {
                Text("\(questionIndex + 1) of \(questions.count)")
                    .font(Island.numeric)
                    .foregroundColor(Island.tertiary)
                    .contentTransition(.numericText(value: Double(questionIndex)))
            }
            Spacer(minLength: 8)
            if let tour = notification.tour {
                TourProgress(step: tour, onSkip: onTourSkip)
            } else {
                // Only once it's worth knowing: a clock starting at zero just hurries you.
                TimelineView(.periodic(from: notification.timestamp, by: 60)) { ctx in
                    let waited = Int(ctx.date.timeIntervalSince(notification.timestamp))
                    if waited >= 60 {
                        Text(ElapsedFormatter.calm(waited))
                            .font(Island.numeric)
                            .foregroundColor(Island.tertiary)
                            .fixedSize()
                            .help("Waiting this long")
                            .accessibilityLabel("Waiting \(ElapsedFormatter.calm(waited))")
                    }
                }
            }
        }
        .frame(height: Metrics.titleRow)
    }

    /// Where it's asking from: always the project, then what it's working on,
    /// then the branch when all three fit.
    private func metaRow(width: CGFloat) -> some View {
        ViewThatFits(in: .horizontal) {
            metaLine(task: true, branch: true, whole: true)
            metaLine(task: true, branch: false, whole: true)
            metaLine(task: true, branch: false, whole: false)
        }
        .frame(maxWidth: width, alignment: .leading)
        .frame(height: Metrics.metaRow)
    }

    private func metaLine(task: Bool, branch showBranch: Bool, whole: Bool) -> some View {
        HStack(spacing: 8) {
            if let toolChip { Chip(text: toolChip) }
            if let place {
                Text(place)
                    .font(Island.meta)
                    .foregroundColor(Island.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                    .fixedSize(horizontal: whole, vertical: false)
            }
            if task, let taskTitle = session?.taskTitle {
                Text(taskTitle)
                    .font(Island.meta)
                    .foregroundColor(Island.tertiary)
                    .lineLimit(1)
                    .fixedSize(horizontal: whole, vertical: false)
            }
            if showBranch, let branch { BranchLabel(branch: branch).fixedSize() }
        }
    }

    private func well<Content: View>(lines: Int, lineHeight: CGFloat, scrolls: Bool, danger: Bool = false,
                                     @ViewBuilder content: () -> Content) -> some View {
        Group {
            if scrolls {
                ScrollView(.vertical) { content().frame(maxWidth: .infinity, alignment: .topLeading) }
                    .scrollIndicators(.visible)
            } else {
                content().frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .frame(height: CGFloat(lines)*lineHeight, alignment: .topLeading)
        .padding(Metrics.wellPadding)
        .background(
            RoundedRectangle(cornerRadius: Island.wellRadius, style: .continuous)
                .fill(Island.well)
                .overlay(
                    RoundedRectangle(cornerRadius: Island.wellRadius, style: .continuous)
                        .strokeBorder(danger ? CharacterState.error.color.opacity(0.35) : Island.hairline, lineWidth: 1)
                )
        )
    }

    // A tool call: Claude's description, the exact command, then no or yes.
    @ViewBuilder
    private func permissionBody(panelWidth: CGFloat) -> some View {
        let lines = Metrics.commandLines(notification, panelWidth: panelWidth)
        if Metrics.hasDescription(notification) {
            Text(notification.message)
                .font(Island.body)
                .foregroundColor(Island.secondary)
                .lineLimit(1)
                .frame(height: Metrics.bodyLine, alignment: .leading)
                .padding(.top, Metrics.rowGap)
        }
        well(lines: lines.shown, lineHeight: Metrics.monoLine, scrolls: lines.overflows, danger: notification.caution != nil) {
            Text(CommandText.styled(notification.fullText, tool: notification.toolName))
                .font(Island.mono)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.top, 10)

        answerRow(placeholder: "Say what to do instead…", send: { onRespond?(.deny(note: $0)) }) {
            IslandButton(label: "Deny", shortcut: "⌃⌥D", style: .secondary, hint: "Blocks this tool call") { onRespond?(.deny(note: nil)) }
            if let caution = notification.caution {
                // It asks twice, and the first ask doesn't look like the easy choice.
                IslandButton(label: phase.confirming ? "Allow anyway?" : "Allow…", shortcut: "⌃⌥A", showsShortcut: !phase.confirming,
                             style: phase.confirming ? .danger : .secondary, hint: caution.explanation) {
                    if phase.confirming { onRespond?(.allow) } else { phase.confirm(caution) }
                }
            } else {
                IslandButton(label: "Allow", shortcut: "⌃⌥A", showsShortcut: !isTour, style: .primary, hint: "Allows this tool call once") { onRespond?(.allow) }
            }
        }
        if Metrics.hasQuietLine(notification) {
            quietLine.frame(height: Metrics.captionRow).padding(.top, Metrics.quietGap)
        }
    }

    /// What else you can do: let it be for this session, save the rule for good
    /// (pointing at it says exactly what's saved), or say no with a reason.
    private var quietLine: some View {
        HStack(spacing: 14) {
            if phase.noting {
                quietText("Return denies it and sends your note.")
                Spacer(minLength: 0)
            } else {
                if let caution = notification.caution {
                    quietText(caution.note).help(caution.explanation)
                } else {
                    if notification.offersSession, let what = notification.facts.sessionLabel {
                        QuietButton(label: "This session", key: "S", help: "Allows \(what) until this session ends (⌃⌥S)",
                                    onHover: { hint("allows \(what)", $0) }) { onRespond?(.allowSession) }
                    }
                    if let always = notification.alwaysRule {
                        QuietButton(label: always.button, help: always.summary, onHover: { hint(always.short, $0) }) { onRespond?(.allowAlways) }
                    }
                }
                if let quietHint {
                    quietText(quietHint)
                } else if notification.alwaysRule != nil, timesAllowed >= ApprovalHabits.worthMentioning, notification.caution == nil {
                    quietText("\(timesAllowed) times so far")
                }
                Spacer(minLength: 0)
                if quietHint == nil {
                    QuietButton(label: "Add a note", key: "R", help: "Deny it and say what to do instead (⌃⌥R)") { onNote?(true) }
                        .transition(.opacity)
                }
            }
        }
        .animation(Island.press, value: quietHint)
    }

    private func hint(_ text: String, _ shows: Bool) {
        if shows { quietHint = text } else if quietHint == text { quietHint = nil }
    }

    private func quietText(_ text: String, bright: Bool = false) -> some View {
        Text(text)
            .font(Island.caption)
            .foregroundColor(bright ? Island.secondary : Island.tertiary)
            .lineLimit(1)
    }

    /// The buttons, or in their place the field for a note.
    private func answerRow<Buttons: View>(placeholder: String, send: @escaping (String) -> Void,
                                          @ViewBuilder buttons: () -> Buttons) -> some View {
        ZStack {
            if phase.noting {
                HStack(spacing: 8) {
                    IslandIconButton(icon: "chevron.left", help: "Back (Esc)", label: "Back") { onNote?(false) }
                    OtherAnswerField(text: $note, placeholder: placeholder, height: Metrics.buttonHeight, focusesAtOnce: true,
                                     onFocus: { onTyping?($0) }) {
                        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty { send(text) }
                    }
                }
                .transition(.opacity)
            } else {
                HStack(spacing: 8, content: buttons).transition(.opacity)
            }
        }
        .frame(height: Metrics.buttonHeight)
        .animation(Island.press, value: phase.noting)
        .animation(Island.press, value: phase.confirming)
        .padding(.top, 12)
    }

    // A plan: its title, the start of it, and how to go ahead.
    @ViewBuilder
    private func planBody(panelWidth: CGFloat) -> some View {
        Text(notification.message)
            .font(Island.body.weight(.medium))
            .foregroundColor(Island.primary)
            .lineLimit(1)
            .frame(height: Metrics.bodyLine, alignment: .leading)
            .padding(.top, Metrics.rowGap)
        let lines = Metrics.planLines(notification, panelWidth: panelWidth)
        if lines.shown > 0 {
            well(lines: lines.shown, lineHeight: Metrics.bodyLine, scrolls: lines.overflows) {
                Text(PlainText.plan(notification.fullText))
                    .font(Island.body)
                    .foregroundColor(Color.white.opacity(0.74))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(.top, 10)
        }
        answerRow(placeholder: "What should change?", send: { onRespond?(.revisePlan($0)) }) {
            IslandButton(label: "Auto-accept", shortcut: nil, style: .secondary, hint: "Approve, and accept its edits without asking") { onRespond?(.approvePlan(acceptEdits: true)) }
            IslandButton(label: "Approve", shortcut: "⌃⌥A", showsShortcut: true, style: .primary, hint: "Approve the plan") { onRespond?(.approvePlan(acceptEdits: false)) }
        }
        HStack(spacing: 14) {
            if phase.noting {
                quietText("Return sends it back to planning.")
                Spacer(minLength: 0)
            } else {
                QuietButton(label: "Ask for changes", key: "R", help: "Say what to change, and it keeps planning (⌃⌥R)") { onNote?(true) }
                Spacer(minLength: 0)
                QuietButton(label: "Answer in terminal", key: "D", help: "Decide in the terminal instead (⌃⌥D)") { onRespond?(.handOff) }
            }
        }
        .frame(height: Metrics.captionRow)
        .padding(.top, Metrics.quietGap)
    }

    // Questions: the options as buttons, one question at a time.
    @ViewBuilder
    private func questionBody(_ questions: [AgentQuestion], panelWidth: CGFloat) -> some View {
        let index = min(questionIndex, questions.count - 1)
        let question = questions[index]
        let selected = picked[index] ?? []
        Text(question.question)
            .font(Island.body)
            .foregroundColor(Color.white.opacity(0.86))
            .lineSpacing(2)
            .lineLimit(Metrics.maxQuestionLines)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, Metrics.rowGap)
        VStack(spacing: Metrics.optionGap) {
            ForEach(Array(question.options.enumerated()), id: \.offset) { offset, option in
                OptionRow(option: option, multiSelect: question.multiSelect, selected: selected.contains(offset),
                          number: isTour ? nil : offset + 1) {
                    choose(offset, in: questions)
                }
            }
            if !isTour {
                OtherAnswerField(text: Binding(get: { typed[index] ?? "" }, set: {
                    typed[index] = $0
                    // One answer: writing your own takes the tick off the option.
                    if !question.multiSelect, !$0.isEmpty { picked[index] = nil }
                }), onFocus: { onTyping?($0) }) {
                    // Return: a single choice goes straight in; a multi-select keeps
                    // it alongside the ticked ones until Send.
                    guard !(typed[index] ?? "").trimmingCharacters(in: .whitespaces).isEmpty else { return }
                    if !question.multiSelect { picked[index] = [] }
                    if !question.multiSelect || questions.count == 1 { advance(in: questions) }
                }
            }
        }
        .padding(.top, 10)
        .onReceive(NotificationCenter.default.publisher(for: .notchPickOption)) { note in
            guard let offset = note.object as? Int, question.options.indices.contains(offset) else { return }
            choose(offset, in: questions)
        }
        .onChange(of: questionIndex, initial: true) { _, now in onQuestionShown?(now) }
        if Metrics.hasSend(questions, question), !isTour {
            let last = index + 1 == questions.count
            let ready = last ? questions.indices.allSatisfy(isAnswered) : isAnswered(index)
            HStack(spacing: 8) {
                if index == 0 {
                    IslandButton(label: "In \(answerElsewhere)", shortcut: nil, style: .secondary, hint: "Answer in \(answerElsewhere)") { onRespond?(.handOff) }
                } else {
                    IslandButton(label: "Back", shortcut: nil, style: .secondary, hint: "The question before this one") {
                        withAnimation(Island.press) { questionIndex = index - 1 }
                    }
                }
                IslandButton(label: last ? "Send" : "Next", shortcut: nil, style: .primary,
                             hint: last ? "Sends your answers" : "The next question") { advance(in: questions) }
                    .disabled(!ready)
                    .opacity(ready ? 1 : 0.5)
            }
            .padding(.top, 12)
        } else if !isTour {
            HStack {
                Spacer()
                QuietButton(label: "Answer in \(answerElsewhere)", help: "Ask it in \(answerElsewhere) instead") { onRespond?(.handOff) }
            }
            .frame(height: Metrics.captionRow)
            .padding(.top, 10)
        }
    }

    /// Where the question would otherwise be asked: the app that owns it
    /// (Conductor, for its own question tool) or the terminal.
    private var answerElsewhere: String {
        let tool = notification.toolName ?? ""
        let parts = tool.components(separatedBy: "__")
        return tool.hasPrefix("mcp__") && parts.count >= 3 ? parts[1].capitalized : "terminal"
    }

    private func isAnswered(_ index: Int) -> Bool {
        !(picked[index] ?? []).isEmpty || !(typed[index] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func choose(_ option: Int, in questions: [AgentQuestion]) {
        // The next question just slid in under the pointer: that click was for the last one.
        guard Date().timeIntervalSince(advancedAt) > 0.35 else { return }
        let index = min(questionIndex, questions.count - 1)
        if questions[index].multiSelect {
            var set = picked[index] ?? []
            if set.contains(option) { set.remove(option) } else { set.insert(option) }
            picked[index] = set
            return
        }
        picked[index] = [option]
        typed[index] = nil          // a click is the answer, not click + half-typed text
        // One question goes straight off. Of several, the last waits for Send,
        // so you can go back over them first.
        if questions.count == 1 { advance(in: questions) }
        else if index + 1 < questions.count {
            advancedAt = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                if questionIndex == index { advance(in: questions) }
            }
        }
    }

    /// Next question, or send every answer once the last one is in.
    private func advance(in questions: [AgentQuestion]) {
        if questionIndex + 1 < questions.count {
            advancedAt = Date()
            withAnimation(Island.press) { questionIndex += 1 }
            return
        }
        var answers: [String: String] = [:]
        for (i, q) in questions.enumerated() {
            var labels = (picked[i] ?? []).sorted().map { q.options[$0].label }
            let own = (typed[i] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !own.isEmpty { labels.append(own) }
            guard !labels.isEmpty else { return }
            answers[q.question] = AgentQuestion.answer(labels)
        }
        onRespond?(.answer(answers))
    }

    // MARK: - Summary (done, questions, heads-ups)

    private func summary(panelWidth: CGFloat) -> some View {
        let lines = Metrics.messageLines(notification, panelWidth: panelWidth)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(title)
                    .font(Island.title)
                    .foregroundColor(Island.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let tour = notification.tour {
                    TourProgress(step: tour, onSkip: tour.primary == nil && tour.index < tour.total - 1 ? onTourSkip : nil)
                } else if characterState == .done, let session, !session.turnEdited.isEmpty || session.turnTests != nil {
                    TurnStats(edited: session.turnEdited.count, tests: session.turnTests)
                }
            }
            .frame(height: Metrics.titleRow)

            if !isTour { HStack(spacing: 8) {
                // Title first; the project and branch join only when they fit
                // whole, so nothing is ever cut to a stub.
                ViewThatFits(in: .horizontal) {
                    summaryMeta(branch: true, whole: true)
                    summaryMeta(branch: false, whole: true)
                    summaryMeta(branch: false, whole: false)
                }
                Spacer(minLength: 0)
                if hovered { closeButton.transition(.opacity) }
                if session != nil {
                    Image(systemName: "arrow.up.right")
                        .font(Island.glyph)
                        .foregroundColor(hovered ? Island.primary : Island.tertiary)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.white.opacity(hovered ? 0.14 : 0.07)))
                        .animation(Island.press, value: hovered)
                        .help("Open in terminal")
                }
            }
            .frame(height: Metrics.metaRow)
            .animation(Island.press, value: hovered)
            .padding(.top, 6)
            }

            Text(notification.message)
                .font(Island.body)
                .foregroundColor(Color.white.opacity(0.74))
                .lineSpacing(2)
                .lineLimit(lines)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(height: CGFloat(lines)*Metrics.bodyLine, alignment: .topLeading)
                .padding(.top, 8)
            if let primary = notification.tour?.primary {
                HStack(spacing: 8) {
                    IslandButton(label: "Skip", shortcut: nil, style: .secondary, hint: "Skip the tour") { onTourSkip?() }
                    IslandButton(label: primary, shortcut: nil, style: .primary, hint: primary) { onTourNext?() }
                }
                .padding(.top, 12)
            }
            if notification.canReply {
                // Answer the finished session right here: it carries on.
                OtherAnswerField(text: $reply, placeholder: "Reply to \(isTour ? CharacterSettings.shared.kind.displayName : session?.agentSource.displayName ?? "Claude")…",
                                 icon: "arrowshape.turn.up.left", onFocus: { onTyping?($0) }) {
                    let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    onReply?(text)
                }
                .padding(.top, 10)
            }
        }
    }

    /// Close it without going anywhere.
    private var closeButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(Island.glyph)
                .foregroundColor(Island.secondary)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.white.opacity(0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
        .help("Dismiss")
        .accessibilityLabel("Dismiss")
    }

    private func summaryMeta(branch showBranch: Bool, whole: Bool) -> some View {
        HStack(spacing: 8) {
            if let session {
                AgentMark(agent: session.agentSource, size: 11).padding(.horizontal, -2)
            }
            Text(session?.taskTitle ?? projectName ?? "Claude Code")
                .font(Island.meta)
                .foregroundColor(Island.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: whole, vertical: false)
            if session?.taskTitle != nil, let place {
                Text(place)
                    .font(Island.meta)
                    .foregroundColor(Island.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: whole, vertical: false)
            }
            if showBranch, let branch {
                BranchLabel(branch: branch).fixedSize()
            }
        }
    }

    // MARK: - Animation

    private func animateIn() {
        guard !expanded else { return }
        if reduceMotion {
            withAnimation(.easeOut(duration: 0.2)) { expanded = true; contentAppeared = true }
            return
        }
        withAnimation(Island.spring) { expanded = true }
        withAnimation(.easeOut(duration: 0.22).delay(0.12)) { contentAppeared = true }
    }
}

// MARK: - Buttons

/// Equal-width pill button. Primary is white on black, like the system's own
/// notch controls; secondary sits quietly on the card; danger is the second,
/// deliberate press on something hard to undo.
struct IslandButton: View {
    enum Style { case primary, secondary, danger }

    let label: String
    let shortcut: String?
    /// Print the shortcut, faintly, beside the word (else it's only in the tooltip).
    var showsShortcut = false
    let style: Style
    var hint: String? = nil
    let action: () -> Void

    @State private var hovered = false
    @ObservedObject private var hints = ShortcutHints.shared

    private var ink: Color { style == .secondary ? Island.primary : .black }

    private var fill: Color {
        switch style {
        case .primary: return Color.white.opacity(hovered ? 1 : 0.94)
        case .secondary: return hovered ? Island.controlHover : Island.control
        case .danger: return Color(hex: "FF8A80").opacity(hovered ? 1 : 0.94)
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(label).font(Island.button).lineLimit(1)
                if showsShortcut || hints.held, let shortcut, shortcut.hasPrefix("⌃") {
                    Text(shortcut).font(Island.caption).opacity(0.5).fixedSize()
                }
            }
            .foregroundColor(ink)
            .frame(maxWidth: .infinity)
            .frame(height: NotchNotificationView.Metrics.buttonHeight)
            .background(Capsule(style: .continuous).fill(fill))
            .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovered = $0 }
        .animation(Island.press, value: hovered)
        .help(shortcut.map { "\(label) (\($0))" } ?? label)
        .accessibilityLabel(label)
        .accessibilityHint(hint ?? "")
    }
}

/// A round button beside the pill ones, for the choice made less often.
struct IslandIconButton: View {
    let icon: String
    let help: String
    let label: String
    /// It's on: white, like the primary button.
    var selected = false
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        let size = NotchNotificationView.Metrics.buttonHeight
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: Island.smallSize, weight: .semibold))
                .foregroundColor(selected ? .black : (hovered ? Island.primary : Island.secondary))
                .frame(width: size, height: size)
                .background(Circle().fill(selected ? Color.white.opacity(0.94) : (hovered ? Island.controlHover : Island.control)))
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovered = $0 }
        .animation(Island.press, value: hovered)
        .help(help)
        .accessibilityLabel(label)
    }
}

/// A small text button for the line under the main ones.
struct QuietButton: View {
    let label: String
    /// Its letter, shown while ⌃⌥ is held.
    var key: String? = nil
    let help: String
    var onHover: ((Bool) -> Void)? = nil
    let action: () -> Void

    @State private var hovered = false
    @ObservedObject private var hints = ShortcutHints.shared

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(label)
                if hints.held, let key { Text(key).opacity(0.55) }
            }
                .font(Island.caption.weight(.semibold))
                .foregroundColor(hovered ? Island.primary : Island.secondary)
                .fixedSize()
                // A comfortable target around small text.
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                .padding(.vertical, -6)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0; onHover?($0) }
        .animation(Island.press, value: hovered)
        .help(help)
        .accessibilityHint(help)
    }
}

/// The next waiting card in the deck: its session, what it asks, how long
/// it's waited. Click to bring it forward.
struct DeckChip: View {
    let entry: WaitingDeck.Entry
    let action: () -> Void

    /// Its hover fill reaches this far past the dot.
    static let inset: CGFloat = 6

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                AgentMark(agent: entry.agent, size: 11).padding(.horizontal, -2)
                Text(entry.name)
                    .font(Island.meta)
                    .foregroundColor(Island.primary.opacity(0.86))
                    .lineLimit(1)
                Text(entry.kind)
                    .font(Island.caption)
                    .foregroundColor(Island.tertiary)
                    .lineLimit(1)
                    .fixedSize()
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(ElapsedFormatter.calm(Int(ctx.date.timeIntervalSince(entry.since))))
                        .font(Island.numeric)
                        .foregroundColor(Island.tertiary)
                }
                .fixedSize()
            }
            .padding(.horizontal, Self.inset)
            .frame(height: 24)
            .background(Capsule(style: .continuous).fill(hovered ? Island.controlHover : Color.clear))
            .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovered = $0 }
        .animation(Island.press, value: hovered)
        .help("Show \(entry.name)'s \(entry.kind.lowercased()) now")
        .accessibilityLabel("Next: \(entry.name), \(entry.kind)")
        .accessibilityHint("Shows it now")
    }
}

/// Another card further back in the deck: its agent's mark.
struct DeckDot: View {
    let entry: WaitingDeck.Entry
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            AgentMark(agent: entry.agent, size: 10, color: Island.tertiary)
                .frame(width: 20, height: 20)
                .background(Circle().fill(hovered ? Island.controlHover : Color.clear))
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovered = $0 }
        .animation(Island.press, value: hovered)
        .help("\(entry.name) · \(entry.kind)")
        .accessibilityLabel("\(entry.name), \(entry.kind)")
        .accessibilityHint("Shows it now")
    }
}

/// One answer to a question: its label, what it means, and (multi-select) a tick.
struct OptionRow: View {
    let option: AgentQuestion.Option
    let multiSelect: Bool
    let selected: Bool
    /// Its number, for ⌃⌥1 to ⌃⌥6.
    var number: Int? = nil
    let action: () -> Void

    private var tooltip: String {
        let text = option.description.isEmpty ? option.label : "\(option.label): \(option.description)"
        guard let number else { return text }
        return "\(text) (⌃⌥\(number))"
    }

    @State private var hovered = false
    @ObservedObject private var hints = ShortcutHints.shared

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if multiSelect {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: Island.bodySize + 1, weight: .medium))
                        .foregroundColor(selected ? Island.primary : Island.tertiary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label)
                        .font(Island.heading)
                        .foregroundColor(Island.primary)
                        .lineLimit(1)
                    if !option.description.isEmpty {
                        Text(option.description)
                            .font(Island.detail)
                            .foregroundColor(Island.tertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if let number {
                    Text("\(number)")
                        .font(Island.numeric)
                        .foregroundColor(selected || hovered || hints.held ? Island.primary : Island.faint)
                        .frame(width: 18, height: 18)
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, number == nil ? 12 : 9)
            .frame(height: NotchNotificationView.Metrics.optionHeight(option))
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: Island.wellRadius, style: .continuous)
                    .fill(selected ? Color.white.opacity(0.16) : (hovered ? Island.controlHover : Island.control))
            )
            .contentShape(RoundedRectangle(cornerRadius: Island.wellRadius, style: .continuous))
        }
        .buttonStyle(IslandPressStyle())
        .onHover { hovered = $0 }
        .animation(Island.press, value: hovered)
        .animation(Island.press, value: selected)
        .help(tooltip)
        .accessibilityLabel(option.description.isEmpty ? option.label : "\(option.label), \(option.description)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// What a finished turn did, at a glance: files it wrote, and how the last
/// test run went.
struct TurnStats: View {
    let edited: Int
    let tests: String?

    var body: some View {
        HStack(spacing: 10) {
            if edited > 0 {
                Text(edited == 1 ? "1 file" : "\(edited) files")
                    .font(Island.numeric)
                    .foregroundColor(Island.secondary)
            }
            if let tests {
                let passed = tests == "passed"
                HStack(spacing: 4) {
                    Image(systemName: passed ? "checkmark" : "xmark")
                        .font(Island.glyph)
                    Text(passed ? "Tests pass" : "Tests fail")
                        .font(Island.numeric)
                }
                .foregroundColor(passed ? CharacterState.done.color : CharacterState.error.color)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A one-line field on a card: "Other" answers to questions, replies to a
/// finished session. Return sends it.
struct OtherAnswerField: View {
    @Binding var text: String
    var placeholder = "Something else…"
    var icon = "pencil"
    var height = NotchNotificationView.Metrics.otherHeight
    /// Ready to type in as soon as it shows (it was just asked for).
    var focusesAtOnce = false
    var onFocus: ((Bool) -> Void)? = nil
    let onSubmit: () -> Void

    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(Island.caption.weight(.semibold))
                .foregroundColor(Island.tertiary)
            // macOS ignores a placeholder's colour, so draw it ourselves.
            ZStack(alignment: .leading) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(Island.body.weight(.medium))
                        .foregroundColor(Island.secondary.opacity(0.8))
                        .allowsHitTesting(false)
                }
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .font(Island.body.weight(.medium))
                    .foregroundColor(Island.primary)
                    .focused($focused)
                    .onSubmit(onSubmit)
            }
            if !text.isEmpty {
                Image(systemName: "return")
                    .font(Island.glyph)
                    .foregroundColor(Island.tertiary)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: Island.wellRadius, style: .continuous)
                .fill(Island.well)
                .overlay(
                    RoundedRectangle(cornerRadius: Island.wellRadius, style: .continuous)
                        .strokeBorder(focused ? Color.white.opacity(0.28) : Island.hairline, lineWidth: 1)
                )
        )
        .contentShape(Rectangle())
        .onTapGesture { focus() }
        .onChange(of: focused) { _, now in onFocus?(now) }
        .onAppear { if focusesAtOnce { DispatchQueue.main.async(execute: focus) } }
        .onReceive(NotificationCenter.default.publisher(for: .notchFocusField)) { _ in focus() }
        .accessibilityLabel(placeholder)
    }

    private func focus() {
        NSApp.windows.first { $0.isVisible && $0.canBecomeKey && $0 is NotchPanel }?.makeKey()
        focused = true
    }
}

extension Notification.Name {
    /// ⌃⌥R: put the caret in the card's field (reply, or "something else").
    static let notchFocusField = Notification.Name("notchFocusField")
    /// ⌃⌥1–6: pick that option on the question showing (object: its offset).
    static let notchPickOption = Notification.Name("notchPickOption")
}

/// Where the tour is (a dot per step) and a way out.
struct TourProgress: View {
    let step: TourStep
    var onSkip: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(0..<step.total, id: \.self) { i in
                    Capsule()
                        .fill(i == step.index ? Island.primary : Color.white.opacity(i < step.index ? 0.4 : 0.16))
                        .frame(width: i == step.index ? 12 : 5, height: 5)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(step.index + 1) of \(step.total)")
            if let onSkip {
                Button(action: onSkip) {
                    Text("Skip").font(Island.caption.weight(.semibold)).foregroundColor(Island.tertiary)
                }
                .buttonStyle(.plain)
                .help("Skip the tour")
            }
        }
    }
}
