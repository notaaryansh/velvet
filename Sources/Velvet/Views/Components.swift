import SwiftUI

// MARK: - Ambient wave background

/// The app-icon waves as a STATIC velvet backdrop: drawn once at thumbnail
/// size, blurred, scaled to the window — renders exactly once per resize.
struct WavesBackground: View {
    private static let base = CGSize(width: 280, height: 190)

    var body: some View {
        GeometryReader { geo in
            canvas
                .frame(width: Self.base.width, height: Self.base.height)
                .blur(radius: 9)
                .scaleEffect(x: geo.size.width / Self.base.width * 1.12,
                             y: geo.size.height / Self.base.height * 1.12)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .allowsHitTesting(false)
    }

    private var canvas: some View {
        Canvas { ctx, size in
                let t = 1.7   // frozen phase — pick of the nicest composition
                let k = size.height / 700   // amplitude scale for the tiny canvas

                func wave(base: CGFloat, amp1: CGFloat, amp2: CGFloat,
                          speed: Double, phase: Double, color: Color) {
                    var p = Path()
                    p.move(to: CGPoint(x: 0, y: size.height))
                    let steps = 48
                    for i in 0...steps {
                        let f = CGFloat(i) / CGFloat(steps)
                        let y = base * size.height
                            + sin(f * .pi * 1.6 + CGFloat(t * speed + phase)) * amp1
                            + sin(f * .pi * 3.3 + CGFloat(t * speed * 0.6 + phase * 2)) * amp2
                        p.addLine(to: CGPoint(x: f * size.width, y: y))
                    }
                    p.addLine(to: CGPoint(x: size.width, y: size.height))
                    p.closeSubpath()
                    ctx.fill(p, with: .color(color))
                }

                // Faint warm wash up top so the whole window carries the tint.
                ctx.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .color(Color(hex: 0x2A0A1E).opacity(0.18)))

                // Back → front, sinking into deeper wine like the icon.
                wave(base: 0.30, amp1: 34 * k, amp2: 12 * k, speed: 0.050, phase: 0.8,
                     color: Color(hex: 0xA84860).opacity(0.085))
                wave(base: 0.52, amp1: 42 * k, amp2: 15 * k, speed: 0.034, phase: 2.9,
                     color: Color(hex: 0x8C1F3C).opacity(0.110))
                wave(base: 0.72, amp1: 34 * k, amp2: 12 * k, speed: 0.042, phase: 5.1,
                     color: Color(hex: 0x5A0A24).opacity(0.140))
                wave(base: 0.88, amp1: 26 * k, amp2: 10 * k, speed: 0.028, phase: 1.7,
                     color: Color(hex: 0x33020F).opacity(0.160))
        }
    }
}

// MARK: - Bottom toast

/// Dark floating capsule, Spotify style: plain text plus an underlined
/// destination that navigates when clicked.
struct ToastView: View {
    let toast: ToastCenter.Toast
    let onNavigate: (NavSection) -> Void
    @State private var hoveringLink = false

    var body: some View {
        HStack(spacing: 4) {
            Text(toast.text)
                .foregroundStyle(.white.opacity(0.92))
            if let link = toast.linkText, let destination = toast.destination {
                Button {
                    onNavigate(destination)
                } label: {
                    Text(link)
                        .underline()
                        .fontWeight(.semibold)
                        .foregroundStyle(hoveringLink ? Velvet.accent : .white)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hoveringLink = $0 }
            }
            if let label = toast.actionLabel, let action = toast.action {
                Button {
                    action()
                    ToastCenter.shared.dismiss()
                } label: {
                    Text(label)
                        .underline()
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 6)
            }
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Capsule().fill(Color(hex: 0x2A1016)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 4)
    }
}

// MARK: - Shared building blocks

/// m:ss for transport time labels.
func timeString(_ t: Double) -> String {
    guard t.isFinite, t >= 0 else { return "0:00" }
    let s = Int(t)
    return String(format: "%d:%02d", s / 60, s % 60)
}

/// Speaker glyph for the current volume level.
func volumeIcon(for volume: Double) -> String {
    if volume <= 0 { return "speaker.slash.fill" }
    if volume < 0.4 { return "speaker.wave.1.fill" }
    if volume < 0.75 { return "speaker.wave.2.fill" }
    return "speaker.wave.3.fill"
}

/// Horizontal volume capsule, shared by the player bar popover and the
/// focused now-playing view.
struct VolumeSlider: View {
    var value: Double
    var onChange: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.14))
                    .frame(height: 5)
                Capsule().fill(Color.primary.opacity(0.85))
                    .frame(width: max(0, geo.size.width * value), height: 5)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let frac = g.location.x / geo.size.width
                onChange(min(max(frac, 0), 1))
            })
        }
        .frame(width: 180, height: 22)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

