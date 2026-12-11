import Foundation
import Observation

/// Which songs the signed-in account has liked, shared across every list so
/// hover hearts show the right state. Toggles optimistically and rolls back
/// if the API call fails.
@MainActor
@Observable
final class LikesStore {
    static let shared = LikesStore()

    private(set) var ids: Set<String> = []
    /// YTM serves the same song under several video ids (region and
    /// equivalent swaps), so id equality misses liked songs played from
    /// elsewhere. Normalized "title|artist" pairs catch those.
    private var pairs: Set<String> = []
    private var loaded = false

    private init() {}

    private static func pairKey(_ track: Track) -> String {
        track.title.lowercased().trimmingCharacters(in: .whitespaces)
            + "|" + track.artist.lowercased().trimmingCharacters(in: .whitespaces)
    }

    func isLiked(_ id: String) -> Bool { ids.contains(id) }

    func isLiked(_ track: Track) -> Bool {
        ids.contains(track.id) || pairs.contains(Self.pairKey(track))
    }

    /// Adopt an already-fetched liked list instead of fetching again.
    func seed(_ tracks: [Track]) {
        ids = Set(tracks.map(\.id))
        pairs = Set(tracks.map(Self.pairKey))
        loaded = true
    }

    func reset() {
        ids = []
        pairs = []
        loaded = false
    }

    func toggle(_ track: Track) async {
        let nowLiked = !isLiked(track)
        if nowLiked {
            ids.insert(track.id)
            pairs.insert(Self.pairKey(track))
        } else {
            ids.remove(track.id)
            pairs.remove(Self.pairKey(track))
        }
        ToastCenter.shared.show(nowLiked ? "Added to" : "Removed from",
                                linkText: "Liked Songs", destination: .liked)
        do {
            try await YTMusicClient.shared.rate(track.id, liked: nowLiked)
        } catch {
            // Roll back the optimistic flip.
            if nowLiked {
                ids.remove(track.id)
                pairs.remove(Self.pairKey(track))
            } else {
                ids.insert(track.id)
                pairs.insert(Self.pairKey(track))
            }
            ToastCenter.shared.show("Couldn't update Liked Songs")
        }
    }
}
