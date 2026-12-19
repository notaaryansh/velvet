import Foundation
import Observation

/// One transient bottom toast at a time, Spotify style: "Added to
/// Liked Songs" with the destination as a tappable link. A new toast
/// replaces the current one and restarts the auto-dismiss clock.
@MainActor
@Observable
final class ToastCenter {
    static let shared = ToastCenter()

    struct Toast: Equatable {
        let id: UUID
        let text: String
        /// Tappable suffix ("Liked Songs"); nil renders plain text only.
        let linkText: String?
        let destination: NavSection?
        /// Inline action button ("Undo"); runs the handler and dismisses.
        let actionLabel: String?
        let action: (() -> Void)?

        static func == (l: Toast, r: Toast) -> Bool { l.id == r.id }
    }

    private(set) var toast: Toast?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    private init() {}

    func show(_ text: String, linkText: String? = nil, destination: NavSection? = nil,
              actionLabel: String? = nil, action: (() -> Void)? = nil) {
        toast = Toast(id: UUID(), text: text, linkText: linkText, destination: destination,
                      actionLabel: actionLabel, action: action)
        dismissTask?.cancel()
        dismissTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        toast = nil
    }
}
