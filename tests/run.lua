-- WowFriendly offline tests. Runs under plain Lua 5.1 with a small WoW stub and a
-- simulated network so several "clients" can sync in-process.
--   .tools/lua tests/run.lua        (from the repository root)
package.path = "./?.lua;" .. package.path

local passed, failed = 0, 0
local function ok(cond, msg)
  if cond then passed = passed + 1 else
    failed = failed + 1
    print("FAIL: " .. msg)
    print(debug.traceback("", 2))
  end
end
local function eq(actual, expected, msg)
  if actual == expected then passed = passed + 1 else
    failed = failed + 1
    print(string.format("FAIL: %s (expected %s, got %s)", msg, tostring(expected), tostring(actual)))
    print(debug.traceback("", 2))
  end
end
local function section(name) print("== " .. name) end

---------------------------------------------------------------------------
-- WoW stub
---------------------------------------------------------------------------
local serverTime = 1700000000
local monoTime = 1000
local function advance(seconds)
  serverTime = serverTime + seconds
  monoTime = monoTime + seconds
end
function GetServerTime() return serverTime end
function GetTime() return monoTime end
local SECRET = {} -- stands in for a secret value: unreadable by addon code
function issecretvalue(v) return v == SECRET end
function GetRealZoneText() return "Elwynn Forest" end
-- Forever has no realm part: verified in game, GetNormalizedRealmName() is empty there.
-- The Identity section sets a realm to test the handling of clients that do have one.
local realmName = ""
function GetNormalizedRealmName() return realmName end
function GetRealmName() return realmName end
function GetBuildInfo() return "12.1.0", "0", "2026-11-04", 16001 end
date = os.date
time = function() return serverTime end
LE_PARTY_CATEGORY_HOME = 1
BNET_CLIENT_WOW = "WoW"
WOW_PROJECT_ID = 20
SlashCmdList = {}
StaticPopupDialogs = {}
UISpecialFrames = {}
C_EventUtils = { IsEventValid = function() return true end }
C_Timer = { After = function(_, fn) fn() end, NewTicker = function() end }

local lockdown = false
C_ChatInfo = {
  InChatMessagingLockdown = function() return lockdown end,
  RegisterAddonMessagePrefix = function() end,
}

