---
status: completed
---
# Reputation Circles: WowFriendly rebuilt around who is speaking

**Date:** 2026-12-16

---

## Goal
Redesign WowFriendly from the ground up as a reputation tracker with four audiences: friends,
guild, the group you are in, and everyone. Constraints agreed with the user:

- **In-game only.** No server, no companion program. Data travels only in addon messages.
- **Group means both things:** the addon remembers who you grouped with and asks you to rate them
  afterwards, and while a group lasts its members pool what they know about each other.
- **Public ratings are named, without notes.** You can see which character gave each public
  rating, so you can ignore a rater. Notes never leave friends and guild.

Today's addon (0.2.0 plus unreleased 0.3.0 work) is a friends-only replicated store: one table
`db.ratings[target][author]`, one trust gate (`Trust.Classify`, `Comms.lua:275`), and every
trusted peer receives the whole pool (`OnSince`, `Comms.lua:384`). The public attempt of
2026-11-12 bolted a fifth transport (a custom chat channel) onto that. This plan replaces the
shape instead of adding to it.

How the rebuilt addon is presented, in one line: **"What do the people I trust say about this
player, closest voice first."** The tooltip is the product:

```
WowFriendly
You        (smile)  "great tank, patient"
Friends    (smile)(smile) 1   (frown) 1      Jaina Proudmoore: "ninja looted the sword"
Guild      (frown) 2
Group      (frown)(frown) 1                  Thrall Durotan
Everyone   (smile) 4   (frown)(frown) 7      hold Shift for names
Grouped with you 3 times, last 1 Dec (The Nexus)
```

No blended score. Five circles, always in that order, each shown only when it has something. An
author appears once, in the closest circle they belong to.

**Frowns are always named.** When a circle holds several ratings, the friends and guild members
who rated negatively are listed by name first (two frowns before one frown, then newest), with
their notes, and are never cut by the line limit. The limit only shortens the list of smiles
("... and 4 more smiles"). A count alone never hides who said the bad thing:

```
Friends    (smile)(smile) 3   (smile) 2   (frown)(frown) 1
   (frown)(frown) Jaina Proudmoore: "ninja looted the sword"
   (smile)(smile) Uther Lightbringer
   ... and 4 more smiles
```

## Approaches Considered

### 1. One store, more trust levels
- **Description:** Keep the current design and add "group" and "public" as further results of
  `Trust.Classify`. Everything lands in `db.ratings` with a tier tag and syncs with the existing
  hello / since / delta exchange.
- **Pros:** Least new code. Full history for every tier.
- **Cons:** The exchange replicates the whole pool, so strangers would receive friends' ratings
  and notes unless every send path filters by tier, and one missed filter is a leak. Whispered
  catch-up with every stranger is the spam pattern already rejected. Relayed entries from
  strangers cannot be verified.

### 2. Public channel as the backbone
- **Description:** The 2026-11-12 design: one custom chat channel, every rating broadcast once,
  listeners keep a tally. Extend it with queries and periodic re-announce for history.
- **Pros:** Never addresses a stranger. One message per rating.
- **Cons:** Everything depends on one transport that is not verified on Forever, that takes a
  channel slot, and that whoever joins first can lock. It only reaches people online at that
  moment. It does nothing for group or guild, which are the cases where reputation is needed.

### 3. Circles, first-hand opinions, exchange on meeting
- **Description:** A rating is an opinion by one author. It reaches you through a circle
  (friends, guild, group, everyone) and is stored and shown by the closest circle it arrived
  through. Only friends relay other people's opinions. Every other circle hears an author
  first-hand, on a transport where the game server names the sender. Data is exchanged when it is
  relevant: on meeting in a group, addon users whisper each other their own opinions of the
  other members, and (when both opted in to Everyone) swap their own public lists. A public chat
  channel, if it works on Forever, is one more optional carrier and nothing depends on it.
