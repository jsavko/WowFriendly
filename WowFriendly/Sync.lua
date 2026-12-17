-- WowFriendly: the friend and guild circles. Hellos, the since / delta exchange and live
-- ratings (message formats are listed in Comms.lua).
--
-- What each circle may send us, and so what it is answered with:
--   friends (Battle.net friends, /wf trust)  H S D R O   their ratings and their friends', with notes
--   guild                                    H S D R     their own ratings only, with notes
--   group                                    H O         their own ratings, level only (Meet.lua)
-- Anything else is dropped before the sender is remembered. Friends are sent what we
-- wrote and what friends told us; guild members are sent only what we wrote.
local _, ns = ...

local Sync = {}
ns.Sync = Sync

local Comms, Trust = ns.Comms, ns.Trust

local PROTOCOL = ns.PROTOCOL_VERSION
local MAX_DELTA_ENTRIES = 500     -- entries accepted per DELTA from a friend
local GUILD_DELTA_CAP = 50        -- entries accepted per DELTA from a guild member
local HELLO_REPLY_INTERVAL = 60   -- seconds between replies to the same peer's HELLO
local HELLO_TARGET_INTERVAL = 120 -- seconds between HELLOs to the same channel/target
local SINCE_OVERLAP = 60          -- re-request this much history to cover clock skew
local HELLO_TTL = 120             -- queued HELLOs older than this are dropped
local PEER_TTL = Trust.PEER_TTL

local FLAG_GROUP, FLAG_EVERYONE = 1, 2

local ALLOWED = {
  bnet = { H = true, S = true, D = true, R = true, O = true },
  friend = { H = true, S = true, D = true, R = true, O = true },
  guild = { H = true, S = true, D = true, R = true },
  group = { H = true, O = true },
}

local helloReplyAt = {} -- peerKey -> mono time we last answered their HELLO
local helloSentAt = {}  -- target id -> mono time we last sent a HELLO there
local sinceSentAt = {}  -- peerKey -> server time we last asked them for a delta

local function now() return ns.Now() end
local function mono()
  if GetTime then return GetTime() end
  return now()
end
local function myKey() return ns.Identity.SelfKey() end
local function settings() return ns.db and ns.db.settings or ns.defaults end

function Sync.HasFlag(flags, bit)
  return type(flags) == "number" and flags % (bit * 2) >= bit
end
Sync.FLAG_GROUP, Sync.FLAG_EVERYONE = FLAG_GROUP, FLAG_EVERYONE

---------------------------------------------------------------------------
-- Message handling
---------------------------------------------------------------------------

local function CircleFlags()
  local s = settings()
  return (s.shareGroup and FLAG_GROUP or 0) + (s.shareEveryone and FLAG_EVERYONE or 0)
end

local function HelloPayload()
  local count = ns.Ratings.Count(ns.db)
  return { m = "H", v = PROTOCOL, c = count, k = myKey(), f = CircleFlags() }
end

local function SendSince(peerKey, route)
  local saved = ns.db.peers[peerKey]
  local since = ((saved and saved.lastSync) or 0) - SINCE_OVERLAP
  if since < 0 then since = 0 end
  sinceSentAt[peerKey] = now()
  -- f rides along (older clients ignore it) so a peer we never said hello to knows our circles.
  Comms.SendTable(route, { m = "S", t = since, k = myKey(), f = CircleFlags() }, "NORMAL", HELLO_TTL)
end

