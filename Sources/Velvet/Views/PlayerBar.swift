import SwiftUI

/// Bottom transport bar, Apple Music / Kaset style: compact art + titles on
/// the left, centered now-playing capsule with transport and inline scrubber,
/// PiP on the right. Vibrant backing, hairline top divider.
struct PlayerBar: View {
    @State private var player = PlayerService.shared
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    @State private var showVolume = false

    var body: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.6)
            HStack(spacing: 14) {
                nowPlaying
                    // Tight fixed column: flexible sizing kept ballooning to
                    // its cap and leaving a dead gap before the transport.
                    .frame(width: 180, alignment: .leading)

                transport

                // Flexible scrubber soaks up the slack so the bar has no
                // dead gaps between clusters.
                centerScrubber
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 6)

                volumeControl

                Button {
                    PiPController.shared.toggle()
                } label: {
                    Image(systemName: "pip")
                        .font(.system(size: 15))
                        .foregroundStyle(PiPController.shared.isVisible ? Velvet.accent : .secondary)
                }
                .buttonStyle(.plain)
                .help("Picture in Picture")
            }
            .padding(.horizontal, 16)
            .frame(height: 64)
        }
        // Fully transparent: the velvet wave backdrop shows through; only a
        // hairline divider separates the bar from the content.
    }

    private var nowPlaying: some View {
        // Click anywhere on the song info to open the focused view.
        Button {
            player.showNowPlaying = true
        } label: {
            nowPlayingLabel
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Now Playing")
    }

    private var nowPlayingLabel: some View {
        HStack(spacing: 10) {
            Artwork(url: player.current?.art(120)) {
                Rectangle().fill(Velvet.artPlaceholder)
                    .overlay(Image(systemName: "music.note")
                        .font(.system(size: 14)).foregroundStyle(.tertiary))
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.black.opacity(0.1)))

            VStack(alignment: .leading, spacing: 1) {
                Text(player.current?.title ?? "Not Playing")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(player.current == nil ? .secondary : .primary)
                    .lineLimit(1)
                Text(player.adPlaying
                     ? "Advertisement"
                     : (player.current?.artist ?? ""))
                    .font(.system(size: 11))
                    .foregroundStyle(player.adPlaying ? Velvet.accent : .secondary)
                    .lineLimit(1)
            }
        }
    }

    /// Just the speaker icon; the slider lives in a click popover.
    private var volumeControl: some View {
        Button {
            showVolume.toggle()
        } label: {
            Image(systemName: volumeIcon)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Volume")
        .popover(isPresented: $showVolume, arrowEdge: .top) {
            VerticalVolumeSlider(value: player.volume) { player.setVolume($0) }
                .frame(width: 22, height: 120)
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
        }
    }

    private struct VerticalVolumeSlider: View {
        var value: Double
        var onChange: (Double) -> Void

        var body: some View {
            GeometryReader { geo in
                ZStack(alignment: .bottom) {
                    Capsule().fill(Color.primary.opacity(0.14))
                        .frame(width: 5)
                    Capsule().fill(Color.primary.opacity(0.85))
                        .frame(width: 5, height: max(0, geo.size.height * value))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    let frac = 1 - (g.location.y / geo.size.height)
                    onChange(min(max(frac, 0), 1))
                })
            }
        }
    }

    private var volumeIcon: String {
        if player.volume <= 0 { return "speaker.slash.fill" }
        if player.volume < 0.4 { return "speaker.wave.1.fill" }
        if player.volume < 0.75 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private var transport: some View {
        HStack(spacing: 20) {
            Button { player.toggleShuffle() } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(player.shuffleEnabled ? AnyShapeStyle(.white)
                                                          : AnyShapeStyle(.secondary))
            }
            .buttonStyle(.plain)
            .help(player.shuffleEnabled ? "Shuffle on" : "Shuffle off")

            Button { player.previous() } label: {
                Image(systemName: "backward.fill").font(.system(size: 14))
            }
            .buttonStyle(.plain)
            .disabled(player.current == nil)

            Button { player.togglePlay() } label: {
                ZStack {
                    if player.isBuffering {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 20))
                    }
                }
                .frame(width: 24)
            }
            .buttonStyle(.plain)
            .disabled(player.current == nil)

            // Next is always available: it advances, loops, or pulls
            // suggestions depending on shuffle.
            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.system(size: 14))
            }
            .buttonStyle(.plain)
            .disabled(player.current == nil)
        }
        .foregroundStyle(player.current == nil ? .tertiary : .primary)
    }

    private var centerScrubber: some View {
        TimelineView(.periodic(from: .now, by: player.isPlaying ? 0.3 : 3600)) { _ in
            let live = scrubbing ? scrubValue : player.liveProgress
            HStack(spacing: 8) {
                Text(timeString(live))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(width: 34, alignment: .trailing)

                Scrubber(progress: player.duration > 0 ? live / player.duration : 0) { frac in
                    scrubbing = true
                    scrubValue = frac * max(player.duration, 1)
                } onCommit: { frac in
                    scrubbing = false
                    player.seek(to: frac * max(player.duration, 1))
                }

                Text("-" + timeString(max(player.duration - live, 0)))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(width: 38, alignment: .leading)
            }
        }
    }

    private func timeString(_ t: Double) -> String {
        guard t.isFinite, t >= 0 else { return "0:00" }
        let s = Int(t)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Thin Apple Music-style scrubber: a slim track that thickens on hover.
struct Scrubber: View {
    let progress: Double
    let onDrag: (Double) -> Void
    let onCommit: (Double) -> Void
    @State private var hovering = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let clamped = min(max(progress, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.14))
                    .frame(height: hovering ? 5 : 3.5)
                Capsule().fill(Color.primary.opacity(0.55))
                    .frame(width: max(w * clamped, 2), height: hovering ? 5 : 3.5)
                if hovering {
                    Circle().fill(.white)
                        .frame(width: 11, height: 11)
                        .shadow(radius: 1, y: 0.5)
                        .offset(x: w * clamped - 5.5)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in onDrag(min(max(v.location.x / w, 0), 1)) }
                    .onEnded { v in onCommit(min(max(v.location.x / w, 0), 1)) }
            )
        }
        .frame(height: 16)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
