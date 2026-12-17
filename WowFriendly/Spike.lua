-- WowFriendly: /wf spike, a self-test for the things the design assumes about this
-- client and that the offline tests cannot know. One character is enough: it whispers
-- an addon message to itself ("First Last", the only form Forever delivers) and listens
-- for its own echo on the party and on a chat channel. Results are printed and saved in
-- WowFriendlyDB.spike. A few facts are also noted passively while playing (the shape of
-- sender names, whether group names were readable, which completion events fired).
local _, ns = ...

local Spike = {}
ns.Spike = Spike

local PREFIX = "WFSPIKE"
local WAIT = 6 -- seconds to wait for echoes

local function store()
  if not ns.db then return nil end
  ns.db.spike = ns.db.spike or {}
  return ns.db.spike
end

-- "first-realm", "first surname-realm", "first", "first surname" or "other".
function Spike.Shape(sender)
  if type(sender) ~= "string" then return "other" end
  local base, realm = sender:match("^(.-)%-([^%-%s]+)$")
  local name = base or sender
  local words = 0
  for _ in name:gmatch("%S+") do words = words + 1 end
  local shape = words == 1 and "first" or (words == 2 and "first surname" or "other")
  if realm and shape ~= "other" then shape = shape .. "-realm" end
  return shape
end

-- Passive: the shape of sender names per distribution, from real traffic. `own` marks
-- our own message coming back, so echoes can be told from what other players sent.
function Spike.SawSender(distribution, sender, own)
  local s = store()
  if not s or type(distribution) ~= "string" then return end
  s.senders = s.senders or {}
  local shape = Spike.Shape(sender)
  local seen = s.senders[distribution] or {}
  seen[shape] = (seen[shape] or 0) + 1
  s.senders[distribution] = seen
  Spike.Count("in " .. distribution .. (own and " own echo" or " from others"))
end

-- Passive: counts one thing that happened, by name ("out WHISPER O", "in PARTY H group").
-- Names only, never who or what about.
function Spike.Count(what)
  local s = store()
  if not s or type(what) ~= "string" then return end
  s.traffic = s.traffic or {}
  s.traffic[what] = (s.traffic[what] or 0) + 1
end

-- Trial and otherwise restricted accounts cannot use every chat feature.
local function AccountFlags()
  local flags = {}
  for _, name in ipairs({ "IsTrialAccount", "IsRestrictedAccount", "IsVeteranTrialAccount" }) do
    local fn = _G[name]
    if type(fn) == "function" then
      local ok, value = pcall(fn)
      flags[name] = ok and tostring(ns.Readable(value)) or "error"
    else
      flags[name] = "no such function"
    end
  end
  return flags
end

-- Passive: were group members' names readable, inside and outside instances?
function Spike.SawRoster(complete)
  local s = store()
  if not s then return end
  local inInstance = false
  if IsInInstance then
    local ok, value = pcall(IsInInstance)
    inInstance = ok and ns.Readable(value, "boolean") == true
  end
  local inCombat = InCombatLockdown ~= nil and ns.SafeCall("boolean", InCombatLockdown) == true
  local key = (inInstance and "instance" or "world") .. (inCombat and "-combat" or "") .. (complete and ":readable" or ":secret")
  s.roster = s.roster or {}
  s.roster[key] = (s.roster[key] or 0) + 1
end

-- Passive: which completion events this client fires.
function Spike.SawEvent(event)
  local s = store()
  if not s then return end
  s.events = s.events or {}
  s.events[event] = (s.events[event] or 0) + 1
end

local running

local function send(tag, chatType, target)
  local sender = C_ChatInfo and C_ChatInfo.SendAddonMessage
  if not sender then
    running.sent[tag] = "no C_ChatInfo.SendAddonMessage"
    return
  end
  local ok, result = pcall(sender, PREFIX, tag, chatType, target)
  running.sent[tag] = ok and tostring(result) or ("error: " .. tostring(result))
end

-- Always listening for the spike prefix: our own echoes belong to a running test, and a
-- spike message from another player is counted, so one side can run /wf spike and the
-- other side's saved file shows what got through.
local function OnSpikeMessage(prefix, text, channel, sender)
  if ns.Readable(prefix, "string") ~= PREFIX then return end
  text, sender, channel = ns.Readable(text, "string"), ns.Readable(sender, "string"), ns.Readable(channel, "string")
  if not text then return end
  local me = ns.Identity.SelfKey()
  local senderKey = sender and ns.Identity.KeyFromSender(sender) or nil
  if me and senderKey and ns.Identity.SameName(senderKey, me) then
    if running and not running.got[text] then
      running.got[text] = { sender = sender, shape = Spike.Shape(sender), channel = channel or "?" }
    end
    return
  end
  Spike.Count(string.format("spike %s on %s from others", text, channel or "?"))
