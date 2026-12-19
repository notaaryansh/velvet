import Foundation
import WebKit
import QStream
import Observation
import SwiftUI

/// Singleton playback engine: one hidden WKWebView loads
/// music.youtube.com/watch?v=… and plays through WebKit (DRM-capable).
/// An injected observer script streams state back over the EventBus;
/// Velvet's own queue is the source of truth — if YouTube auto-advances
/// on its own, we immediately steer back to our queue.
@MainActor
@Observable
final class PlayerService: NSObject {
    static let shared = PlayerService()

    // Observable playback state
    var current: Track?
    var queue: [Track] = []
    var index: Int = 0
    var isPlaying = false
    /// True from pressing play until audio actually starts — drives the
    /// spinner in the transport.
    var isBuffering = false
    var adPlaying = false
    /// When the page's ad markers first appeared; nil while absent.
    @ObservationIgnored private var adMarkerSince: Date?
    var progress: Double = 0
    var duration: Double = 0
    var volume: Double = 1.0
    var shuffleEnabled = false
    /// The focused now-playing view, opened from the player bar.
    var showNowPlaying = false
    var lastTickAt: Date = .distantPast
    /// How each queue slot got here (context / manual / autoplay), kept in
    /// lockstep with `queue`. The Queue page sections and the insert
    /// positions both derive from it.
    var sources: [QueueSource] = []
    @ObservationIgnored private var unshuffledQueue: [Track] = []
    @ObservationIgnored private var unshuffledSources: [QueueSource] = []
    /// Latched while an end-of-song advance is in flight: ended ticks keep
    /// arriving every 500ms during the async suggestions fetch, and without
    /// the latch next() ran once per tick, racing the queue index away from
    /// the playing video (frozen playhead).
    @ObservationIgnored private var advancing = false
    /// True once ticks showed real playback inside the last ~8s of the
    /// track — the trustworthy "this song genuinely reached its end"
    /// signal, immune to manual seeking (unlike wall-clock heuristics).
    @ObservationIgnored private var nearEndObserved = false
    @ObservationIgnored private var loggedMismatch = false
    /// Set on wake from sleep: the next id mismatch adopts what's playing
    /// (with real metadata) instead of steering back to a stale track.
    @ObservationIgnored private var adoptReality = false

    /// Debug trace for playback decisions (tail -f /tmp/velvet-player.log).
    /// Dev builds only: release must not do per-tick file I/O or leave
    /// listening history in a world-readable temp file.
    private func plog(_ msg: String) {
        #if DEBUG
        let line = "\(Date()) \(msg)\n"
        if let h = FileHandle(forWritingAtPath: "/tmp/velvet-player.log") {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile()
        } else {
            try? line.write(toFile: "/tmp/velvet-player.log", atomically: true, encoding: .utf8)
        }
        #endif
    }
    /// True after the user explicitly paused; the auto-start nudges must
    /// never override this, only an explicit play clears it.
    @ObservationIgnored private var userPaused = false

    @ObservationIgnored private var webView: WKWebView?
    @ObservationIgnored private var lastLoadAt: Date = .distantPast
    @ObservationIgnored private var lastReassertAt: Date = .distantPast
    @ObservationIgnored private var reassertCount = 0
    @ObservationIgnored private var subscriptions: [AnySubscription] = []

