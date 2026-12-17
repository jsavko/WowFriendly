-- WowFriendly: the optional public channel, one more carrier for the Everyone circle.
-- Nothing depends on it: the swap on meeting (Meet.lua) works without it.
--
-- With Everyone on, the addon joins the chat channel below and
--   * broadcasts an O (level only, flagged public) when my own rating level changes;
--   * asks about new group members, and on /wf who, with a Q: { m="Q", g={names}, k=myKey },
--     at most once per player per 10 minutes;
--   * answers a Q with my own matching ratings after a random 1 to 5 second delay.
-- Listening never sends anything except that answer. Channel messages are handled here
-- only: they get first-hand public handling (the author is the sender the game server
-- names, an entry carrying an author is dropped) and never reach Sync.HandleMessage.
--
-- Whether addon messages work on a custom channel on Forever is not verified, so the
-- module tests it on itself: after joining it sends an empty Q, and if its own echo has
-- not come back within ECHO_TIMEOUT seconds it leaves the channel and stays silent for
-- the session.
--
-- A broadcast cannot leave out its target: the rated player, if they run the addon and
-- joined the channel, receives the O about themselves. Their addon drops it unread, but
-- it is on the wire. That is what "public and named" means for this carrier.
local _, ns = ...

local Channel = {}
ns.Channel = Channel

local Comms = ns.Comms

Channel.NAME = "WowFriendlyEveryone"
Channel.QUERY_INTERVAL = 600 -- seconds between two Qs about the same player
Channel.ANSWER_INTERVAL = 60 -- seconds between two answers about the same player
Channel.ECHO_TIMEOUT = 30
Channel.MAX_QUERY = 10       -- names per Q, sent or answered
Channel.MAX_OPINIONS = 50    -- entries accepted per O

local joinAsked = false -- we called JoinTemporaryChannel this session
local probeAt           -- mono time the probe went out
local echoSeen = false  -- one of our own messages came back: the carrier works
local dead = false      -- no echo in time: silent for the session
local askedAt = {}      -- target -> mono time of our last Q about them
local answeredAt = {}   -- target -> mono time of our last answer about them
local lastSent = {}     -- target -> the level we last broadcast

local function mono()
  if GetTime then return GetTime() end
  return ns.Now()
end
local function myKey() return ns.Identity.SelfKey() end
local function settings() return ns.db and ns.db.settings or ns.defaults end

function Channel.Supported()
  return JoinTemporaryChannel ~= nil and GetChannelName ~= nil and Comms.Available()
end

-- The channel's number while we are in it, else nil.
local function ChannelId()
  if not GetChannelName then return nil end
  local ok, id = pcall(GetChannelName, Channel.NAME)
  id = ok and ns.Readable(id, "number") or nil
  if id and id > 0 then return id end
  return nil
end

function Channel.State()
  if not Channel.Supported() then return "unavailable" end
  if dead then return "no echo" end
  if not ChannelId() then return "not joined" end
  if echoSeen then return "working" end
  return "joined"
end

local function Leave()
  if LeaveChannelByName and ChannelId() then pcall(LeaveChannelByName, Channel.NAME) end
end

-- True when a message may go out now. Also where a missing echo is noticed.
local function Usable()
  if dead or not ns.db or not settings().shareEveryone or not Channel.Supported() then return false end
  if probeAt and not echoSeen and mono() - probeAt > Channel.ECHO_TIMEOUT then
    dead = true
    ns.Debug("channel: no echo of our own message after %ds; leaving %s", Channel.ECHO_TIMEOUT, Channel.NAME)
    Leave()
    return false
  end
  return ChannelId() ~= nil
end

local function Send(tbl, prio)
  local id = ChannelId()
  if not id then return false end
  tbl.k = myKey()
  local text = Comms.Encode(tbl)
  if not text then return false end
  return Comms.SendAddon(text, "CHANNEL", id, prio or "BULK", 120)
end

local function Probe()
  if probeAt or dead or not ChannelId() then return end
  probeAt = mono()
  Send({ m = "Q", g = {} }, "BULK")
end

-- Joins the channel when Everyone is on. Safe to call repeatedly.
function Channel.Join()
  if dead or not ns.db or not settings().shareEveryone or not Channel.Supported() then return end
  if not ChannelId() and not joinAsked then
    joinAsked = true
    local ok, err = pcall(JoinTemporaryChannel, Channel.NAME)
    if not ok then
      ns.Debug("channel: join failed: %s", tostring(err))
      return
    end
  end
  -- The channel number is not there in the same frame as the join.
  if C_Timer and C_Timer.After then C_Timer.After(3, Probe) else Probe() end
end

function Channel.OnEveryoneChanged(enabled)
  if enabled then
    Channel.Join()
  else
    Leave()
    joinAsked, probeAt = false, nil
    lastSent = {}
  end
end

---------------------------------------------------------------------------
-- Outbound
---------------------------------------------------------------------------

