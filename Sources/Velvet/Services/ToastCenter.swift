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
    }

    private(set) var toast: Toast?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    private init() {}

    func show(_ text: String, linkText: String? = nil, destination: NavSection? = nil) {
        toast = Toast(id: UUID(), text: text, linkText: linkText, destination: destination)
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