    private override init() {
        super.init()
        // Reactive pipeline: raw bridge ticks -> throttled stream -> state.
        Task { [weak self] in
            let throttled = await EventBus.shared.ticks
                .throttle(for: .milliseconds(250))
            let sub = await throttled.subscribe { tick in
                await MainActor.run { PlayerService.shared.handle(tick) }
            }
            self?.subscriptions.append(sub)
        }
        // After a real sign-in, reload the player shell so playback
        // uses the signed-in session (library, premium, no false anon state).
        Task { [weak self] in
            let authStream = await EventBus.shared.events
                .compactMap { event -> Bool? in
                    if case .authChanged(let v) = event { return v } else { return nil }
                }
            let sub = await authStream.subscribe { loggedIn in
                await MainActor.run {
                    let service = PlayerService.shared
                    if loggedIn, service.current == nil {
                        service.webViewReloadHome()
                    }
                }
            }
            self?.subscriptions.append(sub)
        }
        // Post-sleep the page has usually moved on; reconcile on wake.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in PlayerService.shared.handleWake() }
        }
    }

    func webViewReloadHome() {
        webView?.load(URLRequest(url: URL(string: "https://music.youtube.com")!))
    }

    /// Smoothly interpolated progress for fluid UI between sparse ticks.
    var liveProgress: Double {
        guard isPlaying, duration > 0 else { return progress }
        return min(progress + Date().timeIntervalSince(lastTickAt), duration)
    }

    var hasPrevious: Bool { index > 0 }

    // MARK: - WebView lifecycle

    func ensureWebView() -> WKWebView {
        if let webView { return webView }
        NowPlayingBridge.shared.configure()

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.mediaTypesRequiringUserActionForPlayback = []

        // Neuter the page's Media Session API before any site script runs:
        // WebKit would otherwise register its own Now Playing entry for the
        // hidden player, duplicating Velvet's native one.
        let sessionStub = WKUserScript(source: Self.mediaSessionStubJS,
                                       injectionTime: .atDocumentStart,
                                       forMainFrameOnly: false)
        config.userContentController.addUserScript(sessionStub)
        // Belt and braces: WebKit's private switch for system Now Playing
        // registration, when this build of WebKit has it.
        if config.preferences.responds(to: Selector(("_setNowPlayingEnabled:"))) {
            config.preferences.setValue(false, forKey: "nowPlayingEnabled")
        }

        let script = WKUserScript(source: Self.observerJS,
                                  injectionTime: .atDocumentEnd,
                                  forMainFrameOnly: true)
        config.userContentController.addUserScript(script)
        config.userContentController.add(BridgeHandler(), name: "velvet")

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.customUserAgent = AuthManager.userAgent
        wv.navigationDelegate = self
        webView = wv

        // Warm the shell so first playback starts fast and cookies stay fresh.
        wv.load(URLRequest(url: URL(string: "https://music.youtube.com")!))
        return wv
    }

    // MARK: - Controls

    func play(tracks: [Track], at i: Int) {
        guard tracks.indices.contains(i) else { return }
        // Browsing is open; listening needs the account.
        guard AuthManager.shared.isLoggedIn else {
            AuthManager.shared.showLogin = true
            return
        }
        queue = tracks
        sources = Array(repeating: .context, count: tracks.count)
        index = i
        if shuffleEnabled { applyShuffle() }
        RecentsStore.shared.record(queue[index])
        load(queue[index])
    }

    // MARK: - Queue editing

    /// Hand-queue a song to play immediately after the current one.
    func playNext(_ track: Track) {
        guard current != nil, !queue.isEmpty else {
            play(tracks: [track], at: 0)
            return
        }
        insertManual(track, at: index + 1)
    }

    /// Hand-queue a song after the other hand-queued ones — ahead of the
    /// context remainder and any autoplay tail, never buried behind it.
    func addToQueue(_ track: Track) {
        guard current != nil, !queue.isEmpty else {
            play(tracks: [track], at: 0)
            return
        }
        insertManual(track, at: index + 1 + manualRunLength)
    }

    /// Length of the contiguous hand-queued run right after the cursor.
    private var manualRunLength: Int {
        var n = 0
        while sources.indices.contains(index + 1 + n), sources[index + 1 + n] == .manual {
            n += 1
        }
        return n
    }

    /// All v1 edits land strictly AFTER the cursor, so `index`, `current`,
    /// and the tick machinery stay untouched by construction.
    private func insertManual(_ track: Track, at pos: Int) {
        let p = min(max(pos, index + 1), queue.count)
        queue.insert(track, at: p)
        sources.insert(.manual, at: p)
        if !unshuffledQueue.isEmpty, queue.indices.contains(index) {
            // Keep the mirror playable: slot the song right after the
            // current track's position in the original order.
            let anchor = unshuffledQueue.firstIndex(of: queue[index])
                .map { $0 + 1 } ?? unshuffledQueue.count
            unshuffledQueue.insert(track, at: min(anchor, unshuffledQueue.count))
            unshuffledSources.insert(.manual, at: min(anchor, unshuffledSources.count))
        }
    }

    /// Remove an upcoming slot — strictly after the cursor; the playing
    /// row is never removable (skip exists for that).
    func removeUpcoming(at pos: Int) {
        guard pos > index, queue.indices.contains(pos) else { return }
        let removed = queue.remove(at: pos)
        sources.remove(at: pos)
        if let m = unshuffledQueue.firstIndex(of: removed) {
            unshuffledQueue.remove(at: m)
            if unshuffledSources.indices.contains(m) { unshuffledSources.remove(at: m) }
        }
    }

    /// Remove the PLAYING row and advance to the next upcoming track.
    /// Only legal while something comes after it — the UI never offers
    /// this on a final track, so a misclick can't silence the app.
    func removeCurrentAndAdvance() {
        guard queue.indices.contains(index), index + 1 < queue.count else { return }
        let removed = queue.remove(at: index)
        if sources.indices.contains(index) { sources.remove(at: index) }
        if let m = unshuffledQueue.firstIndex(of: removed) {
            unshuffledQueue.remove(at: m)
            if unshuffledSources.indices.contains(m) { unshuffledSources.remove(at: m) }
        }
        // index now points at what was the next track.
        RecentsStore.shared.record(queue[index])
        load(queue[index])
    }

    /// Jump the cursor to any slot (history or upcoming) without
    /// rebuilding the queue — skipped-over rows keep their place.
    func jump(to pos: Int) {
        guard queue.indices.contains(pos), pos != index else { return }
        index = pos
        RecentsStore.shared.record(queue[index])
        load(queue[index])
    }

    /// Reorder an upcoming slot (both positions strictly after the
    /// cursor). Reordering abandons the unshuffled mirror: restoring
    /// pre-shuffle order after a hand reorder has no meaningful answer.
    func moveUpcoming(from: Int, to: Int) {
        guard from > index, to > index,
              queue.indices.contains(from),
              to <= queue.count, from != to else { return }
        let track = queue.remove(at: from)
        let source = sources.indices.contains(from) ? sources.remove(at: from) : .context
        let dest = min(to > from ? to - 1 : to, queue.count)
        queue.insert(track, at: dest)
        sources.insert(source, at: min(dest, sources.count))
        unshuffledQueue = []
        unshuffledSources = []
    }

    /// Stop playback entirely: pause the page, clear the current track
    /// and the system Now Playing entry. The web view stays warm.
    func stop() {
        eval("window.__velvetPaused = true; var p = document.getElementById('movie_player'); if (p && p.pauseVideo) { p.pauseVideo(); } else { document.querySelector('video')?.pause(); }")
        userPaused = true
        current = nil
        isPlaying = false
        isBuffering = false
        adPlaying = false
        progress = 0
        duration = 0
        advancing = false
        nearEndObserved = false
        NowPlayingBridge.shared.update(track: nil, isPlaying: false, position: 0, duration: 0)
    }

    /// Remove everything after the cursor. Returns the removed slice so
    /// the caller can offer Undo.
    func clearUpcoming() -> [(track: Track, source: QueueSource)] {
        guard index + 1 < queue.count else { return [] }
        let removed = Array(zip(queue[(index + 1)...], sources[(index + 1)...]))
            .map { (track: $0.0, source: $0.1) }
        queue.removeSubrange((index + 1)...)
        sources.removeSubrange((index + 1)...)
        unshuffledQueue = []
        unshuffledSources = []
        return removed
    }

    func restoreUpcoming(_ items: [(track: Track, source: QueueSource)]) {
        queue.append(contentsOf: items.map(\.track))
        sources.append(contentsOf: items.map(\.source))
    }

    /// Shuffle on: current track leads, the rest of the queue randomized.
    /// Shuffle off: the original order returns, cursor back on the current.
    func toggleShuffle() {
        shuffleEnabled.toggle()
        guard !queue.isEmpty else { return }
        if shuffleEnabled {
            applyShuffle()
        } else if !unshuffledQueue.isEmpty {
            let playing = queue[index]
            queue = unshuffledQueue
            sources = unshuffledSources.count == unshuffledQueue.count
                ? unshuffledSources
                : Array(repeating: .context, count: unshuffledQueue.count)
            index = queue.firstIndex(of: playing) ?? 0
        }
    }

    private func applyShuffle() {
        unshuffledQueue = queue
        unshuffledSources = sources
        let playing = queue[index]
        let playingSource = sources.indices.contains(index) ? sources[index] : .context
        var rest = Array(zip(queue, sources))
        rest.remove(at: index)
        // Hand-queued songs keep their order, pinned right after the
        // current track; only the context/autoplay remainder shuffles.
        // (Shuffle destroying the manual queue is the single most
        // complained-about queue bug in other players.)
        let manual = rest.filter { $0.1 == .manual }
        let others = rest.filter { $0.1 != .manual }.shuffled()
        let combined = [(playing, playingSource)] + manual + others
        queue = combined.map(\.0)
        sources = combined.map(\.1)
        index = 0
    }

    func togglePlay() {
        guard current != nil else { return }
        if isPlaying {
            userPaused = true
            isBuffering = false
            eval("window.__velvetPaused = true; var p = document.getElementById('movie_player'); if (p && p.pauseVideo) { p.pauseVideo(); } else { document.querySelector('video')?.pause(); }")
        } else {
            userPaused = false
            forcePlay()
        }
    }

    func next() {
        if index + 1 < queue.count {
            index += 1
            load(queue[index])
            return
        }
        guard let cur = current else { return }
        if shuffleEnabled {
            // End of queue with shuffle on: keep going with YTM's
            // suggestions, like the official client's autoplay.
            isBuffering = true
            Task { @MainActor in
                let recent = Set(queue.suffix(40).map(\.id))
                let fresh = ((try? await YTMusicClient.shared.related(cur.id)) ?? [])
                    .filter { !recent.contains($0.id) }
                    .prefix(25)
                if fresh.isEmpty {
                    index = 0
                } else {
                    queue += fresh
                    sources += Array(repeating: QueueSource.autoplay, count: fresh.count)
                    if !unshuffledQueue.isEmpty {
                        unshuffledQueue += fresh
                        unshuffledSources += Array(repeating: QueueSource.autoplay, count: fresh.count)
                    }
                    // Re-derive the advance target by the current track's id:
                    // the user may have edited the queue during the fetch.
                    if let p = queue.firstIndex(where: { $0.id == cur.id }) {
                        index = p + 1
                    } else {
                        index = queue.count - fresh.count
                    }
                    trimPlayedHistory()
                }
                guard queue.indices.contains(index) else { return }
                RecentsStore.shared.record(queue[index])
                load(queue[index])
            }
        } else {
            // Shuffle off: loop the queue.
            guard !queue.isEmpty else { return }
            index = 0
            load(queue[index])
        }
    }

    func previous() {
        // Restart the song if we're a few seconds in, Persona would approve.
        if progress > 4 || !hasPrevious {
            seek(to: 0)
            return
        }
        index -= 1
        load(queue[index])
    }

    func seek(to seconds: Double) {
        progress = seconds
        lastTickAt = Date()
        eval("(function(){var v=document.querySelector('video'); if(v){v.currentTime=\(seconds);}})()")
    }

    func setVolume(_ v: Double) {
        volume = min(max(v, 0), 1)
        applyVolume()
    }

    /// Loudness perception is roughly logarithmic, so feeding the slider
    /// fraction straight into `video.volume` crams all the audible change
    /// into the bottom of the track. A square curve makes the slider feel
    /// linear: `volume` stays the UI fraction, this is what the player gets.
    private var appliedVolume: Double { volume * volume }

    /// YTM's player-API volume scale (0-100), with the perceptual curve.
    private var volumePercent: Int { Int((appliedVolume * 100).rounded()) }

    /// Internal so the navigation delegate can re-push the volume after
    /// every watch-page load — each navigation wipes the page's JS state,
    /// which used to snap new songs back to YTM's own (full) volume.
    func applyVolume() {
        eval("""
        (function(){
          var pct = \(volumePercent);
          window.__velvetVolPct = pct;
          try { localStorage.setItem('velvetVolPct', String(pct)); } catch (e) {}
          var p = document.getElementById('movie_player');
          if (p && p.setVolume) {
            p.setVolume(pct);
            if (pct === 0 && p.mute) { p.mute(); } else if (p.unMute) { p.unMute(); }
          } else {
            var v = document.querySelector('video');
            if (v) { v.volume = \(appliedVolume); v.muted = \(volume <= 0 ? "true" : "false"); }
          }
        })()
        """)
    }

    /// Robust start: try the <video> element AND click YouTube Music's own
    /// play button, which some restricted tracks require.
    private func forcePlay() {
        eval("""
        (function(){
          window.__velvetPaused = false;
          window.__velvetVolPct = \(volumePercent);
          var mp = document.getElementById('movie_player');
          if (mp && mp.setVolume) { mp.setVolume(\(volumePercent)); }
          if (mp && mp.playVideo) { mp.playVideo(); }
          var v = document.querySelector('video');
          if (v && v.paused) { var p = v.play(); if (p && p.catch) p.catch(function(){}); }
          var btn = document.querySelector('#play-pause-button, tp-yt-paper-icon-button.play-pause-button, ytmusic-player-bar tp-yt-paper-icon-button[aria-label]');
          // Only click if it's currently showing "Play" (paused state).
          if (v && v.paused && btn && (btn.getAttribute('title')||'').toLowerCase().indexOf('play') === 0) { btn.click(); }
        })()
        """)
    }

    // MARK: - Internals

    /// Autoplay appends suggestions forever; without a bound an overnight
    /// session grows the queue (and its unshuffled mirror) indefinitely.
    /// Keep a window of recent history behind the cursor and drop the rest.
    private func trimPlayedHistory() {
        guard queue.count > 250, index > 50 else { return }
        let drop = index - 50
        queue.removeFirst(drop)
        if sources.count >= drop { sources.removeFirst(drop) }
        index -= drop
        // The mirror's indices no longer line up with the original order;
        // un-shuffling hundreds of autoplay tracks later isn't meaningful.
        unshuffledQueue = []
        unshuffledSources = []
    }

    private func load(_ track: Track) {
        // A fresh user-driven load resets drift tracking; a reassert reload
        // keeps the same track so we don't reset the counter there.
        if current?.id != track.id {
            reassertCount = 0
        }
        current = track
        progress = 0
        duration = 0
        isPlaying = false
        isBuffering = true
        userPaused = false
        advancing = false
        nearEndObserved = false
        loggedMismatch = false
        adMarkerSince = nil
        lastLoadAt = Date()
        NowPlayingBridge.shared.update(track: track, isPlaying: false,
                                       position: 0, duration: 0)
        // Ground-truth the heart for the track the user is staring at.
        LikesStore.shared.verify(track)
        plog("load: \(track.title) (\(track.id)) queue=\(queue.count) idx=\(index)")

        // The id comes from parsed network JSON — never trust it to be
        // URL-safe; a malformed id must not crash the app.
        var components = URLComponents(string: "https://music.youtube.com/watch")!
        components.queryItems = [URLQueryItem(name: "v", value: track.id)]
        guard let url = components.url else {
            isBuffering = false
            return
        }
        let wv = ensureWebView()
        wv.load(URLRequest(url: url))
    }

    /// Track the playing video id so ticks line up again, then swap in its
    /// real title/artist/art as soon as the lookup lands. Until then the
    /// previous metadata shows, briefly, instead of forever.
    private func adopt(videoId: String, from previous: Track) {
        let placeholder = Track(id: videoId, title: previous.title, artist: previous.artist,
                                durationText: "", thumbnail: previous.thumbnail)
        current = placeholder
        if queue.indices.contains(index) { queue[index] = placeholder }
        loggedMismatch = false
        Task { @MainActor in
            guard let real = try? await YTMusicClient.shared.resolveTrack(videoId),
                  self.current?.id == videoId else { return }
            self.current = real
            // Address the slot by id, not position — the queue may have
            // been reordered or edited while the lookup was in flight.
            if let p = self.queue.firstIndex(where: { $0.id == videoId }) {
                self.queue[p] = real
            }
            RecentsStore.shared.record(real)
            LikesStore.shared.verify(real)
            NowPlayingBridge.shared.update(track: real, isPlaying: self.isPlaying,
                                           position: self.progress, duration: self.duration)
            self.plog("adopt: resolved vid=\(videoId) as \(real.title) — \(real.artist)")
        }
    }

    /// Sleep leaves the drift cooldowns mid-window and the page often moves
    /// on during the nap; on wake, accept reality instead of fighting it.
    func handleWake() {
        guard current != nil else { return }
        plog("wake: resetting drift state")
        reassertCount = 0
        lastReassertAt = .distantPast
        nearEndObserved = false
        advancing = false
        adoptReality = true
        lastTickAt = Date()
    }

    private func handle(_ tick: PlayerTick) {
        guard let cur = current else { return }
        let sinceLoad = Date().timeIntervalSince(lastLoadAt)

        // Ad break: audio is an ad, not our song. Freeze progress, never
        // advance — the real track starts when the ad class clears.
        // YTM's ad markers also flash for a moment during page init, even on
        // Premium accounts where no ad ever plays, so only surface the
        // "Advertisement" label once the markers persist; progress stays
        // frozen either way, and the label clears the instant they drop.
        if tick.ad {
            let since = adMarkerSince ?? Date()
            adMarkerSince = since
            adPlaying = Date().timeIntervalSince(since) > 1.5
            isPlaying = !tick.paused
            lastTickAt = Date()
            return
        }
        adMarkerSince = nil
        adPlaying = false

        // YouTube drifted to a different song (its autoplay/radio took over).
        // Our queue is the source of truth, so steer BACK to the current track
        // once — never advance. If it still mismatches (YTM serves the same
        // song under a different id), stop fighting and just let it play so we
        // don't loop. We NEVER call next() here — that was the skip bug.
        if !tick.videoId.isEmpty, tick.videoId != cur.id, sinceLoad > 10 {
            // After sleep, YTM has usually rolled on by itself; steering
            // back would restart a song from hours ago. Accept what's
            // actually playing, with its real metadata.
            if adoptReality {
                adoptReality = false
                plog("wake: adopting what's actually playing, vid=\(tick.videoId)")
                adopt(videoId: tick.videoId, from: cur)
                return
            }
            // YTM is gapless: at a song's end it swaps straight to the next
            // video and `ended` never sticks. A video change right after we
            // observed the final seconds IS the natural end — advance our
            // own queue instead of re-asserting (which restarted the song,
            // then lost the fight and froze the UI).
            if nearEndObserved, !advancing {
                plog("advance: YTM rolled to \(tick.videoId) at end of \(cur.title) — advancing our queue")
                advancing = true
                next()
                return
            }
            if reassertCount < 1, Date().timeIntervalSince(lastReassertAt) > 8 {
                plog("reassert: drifted to \(tick.videoId) mid-song, steering back to \(cur.title)")
                reassertCount += 1
                lastReassertAt = Date()
                load(cur)
            } else if reassertCount >= 1 {
                // The steer didn't stick: YTM is playing a different id —
                // either this song under an equivalent id, or a genuinely
                // different song (post-sleep drift). Adopt the playing id so
                // ticks match again, and resolve its REAL metadata — keeping
                // the old title here mislabeled whatever was actually on.
                plog("adopt: tracking vid=\(tick.videoId), resolving its metadata")
                adopt(videoId: tick.videoId, from: cur)
            }
            return
        }

        guard tick.videoId == cur.id || tick.videoId.isEmpty else {
            if !loggedMismatch {
                loggedMismatch = true
                plog("dropping ticks: playing vid=\(tick.videoId) but cur=\(cur.id) (\(cur.title))")
            }
            return
        }

        // Advance only when the *song* truly finished. A track cannot end
        // before roughly its own duration has elapsed in real wall-clock time,
        // so require that much time since load. This defeats "unplayable"
        // tracks (e.g. restricted Prince songs) that load correct metadata but
        // fire `ended` immediately with currentTime snapped to the end — the
        // old cause of "plays a few seconds, then skips".
        if tick.ended, tick.duration > 1, tick.time >= tick.duration - 2,
           durationLooksLikeCurrentTrack(tick.duration) {
            // Advance on OBSERVED completion: we must have watched playback
            // reach the final stretch. Wall-clock guards broke after manual
            // seeks (advance never fired; YTM autoplayed underneath and the
            // UI froze on mismatched ticks). sinceLoad>8 still defeats
            // restricted tracks that fire `ended` instantly on load.
            if !advancing, nearEndObserved, sinceLoad > 8 {
                plog("advance: ended observed for \(cur.title)")
                advancing = true
                next()
            } else if !advancing {
                plog("advance blocked: nearEnd=\(nearEndObserved) sinceLoad=\(Int(sinceLoad)) for \(cur.title)")
            }
            return
        }

        if tick.hasVideo {
            isPlaying = !tick.paused
            if !tick.paused || tick.time > 0.3 { isBuffering = false }
            NowPlayingBridge.shared.update(track: cur, isPlaying: isPlaying,
                                           position: tick.time, duration: duration)
            if tick.duration > 1, tick.time > tick.duration - 8,
               durationLooksLikeCurrentTrack(tick.duration) {
                nearEndObserved = true
            }
            if tick.duration.isFinite, tick.duration > 1,
               durationLooksLikeCurrentTrack(tick.duration) {
                duration = tick.duration
            }
            progress = tick.time
            lastTickAt = Date()
        }
    }

    /// True when a reported media duration plausibly belongs to the current
    /// track rather than an ad. Uses the track's listed duration when known.
    private func durationLooksLikeCurrentTrack(_ reported: Double) -> Bool {
        guard let cur = current else { return false }
        let parts = cur.durationText.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty else { return reported > 60 }   // unknown: ads are short
        let expected = parts.reduce(0) { $0 * 60 + $1 }
        return abs(reported - expected) < 15
    }

    private func eval(_ js: String) {
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }

    /// Message handler kept as a tiny NSObject so the user content
    /// controller doesn't retain PlayerService in a cycle.
    private final class BridgeHandler: NSObject, WKScriptMessageHandler {
        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard message.name == "velvet",
                  let dict = message.body as? [String: Any],
                  let tick = PlayerTick(dict: dict) else { return }
            EventBus.shared.post(tick: tick)
        }
    }

    /// Replaces navigator.mediaSession with an inert stub at document start,
    /// so the site can never hand WebKit the metadata and action handlers it
    /// uses to publish a competing system Now Playing entry.
    private static let mediaSessionStubJS = """
    (function () {
      try {
        var stub = {
          metadata: null,
          playbackState: 'none',
          setActionHandler: function () {},
          setPositionState: function () {},
          setMicrophoneActive: function () {},
          setCameraActive: function () {}
        };
        Object.defineProperty(Navigator.prototype, 'mediaSession', {
          get: function () { return stub; },
          configurable: true
        });
      } catch (e) {}
    })();
    """

    private static let observerJS = """
    (function () {
      if (window.__velvet) return;
      window.__velvet = true;
      // Each navigation starts with fresh JS state; restore the volume the
      // user set from the page-persistent copy so a new song never blasts
      // at YTM's default level before the native side catches up.
      try {
        var saved = parseInt(localStorage.getItem('velvetVolPct') || '', 10);
        if (!isNaN(saved)) { window.__velvetVolPct = saved; }
      } catch (e) {}
      setInterval(function () {
        try {
          var v = document.querySelector('video');
          // Keep YTM's own player state aligned with Velvet's intent, via
          // YTM's player API so there's no competing writer on the element.
          var p = document.getElementById('movie_player');
          if (p && typeof window.__velvetVolPct === 'number' && p.getVolume &&
              Math.abs(p.getVolume() - window.__velvetVolPct) > 1) {
            p.setVolume(window.__velvetVolPct);
          } else if (!p && v && typeof window.__velvetVolPct === 'number' &&
                     Math.abs(v.volume * 100 - window.__velvetVolPct) > 1) {
            // Player API not up yet — tame the raw element so the first
            // seconds of a new song don't play at full volume.
            v.volume = window.__velvetVolPct / 100;
          }
          if (window.__velvetPaused === true && p && p.getPlayerState && p.getPlayerState() === 1) {
            p.pauseVideo();
          }
          var vid = new URLSearchParams(location.search).get('v') || '';
          var ad = !!document.querySelector('.ad-showing, .ad-interrupting, ytmusic-player[ad-showing]');
          var payload = {
            hasVideo: !!v,
            t: v ? (v.currentTime || 0) : 0,
            d: v ? (v.duration || 0) : 0,
            paused: v ? v.paused : true,
            ended: v ? v.ended : false,
            ad: ad,
            vid: vid
          };
          // Idle and paused states repeat identically twice a second; only
          // cross the bridge when something changed, with a 5s heartbeat.
          var key = JSON.stringify(payload);
          var now = Date.now();
          if (key === window.__velvetTickKey && now - (window.__velvetTickAt || 0) < 5000) return;
          window.__velvetTickKey = key;
          window.__velvetTickAt = now;
          window.webkit.messageHandlers.velvet.postMessage(payload);
        } catch (e) {}
      }, 500);
    })();
    """
}

// MARK: - Navigation delegate: nudge autoplay after each watch-page load

extension PlayerService: WKNavigationDelegate {
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            guard self.current != nil else { return }
            // Fresh page, fresh JS state — re-assert the user's volume
            // before any audio ramps up.
            self.applyVolume()
            // Persistent start nudges — restricted tracks (e.g. Prince) need
            // several tries and a click on YTM's own play button.
            for delay in [0.6, 1.4, 2.6, 4.0, 6.0, 8.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    let service = PlayerService.shared
                    // Stand down once playback started OR the user paused —
                    // a nudge must never undo an explicit pause.
                    guard !service.isPlaying, !service.userPaused else { return }
                    service.forcePlay()
                }
            }
        }
    }
}

// MARK: - Hidden host view (keeps the WebView in the window hierarchy)

struct HiddenPlayerView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 2, height: 2))
        let wv = PlayerService.shared.ensureWebView()
        wv.frame = container.bounds
        wv.autoresizingMask = [.width, .height]
        if wv.superview !== container {
            wv.removeFromSuperview()
            container.addSubview(wv)
        }
        container.alphaValue = 0.02
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
