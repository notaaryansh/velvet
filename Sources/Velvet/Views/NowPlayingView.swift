import SwiftUI

/// Focused now-playing view: opened by clicking the song in the player bar,
/// collapsed with the chevron (or Esc). Big artwork over a blurred wash of
/// itself, title and artist, like button, transport, and scrubber.
struct NowPlayingView: View {
    @State private var player = PlayerService.shared
    @State private var likes = LikesStore.shared
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    @State private var showVolume = false

    private var isLiked: Bool {
        player.current.map { likes.isLiked($0) } ?? false
    }

    var body: some View {
        ZStack {
            // Backdrop: the artwork itself, blurred into a velvet wash.
            Artwork(url: player.current?.art(544)) {
                Rectangle().fill(Color(hex: 0x2A1016))
            }
            .scaledToFill()
            .blur(radius: 80)
            .overlay(Color.black.opacity(0.55))
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                Spacer(minLength: 24)

                Artwork(url: player.current?.art(544)) {
                    Rectangle().fill(Velvet.artPlaceholder)
                        .overlay(Image(systemName: "music.note")
                            .font(.system(size: 48)).foregroundStyle(.tertiary))
                }
                .frame(width: 320, height: 320)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.5), radius: 30, y: 12)

                // Title + artist, heart alongside.
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(player.current?.title ?? "")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(player.adPlaying ? "Advertisement" : (player.current?.artist ?? ""))
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        if let track = player.current {
                            Task { await likes.toggle(track) }
                        }
                    } label: {
                        Image(systemName: isLiked ? "heart.fill" : "heart")
                            .font(.system(size: 18))
                            .foregroundStyle(isLiked ? AnyShapeStyle(Velvet.accent)
                                                     : AnyShapeStyle(.white.opacity(0.75)))
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(isLiked ? "Remove from Liked Songs" : "Add to Liked Songs")
                }
                .frame(width: 320)
                .padding(.top, 22)

                // Scrubber with live progress.
                TimelineView(.periodic(from: .now, by: player.isPlaying ? 0.3 : 3600)) { _ in
                    let live = scrubbing ? scrubValue : player.liveProgress
                    VStack(spacing: 4) {
                        Scrubber(progress: player.duration > 0 ? live / player.duration : 0) { frac in
                            scrubbing = true
                            scrubValue = frac * max(player.duration, 1)
                        } onCommit: { frac in
                            scrubbing = false
                            player.seek(to: frac * max(player.duration, 1))
                        }
                        HStack {
                            Text(timeString(live))
                            Spacer()
                            Text("-" + timeString(max(player.duration - live, 0)))
                        }
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.55))
                        .monospacedDigit()
                    }
                    .frame(width: 320)
                }
                .padding(.top, 12)

                // Transport: five equal slots spanning the artwork's width,
                // so icon centers land on a regular grid and play/pause is
                // pinned to the artwork's center line regardless of each
                // glyph's own width.
                HStack(spacing: 0) {
                    Button { player.toggleShuffle() } label: {
                        Image(systemName: "shuffle")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(player.shuffleEnabled ? AnyShapeStyle(.white)
                                                                   : AnyShapeStyle(.white.opacity(0.5)))
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                    }
                    Button { player.previous() } label: {
                        Image(systemName: "backward.fill").font(.system(size: 20))
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                    }
                    Button { player.togglePlay() } label: {
                        ZStack {
                            if player.isBuffering {
                                ProgressView().controlSize(.regular).tint(.white)
                            } else {
                                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 32))
                            }
                        }
                        .frame(height: 40)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    Button { player.next() } label: {
                        Image(systemName: "forward.fill").font(.system(size: 20))
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                    }
                    Button { showVolume.toggle() } label: {
                        Image(systemName: volumeIcon)
                            .font(.system(size: 15))
                            .foregroundStyle(.white.opacity(0.7))
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                    }
                    .help("Volume")
                    .popover(isPresented: $showVolume, arrowEdge: .top) {
                        VolumeSliderPopover()
                    }
                }
                .frame(width: 320)
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .padding(.top, 18)

                Spacer(minLength: 24)
            }
        }
        // Clicking any empty area collapses, Spotify-style — it also means
        // the browsing UI underneath can never receive stray clicks.
        .contentShape(Rectangle())
        .onTapGesture { player.showNowPlaying = false }
        // Explicit collapse chevron as well, top-right inside the view
        // (top-left belongs to the traffic lights).
        .overlay(alignment: .topTrailing) {
            Button { player.showNowPlaying = false } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(.white.opacity(0.18)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(.top, 20)
            .padding(.trailing, 20)
            .help("Collapse")
        }
        .onExitCommand { player.showNowPlaying = false }
    }

    private var volumeIcon: String {
        if player.volume <= 0 { return "speaker.slash.fill" }
        if player.volume < 0.4 { return "speaker.wave.1.fill" }
        if player.volume < 0.75 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private func timeString(_ t: Double) -> String {
        guard t.isFinite, t >= 0 else { return "0:00" }
        let s = Int(t)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// The player bar's vertical volume slider, shared with the focused view.
private struct VolumeSliderPopover: View {
    @State private var player = PlayerService.shared

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.primary.opacity(0.14))
                    .frame(width: 5)
                Capsule().fill(Color.primary.opacity(0.85))
                    .frame(width: 5, height: max(0, geo.size.height * player.volume))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let frac = 1 - (g.location.y / geo.size.height)
                player.setVolume(min(max(frac, 0), 1))
            })
        }
        .frame(width: 22, height: 120)
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
    }
}
