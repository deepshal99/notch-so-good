import AppKit
import Combine

/// Hold ⌃⌥ while a card is up and its buttons show their keys, so the card can
/// stay clean the rest of the time. Reads the keys' state a few times a second
/// (no permission needed), and only while a card is showing.
@MainActor
final class ShortcutHints: ObservableObject {
    static let shared = ShortcutHints()

    @Published private(set) var held = false
    private var watchers = 0
    private var timer: Timer?

    func begin() {
        watchers += 1
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.tolerance = 0.04
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func end() {
        watchers = max(0, watchers - 1)
        guard watchers == 0 else { return }
        timer?.invalidate()
        timer = nil
        held = false
    }

    private func check() {
        let now = NSEvent.modifierFlags.isSuperset(of: [.control, .option])
        if now != held { held = now }
    }
}