- **Pros:** Works with transports already proven (party, raid, guild, whisper, Battle.net).
  Forgery is ruled out by construction: outside the friend circle an opinion has no author field,
  the author is the sender. Public history builds up by playing, with no background traffic. The
  target of a rating never receives it. Each circle can be reasoned about and tested alone.
- **Cons:** Public coverage grows with how much you group with other users; two players who
  never meet and share no friend learn nothing from each other unless the optional channel works.
  More modules than today. Pairwise whispers do not scale to a full raid, so the exchange is
  capped.

### 4. Signed opinions with free gossip
- **Description:** Each character generates a key pair, announces the public key first-hand, and
  signs every rating. Anyone may relay anything; receivers verify signatures.
- **Pros:** Full epidemic spread and complete history without trusting relayers.
- **Cons:** Public-key signatures in Lua 5.1 without native integers are slow (noticeable frame
  hitches per verification) and a large amount of vendored code. Key-to-name binding still needs a
  first-hand meeting, and a reinstall loses the key. Alts still inflate counts. Far too much
  machinery for smile and frown.

### 5. Guild notes as shared storage
- **Description:** Use officer notes or guild info text as a persistent shared store that guild
  members read on login.
- **Pros:** Persistent without anyone being online; no messaging at all.
- **Cons:** A few dozen characters per member, needs officer rights to write, guild only, and it
  defaces fields guilds use for other things. Solves one circle badly and the others not at all.

## Chosen Approach
**Approach 3.** It is the only one that covers group, guild and public with transports already
known to work, and it turns "public" from a channel into an audience.

### Rules the design holds
1. **Only friends relay.** Battle.net friends and `/wf trust` characters exchange their own
   ratings and what their friends told them, with notes, as today. Nobody else relays anything.
2. **Every other circle is first-hand.** From a guild member, group member or stranger the addon
   accepts only that sender's own opinions. The wire entry has no author; the author is the
   transport sender. (Exception: a friend may pass on a public rating they heard first-hand; it is
   stored as "Everyone, via that friend".)
3. **Notes stop at guild.** Group and Everyone carry the level only.
4. **The target never gets it.** Nothing about a player is sent to that player, and nothing about
   a group member is put on the party or raid channel: group exchange is whispered between the
   addon users in the group.
5. **Receiving an opinion never sends anything.** Only a hello is answered, once per peer per
   minute, and only inside a circle you turned on.
6. **Each circle is reciprocal and separately switched.** On means you send to it and listen to
   it. Friends on by default; Guild, Group and Everyone are chosen on a first-run panel.

### Data
- `db.ratings[target][author] = { r, t, n, rt, src }`: you, friends and guild. `src` is
  `"self"`, `"friend"` or `"guild"`, local only, never lowered once set. Friends are sent `self`
  and `friend` entries; guild peers are sent `self` entries only (today they get the whole pool).
- `db.public[target][author] = { r, t, rt, via }`: Everyone. No notes. `via` is the friend who
  relayed it, or nil when heard first-hand. Capped (300 per author, 5000 total, oldest `rt`
  evicted) and expired after 180 days. A clear deletes the entry. Hidden when the same
  (target, author) exists in `db.ratings`.
- `ns.session.group[target][author] = { r, t }`: Group. Memory only, wiped when the group ends.
- `db.encounters[key] = { n, last, where }`: who you grouped with. Capped at 500 players.
- `db.ignored[key] = true`: raters you muted. Their opinions are dropped on receipt and hidden in
  Guild, Group and Everyone. With `distrustFrowned` on, raters you gave a frown are hidden there too.

