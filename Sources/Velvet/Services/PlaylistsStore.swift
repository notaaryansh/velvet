import Foundation
import Observation

/// The account's playlists for the Add to Playlist submenu, loaded lazily
/// and refreshed on auth changes. Also carries the pending track for the
/// New Playlist sheet, since context menus can't present sheets themselves.
@MainActor
@Observable
final class PlaylistsStore {
    static let shared = PlaylistsStore()

    private(set) var items: [BrowseItem] = []
    /// Set from a context menu's "New Playlist…"; MainView presents the
    /// naming sheet for it.
    var newPlaylistTrack: Track?

    @ObservationIgnored private var loading = false

    private init() {
        Task { [weak self] in
            let authStream = await EventBus.shared.events
                .compactMap { event -> Bool? in
                    if case .authChanged(let v) = event { return v } else { return nil }
                }
            _ = await authStream.subscribe { loggedIn in
                await MainActor.run {
                    if loggedIn {
                        Task { await PlaylistsStore.shared.reload() }
                    } else {
                        PlaylistsStore.shared.items = []
                    }
                }
            }
        }
    }

    func loadIfNeeded() {
        guard items.isEmpty, AuthManager.shared.isLoggedIn else { return }
        Task { await reload() }
    }

    func reload() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        items = (try? await YTMusicClient.shared.libraryPlaylists()) ?? items
    }

    /// Add with toast feedback; used by the submenu and the naming sheet.
    func add(_ track: Track, to playlist: BrowseItem) {
        Task { @MainActor in
            do {
                try await YTMusicClient.shared.addToPlaylist(videoId: track.id,
                                                             playlistId: playlist.id)
                ToastCenter.shared.show("Added to \(playlist.title)")
            } catch {
                ToastCenter.shared.show("Couldn't add to \(playlist.title)")
            }
        }
    }

    func createAndAdd(_ track: Track, title: String) {
        Task { @MainActor in
            do {
                let id = try await YTMusicClient.shared.createPlaylist(title: title)
                try await YTMusicClient.shared.addToPlaylist(videoId: track.id, playlistId: id)
                ToastCenter.shared.show("Added to \(title)")
                await reload()
            } catch {
                ToastCenter.shared.show("Couldn't create \(title)")
            }
        }
    }
}
