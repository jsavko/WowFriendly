-- WowFriendly: who a sender is to us. Tracks the guild roster, the current group roster
-- and the peers seen this session, and sorts every sender into the closest circle.
--
-- Circles, closest first: "bnet" / "friend" (the Friends circle), "guild", "group".
-- A sender in none of them is not answered and nothing of theirs is kept.
--
-- This module owns the roster WoW events and republishes them on the internal bus:
--   ENTERING_WORLD(isLogin, isReload), GUILD_ROSTER(), GROUP_ROSTER() on every update,
--   GROUP_STARTED(), ROSTER_CHANGED(added, removed) with lists of keys,
--   GROUP_ENDED(members) with everyone who was in the roster when the group ended.
local _, ns = ...

local Trust = {}
ns.Trust = Trust

local PEER_TTL = 3600 -- seconds after which a silent peer is forgotten
Trust.PEER_TTL = PEER_TTL

local peers = {}       -- peerKey -> { key, route, trust, lastSeen (mono), flags }
local guildPeers = {}  -- senderKey -> true when they HELLO'd us on the guild channel this session
local guildRoster = {} -- key -> true, refreshed on GUILD_ROSTER_UPDATE
local roster = {}      -- key -> true: the other members of the group we are in
local inGroup = false
local lastLazyRefresh

local function now() return ns.Now() end
local function mono()
  if GetTime then return GetTime() end
  return now()
end
local function myKey() return ns.Identity.SelfKey() end
local function settings() return ns.db and ns.db.settings or ns.defaults end

---------------------------------------------------------------------------
-- Guild roster
---------------------------------------------------------------------------

function Trust.RefreshGuildRoster()
  guildRoster = {}
  if not (IsInGuild and GetNumGuildMembers and GetGuildRosterInfo) then return end
  if not ns.SafeCall("boolean", IsInGuild) then return end
  local total = ns.SafeCall("number", GetNumGuildMembers)
  if not total then return end
  for i = 1, total do
    local ok, name = pcall(GetGuildRosterInfo, i)
    if ok then
      local key = ns.Identity.KeyFromSender(ns.Readable(name, "string"))
      if key then guildRoster[key] = true end
    end
  end
end

local function IsGuildMember(senderKey)
  return ns.Identity.FindMatch(guildRoster, senderKey) ~= nil
end

function Trust.MarkGuildPeer(senderKey)
  if senderKey then guildPeers[senderKey] = true end
end

---------------------------------------------------------------------------
-- Group roster
---------------------------------------------------------------------------

-- Reads the other group members' names. Returns nil when not in a group, else the set
-- and whether every member could be read (names can be secret inside instances).
local function ReadRoster()
  if not IsInGroup or not ns.SafeCall("boolean", IsInGroup) then return nil end
  local inRaid = IsInRaid and ns.SafeCall("boolean", IsInRaid)
  local prefix, max = inRaid and "raid" or "party", inRaid and 40 or 4
  local me = myKey()
  local set, readable, unreadable = {}, 0, 0
  for i = 1, max do
    local unit = prefix .. i
    local key = ns.Identity.KeyForUnit(unit)
    if key then
      if not (me and ns.Identity.Matches(key, me)) then
        set[key] = true
        readable = readable + 1
      end
    elseif UnitExists then
      local ok, exists = pcall(UnitExists, unit)
      if ok and (ns.IsSecret(exists) or exists == true) then unreadable = unreadable + 1 end
    end
  end
  local complete = unreadable == 0
  if complete and GetNumGroupMembers then
    local total = ns.SafeCall("number", GetNumGroupMembers)
    if total and readable < total - 1 then complete = false end
  end
  return set, complete
end