/// The speaker popover: volume slider plus, when the Mac has more than
/// one output, a device picker (sets the system default, like Control
/// Center's). Shared by the player bar and the focused view.
struct VolumePopover: View {
    @State private var player = PlayerService.shared
    @State private var outputs = AudioOutputs.shared
    @State private var showAll = false

    /// Current device pinned first so the fold never hides it; Macs with
    /// virtual interfaces (BlackHole, Zoom, aggregates) list seven-plus.
    private var ordered: [AudioOutputs.Device] {
        let current = outputs.devices.filter { $0.id == outputs.currentID }
        let rest = outputs.devices.filter { $0.id != outputs.currentID }
        return current + rest
    }

    private var visible: [AudioOutputs.Device] {
        showAll ? ordered : Array(ordered.prefix(3))
    }

    var body: some View {
        VStack(spacing: 0) {
            VolumeSlider(value: player.volume) { player.setVolume($0) }
            if outputs.devices.count > 1 {
                Divider()
                    .padding(.horizontal, 10)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(visible) { device in
                        Button {
                            outputs.select(device)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .opacity(device.id == outputs.currentID ? 1 : 0)
                                    .frame(width: 12)
                                Text(device.name)
                                    .font(.system(size: 12))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SuggestionButtonStyle())
                    }
                    if ordered.count > 3 {
                        Button {
                            showAll.toggle()
                        } label: {
                            HStack(spacing: 8) {
                                Color.clear.frame(width: 12)
                                Text(showAll ? "Show Less" : "Show All (\(ordered.count))")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Velvet.accent)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SuggestionButtonStyle())
                    }
                }
                .padding(.vertical, 8)
                .frame(width: 208)
            }
        }
        .onAppear { outputs.refresh() }
    }
}

/// Queue and like verbs for a track's context menu — identical on every
/// track surface. Toasts fire here, in the view layer.
struct TrackContextMenu: View {
    let track: Track

    var body: some View {
        Button("Play Next") {
            PlayerService.shared.playNext(track)
            if PlayerService.shared.current != nil {
                ToastCenter.shared.show("Playing next")
            }
        }
        Button("Add to Queue") {
            PlayerService.shared.addToQueue(track)
            if PlayerService.shared.current != nil {
                ToastCenter.shared.show("Added to", linkText: "Queue", destination: .queue)
            }
        }
        Menu("Add to Playlist") {
            ForEach(PlaylistsStore.shared.items) { playlist in
                Button(playlist.title) {
                    PlaylistsStore.shared.add(track, to: playlist)
                }
            }
            if !PlaylistsStore.shared.items.isEmpty { Divider() }
            Button("New Playlist…") {
                PlaylistsStore.shared.newPlaylistTrack = track
            }
        }
        Divider()
        if let artistId = track.artistId {
            Button("Go to Artist") {
                GlobalNav.shared.open(BrowseItem(id: artistId, title: track.artist,
                                                 subtitle: "", thumbnail: track.thumbnail,
                                                 kind: .artist))
            }
        }
        if let albumId = track.albumId {
            Button("Go to Album") {
                GlobalNav.shared.open(BrowseItem(id: albumId, title: track.title,
                                                 subtitle: "", thumbnail: track.thumbnail,
                                                 kind: .album))
            }
        }
        if track.artistId != nil || track.albumId != nil { Divider() }
        Button(LikesStore.shared.isLiked(track) ? "Remove from Liked Songs" : "Add to Liked Songs") {
            Task { await LikesStore.shared.toggle(track) }
        }
    }
}

