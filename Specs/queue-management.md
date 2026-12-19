# Velvet Queue Management — Spec v2 (post-debate)

Debate outcome (three adversarial reviews): v1 ships the slim core below;
drag-reorder, remove-current (requires a real stop() primitive), click-to-jump,
history section, and persistence (requires restore-without-webview design and a
stale-id strategy) move to v1.1/v1.2. The engine keeps `queue: [Track]` with a
parallel `sources: [QueueSource]` array — the QueueItem migration was judged a
near-total rewrite of the hot file for no v1 benefit. With every v1 mutation
strictly AFTER the cursor, index arithmetic stays safe without generation
counters; the heavyweight protocol below is retained as the v1.1 design.

## v1 scope (this PR)
- sources: [QueueSource] parallel to queue, maintained in lockstep everywhere
- playNext(track): insert at index+1, source .manual
- addToQueue(track): insert after the maximal contiguous .manual run starting
  at index+1 (ahead of context remainder and autoplay tail)
- removeUpcoming(at:): positions strictly > index only; hover X on queue rows
- clearUpcoming(): removes everything after index, returns the removed slice;
  toast "Cleared N songs · Undo" restores it (no confirm dialog)
- Context menu on TrackRow and SongCard (first in the app): Play Next,
  Add to Queue, Like/Unlike. (Go to Artist dropped: Track carries no artist id.)
- Queue page: Now Playing row, "Next in Queue" (manual), "Up Next" (context +
  autoplay, autoplay rows dimmed - the dimming IS the signal, no extra header),
  count subtitle, Clear button. History rows no longer rendered.
