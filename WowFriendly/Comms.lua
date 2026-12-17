-- WowFriendly: transport. Encoding, the lockdown-aware send queue, send primitives and
-- the dispatch of incoming addon and Battle.net messages. Who a sender is to us lives in
-- Trust.lua; what the messages mean lives in Sync.lua (friends and guild) and Meet.lua
-- (group and everyone).
--
-- Every message is a table: LibSerialize -> Deflate -> addon-channel encoding.
--   H  hello     { m="H", v=protocol, c=ratingCount, k=myKey, f=flags }
--                f: 1 = my Group circle is on, 2 = my Everyone circle is on. A hello
--                without f comes from 0.3.0 or older, which does not understand O.
--   S  since     { m="S", t=lastSyncTime, k=myKey }      "send me what you stored since t"
--   D  delta     { m="D", e={ {g,a,r,t,n}, ... }, k=myKey }
--   R  rate      { m="R", e={g,a,r,t,n}, k=myKey }        a single live rating
--   Q  query     { m="Q", g={names}, k=myKey }  public channel only (Channel.lua):
--                "who has a rating of these players?", answered with an O
--   O  opinions  { m="O", e={ {g,r,t,p}, ... }, k=myKey } the sender's own ratings: no
--                author (the author is whoever the game server names as the sender) and
--                no note. p = 1: shared with Everyone, the receiver may keep it; without
--                p it is for the current group only. A friend may add a = author to pass
--                on a public rating they heard first-hand.
-- g = target, a = author, r = -2 (two frowns) to 2 (two smiles). In D and R, r = 0 with
-- a note n is a note-only entry and r = 0 without one is the tombstone of a clear; in O,
-- r = 0 withdraws the rating.
local _, ns = ...

local Comms = {}
ns.Comms = Comms

local AceComm = LibStub and LibStub("AceComm-3.0", true)
local LibSerialize = LibStub and LibStub("LibSerialize", true)
local LibDeflate = LibStub and LibStub("LibDeflate", true)
local CTL = ChatThrottleLib

local PREFIX = ns.PREFIX
local PROTOCOL = ns.PROTOCOL_VERSION
local MAX_BN_BYTES = 255          -- ChatThrottleLib:BNSendGameData limit
local DELTA_CHUNK = 40            -- entries per DELTA / OPINIONS message on addon channels
local QUEUE_MAX = 200
local EXPORT_PREFIX = "WF1:"

local available = (AceComm and LibSerialize and LibDeflate and CTL) and true or false

local comm = {}
if AceComm then
  if AceComm.Embed then
    AceComm:Embed(comm)
  else
    comm.RegisterComm = function(_, ...) return AceComm:RegisterComm(...) end
    comm.SendCommMessage = function(_, ...) return AceComm:SendCommMessage(...) end
  end
end

local function now() return ns.Now() end
local function mono()
  if GetTime then return GetTime() end
  return now()
end
local function myKey() return ns.Identity.SelfKey() end
function Comms.Available() return available end

---------------------------------------------------------------------------
-- Encoding
---------------------------------------------------------------------------

function Comms.Serialize(tbl)
  local ok, serialized = pcall(LibSerialize.Serialize, LibSerialize, tbl)
  if not ok or type(serialized) ~= "string" then return nil end
  local compressed = LibDeflate:CompressDeflate(serialized, { level = 6 })
  return compressed
end

function Comms.Deserialize(compressed)
  local decompressed = LibDeflate:DecompressDeflate(compressed)
  if type(decompressed) ~= "string" then return nil, "inflate" end
  -- LibSerialize:Deserialize returns success, value
  local ok, success, value = pcall(LibSerialize.Deserialize, LibSerialize, decompressed)
  if not ok or success ~= true then return nil, "deserialize" end
  if type(value) ~= "table" then return nil, "not a table" end
  return value
end

function Comms.Encode(tbl)
  if not available then return nil end
  local compressed = Comms.Serialize(tbl)
  if not compressed then return nil end
  return LibDeflate:EncodeForWoWAddonChannel(compressed)
end

function Comms.Decode(text)
  if not available or type(text) ~= "string" then return nil, "unavailable" end
  local compressed = LibDeflate:DecodeForWoWAddonChannel(text)
  if not compressed then return nil, "decode" end
  return Comms.Deserialize(compressed)
end

function Comms.EncodeForPrint(tbl)
  if not available then return nil end
  local compressed = Comms.Serialize(tbl)
  if not compressed then return nil end
  return EXPORT_PREFIX .. LibDeflate:EncodeForPrint(compressed)
end

