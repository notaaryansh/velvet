import Foundation

/// Minimal InnerTube client for YouTube Music (WEB_REMIX context).
/// Endpoints used: /search, /browse (VLLM = liked songs).
final class YTMusicClient {
    static let shared = YTMusicClient()

    private let base = "https://music.youtube.com/youtubei/v1"
    private let clientVersion = "1.20250101.03.00"

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    enum APIError: LocalizedError {
        case http(Int)
        case badResponse
        var errorDescription: String? {
            switch self {
            case .http(let code): return code == 401 || code == 403
                ? "Session expired — please sign in again."
                : "YouTube Music returned HTTP \(code)."
            case .badResponse: return "Couldn't parse the response from YouTube Music."
            }
        }
    }

    private func request(_ endpoint: String, body: [String: Any],
                         query: [String: String] = [:]) async throws -> JSON {
        var payload = body
        payload["context"] = [
            "client": [
                "clientName": "WEB_REMIX",
                "clientVersion": clientVersion,
                "hl": "en",
                "gl": "US",
            ]
        ]

        var components = URLComponents(string: "\(base)/\(endpoint)")!
        components.queryItems = [URLQueryItem(name: "prettyPrint", value: "false")]
            + query.map { URLQueryItem(name: $0.key, value: $0.value) }
        var req = URLRequest(url: components.url!)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        req.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
        req.setValue(AuthManager.userAgent, forHTTPHeaderField: "User-Agent")

        let auth = await AuthManager.shared.authHeaders()
        for (k, v) in auth { req.setValue(v, forHTTPHeaderField: k) }
        if auth["Authorization"] != nil {
            req.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")
        }

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw APIError.badResponse }
        guard (200..<300).contains(http.statusCode) else { throw APIError.http(http.statusCode) }
        return JSON(data: data)
    }

    // MARK: - Public API

    /// Catalog-wide search across songs, videos and albums ("everywhere"),
    /// not just the Songs shelf. Falls back to the songs filter if empty.
    func search(_ query: String) async throws -> [Track] {
        let plain = try await request("search", body: ["query": query])
        var tracks = Self.parseTracks(plain)
        if tracks.isEmpty {
            // "Songs" filter param (from the ytmusicapi project) as a fallback.
            let songsFilter = "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"
            let filtered = try await request("search", body: ["query": query, "params": songsFilter])
            tracks = Self.parseTracks(filtered)
        }
        return tracks
    }

    /// Filtered search returning playable tracks (songs/videos filters).
    func searchTracks(_ query: String, filter: SearchFilter) async throws -> [Track] {
        var body: [String: Any] = ["query": query]
        if let p = filter.param { body["params"] = p }
        return Self.parseTracks(try await request("search", body: body))
    }

    /// Filtered search returning browsable items (albums/artists/playlists).
    func searchBrowse(_ query: String, filter: SearchFilter) async throws -> [BrowseItem] {
        var body: [String: Any] = ["query": query]
        if let p = filter.param { body["params"] = p }
        return Self.parseBrowseItems(try await request("search", body: body))
    }

    // MARK: - Artist & Album pages

    struct ArtistPage {
        let name: String
        let thumbnail: String?
        let subscribers: String?   // e.g. "1.2M subscribers"
        let topSongs: [Track]
        let sections: [(title: String, items: [BrowseItem])]
    }

    func getArtist(_ browseId: String) async throws -> ArtistPage {
        let json = try await request("browse", body: ["browseId": browseId])
        let header = json.findFirst("musicImmersiveHeaderRenderer")
            ?? json.findFirst("musicVisualHeaderRenderer")
        let name = header?["title"].findFirst("runs")?[0]["text"].string ?? "Artist"
        let thumb = header?.findAll("url").compactMap(\.string).last
        let subscribers = header?.findFirst("subscriberCountText")?.findFirst("runs")?[0]["text"].string
            .map { $0.localizedCaseInsensitiveContains("subscriber") ? $0 : "\($0) subscribers" }

        var topSongs: [Track] = []
        var sections: [(String, [BrowseItem])] = []
        for shelf in json.findAll("musicShelfRenderer") + json.findAll("musicCarouselShelfRenderer") {
            let title = shelf.findFirst("header")?.findFirst("title")?.findFirst("runs")?[0]["text"].string
                ?? shelf.findFirst("title")?.findFirst("runs")?[0]["text"].string ?? ""
            let songs = Self.parseTracks(shelf)
            if !songs.isEmpty, title.localizedCaseInsensitiveContains("song") {
                topSongs = Array(songs.prefix(10))
            } else {
                let items = Self.parseBrowseItems(shelf)
                if !items.isEmpty { sections.append((title.isEmpty ? "More" : title, Array(items.prefix(20)))) }
            }
        }
        return ArtistPage(name: name, thumbnail: thumb, subscribers: subscribers,
                          topSongs: topSongs, sections: sections)
    }

    struct AlbumPage {
        let title: String
        let subtitle: String
        let thumbnail: String?
        let tracks: [Track]
    }

    func getAlbum(_ browseId: String) async throws -> AlbumPage {
        let json = try await request("browse", body: ["browseId": browseId])
        let header = json.findFirst("musicResponsiveHeaderRenderer")
            ?? json.findFirst("musicDetailHeaderRenderer")
        let title = header?["title"].findFirst("runs")?[0]["text"].string ?? "Album"
        let subtitle = header?["straplineTextOne"].findFirst("runs")?[0]["text"].string
            ?? header?["subtitle"].findFirst("runs")?.array.compactMap { $0["text"].string }.joined() ?? ""
        // Only the header's own thumbnail container — a blanket grab picks
        // the owner's avatar (straplineThumbnail) instead of the cover.
        let thumb = header?["thumbnail"].findAll("url").compactMap(\.string).last
            ?? json.findFirst("musicThumbnailRenderer")?.findAll("url").compactMap(\.string).last
        // Album rows lack their own thumbnail; borrow the album art.
        let tracks = Self.parseTracks(json).map {
            Track(id: $0.id, title: $0.title,
                  artist: $0.artist.isEmpty ? subtitle : $0.artist,
                  durationText: $0.durationText, thumbnail: $0.thumbnail ?? thumb,
                  artistId: $0.artistId, albumId: $0.albumId ?? browseId)
        }
        return AlbumPage(title: title, subtitle: subtitle, thumbnail: thumb, tracks: tracks)
    }

    /// Parse list rows / cards that navigate to an artist, album or playlist.
    static func parseBrowseItems(_ json: JSON) -> [BrowseItem] {
        var seen = Set<String>()
        var out: [BrowseItem] = []

        func classify(_ pageType: String?) -> BrowseItem.Kind? {
            switch pageType {
            case "MUSIC_PAGE_TYPE_ARTIST": return .artist
            case "MUSIC_PAGE_TYPE_ALBUM": return .album
            case "MUSIC_PAGE_TYPE_PLAYLIST": return .playlist
            default: return nil
            }
        }

        func add(_ container: JSON, titleRuns: [String], subtitle: String, thumb: String?) {
            // Find the browseEndpoint whose pageType we recognize.
            for ep in container.findAll("browseEndpoint") {
                let pageType = ep.findFirst("pageType")?.string
                guard let kind = classify(pageType),
                      let id = ep["browseId"].string,
                      !seen.contains(id) else { continue }
                guard let title = titleRuns.first, !title.isEmpty else { return }
                seen.insert(id)
                out.append(BrowseItem(id: id, title: title, subtitle: subtitle,
                                      thumbnail: thumb, kind: kind))
                return
            }
        }

        for row in json.findAll("musicResponsiveListItemRenderer") {
            let flex = row["flexColumns"].array
            let titleRuns = flex.first?["musicResponsiveListItemFlexColumnRenderer"]["text"]["runs"]
                .array.compactMap { $0["text"].string } ?? []
            let subRuns = flex.count > 1
                ? flex[1]["musicResponsiveListItemFlexColumnRenderer"]["text"]["runs"]
                    .array.compactMap { $0["text"].string } : []
            let subtitle = subRuns.joined()
            let thumb = row["thumbnail"].findAll("url").compactMap(\.string).last
            add(row, titleRuns: titleRuns, subtitle: subtitle, thumb: thumb)
        }
        for card in json.findAll("musicTwoRowItemRenderer") {
            let titleRuns = card["title"].findFirst("runs")?.array.compactMap { $0["text"].string } ?? []
            let subtitle = card["subtitle"].findFirst("runs")?.array
                .compactMap { $0["text"].string }.joined() ?? ""
            let thumb = card["thumbnailRenderer"].findAll("url").compactMap(\.string).last
            add(card, titleRuns: titleRuns, subtitle: subtitle, thumb: thumb)
        }
        return out
    }

    /// The signed-in account's playlists. Requires auth.
    func libraryPlaylists() async throws -> [BrowseItem] {
        let json = try await request("browse", body: ["browseId": "FEmusic_liked_playlists"])
        // Skip the auto "Liked Music" playlist (it has its own sidebar entry)
        // and the "New playlist" tile (no real browse target).
        return Self.parseBrowseItems(json).filter {
            $0.kind == .playlist && $0.id != "VLLM" && $0.id != "VLSE"
        }
    }

    /// The signed-in account's listening history as dated sections
    /// ("Today", "Yesterday", …). Requires auth.
    func history() async throws -> [(title: String, tracks: [Track])] {
        let json = try await request("browse", body: ["browseId": "FEmusic_history"])
        var sections: [(String, [Track])] = []
        for shelf in json.findAll("musicShelfRenderer") {
            let title = shelf.findFirst("title")?.findFirst("runs")?[0]["text"].string ?? "History"
            let tracks = Self.parseTracks(shelf)
            if !tracks.isEmpty { sections.append((title, tracks)) }
        }
        return sections
    }

    /// YTM's watch-next / autoplay queue for a song — the same suggestions
    /// the official client keeps playing after a track ends.
    func related(_ videoId: String) async throws -> [Track] {
        let json = try await request("next", body: ["videoId": videoId])
        var seen = Set<String>()
        var out: [Track] = []
        for item in json.findAll("playlistPanelVideoRenderer") {
            guard let id = item["videoId"].string, seen.insert(id).inserted,
                  let title = item["title"].findFirst("runs")?[0]["text"].string else { continue }
            let artist = item["shortBylineText"].findFirst("runs")?[0]["text"].string ?? ""
            let length = item["lengthText"].findFirst("runs")?[0]["text"].string ?? ""
            let thumb = item["thumbnail"].findAll("url").compactMap(\.string).last
            let ids = Self.browseIds(item)
            out.append(Track(id: id, title: title, artist: artist,
                             durationText: length, thumbnail: thumb,
                             artistId: ids.artist, albumId: ids.album))
        }
        return out
    }

    /// Metadata for a single video id, via the watch-next endpoint — its
    /// panel lists the video itself among the first rows.
    func resolveTrack(_ videoId: String) async throws -> Track? {
        let json = try await request("next", body: ["videoId": videoId])
        for item in json.findAll("playlistPanelVideoRenderer") {
            guard item["videoId"].string == videoId,
                  let title = item["title"].findFirst("runs")?[0]["text"].string else { continue }
            let artist = item["shortBylineText"].findFirst("runs")?[0]["text"].string ?? ""
            let length = item["lengthText"].findFirst("runs")?[0]["text"].string ?? ""
            let thumb = item["thumbnail"].findAll("url").compactMap(\.string).last
            let ids = Self.browseIds(item)
            return Track(id: videoId, title: title, artist: artist,
                         durationText: length, thumbnail: thumb,
                         artistId: ids.artist, albumId: ids.album)
        }
        return nil
    }

    /// Account's like state for a video id, from the watch-next panel. The
    /// endpoint names the button's ACTION, so invert: "INDIFFERENT" = liked.
    func likeStatus(_ videoId: String) async throws -> Bool? {
        let json = try await request("next", body: ["videoId": videoId])
        for item in json.findAll("playlistPanelVideoRenderer")
        where item["videoId"].string == videoId {
            for toggle in item.findAll("toggleMenuServiceItemRenderer") {
                guard toggle.findFirst("defaultIcon")?["iconType"].string == "LIKE",
                      let status = toggle.findFirst("likeEndpoint")?["status"].string
                else { continue }
                return status == "INDIFFERENT"
            }
            if let direct = item.findFirst("likeButtonRenderer")?["likeStatus"].string {
                return direct == "LIKE"
            }
        }
        return nil
    }

    /// Add a song to one of the account's playlists. Edit endpoints take
    /// the bare playlist id — the browse "VL" prefix must be stripped.
    func addToPlaylist(videoId: String, playlistId: String) async throws {
        let bare = playlistId.hasPrefix("VL") ? String(playlistId.dropFirst(2)) : playlistId
        let json = try await request("browse/edit_playlist", body: [
            "playlistId": bare,
            "actions": [["action": "ACTION_ADD_VIDEO", "addedVideoId": videoId]],
        ])
        guard json.findFirst("status")?.string == "STATUS_SUCCEEDED" else {
            throw APIError.badResponse
        }
    }

    /// Create a private playlist; returns its id (bare, no VL prefix).
    func createPlaylist(title: String) async throws -> String {
        let json = try await request("playlist/create", body: [
            "title": title,
            "privacyStatus": "PRIVATE",
        ])
        guard let id = json.findFirst("playlistId")?.string else {
            throw APIError.badResponse
        }
        return id
    }

    /// Like / unlike a song in the signed-in account's library.
    func rate(_ videoId: String, liked: Bool) async throws {
        _ = try await request(liked ? "like/like" : "like/removelike",
                              body: ["target": ["videoId": videoId]])
    }

    /// Live autocomplete suggestions for the query-in-progress.
    func searchSuggestions(_ input: String) async throws -> [String] {
        guard input.count >= 2 else { return [] }
        let json = try await request("music/get_search_suggestions", body: ["input": input])
        var out: [String] = []
        var seen = Set<String>()
        for s in json.findAll("searchSuggestionRenderer") {
            let runs = s["suggestion"]["runs"].array.compactMap { $0["text"].string }
            let text = runs.joined()
            if !text.isEmpty, seen.insert(text).inserted { out.append(text) }
        }
        return out
    }

    /// Signed-in account's display name, handle, and avatar URL.
    func accountInfo() async throws -> (name: String?, handle: String?, photo: URL?) {
        let json = try await request("account/account_menu", body: [:])
        let name = json.findFirst("accountName")?.findFirst("runs")?[0]["text"].string
            ?? json.findFirst("accountName")?["simpleText"].string
        let handle = json.findFirst("channelHandle")?.findFirst("runs")?[0]["text"].string
            ?? json.findFirst("channelHandle")?["simpleText"].string
        let photoStr = json.findFirst("accountPhoto")?.findAll("url").compactMap(\.string).last
        return (name, handle, photoStr.flatMap { URL(string: $0) })
    }

    /// YouTube Music home feed as titled shelves.
    func home() async throws -> [HomeSection] {
        try await browseSections("FEmusic_home")
    }

    /// Global charts (top songs / videos / artists).
    func charts() async throws -> [HomeSection] {
        try await browseSections("FEmusic_charts")
    }

    /// New albums and singles.
    func newReleases() async throws -> [HomeSection] {
        try await browseSections("FEmusic_new_releases")
    }

    /// A browse page as titled shelves: playable cards become .tracks,
    /// album/playlist/artist cards become navigable .items.
    func browseSections(_ browseId: String) async throws -> [HomeSection] {
        let json = try await request("browse", body: ["browseId": browseId])
        var sections: [HomeSection] = []
        for shelf in json.findAll("musicCarouselShelfRenderer") + json.findAll("musicShelfRenderer") {
            let title = shelf.findFirst("header")?.findFirst("title")?
                .findFirst("runs")?[0]["text"].string
                ?? shelf.findFirst("title")?.findFirst("runs")?[0]["text"].string
                ?? "For You"
            // Home shelves are card-based (musicTwoRowItemRenderer); cards
            // with a videoId are playable, the rest navigate somewhere.
            var tracks = Self.parseCards(shelf)
            if tracks.isEmpty { tracks = Self.parseTracks(shelf) }
            if tracks.count >= 2 {
                sections.append(.tracks(title: title, tracks: Array(tracks.prefix(20))))
            } else {
                let items = Self.parseBrowseItems(shelf)
                if items.count >= 2 {
                    sections.append(.items(title: title, items: Array(items.prefix(20))))
                }
            }
        }
        // De-dupe identical section titles, keep first.
        var seen = Set<String>()
        return sections.filter { seen.insert($0.title).inserted }
    }

    /// Liked Songs via continuation paging (~100 rows per page). `onPage`
    /// gets the cumulative list per page so newest likes render immediately.
    func likedSongs(onPage: (@MainActor ([Track]) -> Void)? = nil) async throws -> [Track] {
        var json = try await request("browse", body: ["browseId": "VLLM"])
        var tracks = Self.parseTracks(json)
        var seen = Set(tracks.map(\.id))
        if let onPage { await onPage(tracks) }
        var pages = 0
        while let token = Self.continuationToken(json), pages < 50 {
            pages += 1
            json = try await request("browse", body: ["continuation": token],
                                     query: ["ctoken": token, "continuation": token, "type": "next"])
            let more = Self.parseTracks(json).filter { seen.insert($0.id).inserted }
            if more.isEmpty { break }
            tracks += more
            if let onPage { await onPage(tracks) }
        }
        return tracks
    }

    /// Continuation token for the next page of a browse response, covering
    /// both the legacy and current InnerTube shapes.
    static func continuationToken(_ json: JSON) -> String? {
        json.findFirst("nextContinuationData")?["continuation"].string
            ?? json.findFirst("continuationCommand")?["token"].string
    }

    // MARK: - Parsing

    /// Both search shelves and playlist shelves render tracks as
    /// musicResponsiveListItemRenderer — parse them uniformly.
    static func parseTracks(_ json: JSON) -> [Track] {
        var seen = Set<String>()
        var tracks: [Track] = []

        for item in json.findAll("musicResponsiveListItemRenderer") {
            guard let track = parseItem(item), !seen.contains(track.id) else { continue }
            seen.insert(track.id)
            tracks.append(track)
        }
        return tracks
    }

    /// Parse card-style home items (musicTwoRowItemRenderer). Keeps only
    /// cards with a playable watchEndpoint videoId (skips albums/playlists).
    static func parseCards(_ json: JSON) -> [Track] {
        var seen = Set<String>()
        var tracks: [Track] = []
        for card in json.findAll("musicTwoRowItemRenderer") {
            guard let id = card.findFirst("watchEndpoint")?["videoId"].string,
                  !seen.contains(id) else { continue }
            let runs = card["title"].findFirst("runs")?.array.compactMap { $0["text"].string } ?? []
            guard let title = runs.first, !title.isEmpty else { continue }
            let subtitle = card["subtitle"].findFirst("runs")?.array
                .compactMap { $0["text"].string }.joined() ?? ""
            let artist = subtitle.components(separatedBy: " • ").first ?? subtitle
            let thumb = card["thumbnailRenderer"].findAll("url").compactMap(\.string).last
                ?? card.findAll("url").compactMap(\.string).last
            seen.insert(id)
            let ids = browseIds(card)
            tracks.append(Track(id: id, title: title, artist: artist,
                                durationText: "", thumbnail: thumb,
                                artistId: ids.artist, albumId: ids.album))
        }
        return tracks
    }

    /// Compiled once — `range(of:options:.regularExpression)` recompiles
    /// its pattern on every call, and these run per track per page.
    private static let durationRe = try! NSRegularExpression(pattern: #"^\d+:\d{2}(:\d{2})?$"#)
    private static let playsRe = try! NSRegularExpression(
        pattern: #"^[\d.,]+[KMB]?\s+plays$"#, options: .caseInsensitive)

    private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// First artist/album browse ids anywhere in a renderer's endpoints.
    private static func browseIds(_ item: JSON) -> (artist: String?, album: String?) {
        var artist: String?
        var album: String?
        for ep in item.findAll("browseEndpoint") {
            guard let id = ep["browseId"].string else { continue }
            switch ep.findFirst("pageType")?.string {
            case "MUSIC_PAGE_TYPE_ARTIST": if artist == nil { artist = id }
            case "MUSIC_PAGE_TYPE_ALBUM": if album == nil { album = id }
            default: break
            }
        }
        return (artist, album)
    }

    private static func parseItem(_ item: JSON) -> Track? {
        // videoId: prefer the direct playlistItemData, fall back to any
        // watchEndpoint buried in the overlay.
        var videoId = item["playlistItemData"]["videoId"].string
        if videoId == nil {
            videoId = item["overlay"].findFirst("videoId")?.string
                ?? item.findFirst("watchEndpoint")?["videoId"].string
        }
        guard let id = videoId else { return nil }

        let flex = item["flexColumns"].array
        func runs(_ col: Int) -> [String] {
            flex[safe: col]?["musicResponsiveListItemFlexColumnRenderer"]["text"]["runs"]
                .array.compactMap { $0["text"].string } ?? []
        }

        guard let title = runs(0).first, !title.isEmpty else { return nil }

        // Column 1 runs look like: Artist • Album • 3:45 (separators are their own runs)
        let meta = runs(1)
        let parts = meta.joined().components(separatedBy: " • ")
        let artist = parts.first ?? ""

        // Duration: fixedColumns (playlists) or the last mm:ss-looking run.
        var duration = item["fixedColumns"][0]["musicResponsiveListItemFixedColumnRenderer"]["text"]["runs"][0]["text"].string
        if duration == nil {
            duration = parts.reversed().first { Self.matches(Self.durationRe, $0) }
        }

        let thumb = item["thumbnail"].findAll("url").compactMap(\.string).last

        // Play count, when the shelf provides one ("4.2M plays" — its own
        // flex column on artist pages, or a segment of the meta column).
        var plays: String?
        for col in flex.indices {
            let joined = runs(col).joined()
            if Self.matches(Self.playsRe, joined) { plays = joined; break }
        }
        if plays == nil {
            plays = parts.first { Self.matches(Self.playsRe, $0) }
        }

        let ids = browseIds(item)
        return Track(id: id,
                     title: title,
                     artist: artist,
                     durationText: duration ?? "",
                     thumbnail: thumb,
                     plays: plays,
                     artistId: ids.artist,
                     albumId: ids.album)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