### Wire
`PROTOCOL_VERSION` stays 1 and `H`, `S`, `D`, `R` keep their format, so friends on 0.2.0 keep
syncing. Additions that old clients ignore (`HandleMessage` drops unknown `m`, `Comms.lua:441`):
- `H` gains `f`: bit 1 = Group on, bit 2 = Everyone on.
- `O` opinions: `{ m="O", e={ {g, r, t, p}, ... }, k=myKey }`. The sender's own ratings, no
  author, no note. `p = 1` marks an entry the author shares with Everyone (the receiver may keep
  it in `db.public`); without it the entry is group-only and lives in the session. From a friend
  an entry may carry `a` (a public rating they heard first-hand).
- `Q` query: `{ m="Q", g={names} }`, used only on the optional public channel.

### Group flow
1. Roster changes: hello on PARTY / RAID as today, now carrying `f`.
2. A hello from a roster member with Group on is answered with a whispered `O`: my ratings of
   the other roster members (never the recipient). If both sides have Everyone on, a second `O`
   carries my newest 100 public ratings of anyone: the swap that builds public history.
3. A member joining later triggers an `O` about them to the peers already known.
4. At most 10 group peers per group; in a larger raid the rest are skipped.
5. A chat line warns once per member per group when any circle has a frown for them.
6. When the group ends the session table is wiped, the roster is written to `db.encounters`, and
   the "Rate your group" panel offers the members you have not rated.

## Tasks

### 0. In-game spike (results go into Notes; nothing here blocks phases 1 to 3)
- [x] In a party of two non-friend characters, both with `/wf debug` on, record the exact sender
  string of a PARTY and of a WHISPER addon message (first name only, both names, realm suffix).
- [ ] Record whether an addon WHISPER to a non-friend party member is delivered when addressed by
  first name, and when addressed by both names.
- [ ] Inside a dungeon, record whether `UnitFullName("party1")` is readable or secret, during and
  outside a boss fight, and which of `ENCOUNTER_END`, `LFG_COMPLETION_REWARD`,
  `CHALLENGE_MODE_COMPLETED`, `SCENARIO_COMPLETED` fire.
- [ ] Record whether `/run C_ChatInfo.SendAddonMessage("WFSPIKE","hi","CHANNEL",GetChannelName("WowFriendlyEveryone"))`
  reaches a second account after both ran `JoinTemporaryChannel`. This decides phase 6 only.

### 1. Stores (pure Lua, testable offline)
- [x] `WowFriendly/Ratings.lua`: document `src` in the header; add `Ratings.SRC_RANK =
  { self = 3, friend = 2, guild = 1 }`; give `Ratings.Merge` a fifth parameter `src` and keep the
  higher-ranked `src` of existing and incoming; `Ratings.Set`, `SetNote` and `Clear` write
  `src = "self"`.
- [x] `Ratings.EntriesSince(db, t, audience)`: `audience = "friend"` returns `self` and `friend`
  entries, `"guild"` returns `self` entries only; `Ratings.ToTable` exports `self` and `friend`.
- [x] `Ratings.OwnAbout(db, me, targets)` returns my live rated entries (level only) for a list of
  targets; `Ratings.OwnNewest(db, me, limit)` returns my newest rated entries.
- [x] `WowFriendly/Core.lua` `initDB` (line 168): `DB_VERSION = 2`; migrate existing entries to
  `src = "self"` when the author matches the player, else `"friend"`; create `db.public`,
  `db.encounters`, `db.ignored`.
- [x] New `WowFriendly/Public.lua`: `Public.Merge(db, target, author, entry, via)` (validates
  level and time, drops notes, refuses ignored authors, deletes on `r = 0`, last writer wins),
  `Public.Get`, `Public.Enforce(db)` (per-author cap 300, total cap 5000, 180-day expiry),
  `Public.Drop(db)`, `Public.Count(db)`.
- [x] New `WowFriendly/Reputation.lua`: `Reputation.For(db, session, key, opts)` returns
  `{ circles = { you, friends, guild, group, everyone }, encounters }`, each circle with `counts`,
  `notes`, `entries` sorted newest first, and `frowns` (the negative entries, two frowns before
  one frown, then newest first); an author is placed in the closest circle only;
  ignored and (when `distrustFrowned`) frowned-at authors are left out of guild, group and
  everyone. `Reputation.HasFrown(rep)` for the group warning.
