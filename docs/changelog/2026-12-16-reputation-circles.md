# Reputation circles: WowFriendly rebuilt around who is speaking

**Date:** 2026-12-16 (built 2026-12-17)
**Plan:** `.claude/plans/2026-12-16-reputation-circles-rebuild.md`

## Summary

WowFriendly was a friends-only replicated store: one table of ratings, one trust gate, and every
trusted peer received the whole pool. It is now a reputation tracker with five circles, shown
closest voice first: **You, Friends, Guild, Group, Everyone**. A rating reaches you through a
circle and is stored and shown by the closest circle it arrived through. Only friends relay;
every other circle is heard first-hand, on a transport where the game server names the sender.
Everything still happens in addon messages inside the game.

The in-game spike (plan phase 0) and the walk-through with two non-friend characters (phase 8)
could not be run: there is no second character to test with. Instead `/wf spike` answers most of
the spike with one character, and the optional public channel (phase 6) was built to test itself
at run time and switch off when it does not work. The build is deployed to the local AddOns
folder; nothing here has been exercised in the game yet.

Released as version 0.4.0 (0.3.0, notes without a rating, was never released on its own and is
included).

## Behaviour changes for existing users

- **Guild members now receive only your own ratings and notes.** Up to 0.3.0 a guild member you
  synced with received the whole pool, including your friends' ratings and notes. That leak is
  closed, and in the other direction a guild member's message is accepted only for ratings they
  authored.
- The tooltip is laid out by circle instead of one mixed list, and `/wf who` prints the same
  circles.
- Export no longer includes ratings heard only from the guild.
- A first-run panel asks once which wider circles to turn on. Guild keeps its existing setting;
  My group and Everyone start off.

## Features

- **Five-circle tooltip.** One row per circle that has something, counts per level, no blended
  score. An author appears once, in the closest circle.
- **Frowns are always named.** In Friends and Guild every frown is listed first with name and
  note (two frowns before one frown, then newest), exempt from the line limit; only smiles are
  shortened ("... and 4 more smiles"). Frown authors are named even with *Show who gave each
  rating* off. Group and Everyone show counts, and names while Shift is held, frowns first.
- **Group circle.** In a group, addon users who turned My group on whisper each other their own
  ratings of the other members: level only, never to the rated member, never on the party
  channel. Held in memory and forgotten when the group ends. Capped at 10 peers per group.
- **Group warning.** One chat line per member per group when any circle has a frown for them,
  naming the friends and guild members who gave it and their notes.
- **Encounters.** The addon remembers who you grouped with (groups of ten minutes or more, or
  that finished something) and shows "Grouped with you 3 times, last 1 Dec (The Nexus)".
- **Rate your group panel.** `/wf group`, and automatically after a recorded group ends for the
  members you have not rated, once combat and the messaging lockdown are over.
- **Everyone circle.** Public ratings are named and carry no note. Two players who both opted in
  swap their newest 100 public ratings when they meet in a group; friends pass on public ratings
  they heard first-hand (shown as "via Friend"). Capped at 300 per rater and 5000 in total,
  dropped when not heard for 180 days, deleted when Everyone is turned off.
- **Public channel (optional).** With Everyone on the addon joins `WowFriendlyEveryone`,
  announces rating level changes, asks about new group members and `/wf who` lookups (once per
  player per ten minutes) and answers with its own ratings after a random 1 to 5 second delay.
  If its own first message does not echo back within 30 seconds it leaves the channel for the
  session. Channel messages get first-hand public handling only and never reach the sync
  handlers. A broadcast reaches the rated player too if they listen; their addon discards it.
- **`/wf spike`.** A one-character self-test: addon whispers to yourself under each spelling of
  your name, and your own echo on the party and on the channel. Results are printed and saved in
  `WowFriendlyDB.spike`, together with passive notes on sender name shapes, roster readability
  and completion events.
- **Ignore.** `/wf ignore`, `/wf unignore`, `/wf ignored` and a right-click menu entry drop and
  hide a rater in Guild, Group and Everyone. *Hide ratings from players I gave a frown* does it
  for everyone you frowned at. Friends are never hidden.
- **Commands.** `/wf group`, `/wf friends|guild|group|everyone on|off`, `/wf welcome`,
  `/wf status` with one line per circle.
- **List window.** Circle filter (All, Mine, Friends, Guild, Everyone, Grouped with), frown
  authors first, a circle label on each author.
- **Settings.** Sharing is four rows (Friends, Guild, My group, Everyone), each tooltip stating
  what is sent and to whom; new Groups section.

## Names

`/wf spike` on a live client (build 16001) settled the name form: senders arrive as `First Last`
with no realm, and a whisper is delivered only when addressed with both names. Accordingly:

- Hellos to trusted characters are whispered to the full name only. The extra attempt by first
  name, which produced "no such player" errors in game, is gone.
- A friend is trusted by exact name. A trusted entry without a surname no longer matches every
  player with that first name; `/wf trust` asks for both names and `/wf trusted` flags old
  entries that lack one.
