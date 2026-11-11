---
status: completed
---
# Notes Without a Rating

**Date:** 2026-11-11

---

## Goal
Today a note can only exist as part of a rating. The right-click menu hides "Set note..." until the
player has one of your smile/frown ratings (`Menu.lua` `BuildMenu`, `hasMine`), `ns.PromptNote` and
`ns.SetNote` both refuse with "Rate X first...", and the store drops the note on any `r = 0` entry
(`Ratings.ValidateEntry`).

Make the note always available: "Set note..." is always in the WowFriendly submenu and `/wf note`
always works. A note written for an unrated player is saved as a **note-only entry** (no smile or
frown) that shows on the tooltip, in the list and in `/wf who`, and syncs to trusted friends like a
rating does. Rating the player later keeps the note; clearing removes rating and note together.

## Approaches Considered

### 1. Note-only entry as `r = 0` with a note
- **Description:** Keep the existing entry shape. `{ r = 0, n = "text" }` means "note, no rating";
  `{ r = 0 }` with no note stays the tombstone. Add one `Ratings.IsLive(e)` predicate (a level, or
  `r = 0` with a note) and use it everywhere "has a live entry" is tested today with `r ~= 0`.
- **Pros:** No new fields, message types or protocol bump. Last-writer-wins, delta sync, export and
  import work unchanged. Degrades safely on 0.2.0 peers: they already accept `r = 0`, strip the
  note and treat it as "no rating", which is true. `Ratings.Wins` already prefers the entry with a
  note on an equal timestamp, so a stripped copy relayed by an old peer never overwrites the note.
- **Cons:** `r = 0` now has two meanings, so every `r == 0` / `r ~= 0` check must be revisited.
  Friends on 0.2.0 do not see note-only entries, and one who upgrades later keeps the stripped copy
  until the author edits the note again.

### 2. New sentinel rating value or flag with a protocol bump
- **Description:** Represent note-only as a distinct value (for example `r = "n"` or a `k = "note"`
  field) and raise `ns.PROTOCOL_VERSION` to 2.
- **Pros:** Unambiguous on the wire; tombstone and note-only never share a value.
- **Cons:** 0.2.0 peers reject the entry as "bad rating", so if the author previously had a rating
  they keep showing the stale one. Needs version negotiation in `Comms.lua` and export handling
  that does not exist yet. Much more code for the same visible result.

### 3. Separate notes table with its own sync message
- **Description:** Store notes in `db.notes[target][author]` independent of ratings, with a new
  comms message type, delta tracking and export section.
- **Pros:** Rating and note become fully independent (clear one, keep the other).
- **Cons:** Duplicates the whole merge / delta / tombstone / export machinery, needs a saved
  variables migration for existing notes, and doubles the Battle.net traffic. Far beyond the ask.

### 4. Always show "Set note...", but make the popup pick a rating too
- **Description:** UI-only: for an unrated player the note popup also asks for a level and saves
  both together.
- **Pros:** Smallest change, no data or sync impact.
- **Cons:** A note still cannot exist without a rating. Offered and declined.

### 5. Local-only private note until rated
- **Description:** Save the unrated note locally and only share it once a rating exists.
- **Pros:** No compatibility concerns.
- **Cons:** Notes silently behave differently depending on rating state. Offered and declined.

## Chosen Approach
**Approach 1.** It delivers what was asked (a note is always possible and is shared) with the least
new machinery, and it is the only shared option that behaves correctly on friends still running
0.2.0. The cost is auditing the `r == 0` checks, which is a short, known list (below).

Behaviour decisions:
- Rating a player who has a note-only entry keeps the note (unless a new note is given).
- "Clear" writes a tombstone and removes rating and note together. Emptying the note on a
  note-only entry is the same as clearing it.
- Emptying the note on a rated entry keeps the rating (as today).
- Note-only entries are not counted in the smile/frown buckets; summaries show them separately.
- `ns.PROTOCOL_VERSION` stays 1 (the change is additive).

## Tasks

### Store (`WowFriendly/Ratings.lua`)
- [x] Update the header comment: `r = 0` with `n` is a note-only entry, `r = 0` without `n` is the tombstone.
- [x] Add `Ratings.IsLive(e)`: true when `Ratings.IsLevel(e.r)` or (`e.r == 0` and `e.n ~= nil`).
- [x] `Ratings.ValidateEntry`: sanitize and keep `n` for `r = 0` too (still reject a non-string `n`).
- [x] Add `Ratings.SetNote(db, target, author, note, t)`: writes `{ r = 0, n = SanitizeNote(note) }` with the same strictly-newer timestamp rule as `Set`; asserts the sanitized note is non-nil.
- [x] `Ratings.Aggregate`: include note-only entries in `entries` (with `r = 0`), add `result.notes` (count of note-only entries), keep `counts`/`happy`/`sad` rating-only; return nil only when there are no live entries.
- [x] `Ratings.Count` and `Ratings.AllTargets`: use `IsLive` instead of `e.r ~= 0`.