- [x] Add `Public.lua` and `Reputation.lua` to `WowFriendly/WowFriendly.toc` after `Ratings.lua`
  and to `MODULES` in `tests/run.lua` (line 187).
- [x] Tests: `src` never lowers; guild audience gets only own entries; migration; every
  `Public.Merge` outcome; caps and expiry; `Reputation.For` placement, dedup and ignore rules;
  `frowns` order (worst first, then newest) with an old frown among many newer smiles.

### 2. Sync split and the friend / guild circles
- [x] Split `WowFriendly/Comms.lua` into `Comms.lua` (encoding, lockdown queue, send primitives,
  `OnAddonMessage` / `OnBNMessage` dispatch, lines 59-242 and 462-496), `Trust.lua` (roster
  tracking, `Trust.Classify`, peers, lines 244-326) and `Sync.lua` (`H`/`S`/`D`/`R` handlers and
  hellos, lines 328-620). Update the TOC and `MODULES`. Existing tests must pass unchanged.
- [x] `Trust.Classify`: track the current group roster on `GROUP_ROSTER_UPDATE`; return `"group"`
  for a sender in the roster when `shareGroup` is on and no closer circle matches.
- [x] `HandleMessage`: allow-list per circle: bnet / friend get `H S D R O`; guild gets `H S D R`;
  group gets `H O`; anything else is dropped before `RememberPeer`.
- [x] `MergeEntries` (line 346) passes `ctx.trust` mapped to `src`; `OnSince` (line 384) calls
  `EntriesSince` with the peer's audience; guild `R` and `D` accept only entries whose author
  matches the sender.
- [x] `HelloPayload` (line 332) adds `f`; `RememberPeer` stores the peer's flags.
- [x] Tests: a guild peer never receives a friend's rating or note; a guild peer's relayed entry
  is dropped; a 0.2.0-format friend still syncs both ways; a group-trust `S`, `D` or `R` is dropped.

### 3. Group circle
- [x] New `WowFriendly/Meet.lua`: `Meet.OnHello(ctx)` sends the whispered `O` described under
  Group flow (roster targets minus the recipient, `p` set when `shareEveryone` is on), once per
  peer per roster member, at most 10 peers per group.
- [x] `Meet.OnOpinions(msg, ctx)`: author is `ctx.peerKey`; skip entries about me or about the
  author; group trust stores into `ns.session.group`, or `Public.Merge` when `p` is set and my
  `shareEveryone` is on; friend trust with `a` and `p` stores with `via`. Sends nothing.
- [x] Roster handling: a new member triggers an `O` about them to known group peers; leaving the
  group wipes `ns.session.group` and the per-peer "told" sets.
- [x] Group warning: when a roster member first has a frown in any circle, print one line with
  the circle names and counts, naming each friend and guild member who frowned and their note
  ("Friends: two frowns from Jaina Proudmoore: ninja looted the sword"); setting `groupAlerts`,
  default on.
- [x] `ns.Rate` (`Core.lua:246`): after `Comms.Broadcast`, call `Meet.OnMyRatingChanged(key, entry)`
  to whisper the change to group peers when the target is in the roster.
- [x] Tests: two strangers in a party exchange only their own ratings of the third member; the
  rated member receives nothing; no note crosses; nothing goes out on PARTY except hellos; an
  `O` causes no outbound message; the session is empty after the group ends; the 10-peer cap.

### 4. Encounters and rating after the group
- [x] New `WowFriendly/Encounters.lua`: snapshot readable roster names on `GROUP_ROSTER_UPDATE`;
  on leaving a group that lasted at least 10 minutes or saw a completion event (list from the
  spike), write `db.encounters`; cap 500, oldest `last` evicted.
