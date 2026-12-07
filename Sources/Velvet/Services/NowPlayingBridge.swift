import AppKit
import MediaPlayer

/// Publishes playback to macOS Now Playing (Control Center, lock screen,
/// AirPods) and routes the system transport commands — media keys, AirPods
/// taps, Control Center buttons, scrubbing — into PlayerService.
///
/// The hidden web player's page would otherwise publish its own media
/// session through WebKit and produce a duplicate Now Playing entry; the
/// injected observer script clears the page's metadata so this native
/// entry is the only one the system sees.
@MainActor
final class NowPlayingBridge {
    static let shared = NowPlayingBridge()

    private var configured = false
    private var artwork: MPMediaItemArtwork?
    private var artworkTrackId: String?

    private init() {}

    /// Wire the system transport commands once, at player startup.
    func configure() {
        guard !configured else { return }
        configured = true

        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { _ in
            DispatchQueue.main.async {
                let player = PlayerService.shared
                if !player.isPlaying { player.togglePlay() }
            }
            return .success
        }
        center.pauseCommand.addTarget { _ in
            DispatchQueue.main.async {
                let player = PlayerService.shared
                if player.isPlaying { player.togglePlay() }
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { _ in
            DispatchQueue.main.async { PlayerService.shared.togglePlay() }
            return .success
        }
        center.nextTrackCommand.addTarget { _ in
            DispatchQueue.main.async { PlayerService.shared.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { _ in
            DispatchQueue.main.async { PlayerService.shared.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { event in
            guard let position = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let target = position.positionTime
            DispatchQueue.main.async {
                PlayerService.shared.seek(to: target)
            }
            return .success
        }
    }

    /// Push the current state into the system's Now Playing info. Called on
    /// track changes and progress ticks; cheap enough to call every tick.
    func update(track: Track?, isPlaying: Bool, position: Double, duration: Double) {
        let center = MPNowPlayingInfoCenter.default()
        guard let track else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if artworkTrackId == track.id, let artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        } else {
            loadArtwork(for: track)
        }
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }

    /// Fetch and cache the track's cover for the Now Playing card; the next
    /// update() after it lands attaches it (the tick cadence makes that
    /// at most half a second later).
    private func loadArtwork(for track: Track) {
        guard artworkTrackId != track.id else { return }
        artworkTrackId = track.id
        artwork = nil
        guard let url = track.art(300) else { return }
        Task { [weak self] in
            guard let image = await ArtworkCache.shared.image(for: url) else { return }
            guard let self, self.artworkTrackId == track.id else { return }
            self.artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
    }
}