end

ns.OnInit(function()
  if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then pcall(C_ChatInfo.RegisterAddonMessagePrefix, PREFIX) end
  ns.RegisterEvent("CHAT_MSG_ADDON", OnSpikeMessage)
end)

local function finish()
  local run = running
  running = nil
  if not run then return end
  if run.joinedChannel and LeaveChannelByName and not (ns.db.settings.shareEveryone) then
    pcall(LeaveChannelByName, ns.Channel and ns.Channel.NAME or "WowFriendlyEveryone")
  end
  run.sentAt = nil
  store().run = run
  ns.Print("Spike results (saved; /reload writes them to disk):")
  ns.Print("  name: UnitFullName = %s, %s; realm = %s", tostring(run.name), tostring(run.second), tostring(run.realm))
  ns.Print("  account: trial = %s, restricted = %s", tostring(run.account.IsTrialAccount), tostring(run.account.IsRestrictedAccount))
  local order = { "w:full", "group", "channel" }
  for _, tag in ipairs(order) do
    if run.sent[tag] then
      local got = run.got[tag]
      ns.Print("  %s: sent (%s), %s", tag, run.sent[tag],
        got and string.format("received from \"%s\" [%s] on %s", got.sender, got.shape, got.channel) or "NOT received")
    elseif run.skipped[tag] then
      ns.Print("  %s: skipped (%s)", tag, run.skipped[tag])
    end
  end
  if run.sent["w:party"] then
    ns.Print("  w:party: whispered %d group member(s) (%s); their /wf spike data shows whether it arrived", run.partyWhispers, run.sent["w:party"])
  end
end

-- Runs the self-test. Returns false when it cannot start.
function Spike.Run()
  if not ns.db then return false end
  if running then
    ns.Print("The spike is already running.")
    return false
  end
  if not (C_ChatInfo and C_ChatInfo.SendAddonMessage and C_Timer and C_Timer.After) then
    ns.Print("This client lacks C_ChatInfo.SendAddonMessage or C_Timer; cannot run the spike.")
    return false
  end
  local okName, name, second = pcall(UnitFullName, "player")
  name = okName and ns.Readable(name, "string") or nil
  second = okName and ns.Readable(second, "string") or nil
  local realm = GetNormalizedRealmName and ns.SafeCall("string", GetNormalizedRealmName) or nil
  if not name then
    ns.Print("Your character name is not readable right now; try again outside an instance.")
    return false
  end
  running = { time = ns.Now(), build = GetBuildInfo and select(4, GetBuildInfo()) or nil,
    name = name, second = second, realm = realm, account = AccountFlags(), sent = {}, got = {}, skipped = {} }

  ns.Print("Running the spike: whispering myself and listening for my own echo (%d seconds)...", WAIT)
  if second and second ~= "" and not ns.Identity.IsRealmName(second) then
    send("w:full", "WHISPER", name .. " " .. second)
  else
    running.skipped["w:full"] = "no surname returned"
  end

  if IsInGroup and ns.SafeCall("boolean", IsInGroup) then
    local inRaid = IsInRaid and ns.SafeCall("boolean", IsInRaid)
    send("group", inRaid and "RAID" or "PARTY")
    -- The question the Group circle rests on: does an addon whisper reach a group
    -- member who is not a friend? Their client counts it when it arrives.
    local n = 0
    for _, key in ipairs(ns.Trust.RosterList()) do
      if n < 4 and ns.Identity.HasSurname(key) then
        n = n + 1
        send("w:party", "WHISPER", key)
      end
    end
    if n > 0 then running.partyWhispers = n end
  else
    running.skipped["group"] = "not in a group; run it again in any party to learn the PARTY sender form"
  end

  local channelName = ns.Channel and ns.Channel.NAME or "WowFriendlyEveryone"
  if JoinTemporaryChannel and GetChannelName then
    local function channelId()
      local ok, id = pcall(GetChannelName, channelName)
      id = ok and ns.Readable(id, "number") or nil
      return id and id > 0 and id or nil
    end
    if not channelId() then
      pcall(JoinTemporaryChannel, channelName)
      running.joinedChannel = true
    end
    C_Timer.After(2, function()
      if not running then return end
      local id = channelId()
      if id then send("channel", "CHANNEL", id) else running.skipped["channel"] = "could not join " .. channelName end
    end)
  else
    running.skipped["channel"] = "no JoinTemporaryChannel on this client"
  end
  C_Timer.After(WAIT, finish)
  return true
end