- [x] New `WowFriendly/UI/Group.lua`: a panel with one row per member (name, their reputation
  summary, four rating buttons, note button). Opened by `/wf group` for the current group, and
  shown automatically after a group ends for members you have not rated, once messaging and
  combat lockdown are over; setting `promptAfterGroup`, default on.
- [x] `WowFriendly/Commands.lua`: add `handlers.group` and its `USAGE` line.
- [x] Tests: encounter counting, the cap, short groups not recorded, secret names skipped.

### 5. Everyone circle (no channel needed)
- [x] `Meet.OnHello`: when both sides have Everyone on, send a second `O` with
  `Ratings.OwnNewest(db, me, 100)`, all flagged `p`, never including the recipient as target.
- [x] `Sync.lua`: to friend peers whose flags show a version that understands `O`, relay public
  entries heard first-hand (`via == nil`) as `O` with `a` and `p`, on the same since / delta
  schedule.
- [x] `Comms.SetEveryone(enabled)`: off calls `Public.Drop` and fires `RATING_CHANGED`.
- [x] `/wf ignore <name>`, `/wf unignore <name>`, `/wf ignored` in `Commands.lua`; ignoring
  deletes that author's entries from `db.public` and the session.
- [x] Run `Public.Enforce` at login and after each merged `O`.
- [x] Tests: swap only when both opted in; a stranger cannot place an entry under another name;
  a friend's relay is stored with `via`; a stranger's entry carrying `a` is dropped; unticking
  drops public data and keeps friends' data; ignore and `distrustFrowned` hide and drop.

### 6. Optional public channel (only if the spike's last item passed)
- [x] `WowFriendly/Channel.lua`: join `WowFriendlyEveryone` after the default channels when
  `shareEveryone` is on; send an `O` (flagged `p`) when my own rating level changes; on a new
  roster member or `/wf who`, send one `Q` per target per 10 minutes; answer a `Q` with my own
  matching ratings after a random 1 to 5 second delay. Channel messages get first-hand public
  handling only and never reach `HandleMessage`.
- [x] Tests: listening never sends except a `Q` answer; forged author impossible; with the
  channel absent every earlier test still passes.

### 7. Presentation
- [x] `WowFriendly/Tooltip.lua` `AddLines` (line 6): render from `Reputation.For` in the five-row
  layout above; Everyone shows counts, and names when Shift is held; last line from
  `db.encounters`.
- [x] Tooltip author lines for Friends and Guild: list every entry in `frowns` first, by name
  with its note, exempt from `MAX_AUTHOR_LINES` (line 4); the limit applies to the remaining
  entries, whose overflow line reads "... and N more smiles" (or "more" when notes are among
  them). With `showAuthors` off, frown authors are still named. Group and Everyone name their
  frown authors when Shift is held, frowns first.
- [x] Tests (load `Tooltip.lua` as the existing tooltip tests do): seven friend ratings where the
  single frown is the oldest still show that friend's name and note; two frowns sort above one
  frown; the frown author is named with `showAuthors` off.
- [x] `ns.Who` (`Core.lua:328`): print the same circles with every author named, frowns first
  within each circle.
- [x] `WowFriendly/UI/Group.lua` and `UI/List.lua` rows: show the frown authors' names next to the
  summary counts.
- [x] `WowFriendly/UI/List.lua`: circle filter (All, Mine, Friends, Guild, Everyone, Grouped with)
  and a circle label on each author chip.
- [x] `WowFriendly/Menu.lua` `BuildMenu` (line 40): add "Ignore this player's ratings" /
  "Stop ignoring".
- [x] `WowFriendly/UI/Options.lua` `SECTIONS` (line 10): Sharing becomes four rows (Friends, Guild,
  My group, Everyone), each tooltip stating what is sent and to whom; add `groupAlerts`,
  `promptAfterGroup`, `distrustFrowned`. Add the defaults to `ns.defaults` (`Core.lua:29`).