### Core (`WowFriendly/Core.lua`)
- [x] `ns.Rate` clear branch (line ~265): refuse only when the existing entry is not `IsLive`; print "Cleared your note for %s." when the cleared entry was note-only.
- [x] `ns.Rate` rate branch (line ~274): carry over `existing.n` whenever an entry exists (drop the `existing.r ~= 0` condition) so a note-only entry's note survives being rated.
- [x] `ns.SetNote`: remove the "Rate X first" refusal. Rated entry: unchanged. No live entry + non-empty note: `Ratings.SetNote`, print `Noted %s: "%s"`, broadcast, fire `RATING_CHANGED`. Note-only entry + empty note: clear via `ns.Rate(key, 0)`. No live entry + empty note: print "No note for %s." and return false. Also add the missing "cannot note yourself" check.
- [x] `ns.SummaryText`: after the level buckets, append the note-only count (e.g. `1 note` / `2 notes`) when `agg.notes > 0`.
- [x] `ns.Who`: for an `r = 0` entry print `  <author>: "<note>"` without the empty icon and double space.

### Menu and popup (`WowFriendly/Menu.lua`)
- [x] `BuildMenu`: always add the note button, labelled "Set note..." or "Edit note..." when `mine.n` exists; show the clear button when `IsLive(mine)`, labelled "Clear my rating" or "Clear my note" for a note-only entry.
- [x] `ns.PromptNote`: remove the "Rate X first" guard; open the popup with `mine and mine.n or ""`.

### Display
- [x] `WowFriendly/Tooltip.lua` `AddLines`: render note-only entries as `<author>: "<note>"` (no leading space); skip them in the author list when `showNotes` is off; the header line still reads sensibly when a player has only notes.
- [x] `WowFriendly/UI/List.lua` `Refresh`: author chips for `r = 0` entries show the name without an icon; show `row.clear` when `IsLive(mine)`.

### Sync (`WowFriendly/Comms.lua`)
- [x] `OnRate` (line ~421): distinguish the three cases: tombstone "cleared their rating of", note-only `%s noted %s: "%s"`, rating as today.
- [x] `SendEntryBN`: never shrink a note-only entry down to no note (that would send a tombstone); return false instead when even the shortest note does not fit.
- [x] Update the file header comment (line ~9) to describe note-only entries.

### Commands and docs
- [x] `WowFriendly/Commands.lua`: change the `/wf note` help line to "set or replace your note (no rating needed)".
- [x] `README.md`: document notes without a rating and the 0.2.0 compatibility caveat.
- [x] `WowFriendly/WowFriendly.toc`: bump `## Version` to 0.3.0.

### Tests (`tests/run.lua`)
- [x] Replace the "note requires a rating" test (line ~425): `/wf note Nobody Here: x` now creates `{ r = 0, n = "x" }`.
- [x] Replace "tombstone drops note" (line ~271) with: `ValidateEntry` keeps the note on `r = 0`; a noteless `r = 0` stays a tombstone.
- [x] Add store tests: `IsLive`, `Ratings.SetNote`, `Aggregate` with only a note-only entry (non-nil, `notes == 1`, all `counts` 0), `Count`/`AllTargets` include it.
- [x] Add command tests: note then `/wf happy` keeps the note; `/wf note Name:` on a note-only entry tombstones it; `/wf clear` on a note-only entry works; empty note on an unrated player prints "No note for".
- [x] Add sync tests: a note-only entry reaches peer B over the normal channel and over Battle.net; an over-long note-only entry is never delivered as a tombstone; a same-timestamp stripped `{ r = 0 }` does not overwrite `{ r = 0, n = ... }` on merge.

### Verify and ship
- [x] Run `scripts/check.sh` (syntax check + tests) and fix failures.
- [x] Run `scripts/deploy.sh`, verify with `diff -rq` against the installed AddOns copy, and remind the user to `/reload`.

## Notes
- Compatibility: a friend on 0.2.0 strips the note from an `r = 0` entry and sees "cleared". If they
  upgrade later they still hold the stripped copy (same timestamp) and delta sync will not resend
  it; the note reaches them the next time the author edits it. Acceptable for a two-version-old
  user base; revisit only if it causes confusion.
- `Ratings.Wins` needs no change: on an equal timestamp and equal `r` the entry with the
  lexically greater note wins, so a note always beats its stripped copy.
- The unit menu is built when it opens, so the "Set note..." / "Edit note..." label is always current.
- Out of scope: independent clearing of rating vs note (would need Approach 3), Group Finder menus.
- Execution: `Ratings.Prune` also tested `e.r == 0` and would have deleted note-only entries
  after 90 days. It now uses `IsLive` too (not in the original task list). Nothing calls
  `Prune` yet, so this was latent.
- Execution: `UI/List.lua` author chips needed no code change (`ns.IconFor(0)` is already
  empty); only the clear-button test and a comment changed.
- Execution: `tests/run.lua` gained a "Tooltip and menu" section that loads `Tooltip.lua` and
  `Menu.lua` under stubs, so the menu labels, popup prefill and tooltip lines are covered
  offline (they were only syntax-checked before).
- Execution: an incoming tombstone still prints "cleared their rating of" even when what it
  cleared was a note-only entry; the receiver's message does not look at the previous entry.