/// Naming sheet for "New Playlist…" from a context menu; creates the
/// playlist and adds the pending track.
struct NewPlaylistSheet: View {
    let track: Track
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Playlist")
                .font(.system(size: 15, weight: .bold))
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(create)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 300)
    }

    private func create() {
        let title = name.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        PlaylistsStore.shared.createAndAdd(track, title: title)
        dismiss()
    }
}

/// Hairline divider indented past the artwork column.
struct RowDivider: View {
    var body: some View {
        Divider().padding(.leading, 84).opacity(0.4)
    }
}

/// Spinner while the session resolves, sign-in pitch when logged out,
/// the real content once signed in.
struct AuthGated<Content: View>: View {
    var auth: AuthManager
    @ViewBuilder var content: () -> Content

    var body: some View {
        if !auth.resolved {
            ProgressView().controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !auth.isLoggedIn {
            SignedOutState(auth: auth)
        } else {
            content()
        }
    }
}

/// Titled horizontal shelf — the one layout behind every carousel.
struct Shelf<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 19, weight: .bold))
                .padding(.horizontal, 22)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 16, content: content)
                    .padding(.horizontal, 22)
            }
        }
    }
}

/// Renders one Discover shelf, whichever kind it is.
struct SectionShelf: View {
    let section: HomeSection

    var body: some View {
        switch section {
        case .tracks(let title, let tracks):
            Carousel(title: title, tracks: tracks)
        case .items(let title, let items):
            BrowseCarousel(title: title, items: items)
        }
    }
}

/// Global "open this artist/album" requests from context menus, which can
/// fire from pages that have no navigation stack (Liked, Queue, History).
/// MainView switches to Discover; its stack consumes the pending item.
@MainActor
@Observable
final class GlobalNav {
    static let shared = GlobalNav()
    private(set) var pulse = 0
    @ObservationIgnored private var pending: BrowseItem?

    private init() {}

    func open(_ item: BrowseItem) {
        pending = item
        pulse += 1
    }

    func take() -> BrowseItem? {
        defer { pending = nil }
        return pending
    }
}

/// NavigationStack over BrowseItems with the shared destination mapping and
/// the pop action the in-header back buttons use.
struct BrowseNavigationStack<Content: View>: View {
    var resetPulse: Int = 0
    /// Only Discover's stack consumes GlobalNav requests.
    var handlesGlobalNav = false
    @State private var navPath: [BrowseItem] = []
    @State private var globalNav = GlobalNav.shared
    @ViewBuilder var content: () -> Content

    var body: some View {
        NavigationStack(path: $navPath) {
            content()
                .navigationDestination(for: BrowseItem.self) { item in
                    switch item.kind {
                    case .artist:
                        ArtistPageView(artistId: item.id, fallbackName: item.title,
                                       fallbackArt: item.art(400))
                    case .album, .playlist:
                        AlbumPageView(item: item)
                    }
                }
        }
        .environment(\.popNavigation) {
            if !navPath.isEmpty { navPath.removeLast() }
        }
        .onChange(of: resetPulse) { navPath.removeAll() }
        .onChange(of: globalNav.pulse) {
            guard handlesGlobalNav, let item = GlobalNav.shared.take() else { return }
            navPath.append(item)
        }
    }
}

// MARK: - Track list (Apple Music style)

struct TrackList: View {
    let tracks: [Track]
    let title: String
    var subtitle: String?
    let emptyIcon: String
    let emptyTitle: String
    let emptyText: String
    var error: String?
    var onReload: (() -> Void)?