- [x] First-run panel (shown once, flag in `db.settings`): the four sharing rows with one sentence
  each, plus `/wf everyone|group|guild on|off` commands for clients without the Settings API.
- [x] `/wf status`: one line per circle with on / off and how many ratings it holds.
- [x] `README.md`: rewrite the opening and the Sharing section around the five circles and the
  six rules; document the group panel, ignore, and that public ratings are named and visible to
  anyone running the addon; update commands, settings and the in-game checklist.

### 8. Verify and ship
- [x] Run `scripts/check.sh` after each phase and fix failures.
- [ ] Run `scripts/deploy.sh` after each phase; in game, with two non-friend characters: party up,
  confirm the Group row and the warning line, leave and rate from the panel, then tick Everyone
  on both, regroup and confirm the Everyone row with names in `/wf who`.
- [x] Add `docs/changelog/2026-12-16-reputation-circles.md`.

## Notes
- This supersedes `.claude/plans/2026-11-12-public-rating-broadcast.md` (still `status: created`).
  Mark it superseded before running `/execute-plan` so only one plan is active.
- Phases 1 to 5 use only transports the addon already uses. Phase 6 is the only part that depends
  on custom-channel addon messages.
- Behaviour change for existing users: guild peers stop receiving friends' ratings and notes and
  get only your own. This fixes a leak in the current design and belongs in the changelog.
- Sender form is unverified. The test harness delivers first name plus realm (`tests/run.lua:151`).
  If live senders carry the first name only, a public author is identified by the claimed `k`
  checked against the sender's first name, which lets a player with the same first name pose as
  another. Spike item 1 settles this; if it is first name only, say so in the README.
- Named public ratings are readable by the rated player (they can run the addon, or a modified
  one, in any group). The first-run panel and the Everyone tooltip must say this plainly.
- Alts still inflate Everyone counts. The defence is that raters are named and can be ignored.
- Open question: a per-rating "keep private" flag, so one rating can stay out of Group and
  Everyone. Cheap to add in phase 3 (a local `x` field skipped by `OwnAbout` / `OwnNewest`); left
  out until asked for.
- Open question: defaults for Guild and Group on the first-run panel. Plan assumes all three
  wider circles start unticked and the panel asks.
- **Execution, 2026-12-17.** Phases 1 to 5 and 7 are built and covered by `tests/run.lua`
  (700 assertions, all passing). Still open, all needing the live client:
  - Phase 0 (the spike) was not run: it needs two characters in game.
  - Phase 6 (public channel) was not built: it is conditional on spike item 4.
  - Phase 8: `scripts/deploy.sh` was run (the build is in the AddOns folder); the in-game
    walk-through with two non-friend characters is not done. README checklist items 9 and 10
    describe it.
- **2026-12-17, later: the user cannot log in two characters**, so phase 0 as written and the
  two-character walk-through in phase 8 cannot be done, and asked to go on without them.
  - `/wf spike` (`Spike.lua`) replaces most of phase 0 with one character: addon whispers to
    yourself by first name, by both names and by Name-Realm (items 1 and 2), and your own echo
    on PARTY (in any party) and on the custom channel (item 4). Item 3 and the completion events
    are noted passively while playing. Everything lands in `WowFriendlyDB.spike`
    (`WTF/Account/<account>/SavedVariables/WowFriendly.lua`), readable from this checkout after a
    `/reload`. An echo to yourself shows the message travels; it does not prove a non-friend
    receives a whisper.
  - Phase 6 was built without the spike's go-ahead, with the gate moved to run time: the
    channel module sends an empty `Q` after joining and gives the channel up for the session
    when its own echo does not return within 30 seconds. The self-echo test treats a sender
    whose first name equals ours as ourselves, so a namesake's messages are dropped.
  - On the channel the target of a rating cannot be left out of a broadcast (rule 4 holds for
    storage and display, not for the wire). README and the module header say so.
  - Phase 0 boxes stay unticked: no result has been recorded yet.
