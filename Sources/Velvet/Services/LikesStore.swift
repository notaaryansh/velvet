import Foundation
import Observation

/// Which songs the signed-in account has liked, shared across every heart
/// in the app. Four layers, each covering the gaps of the one before:
///
/// 1. Disk snapshot: the library persists across launches, so hearts are
///    right at first render, even offline — no seeding race.
/// 2. Progressive seeding: the streaming liked-songs fetch updates the
///    store page by page, then completely.
/// 3. Normalized matching: YTM serves the same song under different video
///    ids, so "title|artist" keys (stripped of remaster/feat. noise) catch
///    liked songs played from anywhere.
/// 4. Verified overrides: the watch-next endpoint carries the account's
///    actual like state for a video id; verified answers beat everything.
@MainActor
@Observable
final class LikesStore {
    static let shared = LikesStore()

    private struct Entry: Codable {
        let id: String
        let title: String
        let artist: String
    }

    private struct Snapshot: Codable {
        var entries: [Entry]
        var overrides: [String: Bool]
    }

    /// Liked library rows by video id.
    private var entries: [String: Entry] = [:]
    /// Normalized "title|artist" key → ids liked under that key.
    private var pairIndex: [String: Set<String>] = [:]
    /// Per-id verified truth (user toggles + API checks); beats matching.
    private var overrides: [String: Bool] = [:]
    @ObservationIgnored private var verifying: Set<String> = []

    private var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Velvet", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("likes.json")
    }

    private init() { load() }

    // MARK: - Matching

    /// Regexes compiled once — pairKey runs on seeding and heart renders,
    /// and `replacingOccurrences(options: .regularExpression)` recompiles
    /// its pattern on every call.
    private static let qualifiers = try! NSRegularExpression(pattern: #"[\(\[][^\)\]]*[\)\]]"#)
    private static let featTail = try! NSRegularExpression(pattern: #"\b(feat|ft)\.?\s.*$"#)
    private static let punctuation = try! NSRegularExpression(pattern: #"[^\p{L}\p{N}\s]"#)

    /// Normalize hard: lowercase, drop (…)/[…] qualifiers (remasters, live
    /// takes), cut feat./ft. tails, strip punctuation, collapse spaces.
    /// Artist reduces to the primary credit before any join.
    static func pairKey(title: String, artist: String) -> String {
        func clean(_ s: String) -> String {
            var t = s.lowercased()
            for re in [qualifiers, featTail, punctuation] {
                t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t),
                                                withTemplate: " ")
            }
            return t.split(separator: " ").joined(separator: " ")
        }
        return clean(title) + "|" + clean(primaryArtistCredit(artist))
    }

    private static func pairKey(_ track: Track) -> String {
        pairKey(title: track.title, artist: track.artist)
    }

    func isLiked(_ id: String) -> Bool {
        overrides[id] ?? (entries[id] != nil)
    }

    func isLiked(_ track: Track) -> Bool {
        if let verified = overrides[track.id] { return verified }
        if entries[track.id] != nil { return true }
        return pairIndex[Self.pairKey(track)] != nil
    }

    // MARK: - Seeding

    /// Merge a (possibly partial) liked-songs page in. Partial pages only
    /// ADD — already-known ids are skipped without recomputing their keys,
    /// and nothing is written to disk. A `complete` list replaces the whole
    /// library (dropping unliked leftovers) and persists once.
    func seed(_ tracks: [Track], complete: Bool = false) {
        if complete {
            entries = [:]
            pairIndex = [:]
        }
        for t in tracks where entries[t.id] == nil {
            entries[t.id] = Entry(id: t.id, title: t.title, artist: t.artist)
            pairIndex[Self.pairKey(t), default: []].insert(t.id)
        }
        if complete { save() }
    }

    func reset() {
        entries = [:]
        pairIndex = [:]
        overrides = [:]
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: - Mutations

    func toggle(_ track: Track) async {
        let before = (entries, pairIndex, overrides)
        let nowLiked = !isLiked(track)
        apply(liked: nowLiked, track: track)
        ToastCenter.shared.show(nowLiked ? "Added to" : "Removed from",
                                linkText: "Liked Songs", destination: .liked)
        do {
            try await YTMusicClient.shared.rate(track.id, liked: nowLiked)
        } catch {
            (entries, pairIndex, overrides) = before
            save()
            ToastCenter.shared.show("Couldn't update Liked Songs")
        }
    }

    /// Ask YTM for the account's real like state of this id (one cheap
    /// watch-next call) and cache the answer. Fire-and-forget per track.
    func verify(_ track: Track) {
        let id = track.id
        guard overrides[id] == nil, !verifying.contains(id) else { return }
        verifying.insert(id)
        Task { @MainActor in
            defer { verifying.remove(id) }
            let result = try? await YTMusicClient.shared.likeStatus(id)
            guard let liked = result ?? nil else { return }
            apply(liked: liked, track: track, verifiedOnly: true)
        }
    }

    /// Single-id mutation with incremental index upkeep — a full index
    /// rebuild here ran pairKey over the whole library once per song load.
    private func apply(liked: Bool, track: Track, verifiedOnly: Bool = false) {
        overrides[track.id] = liked
        let key = Self.pairKey(track)
        if liked {
            entries[track.id] = Entry(id: track.id, title: track.title, artist: track.artist)
            pairIndex[key, default: []].insert(track.id)
        } else if !verifiedOnly {
            // Unlike removes every equivalent id liked under the same song,
            // or stale equivalents linger until the next full seed.
            for id in pairIndex[key] ?? [] { entries[id] = nil }
            pairIndex[key] = nil
        } else {
            entries[track.id] = nil
            pairIndex[key]?.remove(track.id)
            if pairIndex[key]?.isEmpty == true { pairIndex[key] = nil }
        }
        save()
    }

    // MARK: - Persistence

    private func save() {
        let snap = Snapshot(entries: Array(entries.values), overrides: overrides)
        if let data = try? JSONEncoder().encode(snap) {
            try? data.write(to: fileURL)
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        entries = Dictionary(uniqueKeysWithValues: snap.entries.map { ($0.id, $0) })
        overrides = snap.overrides
        for e in entries.values {
            pairIndex[Self.pairKey(title: e.title, artist: e.artist), default: []].insert(e.id)
        }
    }
}
