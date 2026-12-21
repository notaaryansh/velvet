import AppKit
import Observation

/// One-time ask to star the repo, gated on demonstrated use (25 plays
/// across 3+ days). Shown at most twice ever, a week apart; any click —
/// star or decline — ends it for good. Intent is tracked locally since
/// an actual star can't be verified without GitHub auth.
@MainActor
@Observable
final class StarPrompt {
    static let shared = StarPrompt()

    private(set) var visible = false

    static let repoURL = URL(string: "https://github.com/notaaryansh/velvet")!

    private let defaults = UserDefaults.standard
    private enum Key {
        static let done = "velvet.star.done"
        static let shown = "velvet.star.shownCount"
        static let lastShown = "velvet.star.lastShown"
        static let plays = "velvet.star.plays"
        static let days = "velvet.star.days"
    }

    private init() {}

    /// Called on every recorded play; also the trigger point for showing.
    func notePlay() {
        guard !defaults.bool(forKey: Key.done) else { return }
        defaults.set(defaults.integer(forKey: Key.plays) + 1, forKey: Key.plays)
        let today = ISO8601DateFormatter.dayString(Date())
        var days = defaults.stringArray(forKey: Key.days) ?? []
        if !days.contains(today) {
            days.append(today)
            defaults.set(Array(days.suffix(30)), forKey: Key.days)
        }
        maybeShow()
    }

    private func maybeShow() {
        guard !visible,
              !defaults.bool(forKey: Key.done),
              defaults.integer(forKey: Key.plays) >= 25,
              (defaults.stringArray(forKey: Key.days) ?? []).count >= 3
        else { return }
        let shown = defaults.integer(forKey: Key.shown)
        guard shown < 2 else { return }
        if shown > 0 {
            let last = defaults.double(forKey: Key.lastShown)
            guard Date().timeIntervalSince1970 - last > 7 * 24 * 3600 else { return }
        }
        defaults.set(shown + 1, forKey: Key.shown)
        defaults.set(Date().timeIntervalSince1970, forKey: Key.lastShown)
        visible = true
        // Ignoring it lets it slide away; the lifetime cap still applies.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(15))
            visible = false
        }
    }

    /// Opens the repo and never asks again — clicking is taken on faith.
    func star() {
        NSWorkspace.shared.open(Self.repoURL)
        defaults.set(true, forKey: Key.done)
        visible = false
    }

    func decline() {
        defaults.set(true, forKey: Key.done)
        visible = false
    }
}

private extension ISO8601DateFormatter {
    static func dayString(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate]
        return f.string(from: date)
    }
}