-- Merges a list of wire entries from a friend or guild member; drops anything about us
-- or claiming to be from us. A guild member may only speak for themselves, and not at
-- all when we ignore them.
local function MergeEntries(list, ctx, cap)
  local me = myKey()
  local guildOnly = ctx.trust == "guild"
  local src = guildOnly and "guild" or "friend"
  local added, updated, skipped = 0, 0, 0
  for i, e in ipairs(list) do
    if i > cap then
      skipped = skipped + (#list - cap)
      ns.Debug("sync: capped delta from %s at %d entries", tostring(ctx.peerKey), cap)
      break
    end
    local target = type(e) == "table" and ns.Identity.KeyFromSender(e.g) or nil
    local author = type(e) == "table" and ns.Identity.KeyFromSender(e.a) or nil
    if not target or not author
      or (me and (ns.Identity.Matches(target, me) or ns.Identity.Matches(author, me))) then
      skipped = skipped + 1
    elseif guildOnly and not (ns.Identity.Matches(author, ctx.peerKey)
      and (not ctx.senderKey or ns.Identity.Matches(author, ctx.senderKey))) then
      skipped = skipped + 1 -- relayed by a guild member: only friends relay
    elseif guildOnly and ns.Public.IsIgnored(ns.db, author) then
      skipped = skipped + 1
    else
      local result = ns.Ratings.Merge(ns.db, target, author, e, src)
      if result == "added" then added = added + 1
      elseif result == "updated" then updated = updated + 1
      else skipped = skipped + 1 end
    end
  end
  return added, updated, skipped
end

local function OnHello(msg, ctx)
  if msg.v ~= PROTOCOL then
    ns.Debug("sync: %s speaks protocol %s, we speak %d", tostring(ctx.peerKey), tostring(msg.v), PROTOCOL)
    return
  end
  local t = mono()
  local last = helloReplyAt[ctx.peerKey]
  if last and t - last < HELLO_REPLY_INTERVAL then return end
  helloReplyAt[ctx.peerKey] = t
  if ctx.via == "ADDON" and ctx.distribution == "GUILD" then Trust.MarkGuildPeer(ctx.senderKey) end
  ns.Debug("sync: hello from %s (%s, %s ratings)", tostring(ctx.peerKey), ctx.trust, tostring(msg.c))
  if ctx.trust == "group" then
    if ns.Meet then ns.Meet.OnHello(ctx, msg) end
    return
  end
  SendSince(ctx.peerKey, ctx.route)
end

-- Public ratings we heard from their author, passed on to a friend who also has the
-- Everyone circle on. Only friends relay, and only what they heard first-hand.
local function RelayPublic(t, ctx)
  if not settings().shareEveryone then return end
  if not Sync.HasFlag(ctx.peer.flags, FLAG_EVERYONE) then return end
  local list = {}
  for _, e in ipairs(ns.Public.FirstHandSince(ns.db, t)) do
    if not ns.Identity.Matches(e.g, ctx.peerKey) and not ns.Identity.Matches(e.a, ctx.peerKey)
      and not (ctx.senderKey and (ns.Identity.Matches(e.g, ctx.senderKey) or ns.Identity.Matches(e.a, ctx.senderKey))) then
      list[#list + 1] = { g = e.g, a = e.a, r = e.r, t = e.t, p = 1 }
    end
  end
  if #list == 0 then return end
  ns.Debug("sync: relaying %d public ratings to %s", #list, tostring(ctx.peerKey))
  Comms.SendList(ctx.route, "O", list, "BULK")
end

local function OnSince(msg, ctx)
  local t = tonumber(msg.t) or 0
  if t < 0 then t = 0 end
  local audience = Trust.AudienceFor(ctx.trust)
  if not audience then return end
  local entries = ns.Ratings.EntriesSince(ns.db, t, audience)
  local filtered = {}
  for _, e in ipairs(entries) do
    -- Do not tell people what others said about them.
    if not ns.Identity.Matches(e.g, ctx.peerKey) and not (ctx.senderKey and ns.Identity.Matches(e.g, ctx.senderKey)) then
      filtered[#filtered + 1] = e
    end
  end
  ns.Debug("sync: %s asked for changes since %d; sending %d", tostring(ctx.peerKey), t, #filtered)
  Comms.SendDelta(ctx.route, filtered, "BULK")
  if audience == "friend" then RelayPublic(t, ctx) end
  -- Make the exchange symmetric: ask them too, unless we did so a moment ago.
  local lastAsk = sinceSentAt[ctx.peerKey]
  if not lastAsk or now() - lastAsk > HELLO_REPLY_INTERVAL then
    SendSince(ctx.peerKey, ctx.route)
  end
end

local function OnDelta(msg, ctx)
  if type(msg.e) ~= "table" then return end
  local cap = ctx.trust == "guild" and GUILD_DELTA_CAP or MAX_DELTA_ENTRIES
  local added, updated, skipped = MergeEntries(msg.e, ctx, cap)
  local saved = ns.db.peers[ctx.peerKey] or {}
  saved.lastSync = sinceSentAt[ctx.peerKey] or now()
  ns.db.peers[ctx.peerKey] = saved
  ns.Debug("sync: delta from %s: %d added, %d updated, %d skipped", tostring(ctx.peerKey), added, updated, skipped)
  if added + updated > 0 then
    ns.Print("Received %d new and %d updated ratings from %s.", added, updated, ctx.peerKey)
    ns.Fire("RATING_CHANGED")
  end
end

local function OnRate(msg, ctx)
  if type(msg.e) ~= "table" then return end
  local added, updated = MergeEntries({ msg.e }, ctx, 1)
  if added + updated > 0 then
    local e = msg.e
    local target = ns.Identity.KeyFromSender(e.g)
    local author = ns.Identity.KeyFromSender(e.a)
    local note = type(e.n) == "string" and ns.Ratings.SanitizeNote(e.n)
    if e.r == 0 and note then
      ns.Print("%s noted %s: \"%s\"", author, target, note)
    elseif e.r == 0 then
      ns.Print("%s cleared their rating of %s.", author, target)
    else
      local what = ns.LevelText(e.r)
      ns.Print("%s rated %s as %s%s", author, target, what, note and (": \"" .. note .. "\"") or ".")
    end
    ns.Fire("RATING_CHANGED", target)
  end
end

local function OnOpinions(msg, ctx)
  if ns.Meet then ns.Meet.OnOpinions(msg, ctx) end
end

local handlers = { H = OnHello, S = OnSince, D = OnDelta, R = OnRate, O = OnOpinions }

local function HandleMessage(msg, ctx)
  if type(msg.m) ~= "string" or not handlers[msg.m] then return end
  local trust = Trust.Classify(ctx)
  if ns.Spike then
    local what = string.format("in %s %s %s", ctx.via == "BN" and "BN" or tostring(ctx.distribution), msg.m, trust or "untrusted")
    if not trust then
      what = what .. string.format(" (my Group %s, roster %d)", settings().shareGroup and "on" or "off", #Trust.RosterList())
    end
    ns.Spike.Count(what)
  end
  if not trust then
    ns.Debug("sync: dropped %s from untrusted %s", msg.m, tostring(ctx.senderKey or ctx.sender))
    return
  end
  if not ALLOWED[trust][msg.m] then
    ns.Debug("sync: dropped %s from %s (%s may not send it)", msg.m, tostring(ctx.senderKey or ctx.sender), trust)
    return
  end
  ctx.trust = trust
  -- Peer identity: the transport sender decides trust; the claimed key only refines the label.
  local claimed = type(msg.k) == "string" and ns.Identity.KeyFromSender(msg.k) or nil
  local peerKey = ctx.senderKey
  if ctx.via == "BN" then
    peerKey = claimed or ("BattleNet#" .. tostring(ctx.sender))
  elseif trust == "group" then
    peerKey = Trust.RosterKeyFor(ctx.senderKey, claimed)
  elseif claimed and ns.Identity.Matches(claimed, ctx.senderKey) and ns.Identity.HasSurname(claimed) then
    peerKey = claimed
  end
  ctx.peerKey = peerKey
  ctx.route = Trust.RouteFor(ctx)
  ctx.peer = Trust.RememberPeer(ctx)
  -- A peer's circle flags. A hello without them comes from 0.3.0 or older, which does
  -- not understand O.
  if type(msg.f) == "number" then
    ctx.peer.flags = msg.f
  elseif msg.m == "H" then
    ctx.peer.flags = nil
  end
  handlers[msg.m](msg, ctx)
end
Sync.HandleMessage = HandleMessage
Comms.handler = HandleMessage

---------------------------------------------------------------------------
-- Outbound: hellos and live ratings
---------------------------------------------------------------------------

local function ShouldHello(targetId, force)
  local t = mono()
  local last = helloSentAt[targetId]
  if not force and last and t - last < HELLO_TARGET_INTERVAL then return false end
  helloSentAt[targetId] = t
  return true
end

function Sync.HelloGroup(force)
  if not Comms.Available() or not ns.db then return end
  if not IsInGroup then return end
  local inGroup = ns.SafeCall("boolean", IsInGroup, LE_PARTY_CATEGORY_HOME)
  if not inGroup then return end
  local inRaid = IsInRaid and ns.SafeCall("boolean", IsInRaid, LE_PARTY_CATEGORY_HOME)
  local dist = inRaid and "RAID" or "PARTY"
  if not ShouldHello("group:" .. dist, force) then return end
  local text = Comms.Encode(HelloPayload())
  if text then Comms.SendAddon(text, dist, nil, "NORMAL", HELLO_TTL) end
end

function Sync.HelloGuild(force)
  if not Comms.Available() or not ns.db or not settings().shareGuild then return end
  if not (IsInGuild and ns.SafeCall("boolean", IsInGuild)) then return end
  if not ShouldHello("guild", force) then return end
  local text = Comms.Encode(HelloPayload())
  if text then Comms.SendAddon(text, "GUILD", nil, "NORMAL", HELLO_TTL) end
end

-- Whispers trusted characters. A whisper on Forever must carry both names ("First Last",
-- no realm); a trusted entry without a surname cannot be reached and is skipped.
function Sync.HelloFriends(force)
  local s = settings()
  if not Comms.Available() or not ns.db or not (s.shareFriends and s.syncTrusted) then return end
  local text = Comms.Encode(HelloPayload())
  if not text then return end
  for name, enabled in pairs(ns.db.friends) do
    if enabled then
      if ns.Identity.HasSurname(name) and ShouldHello("w:" .. name, force) then
        Comms.SendAddon(text, "WHISPER", name, "NORMAL", HELLO_TTL)
      end
    end
  end
end

-- Calls fn(gameAccountID, info) for every Battle.net friend online in a WoW client of our project.
local function ForEachOnlineWoWFriend(fn)
  if not (BNGetNumFriends and C_BattleNet) then return end
  local total = ns.SafeCall("number", BNGetNumFriends)
  if not total then return end
  local wowClient = BNET_CLIENT_WOW or "WoW"
  for i = 1, total do
    local numAccounts = 1
    if C_BattleNet.GetFriendNumGameAccounts then
      numAccounts = ns.SafeCall("number", C_BattleNet.GetFriendNumGameAccounts, i) or 1
    end
    for j = 1, numAccounts do
      local info
      if C_BattleNet.GetFriendGameAccountInfo then
        info = ns.SafeCall("table", C_BattleNet.GetFriendGameAccountInfo, i, j)
      elseif j == 1 and C_BattleNet.GetFriendAccountInfo then
        local account = ns.SafeCall("table", C_BattleNet.GetFriendAccountInfo, i)
        info = account and ns.Readable(account.gameAccountInfo, "table") or nil
      end
      if info then
        local client = ns.Readable(info.clientProgram, "string")
        local online = ns.Readable(info.isOnline, "boolean")
        local id = ns.Readable(info.gameAccountID, "number")
        local project = ns.Readable(info.wowProjectID, "number")
        if id and online and client == wowClient and (project == nil or WOW_PROJECT_ID == nil or project == WOW_PROJECT_ID) then
          fn(id, info)
        end
      end
    end
  end
end

function Sync.HelloBattleNet(force)
  local s = settings()
  if not Comms.Available() or not ns.db or not (s.shareFriends and s.syncBattleNet) then return end
  local text = Comms.Encode(HelloPayload())
  if not text then return end
  ForEachOnlineWoWFriend(function(id)
    if ShouldHello("bn:" .. id, force) then Comms.SendBN(text, id, "NORMAL", HELLO_TTL) end
  end)
end

function Sync.SyncNow(force)
  if not Comms.Available() or not ns.db then return end
  Sync.HelloGroup(force)
  Sync.HelloGuild(force)
  Sync.HelloFriends(force)
  Sync.HelloBattleNet(force)
end

-- Pushes a rating we just made to every reachable friend and to the guild. Group
-- members hear about it from Meet.OnMyRatingChanged, level only.
function Sync.Broadcast(target, author, entry)
  if not Comms.Available() or not ns.db or not entry then return end
  local payload = { g = target, a = author, r = entry.r, t = entry.t, n = entry.n }
  local sentGuild = false
  if settings().shareGuild and IsInGuild and ns.SafeCall("boolean", IsInGuild) then
    local text = Comms.Encode({ m = "R", e = payload, k = myKey() })
    if text then
      Comms.SendAddon(text, "GUILD", nil, "NORMAL")
      sentGuild = true
    end
  end
  local t = mono()
  for peerKey, p in pairs(Trust.Peers()) do
    if t - p.lastSeen <= PEER_TTL and not ns.Identity.Matches(peerKey, target)
      and Trust.AudienceFor(p.trust) then
      if p.trust == "guild" and sentGuild then
        -- already covered by the guild broadcast
      elseif p.route.via == "BN" then
        Comms.SendEntryBN(p.route, payload, "NORMAL")
      else
        Comms.SendTable(p.route, { m = "R", e = payload, k = myKey() }, "NORMAL")
      end
    end
  end
end

function Sync.Status()
  if not Comms.Available() then
    ns.Print("Sharing is unavailable (missing library).")
    return
  end
  ns.Print("Messaging %s, %d queued.", Comms.CanSend() and "allowed" or "locked down", Comms.QueueLength())
  local count = 0
  local t = mono()
  for key, p in pairs(Trust.Peers()) do
    count = count + 1
    local saved = ns.db.peers[key]
    local lastSync = saved and saved.lastSync and date and date("%Y-%m-%d %H:%M", saved.lastSync) or "never"
    ns.Print("  %s via %s (%s), seen %ds ago, synced %s", key, p.route.via == "BN" and "Battle.net" or p.route.dist, p.trust, math.floor(t - p.lastSeen), lastSync)
  end
  if count == 0 then ns.Print("  No peers seen this session. /wf sync to say hello.") end
end

---------------------------------------------------------------------------
-- Circle switches
---------------------------------------------------------------------------

local CIRCLE_SETTING = { friends = "shareFriends", guild = "shareGuild", group = "shareGroup", everyone = "shareEveryone" }
Sync.CIRCLE_SETTING = CIRCLE_SETTING

-- Runs what has to happen after a circle was switched (the setting is already stored).
function Sync.OnCircleChanged(circle, enabled)
  if not ns.db then return end
  if circle == "friends" then
    if enabled then
      Sync.HelloFriends(true)
      Sync.HelloBattleNet(true)
    end
  elseif circle == "guild" then
    if enabled then
      Trust.RefreshGuildRoster()
      Sync.HelloGuild(true)
    end
  elseif circle == "group" then
    if enabled then
      Trust.RefreshRoster()
    elseif ns.Meet then
      ns.Meet.Reset()
      ns.Fire("RATING_CHANGED")
    end
    Sync.HelloGroup(true) -- tell the group our flags changed
  elseif circle == "everyone" then
    if not enabled then
      local dropped = ns.Public.Drop(ns.db)
      ns.Debug("sync: Everyone off, dropped %d public ratings", dropped)
      ns.Fire("RATING_CHANGED")
    end
    Sync.HelloGroup(true)
    if ns.Channel then ns.Channel.OnEveryoneChanged(enabled) end
  end
end

-- Switches a circle ("friends", "guild", "group", "everyone") on or off.
function Sync.SetCircle(circle, enabled)
  local key = CIRCLE_SETTING[circle]
  if not key or not ns.db then return false end
  enabled = enabled and true or false
  ns.db.settings[key] = enabled
  Sync.OnCircleChanged(circle, enabled)
  return true
end

function Sync.SetEveryone(enabled) return Sync.SetCircle("everyone", enabled) end
function Sync.OnGuildSharingChanged(enabled) Sync.OnCircleChanged("guild", enabled) end

---------------------------------------------------------------------------
-- Scheduling and events
---------------------------------------------------------------------------

local pending = {}
local function Schedule(what, delay)
  if pending[what] then return end
  pending[what] = true
  local function run()
    pending[what] = nil
    if what == "all" then Sync.SyncNow(false)
    elseif what == "group" then Sync.HelloGroup(false)
    elseif what == "newmember" then Sync.HelloGroup(true)
    elseif what == "guild" then Sync.HelloGuild(false)
    elseif what == "bnet" then Sync.HelloBattleNet(false) end
  end
  if C_Timer and C_Timer.After then C_Timer.After(delay, run) else run() end
end

ns.OnInit(function()
  if not Comms.Available() then return end
  ns.On("ENTERING_WORLD", function(isLogin, isReload)
    if isLogin or isReload then Schedule("all", 5) end
  end)
  ns.On("GROUP_ROSTER", function() Schedule("group", 3) end)
  -- Someone new in the group has not heard our hello: say it again, past the throttle.
  ns.On("ROSTER_CHANGED", function(added)
    if added and #added > 0 then Schedule("newmember", 3) end
  end)
  ns.On("GUILD_ROSTER", function()
    if settings().shareGuild then Schedule("guild", 10) end
  end)
  ns.RegisterEvent("BN_FRIEND_INFO_CHANGED", function() Schedule("bnet", 5) end)
end)

-- The names the rest of the addon (and the tests) have always used.
Comms.HelloGroup, Comms.HelloGuild = Sync.HelloGroup, Sync.HelloGuild
Comms.HelloFriends, Comms.HelloBattleNet = Sync.HelloFriends, Sync.HelloBattleNet
Comms.SyncNow, Comms.Broadcast, Comms.Status = Sync.SyncNow, Sync.Broadcast, Sync.Status
Comms.OnGuildSharingChanged, Comms.SetEveryone = Sync.OnGuildSharingChanged, Sync.SetEveryone
Comms.SetCircle, Comms.OnCircleChanged = Sync.SetCircle, Sync.OnCircleChanged

Comms._internal.MergeEntries = MergeEntries
Comms._internal.HandleMessage = HandleMessage
Comms._internal.peers = Trust.Peers
