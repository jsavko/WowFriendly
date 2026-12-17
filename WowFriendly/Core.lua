-- WowFriendly: core namespace, saved variables, events and shared helpers.
local ADDON_NAME, ns = ...

ns.name = ADDON_NAME
ns.DB_VERSION = 2
ns.PROTOCOL_VERSION = 1
ns.PREFIX = "WOWFRIENDLY"
ns.MEDIA = "Interface\\AddOns\\" .. ADDON_NAME .. "\\Media\\"
ns.COLOR = "|cff5fd3ff"
ns.SMILE_ICON = "|T" .. ns.MEDIA .. "smile:14:14|t"
ns.FROWN_ICON = "|T" .. ns.MEDIA .. "frown:14:14|t"

-- Rating levels in display order (best first), and the wording used for each.
-- A level renders as the smile or frown icon repeated once per point.
ns.LEVELS = { 2, 1, -1, -2 }
ns.LEVEL_INFO = {
  [2] = { label = "very friendly" },
  [1] = { label = "friendly" },
  [-1] = { label = "jerk" },
  [-2] = { label = "big jerk" },
}

do
  local getMeta = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
  local ok, version = pcall(function() return getMeta and getMeta(ADDON_NAME, "Version") end)
  ns.version = (ok and version) or "dev"
end

ns.defaults = {
  showOnTooltip = true,
  showAuthors = true,
  showNotes = true,
  -- The four circles. Each is reciprocal: on means you send to it and listen to it.
  shareFriends = true,     -- Battle.net friends and /wf trust characters (ratings, notes, relays)
  shareGuild = false,      -- guild members: your own ratings and notes, theirs in return
  shareGroup = false,      -- the group you are in: levels only, whispered between addon users
  shareEveryone = false,   -- anyone you group with who also opted in: levels only, named
  -- Which kinds of friend count for the Friends circle.
  syncBattleNet = true,
  syncTrusted = true,
  groupAlerts = true,      -- one chat line when a group member has a frown in any circle
  promptAfterGroup = true, -- offer the "Rate your group" panel when a group ends
  distrustFrowned = false, -- hide guild / group / everyone ratings from raters you frowned at
  firstRunShown = false,   -- the sharing panel has been shown once
  debug = false,
}

-- Memory only, wiped when the group ends: what group members told us about each other.
-- ns.session.group[target][author] = { r, t }
ns.session = { group = {} }

---------------------------------------------------------------------------
-- Secret-value guards (Midnight / Forever hide many values in instances)
---------------------------------------------------------------------------

function ns.IsSecret(value)
  if issecretvalue and issecretvalue(value) then return true end
  return false
end

-- Returns value only when it is a non-secret value of the expected type.
function ns.Readable(value, expectedType)
  if ns.IsSecret(value) then return nil end
  if expectedType and type(value) ~= expectedType then return nil end
  return value
end

-- Calls fn(...) in a pcall and returns its first result if it is readable and of the expected type.
function ns.SafeCall(expectedType, fn, ...)
  if type(fn) ~= "function" then return nil end
  local ok, value = pcall(fn, ...)
  if not ok then return nil end
  return ns.Readable(value, expectedType)
end

---------------------------------------------------------------------------
-- Output
---------------------------------------------------------------------------

local function chatFrame()
  return SELECTED_CHAT_FRAME or DEFAULT_CHAT_FRAME
end

function ns.Print(fmt, ...)
  local msg = fmt
  if select("#", ...) > 0 then
    local ok, formatted = pcall(string.format, tostring(fmt), ...)
    msg = ok and formatted or tostring(fmt)
  end
  local frame = chatFrame()
  if frame and frame.AddMessage then
    frame:AddMessage(ns.COLOR .. "WowFriendly:|r " .. tostring(msg))
  elseif print then
    print("WowFriendly: " .. tostring(msg))
  end
end

function ns.Debug(fmt, ...)
  if not (ns.db and ns.db.settings and ns.db.settings.debug) then return end
  local msg = fmt
  if select("#", ...) > 0 then
    local ok, formatted = pcall(string.format, tostring(fmt), ...)
    msg = ok and formatted or tostring(fmt)
  end
  local frame = chatFrame()
  if frame and frame.AddMessage then
    frame:AddMessage("|cff888888WF debug:|r " .. tostring(msg))
  end
end

---------------------------------------------------------------------------
-- Event dispatch and module lifecycle
---------------------------------------------------------------------------

ns.events = {}
local initCallbacks, loginCallbacks = {}, {}
local listeners = {}