local LAST_PRINT, PRINTS = nil, {}
DEFAULT_CHAT_FRAME = { AddMessage = function(_, msg)
  LAST_PRINT = msg
  PRINTS[#PRINTS + 1] = msg
  if os.getenv("WF_VERBOSE") then print("   " .. msg) end
end }

-- Simulated world: which client is "running" right now decides what the unit APIs return.
local network = { clients = {}, current = nil, pending = {} }
local units = {} -- unit token -> { name, surname } for the current client

-- Group unit tokens resolve to the other clients in the same party ("party1".."party4"),
-- or to every client of the group including the player when it is a raid ("raid1"..).
local function groupMembers(includeSelf)
  local cur, list = network.current, {}
  if not cur or not cur.party then return list end
  for _, c in pairs(network.clients) do
    if c.party == cur.party and (includeSelf or c ~= cur) then list[#list + 1] = c end
  end
  table.sort(list, function(a, b) return a.name < b.name end)
  return list
end
local function groupUnit(unit)
  local cur = network.current
  if not cur or type(unit) ~= "string" then return nil end
  local kind, i = unit:match("^(%a+)(%d+)$")
  if kind == "party" and not cur.raid then return groupMembers(false)[tonumber(i)] end
  if kind == "raid" and cur.raid then return groupMembers(true)[tonumber(i)] end
  return nil
end
function UnitExists(unit) return unit == "player" or units[unit] ~= nil or groupUnit(unit) ~= nil end
function UnitIsPlayer(unit)
  if unit == "player" then return true end
  if units[unit] then return units[unit].player ~= false end
  return groupUnit(unit) ~= nil
end
function UnitFullName(unit)
  if unit == "player" then return network.current.name, network.current.surname end
  local u = units[unit] or groupUnit(unit)
  if u then return u.name, u.surname end
end
function IsInGroup() return network.current.party ~= nil end
function IsInRaid() return network.current.raid == true end
function IsInGuild() return network.current.guild ~= nil end
function GetNumGuildMembers()
  local n = 0
  for _, c in pairs(network.clients) do if c.guild and c.guild == network.current.guild then n = n + 1 end end
  return n
end
function GetGuildRosterInfo(i)
  local list = {}
  for _, c in pairs(network.clients) do if c.guild and c.guild == network.current.guild then list[#list + 1] = c end end
  table.sort(list, function(a, b) return a.name < b.name end)
  local c = list[i]
  return c and c.key or nil
end
function BNGetNumFriends() return #network.current.bnFriends end
C_BattleNet = {
  GetFriendNumGameAccounts = function() return 1 end,
  GetFriendGameAccountInfo = function(i)
    local friend = network.current.bnFriends[i]
    return { clientProgram = "WoW", isOnline = friend.online ~= false, gameAccountID = friend.bnID, wowProjectID = 20 }
  end,
}

function CreateFrame(_, name)
  local f = { events = {}, scripts = {}, name = name }
  function f:RegisterEvent(e) self.events[e] = true end
  function f:UnregisterEvent(e) self.events[e] = nil end
  function f:SetScript(k, fn) self.scripts[k] = fn end
  function f:Fire(e, ...) if self.events[e] and self.scripts.OnEvent then self.scripts.OnEvent(self, e, ...) end end
  return f
end

-- Real libraries (pure Lua): LibStub, LibDeflate, LibSerialize.
assert(loadfile("WowFriendly/Libs/LibStub/LibStub.lua"))()
assert(loadfile("WowFriendly/Libs/LibDeflate/LibDeflate.lua"))()
assert(loadfile("WowFriendly/Libs/LibSerialize/LibSerialize.lua"))()

-- Fake AceComm and ChatThrottleLib routing through the simulated network.
local LOADING_CLIENT
local FakeAceComm = LibStub:NewLibrary("AceComm-3.0", 14)
function FakeAceComm:Embed(target)
  target.owner = LOADING_CLIENT
  target.RegisterComm = FakeAceComm.RegisterComm
  target.SendCommMessage = FakeAceComm.SendCommMessage
end
function FakeAceComm:RegisterComm(_, fn) self.owner.commHandler = fn end
function FakeAceComm:SendCommMessage(prefix, text, dist, target)
  assert(#text <= 255 * 40, "unreasonably large addon message")
  network.pending[#network.pending + 1] = { from = self.owner, kind = "ADDON", prefix = prefix, text = text, dist = dist, target = target }
end
ChatThrottleLib = {
  BNSendGameData = function(_, _, prefix, text, chattype, id)
    assert(chattype == "WHISPER")
    assert(#text <= 255, "BN message over 255 bytes: " .. #text)
    network.pending[#network.pending + 1] = { from = LOADING_CLIENT, kind = "BN", prefix = prefix, text = text, target = id }
  end,
}

local function as(client, fn, ...)
  local prev = network.current
  network.current = client
  LOADING_CLIENT = client
  local results = { pcall(fn, ...) }
  network.current = prev
  LOADING_CLIENT = prev
  if not results[1] then error(results[2], 2) end
  return unpack(results, 2)
end

local function findClient(nameOrKey)
  -- A whisper is delivered only when addressed with both names (verified in game).
  if type(nameOrKey) ~= "string" then return nil end
  for _, c in pairs(network.clients) do
    if c.key == nameOrKey then return c end
  end
end

local function deliver(msg)
  local sender = msg.from.key -- the server form on Forever: "First Last", no realm
  network.log = network.log or {}
  network.log[#network.log + 1] = msg
  if msg.kind == "BN" then
    for _, c in pairs(network.clients) do
      if c.bnID == msg.target then
        as(c, function() c.ns.frame:Fire("BN_CHAT_MSG_ADDON", msg.prefix, msg.text, "WHISPER", msg.from.bnID) end)
      end
    end
  elseif msg.dist == "WHISPER" then
    local c = findClient(msg.target)
    if c and c ~= msg.from then as(c, function() c.commHandler(msg.prefix, msg.text, "WHISPER", sender) end) end
  elseif msg.dist == "PARTY" or msg.dist == "RAID" then
    for _, c in pairs(network.clients) do
      if c.party and c.party == msg.from.party then
        as(c, function() c.commHandler(msg.prefix, msg.text, msg.dist, sender) end)
      end
    end
  elseif msg.dist == "CHANNEL" then
    -- A chat channel reaches everyone who joined it, the sender included.
    if network.channelCarriesAddon then
      for _, c in pairs(network.clients) do
        if c.channel then as(c, function() c.commHandler(msg.prefix, msg.text, "CHANNEL", sender) end) end
      end
    end
  elseif msg.dist == "GUILD" then
    for _, c in pairs(network.clients) do
      if c.guild and c.guild == msg.from.guild then
        as(c, function() c.commHandler(msg.prefix, msg.text, "GUILD", sender) end)
      end
    end
  end
end

local function flush(limit)
  local n = 0
  while #network.pending > 0 do
    local msg = table.remove(network.pending, 1)
    n = n + 1
    assert(n < (limit or 500), "network did not settle")
    deliver(msg)
  end
  return n
end

local MODULES = { "Core", "Identity", "Ratings", "Public", "Reputation", "Comms", "Trust", "Sync", "Meet", "Channel", "Spike", "Encounters", "Commands" }
local function NewClient(name, surname, opts)
  opts = opts or {}
  local client = { name = name, surname = surname, key = name .. " " .. surname, bnID = opts.bnID, bnFriends = opts.bnFriends or {}, party = opts.party, guild = opts.guild }
  client.raid = opts.raid
  network.clients[client.key] = client
  LOADING_CLIENT = client
  network.current = client
  local ns = {}
  for _, file in ipairs(MODULES) do
    local chunk = assert(loadfile("WowFriendly/" .. file .. ".lua"))
    chunk("WowFriendly", ns)
  end
  client.ns = ns
  WowFriendlyDB = opts.db
  ns.frame:Fire("ADDON_LOADED", "WowFriendly")
  client.db = ns.db
  eq(ns.Identity.SelfKey(), client.key, "self key for " .. client.key)
  ns.frame:Fire("PLAYER_LOGIN")
  network.current = nil
  LOADING_CLIENT = nil
  return client
end

local function rating(client, target, author)
  return client.ns.Ratings.GetByAuthor(client.db, target, author)
end

-- Starts a section with an empty world.
local function reset()
  network.clients, network.pending, network.log = {}, {}, {}
  units = {}
  PRINTS = {}
end

-- The decoded table of a logged or pending message.
local function decoded(msg)
  local text = msg.text
  if msg.kind == "BN" and text:sub(1, 1) == "\004" then text = text:sub(2) end
  return msg.from.ns.Comms.Decode(text)
end

-- Calls fn(msg, tbl) for every message delivered since the log was last cleared.
local function eachLogged(fn)
  for _, msg in ipairs(network.log or {}) do fn(msg, decoded(msg)) end
end

-- True when a decoded message says anything about the named player.
local function mentions(tbl, name)
  if type(tbl) ~= "table" or type(tbl.e) ~= "table" then return false end
  if tbl.e.g == name then return true end
  for _, e in ipairs(tbl.e) do
    if type(e) == "table" and e.g == name then return true end
  end
  return false
end

-- Hands a hand-made message to a client as if `from` had sent it on an addon channel.
local function inject(to, from, tbl, dist)
  as(to, function()
    to.commHandler("WOWFRIENDLY", from.ns.Comms.Encode(tbl), dist or "WHISPER", from.key)
  end)
end

-- Fires the roster event on each client, as the game does when a group changes.
local function rosterUpdate(...)
  for _, c in ipairs({ ... }) do
    as(c, function() c.ns.frame:Fire("GROUP_ROSTER_UPDATE") end)
  end
end

local function printed(...)
  local needles = { ... }
  for _, line in ipairs(PRINTS) do
    local all = true
    for _, needle in ipairs(needles) do
      if not line:find(needle, 1, true) then all = false break end
    end
    if all then return line end
  end
  return nil
end

local function countKeys(t)
  local n = 0
  for _ in pairs(t or {}) do n = n + 1 end
  return n
end

---------------------------------------------------------------------------
-- Ratings (pure)
---------------------------------------------------------------------------
section("Ratings")
do
  local ns = {}
  ns.PROTOCOL_VERSION = 1
  assert(loadfile("WowFriendly/Ratings.lua"))("WowFriendly", ns)
  local R = ns.Ratings
  local db = { ratings = {} }
  local tnow = 1000
  R.now = function() return tnow end

  local e = R.Set(db, "Arthas Menethil", "Jaina Proudmoore", -1, "ninja looted |cffff0000x|r", 1000)
  eq(e.r, -1, "set stores value")
  eq(e.n, "ninja looted cffff0000xr", "note strips pipes")
  eq(e.t, 1000, "set keeps given time")
  local e2 = R.Set(db, "Arthas Menethil", "Jaina Proudmoore", 1, nil, 1000)
  eq(e2.t, 1001, "re-rating in the same second bumps the timestamp")
  eq(R.Merge(db, "Arthas Menethil", "Jaina Proudmoore", { r = -1, t = 1000 }), "skipped", "older entry does not overwrite")
  eq(R.Merge(db, "Arthas Menethil", "Jaina Proudmoore", { r = -1, t = 1001 }), "skipped", "equal time: smile beats frown deterministically")
  eq(R.Merge(db, "Arthas Menethil", "Jaina Proudmoore", { r = -1, t = 1002, n = "changed mind" }), "updated", "newer entry wins")
  eq(rating and R.GetByAuthor(db, "Arthas Menethil", "Jaina Proudmoore").n, "changed mind", "merge stored note")
  eq(R.Merge(db, "Arthas Menethil", "Uther Lightbringer", { r = 1, t = 900 }), "added", "second author added")

  local agg = R.Aggregate(db, "Arthas Menethil")
  eq(agg.happy, 1, "aggregate happy count")
  eq(agg.sad, 1, "aggregate sad count")
  eq(agg.entries[1].author, "Jaina Proudmoore", "aggregate newest first")
  eq(agg.newest.n, "changed mind", "aggregate newest note")

  -- tombstone
  local tomb = R.Clear(db, "Arthas Menethil", "Uther Lightbringer", 950)
  eq(tomb.r, 0, "clear writes tombstone")
  eq(tomb.t, 950, "clear keeps the given time when it is already newer")
  agg = R.Aggregate(db, "Arthas Menethil")
  eq(agg.happy, 0, "tombstone removes rating from counts")
  eq(#agg.entries, 1, "tombstone hidden from entries")
  eq(R.Merge(db, "Arthas Menethil", "Uther Lightbringer", { r = 1, t = 900 }), "skipped", "tombstone beats older rating")
  eq(R.Merge(db, "Arthas Menethil", "Uther Lightbringer", { r = 1, t = 2000 }), "updated", "newer rating beats tombstone")
  R.Clear(db, "Arthas Menethil", "Uther Lightbringer", 3000)
  R.Clear(db, "Nobody Special", "Uther Lightbringer", 3000)
  ok(R.Aggregate(db, "Nobody Special") == nil, "aggregate nil when only tombstones")
  local entries, players = R.Count(db)
  eq(entries, 1, "count live entries")
  eq(players, 1, "count rated players")
  eq(#R.AllTargets(db), 1, "AllTargets excludes tombstone-only players")

  -- validation
  ok(not R.ValidateEntry({ r = 3, t = 1 }), "reject bad rating value")
  ok(not R.ValidateEntry({ r = 1, t = "x" }), "reject non-numeric time")
  ok(not R.ValidateEntry({ r = 1, t = 1.5 }), "reject fractional time")
  ok(not R.ValidateEntry({ r = 1, t = tnow + 90000 }), "reject far-future time")
  ok(R.ValidateEntry({ r = 1, t = tnow + 1000 }), "accept slightly-future time")
  ok(not R.ValidateEntry({ r = 1, t = 5, n = 42 }), "reject non-string note")
  ok(not R.ValidateEntry("junk"), "reject non-table")
  local _, clean = R.ValidateEntry({ r = 0, t = 5, n = " x| " })
  ok(clean.r == 0 and clean.n == "x", "r = 0 keeps its (sanitized) note: a note-only entry")
  _, clean = R.ValidateEntry({ r = 0, t = 5 })
  ok(clean.r == 0 and clean.n == nil, "r = 0 without a note stays a tombstone")
  _, clean = R.ValidateEntry({ r = 0, t = 5, n = "  " })
  eq(clean.n, nil, "r = 0 with a blank note is a tombstone")
  ok(not R.ValidateEntry({ r = 0, t = 5, n = 42 }), "reject non-string note on r = 0")
  _, clean = R.ValidateEntry({ r = 1, t = 5, n = string.rep("a", 150) })
  eq(#clean.n, 100, "note truncated to 100")
  _, clean = R.ValidateEntry({ r = 1, t = 5, n = string.rep("é", 60) })
  eq(#clean.n, 100, "utf8 note truncated on a character boundary")
  ok(clean.n:sub(-2) == "é", "truncation keeps whole multibyte char")
  eq(R.SanitizeNote("  a\tb\n|c  "), "a b c", "sanitize collapses whitespace and strips pipes")
  eq(R.SanitizeNote("   "), nil, "blank note becomes nil")

  -- since / export / import
  tnow = 5000
  R.Set(db, "Fresh Face", "Jaina Proudmoore", 1, "new", 4000)
  local since = R.EntriesSince(db, 5000)
  eq(#since, 1, "EntriesSince uses local receive time")
  eq(since[1].g, "Fresh Face", "EntriesSince picks the new entry")
  eq(since[1].rt, nil, "EntriesSince does not leak receive time")
  eq(#R.EntriesSince(db, 0), 4, "EntriesSince(0) returns everything including tombstones")
  local tbl = R.ToTable(db)
  eq(tbl.v, 1, "ToTable carries version")
  eq(#tbl.e, 4, "ToTable includes tombstones")
  ok(tbl.e[1].rt == nil, "ToTable drops receive times")
  local db2 = { ratings = {} }
  local added, updated, skipped = R.FromTable(db2, tbl, nil, "Arthas Menethil")
  eq(added, 2, "FromTable adds entries not about the skip target")
  eq(skipped, 2, "FromTable skips entries about the skip target")
  added, updated, skipped = R.FromTable(db2, tbl, function(k) return k ~= "Fresh Face" end)
  eq(added, 2, "FromTable honours the key filter")
  eq(updated, 0, "FromTable does not update identical entries")
  eq(skipped, 2, "FromTable counts filtered entries as skipped")
  eq(R.FromTable(db2, "garbage"), 0, "FromTable tolerates garbage")

  -- prune
  tnow = 3000 + 100 * 86400
  eq(R.Prune(db), 2, "prune removes old tombstones")
  ok(db.ratings["Nobody Special"] == nil, "prune removes empty buckets")

  -- Wins determinism
  ok(R.Wins({ r = 1, t = 1 }, { r = -1, t = 1 }) and not R.Wins({ r = -1, t = 1 }, { r = 1, t = 1 }), "Wins is antisymmetric on value")
  ok(not R.Wins({ r = 1, t = 1 }, { r = 1, t = 1 }), "identical entries do not win")

  -- four levels: two smiles, one smile, one frown, two frowns
  ok(R.IsLevel(2) and R.IsLevel(1) and R.IsLevel(-1) and R.IsLevel(-2), "IsLevel accepts the four levels")
  ok(not R.IsLevel(0) and not R.IsLevel(3) and not R.IsLevel(-3) and not R.IsLevel(1.5) and not R.IsLevel("1"), "IsLevel rejects everything else")
  local db3 = { ratings = {} }
  eq(R.Set(db3, "Four Levels", "Author Twoup", 2, nil, 10).r, 2, "set stores two smiles")
  eq(R.Set(db3, "Four Levels", "Author Oneup", 1, nil, 10).r, 1, "set stores one smile")
  eq(R.Set(db3, "Four Levels", "Author Onedown", -1, nil, 10).r, -1, "set stores one frown")
  eq(R.Set(db3, "Four Levels", "Author Twodown", -2, nil, 10).r, -2, "set stores two frowns")
  ok(not pcall(R.Set, db3, "Four Levels", "Author Bad", 3, nil, 10), "set rejects level 3")
  ok(not pcall(R.Set, db3, "Four Levels", "Author Bad", 0, nil, 10), "set rejects 0 (clears use Clear)")
  agg = R.Aggregate(db3, "Four Levels")
  eq(agg.counts[2], 1, "aggregate counts two smiles")
  eq(agg.counts[1], 1, "aggregate counts one smile")
  eq(agg.counts[-1], 1, "aggregate counts one frown")
  eq(agg.counts[-2], 1, "aggregate counts two frowns")
  eq(agg.happy, 2, "happy totals both smile levels")
  eq(agg.sad, 2, "sad totals both frown levels")
  eq(#agg.entries, 4, "aggregate lists every level")
  ok(R.ValidateEntry({ r = 2, t = 1 }) and R.ValidateEntry({ r = -2, t = 1 }), "validate accepts two-face levels")
  ok(not R.ValidateEntry({ r = 3, t = 1 }) and not R.ValidateEntry({ r = -3, t = 1 }), "validate rejects beyond two faces")
  ok(not R.ValidateEntry({ r = 1.5, t = 1 }), "validate rejects fractional rating")
  eq(R.Merge(db3, "Four Levels", "Author Oneup", { r = 2, t = 10 }), "updated", "equal time: two smiles beat one smile")
  ok(R.Wins({ r = 2, t = 1 }, { r = 1, t = 1 }) and not R.Wins({ r = 1, t = 1 }, { r = 2, t = 1 }), "Wins prefers the higher level at equal time")
  ok(R.Wins({ r = -1, t = 1 }, { r = -2, t = 1 }) and R.Wins({ r = 0, t = 1 }, { r = -1, t = 1 }), "Wins orders 0 > -1 > -2 at equal time")

  -- notes without a rating: r = 0 with a note is live, r = 0 without one is the tombstone
  ok(R.IsLive({ r = 1, t = 1 }) and R.IsLive({ r = -2, t = 1, n = "x" }), "IsLive: ratings are live")
  ok(R.IsLive({ r = 0, t = 1, n = "x" }), "IsLive: a note without a rating is live")
  ok(not R.IsLive({ r = 0, t = 1 }) and not R.IsLive(nil), "IsLive: tombstone and nil are not live")
  local db4 = { ratings = {} }
  local ne = R.SetNote(db4, "Noted Only", "Author One", "  good |tank ", 20)
  ok(ne.r == 0 and ne.n == "good tank" and ne.t == 20, "SetNote writes a sanitized note-only entry")
  eq(R.SetNote(db4, "Noted Only", "Author One", "better tank", 20).t, 21, "SetNote bumps the timestamp like Set")
  ok(not pcall(R.SetNote, db4, "Noted Only", "Author One", "   ", 30), "SetNote rejects an empty note")
  agg = R.Aggregate(db4, "Noted Only")
  ok(agg ~= nil, "aggregate is not nil with only a note-only entry")
  eq(agg.notes, 1, "aggregate counts the note-only entry")
  eq(agg.happy + agg.sad + agg.counts[2] + agg.counts[1] + agg.counts[-1] + agg.counts[-2], 0, "note-only entry is in no rating bucket")
  ok(#agg.entries == 1 and agg.entries[1].r == 0 and agg.entries[1].n == "better tank", "aggregate lists the note-only entry")
  eq(agg.newest.n, "better tank", "note-only entry can be the newest")
  entries, players = R.Count(db4)
  ok(entries == 1 and players == 1, "Count includes note-only entries")
  eq(R.AllTargets(db4)[1], "Noted Only", "AllTargets includes note-only players")
  R.Set(db4, "Noted Only", "Author Two", 1, nil, 25)
  agg = R.Aggregate(db4, "Noted Only")
  ok(agg.notes == 1 and agg.happy == 1 and #agg.entries == 2, "notes and ratings aggregate side by side")
  eq(R.Set(db4, "Noted Only", "Author One", -1, "better tank", 40).n, "better tank", "rating over a note-only entry can carry the note")
  eq(R.Aggregate(db4, "Noted Only").notes, 0, "a rated entry is no longer counted as a note")
  -- merge: a note always beats its stripped copy (what a 0.2.0 peer relays) at the same time
  eq(R.Merge(db4, "Relay Case", "Author One", { r = 0, t = 50, n = "keep me" }), "added", "note-only entry merges")
  eq(R.Merge(db4, "Relay Case", "Author One", { r = 0, t = 50 }), "skipped", "same-time stripped copy does not overwrite the note")
  eq(R.GetByAuthor(db4, "Relay Case", "Author One").n, "keep me", "note survives the stripped copy")
  eq(R.Merge(db4, "Relay Other", "Author One", { r = 0, t = 50 }), "added", "stripped copy stored first")
  eq(R.Merge(db4, "Relay Other", "Author One", { r = 0, t = 50, n = "keep me" }), "updated", "the note replaces a same-time stripped copy")
  eq(R.Merge(db4, "Relay Case", "Author One", { r = 0, t = 51 }), "updated", "a newer tombstone clears the note")
  ok(R.Aggregate(db4, "Relay Case") == nil, "cleared note-only entry is hidden")
  -- export / import and prune keep note-only entries
  local db5 = { ratings = {} }
  R.FromTable(db5, R.ToTable(db4))
  local imported = R.GetByAuthor(db5, "Relay Other", "Author One")
  ok(imported and imported.r == 0 and imported.n == "keep me", "note-only entry survives export and import")
  tnow = tnow + 200 * 86400
  eq(R.Prune(db4), 1, "prune drops the old tombstone only")
  ok(R.GetByAuthor(db4, "Relay Other", "Author One") ~= nil, "prune keeps old note-only entries")
end

---------------------------------------------------------------------------
-- Sources: which circle a stored rating came through
---------------------------------------------------------------------------
section("Rating sources")
do
  local ns = { PROTOCOL_VERSION = 1 }
  assert(loadfile("WowFriendly/Ratings.lua"))("WowFriendly", ns)
  local R = ns.Ratings
  local tnow = 1000
  R.now = function() return tnow end
  local db = { ratings = {} }
  local me = "Jaina Proudmoore"

  eq(R.Set(db, "Own Target", me, 1, "mine", 10).src, "self", "Set writes src = self")
  eq(R.SetNote(db, "Noted Target", me, "a note", 10).src, "self", "SetNote writes src = self")
  eq(R.Clear(db, "Cleared Target", me, 10).src, "self", "Clear writes src = self")

  eq(R.Merge(db, "Shared Target", "Guild Mate", { r = -1, t = 10 }, "guild"), "added", "guild entry added")
  eq(R.GetByAuthor(db, "Shared Target", "Guild Mate").src, "guild", "merge stores the given src")
  eq(R.Merge(db, "Shared Target", "Guild Mate", { r = -1, t = 10 }, "friend"), "skipped", "the same entry from a friend is not newer")
  eq(R.GetByAuthor(db, "Shared Target", "Guild Mate").src, "friend", "but hearing it from a friend raises src")
  eq(R.Merge(db, "Shared Target", "Guild Mate", { r = 1, t = 20 }, "guild"), "updated", "a newer copy from the guild wins on time")
  eq(R.GetByAuthor(db, "Shared Target", "Guild Mate").src, "friend", "src is never lowered")
  eq(R.Merge(db, "Own Target", me, { r = -2, t = 99 }, "friend"), "updated", "newer import of my own entry merges")
  eq(R.GetByAuthor(db, "Own Target", me).src, "self", "self is never lowered either")
  eq(R.Merge(db, "Default Target", "Some Friend", { r = 1, t = 10 }), "added", "merge without src")
  eq(R.GetByAuthor(db, "Default Target", "Some Friend").src, "friend", "src defaults to friend")
  eq(R.Merge(db, "Odd Target", "Some Friend", { r = 1, t = 10 }, "stranger"), "added", "unknown src accepted")
  eq(R.GetByAuthor(db, "Odd Target", "Some Friend").src, "friend", "unknown src is stored as friend")

  -- audiences
  R.Merge(db, "Guild Only", "Guild Mate", { r = -2, t = 30, n = "guild note" }, "guild")
  local function has(list, g, a)
    for _, e in ipairs(list) do if e.g == g and e.a == a then return e end end
    return nil
  end
  local forFriend = R.EntriesSince(db, 0, "friend")
  ok(has(forFriend, "Own Target", me) and has(forFriend, "Default Target", "Some Friend"), "friends get my entries and friends' entries")
  ok(not has(forFriend, "Guild Only", "Guild Mate"), "friends do not get what only the guild told me")
  ok(has(forFriend, "Shared Target", "Guild Mate"), "a guild member's rating confirmed by a friend goes to friends")
  local forGuild = R.EntriesSince(db, 0, "guild")
  ok(has(forGuild, "Own Target", me) and has(forGuild, "Noted Target", me) and has(forGuild, "Cleared Target", me), "guild gets my ratings, notes and clears")
  local onlyMine = true
  for _, e in ipairs(forGuild) do if e.a ~= me then onlyMine = false end end
  ok(onlyMine, "guild audience gets only my own entries")
  eq(#R.EntriesSince(db, 0, "group"), 0, "an unknown audience gets nothing")
  ok(has(R.EntriesSince(db, 0), "Guild Only", "Guild Mate"), "no audience (local use) returns everything")
  local wire = has(forFriend, "Own Target", me)
  ok(wire.src == nil and wire.rt == nil, "EntriesSince leaks neither src nor rt")
  local exported = R.ToTable(db)
  ok(has(exported.e, "Own Target", me) and has(exported.e, "Default Target", "Some Friend"), "export carries self and friend entries")
  ok(not has(exported.e, "Guild Only", "Guild Mate"), "export leaves out guild-only entries")
  ok(exported.e[1].src == nil, "export drops src")

  -- import tags sources
  local db2 = { ratings = {} }
  R.FromTable(db2, exported, nil, nil, function(author) return author == me and "self" or "friend" end)
  eq(R.GetByAuthor(db2, "Own Target", me).src, "self", "import tags my own entries self")
  eq(R.GetByAuthor(db2, "Default Target", "Some Friend").src, "friend", "import tags the rest friend")

  -- OwnAbout / OwnNewest
  R.Set(db, "Roster One", me, -1, "with a note", 40)
  R.Set(db, "Roster Two", me, 2, nil, 50)
  local about = R.OwnAbout(db, me, { "Roster One", "Roster Two", "Noted Target", "Cleared Target", "Guild Only", "Never Rated" })
  eq(#about, 2, "OwnAbout returns only my live ratings of the listed players")
  ok(about[1].g == "Roster One" and about[1].r == -1 and about[1].t == 40 and about[1].n == nil and about[1].a == nil, "OwnAbout entries are level only: no note, no author")
  eq(#R.OwnAbout(db, nil, { "Roster One" }), 0, "OwnAbout without a name returns nothing")
  local newest = R.OwnNewest(db, me, 2)
  ok(#newest == 2 and newest[1].g == "Own Target" and newest[2].g == "Roster Two", "OwnNewest returns my newest ratings first, up to the limit")
  ok(newest[1].n == nil, "OwnNewest carries no notes")
  eq(#R.OwnNewest(db, me), 3, "OwnNewest without a limit returns every rated entry and no note-only ones")

  local bySrc = R.CountBySrc(db)
  ok(bySrc.self == 4 and bySrc.guild == 1 and bySrc.friend == 3, "CountBySrc counts live entries per source")

  -- migration helper
  local old = { ratings = { ["Old Target"] = { [me] = { r = 1, t = 5 }, ["Old Friend"] = { r = -1, t = 5 }, ["Kept Guild"] = { r = 1, t = 5, src = "guild" } } } }
  eq(R.AssignSources(old, function(author) return author == me end), 2, "AssignSources fills in missing sources only")
  eq(old.ratings["Old Target"][me].src, "self", "my old entries become self")
  eq(old.ratings["Old Target"]["Old Friend"].src, "friend", "other old entries become friend")
  eq(old.ratings["Old Target"]["Kept Guild"].src, "guild", "an existing source is kept")
end

---------------------------------------------------------------------------
-- Public store (the Everyone circle)
---------------------------------------------------------------------------
section("Public store")
do
  local ns = {}
  assert(loadfile("WowFriendly/Public.lua"))("WowFriendly", ns)
  local P = ns.Public
  local tnow = 100000000
  P.now = function() return tnow end
  local db = { public = {}, ignored = {} }

  eq(P.Merge(db, "Arthas Menethil", "Rater One", { r = -2, t = 1000, n = "a note" }), "added", "first public rating added")
  local e = P.Get(db, "Arthas Menethil")["Rater One"]
  ok(e.r == -2 and e.t == 1000 and e.n == nil and e.via == nil and e.rt == tnow, "stored without the note, first-hand")
  eq(P.Merge(db, "Arthas Menethil", "Rater One", { r = 1, t = 900 }), "skipped", "older rating skipped")
  eq(P.Merge(db, "Arthas Menethil", "Rater One", { r = 1, t = 1100 }), "updated", "last writer wins")
  eq(P.Get(db, "Arthas Menethil")["Rater One"].r, 1, "updated level stored")
  eq(P.Merge(db, "Arthas Menethil", "Rater One", { r = -1, t = 1100 }), "skipped", "equal time: the lower level does not replace")
  eq(P.Merge(db, "Arthas Menethil", "Rater One", { r = 2, t = 1100 }), "updated", "equal time: the higher level replaces")
  tnow = tnow + 500
  eq(P.Merge(db, "Arthas Menethil", "Rater One", { r = 2, t = 1100 }), "skipped", "the same rating heard again changes nothing")
  eq(P.Get(db, "Arthas Menethil")["Rater One"].rt, tnow, "but refreshes when it was last heard")

  eq(P.Merge(db, "Arthas Menethil", "Rater Two", { r = -1, t = 1000 }, "Relay Friend"), "added", "relayed rating added")
  eq(P.Get(db, "Arthas Menethil")["Rater Two"].via, "Relay Friend", "relayed rating remembers the friend")
  P.Merge(db, "Arthas Menethil", "Rater Two", { r = -1, t = 1000 })
  eq(P.Get(db, "Arthas Menethil")["Rater Two"].via, nil, "hearing it first-hand replaces the relay")
  P.Merge(db, "Arthas Menethil", "Rater Two", { r = -1, t = 1000 }, "Relay Friend")
  eq(P.Get(db, "Arthas Menethil")["Rater Two"].via, nil, "a relay does not replace first-hand")

  eq(P.Merge(db, "Arthas Menethil", "Rater Two", { r = 0, t = 999 }), "skipped", "an older clear does nothing")
  eq(P.Merge(db, "Arthas Menethil", "Rater Two", { r = 0, t = 1200 }), "removed", "a clear deletes the entry")
  eq(P.Get(db, "Arthas Menethil")["Rater Two"], nil, "cleared entry is gone")
  eq(P.Merge(db, "Arthas Menethil", "Rater Two", { r = 0, t = 1300 }), "skipped", "clearing nothing is skipped")
  eq(P.Merge(db, "Nobody Here", "Rater Two", { r = 0, t = 1300 }), "skipped", "clearing an unknown player is skipped")
  eq(db.public["Nobody Here"], nil, "and leaves no empty bucket")

  eq(P.Merge(db, "Arthas Menethil", "Rater Bad", { r = 3, t = 1000 }), "skipped", "level out of range rejected")
  eq(P.Merge(db, "Arthas Menethil", "Rater Bad", { r = 1.5, t = 1000 }), "skipped", "fractional level rejected")
  eq(P.Merge(db, "Arthas Menethil", "Rater Bad", { r = 1, t = "x" }), "skipped", "non-numeric time rejected")
  eq(P.Merge(db, "Arthas Menethil", "Rater Bad", { r = 1, t = 0 }), "skipped", "zero time rejected")
  eq(P.Merge(db, "Arthas Menethil", "Rater Bad", { r = 1, t = tnow + 90000 }), "skipped", "far-future time rejected")
  eq(P.Merge(db, "Arthas Menethil", "Rater Bad", "junk"), "skipped", "non-table rejected")
  eq(P.Merge(db, nil, "Rater Bad", { r = 1, t = 1000 }), "skipped", "missing target rejected")
  eq(P.Get(db, "Arthas Menethil")["Rater Bad"], nil, "nothing stored for rejected entries")

  db.ignored["Muted Rater"] = true
  eq(P.Merge(db, "Arthas Menethil", "Muted Rater", { r = -2, t = 1000 }), "skipped", "ignored author refused")
  ok(P.IsIgnored(db, "Muted Rater") and not P.IsIgnored(db, "Rater One"), "IsIgnored")

  local entries, players = P.Count(db)
  ok(entries == 1 and players == 1, "Count")
  eq(P.AllTargets(db)[1], "Arthas Menethil", "AllTargets")

  -- FirstHandSince: only what was heard from its author
  P.Merge(db, "Second Player", "Rater Three", { r = 1, t = 1000 }, "Relay Friend")
  local first = P.FirstHandSince(db, 0)
  ok(#first == 1 and first[1].g == "Arthas Menethil" and first[1].a == "Rater One" and first[1].via == nil and first[1].rt == nil, "FirstHandSince skips relayed entries and ships no local fields")
  eq(#P.FirstHandSince(db, tnow + 1), 0, "FirstHandSince honours the time")

  eq(P.RemoveAuthor(db, "Rater Three"), 1, "RemoveAuthor removes that author's entries")
  eq(db.public["Second Player"], nil, "RemoveAuthor drops the empty bucket")

  -- expiry: 180 days after it was last heard
  tnow = tnow + 179 * 86400
  eq(P.Enforce(db), 0, "nothing expires before 180 days")
  tnow = tnow + 2 * 86400
  eq(P.Enforce(db), 1, "an entry not heard for 180 days expires")
  eq(next(db.public), nil, "expired entries leave no buckets")

  -- caps: the oldest heard goes first
  P.MAX_PER_AUTHOR, P.MAX_TOTAL = 3, 5
  for i = 1, 5 do
    tnow = tnow + 1
    P.Merge(db, "Target " .. string.char(64 + i), "Busy Rater", { r = 1, t = 1000 })
  end
  eq(P.Enforce(db), 2, "per-author cap evicts the surplus")
  ok(db.public["Target A"] == nil and db.public["Target B"] == nil and db.public["Target C"] ~= nil, "the oldest heard are evicted first")
  for i = 1, 4 do
    tnow = tnow + 1
    P.Merge(db, "Shared Target", "Rater " .. string.char(64 + i), { r = -1, t = 1000 })
  end
  eq(P.Enforce(db), 2, "total cap evicts the surplus")
  eq((P.Count(db)), 5, "total stays at the cap")
  ok(db.public["Target C"] == nil and db.public["Target D"] == nil and db.public["Target E"] ~= nil, "total cap also evicts the oldest heard")

  eq(P.Drop(db), 5, "Drop reports what it forgot")
  eq((P.Count(db)), 0, "Drop empties the store")
end

---------------------------------------------------------------------------
-- Reputation: five circles, closest voice first
---------------------------------------------------------------------------
section("Reputation")
do
  local ns = {}
  assert(loadfile("WowFriendly/Public.lua"))("WowFriendly", ns)
  assert(loadfile("WowFriendly/Reputation.lua"))("WowFriendly", ns)
  local Rep = ns.Reputation
  local me = "Jaina Proudmoore"
  local key = "Arthas Menethil"
  local db = {
    ratings = { [key] = {
      [me] = { r = 1, t = 500, n = "great tank", src = "self" },
      ["Friend One"] = { r = -2, t = 100, n = "ninja looted the sword", src = "friend" },
      ["Friend Two"] = { r = 2, t = 300, src = "friend" },
      ["Friend Old"] = { r = 1, t = 200 }, -- no src: counts as a friend
      ["Friend Note"] = { r = 0, t = 250, n = "just a note", src = "friend" },
      ["Friend Gone"] = { r = 0, t = 260, src = "friend" }, -- tombstone
      ["Guild One"] = { r = -1, t = 400, src = "guild" },
      ["Guild Two"] = { r = 1, t = 410, src = "guild" },
    } },
    public = { [key] = {
      ["Stranger One"] = { r = -2, t = 600, rt = 600 },
      ["Stranger Two"] = { r = 1, t = 610, rt = 610, via = "Friend One" },
      ["Friend Two"] = { r = -1, t = 620, rt = 620 }, -- already a friend: hidden here
      ["Friend Gone"] = { r = -2, t = 50, rt = 50 }, -- cleared as a friend: must not resurface
      ["Group Mate"] = { r = 2, t = 630, rt = 630 }, -- also in the group: shown there
    } },
    encounters = { [key] = { n = 3, last = 1700000000, where = "The Nexus" } },
    ignored = {},
  }
  local session = { group = { [key] = {
    ["Group Mate"] = { r = -1, t = 700 },
    ["Guild One"] = { r = 2, t = 710 }, -- already in guild: not repeated
  } } }

  local rep = Rep.For(db, session, key, { me = me })
  ok(not rep.empty, "reputation is not empty")
  eq(#rep.list, 5, "all five circles have something")
  local order = {}
  for i, circle in ipairs(rep.list) do order[i] = circle.name end
  eq(table.concat(order, ","), "you,friends,guild,group,everyone", "circles come closest first")
  local c = rep.circles
  ok(#c.you.entries == 1 and c.you.entries[1].r == 1 and c.you.entries[1].n == "great tank", "You holds my own rating and note")
  eq(#c.friends.entries, 4, "Friends holds the friend entries (tombstone left out)")
  ok(c.friends.counts[2] == 1 and c.friends.counts[1] == 1 and c.friends.counts[-2] == 1 and c.friends.notes == 1, "Friends counts per level and note-only entries")
  eq(c.friends.entries[1].author, "Friend Two", "entries are newest first")
  ok(#c.friends.frowns == 1 and c.friends.frowns[1].author == "Friend One" and c.friends.frowns[1].n == "ninja looted the sword", "the frown keeps its author and note")
  ok(#c.guild.entries == 2 and c.guild.counts[-1] == 1 and c.guild.counts[1] == 1, "Guild holds guild-sourced entries")
  ok(#c.group.entries == 1 and c.group.entries[1].author == "Group Mate" and c.group.entries[1].r == -1, "Group holds what the group said, minus authors in closer circles")
  eq(#c.everyone.entries, 2, "Everyone leaves out authors already placed in a closer circle")
  ok(c.everyone.counts[-2] == 1 and c.everyone.counts[1] == 1, "Everyone counts")
  local viaSeen
  for _, e in ipairs(c.everyone.entries) do if e.author == "Stranger Two" then viaSeen = e.via end end
  eq(viaSeen, "Friend One", "a relayed public rating says which friend passed it on")
  ok(rep.counts[-2] == 2 and rep.counts[-1] == 2 and rep.counts[1] == 4 and rep.counts[2] == 1 and rep.notes == 1, "totals add up every circle once per author")
  eq(rep.newest.author, "Group Mate", "newest entry over every circle")
  eq(rep.encounters.n, 3, "encounters ride along")
  ok(Rep.HasFrown(rep), "HasFrown sees a frown")

  -- ignore: hidden in guild, group and everyone, never in friends
  db.ignored = { ["Guild One"] = true, ["Group Mate"] = true, ["Stranger One"] = true, ["Friend One"] = true }
  rep = Rep.For(db, session, key, { me = me })
  c = rep.circles
  ok(#c.guild.entries == 1 and c.guild.entries[1].author == "Guild Two", "an ignored guild rater is hidden")
  ok(c.group == nil, "an ignored group rater is hidden (and the circle with it)")
  ok(#c.everyone.entries == 1 and c.everyone.entries[1].author == "Stranger Two", "an ignored public rater is hidden")
  eq(#c.friends.frowns, 1, "a friend is never hidden by ignore")
  db.ignored = {}

  -- distrustFrowned: raters I gave a frown are hidden outside friends
  db.ratings["Stranger One"] = { [me] = { r = -1, t = 800, src = "self" } }
  db.ratings["Guild Two"] = { [me] = { r = -2, t = 800, src = "self" } }
  db.ratings["Friend One"] = { [me] = { r = -2, t = 800, src = "self" } }
  db.ratings["Stranger Two"] = { [me] = { r = 1, t = 800, src = "self" } }
  rep = Rep.For(db, session, key, { me = me, distrustFrowned = true })
  c = rep.circles
  ok(#c.everyone.entries == 1 and c.everyone.entries[1].author == "Stranger Two", "distrustFrowned hides a public rater I frowned at, keeps one I smiled at")
  ok(#c.guild.entries == 1 and c.guild.entries[1].author == "Guild One", "distrustFrowned hides a guild rater I frowned at")
  eq(#c.friends.frowns, 1, "distrustFrowned never hides a friend")
  rep = Rep.For(db, session, key, { me = me })
  eq(#rep.circles.everyone.entries, 2, "without distrustFrowned they are shown")

  -- frowns: worst first, then newest, with an old frown among many newer smiles
  local busy = { ratings = { [key] = {} }, public = {}, ignored = {} }
  for i = 1, 8 do
    busy.ratings[key]["Happy Friend" .. string.char(64 + i)] = { r = (i % 2) + 1, t = 1000 + i, src = "friend" }
  end
  busy.ratings[key]["Old Grudge"] = { r = -1, t = 5, n = "the oldest entry", src = "friend" }
  busy.ratings[key]["Mild New"] = { r = -1, t = 2000, src = "friend" }
  busy.ratings[key]["Worst Old"] = { r = -2, t = 10, n = "ninja", src = "friend" }
  busy.ratings[key]["Worst New"] = { r = -2, t = 20, src = "friend" }
  rep = Rep.For(busy, nil, key, { me = me })
  local f = rep.circles.friends.frowns
  eq(#f, 4, "every frown is in frowns")
  eq(f[1].author .. "," .. f[2].author .. "," .. f[3].author .. "," .. f[4].author,
    "Worst New,Worst Old,Mild New,Old Grudge", "two frowns before one frown, then newest first")
  eq(f[4].n, "the oldest entry", "the oldest frown keeps its note")
  local ordered = Rep.Ordered(rep.circles.friends)
  ok(#ordered == 12 and ordered[1].author == "Worst New" and ordered[4].author == "Old Grudge" and ordered[5].r > 0, "Ordered lists frowns first, then the rest newest first")

  -- nothing known
  rep = Rep.For({ ratings = {}, public = {}, ignored = {} }, { group = {} }, "Nobody Here", { me = me })
  ok(rep.empty and #rep.list == 0 and not Rep.HasFrown(rep) and rep.encounters == nil, "empty reputation")
  rep = Rep.For({ ratings = { [key] = { ["Friend Gone"] = { r = 0, t = 1, src = "friend" } } } }, nil, key, {})
  ok(rep.empty, "a tombstone alone is an empty reputation")
end

---------------------------------------------------------------------------
-- Encounters store
---------------------------------------------------------------------------
section("Encounters store")
do
  local ns = {}
  assert(loadfile("WowFriendly/Encounters.lua"))("WowFriendly", ns)
  local E = ns.Encounters
  local db = { encounters = {} }
  eq(E.Record(db, { "Arthas Menethil", "Thrall Doomhammer" }, 1000, "The Nexus"), 2, "Record counts each member")
  E.Record(db, { "Arthas Menethil" }, 2000, nil)
  local e = E.Get(db, "Arthas Menethil")
  ok(e.n == 2 and e.last == 2000 and e.where == nil, "a second group raises the count and replaces last / where")
  e = E.Get(db, "Thrall Doomhammer")
  ok(e.n == 1 and e.last == 1000 and e.where == "The Nexus", "other members are untouched")
  eq(E.Count(db), 2, "Count")
  E.MAX = 3
  E.Record(db, { "Third Person", "Fourth Person" }, 3000, "Stormwind")
  eq(E.Count(db), 3, "the cap holds")
  ok(E.Get(db, "Thrall Doomhammer") == nil and E.Get(db, "Arthas Menethil") ~= nil, "the player seen longest ago is forgotten")
end

---------------------------------------------------------------------------
-- Identity
---------------------------------------------------------------------------
section("Identity")
do
  local ns = {}
  assert(loadfile("WowFriendly/Core.lua"))("WowFriendly", ns)
  assert(loadfile("WowFriendly/Identity.lua"))("WowFriendly", ns)
  local I = ns.Identity
  eq(I.KeyFromSender("Rhale Windstrike"), "Rhale Windstrike", "the Forever sender form is the key")
  eq(I.KeyFromSender("Anna Smith-Jones"), "Anna Smith-Jones", "a hyphenated surname is not cut off as a realm")
  eq(I.KeyFromInput("anna smith-Jones"), "Anna Smith-Jones", "typed hyphenated surname survives")
  ok(not I.IsRealmName(""), "the empty realm name of Forever matches nothing")
  ok(I.SameName("rhale windstrike", "Rhale Windstrike") and not I.SameName("Rhale", "Rhale Windstrike"), "SameName is exact apart from case")
  eq(I.FindExact({ ["Rhale Windstrike"] = true }, "rhale windstrike"), "Rhale Windstrike", "FindExact ignores case")
  eq(I.FindExact({ ["Rhale"] = true }, "Rhale Windstrike"), nil, "FindExact does not match a first name alone")
  realmName = "Forever" -- from here: a client that does have realm names
  eq(I.KeyFromInput("arthas menethil"), "Arthas Menethil", "capitalizes typed names")
  eq(I.KeyFromInput("ARTHAS"), "Arthas", "lowercases the rest of a first name")
  eq(I.KeyFromInput("arthas mcDonald"), "Arthas McDonald", "keeps surname inner case")
  eq(I.KeyFromInput("Arthas-Forever"), "Arthas", "strips realm suffix")
  eq(I.KeyFromInput("  Arthas   Menethil  "), "Arthas Menethil", "collapses whitespace")
  eq(I.KeyFromInput("x"), nil, "rejects one-character names")
  eq(I.KeyFromInput("Arthas1"), nil, "rejects digits")
  eq(I.KeyFromInput(""), nil, "rejects empty")
  eq(I.KeyFromInput(nil), nil, "rejects nil")
  eq(I.KeyFromInput("Gnorm O'Brien"), "Gnorm O'Brien", "allows apostrophes")
  eq(I.KeyFromInput(string.rep("a", 70)), nil, "rejects overlong keys")
  eq(I.KeyFromInput("Ärthas"), "Ärthas", "allows non-ASCII")
  eq(I.KeyFromParts("Arthas", "Menethil"), "Arthas Menethil", "name plus surname")
  eq(I.KeyFromParts("Arthas", "Forever"), "Arthas", "drops the realm when it comes back as second value")
  eq(I.KeyFromParts("Arthas", nil), "Arthas", "name without surname")
  eq(I.KeyFromParts("Ar|thas", "Me|nethil"), "Arthas Menethil", "sanitizes pipes")
  eq(I.KeyFromParts(nil, "x"), nil, "no name, no key")
  eq(I.KeyFromSender("Jaina-Forever"), "Jaina", "sender realm stripped")
  eq(I.KeyFromSender("Jaina Proudmoore-Forever"), "Jaina Proudmoore", "sender with surname and realm")
  eq(I.KeyFromSender("|cffbad"), "cffbad", "sender pipes stripped")
  eq(I.KeyFromSender("1234"), nil, "sender with digits rejected")
  ok(I.Matches("Arthas", "Arthas Menethil"), "first name matches full key")
  ok(I.Matches("arthas menethil", "Arthas Menethil"), "case-insensitive match")
  ok(not I.Matches("Arthas Menethil", "Arthas Faol"), "different surnames do not match")
  ok(not I.Matches("Arthas", "Jaina Proudmoore"), "different names do not match")
  eq(I.FindMatch({ ["Arthas Menethil"] = true }, "Arthas"), "Arthas Menethil", "FindMatch by first name")
  eq(I.FindMatch({ ["Arthas Menethil"] = true }, "Jaina"), nil, "FindMatch miss")
  eq(I.FindMatch({ ["Arthas Menethil"] = false }, "Arthas"), nil, "FindMatch ignores disabled")
  ok(I.IsValidKey("Arthas Menethil") and not I.IsValidKey("Arthas  Menethil") and not I.IsValidKey(" Arthas"), "IsValidKey whitespace rules")
  eq(I.FirstName("Arthas Menethil"), "Arthas", "FirstName")
  ok(I.HasSurname("Arthas Menethil") and not I.HasSurname("Arthas"), "HasSurname")
  units.target = { name = "Thrall", surname = "Doomhammer" }
  units.npc = { name = "Hogger", player = false }
  network.current = { name = "Me", surname = "Myself" }
  eq(I.KeyForUnit("target"), "Thrall Doomhammer", "KeyForUnit for a player")
  eq(I.KeyForUnit("npc"), nil, "KeyForUnit nil for NPC")
  eq(I.KeyForUnit("nobody"), nil, "KeyForUnit nil for missing unit")
  eq(I.SelfKey(), "Me Myself", "SelfKey")
  network.current = nil
  units = {}
  realmName = ""
end

---------------------------------------------------------------------------
-- Commands parsing
---------------------------------------------------------------------------
section("Commands")
do
  local A = NewClient("Jaina", "Proudmoore", { bnID = 1 })
  local split = A.ns.Commands.splitNameAndText
  local n, t = split("Arthas Menethil: ninja looted")
  eq(n, "Arthas Menethil", "colon splits name"); eq(t, "ninja looted", "colon splits text")
  n, t = split('"Arthas Menethil" great healer')
  eq(n, "Arthas Menethil", "quotes split name"); eq(t, "great healer", "quotes split text")
  n, t = split(": just a note")
  eq(n, nil, "leading colon means no name"); eq(t, "just a note", "leading colon keeps text")
  n, t = split("plain words")
  eq(n, nil, "no separator gives no name"); eq(t, "plain words", "no separator keeps text")

  local dispatch = A.ns.Commands.dispatch
  as(A, dispatch, "sad Arthas Menethil: ninja looted")
  local e = rating(A, "Arthas Menethil", A.key)
  ok(e and e.r == -1 and e.n == "ninja looted", "/wf sad with note")
  as(A, dispatch, "happy arthas menethil")
  e = rating(A, "Arthas Menethil", A.key)
  ok(e and e.r == 1 and e.n == "ninja looted", "/wf happy keeps note when none given")
  as(A, dispatch, "note Arthas Menethil: changed my mind")
  eq(rating(A, "Arthas Menethil", A.key).n, "changed my mind", "/wf note replaces note")
  as(A, dispatch, "note Arthas Menethil:")
  eq(rating(A, "Arthas Menethil", A.key).n, nil, "/wf note with empty text clears note")
  units.target = { name = "Thrall", surname = "Doomhammer" }
  as(A, dispatch, "sad")
  ok(rating(A, "Thrall Doomhammer", A.key) and rating(A, "Thrall Doomhammer", A.key).r == -1, "/wf sad uses target")
  as(A, dispatch, "clear")
  eq(rating(A, "Thrall Doomhammer", A.key).r, 0, "/wf clear writes tombstone")
  units = {}
  as(A, dispatch, "sad")
  ok(LAST_PRINT:find("No player targeted"), "/wf sad without target explains")
  as(A, dispatch, "sad Jaina Proudmoore")
  ok(LAST_PRINT:find("cannot rate yourself"), "cannot rate self")
  -- notes need no rating
  as(A, dispatch, "note Nobody Here: x")
  e = rating(A, "Nobody Here", A.key)
  ok(e and e.r == 0 and e.n == "x", "/wf note on an unrated player creates a note-only entry")
  ok(LAST_PRINT:find('Noted Nobody Here: "x"', 1, true), "/wf note confirms the note")
  local beforeWho = #PRINTS
  as(A, dispatch, "who Nobody Here")
  ok(PRINTS[beforeWho + 1]:find("Nobody Here: 1 note", 1, true), "/wf who summary counts the note")
  ok(LAST_PRINT:find(':|r   Jaina Proudmoore: "x"', 1, true), "/wf who lists a note-only entry without an icon")
  as(A, dispatch, "happy Nobody Here")
  e = rating(A, "Nobody Here", A.key)
  ok(e and e.r == 1 and e.n == "x", "rating a noted player keeps the note")
  as(A, dispatch, "note Nobody Here:")
  e = rating(A, "Nobody Here", A.key)
  ok(e and e.r == 1 and e.n == nil, "emptying the note on a rated entry keeps the rating")
  as(A, dispatch, "note Second Person: remember this one")
  as(A, dispatch, "note Second Person: reworded")
  e = rating(A, "Second Person", A.key)
  ok(e and e.r == 0 and e.n == "reworded", "/wf note replaces the note on a note-only entry")
  as(A, dispatch, "note Second Person:")
  e = rating(A, "Second Person", A.key)
  ok(e and e.r == 0 and e.n == nil, "emptying the note on a note-only entry tombstones it")
  ok(LAST_PRINT:find("Cleared your note for Second Person"), "emptying a note-only entry says the note was cleared")
  ok(as(A, function() return A.ns.Ratings.Aggregate(A.db, "Second Person") end) == nil, "cleared note is no longer shown")
  as(A, dispatch, "note Third Person: hello")
  as(A, dispatch, "clear Third Person")
  e = rating(A, "Third Person", A.key)
  ok(e and e.r == 0 and e.n == nil, "/wf clear works on a note-only entry")
  ok(LAST_PRINT:find("Cleared your note for Third Person"), "/wf clear on a note-only entry says note")
  as(A, dispatch, "clear Third Person")
  ok(LAST_PRINT:find("You have no rating for Third Person"), "clearing twice is refused")
  as(A, dispatch, "note Fourth Person:")
  ok(LAST_PRINT:find("No note for Fourth Person"), "empty note on an unrated player explains")
  ok(rating(A, "Fourth Person", A.key) == nil, "empty note on an unrated player stores nothing")
  as(A, dispatch, "note Jaina Proudmoore: me")
  ok(LAST_PRINT:find("note about yourself"), "cannot note self")
  ok(rating(A, "Jaina Proudmoore", A.key) == nil, "self note stores nothing")
  as(A, dispatch, "trust thrall doomhammer")
  ok(A.db.friends["Thrall Doomhammer"], "/wf trust adds")
  as(A, dispatch, "untrust Thrall")
  ok(not A.db.friends["Thrall Doomhammer"], "/wf untrust removes by first name")
  as(A, dispatch, "who Arthas Menethil")
  ok(LAST_PRINT:find("Jaina Proudmoore"), "/wf who lists authors")
  as(A, dispatch, "bogus")
  ok(LAST_PRINT:find("/wf"), "unknown command prints usage")
  as(A, function() WowFriendly_Bind("frown") end)
  ok(LAST_PRINT:find("No player under the mouse"), "binding without unit explains")
  units.mouseover = { name = "Hogger", surname = "Gnoll" }
  as(A, function() WowFriendly_Bind("frown") end)
  eq(rating(A, "Hogger Gnoll", A.key).r, -1, "binding rates mouseover")
  as(A, function() WowFriendly_Bind("smile2") end)
  eq(rating(A, "Hogger Gnoll", A.key).r, 2, "binding smile2 rates two smiles")
  as(A, function() WowFriendly_Bind("frown2") end)
  eq(rating(A, "Hogger Gnoll", A.key).r, -2, "binding frown2 rates two frowns")
  units = {}

  -- four-level commands
  local S, F = A.ns.SMILE_ICON, A.ns.FROWN_ICON
  as(A, dispatch, "veryhappy Arthas Menethil: carried us")
  e = rating(A, "Arthas Menethil", A.key)
  ok(e and e.r == 2 and e.n == "carried us", "/wf veryhappy stores two smiles with note")
  ok(LAST_PRINT:find(S .. S .. " very friendly", 1, true), "confirmation shows two smiles and label")
  as(A, dispatch, "-- Arthas Menethil")
  e = rating(A, "Arthas Menethil", A.key)
  ok(e and e.r == -2 and e.n == "carried us", "/wf -- stores two frowns and keeps the note")
  ok(LAST_PRINT:find(F .. F .. " big jerk", 1, true), "confirmation shows two frowns and label")
  units.target = { name = "Thrall", surname = "Doomhammer" }
  as(A, dispatch, "+")
  eq(rating(A, "Thrall Doomhammer", A.key).r, 1, "/wf + rates target one smile")
  as(A, dispatch, "-")
  eq(rating(A, "Thrall Doomhammer", A.key).r, -1, "/wf - rates target one frown")
  as(A, dispatch, "++")
  eq(rating(A, "Thrall Doomhammer", A.key).r, 2, "/wf ++ rates target two smiles")
  as(A, dispatch, "sad2")
  eq(rating(A, "Thrall Doomhammer", A.key).r, -2, "/wf sad2 rates target two frowns")
  as(A, dispatch, "happy2 : short note")
  e = rating(A, "Thrall Doomhammer", A.key)
  ok(e and e.r == 2 and e.n == "short note", "/wf happy2 with a leading-colon note uses the target")
  units = {}
  ok(as(A, A.ns.Rate, "Thrall Doomhammer", 3) == false and LAST_PRINT:find("two smiles"), "Rate rejects level 3 with a hint")
  eq(rating(A, "Thrall Doomhammer", A.key).r, 2, "rejected level leaves the rating alone")

  -- /wf who reports buckets in level order, then who said what
  local before = #PRINTS
  as(A, dispatch, "who Arthas Menethil")
  ok(PRINTS[before + 1]:find("Arthas Menethil: " .. F .. F .. " 1", 1, true), "/wf who summary shows the two-frown bucket")
  ok(LAST_PRINT:find(F .. F .. " Jaina Proudmoore", 1, true), "/wf who author line shows two frowns")

  -- core formatting helpers
  eq(A.ns.IconFor(2), S .. S, "IconFor(2) is two smiles")
  eq(A.ns.IconFor(1), S, "IconFor(1) is one smile")
  eq(A.ns.IconFor(-1), F, "IconFor(-1) is one frown")
  eq(A.ns.IconFor(-2), F .. F, "IconFor(-2) is two frowns")
  eq(A.ns.IconFor(0), "", "IconFor(0) is empty")
  eq(A.ns.IconFor(nil), "", "IconFor(nil) is empty")
  eq(A.ns.IconFor(7), S .. S, "IconFor caps at two icons")
  eq(A.ns.LevelText(1), S .. " friendly", "LevelText one smile")
  eq(A.ns.LevelText(-1), F .. " jerk", "LevelText one frown")
  eq(A.ns.SummaryText({ counts = { [2] = 2, [1] = 0, [-1] = 1, [-2] = 3 } }, "/"),
    S .. S .. " 2/" .. F .. " 1/" .. F .. F .. " 3", "SummaryText skips empty buckets and keeps level order")
  eq(A.ns.SummaryText(nil), "", "SummaryText tolerates nil")
  eq(A.ns.SummaryText({ counts = { [1] = 1 }, notes = 2 }, "/"), S .. " 1/2 notes", "SummaryText appends the note-only count")
  eq(A.ns.SummaryText({ counts = {}, notes = 1 }), "1 note", "SummaryText with only a note")
  eq(A.ns.SummaryText({ counts = {} }), "", "SummaryText empty when nothing is rated")

  network.clients[A.key] = nil
  flush()
end

---------------------------------------------------------------------------
-- Encoding
---------------------------------------------------------------------------
section("Encoding")
do
  local A = NewClient("Jaina", "Proudmoore", { bnID = 1 })
  local C = A.ns.Comms
  ok(C.Available(), "comms available with libs")
  local tbl = { m = "R", e = { g = "Arthas Menethil", a = "Jaina Proudmoore", r = -1, t = 1700000000, n = "ninja looted" }, k = "Jaina Proudmoore" }
  local wire = C.Encode(tbl)
  ok(type(wire) == "string" and #wire < 255, "single rating fits a Battle.net message: " .. tostring(wire and #wire))
  local back = C.Decode(wire)
  ok(back and back.e.g == "Arthas Menethil" and back.e.r == -1 and back.e.n == "ninja looted", "wire round trip")
  ok(C.Decode("garbage\1\2") == nil, "garbage rejected")
  ok(C.Decode("") == nil, "empty rejected")
  local printable = C.EncodeForPrint(tbl)
  ok(printable:sub(1, 4) == "WF1:", "print encoding has prefix")
  ok(not printable:find("[^%w%(%):]"), "print encoding is safe to paste")
  back = C.DecodeFromPrint("  " .. printable .. "\n")
  ok(back and back.e.n == "ninja looted", "print round trip tolerates whitespace")
  back = C.DecodeFromPrint(printable:sub(1, 4) .. printable:sub(6))
  ok(back == nil or back.e == nil or back.e.n ~= "ninja looted", "corrupted print string does not round trip")
  ok(C.DecodeFromPrint("not a string") == nil, "random text rejected")
  network.clients[A.key] = nil
  flush()
end

---------------------------------------------------------------------------
-- Sync between Battle.net friends
---------------------------------------------------------------------------
section("Sync over Battle.net")
do
  PRINTS = {}
  local A = NewClient("Jaina", "Proudmoore", { bnID = 1, bnFriends = { { bnID = 2 } } })
  local B = NewClient("Thrall", "Doomhammer", { bnID = 2, bnFriends = { { bnID = 1 } } })
  as(A, A.ns.Rate, "Arthas Menethil", -1, "ninja looted the sword")
  as(B, B.ns.Rate, "Uther Lightbringer", 1, "carried us")
  flush()
  ok(rating(B, "Arthas Menethil", A.key) == nil, "nothing shared before hello")

  as(A, A.ns.Comms.SyncNow, true)
  local count = flush()
  ok(count >= 4 and count <= 8, "handshake uses a handful of messages: " .. count)
  local e = rating(B, "Arthas Menethil", A.key)
  ok(e and e.r == -1 and e.n == "ninja looted the sword", "B received A's rating with author A")
  e = rating(A, "Uther Lightbringer", B.key)
  ok(e and e.r == 1 and e.n == "carried us", "A received B's rating (symmetric exchange)")
  ok(A.db.peers[B.key] and A.db.peers[B.key].lastSync, "A recorded lastSync for B")
  ok(B.db.peers[A.key] and B.db.peers[A.key].lastSync, "B recorded lastSync for A")

  -- live propagation of a new rating and a clear
  advance(200)
  as(A, A.ns.Rate, "Kelthuzad Necro", -1)
  flush()
  e = rating(B, "Kelthuzad Necro", A.key)
  ok(e and e.r == -1, "live RATE reached B")
  as(A, A.ns.Rate, "Kelthuzad Necro", 0)
  flush()
  e = rating(B, "Kelthuzad Necro", A.key)
  ok(e and e.r == 0, "clear propagates as tombstone")
  ok(B.ns.Ratings.Aggregate(B.db, "Kelthuzad Necro") == nil, "cleared rating no longer shown at B")

  -- B's own rating of Arthas does not clobber A's
  as(B, B.ns.Rate, "Arthas Menethil", 1, "was fine with me")
  flush()
  local agg = A.ns.Ratings.Aggregate(A.db, "Arthas Menethil")
  eq(agg.happy, 1, "A sees B's smile")
  eq(agg.sad, 1, "A keeps own frown")

  -- Entries about the receiver and entries claiming to be from the receiver are dropped
  as(A, A.ns.Rate, "Thrall Doomhammer", -1, "about B")
  flush()
  ok(rating(B, "Thrall Doomhammer", A.key) == nil, "ratings about the receiver are not delivered")
  local before = #PRINTS
  local forged = A.ns.Comms.Encode({ m = "R", e = { g = "Victim Person", a = B.key, r = -1, t = serverTime }, k = A.key })
  as(B, function() B.ns.frame:Fire("BN_CHAT_MSG_ADDON", "WOWFRIENDLY", forged, "WHISPER", 1) end)
  ok(rating(B, "Victim Person", B.key) == nil, "entries impersonating the receiver are dropped")

  -- Big note still fits over Battle.net (possibly shortened)
  advance(200)
  as(A, A.ns.Rate, "Longnote Person", 1, string.rep("word ", 20))
  flush()
  e = rating(B, "Longnote Person", A.key)
  ok(e and e.r == 1 and e.n and #e.n > 0 and #e.n <= 100, "long note arrives over Battle.net")

  -- Incremental sync only ships new entries
  advance(200)
  as(A, A.ns.Rate, "Later Person", 1)
  as(B, A.ns.Rate, "Not Delivered", 1) -- rated by B while messages flow
  flush()
  advance(200)
  as(A, A.ns.Comms.SyncNow, true)
  count = flush()
  ok(count <= 8, "second sync stays small: " .. count)
  ok(rating(B, "Later Person", A.key), "second sync delivered the new entry")

  -- Two-face levels travel like one-face levels: same wire size, same path, same chat
  local long = string.rep("word ", 20)
  local function wireSize(r)
    return #A.ns.Comms.Encode({ m = "R", e = { g = "Strong Person", a = A.key, r = r, t = serverTime, n = long }, k = A.key })
  end
  ok(math.abs(wireSize(2) - wireSize(1)) <= 2 and math.abs(wireSize(-2) - wireSize(-1)) <= 2, "two-face levels do not grow the Battle.net payload")
  advance(200)
  as(A, A.ns.Rate, "Strong Person", 2, long)
  flush()
  e = rating(B, "Strong Person", A.key)
  ok(e and e.r == 2 and e.n and #e.n > 0 and #e.n <= 100, "two smiles with a long note arrive over Battle.net")
  PRINTS = {}
  as(A, A.ns.Rate, "Worst Person", -2, "ninja")
  flush()
  e = rating(B, "Worst Person", A.key)
  ok(e and e.r == -2 and e.n == "ninja", "live RATE with two frowns reached B")
  local seen = false
  for _, p in ipairs(PRINTS) do
    if p:find("Worst Person", 1, true) and p:find(B.ns.FROWN_ICON .. B.ns.FROWN_ICON .. " big jerk", 1, true) then seen = true end
  end
  ok(seen, "B's chat message shows two frowns")
  as(B, B.ns.Rate, "Strong Person", -1, "meh")
  flush()
  agg = A.ns.Ratings.Aggregate(A.db, "Strong Person")
  eq(agg.counts[2], 1, "A keeps own two smiles")
  eq(agg.counts[-1], 1, "A sees B's one frown")
  eq(agg.counts[1] + agg.counts[-2], 0, "other buckets stay empty")

  -- Notes without a rating travel like ratings
  advance(200)
  PRINTS = {}
  as(A, A.ns.SetNote, "Noted Person", "watch the pulls")
  flush()
  e = rating(B, "Noted Person", A.key)
  ok(e and e.r == 0 and e.n == "watch the pulls", "note-only entry reached B over Battle.net")
  agg = B.ns.Ratings.Aggregate(B.db, "Noted Person")
  ok(agg and agg.notes == 1 and agg.happy + agg.sad == 0, "B shows the note without a rating")
  seen = false
  for _, p in ipairs(PRINTS) do
    if p:find('Jaina Proudmoore noted Noted Person: "watch the pulls"', 1, true) then seen = true end
  end
  ok(seen, "B's chat message says noted, not cleared")
  as(A, A.ns.SetNote, "Wordy Person", long)
  flush()
  e = rating(B, "Wordy Person", A.key)
  ok(e and e.r == 0 and e.n and #e.n > 0, "long note-only entry arrives over Battle.net with a note")
  as(A, A.ns.Rate, "Noted Person", 1)
  flush()
  e = rating(B, "Noted Person", A.key)
  ok(e and e.r == 1 and e.n == "watch the pulls", "rating a noted player later keeps the note at B")
  as(A, A.ns.Rate, "Wordy Person", 0)
  flush()
  e = rating(B, "Wordy Person", A.key)
  ok(e and e.r == 0 and e.n == nil, "clearing a note-only entry propagates as a tombstone")
  ok(B.ns.Ratings.Aggregate(B.db, "Wordy Person") == nil, "cleared note no longer shown at B")

  -- A note-only entry too big for Battle.net is dropped, never sent without its note
  -- (that would be a tombstone). Find a name where only the noteless form would fit.
  do
    local seed, letters = 7, {}
    for i = 1, 400 do
      seed = (seed * 1103515245 + 12345) % 2147483648
      letters[i] = string.char(97 + math.floor(seed / 65536) % 26)
    end
    local junk = table.concat(letters)
    local function size(len, note)
      return #A.ns.Comms.Encode({ m = "R", e = { g = junk:sub(1, len), a = A.key, r = 0, t = serverTime, n = note }, k = A.key }) + 1
    end
    local len
    for l = 100, 400 do
      if size(l, nil) <= 255 and size(l, "x") > 255 then len = l break end
    end
    ok(len ~= nil, "found a payload that only fits without its note")
    if len then
      flush()
      local sent = as(A, function()
        return A.ns.Comms._internal.SendEntryBN({ via = "BN", target = 2 }, { g = junk:sub(1, len), a = A.key, r = 0, t = serverTime, n = "x" }, "NORMAL")
      end)
      eq(sent, false, "over-long note-only entry is not sent")
      eq(#network.pending, 0, "over-long note-only entry never goes out as a tombstone")
    end
  end

  -- Untrusted: C is in A's party but not a friend
  local C = NewClient("Sneaky", "Stranger", { bnID = 3, party = "p1" })
  A.party = "p1"
  as(C, C.ns.Rate, "Innocent Bystander", -1, "poison")
  as(C, C.ns.Comms.SyncNow, true)
  flush()
  ok(rating(A, "Innocent Bystander", "Sneaky Stranger") == nil, "untrusted party member's data is ignored")
  ok(A.ns.Comms._internal.peers()["Sneaky Stranger"] == nil, "untrusted sender is not remembered as a peer")

  -- A first name alone trusts nobody: every Sneaky would get in, and it cannot be whispered
  advance(200)
  A.db.friends["Sneaky"] = true
  C.db.friends["Jaina"] = true
  network.log = {}
  as(C, C.ns.Comms.SyncNow, true)
  flush()
  ok(rating(A, "Innocent Bystander", "Sneaky Stranger") == nil, "a trusted first name alone does not trust the sender")
  local whispered = false
  eachLogged(function(msg) if msg.dist == "WHISPER" then whispered = true end end)
  ok(not whispered, "and no hello is whispered to a first name")
  as(A, A.ns.Commands.dispatch, "trust sneaky")
  ok(LAST_PRINT:find("Use both names", 1, true) and A.db.friends["Sneaky"] == true, "/wf trust asks for both names")
  as(A, A.ns.Commands.dispatch, "trusted")
  ok(printed("Sneaky has no surname and is not used"), "/wf trusted points out entries without a surname")

  -- Now trust each other with both names (the sender string is "Sneaky Stranger")
  advance(200)
  A.db.friends["Sneaky"], C.db.friends["Jaina"] = nil, nil
  A.db.friends["Sneaky Stranger"] = true
  C.db.friends["Jaina Proudmoore"] = true
  as(C, C.ns.Comms.SyncNow, true)
  flush()
  e = rating(A, "Innocent Bystander", "Sneaky Stranger")
  ok(e and e.r == -1, "trusted sender accepted over party/whisper")

  -- A note-only entry over the normal addon channel (whisper between trusted characters)
  as(C, C.ns.SetNote, "Whisper Noted", "from the addon channel")
  flush()
  e = rating(A, "Whisper Noted", "Sneaky Stranger")
  ok(e and e.r == 0 and e.n == "from the addon channel", "note-only entry reached A over the addon channel")

  -- Relay: B is not C's friend, but learns C's rating through A
  advance(200)
  as(A, A.ns.Comms.SyncNow, true)
  flush()
  e = rating(B, "Innocent Bystander", "Sneaky Stranger")
  ok(e and e.r == -1 and e.n == "poison", "relayed rating keeps the original author")
  e = rating(B, "Whisper Noted", "Sneaky Stranger")
  ok(e and e.r == 0 and e.n == "from the addon channel", "relayed note-only entry keeps its note")

  -- Lockdown queues sends, then drains on restriction change
  advance(200)
  lockdown = true
  as(A, A.ns.Rate, "Locked Person", -1)
  ok(A.ns.Comms.QueueLength() > 0, "rating during lockdown is queued")
  flush()
  ok(rating(B, "Locked Person", A.key) == nil, "nothing sent during lockdown")
  lockdown = false
  as(A, function() A.ns.frame:Fire("ADDON_RESTRICTION_STATE_CHANGED", 1, 0) end)
  flush()
  eq(A.ns.Comms.QueueLength(), 0, "queue drained after lockdown")
  ok(rating(B, "Locked Person", A.key), "queued rating delivered after lockdown")

  -- Export from A, import into a fresh client D
  local D = NewClient("Fresh", "Person", {})
  local exported = as(A, function() return A.ns.Comms.EncodeForPrint(A.ns.Ratings.ToTable(A.db)) end)
  local added = select(1, D.ns.Ratings.FromTable(D.db, D.ns.Comms.DecodeFromPrint(exported), D.ns.Identity.IsValidKey, D.key))
  ok(added >= 5, "import of export adds entries: " .. added)
  ok(rating(D, "Arthas Menethil", A.key) and rating(D, "Arthas Menethil", B.key), "import carries every author")

  -- Guild sharing off: guild hello ignored; on: accepted
  local G1 = NewClient("Alpha", "Guildone", { guild = "g" })
  local G2 = NewClient("Beta", "Guildtwo", { guild = "g" })
  as(G1, G1.ns.Rate, "Guild Target", 1, "nice")
  as(G1, function() G1.db.settings.shareGuild = true; G1.ns.Comms.OnGuildSharingChanged(true) end)
  flush()
  ok(rating(G2, "Guild Target", G1.key) == nil, "guild data ignored while sharing is off at the receiver")
  advance(200)
  as(G2, function() G2.db.settings.shareGuild = true; G2.ns.Comms.OnGuildSharingChanged(true) end)
  as(G1, G1.ns.Comms.HelloGuild, true)
  flush()
  e = rating(G2, "Guild Target", G1.key)
  ok(e and e.r == 1, "guild sharing exchanges ratings when both opt in")
end

---------------------------------------------------------------------------
-- Tooltip and right-click menu with notes that have no rating
---------------------------------------------------------------------------
section("Tooltip and menu")
do
  network.clients = {}
  local A = NewClient("Jaina", "Proudmoore", {})
  local menuHook
  Menu = { ModifyMenu = function(_, fn) menuHook = fn end }
  local popup
  StaticPopup_Show = function(which, text, _, data) popup = { which = which, text = text, data = data } end
  as(A, function()
    for _, file in ipairs({ "Tooltip", "Menu" }) do
      assert(loadfile("WowFriendly/" .. file .. ".lua"))("WowFriendly", A.ns)
    end
  end)
  Menu = nil
  local S = A.ns.SMILE_ICON

  local function tooltipLines(key)
    local lines = {}
    local tip = { AddLine = function(_, text) lines[#lines + 1] = text end }
    as(A, A.ns.Tooltip.AddLines, tip, key)
    return lines
  end
  local function menuLabels(key)
    local labels, actions = {}, {}
    local sub = { CreateButton = function(_, label, fn) labels[#labels + 1] = label; actions[label] = fn end }
    local root = { CreateDivider = function() end, CreateButton = function() return sub end }
    as(A, menuHook, nil, root, { name = key:match("^(%S+)"), server = key:match("^%S+ (.+)$") })
    return labels, actions
  end
  local function has(list, text)
    for _, v in ipairs(list) do if v == text then return true end end
    return false
  end

  -- unrated player: the note button is there, the clear button is not
  local labels, actions = menuLabels("Arthas Menethil")
  ok(has(labels, "Set note..."), "menu offers Set note for an unrated player")
  ok(not has(labels, "Clear my rating") and not has(labels, "Clear my note"), "menu has no clear button for an unrated player")
  ok(not has(labels, "Show ratings in chat"), "menu has no chat button when nothing is known")
  as(A, actions["Set note..."])
  ok(popup and popup.which == "WOWFRIENDLY_NOTE" and popup.data.key == "Arthas Menethil" and popup.data.note == "", "Set note opens an empty popup without a rating")

  -- note-only entry
  as(A, A.ns.SetNote, "Arthas Menethil", "pulls for the tank")
  labels, actions = menuLabels("Arthas Menethil")
  ok(has(labels, "Edit note...") and has(labels, "Clear my note") and has(labels, "Show ratings in chat"), "menu for a noted player: edit, clear note, show")
  as(A, actions["Edit note..."])
  eq(popup.data.note, "pulls for the tank", "Edit note opens the popup with the current note")
  local lines = tooltipLines("Arthas Menethil")
  eq(lines[1], "WowFriendly", "tooltip header")
  eq(lines[2], 'You  "pulls for the tank"', "tooltip shows my note-only entry on the You row, without an icon")
  eq(#lines, 2, "nothing but the header and the You row")
  A.db.settings.showNotes = false
  lines = tooltipLines("Arthas Menethil")
  eq(lines[2], "You  1 note", "the note itself is left out when notes are hidden")
  A.db.settings.showNotes = true
  A.db.settings.showAuthors = false
  lines = tooltipLines("Arthas Menethil")
  eq(lines[2], 'You  "pulls for the tank"', "my own note stays when authors are hidden")
  A.db.settings.showAuthors = true

  -- rated with a note, then rated without
  as(A, A.ns.Rate, "Arthas Menethil", 1)
  labels = menuLabels("Arthas Menethil")
  ok(has(labels, "Edit note...") and has(labels, "Clear my rating"), "menu for a rated player with a note")
  lines = tooltipLines("Arthas Menethil")
  eq(lines[2], "You  " .. S .. '  "pulls for the tank"', "tooltip keeps the note after rating")
  as(A, A.ns.SetNote, "Arthas Menethil", "")
  labels, actions = menuLabels("Arthas Menethil")
  ok(has(labels, "Set note...") and has(labels, "Clear my rating"), "menu for a rated player without a note")
  as(A, actions["Clear my rating"])
  labels = menuLabels("Arthas Menethil")
  ok(has(labels, "Set note...") and not has(labels, "Clear my rating"), "menu after clearing")
  eq(#tooltipLines("Arthas Menethil"), 0, "no tooltip lines after clearing")
  StaticPopup_Show = nil
end

---------------------------------------------------------------------------
-- Schema migration (version 1 -> 2)
---------------------------------------------------------------------------
section("Migration")
do
  reset()
  local old = {
    version = 1,
    ratings = {
      ["Arthas Menethil"] = {
        ["Jaina Proudmoore"] = { r = -1, t = 1600000000, n = "mine", rt = 1600000000 },
        ["Thrall Doomhammer"] = { r = 1, t = 1600000000, rt = 1600000000 },
      },
    },
    friends = { ["Thrall Doomhammer"] = true },
    peers = {},
    settings = { shareGuild = true, syncBattleNet = false },
  }
  local A = NewClient("Jaina", "Proudmoore", { db = old })
  eq(A.db.version, 2, "database version is 2")
  eq(rating(A, "Arthas Menethil", A.key).src, "self", "my existing ratings become self")
  eq(rating(A, "Arthas Menethil", "Thrall Doomhammer").src, "friend", "everyone else's become friend")
  ok(type(A.db.public) == "table" and type(A.db.encounters) == "table" and type(A.db.ignored) == "table", "new stores are created")
  local s = A.db.settings
  ok(s.shareGuild == true and s.syncBattleNet == false, "existing settings are kept")
  ok(s.shareFriends == true and s.shareGroup == false and s.shareEveryone == false, "Friends starts on, Group and Everyone start off")
  ok(s.groupAlerts == true and s.promptAfterGroup == true and s.distrustFrowned == false, "new option defaults")
  local B = NewClient("Fresh", "Install", {})
  ok(B.db.settings.shareGuild == false and B.db.version == 2, "a fresh install has Guild off")
end

---------------------------------------------------------------------------
-- Guild circle: own ratings only, in both directions
---------------------------------------------------------------------------
section("Guild circle")
do
  reset()
  local G1 = NewClient("Alpha", "Guildone", { guild = "g" })
  local G2 = NewClient("Beta", "Guildtwo", { guild = "g" })
  local F = NewClient("Fiona", "Friend", {})
  as(G1, G1.ns.Rate, "Own Target", 1, "mine to share")
  -- Something a friend told G1, with a note: it must never reach the guild.
  as(G1, function()
    G1.ns.Ratings.Merge(G1.db, "Friend Target", "Jaina Proudmoore", { r = -2, t = serverTime, n = "private note" }, "friend")
  end)
  flush()
  network.log = {}
  as(G1, G1.ns.Sync.SetCircle, "guild", true)
  as(G2, G2.ns.Sync.SetCircle, "guild", true)
  flush()
  local e = rating(G2, "Own Target", G1.key)
  ok(e and e.r == 1 and e.n == "mine to share", "a guild member receives my own rating and note")
  eq(e and e.src, "guild", "and stores it as heard from the guild")
  ok(rating(G2, "Friend Target", "Jaina Proudmoore") == nil, "a guild member never receives a friend's rating")
  local leaked = false
  eachLogged(function(_, tbl) if mentions(tbl, "Friend Target") then leaked = true end end)
  ok(not leaked, "the friend's rating and note are in no message at all")
  eq(as(G2, G2.ns.Trust.Classify, { via = "ADDON", senderKey = "Alpha Guildone", distribution = "WHISPER" }), "guild", "guild member classified as guild")

  -- A guild member may only speak for themselves.
  local t = serverTime
  inject(G2, G1, { m = "D", e = { { g = "Relay Victim", a = "Other Author", r = -1, t = t, n = "relayed" } }, k = G1.key }, "GUILD")
  ok(rating(G2, "Relay Victim", "Other Author") == nil, "an entry relayed by a guild member (D) is dropped")
  inject(G2, G1, { m = "R", e = { g = "Relay Victim", a = "Other Author", r = -1, t = t }, k = G1.key }, "GUILD")
  ok(rating(G2, "Relay Victim", "Other Author") == nil, "an entry relayed by a guild member (R) is dropped")
  inject(G2, G1, { m = "R", e = { g = "Second Own", a = G1.key, r = -1, t = t }, k = G1.key }, "GUILD")
  ok(rating(G2, "Second Own", G1.key) ~= nil, "their own rating is accepted")
  inject(G2, G1, { m = "O", e = { { g = "Opinion Target", r = -1, t = t, p = 1 } }, k = G1.key }, "GUILD")
  ok(G2.db.public["Opinion Target"] == nil and next(G2.ns.session.group) == nil, "a guild member's O is dropped")
  flush()

  -- A live rating goes out on the guild channel and arrives as guild.
  advance(200)
  as(G1, G1.ns.Rate, "Live Target", -1, "live")
  flush()
  e = rating(G2, "Live Target", G1.key)
  ok(e and e.r == -1 and e.src == "guild", "live rating reaches the guild")

  -- What the guild told G2 is not passed on to G2's friends; G2's own ratings are.
  as(G2, G2.ns.Rate, "Betas Own", 2)
  G2.db.friends["Fiona Friend"] = true
  F.db.friends["Beta Guildtwo"] = true
  advance(200)
  as(F, F.ns.Comms.SyncNow, true)
  flush()
  ok(rating(F, "Betas Own", G2.key) ~= nil, "the friend gets G2's own rating")
  ok(rating(F, "Own Target", G1.key) == nil and rating(F, "Live Target", G1.key) == nil, "guild-sourced ratings are not relayed to friends")

  -- Ignoring a guild member drops what they send from then on.
  as(G2, G2.ns.SetIgnored, G1.key, true)
  advance(200)
  as(G1, G1.ns.Rate, "After Ignore", -2)
  flush()
  ok(rating(G2, "After Ignore", G1.key) == nil, "an ignored guild member's rating is dropped on receipt")
  local rep = as(G2, G2.ns.ReputationFor, "Live Target")
  ok(rep.circles.guild == nil, "and what they said before is hidden")
  as(G2, G2.ns.SetIgnored, G1.key, false)
  rep = as(G2, G2.ns.ReputationFor, "Live Target")
  ok(rep.circles.guild and rep.circles.guild.counts[-1] == 1, "un-ignoring shows it again")
end

---------------------------------------------------------------------------
-- A friend still on 0.2.0 / 0.3.0 (no flags, never sends or understands O)
---------------------------------------------------------------------------
section("Old-format friend")
do
  reset()
  local B = NewClient("Thrall", "Doomhammer", { bnID = 2, bnFriends = { { bnID = 9 } } })
  B.db.settings.shareEveryone = true
  as(B, B.ns.Rate, "Uther Lightbringer", 1, "carried us")
  as(B, function() B.ns.Public.Merge(B.db, "Public Target", "Some Stranger", { r = -1, t = serverTime }) end)
  flush()
  local function fromOld(tbl)
    as(B, function() B.ns.frame:Fire("BN_CHAT_MSG_ADDON", "WOWFRIENDLY", B.ns.Comms.Encode(tbl), "WHISPER", 9) end)
  end
  local function outgoing()
    local list = {}
    for _, msg in ipairs(network.pending) do list[#list + 1] = decoded(msg) end
    network.pending = {}
    return list
  end
  fromOld({ m = "H", v = 1, c = 1, k = "Old Friend" })
  local out = outgoing()
  ok(#out == 1 and out[1].m == "S" and out[1].t == 0, "an old-format hello is answered with a since request")
  eq(B.ns.Trust.Peers()["Old Friend"].flags, nil, "no flags are recorded for an old client")
  fromOld({ m = "S", t = 0, k = "Old Friend" })
  out = outgoing()
  local delta, sawO = nil, false
  for _, tbl in ipairs(out) do
    if tbl.m == "D" then delta = tbl end
    if tbl.m == "O" then sawO = true end
  end
  ok(delta and #delta.e == 1 and delta.e[1].g == "Uther Lightbringer" and delta.e[1].n == "carried us", "their since is answered with a delta")
  local onlyOldFields = true
  for k in pairs(delta and delta.e[1] or {}) do
    if not (k == "g" or k == "a" or k == "r" or k == "t" or k == "n") then onlyOldFields = false end
  end
  ok(onlyOldFields, "delta entries carry only the 0.2.0 fields (no src, no flags)")
  ok(not sawO, "an old client is never sent O")
  fromOld({ m = "D", e = { { g = "Old Target", a = "Old Friend", r = -1, t = serverTime, n = "from old" } }, k = "Old Friend" })
  local e = rating(B, "Old Target", "Old Friend")
  ok(e and e.r == -1 and e.n == "from old" and e.src == "friend", "an old-format delta merges as a friend's")
  fromOld({ m = "R", e = { g = "Old Live", a = "Third Friend", r = 2, t = serverTime }, k = "Old Friend" })
  e = rating(B, "Old Live", "Third Friend")
  ok(e and e.r == 2 and e.src == "friend", "an old-format live rating (relayed by a friend) merges")
  advance(200)
  as(B, B.ns.Rate, "New Target", 1)
  out = outgoing()
  ok(#out == 1 and out[1].m == "R" and out[1].e.g == "New Target", "my live rating still goes to the old friend as R")
end

---------------------------------------------------------------------------
-- Group circle: strangers in a group tell each other their own ratings
---------------------------------------------------------------------------
section("Group circle")
do
  reset()
  local X = NewClient("Xavier", "Stranger", { party = "g1" })
  local Y = NewClient("Yolanda", "Unknown", { party = "g1" })
  local T = NewClient("Tobias", "Target", { party = "g1" })
  for _, c in ipairs({ X, Y, T }) do c.db.settings.shareGroup = true end
  as(X, X.ns.Rate, T.key, -1, "stood in fire")
  as(X, X.ns.Rate, Y.key, -2, "about Yolanda")
  as(X, X.ns.Rate, "Far Away", 1)
  as(Y, Y.ns.Rate, T.key, 2, "great healer")
  flush()
  network.log = {}
  PRINTS = {}
  rosterUpdate(X, Y, T)
  flush()

  local YS, XS, TS = Y.ns.session.group, X.ns.session.group, T.ns.session.group
  local e = YS[T.key] and YS[T.key][X.key]
  ok(e and e.r == -1, "Y heard X's rating of the third member")
  ok(e and e.n == nil, "without the note")
  e = XS[T.key] and XS[T.key][Y.key]
  ok(e and e.r == 2, "X heard Y's rating of the third member")
  ok(YS[Y.key] == nil and XS[X.key] == nil and TS[T.key] == nil, "nobody hears anything about themselves")
  ok(TS[Y.key] and TS[Y.key][X.key] and TS[Y.key][X.key].r == -2, "the third member hears what was said about the others")
  ok(YS["Far Away"] == nil and Y.db.public["Far Away"] == nil, "ratings of people outside the group stay home")
  ok(rating(Y, T.key, X.key) == nil and next(Y.db.public) == nil, "nothing a stranger said is written to the saved ratings")
  ok(Y.db.peers[X.key] == nil, "strangers are not saved as peers")
  eq(as(Y, Y.ns.Trust.Classify, { via = "ADDON", senderKey = "Xavier Stranger", distribution = "PARTY" }), "group", "group member classified as group")

  local partyOnlyHello, opinionsWhispered, noNotes, noAuthors, notToTarget, sawO = true, true, true, true, true, false
  eachLogged(function(msg, tbl)
    if msg.dist == "PARTY" and tbl.m ~= "H" then partyOnlyHello = false end
    if tbl.m == "O" then
      sawO = true
      if msg.dist ~= "WHISPER" then opinionsWhispered = false end
      local recipient = findClient(msg.target)
      for _, entry in ipairs(tbl.e) do
        if entry.n ~= nil then noNotes = false end
        if entry.a ~= nil then noAuthors = false end
        if recipient and entry.g == recipient.key then notToTarget = false end
      end
    elseif tbl.m ~= "H" then
      partyOnlyHello = false
    end
  end)
  ok(sawO, "opinions were exchanged")
  ok(partyOnlyHello, "nothing but hellos goes out on the party channel (and no S, D or R at all)")
  ok(opinionsWhispered, "opinions are whispered")
  ok(noNotes, "no note crosses")
  ok(noAuthors, "opinions carry no author field")
  ok(notToTarget, "the rated member is never sent their own rating")

  -- what Y now sees
  local rep = as(Y, Y.ns.ReputationFor, T.key)
  ok(rep.circles.you and rep.circles.group and rep.circles.group.counts[-1] == 1 and rep.circles.group.entries[1].author == X.key, "reputation shows You and Group")
  ok(printed("Tobias Target is in your group", "Group: " .. Y.ns.FROWN_ICON .. " 1"), "one warning line names the circle and the count")
  local warnings = 0
  for _, line in ipairs(PRINTS) do
    if line:find("Tobias Target is in your group", 1, true) and line:find("Group: ", 1, true) then warnings = warnings + 1 end
  end
  eq(warnings, 1, "the warning is printed once (to the one member who heard a frown they did not give)")
  ok(printed("Tobias Target is in your group", "You: one frown: stood in fire"), "my own frown is recalled when we group again")

  -- receiving never sends
  local t = serverTime + 1
  inject(Y, X, { m = "O", e = { { g = T.key, r = -2, t = t } }, k = X.key })
  eq(#network.pending, 0, "an O causes no outbound message")
  eq(YS[T.key][X.key].r, -2, "and a newer opinion replaces the older one")

  -- a group member may send H and O, nothing else
  inject(Y, X, { m = "S", t = 0, k = X.key })
  eq(#network.pending, 0, "a since request from a group member is not answered")
  inject(Y, X, { m = "D", e = { { g = "Victim Person", a = X.key, r = -1, t = t, n = "x" } }, k = X.key })
  inject(Y, X, { m = "R", e = { g = "Victim Person", a = X.key, r = -1, t = t, n = "x" }, k = X.key })
  ok(rating(Y, "Victim Person", X.key) == nil, "D and R from a group member are dropped")

  -- the author is whoever the server says sent it
  inject(Y, X, { m = "O", e = { { g = T.key, a = "Jaina Proudmoore", r = -2, t = t, p = 1 } }, k = X.key })
  ok(YS[T.key]["Jaina Proudmoore"] == nil and next(Y.db.public) == nil, "a stranger cannot name another author")
  inject(Y, X, { m = "O", e = { { g = "Far Away", r = 1, t = t + 1 } }, k = T.key })
  ok(YS["Far Away"] == nil, "group-only opinions about people outside the group are not kept")
  inject(Y, X, { m = "O", e = { { g = T.key, r = 1, t = t + 2 } }, k = T.key })
  ok(YS[T.key][T.key] == nil and YS[T.key][X.key].r == 1, "claiming another member's name changes nothing: stored under the sender")
  inject(Y, X, { m = "O", e = { { g = Y.key, r = -2, t = t }, { g = X.key, r = 2, t = t }, { g = T.key, r = 5, t = t + 9 }, { g = T.key, r = 1, t = "x" }, "junk" }, k = X.key })
  ok(YS[Y.key] == nil and YS[X.key] == nil and YS[T.key][X.key].r == 1, "entries about me, about the sender, or malformed are skipped")

  -- a rating changed during the group is whispered on
  advance(10)
  as(X, X.ns.Rate, T.key, 2)
  flush()
  eq(YS[T.key][X.key].r, 2, "a changed rating reaches the group")
  ok(TS[T.key] == nil, "and still not its target")
  as(X, X.ns.Rate, T.key, 0)
  flush()
  ok(YS[T.key] == nil or YS[T.key][X.key] == nil, "a cleared rating is withdrawn from the group")

  -- friends' and guild frowns are named in the warning
  as(Y, function()
    Y.ns.Ratings.Merge(Y.db, T.key, "Jaina Proudmoore", { r = -2, t = serverTime, n = "ninja looted the sword" }, "friend")
    Y.ns.Ratings.Merge(Y.db, T.key, "Guild Mate", { r = -1, t = serverTime }, "guild")
  end)
  local text = as(Y, function() return Y.ns.Meet.WarningText(Y.ns.ReputationFor(T.key)) end)
  ok(text:find("Friends: two frowns from Jaina Proudmoore: ninja looted the sword", 1, true), "warning names the friend who frowned and their note")
  ok(text:find("Guild: one frown from Guild Mate", 1, true), "warning names the guild member who frowned")
  Y.db.settings.groupAlerts = false
  PRINTS = {}
  as(Y, Y.ns.Meet.Reset)
  as(Y, Y.ns.Meet.CheckWarnings)
  ok(not printed("is in your group"), "no warning with groupAlerts off")
  Y.db.settings.groupAlerts = true

  -- a member who joins later is told about, and told
  advance(200)
  local L = NewClient("Lothar", "Latecomer", { party = "g1" })
  L.db.settings.shareGroup = true
  as(X, X.ns.Rate, L.key, -1, "late and rude")
  flush()
  network.log = {}
  rosterUpdate(X, Y, T, L)
  flush()
  ok(X.ns.session.group[L.key] == nil, "X has no opinions of the newcomer but their own")
  ok(T.ns.session.group[L.key] and T.ns.session.group[L.key][X.key] and T.ns.session.group[L.key][X.key].r == -1, "known group peers are told about the newcomer")
  ok(L.ns.session.group[L.key] == nil, "the newcomer is not told about themselves")
  ok(L.ns.session.group[Y.key] and L.ns.session.group[Y.key][X.key], "the newcomer hears about the others")
  local toldTwice = 0
  eachLogged(function(msg, tbl)
    if tbl.m == "O" and msg.from == X and msg.target == "Tobias Target" and mentions(tbl, Y.key) then toldTwice = toldTwice + 1 end
  end)
  eq(toldTwice, 0, "a peer is told about each member once, not again on every roster change")

  -- Group off at the receiver: nothing is kept and nothing is answered
  reset()
  local P = NewClient("Petra", "Private", { party = "g2" })
  local Q = NewClient("Quinn", "Sharing", { party = "g2" })
  local Z = NewClient("Zed", "Third", { party = "g2" })
  Q.db.settings.shareGroup = true
  Z.db.settings.shareGroup = true
  as(P, P.ns.Rate, Z.key, -1)
  as(Q, Q.ns.Rate, Z.key, -2)
  rosterUpdate(P, Q, Z)
  flush()
  ok(next(P.ns.session.group) == nil and P.ns.Trust.Peers()[Q.key] == nil, "with Group off, group members are not listened to")
  ok(Q.ns.session.group[Z.key] == nil, "and my ratings are not sent to them")
  local sentO = false
  eachLogged(function(msg, tbl) if tbl.m == "O" and (msg.from == P or msg.target == "Petra Private") then sentO = true end end)
  ok(not sentO, "no opinions to or from the member with Group off")

  -- the group ends: everything heard for it is forgotten
  reset()
  X = NewClient("Xavier", "Stranger", { party = "g3" })
  Y = NewClient("Yolanda", "Unknown", { party = "g3" })
  T = NewClient("Tobias", "Target", { party = "g3" })
  for _, c in ipairs({ X, Y, T }) do c.db.settings.shareGroup = true end
  as(X, X.ns.Rate, T.key, -1)
  rosterUpdate(X, Y, T)
  flush()
  ok(Y.ns.session.group[T.key] ~= nil and countKeys(Y.ns.Meet.Peers()) == 2, "group data is there while the group lasts")
  Y.party = nil
  rosterUpdate(X, Y, T)
  flush()
  ok(next(Y.ns.session.group) == nil, "the session is empty after the group ends")
  eq(countKeys(Y.ns.Meet.Peers()), 0, "group peers are forgotten")
  ok(X.ns.Meet.Peers()[Y.key] == nil and X.ns.Meet.Peers()[T.key] ~= nil, "the others drop only the member who left")
  eq(as(X, X.ns.Trust.Classify, { via = "ADDON", senderKey = "Yolanda Unknown", distribution = "WHISPER" }), nil, "a former group member is a stranger again")

  -- at most 10 group peers
  reset()
  local raid = {}
  for i = 1, 13 do
    local c = NewClient("Raider" .. string.char(64 + i), "Member", { party = "r1", raid = true })
    c.db.settings.shareGroup = true
    raid[i] = c
  end
  rosterUpdate(unpack(raid))
  flush(5000)
  eq(countKeys(raid[1].ns.Trust.RosterList()), 12, "a raid roster is read from the raid units")
  eq(countKeys(raid[1].ns.Meet.Peers()), 10, "exchange is capped at 10 group peers")
end

---------------------------------------------------------------------------
-- Encounters: who you grouped with
---------------------------------------------------------------------------
section("Encounters")
do
  reset()
  local X = NewClient("Xavier", "Stranger", { party = "e1" })
  local Y = NewClient("Yolanda", "Unknown", { party = "e1" })
  local T = NewClient("Tobias", "Target", { party = "e1" })
  local finished
  as(Y, function() Y.ns.On("GROUP_FINISHED", function(members, recorded) finished = { members = members, recorded = recorded } end) end)
  rosterUpdate(X, Y, T)
  flush()
  advance(30)
  Y.party = nil
  rosterUpdate(Y)
  ok(next(Y.db.encounters) == nil, "a group of 30 seconds that finished nothing is not recorded")
  ok(finished and finished.recorded == false and #finished.members == 2, "GROUP_FINISHED still reports the members")

  Y.party = "e1"
  rosterUpdate(Y)
  advance(700)
  local when = serverTime
  Y.party = nil
  rosterUpdate(Y)
  local e = Y.db.encounters[X.key]
  ok(e and e.n == 1 and e.last == when and e.where == "Elwynn Forest", "a group of more than ten minutes is recorded with time and place")
  ok(Y.db.encounters[T.key] and Y.db.encounters[Y.key] == nil, "every other member is recorded, not me")
  ok(finished.recorded == true, "GROUP_FINISHED says it was recorded")
  eq(Y.ns.lastGroup and #Y.ns.lastGroup, 2, "the last group is remembered for /wf group")

  -- a short group that finished something counts
  Y.party = "e1"
  rosterUpdate(Y)
  advance(60)
  as(Y, function() Y.ns.frame:Fire("ENCOUNTER_END", 1, "Boss", 1, 5, 0) end)
  Y.party = nil
  rosterUpdate(Y)
  eq(Y.db.encounters[X.key].n, 1, "a wipe does not make a short group count")
  Y.party = "e1"
  rosterUpdate(Y)
  advance(60)
  as(Y, function() Y.ns.frame:Fire("ENCOUNTER_END", 1, "Boss", 1, 5, 1) end)
  Y.party = nil
  rosterUpdate(Y)
  eq(Y.db.encounters[X.key].n, 2, "a short group with a boss kill counts")
  ok(as(Y, function() return Y.ns.EncounterText(Y.db.encounters[X.key]) end):find("^Grouped with you 2 times, last %d+ %a+ %(Elwynn Forest%)$"), "encounter line wording")
  eq(as(Y, function() return Y.ns.EncounterText({ n = 1 }) end), "Grouped with you once", "encounter line for a single group")

  -- members whose names cannot be read are skipped, and do not look like leavers
  reset()
  X = NewClient("Xavier", "Stranger", { party = "e2" })
  Y = NewClient("Yolanda", "Unknown", { party = "e2" })
  T = NewClient("Tobias", "Target", { party = "e2" })
  rosterUpdate(Y)
  eq(#Y.ns.Trust.RosterList(), 2, "both members are readable at first")
  units.party1 = { name = SECRET } -- Tobias becomes unreadable (first in name order)
  rosterUpdate(Y)
  eq(#Y.ns.Trust.RosterList(), 2, "a member whose name turned secret stays in the roster")
  units = {}
  reset()
  X = NewClient("Xavier", "Stranger", { party = "e3" })
  Y = NewClient("Yolanda", "Unknown", { party = "e3" })
  T = NewClient("Tobias", "Target", { party = "e3" })
  units.party1 = { name = SECRET }
  rosterUpdate(Y)
  advance(700)
  Y.party = nil
  units = {}
  rosterUpdate(Y)
  ok(Y.db.encounters[X.key] ~= nil and Y.db.encounters[T.key] == nil and countKeys(Y.db.encounters) == 1, "a member who was never readable is not recorded")
end

---------------------------------------------------------------------------
-- Everyone circle: named public ratings, swapped on meeting
---------------------------------------------------------------------------
section("Everyone circle")
do
  reset()
  local X = NewClient("Xavier", "Stranger", { party = "p1" })
  local Y = NewClient("Yolanda", "Unknown", { party = "p1" })
  local T = NewClient("Tobias", "Target", { party = "p1" })
  for _, c in ipairs({ X, Y, T }) do c.db.settings.shareGroup = true end
  X.db.settings.shareEveryone = true
  as(X, X.ns.Rate, "Far Away", 1)
  as(X, X.ns.Rate, "Other Place", -2, "secret note")
  as(X, X.ns.Rate, Y.key, -1, "about Yolanda")
  as(X, X.ns.Rate, T.key, -1)
  as(X, X.ns.SetNote, "Only Noted", "a note without a rating")
  as(Y, Y.ns.Rate, "Some Body", 2)
  flush()
  rosterUpdate(X, Y, T)
  flush()
  ok(next(Y.db.public) == nil, "nothing public is kept while my Everyone is off")
  ok(next(X.db.public) == nil, "and nothing is offered by someone whose Everyone is off")
  ok(Y.ns.session.group[T.key] and Y.ns.session.group[T.key][X.key], "the group circle works regardless")

  -- both opted in: the swap
  advance(200)
  network.log = {}
  as(Y, Y.ns.Sync.SetCircle, "everyone", true)
  flush()
  rosterUpdate(X)
  flush()
  local e = Y.db.public["Far Away"] and Y.db.public["Far Away"][X.key]
  ok(e and e.r == 1 and e.via == nil, "after both opt in, Y holds X's public rating under X's name, first-hand")
  e = Y.db.public["Other Place"] and Y.db.public["Other Place"][X.key]
  ok(e and e.r == -2 and e.n == nil, "public ratings carry no note")
  ok(Y.db.public[T.key] and Y.db.public[T.key][X.key], "ratings of group members are public too")
  ok(Y.db.public[Y.key] == nil, "X's rating of Y is not sent to Y")
  ok(Y.db.public["Only Noted"] == nil, "a note without a rating is not public")
  ok(X.db.public["Some Body"] and X.db.public["Some Body"][Y.key] and X.db.public["Some Body"][Y.key].r == 2, "the swap goes both ways")
  ok(next(T.db.public) == nil, "a member with Everyone off keeps nothing public")
  ok(rating(Y, "Far Away", X.key) == nil, "public ratings never enter the friends store")
  local noteLeak, aboutRecipient = false, false
  eachLogged(function(msg, tbl)
    if tbl.m == "O" then
      local recipient = findClient(msg.target)
      for _, entry in ipairs(tbl.e) do
        if entry.n ~= nil then noteLeak = true end
        if recipient and entry.g == recipient.key then aboutRecipient = true end
      end
    end
  end)
  ok(not noteLeak and not aboutRecipient, "no note and nothing about the recipient in any swap message")
  local rep = as(Y, Y.ns.ReputationFor, "Far Away")
  ok(rep.circles.everyone and rep.circles.everyone.counts[1] == 1 and rep.circles.everyone.entries[1].author == X.key, "Everyone row names the rater")
  rep = as(Y, Y.ns.ReputationFor, T.key)
  ok(rep.circles.group and rep.circles.everyone == nil, "a rater in my group is shown under Group, not twice")

  -- a stranger cannot place an entry under another name
  local t = serverTime
  inject(Y, X, { m = "O", e = { { g = "Victim Person", a = "Honest Author", r = -2, t = t, p = 1 } }, k = X.key })
  ok(Y.db.public["Victim Person"] == nil, "a stranger's entry carrying an author is dropped")
  inject(Y, X, { m = "O", e = { { g = "Victim Person", r = -2, t = t, p = 1 } }, k = "Honest Author" })
  ok(Y.db.public["Victim Person"]["Honest Author"] == nil and Y.db.public["Victim Person"][X.key] ~= nil, "a claimed name is ignored: the entry is stored under the sender")

  -- live changes carry the public flag
  advance(10)
  as(X, X.ns.Rate, T.key, 2)
  flush()
  eq(Y.db.public[T.key][X.key].r, 2, "a changed rating updates the public entry")
  as(X, X.ns.Rate, T.key, 0)
  flush()
  ok(Y.db.public[T.key] == nil, "a cleared rating deletes the public entry")

  -- a friend passes on what they heard first-hand
  local W = NewClient("Wanda", "Friendly", {})
  W.db.settings.shareEveryone = true
  W.db.friends["Yolanda Unknown"] = true
  Y.db.friends["Wanda Friendly"] = true
  as(W, W.ns.Rate, "Friendly Face", 1, "a friend's note")
  as(W, function() W.ns.Public.Merge(W.db, "Heard By Wanda", "Wandas Stranger", { r = -1, t = serverTime }) end)
  as(W, function() W.ns.Public.Merge(W.db, Y.key, "Wandas Stranger", { r = -2, t = serverTime }) end)
  advance(200)
  network.log = {}
  as(W, W.ns.Comms.SyncNow, true)
  flush()
  e = W.db.public["Far Away"] and W.db.public["Far Away"][X.key]
  ok(e and e.r == 1, "a friend relays a public rating they heard first-hand")
  eq(e and e.via, Y.key, "and it is stored as heard via that friend")
  e = Y.db.public["Heard By Wanda"] and Y.db.public["Heard By Wanda"]["Wandas Stranger"]
  ok(e and e.via == W.key, "the relay works in both directions on the first exchange")
  ok(Y.db.public[Y.key] == nil, "a friend does not relay what strangers said about me")
  eq(#W.ns.Public.FirstHandSince(W.db, 0), 2, "relayed entries are not first-hand: they are not relayed again")
  ok(rating(Y, "Friendly Face", W.key) and rating(Y, "Friendly Face", W.key).n == "a friend's note", "the friend's own ratings sync as before, with notes")
  rep = as(W, W.ns.ReputationFor, "Far Away")
  eq(rep.circles.everyone.entries[1].via, Y.key, "reputation shows the relaying friend")
  -- a friend with Everyone off is sent no public ratings
  local V = NewClient("Victor", "Quiet", {})
  V.db.friends["Yolanda Unknown"] = true
  Y.db.friends["Victor Quiet"] = true
  advance(200)
  network.log = {}
  as(V, V.ns.Comms.SyncNow, true)
  flush()
  local relayed = false
  eachLogged(function(msg, tbl) if tbl.m == "O" and msg.target == "Victor Quiet" then relayed = true end end)
  ok(not relayed and next(V.db.public) == nil, "a friend with Everyone off is sent no public ratings")

  -- ignore: drop and hide
  local dispatch = Y.ns.Commands.dispatch
  as(Y, function() Y.ns.session.group["Tobias Target"] = { [X.key] = { r = -1, t = serverTime } } end)
  as(Y, dispatch, "ignore xavier stranger")
  ok(Y.db.ignored[X.key] == true, "/wf ignore stores the rater")
  local byX = 0
  for _, authors in pairs(Y.db.public) do if authors[X.key] then byX = byX + 1 end end
  eq(byX, 0, "ignoring deletes that rater's public entries")
  ok(Y.ns.session.group["Tobias Target"] == nil, "and what they said in this group")
  ok(Y.db.public["Heard By Wanda"] ~= nil, "other raters are untouched")
  inject(Y, X, { m = "O", e = { { g = "After Ignore", r = -2, t = serverTime, p = 1 } }, k = X.key })
  ok(Y.db.public["After Ignore"] == nil, "an ignored rater's opinions are dropped on receipt")
  as(Y, dispatch, "ignored")
  ok(LAST_PRINT:find("Ignored raters (1): Xavier Stranger", 1, true), "/wf ignored lists them")
  as(Y, dispatch, "unignore Xavier")
  ok(next(Y.db.ignored) == nil, "/wf unignore by first name")
  as(Y, dispatch, "unignore Xavier")
  ok(LAST_PRINT:find("was not ignored"), "unignoring twice explains")
  as(Y, dispatch, "ignore Yolanda Unknown")
  ok(LAST_PRINT:find("cannot ignore yourself") and next(Y.db.ignored) == nil, "cannot ignore yourself")
  inject(Y, X, { m = "O", e = { { g = "After Ignore", r = -2, t = serverTime, p = 1 } }, k = X.key })
  ok(Y.db.public["After Ignore"] and Y.db.public["After Ignore"][X.key], "after unignoring they are heard again")

  -- distrustFrowned: a rater I gave a frown is hidden outside friends
  as(Y, Y.ns.Rate, X.key, -1)
  flush()
  rep = as(Y, Y.ns.ReputationFor, "After Ignore")
  ok(rep.circles.everyone ~= nil, "without distrustFrowned a frowned-at rater still counts")
  Y.db.settings.distrustFrowned = true
  rep = as(Y, Y.ns.ReputationFor, "After Ignore")
  ok(rep.empty, "with distrustFrowned their ratings are hidden")
  Y.db.settings.distrustFrowned = false

  -- unticking Everyone drops public data and keeps everything else
  as(Y, dispatch, "everyone off")
  ok(next(Y.db.public) == nil, "turning Everyone off drops the public ratings")
  ok(Y.db.settings.shareEveryone == false, "the setting is stored")
  ok(rating(Y, "Friendly Face", W.key) ~= nil and rating(Y, "Some Body", Y.key) ~= nil, "friends' ratings and my own are kept")
  inject(Y, X, { m = "O", e = { { g = "While Off", r = 1, t = serverTime, p = 1 } }, k = X.key })
  ok(Y.db.public["While Off"] == nil, "and nothing public is kept from then on")
  as(Y, dispatch, "everyone")
  ok(LAST_PRINT:find("Everyone is off", 1, true), "/wf everyone reports the state")
  as(Y, dispatch, "everyone on")
  ok(Y.db.settings.shareEveryone == true, "/wf everyone on")
  as(Y, dispatch, "group off")
  ok(Y.db.settings.shareGroup == false and next(Y.ns.session.group) == nil, "/wf group off forgets what the group said")
  as(Y, dispatch, "guild on")
  ok(Y.db.settings.shareGuild == true, "/wf guild on")
  as(Y, dispatch, "friends off")
  ok(Y.db.settings.shareFriends == false, "/wf friends off")
  eq(as(Y, Y.ns.Trust.Classify, { via = "ADDON", senderKey = "Wanda Friendly", distribution = "WHISPER" }), nil, "with Friends off a trusted character is not listened to")
  eq(as(Y, Y.ns.Trust.Classify, { via = "BN", sender = 5 }), nil, "nor a Battle.net friend")
  as(Y, dispatch, "friends on")
  eq(as(Y, Y.ns.Trust.Classify, { via = "ADDON", senderKey = "Wanda Friendly", distribution = "WHISPER" }), "friend", "Friends on again")
  as(Y, dispatch, "everyone maybe")
  ok(LAST_PRINT:find("Usage: /wf everyone on|off", 1, true), "bad argument prints usage")

  -- /wf status: one line per circle
  PRINTS = {}
  as(Y, dispatch, "status")
  ok(printed("You: ") and printed("Friends ON: ") and printed("Guild ON: ") and printed("Group off: ") and printed("Everyone ON: 0 ratings"), "/wf status has a line per circle with on / off and a count")

  -- public data is bounded at login
  flush()
  reset()
  local stale = { version = 2, ratings = {}, friends = {}, peers = {}, settings = {},
    public = { ["Old Target"] = { ["Old Rater"] = { r = 1, t = 1000, rt = serverTime - 200 * 86400 } },
               ["New Target"] = { ["New Rater"] = { r = 1, t = 1000, rt = serverTime - 86400 } } } }
  local Z = NewClient("Zara", "Returning", { db = stale })
  ok(Z.db.public["Old Target"] == nil and Z.db.public["New Target"] ~= nil, "public ratings not heard for 180 days are dropped at login")
end

---------------------------------------------------------------------------
-- Presentation: tooltip rows, /wf who, menu
---------------------------------------------------------------------------
section("Presentation")
do
  reset()
  local A = NewClient("Jaina", "Proudmoore", {})
  local menuHook
  Menu = { ModifyMenu = function(_, fn) menuHook = fn end }
  as(A, function()
    for _, file in ipairs({ "Tooltip", "Menu" }) do
      assert(loadfile("WowFriendly/" .. file .. ".lua"))("WowFriendly", A.ns)
    end
  end)
  Menu = nil
  local S, F = A.ns.SMILE_ICON, A.ns.FROWN_ICON
  local shift = false
  IsShiftKeyDown = function() return shift end
  local function tooltipLines(key)
    local lines = {}
    local tip = { AddLine = function(_, text) lines[#lines + 1] = text end }
    as(A, A.ns.Tooltip.AddLines, tip, key)
    return lines
  end
  local function find(lines, text)
    for i, line in ipairs(lines) do if line:find(text, 1, true) then return i, line end end
    return nil
  end
  local function merge(target, author, r, t, n, src)
    A.ns.Ratings.Merge(A.db, target, author, { r = r, t = t, n = n }, src)
  end
  local key = "Arthas Menethil"
  local base = serverTime - 1000

  -- seven friend ratings; the single frown is the oldest
  merge(key, "Old Grudge", -1, base, "ninja looted the sword", "friend")
  for i = 1, 6 do merge(key, "Happy Friend" .. string.char(64 + i), 1, base + i * 10, nil, "friend") end
  local lines = tooltipLines(key)
  eq(lines[1], "WowFriendly", "header")
  eq(lines[2], "Friends  " .. S .. " 6   " .. F .. " 1", "Friends row counts per level")
  eq(lines[3], "   " .. F .. ' Old Grudge: "ninja looted the sword"', "the oldest entry is listed first because it is the frown, with name and note")
  eq(lines[4], "   " .. S .. " Happy FriendF", "then the smiles, newest first")
  eq(#lines, 8, "header, row, one frown, four smiles, overflow")
  eq(lines[8], "   ... and 2 more smiles", "only smiles are cut by the line limit")

  -- two frowns sort above one frown, and frowns are never cut
  merge(key, "Worst One", -2, base + 1, "wiped us on purpose", "friend")
  for i = 1, 5 do merge(key, "Mild Critic" .. string.char(64 + i), -1, base + 100 + i, nil, "friend") end
  lines = tooltipLines(key)
  eq(lines[3], "   " .. F .. F .. ' Worst One: "wiped us on purpose"', "two frowns sort above one frown")
  eq(lines[4], "   " .. F .. " Mild CriticE", "one-frown entries follow, newest first")
  ok(find(lines, "Old Grudge") == 9, "all seven frowns are listed, the oldest last")
  eq(lines[10], "   ... and 6 more smiles", "with that many frowns no smile is listed, and the overflow says so")
  eq(#lines, 10, "nothing else")

  -- the frown author is named with showAuthors off
  A.db.settings.showAuthors = false
  lines = tooltipLines(key)
  ok(find(lines, F .. F .. ' Worst One: "wiped us on purpose"'), "with authors hidden the frown author is still named")
  ok(not find(lines, "Happy Friend"), "and the smiles are not")
  A.db.settings.showNotes = false
  lines = tooltipLines(key)
  ok(find(lines, F .. F .. " Worst One") and not find(lines, "wiped us"), "notes can be hidden, the name stays")
  A.db.settings.showAuthors, A.db.settings.showNotes = true, true

  -- a single voice sits on the row; note-only entries; "more" when notes are among the hidden
  local one = "Single Voice"
  merge(one, "Only Friend", -1, base, "rude", "friend")
  lines = tooltipLines(one)
  eq(lines[2], "Friends  " .. F .. ' 1   Only Friend: "rude"', "a circle with one entry names it on the row")
  eq(#lines, 2, "and needs no second line")
  local many = "Many Notes"
  for i = 1, 5 do merge(many, "Smiling Friend" .. string.char(64 + i), 1, base + 100 + i, nil, "friend") end
  merge(many, "Noting Friend", 0, base, "just an observation", "friend")
  lines = tooltipLines(many)
  eq(lines[#lines], "   ... and 1 more", "the overflow line says 'more' when a note is among the hidden entries")

  -- all five circles and the encounter line
  local full = "Full House"
  as(A, A.ns.Rate, full, 1, "great tank, patient")
  merge(full, "Friend One", 2, base, nil, "friend")
  merge(full, "Guild One", -1, base, "guild note", "guild")
  merge(full, "Guild Two", -1, base + 1, nil, "guild")
  A.ns.session.group[full] = { ["Group Mate"] = { r = -2, t = base } }
  A.ns.Public.Merge(A.db, full, "Stranger One", { r = -2, t = base })
  A.ns.Public.Merge(A.db, full, "Stranger Two", { r = 1, t = base + 5 }, "Friend One")
  A.db.encounters[full] = { n = 3, last = serverTime, where = "The Nexus" }
  lines = tooltipLines(full)
  eq(lines[2], "You  " .. S .. '  "great tank, patient"', "You row: my rating and note")
  eq(lines[3], "Friends  " .. S .. S .. " 1   Friend One", "Friends row")
  eq(lines[4], "Guild  " .. F .. " 2", "Guild row")
  eq(lines[5], "   " .. F .. " Guild Two", "guild frowns are named, newest first")
  eq(lines[6], "   " .. F .. ' Guild One: "guild note"', "with their notes")
  ok(lines[7]:find("Group  " .. F .. F .. " 1", 1, true) and lines[7]:find("hold Shift for names", 1, true), "Group row: count and the Shift hint")
  ok(lines[8]:find("Everyone  " .. S .. " 1   " .. F .. F .. " 1", 1, true) and lines[8]:find("hold Shift for names", 1, true), "Everyone row: counts and the Shift hint")
  ok(lines[9]:find("^Grouped with you 3 times, last %d+ %a+ %(The Nexus%)$"), "last line: how often we grouped")
  eq(#lines, 9, "five circles and the encounter line")
  ok(not find(lines, "Stranger One") and not find(lines, "Group Mate"), "Group and Everyone names are hidden without Shift")
  shift = true
  lines = tooltipLines(full)
  local iGroup = find(lines, "Group Mate")
  ok(iGroup and lines[iGroup] == "   " .. F .. F .. " Group Mate", "Shift names the group rater")
  local iFrown, iSmile = find(lines, "Stranger One"), find(lines, "Stranger Two")
  ok(iFrown and iSmile and iFrown < iSmile, "Shift names public raters, frowns first")
  eq(lines[iSmile], "   " .. S .. " Stranger Two (via Friend One)", "a relayed public rating names the friend it came through")
  ok(not find(lines, "hold Shift"), "no hint while Shift is held")
  shift = false

  -- only an encounter
  A.db.encounters["Just Met"] = { n = 1, last = serverTime }
  lines = tooltipLines("Just Met")
  ok(#lines == 2 and lines[1] == "WowFriendly" and lines[2]:find("^Grouped with you once"), "a player known only from a group shows the encounter line")
  eq(#tooltipLines("Total Stranger"), 0, "nothing known, nothing shown")

  -- /wf who: the same circles, every author named, frowns first
  PRINTS = {}
  as(A, A.ns.Commands.dispatch, "who Full House")
  ok(PRINTS[1]:find("Full House: " .. S .. S .. " 1  " .. S .. " 2  " .. F .. " 2  " .. F .. F .. " 2", 1, true), "/wf who first line totals every circle")
  local function at(text)
    for i, line in ipairs(PRINTS) do if line:find(text, 1, true) then return i end end
    return nil
  end
  local iYou, iFriends, iGuild, iGrp, iAll = at("|r You  "), at("|r Friends  "), at("|r Guild  "), at("|r Group  "), at("|r Everyone  ")
  ok(iYou and iFriends and iGuild and iGrp and iAll and iYou < iFriends and iFriends < iGuild and iGuild < iGrp and iGrp < iAll, "/wf who lists the circles in order")
  ok(at("Group Mate") and at("Stranger One") and at("Stranger Two (via Friend One)") and at('Guild One: "guild note"'), "/wf who names every author in every circle")
  ok(at("Stranger One") < at("Stranger Two"), "/wf who lists frowns first within a circle")
  ok(PRINTS[#PRINTS]:find("Grouped with you 3 times", 1, true), "/wf who ends with the encounter line")
  PRINTS = {}
  as(A, A.ns.Commands.dispatch, "who Just Met")
  ok(printed("No ratings for Just Met") and printed("Grouped with you once"), "/wf who for a player only met")

  -- menu: ignore / stop ignoring
  local function menuLabels(k)
    local labels, actions = {}, {}
    local sub = { CreateButton = function(_, label, fn) labels[#labels + 1] = label; actions[label] = fn end }
    local root = { CreateDivider = function() end, CreateButton = function() return sub end }
    as(A, menuHook, nil, root, { name = k:match("^(%S+)"), server = k:match("^%S+ (.+)$") })
    return labels, actions
  end
  local function has(list, text)
    for _, v in ipairs(list) do if v == text then return true end end
    return false
  end
  local labels, actions = menuLabels("Stranger One")
  ok(has(labels, "Ignore this player's ratings") and not has(labels, "Stop ignoring this player's ratings"), "menu offers to ignore a rater")
  as(A, actions["Ignore this player's ratings"])
  ok(A.db.ignored["Stranger One"] and A.db.public[full]["Stranger One"] == nil, "the menu entry ignores the rater and drops their ratings")
  labels, actions = menuLabels("Stranger One")
  ok(has(labels, "Stop ignoring this player's ratings"), "menu offers to stop ignoring")
  as(A, actions["Stop ignoring this player's ratings"])
  ok(next(A.db.ignored) == nil, "the menu entry stops ignoring")
  labels = menuLabels("Just Met")
  ok(has(labels, "Show ratings in chat"), "menu offers the chat summary for a player only met")

  -- /wf group without the window: a chat list
  PRINTS = {}
  as(A, A.ns.Commands.dispatch, "group")
  ok(printed("not in a group"), "/wf group outside a group explains")
  A.ns.lastGroup = { full }
  as(A, A.ns.Commands.dispatch, "group")
  ok(printed("  Full House  "), "/wf group lists the last group's members with their summary")
  IsShiftKeyDown = nil
end

---------------------------------------------------------------------------
-- Windows: built against a permissive frame mock, to catch errors in code paths the
-- game would otherwise be the first to run
---------------------------------------------------------------------------
section("Windows")
do
  reset()
  local A = NewClient("Jaina", "Proudmoore", { party = "w1" })
  local B = NewClient("Thrall", "Doomhammer", { party = "w1" })
  local realCreateFrame = CreateFrame
  local named = {}
  local function mock(name)
    local f = { scripts = {}, shown = true, text = "", name = name, children = {} }
    local methods = {
      SetScript = function(self, k, fn) self.scripts[k] = fn end,
      GetScript = function(self, k) return self.scripts[k] end,
      Show = function(self) self.shown = true end,
      Hide = function(self) self.shown = false end,
      IsShown = function(self) return self.shown end,
      SetText = function(self, t) self.text = t end,
      GetText = function(self) return self.text end,
      SetChecked = function(self, v) self.checked = v end,
      GetChecked = function(self) return self.checked end,
      GetName = function(self) return self.name end,
      GetWidth = function() return 600 end,
      SetHeight = function(self, h) self.height = h end,
      CreateFontString = function(self) local c = mock(); self.children[#self.children + 1] = c; return c end,
      CreateTexture = function() return mock() end,
    }
    -- Any other method is a no-op; fields a template may or may not provide are absent.
    local absent = { TitleText = true, title = true, editBox = true, EditBox = true, checks = true, data = true }
    return setmetatable(f, { __index = function(_, k)
      if absent[k] then return nil end
      return methods[k] or function() end
    end })
  end
  CreateFrame = function(_, name)
    local f = mock(name)
    if name then named[name] = f end
    return f
  end
  UIParent = mock("UIParent")
  local settingCallbacks, checkboxes = {}, 0
  Settings = {
    VarType = { Boolean = "boolean" },
    RegisterVerticalLayoutCategory = function() return { GetID = function() return 1 end } end,
    RegisterAddOnSetting = function(_, variable, key, tbl, _, name, default)
      ok(tbl == A.db.settings and type(name) == "string" and default ~= nil, "setting " .. key .. " has a name and a default")
      return { SetValueChangedCallback = function(_, fn) settingCallbacks[key] = fn end }
    end,
    CreateCheckbox = function(_, _, tooltip)
      ok(type(tooltip) == "string" and #tooltip > 20, "every setting explains itself")
      checkboxes = checkboxes + 1
    end,
    RegisterAddOnCategory = function() end,
  }
  local popup
  StaticPopup_Show = function(which, _, _, data) popup = { which = which, data = data } end

  A.db.settings.firstRunShown = false
  as(A, function()
    for _, file in ipairs({ "Tooltip", "Menu", "UI/Options", "UI/Export", "UI/List", "UI/Group", "UI/Welcome" }) do
      assert(loadfile("WowFriendly/" .. file .. ".lua"))("WowFriendly", A.ns)
    end
  end)
  eq(checkboxes, 13, "the settings panel has every option")
  ok(settingCallbacks.shareFriends and settingCallbacks.shareGuild and settingCallbacks.shareGroup and settingCallbacks.shareEveryone, "the four sharing rows react to changes")

  -- first-run panel: shown once, its boxes switch circles
  local welcome = named.WowFriendlyWelcomeFrame
  ok(welcome and welcome.shown and A.db.settings.firstRunShown == true, "the first-run panel is shown once at login")
  eq(#A.ns.UI.Welcome.ROWS, 4, "it has the four sharing rows")
  ok(welcome.checks.shareFriends.checked == true and welcome.checks.shareEveryone.checked == false, "boxes start from the current settings")
  local box = welcome.checks.shareEveryone
  box.checked = true
  as(A, box.scripts.OnClick, box)
  eq(A.db.settings.shareEveryone, true, "ticking Everyone on the panel turns the circle on")
  as(A, function() A.ns.Public.Merge(A.db, "Public Target", "Some Stranger", { r = -1, t = serverTime }) end)
  A.db.settings.shareEveryone = false
  as(A, settingCallbacks.shareEveryone, nil, false)
  ok(next(A.db.public) == nil, "unticking Everyone in the settings panel drops the public ratings")
  A.db.settings.shareEveryone = true

  -- the list window and its circle filter
  as(A, A.ns.Rate, "Mine Only", 1, "my note")
  as(A, function()
    A.ns.Ratings.Merge(A.db, "Friend Rated", "Uther Lightbringer", { r = -2, t = serverTime, n = "ninja" }, "friend")
    A.ns.Ratings.Merge(A.db, "Friend Rated", "Varian Wrynn", { r = 1, t = serverTime }, "friend")
    A.ns.Ratings.Merge(A.db, "Guild Rated", "Guild Mate", { r = -1, t = serverTime }, "guild")
    A.ns.Public.Merge(A.db, "Public Rated", "Some Stranger", { r = -1, t = serverTime })
    A.db.encounters["Only Met"] = { n = 2, last = serverTime, where = "The Nexus" }
  end)
  as(A, A.ns.UI.List.Show)
  local list = named.WowFriendlyListFrame
  ok(list and list.shown, "the list window opens")
  local function listRows()
    local out = {}
    for _, f in ipairs(A.ns.UI.List._rows()) do
      if f.shown then out[#out + 1] = f end
    end
    return out
  end
  local function rowFor(key)
    for _, row in ipairs(listRows()) do if row.key == key then return row end end
    return nil
  end
  eq(#listRows(), 4, "All lists every player with a rating in any circle")
  local row = rowFor("Friend Rated")
  ok(row and row.info.text:find("Uther Lightbringer |cff888888(friend)|r", 1, true), "author chips carry a circle label")
  ok(row.info.text:find("Uther") < row.info.text:find("Varian"), "frown authors come first on a row")
  ok(rowFor("Guild Rated").info.text:find("(guild)", 1, true) and rowFor("Public Rated").info.text:find("(all)", 1, true), "guild and public chips are labelled")
  local modeButton = A.ns.UI.List._modeButton()
  local seen = {}
  for _ = 1, 6 do
    seen[#seen + 1] = modeButton.text .. "=" .. #listRows()
    as(A, modeButton.scripts.OnClick, modeButton)
  end
  eq(table.concat(seen, "; "),
    "Circle: All=4; Circle: Mine=1; Circle: Friends=1; Circle: Guild=1; Circle: Everyone=1; Circle: Grouped with=1",
    "the circle filter cycles All, Mine, Friends, Guild, Everyone, Grouped with")
  eq(modeButton.text, "Circle: All", "and wraps around")

  -- the group panel
  rosterUpdate(A, B)
  flush()
  ok(as(A, A.ns.UI.Group.Show), "/wf group opens the panel for the current group")
  local panel = named.WowFriendlyGroupFrame
  local grow = A.ns.UI.Group._rows()[1]
  ok(panel.shown and grow.key == B.key, "one row per group member")
  as(A, grow.levels[-1].scripts.OnClick)
  eq(rating(A, B.key, A.key).r, -1, "a face button rates the member")
  as(A, grow.levels[-1].scripts.OnClick)
  eq(rating(A, B.key, A.key).r, 0, "clicking the same face again takes it back")
  as(A, grow.note.scripts.OnClick)
  ok(popup and popup.which == "WOWFRIENDLY_NOTE" and popup.data.key == B.key, "the note button opens the note popup")
  as(A, function() A.ns.Ratings.Merge(A.db, B.key, "Uther Lightbringer", { r = -2, t = serverTime, n = "ninja" }, "friend") end)
  as(A, A.ns.UI.Group.Refresh)
  ok(grow.summary.text:find("Uther Lightbringer", 1, true), "the row names who frowned next to the counts")
  as(A, A.ns.UI.Group.Hide)

  -- after a group that counted: the panel offers the members not yet rated
  advance(700)
  A.party = nil
  rosterUpdate(A)
  ok(panel.shown and A.ns.UI.Group._rows()[1].key == B.key, "the panel opens by itself after the group ends")
  as(A, A.ns.UI.Group.Hide)
  as(A, A.ns.Rate, B.key, 1)
  A.party = "w1"
  rosterUpdate(A)
  advance(700)
  A.party = nil
  rosterUpdate(A)
  ok(not panel.shown, "not when everyone is already rated")
  as(A, A.ns.Rate, B.key, 0)
  A.db.settings.promptAfterGroup = false
  A.party = "w1"
  rosterUpdate(A)
  advance(700)
  A.party = nil
  rosterUpdate(A)
  ok(not panel.shown, "and not with promptAfterGroup off")
  A.db.settings.promptAfterGroup = true
  A.party = "w1"
  rosterUpdate(A)
  advance(700)
  lockdown = true
  A.party = nil
  rosterUpdate(A)
  ok(not panel.shown, "it waits while messaging is locked down")
  lockdown = false
  as(A, function() A.ns.frame:Fire("ADDON_RESTRICTION_STATE_CHANGED", 1, 0) end)
  ok(panel.shown, "and opens once the lockdown is over")
  ok(as(A, A.ns.UI.Group.Show), "/wf group after the group shows the last group")

  as(A, A.ns.UI.Export.Show, "export")
  ok(named.WowFriendlyExportFrame and named.WowFriendlyExportFrame.shown, "the export window still opens")

  CreateFrame = realCreateFrame
  UIParent, Settings, StaticPopup_Show = nil, nil, nil
  flush()
end

---------------------------------------------------------------------------
-- Optional public channel, and the /wf spike self-test
---------------------------------------------------------------------------
section("Public channel")
do
  reset()
  network.channelCarriesAddon = true
  JoinTemporaryChannel = function() network.current.channel = true end
  LeaveChannelByName = function() network.current.channel = nil end
  GetChannelName = function() return network.current.channel and 5 or 0 end
  local function onChannel(to, from, tbl) inject(to, from, tbl, "CHANNEL") end
  local function sentBy(client, m)
    local n = 0
    eachLogged(function(msg, tbl) if msg.from == client and msg.dist == "CHANNEL" and tbl.m == m then n = n + 1 end end)
    return n
  end

  local A = NewClient("Xavier", "Stranger", {})
  local B = NewClient("Yolanda", "Unknown", {})
  local C = NewClient("Tobias", "Target", {})
  eq(as(A, A.ns.Channel.State), "not joined", "the channel is not joined while Everyone is off")
  as(A, A.ns.Rate, "Before Joining", 1)
  flush()
  eq(#network.log, 0, "and nothing is broadcast")
  for _, c in ipairs({ A, B, C }) do as(c, c.ns.Sync.SetCircle, "everyone", true) end
  eq(as(A, A.ns.Channel.State), "joined", "turning Everyone on joins the channel")
  flush()
  eq(as(A, A.ns.Channel.State), "working", "its own echo marks the channel as working")
  eq(sentBy(A, "Q"), 1, "one empty query is the probe")

  -- a rating level change is broadcast once, level only
  network.log = {}
  as(A, A.ns.Rate, "Far Away", -2, "a private note")
  flush()
  local e = B.db.public["Far Away"] and B.db.public["Far Away"][A.key]
  ok(e and e.r == -2 and e.n == nil and e.via == nil, "a listener stores the rating under the sender's full name, first-hand, without the note")
  ok(C.db.public["Far Away"] and A.db.public["Far Away"] == nil, "everyone on the channel hears it; the sender does not store its own echo")
  local clean = true
  eachLogged(function(msg, tbl)
    if msg.dist == "CHANNEL" and tbl.m == "O" then
      for _, entry in ipairs(tbl.e) do if entry.n ~= nil or entry.a ~= nil then clean = false end end
    end
  end)
  ok(clean, "channel opinions carry neither note nor author")
  eq(#network.pending, 0, "listening sends nothing")
  as(A, A.ns.SetNote, "Far Away", "reworded note")
  flush()
  eq(sentBy(A, "O"), 1, "changing only the note is not broadcast again")
  as(A, A.ns.SetNote, "Only Noted", "no rating here")
  flush()
  eq(sentBy(A, "O"), 1, "a note without a rating is not broadcast")
  as(A, A.ns.Rate, "Far Away", 0)
  flush()
  ok(B.db.public["Far Away"] == nil, "a clear is broadcast and deletes the public entry")
  as(A, A.ns.Rate, "Far Away", -1)
  flush()

  -- a query is answered only by those who have a rating, and only once in a while
  network.log = {}
  as(B, function() B.ns.Public.Drop(B.db) end)
  as(B, B.ns.Commands.dispatch, "who Far Away")
  eq(sentBy(B, "Q"), 0, "(queued)")
  flush()
  eq(sentBy(B, "Q"), 1, "/wf who asks the channel")
  eq(sentBy(A, "O"), 1, "the one who rated answers")
  eq(sentBy(C, "O") + sentBy(C, "Q"), 0, "someone with no rating of their own stays silent, even though they heard one")
  ok(B.db.public["Far Away"] and B.db.public["Far Away"][A.key].r == -1, "the answer is stored")
  as(B, B.ns.Commands.dispatch, "who Far Away")
  flush()
  eq(sentBy(B, "Q"), 1, "the same player is asked about once per ten minutes")
  onChannel(A, C, { m = "Q", g = { "Far Away" }, k = C.key })
  eq(#network.pending, 0, "a second query right after is not answered again")
  advance(700)
  as(B, B.ns.Commands.dispatch, "who Far Away")
  flush()
  eq(sentBy(B, "Q"), 2, "later it may be asked again")

  -- what a query never gets
  as(A, A.ns.Rate, C.key, -2)
  flush()
  ok(C.db.public[C.key] == nil, "a broadcast about me is not stored")
  advance(700)
  onChannel(A, C, { m = "Q", g = { C.key, A.key }, k = C.key })
  eq(#network.pending, 0, "a query about the asker (or about me) is not answered")
  onChannel(A, C, { m = "Q", g = "junk", k = C.key })
  onChannel(A, C, { m = "Q", g = { 5, "x", "Nobody Rated" }, k = C.key })
  eq(#network.pending, 0, "malformed or unknown names are not answered")

  -- forged author impossible; nothing on the channel reaches the sync handlers
  local t = serverTime
  onChannel(B, A, { m = "O", e = { { g = "Victim Person", a = "Honest Author", r = -2, t = t, p = 1 } }, k = A.key })
  ok(B.db.public["Victim Person"] == nil, "a channel entry carrying an author is dropped")
  onChannel(B, A, { m = "O", e = { { g = "Victim Person", r = -2, t = t } }, k = "Honest Author" })
  ok(B.db.public["Victim Person"]["Honest Author"] == nil and B.db.public["Victim Person"][A.key] ~= nil, "a claimed name is ignored: stored under the name the server gave")
  onChannel(B, A, { m = "D", e = { { g = "Sync Victim", a = A.key, r = -1, t = t, n = "x" } }, k = A.key })
  onChannel(B, A, { m = "R", e = { g = "Sync Victim", a = A.key, r = -1, t = t, n = "x" }, k = A.key })
  onChannel(B, A, { m = "H", v = 1, c = 1, k = A.key, f = 3 })
  onChannel(B, A, { m = "S", t = 0, k = A.key })
  ok(rating(B, "Sync Victim", A.key) == nil and B.ns.Trust.Peers()[A.key] == nil and #network.pending == 0, "H, S, D and R on the channel are ignored and answered with nothing")
  B.db.friends["Xavier Stranger"] = true
  onChannel(B, A, { m = "R", e = { g = "Sync Victim", a = A.key, r = -1, t = t, n = "x" }, k = A.key })
  ok(rating(B, "Sync Victim", A.key) == nil, "even a friend's channel message gets public handling only")
  B.db.friends["Xavier Stranger"] = nil
  onChannel(B, A, { m = "O", e = { { g = B.key, r = -2, t = t }, { g = A.key, r = 2, t = t }, { g = "Bad Level", r = 7, t = t }, "junk" }, k = A.key })
  ok(B.db.public[B.key] == nil and B.db.public[A.key] == nil and B.db.public["Bad Level"] == nil, "entries about me, about the sender, or malformed are skipped")
  as(B, B.ns.SetIgnored, A.key, true)
  onChannel(B, A, { m = "O", e = { { g = "After Ignore", r = -2, t = t } }, k = A.key })
  ok(B.db.public["After Ignore"] == nil, "an ignored rater is not heard on the channel")
  as(B, B.ns.SetIgnored, A.key, false)

  -- new group members are asked about
  network.log = {}
  A.party, B.party = "c1", "c1"
  as(C, C.ns.Rate, B.key, 1)
  flush()
  network.log = {}
  rosterUpdate(A)
  flush()
  local asked = false
  eachLogged(function(msg, tbl)
    if msg.from == A and msg.dist == "CHANNEL" and tbl.m == "Q" and tbl.g[1] == B.key then asked = true end
  end)
  ok(asked, "a new group member is asked about on the channel")
  ok(A.db.public[B.key] and A.db.public[B.key][C.key], "and a stranger's answer about them arrives")
  A.party, B.party = nil, nil

  -- Everyone off: leave, stop listening
  as(B, B.ns.Sync.SetCircle, "everyone", false)
  eq(as(B, B.ns.Channel.State), "not joined", "turning Everyone off leaves the channel")
  B.channel = true -- even if the game still delivers
  onChannel(B, A, { m = "O", e = { { g = "While Off", r = 1, t = t } }, k = A.key })
  ok(next(B.db.public) == nil, "and nothing heard there is kept")
  B.channel = nil

  -- a client where addon messages do not travel on custom channels
  network.channelCarriesAddon = false
  local D = NewClient("Dana", "Deaf", {})
  as(D, D.ns.Sync.SetCircle, "everyone", true)
  flush()
  eq(as(D, D.ns.Channel.State), "joined", "joined, but no echo yet")
  advance(31)
  network.log = {}
  as(D, D.ns.Rate, "Far Away", 1)
  flush()
  eq(#network.log, 0, "without an echo within 30 seconds the channel is given up: nothing is sent")
  eq(as(D, D.ns.Channel.State), "no echo", "the state says why")
  ok(D.channel == nil, "and the channel is left")
  as(D, D.ns.Channel.Join)
  ok(D.channel == nil, "it is not joined again this session")
  PRINTS = {}
  as(D, D.ns.Commands.dispatch, "status")
  ok(printed("Everyone ON", "public channel: no echo"), "/wf status shows the channel state")
  network.channelCarriesAddon = true

  -- /wf spike: one character, talking to itself
  local S = D.ns.Spike
  eq(S.Shape("Jaina Proudmoore"), "first surname", "shape: both names, the Forever form")
  eq(S.Shape("Jaina"), "first", "shape: first name only")
  eq(S.Shape("Jaina-Realm"), "first-realm", "shape: first name plus realm")
  eq(S.Shape("Jaina Proudmoore-Realm"), "first surname-realm", "shape: both names plus realm")
  eq(S.Shape(nil), "other", "shape: unreadable")
  ok(D.db.spike == nil or D.db.spike.run == nil, "no spike run yet")
  local E = NewClient("Echo", "Tester", { party = "s1" })
  D.party = "s1"
  rosterUpdate(E)
  D.party = nil
  local whisperTargets = {}
  C_ChatInfo.SendAddonMessage = function(prefix, text, chatType, target)
    local cur = network.current
    if chatType == "WHISPER" then
      whisperTargets[#whisperTargets + 1] = target
      if target ~= cur.key then return 9 end -- only both names are delivered
    end
    cur.ns.frame:Fire("CHAT_MSG_ADDON", prefix, text, chatType, cur.key)
    return 0
  end
  PRINTS = {}
  ok(as(E, E.ns.Spike.Run), "the spike runs")
  local run = E.db.spike and E.db.spike.run
  ok(run and run.name == "Echo" and run.second == "Tester" and run.realm == "", "it records how the client names the player")
  eq(table.concat(whisperTargets, "|"), "Echo Tester|Dana Deaf", "it whispers itself and each group member, with both names and no realm")
  eq(run.partyWhispers, 1, "the group whispers are counted")
  ok(run.got["w:full"] and run.got["w:full"].shape == "first surname" and run.got["w:full"].sender == "Echo Tester", "whisper by both names: received, sender form recorded")
  ok(run.got["group"] and run.got["group"].channel == "PARTY", "own echo on the party channel recorded")
  ok(run.got["channel"] and run.got["channel"].channel == "CHANNEL", "own echo on the custom channel recorded")
  ok(E.channel == nil, "the channel joined only for the spike is left again")
  ok(printed("w:full: sent (0), received from \"Echo Tester\" [first surname]"), "results are printed")
  E.party = nil
  as(E, E.ns.Spike.Run)
  ok(E.db.spike.run.skipped["group"] ~= nil, "outside a group the party test is skipped and says so")
  C_ChatInfo.SendAddonMessage = nil
  -- passive notes
  as(E, function()
    E.commHandler("WOWFRIENDLY", "garbage", "PARTY", "Someone Else")
    E.ns.frame:Fire("SCENARIO_COMPLETED")
  end)
  ok(E.db.spike.senders.PARTY["first surname"] == 1, "sender shapes of real traffic are counted")
  ok(E.db.spike.traffic["in PARTY from others"] == 1, "messages from others are counted apart from own echoes")
  -- a spike message from another player is counted, never taken for our own echo
  as(E, function() E.ns.frame:Fire("CHAT_MSG_ADDON", "WFSPIKE", "w:party", "WHISPER", "Other Player") end)
  eq(E.db.spike.traffic["spike w:party on WHISPER from others"], 1, "a spike whisper from someone else is counted on the receiving side")
  ok(E.db.spike.run.account and E.db.spike.run.account.IsTrialAccount == "no such function", "account restriction flags are recorded")
  ok(E.db.spike.events.SCENARIO_COMPLETED == 1, "completion events that fire are counted")
  E.party = "s1"
  rosterUpdate(E)
  ok(E.db.spike.roster["world:readable"] ~= nil, "roster readability is noted")

  JoinTemporaryChannel, LeaveChannelByName, GetChannelName = nil, nil, nil
  network.channelCarriesAddon = nil
  flush()
end

print(string.format("\n%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