- A `-suffix` is stripped from a name only when it is this client's own realm name (empty on
  Forever), so hyphenated surnames survive.
- The simulated server in `tests/run.lua` uses the same rules.

## Wire protocol

`PROTOCOL_VERSION` stays 1 and `H`, `S`, `D`, `R` keep their format, so friends on 0.2.0 and
0.3.0 keep syncing. Additions that old clients ignore:

- `H` and `S` carry `f`: 1 = Group on, 2 = Everyone on. A hello without `f` marks an old client,
  which is never sent `O`.
- `O` opinions: `{ m="O", e={ {g, r, t, p}, ... }, k }`. The sender's own ratings, no author
  field, no note. `p = 1` marks a rating shared with Everyone. A friend may add `a` to pass on a
  public rating they heard first-hand.
- Allowed per circle: friends `H S D R O`, guild `H S D R`, group `H O`. Anything else is
  dropped before the sender is remembered.

- `Q` query: `{ m="Q", g={names}, k }`, public channel only, answered with an `O`.

## Data

- `db.ratings[target][author]` gains `src` (`self`, `friend`, `guild`): local only, never sent,
  never lowered. `DB_VERSION` is 2; existing entries migrate to `self` or `friend`.
- New: `db.public`, `db.encounters`, `db.ignored`, and the in-memory `ns.session.group`.
- New settings: `shareFriends`, `shareGroup`, `shareEveryone`, `groupAlerts`,
  `promptAfterGroup`, `distrustFrowned`, `firstRunShown`.

## Refactoring

`Comms.lua` (710 lines) is split into `Comms.lua` (encoding, lockdown queue, send primitives,
dispatch), `Trust.lua` (guild and group rosters, `Trust.Classify`, peers) and `Sync.lua`
(hello / since / delta / rate, circle switches). The names other modules and the tests used on
`ns.Comms` are kept.

## Files

| File | Change |
| --- | --- |
| `WowFriendly/Ratings.lua` | `src` and `SRC_RANK`; `Merge` takes a source; audience filter in `EntriesSince` / `ToTable`; `OwnAbout`, `OwnNewest`, `CountBySrc`, `AssignSources` |
| `WowFriendly/Public.lua` | New. Everyone store: merge, caps, expiry, ignore, first-hand list |
| `WowFriendly/Reputation.lua` | New. `Reputation.For` (five circles, dedup, ignore rules, frowns order), `HasFrown`, `Ordered` |
| `WowFriendly/Comms.lua` | Reduced to transport; generic `SendList` for `D` and `O` |
| `WowFriendly/Trust.lua` | New. Rosters, classification into bnet / friend / guild / group, peers, roster events |
| `WowFriendly/Sync.lua` | New. Friend and guild exchange, per-circle allow-list, public relay to friends, circle switches |
| `WowFriendly/Meet.lua` | New. Group exchange, Everyone swap, opinions handler, group warning |
| `WowFriendly/Channel.lua` | New. Optional public channel: join, echo check, `O` on change, `Q` and its answer |
| `WowFriendly/Spike.lua` | New. `/wf spike` self-test and passive notes |
| `WowFriendly/Encounters.lua` | New. Who you grouped with |
| `WowFriendly/Core.lua` | Defaults, schema 2 and migration, `ns.session`, `ReputationFor`, `Who`, `SetIgnored`, text helpers |
| `WowFriendly/Tooltip.lua` | Five-row layout, frowns first and never cut, Shift for names |
| `WowFriendly/Menu.lua` | Ignore / stop ignoring; chat summary uses every circle |
| `WowFriendly/Commands.lua` | `group`, circle switches, `ignore` / `unignore` / `ignored`, `welcome`, per-circle `status` |
| `WowFriendly/UI/Options.lua` | Sharing as four rows, Groups section, Advanced sub-switches |
| `WowFriendly/UI/List.lua` | Circle filter, labelled author chips, frowns first, 300-row limit |
| `WowFriendly/UI/Group.lua` | New. Rate your group panel and the after-group prompt |
| `WowFriendly/UI/Welcome.lua` | New. First-run sharing panel |
| `WowFriendly/UI/Export.lua` | Import tags own entries `self` |
| `WowFriendly/WowFriendly.toc` | New files, new description |
| `tests/run.lua` | Harness: party / raid units, secret values, message log, frame mock, chat channel. 288 -> 773 assertions |
| `README.md` | Rewritten opening and Sharing section; group panel, ignore, public and named, commands, settings, checklist |
| `.luacheckrc` | New globals |

## Rationale

Adding "group" and "public" as more trust levels on one store would have needed a filter on
every send path, and one missed filter is a leak (the guild case shows it had already happened).
Making public a chat channel would have hung everything on a transport not verified on Forever.
Splitting by circle, with only friends relaying and every other circle first-hand, rules out
forged authors by construction (the message has no author field), keeps notes inside friends and
guild, never tells a player what was said about them, and builds public history by playing
together, with no background traffic.