-- Internal message bus (not WoW events): ns.On("RATING_CHANGED", fn); ns.Fire("RATING_CHANGED", key)
function ns.On(message, fn)
  listeners[message] = listeners[message] or {}
  table.insert(listeners[message], fn)
end

function ns.Fire(message, ...)
  local list = listeners[message]
  if not list then return end
  for _, fn in ipairs(list) do
    local ok, err = pcall(fn, ...)
    if not ok then ns.Debug("listener error for %s: %s", message, tostring(err)) end
  end
end

-- Runs once the saved variables are ready (inside ADDON_LOADED for this addon).
function ns.OnInit(fn)
  if ns.db then fn() else table.insert(initCallbacks, fn) end
end

-- Runs on PLAYER_LOGIN (player identity and most APIs are available).
function ns.OnLogin(fn)
  if ns.loggedIn then fn() else table.insert(loginCallbacks, fn) end
end

local frame = CreateFrame("Frame", ADDON_NAME .. "EventFrame")
ns.frame = frame

local function eventIsValid(event)
  if C_EventUtils and C_EventUtils.IsEventValid then
    local ok, valid = pcall(C_EventUtils.IsEventValid, event)
    if ok then return valid end
  end
  return true
end

-- Registers a WoW event; silently skips events the client does not have.
function ns.RegisterEvent(event, fn)
  if fn then ns.events[event] = fn end
  if not eventIsValid(event) then
    ns.Debug("event %s not available on this client", event)
    return false
  end
  local ok = pcall(frame.RegisterEvent, frame, event)
  if not ok then ns.Debug("could not register %s", event) end
  return ok
end

function ns.UnregisterEvent(event)
  pcall(frame.UnregisterEvent, frame, event)
end

frame:SetScript("OnEvent", function(_, event, ...)
  local handler = ns.events[event]
  if handler then
    local ok, err = pcall(handler, ...)
    if not ok then
      ns.Debug("error in %s handler: %s", event, tostring(err))
    end
  end
end)

local function initDB()
  WowFriendlyDB = WowFriendlyDB or {}
  local db = WowFriendlyDB
  db.version = db.version or ns.DB_VERSION
  db.ratings = db.ratings or {}
  db.friends = db.friends or {}
  db.peers = db.peers or {}
  db.public = db.public or {}
  db.encounters = db.encounters or {}
  db.ignored = db.ignored or {}
  db.settings = db.settings or {}
  for k, v in pairs(ns.defaults) do
    if db.settings[k] == nil then db.settings[k] = v end
  end
  db.version = ns.DB_VERSION
  ns.db = db
  -- Version 2: every stored rating names the circle it came through. Entries from
  -- version 1 get "self" (ours) or "friend" (only friends fed the pool that far; guild
  -- entries cannot be told apart any more). Needs our own name, which may not be
  -- readable before PLAYER_LOGIN.
  if not ns.AssignSources() then ns.OnLogin(ns.AssignSources) end
  if ns.Public then ns.Public.Enforce(db) end
end

function ns.AssignSources()
  if not ns.db then return false end
  local me = ns.Identity and ns.Identity.SelfKey()
  if not me then return false end
  ns.Ratings.AssignSources(ns.db, function(author) return author == me end)
  return true
end

ns.RegisterEvent("ADDON_LOADED", function(name)
  if name ~= ADDON_NAME then return end
  ns.UnregisterEvent("ADDON_LOADED")
  initDB()
  for _, fn in ipairs(initCallbacks) do
    local ok, err = pcall(fn)
    if not ok then ns.Print("init error: %s", tostring(err)) end
  end
  initCallbacks = {}
end)

ns.RegisterEvent("PLAYER_LOGIN", function()
  ns.loggedIn = true
  for _, fn in ipairs(loginCallbacks) do
    local ok, err = pcall(fn)
    if not ok then ns.Print("login error: %s", tostring(err)) end
  end
  loginCallbacks = {}
end)

---------------------------------------------------------------------------
-- Rating actions (glue between commands/menu/bindings, the store and comms)
---------------------------------------------------------------------------

local function now()
  if GetServerTime then return GetServerTime() end
  return time()
end
ns.Now = now

-- One smile per positive point, one frown per negative point; empty for 0 or nil.
function ns.IconFor(value)
  if type(value) ~= "number" or value == 0 then return "" end
  local icon = value > 0 and ns.SMILE_ICON or ns.FROWN_ICON
  local max = (ns.Ratings and ns.Ratings.MAX_LEVEL) or 2
  return string.rep(icon, math.min(math.abs(value), max))