function Comms.DecodeFromPrint(text)
  if not available or type(text) ~= "string" then return nil, "unavailable" end
  text = text:gsub("^%s+", ""):gsub("%s+$", "")
  if text:sub(1, #EXPORT_PREFIX) == EXPORT_PREFIX then text = text:sub(#EXPORT_PREFIX + 1) end
  text = text:gsub("%s", "")
  local compressed = LibDeflate:DecodeForPrint(text)
  if not compressed then return nil, "not a WowFriendly string" end
  return Comms.Deserialize(compressed)
end

---------------------------------------------------------------------------
-- Lockdown-aware send queue
---------------------------------------------------------------------------

local queue = {}

function Comms.CanSend()
  if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown then
    local ok, locked = pcall(C_ChatInfo.InChatMessagingLockdown)
    if ok and locked == true then return false end
  end
  if C_RestrictedActions and C_RestrictedActions.IsChatMessagingRestricted then
    local ok, restricted = pcall(C_RestrictedActions.IsChatMessagingRestricted)
    if ok and restricted == true then return false end
  end
  return true
end

local function SendNow(item)
  if item.kind == "BN" then
    CTL:BNSendGameData(item.prio, PREFIX, item.text, "WHISPER", item.target)
  else
    comm:SendCommMessage(PREFIX, item.text, item.dist, item.target, item.prio)
  end
end

function Comms.Drain()
  if #queue == 0 then return end
  if not Comms.CanSend() then
    ns.Debug("comms: messaging locked down, %d queued", #queue)
    return
  end
  local pending = queue
  queue = {}
  local t = mono()
  for _, item in ipairs(pending) do
    if item.ttl and t - item.created > item.ttl then
      ns.Debug("comms: dropped stale %s message", item.kind)
    else
      local ok, err = pcall(SendNow, item)
      if not ok then ns.Debug("comms: send failed: %s", tostring(err)) end
    end
  end
end

local function Enqueue(item)
  item.created = mono()
  if #queue >= QUEUE_MAX then table.remove(queue, 1) end
  queue[#queue + 1] = item
  Comms.Drain()
end

function Comms.QueueLength() return #queue end

local function SendAddon(text, dist, target, prio, ttl)
  if ns.Spike then ns.Spike.Count("out " .. tostring(dist)) end
  Enqueue({ kind = "ADDON", text = text, dist = dist, target = target, prio = prio or "NORMAL", ttl = ttl })
  return true
end

-- Battle.net game data: single part, at most 255 bytes, unordered. Escape a leading
-- control character the same way AceComm does so receivers can tell parts apart.
local function SendBN(text, gameAccountID, prio, ttl)
  if text:match("^[\001-\009]") then text = "\004" .. text end
  if #text > MAX_BN_BYTES then return false end
  Enqueue({ kind = "BN", text = text, target = gameAccountID, prio = prio or "NORMAL", ttl = ttl })
  return true
end

-- route = { via = "ADDON", dist = "WHISPER"|"PARTY"|..., target = name|nil } or { via = "BN", target = gameAccountID }
local function SendTable(route, tbl, prio, ttl)
  local text = Comms.Encode(tbl)
  if not text then return false end
  if route.via == "BN" then return SendBN(text, route.target, prio, ttl) end
  return SendAddon(text, route.dist, route.target, prio, ttl)
end

local function copyEntry(e)
  return { g = e.g, a = e.a, r = e.r, t = e.t, n = e.n }
end

-- Sends a single entry over Battle.net, shortening the note until it fits. A note-only
-- entry (r = 0) is never shortened to nothing: without its note it would be a tombstone.
local function SendEntryBN(route, entry, prio)
  local e = copyEntry(entry)
  for _ = 1, 8 do
    local text = Comms.Encode({ m = "R", e = e, k = myKey() })
    if text and #text + 1 <= MAX_BN_BYTES then return SendBN(text, route.target, prio) end
    if not e.n or e.n == "" then return false end
    local half = math.floor(#e.n / 2)
    local shorter = ns.Ratings.SanitizeNote(e.n:sub(1, half))
    if not shorter and e.r == 0 then return false end
    e.n = shorter
  end
  return false
end

-- Sends a list of entries as messages of kind m ("D" or "O"), split to fit the route:
-- Battle.net messages are packed up to 255 bytes, addon channels carry DELTA_CHUNK
-- entries each. An entry too big for Battle.net on its own goes out as a shortened R
-- (kind D) or is skipped (kind O, which has nothing to shorten).
local function SendList(route, m, entries, prio)
  if route.via == "BN" then
    local i = 1
    while i <= #entries do
      local chunk, text, j = {}, nil, i
      while j <= #entries do
        chunk[#chunk + 1] = entries[j]
        local attempt = Comms.Encode({ m = m, e = chunk, k = myKey() })
        if attempt and #attempt + 1 <= MAX_BN_BYTES then
          text = attempt
          j = j + 1
        else
          chunk[#chunk] = nil
          break
        end
      end
      if #chunk == 0 then
        if m == "D" then SendEntryBN(route, entries[i], prio) end
        i = i + 1
      else
        SendBN(text, route.target, prio)
        i = j
      end
    end
    return true
  end
  for i = 1, #entries, DELTA_CHUNK do
    local chunk = {}
    for j = i, math.min(i + DELTA_CHUNK - 1, #entries) do chunk[#chunk + 1] = entries[j] end
    SendTable(route, { m = m, e = chunk, k = myKey() }, prio)
  end
  return true
end

local function SendDelta(route, entries, prio)
  if #entries == 0 then
    return SendTable(route, { m = "D", e = {}, k = myKey() }, prio)
  end
  local copies = {}
  for i, e in ipairs(entries) do copies[i] = copyEntry(e) end
  return SendList(route, "D", copies, prio)
end

Comms.MAX_BN_BYTES = MAX_BN_BYTES
Comms.SendAddon = SendAddon
Comms.SendBN = SendBN
Comms.SendTable = SendTable
Comms.SendEntryBN = SendEntryBN
Comms.SendList = SendList
Comms.SendDelta = SendDelta

---------------------------------------------------------------------------
-- Incoming dispatch
---------------------------------------------------------------------------

-- Sync.lua installs the handler: Comms.handler(msg, ctx).
local function Dispatch(msg, ctx)
  if Comms.handler then Comms.handler(msg, ctx) end
end

local function OnAddonMessage(prefix, text, distribution, sender)
  if prefix ~= PREFIX or not ns.db then return end
  text = ns.Readable(text, "string")
  sender = ns.Readable(sender, "string")
  distribution = ns.Readable(distribution, "string")
  if not text or not sender then return end
  local senderKey = ns.Identity.KeyFromSender(sender)
  if not senderKey then return end
  if ns.Spike then
    local self = myKey()
    ns.Spike.SawSender(distribution, sender, self ~= nil and ns.Identity.Matches(senderKey, self))
  end
  -- Chat channels are public: Channel.lua handles them and nothing there reaches Sync.
  if distribution == "CHANNEL" then
    if ns.Channel then ns.Channel.OnAddonMessage(text, sender, senderKey) end
    return
  end
  local me = myKey()
  if me and ns.Identity.Matches(senderKey, me) then return end -- our own group/guild echo
  local msg, err = Comms.Decode(text)
  if not msg then
    ns.Debug("comms: undecodable message from %s (%s)", sender, tostring(err))
    return
  end
  Dispatch(msg, { via = "ADDON", distribution = distribution, sender = sender, senderKey = senderKey })
end

local function OnBNMessage(prefix, text, _, gameAccountID)
  if prefix ~= PREFIX or not ns.db then return end
  text = ns.Readable(text, "string")
  gameAccountID = ns.Readable(gameAccountID, "number")
  if not text or not gameAccountID then return end
  if text:sub(1, 1) == "\004" then
    text = text:sub(2)
  elseif text:match("^[\001-\003]") then
    return -- multipart markers are never valid over Battle.net
  end
  local msg, err = Comms.Decode(text)
  if not msg then
    ns.Debug("comms: undecodable Battle.net message from #%d (%s)", gameAccountID, tostring(err))
    return
  end
  Dispatch(msg, { via = "BN", sender = gameAccountID })
end

local drainPending = false
local function ScheduleDrain()
  if drainPending then return end
  drainPending = true
  local function run()
    drainPending = false
    Comms.Drain()
  end
  if C_Timer and C_Timer.After then C_Timer.After(1, run) else run() end
end

ns.OnInit(function()
  if not available then
    ns.Print("Sharing disabled: a required library failed to load.")
    return
  end
  comm:RegisterComm(PREFIX, OnAddonMessage)
  if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
    pcall(C_ChatInfo.RegisterAddonMessagePrefix, PREFIX)
  end
  ns.RegisterEvent("BN_CHAT_MSG_ADDON", OnBNMessage)
  ns.RegisterEvent("ADDON_RESTRICTION_STATE_CHANGED", function()
    ScheduleDrain()
    ns.Fire("RESTRICTIONS_CHANGED")
  end)
  ns.RegisterEvent("PLAYER_REGEN_ENABLED", function()
    ScheduleDrain()
    ns.Fire("RESTRICTIONS_CHANGED")
  end)
  if C_Timer and C_Timer.NewTicker then
    C_Timer.NewTicker(30, function()
      Comms.Drain()
      if ns.Trust and ns.Trust.PrunePeers then ns.Trust.PrunePeers() end
    end)
  end
end)

-- Exposed for tests. Sync.lua adds MergeEntries, HandleMessage and peers.
Comms._internal = {
  OnAddonMessage = OnAddonMessage,
  OnBNMessage = OnBNMessage,
  queue = function() return queue end,
  SendDelta = SendDelta,
  SendEntryBN = SendEntryBN,
  MAX_BN_BYTES = MAX_BN_BYTES,
}
