# 2026-11-11: Notes without a rating

## Summary

A note no longer has to hang off a smile or a frown. "Set note..." is always in the WowFriendly
right-click submenu and `/wf note` always works. A note written for a player you have not rated
is stored as a **note-only entry** (`r = 0` with a note) that shows on the tooltip, in the list
and in `/wf who`, and syncs to trusted friends like a rating. Rating the player later keeps the
note; clearing removes rating and note together. The wire, export and saved-variables formats
are unchanged and the protocol version stays 1. Version bumped to 0.3.0.

## Changes

### Features
- **Note-only entries** (`Ratings.lua`): `r = 0` with a note is a live entry; `r = 0` without one
  stays the tombstone. New `Ratings.IsLive(e)` and `Ratings.SetNote(db, target, author, note, t)`.
  `ValidateEntry` keeps (and sanitizes) the note on `r = 0`. `Aggregate` lists note-only entries
  and returns `notes` (their count) while `counts` / `happy` / `sad` stay rating-only. `Count`
  and `AllTargets` include note-only entries.
- **Notes any time** (`Core.lua`): `ns.SetNote` no longer refuses unrated players. It writes a
  note-only entry, prints `Noted <name>: "<text>"`, broadcasts and fires `RATING_CHANGED`. An
  empty note on a note-only entry clears it; on an unrated player it prints "No note for ...".
  `ns.Rate` carries a note-only entry's note over when the player is rated, and clearing a
  note-only entry prints "Cleared your note for ...".
- **Right-click menu** (`Menu.lua`): the note button is always shown ("Set note..." or
  "Edit note..." when you already have one); the clear button reads "Clear my note" for a
  note-only entry. The popup opens without a rating.
- **Display**: `ns.SummaryText` appends `1 note` / `2 notes` after the level buckets (tooltip
  header, `/wf who`, list window). Tooltip and `/wf who` render a note-only entry as
  `<author>: "<note>"` with no icon; the tooltip leaves it out when "Show notes" is off. The list
  window shows Clear for your note-only entries.
- **Sync** (`Comms.lua`): an incoming note-only entry is announced as `<author> noted <target>:
  "<note>"` instead of "cleared their rating". `SendEntryBN` never shortens a note-only entry
  down to no note (that would deliver a tombstone); it gives up instead.

### Bug Fixes
- `ns.SetNote` now refuses a note about yourself (it previously relied on the rating check).
- `Ratings.Prune` only drops tombstones; with the new entry kind it would otherwise have deleted
  note-only entries after 90 days.

### Tests
- `tests/run.lua`: 76 new assertions (288 total). Store: `IsLive`, `SetNote`, validation,
  aggregate, count, same-timestamp merge against a stripped copy, export/import, prune.
  Commands: note without a rating, note then rate, empty note, clear, self note, `/wf who`.
  Sync: note-only entries over Battle.net and the addon channel, relay, long notes, the chat
  message, and an over-long note-only entry never going out as a tombstone. New "Tooltip and
  menu" section loading `Tooltip.lua` and `Menu.lua` under stubs.

### Documentation
- `README.md`: "Notes without a rating" section, rating table, sharing text, in-game checklist
  step, and the 0.2.0 compatibility caveat. `/wf note` and `/wf clear` help lines updated.
- `WowFriendly.toc`: version 0.3.0.

## Files

| Path | Description |
| --- | --- |
| `WowFriendly/Ratings.lua` | `IsLive`, `SetNote`, note kept on `r = 0`, aggregate `notes`, count/targets/prune |
| `WowFriendly/Core.lua` | `SetNote` without a rating, note carry-over and clear wording in `Rate`, `SummaryText`, `Who` |
| `WowFriendly/Menu.lua` | Note button always shown, labels, popup without a rating |
| `WowFriendly/Tooltip.lua` | Note-only author lines, hidden when notes are off |
| `WowFriendly/UI/List.lua` | Clear button for note-only entries |
| `WowFriendly/Comms.lua` | "noted" chat message, `SendEntryBN` guard, protocol comment |
| `WowFriendly/Commands.lua` | Help text |
| `WowFriendly/WowFriendly.toc` | Version 0.3.0 |
| `tests/run.lua` | New assertions and the tooltip/menu section |
| `README.md` | Documentation |

## Rationale

The request was for the note to be always available instead of only after rating. Reusing the
existing entry shape (`r = 0` plus a note) needs no new message type, migration or protocol
bump: last-writer-wins, delta sync, relays and export/import all work as they are, and
`Ratings.Wins` already prefers the entry with a note on an equal timestamp, so a stripped copy
relayed by an older client cannot overwrite it. Friends on 0.2.0 already accept `r = 0`; they
drop the note and treat the player as unrated, which is true, and receive the note the next
time its author edits it after they update. The cost was that `r = 0` now has two meanings, so
every `r == 0` / `r ~= 0` test was moved to the single `IsLive` predicate.
