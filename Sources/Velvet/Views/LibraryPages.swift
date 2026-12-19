import SwiftUI
import Observation

// MARK: - Playlists

@MainActor
@Observable
final class PlaylistsModel {
    var items: [BrowseItem] = []
    /// Bumped on sidebar re-tap; pops the stack back to the list.
    var resetPulse = 0
    var isLoading = false
    var error: String?

    func reload() async {
        isLoading = true
        error = nil
        do {
            items = try await YTMusicClient.shared.libraryPlaylists()
            // Warm the list art and every playlist's interior so opening
            // one never shows a spinner.
            ArtworkCache.shared.prefetch(items.map { $0.art(120) })
            // Header-size art too, so the detail page renders from memory.
            ArtworkCache.shared.prefetch(items.map { $0.art(400) })
            let toWarm = items
            Task { await PageCache.shared.warmAlbums(toWarm) }
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }
}

struct PlaylistsView: View {
    var model: PlaylistsModel
    var auth: AuthManager

    var body: some View {
        AuthGated(auth: auth) {
            BrowseNavigationStack(resetPulse: model.resetPulse) {
                Group {
                    if model.items.isEmpty {
                        StateMessage(icon: "music.note.list",
                                     title: model.isLoading ? "Loading…" : "No Playlists",
                                     text: model.isLoading
                                        ? "Opening your playlists."
                                        : "Playlists you save on YouTube Music appear here.",
                                     action: nil)
                    } else {
                        ScrollView(showsIndicators: true) {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                Text("Playlists")
                                    .font(.system(size: 26, weight: .bold))
                                    .padding(.horizontal, 22)
                                    .padding(.top, 30)
                                    .padding(.bottom, 10)
                                ForEach(model.items) { item in
                                    NavigationLink(value: item) {
                                        BrowseItemRow(item: item)
                                    }
                                    .buttonStyle(.plain)
                                    RowDivider()
                                }
                            }
                            .padding(.bottom, 16)
                        }
                    }
                }
            }
            .task { if model.items.isEmpty { await model.reload() } }
        }
    }
}

// MARK: - History

@MainActor
@Observable
final class HistoryModel {
    var sections: [(title: String, tracks: [Track])] = []
    var isLoading = false
    var error: String?

    func reload() async {
        isLoading = true
        error = nil
        do {
            sections = try await YTMusicClient.shared.history()
            ArtworkCache.shared.prefetch(sections.flatMap(\.tracks).prefix(80).map { $0.art(96) })
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }
}

struct HistoryView: View {
    var model: HistoryModel
    var auth: AuthManager

    var body: some View {
        AuthGated(auth: auth) { historyContent }
    }

    @ViewBuilder
    private var historyContent: some View {
        if model.sections.isEmpty {
            StateMessage(icon: "clock.arrow.circlepath",
                         title: model.isLoading ? "Loading…" : "No History",
                         text: model.isLoading
                            ? "Opening your listening history."
                            : "Songs you play show up here.",
                         action: nil)
                .task { if model.sections.isEmpty { await model.reload() } }
        } else {
            ScrollView(showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Text("History")
                        .font(.system(size: 26, weight: .bold))
                        .padding(.horizontal, 22)
                        .padding(.top, 30)
                        .padding(.bottom, 4)
                    ForEach(Array(model.sections.enumerated()), id: \.offset) { _, section in
                        Text(section.title)
                            .font(.system(size: 17, weight: .bold))
                            .padding(.horizontal, 22)
                            .padding(.top, 18)
                            .padding(.bottom, 6)
                        ForEach(Array(section.tracks.enumerated()), id: \.element.id) { i, t in
                            TrackRow(track: t, number: i + 1) {
                                PlayerService.shared.play(tracks: section.tracks, at: i)
                            }
                            if i < section.tracks.count - 1 {
                                RowDivider()
                            }
                        }
                    }
                }
                .padding(.bottom, 16)
            }
            .task { await model.reload() }
        }
    }
}

// MARK: - Queue

struct QueueView: View {
    @State private var player = PlayerService.shared

    /// Last few played rows shown inline — hiding history entirely made
    /// click-to-jump read as deletion.
    private var historyPositions: [Int] {
        let start = max(0, player.index - 3)
        return start < player.index ? Array(start..<player.index) : []
    }

    /// Absolute queue positions after the cursor: the contiguous
    /// hand-queued run, then everything else.
    private var manualPositions: [Int] {
        var out: [Int] = []
        var p = player.index + 1
        while player.sources.indices.contains(p), player.sources[p] == .manual {
            out.append(p); p += 1
        }
        return out
    }

    private var upNextPositions: [Int] {
        let start = player.index + 1 + manualPositions.count
        guard start < player.queue.count else { return [] }
        return Array(start..<player.queue.count)
    }

    private var hasUpcoming: Bool { player.index + 1 < player.queue.count }

    var body: some View {
        if player.queue.isEmpty || player.current == nil {
            StateMessage(icon: "list.bullet",
                         title: "Queue is empty",
                         text: "Play something and the up-next list shows here.",
                         action: nil)
        } else {
            List {
                header
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
                if !historyPositions.isEmpty {
                    sectionTitle("Recently Played")
                    ForEach(historyPositions, id: \.self) { pos in
                        if player.queue.indices.contains(pos) {
                            TrackRow(track: player.queue[pos], number: nil,
                                     onPlay: { player.jump(to: pos) },
                                     dimmed: true)
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets())
                        }
                    }
                }
                sectionTitle("Now Playing")
                if player.queue.indices.contains(player.index) {
                    TrackRow(track: player.queue[player.index], number: nil,
                             onPlay: { player.togglePlay() },
                             onRemove: hasUpcoming ? { player.removeCurrentAndAdvance() } : nil)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets())
                }
                if !manualPositions.isEmpty {
                    sectionTitle("Next in Queue")
                    movableRows(manualPositions)
                }
                if !upNextPositions.isEmpty {
                    sectionTitle("Up Next")
                    movableRows(upNextPositions)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    /// Draggable upcoming rows; onMove offsets are section-local, so
    /// translate to absolute queue positions for the engine.
    @ViewBuilder
    private func movableRows(_ positions: [Int]) -> some View {
        ForEach(positions, id: \.self) { pos in
            if player.queue.indices.contains(pos) {
                TrackRow(track: player.queue[pos], number: nil,
                         onPlay: { player.jump(to: pos) },
                         onRemove: { player.removeUpcoming(at: pos) },
                         dimmed: player.sources.indices.contains(pos)
                             && player.sources[pos] == .autoplay)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
            }
        }
        .onMove { from, to in
            guard let local = from.first, let base = positions.first else { return }
            player.moveUpcoming(from: positions[local], to: base + to)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Queue")
                    .font(.system(size: 26, weight: .bold))
                let upcoming = max(player.queue.count - player.index - 1, 0)
                Text("\(upcoming) upcoming")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Clear Queue") {
                let removed = player.clearUpcoming()
                guard !removed.isEmpty else { return }
                ToastCenter.shared.show(
                    "Cleared \(removed.count) song\(removed.count == 1 ? "" : "s")",
                    actionLabel: "Undo") {
                        PlayerService.shared.restoreUpcoming(removed)
                    }
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Velvet.accent)
        }
        .padding(.horizontal, 22)
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 4)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets())
    }
}