local function keys(set)
  local list = {}
  for key in pairs(set) do list[#list + 1] = key end
  table.sort(list)
  return list
end

-- Re-reads the roster and announces what changed. While some names are unreadable the
-- members already known are kept, so a boss fight does not look like everyone leaving.
function Trust.RefreshRoster()
  local set, complete = ReadRoster()
  if set and ns.Spike then ns.Spike.SawRoster(complete) end
  if not set then
    if inGroup then
      local previous = keys(roster)
      roster = {}
      inGroup = false
      ns.Fire("GROUP_ENDED", previous)
    end
    return
  end
  local added, removed = {}, {}
  for key in pairs(set) do
    if not roster[key] then added[#added + 1] = key end
  end
  if complete then
    for key in pairs(roster) do
      if not set[key] then removed[#removed + 1] = key end
    end
  else
    for key in pairs(roster) do set[key] = true end
  end
  roster = set
  if not inGroup then
    inGroup = true
    ns.Fire("GROUP_STARTED")
  end
  if #added > 0 or #removed > 0 then
    table.sort(added)
    table.sort(removed)
    ns.Fire("ROSTER_CHANGED", added, removed)
  end
end

function Trust.InGroup() return inGroup end

-- Sorted list of the other group members.
function Trust.RosterList() return keys(roster) end

-- The roster name a key refers to (exact, or by first name when a typed key has no surname), or nil.
function Trust.InRoster(key)
  return ns.Identity.FindMatch(roster, key)
end

-- The roster member a group sender is: the name they claim when it is in the roster and
-- agrees with the sender string, else the only roster member the sender string fits.
function Trust.RosterKeyFor(senderKey, claimed)
  if claimed and roster[claimed] and ns.Identity.Matches(claimed, senderKey) then return claimed end
  if roster[senderKey] then return senderKey end
  local found, count = nil, 0
  for key in pairs(roster) do
    if ns.Identity.Matches(key, senderKey) then
      found = key
      count = count + 1
    end
  end
  if count == 1 then return found end
  return senderKey
end

---------------------------------------------------------------------------
-- Classification
---------------------------------------------------------------------------

-- Returns "bnet", "friend", "guild" or "group": the closest circle the sender is in and
-- that we turned on. Nil when there is none.
function Trust.Classify(ctx)
  local s = settings()
  if ctx.via == "BN" then
    -- Battle.net game data can only arrive from one of our Battle.net friends' game accounts.
    if s.shareFriends and s.syncBattleNet then return "bnet" end
    return nil
  end
  if not ctx.senderKey then return nil end
  -- Exact name only: a trusted "Thrall" must not let every Thrall in.
  if s.shareFriends and s.syncTrusted and ns.db and ns.Identity.FindExact(ns.db.friends, ctx.senderKey) then
    return "friend"
  end
  if s.shareGuild then
    if ctx.distribution == "GUILD" then return "guild" end
    if guildPeers[ctx.senderKey] then return "guild" end
    if IsGuildMember(ctx.senderKey) then return "guild" end
  end
  if s.shareGroup then
    if Trust.InRoster(ctx.senderKey) then return "group" end
    -- Their hello can beat our own roster event; look again, at most once a second.
    local t = mono()
    if not lastLazyRefresh or t - lastLazyRefresh >= 1 then
      lastLazyRefresh = t
      Trust.RefreshRoster()
      if Trust.InRoster(ctx.senderKey) then return "group" end
    end
  end
  return nil
end

function Trust.IsTrustedSender(senderKey, distribution, gameAccountID)
  return Trust.Classify({
    via = gameAccountID and "BN" or "ADDON",
    senderKey = senderKey,
    distribution = distribution,
    sender = gameAccountID or senderKey,
  }) ~= nil
end

-- What a circle may be sent from db.ratings (see Ratings.EntriesSince), or nil for none.
function Trust.AudienceFor(trust)
  if trust == "bnet" or trust == "friend" then return "friend" end
  if trust == "guild" then return "guild" end
  return nil
end

---------------------------------------------------------------------------
-- Peers
---------------------------------------------------------------------------

function Trust.RouteFor(ctx)
  if ctx.via == "BN" then return { via = "BN", target = ctx.sender } end
  return { via = "ADDON", dist = "WHISPER", target = ctx.sender }
end

function Trust.RememberPeer(ctx)
  local p = peers[ctx.peerKey] or {}
  p.key = ctx.peerKey
  p.route = ctx.route
  p.trust = ctx.trust
  p.lastSeen = mono()
  peers[ctx.peerKey] = p
  -- Group members are strangers: they are not written to the saved variables.
  if ns.db and ctx.trust ~= "group" then
    local saved = ns.db.peers[ctx.peerKey] or {}
    saved.lastSeen = now()
    saved.trust = ctx.trust
    ns.db.peers[ctx.peerKey] = saved
  end
  return p
end

function Trust.Peers() return peers end

function Trust.PrunePeers()
  local t = mono()
  for key, p in pairs(peers) do
    if t - p.lastSeen > PEER_TTL then peers[key] = nil end
  end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

ns.OnInit(function()
  ns.RegisterEvent("PLAYER_ENTERING_WORLD", function(isLogin, isReload)
    if isLogin or isReload then
      Trust.RefreshGuildRoster()
      Trust.RefreshRoster()
    end
    ns.Fire("ENTERING_WORLD", isLogin, isReload)
  end)
  ns.RegisterEvent("GROUP_ROSTER_UPDATE", function()
    Trust.RefreshRoster()
    ns.Fire("GROUP_ROSTER")
  end)
  ns.RegisterEvent("GUILD_ROSTER_UPDATE", function()
    if settings().shareGuild then Trust.RefreshGuildRoster() end
    ns.Fire("GUILD_ROSTER")
  end)
end)