- **Spike results, 2026-12-17** (`/wf spike`, one character, build 16001, not in a group; read
  from `WowFriendlyDB.spike`):
  - `UnitFullName("player")` returns first name, surname. `GetNormalizedRealmName()` is `""`.
  - Item 1, WHISPER: the sender string is `First Last`, no realm suffix. The same on CHANNEL.
    PARTY not measured (no group); run `/wf spike` in any party to fill that in.
  - Item 2: an addon whisper addressed by first name alone, or as `Name-`, was accepted by the
    API (result 0) and never delivered. Addressed with both names it was delivered. Measured on
    a whisper to oneself; delivery to a non-friend group member is still unproven.
  - Item 4: an addon message on `WowFriendlyEveryone` echoed back to its sender, so the channel
    carries addon messages. A second account receiving it is not proven, but nothing else
    depends on it and the module's own echo check agrees.
  - Item 3 and the completion events: no data yet; noted passively in `db.spike.roster` and
    `db.spike.events` the next time the character is in an instance group.
- **Second spike run, 2026-12-17, in a party** (same character, build 16001):
  - Item 1, PARTY: the sender string is `First Last`, no realm, the same as WHISPER and
    CHANNEL. Item 1 is answered for all three; the code already assumes this form.
  - Party member names were readable outside an instance (`world:readable`, 2 roster reads).
    Nothing yet from inside an instance or a boss fight, and no completion event has fired.
  - The only addon traffic seen was the character's own echo (1 on PARTY, 5 on CHANNEL), so
    there is still no evidence either way on a whisper reaching a non-friend group member.
  - The first-run panel was shown and all four circles are on in the saved settings; the
    Settings and Welcome UI ran on the live client without stopping the addon from loading.
- **Closed 2026-12-17 with these boxes left unticked on purpose.** The user cannot log in two
  characters and asked to go on without that, so they are waived, not done:
  - Phase 0, item 2 (addon whisper to a non-friend party member): answered only for a whisper
    to oneself. The Group circle rests on it.
  - Phase 0, item 3 (names readable in a dungeon, completion events): no data; `db.spike.roster`
    and `db.spike.events` fill in when the character next runs an instance.
  - Phase 0, item 4 (channel message reaching a second account): own echo only.
  - Phase 8, in-game walk-through with two non-friend characters (README checklist 9 and 10).
  When another addon user on this build groups with the character, read
  `WTF/Account/<account>/SavedVariables/WowFriendly.lua` after a `/reload` to settle them.
- **Two-account spike, 2026-12-17** (Rhale on the full account, Johanin Vail on a free-trial
  account, partied; both files read from `WTF/Account/*/SavedVariables/WowFriendly.lua`):
  - The trial account reports `IsTrialAccount` and `IsRestrictedAccount` true. Every addon
    message it sent (4 on PARTY, 2 on CHANNEL, a whisper to itself) returned success and was
    dropped: it saw no echo of its own and the full account received none of them. **A trial
    account can listen but not speak.**
  - Full account to trial account works on PARTY and on the custom channel: Johanin received
    Rhale's spike messages on both. That settles item 4: a channel addon message reaches a
    second account.
  - Johanin received one hello from Rhale and classed it untrusted. Most likely it arrived
    before `/wf group on` was typed there; the counter now records the Group setting and roster
    size so the next run can tell.
  - Still open: item 2 in the one direction that can be tested, a whisper from the full account
    to a non-friend party member. `/wf spike` now whispers each group member and the receiving
    client counts it (`spike w:party on WHISPER from others`).
  - Seen in passing: switching a circle on mid-group reaches nobody until the roster changes,
    because the other members do not say hello again.
