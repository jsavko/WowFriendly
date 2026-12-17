# WowFriendly

A World of Warcraft **Forever** addon that answers one question when you meet a player:
**what do the people I trust say about them, closest voice first?**

Tag any player with one or two smiles, or one or two frowns, and add a short note. Mouse over
them later and the tooltip shows what you said, what your friends said, what your guild said,
what the people in your current group say, and what everyone else says, in that order:

```
WowFriendly
You        😊  "great tank, patient"
Friends    😊😊 1   ☹ 1
   ☹ Jaina Proudmoore: "ninja looted the sword"
   😊😊 Uther Lightbringer
Guild      ☹ 2
   ☹ Varian Wrynn
   ☹ Anduin Wrynn: "left mid-fight"
Group      ☹☹ 1   hold Shift for names
Everyone   😊 4   ☹☹ 7   hold Shift for names
Grouped with you 3 times, last 1 Dec (The Nexus)
```

There is no blended score. The five circles are always shown in that order, each only when it
has something, and a rater appears once, in the closest circle they belong to. **Frowns are
always named:** in Friends and Guild every frown is listed first with the rater's name and note
(two frowns before one frown, then newest) and is never cut by the line limit, which only
shortens the list of smiles. A count never hides who said the bad thing.

Everything happens inside the game. There is no server and no companion program.

## Install