- applyShuffle keeps the manual run in order at the front; only context/autoplay
  shuffle (cheap partition, kills Spotify's top queue complaint)
- indices.contains guards on every load(queue[index]) call site
- Toasts fired from views (not services - see issue #33), via ToastCenter
  extended with an optional action button (used for Undo)
- Nothing playing: both verbs start playback with that song (login gate applies,
  same as any play)

## Deferred and why
- v1.1: drag-reorder + promotion, remove-current (needs stop(): pause page,
  clear NowPlayingBridge, reset latches), click-row-moves-cursor, inline history,
  slot-id adopt addressing (F4) and the full mutateQueue/generation protocol
- v1.2: persistence (needs needsInitialLoad flag so play routes through load()
  after restore (F1), slot-UUID snapshot, stale-id resolve-or-skip)

---

# Original v1 draft (superseded, kept for the record)

## Goals
Users can: play a song next, add a song to the queue, see what plays next and why,
reorder and remove upcoming songs, clear the queue, and trust the queue across
shuffle toggles and app restarts. Every mutation gives visible feedback.

## Non-goals (v1)
Multi-select, save-queue-as-playlist, queue shuffle button, preserving the manual
block across context switches (play() still replaces the whole queue), cross-device
anything.

## Data model

```swift
enum QueueSource: String, Codable { case context, manual, autoplay }

struct QueueItem: Identifiable, Equatable {
    let id: UUID          // stable slot identity (fixes duplicate-track SwiftUI identity)
    let track: Track
    var source: QueueSource
}
```

`PlayerService.queue` becomes `[QueueItem]`; `unshuffledQueue` mirrors the same type.
`index` stays the cursor. NEW central invariant enforcement:

```swift
/// All queue mutations go through here. Re-derives index from the current
/// slot's identity (not position), clamps, and bumps the generation counter
/// that in-flight autoplay appends check before applying.
private func mutateQueue(_ edit: (inout [QueueItem]) -> Void)
```

- After every edit: `index = queue.firstIndex(where: { $0.id == currentSlotId }) ?? clamped`
- `queueGeneration += 1` on every edit; the async autoplay append captures the
  generation at fetch start and re-validates (or re-derives position) before
  `queue += fresh` and before `trimPlayedHistory()`.

**Queue layout invariant** (positions relative to cursor):
`[... history ...][current][manual block][context remainder][autoplay tail]`
Sources make the layout checkable; insertion positions are computed from sources,
never hardcoded offsets.

## Operation semantics

| Operation | Behavior |
|---|---|
| Play Next (context menu, any track row anywhere) | Insert at head of manual block (index+1). Source = .manual. Toast "Playing next". |
| Add to Queue | Insert at END of manual block — before context remainder and autoplay tail (dodges YTM's bury-behind-autoplay flaw). Source = .manual. Toast "Added to queue". |
| Reorder (drag, Queue page, upcoming region only) | Move slot; dragging an autoplay item up promotes it to .manual. History region and current row are not drag targets. |
| Remove (hover ✕ / context menu, upcoming + history rows) | Remove slot. Removing the CURRENT row: advance to next upcoming if any, else stop playback (current=nil). All load call sites gain indices.contains guards. |
| Click a queue row | Move the cursor to that slot and load it (no queue rebuild — fixes today's play(tracks:at:) rebuild in QueueView). Skipped-over items land in history region unchanged. |
| Clear Queue (button, Queue page) | Removes all UPCOMING items (manual + context + autoplay). Current keeps playing. History untouched. Toast with count. |
| Shuffle ON | Shuffles ONLY context-source items in the upcoming region. Manual block keeps order at the front. Autoplay tail dropped (regenerates). |
| Shuffle OFF | Restore context order from mirror by slot identity; manual items stay at front. Post-trim (mirror abandoned): no-op on order, as today. |
| Autoplay append (existing) | Unchanged trigger; appended items get source = .autoplay; generation check prevents racing user edits. |
| trimPlayedHistory | Unchanged thresholds; operates via mutateQueue so index re-derivation is automatic. |

## UI

**Queue page (redesigned):**
- "History" — collapsed disclosure section at top (played items), rows dimmed, click to jump back.
- "Now Playing" — single row, equalizer glyph, not draggable/removable via drag.
- "Next in Queue" — manual items; section only shown when non-empty.
- "Up Next · <context name if known, else 'Up Next'>" — context items.
- "Similar" — autoplay items, visually dimmer; section header has the Clear affordance? No — Clear is a toolbar button on the page header. 
- Drag-to-reorder across the three upcoming sections (List + .onMove or custom; moving into/above manual promotes source).
- Per-row hover ✕ to remove; context menu: Play Next (if not already next), Remove from Queue.
- Header: "Queue" title, "<n> upcoming", Clear Queue button.

**Track rows everywhere else (Discover, search, liked, playlists, history, album pages):**
- First `.contextMenu` in the app on TrackRow + SongCard: "Play Next", "Add to Queue".
- Keep existing tap-to-play behavior untouched.
- If nothing is playing: both verbs start playback with that song as the queue (toast reflects it).

**Feedback:** every mutation → existing ToastCenter. No navigation link needed except "Add to Queue" could deep-link the Queue page via existing toast link mechanism (destination: .queue).

## Persistence (in scope — state loss is the top competitor complaint)
Snapshot {items (track + source), currentSlotIndex, shuffleEnabled} to
Application Support/Velvet/queue.json on mutations (debounced 2s) and on quit.
On launch: restore queue + current PAUSED at position 0 (do not auto-load the web
player until the user presses play — avoids surprise audio & wasted page load).
Restore skips if snapshot > 7 days old.

## Engine safety (from the invariant map)
1. `indices.contains` guards added to every `load(queue[index])` call site (next, previous, click-row, remove paths).
2. Index re-derivation by slot id after every mutation (mutateQueue).
3. Autoplay append Task validates queueGeneration before mutating; on mismatch it recomputes insertion at tail or aborts.
4. handle()/advance/adopt machinery untouched in behavior: current stays bound to queue[index] through re-derivation; adopt writes through mutateQueue so its queue[index] writes stay guarded.
5. QueueView rows keyed by QueueItem.id (slot UUID) — duplicates safe.

## Test plan (manual, pre-PR)
- Play Next / Add to Queue from: search row, Discover card, liked list, while shuffled, while autoplay tail exists, while nothing playing.
- Remove current (mid-queue and last item). Remove while paused.
- Drag autoplay item to top → plays next, survives shuffle toggle.
- Toggle shuffle with manual block present: manual order intact, context shuffles.
- Queue edit during the exact moment autoplay append lands (skip to last song, quickly Play Next something).
- Restart app: queue restored paused; press play resumes same track.
- Media keys next/previous after heavy reordering.