    var body: some View {
        if let error {
            StateMessage(icon: "exclamationmark.triangle",
                         title: "Something went wrong",
                         text: error,
                         action: onReload.map { ("Try Again", $0) })
        } else if tracks.isEmpty {
            StateMessage(icon: emptyIcon, title: emptyTitle, text: emptyText, action: nil)
        } else {
            ScrollView(showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    // Large page header
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(.system(size: 26, weight: .bold))
                            if let subtitle {
                                Text(subtitle)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button {
                            PlayerService.shared.play(tracks: tracks, at: 0)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "play.fill").font(.system(size: 10))
                                Text("Play").font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(Velvet.accent)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Velvet.accent.opacity(0.14)))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, tracks.isEmpty ? 0 : 4)
                    .padding(.bottom, 10)

                    ForEach(Array(tracks.enumerated()), id: \.element.id) { i, track in
                        TrackRow(track: track, number: i + 1) {
                            PlayerService.shared.play(tracks: tracks, at: i)
                        }
                        .onAppear {
                            // Warm artwork ~25 rows in both directions so fast
                            // scrolling never catches an unloaded thumbnail.
                            let ahead = tracks[i..<min(i + 25, tracks.count)]
                            let behind = tracks[max(0, i - 25)..<i]
                            ArtworkCache.shared.prefetch((ahead + behind).map { $0.art(96) })
                        }
                        if i < tracks.count - 1 {
                            RowDivider()
                        }
                    }
                }
                .padding(.bottom, 16)
            }
        }
    }
}

struct StateMessage: View {
    let icon: String
    let title: String
    let text: String
    let action: (String, () -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.system(size: 17, weight: .semibold))
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let action {
                Button(action.0, action: action.1)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(.top, 4)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Track row

struct TrackRow: View {
    let track: Track
    let number: Int?   // nil hides the index (e.g. History)
    let onPlay: () -> Void
    /// Queue page: hover ✕ to drop this row from the upcoming list.
    /// Reserved-slot pattern, so columns never shift (see the heart).
    var onRemove: (() -> Void)? = nil
    /// Autoplay rows render dimmed — the "this is speculative" signal.
    var dimmed = false

    @State private var hovering = false
    @State private var player = PlayerService.shared
    @State private var likes = LikesStore.shared

    private var isCurrent: Bool { player.current?.id == track.id }
    var body: some View {
        // One pair-key computation per render, not one per heart read.
        let isLiked = likes.isLiked(track)
        HStack(spacing: 12) {
            // Index / equalizer
            ZStack {
                if isCurrent {
                    Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "pause.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Velvet.accent)
                } else if hovering {
                    Image(systemName: "play.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.primary)
                } else if let number {
                    Text("\(number)")
                        .font(.system(size: 12, design: .default))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .frame(width: 30)   // fits 3-digit indexes without wrapping

            // Artwork
            Artwork(url: track.art(96)) {
                Rectangle().fill(Velvet.artPlaceholder)
                    .overlay(Image(systemName: "music.note")
                        .font(.system(size: 14)).foregroundStyle(.tertiary))
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.black.opacity(0.08)))

            VStack(alignment: .leading, spacing: 1) {
                Text(track.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isCurrent ? Velvet.accent : .primary)
                    .lineLimit(1)
                Text(track.artist)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            // Trailing columns, each fixed so every row lines up:
            // plays · heart · duration.
            if let plays = track.plays {
                Text(plays)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(minWidth: 78, alignment: .trailing)
            }

            // Like: appears on hover, stays visible once liked. The slot is
            // always reserved so the columns never shift.
            ZStack {
                if hovering || isLiked {
                    Button {
                        Task { await likes.toggle(track) }
                    } label: {
                        Image(systemName: isLiked ? "heart.fill" : "heart")
                            .font(.system(size: 13))
                            .foregroundStyle(isLiked ? AnyShapeStyle(Velvet.accent) : AnyShapeStyle(.secondary))
                    }
                    .buttonStyle(.plain)
                    .help(isLiked ? "Remove from Liked Songs" : "Add to Liked Songs")
                }
            }
            .frame(width: 22)

            // ALWAYS reserved, even when the duration is unknown — hiding it
            // per-row let that row's heart drift out of the shared column.
            Text(track.durationText)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 44, alignment: .trailing)

            // Remove slot exists only on surfaces that pass onRemove, so
            // other lists keep their column layout untouched.
            if let onRemove {
                ZStack {
                    if hovering {
                        Button(action: onRemove) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .help("Remove from Queue")
                    }
                }
                .frame(width: 22)
            }
        }
        .opacity(dimmed ? 0.55 : 1)
        .padding(.horizontal, 22)
        .padding(.vertical, 9)
        .background(hovering ? Velvet.rowHover : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: onPlay)
        .onTapGesture(perform: onPlay)
        .contextMenu { TrackContextMenu(track: track) }
    }
}