- **Consequences applied** (the user also corrected this directly: names are first and last
  name with no server):
  - The test harness's server now sends `First Last` and delivers a whisper only to the full
    name; it used to send `Name-Forever` and accept first names (the note above about
    `tests/run.lua:151` is obsolete, and so is the worry about first-name-only senders).
  - `Sync.HelloFriends` no longer also whispers the first name; `/wf spike` whispers the full
    name only. Those were the in-game "no such player" errors.
  - Friends are trusted by exact name (`Identity.FindExact`). A trusted entry without a surname
    trusts nobody, `/wf trust` asks for both names, `/wf trusted` points such entries out.
  - `Identity.StripRealm` only removes this client's own realm name, which is empty on Forever,
    so a hyphenated surname is no longer cut off.
- `.claude/plans/2026-11-12-public-rating-broadcast.md` is not in the repository (not in
  `.claude/plans/`, its archive, or git history), so there was nothing to mark superseded.
- Decisions made while building, where the plan left room:
  - **Friends switch.** The four Sharing rows are `shareFriends`, `shareGuild`, `shareGroup`,
    `shareEveryone`. `syncBattleNet` and `syncTrusted` are kept as sub-switches of Friends (under
    Advanced) so nobody's existing choice is widened or silently turned off.
  - **`src` is raised even when the incoming copy loses on time** (a guild member's rating later
    confirmed by a friend becomes `friend`). Version-1 entries migrate to `self` / `friend`;
    entries that actually came from the guild under 0.3.0 cannot be told apart and become `friend`.
  - **Public expiry counts from when a rating was last heard** (`rt`), and hearing the same
    rating again refreshes it. A public clear deletes the entry; there are no public tombstones,
    so a clear does not travel through a friend's relay (the relayed copy expires instead).
  - **`f` also rides on `S`**, so a friend who was never sent our hello still learns our circles
    and the public relay works in both directions on the first exchange. Old clients ignore it.
  - **A public rating about a current group member is stored in both the session and
    `db.public`**; the tooltip shows it under Group only (closest circle).
  - **The Meet exchange runs only with peers classified `group`.** A friend or guild member in
    the group already gets the same ratings through sync. If trust is one-sided (I trust them as
    a friend, they see me only as a group member) I receive their opinions but they get nothing
    from me about the group.
  - **`OwnAbout` matches targets by exact name**, like the tooltip does. A rating typed as a
    first name only (`/wf sad Arthas`) is not sent as a rating of "Arthas Menethil".
  - **The group roster keeps members whose names become unreadable** (secret) until every name
    is readable again, so a boss fight does not look like everyone leaving and wipe the session.
    A member who is never readable is not recorded in `db.encounters`.
  - **Completion events:** all four candidates are registered; the client skips the ones it does
    not have. `ENCOUNTER_END` counts only with success = 1.
  - **The after-group panel opens only for groups that were recorded** (ten minutes or a
    completion), so a 30-second group does not nag. `/wf group` works for any group.
  - **Group warning:** printed once per member per group, on roster changes and when an opinion
    arrives. It includes your own frown ("You: one frown: ...") when you meet someone again, but
    is not printed for a frown you give during the group.
  - **Tooltip:** a circle with a single voice names it on the row itself. Under Shift, Group and
    Everyone list up to 15 frowns and 5 smiles. The tooltip does not redraw when Shift is pressed
    while it is open; move the mouse off and on.
  - **List window:** at most 300 rows are drawn (rows are real frames); the count line asks for
    a filter beyond that.
  - `/wf welcome` reopens the first-run panel; `/wf friends on|off` exists next to the three
    commands the plan names.
- Found while building, not addressed: hellos go out on PARTY / RAID for the home group only, as
  before. Group Finder (instance) groups probably need `INSTANCE_CHAT`; add it to the spike.
  A `/reload` mid-group restarts the ten-minute clock for `db.encounters`.
- Out of scope: Group Finder applicant tooltips, nameplate badges, cross-raid exchange beyond 10
  peers, any server or companion app.