-- My rating level for a player changed: tell the channel (level only).
function Channel.OnMyRatingChanged(key, entry)
  if not entry or not Usable() then return end
  local level = ns.Ratings.IsLevel(entry.r) and entry.r or 0
  local previous = lastSent[key]
  if previous == level or (level == 0 and previous == nil and entry.n ~= nil) then return end
  lastSent[key] = level
  Send({ m = "O", e = { { g = key, r = level, t = entry.t, p = 1 } } }, "NORMAL")
end

-- Asks the channel what people think of the given players: one Q, each player at most
-- once per QUERY_INTERVAL.
function Channel.Ask(targets)
  if not Usable() then return 0 end
  local me, t = myKey(), mono()
  local names = {}
  for _, key in ipairs(targets or {}) do
    if #names >= Channel.MAX_QUERY then break end
    local last = askedAt[key]
    if ns.Identity.IsValidKey(key) and not (me and ns.Identity.Matches(key, me))
      and not (last and t - last < Channel.QUERY_INTERVAL) then
      askedAt[key] = t
      names[#names + 1] = key
    end
  end
  if #names > 0 then Send({ m = "Q", g = names }, "BULK") end
  return #names
end

---------------------------------------------------------------------------
-- Inbound
---------------------------------------------------------------------------

local function validOpinion(e)
  if type(e) ~= "table" then return false end
  local r, t = e.r, e.t
  if type(r) ~= "number" or r ~= math.floor(r) or r < -ns.Ratings.MAX_LEVEL or r > ns.Ratings.MAX_LEVEL then return false end
  if type(t) ~= "number" or t ~= math.floor(t) or t <= 0 or t == math.huge then return false end
  return true
end

local function OnOpinions(msg, author)
  if type(msg.e) ~= "table" then return end
  local me = myKey()
  local changed = 0
  for i, e in ipairs(msg.e) do
    if i > Channel.MAX_OPINIONS then break end
    -- No author field is accepted here: on the channel everyone speaks for themselves.
    local target = validOpinion(e) and e.a == nil and ns.Identity.KeyFromSender(e.g) or nil
    if target and not (me and ns.Identity.Matches(target, me)) and not ns.Identity.Matches(target, author) then
      local result = ns.Public.Merge(ns.db, target, author, e, nil)
      if result ~= "skipped" then changed = changed + 1 end
    end
  end
  if changed > 0 then
    ns.Public.Enforce(ns.db)
    ns.Fire("RATING_CHANGED")
    if ns.Meet then ns.Meet.CheckWarnings() end
  end
end

local function OnQuery(msg, asker)
  if type(msg.g) ~= "table" then return end
  local me, t = myKey(), mono()
  if not me then return end
  local wanted = {}
  for i, name in ipairs(msg.g) do
    if i > Channel.MAX_QUERY then break end
    local target = ns.Identity.KeyFromSender(name)
    local last = target and answeredAt[target]
    if target and not ns.Identity.Matches(target, me) and not ns.Identity.Matches(target, asker)
      and not (last and t - last < Channel.ANSWER_INTERVAL) then
      wanted[#wanted + 1] = target
    end
  end
  local entries = ns.Ratings.OwnAbout(ns.db, me, wanted)
  if #entries == 0 then return end
  for _, e in ipairs(entries) do
    e.p = 1
    answeredAt[e.g] = t
    lastSent[e.g] = e.r
  end
  -- A random delay spreads the answers of everyone who heard the same Q.
  local function answer()
    if Usable() then Send({ m = "O", e = entries }, "BULK") end
  end
  if C_Timer and C_Timer.After then C_Timer.After(math.random(1, 5), answer) else answer() end
end

-- Called by Comms for every addon message of ours that arrived on a chat channel.
function Channel.OnAddonMessage(text, sender, senderKey)
  if not ns.db then return end
  local me = myKey()
  if me and ns.Identity.Matches(senderKey, me) then
    echoSeen = true -- our own message came back: the carrier works
    return
  end
  if dead or not settings().shareEveryone then return end
  local msg, err = Comms.Decode(text)
  if not msg then
    ns.Debug("channel: undecodable message from %s (%s)", sender, tostring(err))
    return
  end
  -- The sender the server names is the author; the name they claim only completes it.
  local author = senderKey
  local claimed = type(msg.k) == "string" and ns.Identity.KeyFromSender(msg.k) or nil
  if claimed and ns.Identity.Matches(claimed, senderKey) and ns.Identity.HasSurname(claimed) then author = claimed end
  if ns.Public.IsIgnored(ns.db, author) then return end
  if msg.m == "O" then
    OnOpinions(msg, author)
  elseif msg.m == "Q" then
    OnQuery(msg, author)
  end
end

ns.OnInit(function()
  ns.On("ENTERING_WORLD", function(isLogin, isReload)
    if not (isLogin or isReload) then return end
    -- After the default channels, so their numbers stay where players expect them.
    if C_Timer and C_Timer.After then C_Timer.After(15, Channel.Join) else Channel.Join() end
  end)
  ns.On("ROSTER_CHANGED", function(added)
    if added and #added > 0 then Channel.Ask(added) end
  end)
end)

-- For tests.
Channel._reset = function()
  joinAsked, probeAt, echoSeen, dead = false, nil, false, false
  askedAt, answeredAt, lastSent = {}, {}, {}
end