1. Download `WowFriendly-<version>.zip` from the
   [latest release](https://github.com/jsavko/WowFriendly/releases/latest).
2. Extract it into your Forever AddOns directory so you end up with:

   ```
   World of Warcraft/_forever_/Interface/AddOns/WowFriendly/WowFriendly.toc
   ```

3. Start the game (or `/reload`) and check that **WowFriendly** is enabled in the AddOns list.

Other players need the addon installed for their ratings to reach you. Battle.net friends are
in your Friends circle automatically; anyone else is added with `/wf trust Name Surname` on both
sides. On first login a panel asks which wider circles (Guild, My group, Everyone) you want; see
[Sharing](#sharing). Friends still on 0.2.0 keep syncing with you as before; they do not take
part in the Group and Everyone circles until they update to 0.4.0. Friends on 0.2.0 or older do
not see notes written without a rating, and friends on 0.1.0 do not see two-smile or two-frown
ratings.

Working from a checkout instead: `WowFriendly/` is the addon folder. `scripts/deploy.sh` syncs it
into the AddOns directory with `rsync` (`-n` for a dry run), and `scripts/package.sh` builds the
release zip into `dist/`. The TOC targets interface `16001` (Forever / Midnight 12.1 API).

## Rating players

| Action | How |
| --- | --- |
| Rate a player | Right-click their portrait or name, open **WowFriendly** and pick 😊😊 Very friendly, 😊 Friendly, ☹ Jerk or ☹☹ Big jerk |
| Same, from the keyboard | Bind **Two smiles**, **Smile**, **Frown** or **Two frowns at mouseover / target** under Key Bindings > WowFriendly |
| From chat | `/wf veryhappy`, `/wf happy`, `/wf sad` or `/wf verysad [name]`; short forms `/wf ++`, `/wf +`, `/wf -`, `/wf --` (no name means your target, then mouseover) |
| Add a note (no rating needed) | `/wf note Name Surname: text`, or **WowFriendly > Set note...** in the menu |
| Rate with a note in one go | `/wf sad Arthas Menethil: ninja looted the sword` |
| Clear your rating and note | `/wf clear [name]`, or **Clear my rating** / **Clear my note** in the menu |
| See what each circle said | Mouse over the player (hold Shift for the names behind Group and Everyone), or `/wf who [name]` |
| Rate the people you grouped with | `/wf group`, or the panel that opens after a group ends |
| Mute a rater | Right-click them > **WowFriendly > Ignore this player's ratings**, or `/wf ignore Name` |
| Browse everyone | `/wf list`, with a circle filter (All, Mine, Friends, Guild, Everyone, Grouped with) |

Names on Forever are `Firstname Surname`, with no realm. Always use both names: a rating typed
for a first name alone is kept under that first name and does not show on the player's tooltip,
and `/wf trust` refuses a name without a surname. Every rater's rating is kept separately. Each circle's row shows a count per level in
the order 😊😊, 😊, ☹, ☹☹ (for example `😊😊 1  😊 2  ☹☹ 1`) and then who said what, so a
disagreement stays visible instead of being averaged away. `/wf who` prints the same circles in
chat with every rater named, frowns first.

### After a group

The addon remembers who you grouped with (a group counts once it lasted ten minutes or finished
a boss, dungeon or scenario) and shows it as the last tooltip line. When such a group ends, the
**Rate your group** panel lists the members you have not rated yet, each with what your circles
already say about them, four face buttons and a note button. It waits until you are out of combat
and addon messaging is allowed again. `/wf group` opens the same panel at any time, for the
current group or the last one. Turn the automatic panel off under *Offer to rate my group
afterwards*.

While you are in a group, one chat line warns you the first time any circle has a frown for a
member, naming the friends and guild members who gave it:
`Arthas Menethil is in your group. Friends: two frowns from Jaina Proudmoore: ninja looted the sword; Everyone: ☹☹ 3`.

### Notes without a rating

A note does not need a smile or a frown. `/wf note Name Surname: text` and **Set note...** work
on anyone, rated or not. A note for a player you have not rated is saved on its own: it shows on
the tooltip, in `/wf list` and in `/wf who` as `Your Name: "text"` with no face, is counted
separately in the summary (`😊 2  1 note`), and syncs to your friends like a rating does.

- Rating the player later keeps the note.
- **Clear** (`/wf clear`, **Clear my rating** / **Clear my note**) removes rating and note together.
- Saving an empty note removes the note. If there was no rating, that clears the entry; if there
  was, the rating stays.
- Friends on 0.2.0 or older do not see a note-only entry (to them the player is simply unrated).
  After they update, the note reaches them the next time you edit it.

## Sharing

Four circles can hear your ratings. Each one is a separate switch, and each is reciprocal: on
means you send to it and listen to it.

| Circle | Who | What they get from you | Default |
| --- | --- | --- | --- |
| **Friends** | Battle.net friends, and characters you add with `/wf trust Name Surname` | Your ratings and notes, and what your friends told you | On |
| **Guild** | Guild members who run the addon and turned Guild on | Your own ratings and notes | Off |
| **My group** | Members of the group you are in who run the addon and turned My group on | Your ratings of the other group members, level only | Off |
| **Everyone** | Anyone you group with who also turned Everyone on, and through them their friends | Your ratings of anyone, level only, under your character's name | Off |

A panel asks about the three wider circles the first time you log in with this version. Change
them later in `/wf config`, or with `/wf friends|guild|group|everyone on|off` (`/wf welcome`
shows the panel again, `/wf status` shows all four with how many ratings each holds).

**Everyone means public and named.** A rating you share with Everyone carries your character's
name, so that people can ignore a rater they do not trust. Anyone running the addon who groups
with you can read it, and so can the player you rated (by running the addon, or a modified copy
of it). Notes are never public. Turning Everyone off deletes the public ratings you collected.

### The rules the design holds

1. **Only friends relay.** Friends exchange their own ratings and what their friends told them,
   with notes. Nobody else passes on anything they heard.
2. **Every other circle is first-hand.** From a guild member, a group member or a stranger the
   addon accepts only that sender's own ratings. Those messages have no author field at all: the
   author is whoever the game server names as the sender, so a rating cannot be forged under
   someone else's name. (One exception: a friend may pass on a public rating they heard
   first-hand. It is shown as `Name (via Your Friend)`.)
3. **Notes stop at guild.** My group and Everyone carry the level only.
4. **The target never gets it.** Nothing about a player is sent to that player, and nothing
   about a group member is put on the party or raid channel: the group exchange is whispered
   between the addon users in the group.
5. **Receiving a rating never sends anything.** Only a hello is answered, at most once per
   player per minute, and only inside a circle you turned on.
6. **Each circle is reciprocal and separately switched.**

### How it travels

On login, on group changes and when friends come online, the addon says hello over addon
channels (party, raid, guild, whisper) and Battle.net game data. Friends and guild members then
exchange what changed since they last synced; merging is last-writer-wins *per author*, so
nobody's rating overwrites someone else's, and a clear travels as a tombstone.

In a group, a hello from a member who has My group on is answered with one whisper holding your
ratings of the other members. What you hear this way is kept in memory only and forgotten when
the group ends. If both of you also have Everyone on, a second whisper swaps your newest 100
public ratings; that is how the Everyone circle fills up: by playing with people, with no
background traffic and no chat channel. Public ratings are capped (300 per rater, 5000 in total)
and dropped when not heard again for 180 days. In a raid the exchange is limited to 10 members.

**The public channel (optional carrier).** With Everyone on, the addon also joins a chat channel
named `WowFriendlyEveryone` (it is not added to your chat windows). There it announces a rating
when you change its level, asks about players who join your group or that you look up with
`/wf who` (each player at most once per ten minutes), and answers such a question with your own
rating after a random delay of 1 to 5 seconds. Listening never sends anything else. This lets
players who never group together hear each other. It follows the same rules, with one
difference a broadcast cannot avoid: the rated player, if they run the addon and have Everyone
on, receives the message about themselves (their addon discards it). Whether addon messages
travel on a custom channel on Forever is not confirmed, so the addon checks on itself: if its own
first message does not come back within 30 seconds it leaves the channel and stays off it for the
session. `/wf status` shows the result (`working`, `joined`, `no echo`). Nothing else depends on
the channel.

Changed in 0.4.0: **guild members now receive only your own ratings.** Before, a guild member
you synced with received the whole pool, including your friends' ratings and notes.

### Muting raters

**Ignore this player's ratings** (right-click menu) or `/wf ignore Name` drops everything that
rater told you through Guild, My group and Everyone, and hides and refuses it from then on
(`/wf unignore Name`, `/wf ignored`). *Hide ratings from players I gave a frown* does the same
for everyone you rated with a frown. Friends are never hidden: remove a friend with `/wf untrust`.
Alts can still inflate the Everyone counts; naming raters and letting you ignore them is the
defence.

Midnight blocks addon messaging during Mythic+ runs, PvP matches and boss encounters. Anything
you rate then is queued and sent once the restriction lifts.

### Offline fallback: export and import

`/wf export` shows a text string (Ctrl+C to copy). A friend pastes it into `/wf import`. This
works across anything the live sync cannot reach (offline friends, Discord, a reinstall). The
string holds your own ratings and your friends', not what only your guild or strangers told you.

## Settings

`/wf config` (or Options > AddOns > WowFriendly):

- **Tooltip:** show the lines at all, show who gave each rating (whoever frowned is named
  either way), show notes.
- **Sharing:** Friends, Guild, My group, Everyone (see above; each row's tooltip says what is
  sent and to whom).
- **Groups:** warn about group members with a frown, offer to rate my group afterwards, hide
  ratings from players I gave a frown.
- **Advanced:** whether Battle.net friends and trusted characters count as Friends, debug output.

## All commands

```
/wf veryhappy [name[: note]]   /wf happy [name[: note]]   (short: /wf ++, /wf +)
/wf verysad [name[: note]]     /wf sad [name[: note]]     (short: /wf --, /wf -)
/wf clear [name]               /wf note [name:] <text>    /wf who [name]
/wf list                       /wf group                  /wf status
/wf trust <Name Surname>       /wf untrust <name>         /wf trusted
/wf ignore <name>              /wf unignore <name>        /wf ignored
/wf friends on|off             /wf guild on|off           /wf group on|off
/wf everyone on|off            /wf welcome                /wf sync
/wf export                     /wf import                 /wf config
/wf debug                      /wf spike
```

`/wowfriendly` is an alias for `/wf`.

## Development

- `scripts/setup-lua.sh` builds a local Lua 5.1 into `.tools/` (no sudo) for the checks below.
- `scripts/check.sh` syntax-checks every addon file and runs `tests/run.lua`, which exercises the
  stores (ratings, public ratings, encounters), the five-circle reputation view, identity and
  command parsing, encoding, and a simulated multi-client network: friend sync (Battle.net, trust
  list, relays, a 0.2.0-format friend, lockdown queue, export/import), the guild circle (own
  ratings only), the group exchange (whispered, level only, never to the target, forgotten after
  the group), the Everyone swap, the public channel (including a client where it does not
  work), ignore, the tooltip rows, the right-click menu, the spike self-test, and every window
  built against a mock frame API.
- Modules: `Ratings` / `Public` / `Encounters` (stores), `Reputation` (the five circles),
  `Comms` (encoding, queue, transport), `Trust` (who a sender is, rosters), `Sync` (friends and
  guild), `Meet` (group and everyone), `Channel` (the optional public channel), `Spike`
  (`/wf spike`), then `Tooltip`, `Menu`, `Commands` and `UI/`.
- `scripts/make_icons.py` regenerates `Media/smile.tga` and `frown.tga`.
- `scripts/deploy.sh [-n]` copies the addon into the local Forever install.
- Libraries in `WowFriendly/Libs/` are the versions shipped by addons already running on Forever
  (LibStub, CallbackHandler-1.0, AceComm-3.0 r14 with ChatThrottleLib v32, LibSerialize v4,
  LibDeflate 1.0.2).

### In-game checklist (after `scripts/deploy.sh` and `/reload`)

1. `/dump select(4, GetBuildInfo())` prints `16001` and no addon errors appear.
2. `/wf debug` prints your key as `Firstname Surname` and shows what `UnitFullName("player")`
   returns on this client.
3. Target a player, `/wf verysad`, mouse over them: the tooltip shows `☹☹ 1`. Right-click
   them: the **WowFriendly** submenu lists the four levels (😊😊, 😊, ☹, ☹☹) plus Set note and
   Clear. Pick 😊 and the tooltip changes to `😊 1`.
4. Right-click a player you have not rated: the submenu still has **Set note...** and no Clear.
   Save a note: the tooltip shows `1 note` and `Your Name: "text"`, and the menu now offers
   **Edit note...** and **Clear my note**. Pick 😊: the note stays next to the smile.
5. `/wf list` opens the browser; **Clear** removes your rating and the tooltip updates.
6. `/wf export` on one character, `/wf import` on another: the ratings round-trip.
7. With a friend running the addon: group up, `/wf sync`, `/wf status` shows them as a peer and
   `/wf who` on a player they rated shows their entry under **Friends**. Repeat as Battle.net
   friends on different factions. If party whispers do not connect, `/wf trust` each other and
   sync again.
8. `/console addonChatRestrictionsForced 1`, rate someone (`/wf status` shows it queued), then
   `/console addonChatRestrictionsForced 0`: the queued rating is delivered.
9. With two characters that are **not** friends, both `/wf group on`, plus a third player in the
   party that one of them rated with a frown: the other sees the warning line in chat, a
   **Group** row on the third player's tooltip, and `/wf status` lists the peer as `group`.
   Leave the party: the Group row is gone. After ten minutes in a group, leaving it opens the
   **Rate your group** panel and the tooltip gains a `Grouped with you once` line.
10. Both `/wf everyone on`, regroup: each sees the other's ratings of other players in an
    **Everyone** row, with names under Shift and in `/wf who`. `/wf ignore` the other character:
    the row disappears. `/wf everyone off`: `/wf status` shows 0 public ratings.

`/wf spike` checks what this client does with addon messages using a single character: it
whispers an addon message to yourself and listens for your own echo on the party (when you are
in one) and on the public channel, then prints what arrived and under which sender name. The
results, plus what the addon notices while you play (sender name shapes, whether group names
were readable, which completion events fired), are saved in `WowFriendlyDB.spike`.

Verified this way on build 16001: senders arrive as `First Last` with no realm part on whisper,
party and channel,
`GetNormalizedRealmName()` is empty, a whisper is delivered only when addressed with both names
(not by first name alone), and an addon message on the custom channel comes back to its sender.

Also verified, with a second account: an addon message on the party channel and on the custom
channel reaches another account. **Free-trial accounts can listen but not speak:** every addon
message a trial account sends is accepted and then dropped by the server, so a trial account
sees other people's public ratings but cannot share its own or take part in the group exchange.

Not yet verified on a live client: whether an addon whisper reaches a group member who is not a
friend (the Group circle depends on it; `/wf spike` in a party whispers each member and their
client counts what arrives); whether group
member names stay readable inside instances and which completion events fire (`ENCOUNTER_END`,
`LFG_COMPLETION_REWARD`, `CHALLENGE_MODE_COMPLETED`, `SCENARIO_COMPLETED` are all listened
for); whether Group Finder (instance) groups need the `INSTANCE_CHAT` channel, which is not used
yet; the name form `GetGuildRosterInfo` returns. Also unverified: the exact `contextData` fields
of friend-list and chat menus, and the `StaticPopup` edit-box field name (both spellings are
handled).

## Not in this version

Nameplate and raid-frame badges, a minimap button, rating from the Group Finder applicant list,
localization, clearing a rating while keeping its note, exchange with more than 10 members of a
raid, a per-rating "keep private" switch.