end

-- "<icons> <label>" for a level, e.g. two smiles followed by "very friendly".
function ns.LevelText(value)
  local info = ns.LEVEL_INFO[value]
  if not info then return ns.IconFor(value) end
  return ns.IconFor(value) .. " " .. info.label
end

-- Summary of an aggregate in level order, skipping empty buckets:
-- "<smile><smile> 2<sep><smile> 1<sep><frown> 1<sep><frown><frown> 2<sep>1 note"
-- Notes without a rating are counted last ("1 note" / "2 notes").
function ns.SummaryText(agg, sep)
  local parts = {}
  local counts = agg and agg.counts or {}
  for _, level in ipairs(ns.LEVELS) do
    local n = counts[level] or 0
    if n > 0 then parts[#parts + 1] = ns.IconFor(level) .. " " .. n end
  end
  local notes = agg and agg.notes or 0
  if notes > 0 then parts[#parts + 1] = notes .. (notes == 1 and " note" or " notes") end
  return table.concat(parts, sep or "  ")
end

-- value: 2, 1, -1, -2 (a rating) or 0 (clear: removes rating and note together).
-- note: optional string; nil keeps the existing note, including one written before rating.
function ns.Rate(key, value, note)
  if not ns.db then return false end
  if value ~= 0 and not ns.Ratings.IsLevel(value) then
    ns.Print("Ratings go from two frowns (-2) to two smiles (2).")
    return false
  end
  local me = ns.Identity.SelfKey()
  if not me then
    ns.Print("Your character name is not available yet; try again in a moment.")
    return false
  end
  if not ns.Identity.IsValidKey(key) then
    ns.Print("That is not a valid player name.")
    return false
  end
  if ns.Identity.Matches(key, me) then
    ns.Print("You cannot rate yourself.")
    return false
  end

  local entry
  if value == 0 then
    local existing = ns.Ratings.GetByAuthor(ns.db, key, me)
    if not ns.Ratings.IsLive(existing) then
      ns.Print("You have no rating for %s.", key)
      return false
    end
    local noteOnly = existing.r == 0
    entry = ns.Ratings.Clear(ns.db, key, me, now())
    ns.Print(noteOnly and "Cleared your note for %s." or "Cleared your rating for %s.", key)
  else
    if note == nil then
      local existing = ns.Ratings.GetByAuthor(ns.db, key, me)
      if existing then note = existing.n end
    end
    entry = ns.Ratings.Set(ns.db, key, me, value, note, now())
    local what = ns.LevelText(value)
    if entry.n then
      ns.Print("Rated %s as %s: \"%s\"", key, what, entry.n)
    else
      ns.Print("Rated %s as %s.", key, what)
    end
  end

  if ns.Comms and ns.Comms.Broadcast then ns.Comms.Broadcast(key, me, entry) end
  if ns.Meet and ns.Meet.OnMyRatingChanged then ns.Meet.OnMyRatingChanged(key, entry) end
  if ns.Channel then ns.Channel.OnMyRatingChanged(key, entry) end
  ns.Fire("RATING_CHANGED", key)
  return true
end

-- Sets, replaces or (with an empty note) removes your note. No rating is needed: a note
-- for an unrated player is stored as a note-only entry and shared like a rating.
function ns.SetNote(key, note)
  if not ns.db then return false end
  local me = ns.Identity.SelfKey()
  if not me then return false end
  if not ns.Identity.IsValidKey(key) then
    ns.Print("That is not a valid player name.")
    return false
  end
  if ns.Identity.Matches(key, me) then
    ns.Print("You cannot write a note about yourself.")
    return false
  end
  local existing = ns.Ratings.GetByAuthor(ns.db, key, me)
  if existing and ns.Ratings.IsLevel(existing.r) then
    return ns.Rate(key, existing.r, note or "")
  end
  local clean = ns.Ratings.SanitizeNote(note)
  if not clean then
    -- Emptying the note of a note-only entry removes the entry.
    if ns.Ratings.IsLive(existing) then return ns.Rate(key, 0) end
    ns.Print("No note for %s.", key)
    return false
  end
  local entry = ns.Ratings.SetNote(ns.db, key, me, clean, now())
  ns.Print("Noted %s: \"%s\"", key, entry.n)
  if ns.Comms and ns.Comms.Broadcast then ns.Comms.Broadcast(key, me, entry) end
  if ns.Meet and ns.Meet.OnMyRatingChanged then ns.Meet.OnMyRatingChanged(key, entry) end
  ns.Fire("RATING_CHANGED", key)
  return true
end

-- Everything known about a player, by circle (see Reputation.lua).
-- frowned: optional result of ns.Reputation.FrownedBy, when asking about many players.
function ns.ReputationFor(key, frowned)
  if not ns.db then return nil end
  return ns.Reputation.For(ns.db, ns.session, key, {
    me = ns.Identity.SelfKey(),
    distrustFrowned = ns.db.settings.distrustFrowned,
    frowned = frowned,
  })
end

-- The names of everyone but the player who frowned, worst first within each circle,
-- closest circle first: "Jaina Proudmoore, Thrall Doomhammer +2". Empty when nobody did.
function ns.FrownAuthorsText(rep, max)
  max = max or 3
  local names, total = {}, 0
  for _, circle in ipairs(rep and rep.list or {}) do
    if circle.name ~= "you" then
      for _, e in ipairs(circle.frowns) do
        total = total + 1
        if #names < max then names[#names + 1] = e.author end
      end
    end
  end
  if total == 0 then return "" end
  local text = table.concat(names, ", ")
  if total > #names then text = text .. " +" .. (total - #names) end
  return text
end

-- "Grouped with you 3 times, last 1 Dec (The Nexus)", or nil.
function ns.EncounterText(enc)
  if type(enc) ~= "table" or type(enc.n) ~= "number" or enc.n < 1 then return nil end
  local text = string.format("Grouped with you %s", enc.n == 1 and "once" or (enc.n .. " times"))
  if type(enc.last) == "number" and date then
    text = text .. string.format(", last %d %s", tonumber(date("%d", enc.last)), date("%b", enc.last))
  end
  if type(enc.where) == "string" and enc.where ~= "" then text = text .. " (" .. enc.where .. ")" end
  return text
end

-- "<icons> Author: "note"" for one entry of a circle; note-only entries have no icon.
function ns.EntryText(e, withNote)
  local text = e.r == 0 and e.author or (ns.IconFor(e.r) .. " " .. e.author)
  if e.via then text = text .. " (via " .. e.via .. ")" end
  if withNote and e.n then text = text .. ": \"" .. e.n .. "\"" end
  return text
end

-- Describes a player's ratings in chat: every circle, every author named, frowns first.
function ns.Who(key)
  if not ns.db then return end
  local rep = ns.ReputationFor(key)
  local met = ns.EncounterText(rep.encounters)
  if rep.empty then
    ns.Print("No ratings for %s.", key)
    if met then ns.Print("  " .. met) end
    return
  end
  ns.Print("%s: %s", key, ns.SummaryText(rep, "  "))
  for _, circle in ipairs(rep.list) do
    ns.Print("%s  %s", circle.label, ns.SummaryText(circle, "  "))
    for _, e in ipairs(ns.Reputation.Ordered(circle)) do
      local line = "  " .. ns.EntryText(e, true)
      line = line .. "  |cff888888" .. (date and date("%Y-%m-%d", e.t) or tostring(e.t)) .. "|r"
      ns.Print(line)
    end
  end
  if met then ns.Print(met) end
end

-- Mutes or unmutes a rater. Muting drops what they said from the Everyone circle and
-- from the current group, and hides their guild ratings.
function ns.SetIgnored(key, ignored)
  if not ns.db then return false end
  if ignored then
    local me = ns.Identity.SelfKey()
    if me and ns.Identity.Matches(key, me) then
      ns.Print("You cannot ignore yourself.")
      return false
    end
    ns.db.ignored[key] = true
    local dropped = ns.Public.RemoveAuthor(ns.db, key)
    for target, authors in pairs(ns.session.group) do
      for author in pairs(authors) do
        if ns.Identity.Matches(author, key) then
          authors[author] = nil
          dropped = dropped + 1
        end
      end
      if next(authors) == nil then ns.session.group[target] = nil end
    end
    ns.Print("Ignoring ratings from %s (%d dropped).", key, dropped)
  else
    local found = false
    for name in pairs(ns.db.ignored) do
      if ns.Identity.Matches(name, key) then
        ns.db.ignored[name] = nil
        found = true
      end
    end
    if not found then
      ns.Print("%s was not ignored.", key)
      return false
    end
    ns.Print("No longer ignoring ratings from %s.", key)
  end
  ns.Fire("RATING_CHANGED")
  return true
end

function ns.IsIgnored(key)
  return ns.db ~= nil and ns.Public.IsIgnored(ns.db, key)
end
