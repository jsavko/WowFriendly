-- WowFriendly: who you grouped with.
--
-- db.encounters[key] = { n = times, last = serverTime, where = place|nil }
-- A group counts once it lasted MIN_DURATION seconds or finished something (a boss, a
-- dungeon, a scenario). Members whose names could not be read (names are secret in
-- parts of instances) are simply not recorded. Capped at MAX players, oldest `last` out.
local _, ns = ...

local Encounters = {}
ns.Encounters = Encounters

Encounters.MAX = 500
Encounters.MIN_DURATION = 600

-- Counts one more group with each of the given players. Pure: no WoW API.
function Encounters.Record(db, keys, when, where)
  db.encounters = db.encounters or {}
  local recorded = 0
  for _, key in ipairs(keys) do
    if type(key) == "string" and key ~= "" then
      local e = db.encounters[key] or { n = 0 }
      e.n = (e.n or 0) + 1
      e.last = when
      e.where = (type(where) == "string" and where ~= "") and where or nil
      db.encounters[key] = e
      recorded = recorded + 1
    end
  end
  Encounters.Enforce(db)
  return recorded
end

-- Applies the cap. Returns the number of players forgotten.
function Encounters.Enforce(db)
  local list = {}
  for key, e in pairs(db.encounters or {}) do
    list[#list + 1] = { key = key, last = type(e) == "table" and e.last or 0 }
  end
  local over = #list - Encounters.MAX
  if over <= 0 then return 0 end
  table.sort(list, function(a, b)
    if a.last ~= b.last then return a.last < b.last end
    return a.key < b.key
  end)
  for i = 1, over do db.encounters[list[i].key] = nil end
  return over
end

function Encounters.Get(db, key)
  return db.encounters and db.encounters[key] or nil
end

function Encounters.Count(db)
  local n = 0
  for _ in pairs(db.encounters or {}) do n = n + 1 end
  return n
end

---------------------------------------------------------------------------
-- Tracking the current group
---------------------------------------------------------------------------

local current -- { started = serverTime, seen = { key = true }, completed = bool, where = string|nil }

local function CurrentPlace()
  if GetInstanceInfo then
    local ok, name, instanceType = pcall(GetInstanceInfo)
    if ok then
      name = ns.Readable(name, "string")
      instanceType = ns.Readable(instanceType, "string")
      if name and name ~= "" and instanceType and instanceType ~= "none" then return name end
    end
  end
  return nil
end

local function ZoneName()
  if GetRealZoneText then
    local zone = ns.SafeCall("string", GetRealZoneText)
    if zone and zone ~= "" then return zone end
  end
  return nil
end

local function Track()
  if not ns.Trust.InGroup() then return end
  current = current or { started = ns.Now(), seen = {} }
  for _, key in ipairs(ns.Trust.RosterList()) do current.seen[key] = true end
  current.where = CurrentPlace() or current.where
end

local function MarkCompleted()
  if not current then return end
  current.completed = true
  current.where = CurrentPlace() or current.where
end

-- The group ended: record it when it counted, then announce GROUP_FINISHED(members, recorded).
local function Finish()
  local group = current
  current = nil
  if not group or not ns.db then return end
  local members = {}
  for key in pairs(group.seen) do members[#members + 1] = key end
  table.sort(members)
  if #members == 0 then return end
  local t = ns.Now()
  local recorded = group.completed or (t - group.started >= Encounters.MIN_DURATION)
  if recorded then
    Encounters.Record(ns.db, members, t, group.where or ZoneName())
    ns.Fire("RATING_CHANGED")
  else
    ns.Debug("encounters: group lasted %ds and finished nothing; not recorded", t - group.started)
  end
  ns.lastGroup = members
  ns.Fire("GROUP_FINISHED", members, recorded)
end

-- The members seen so far in the current group (for /wf group).
function Encounters.CurrentMembers()
  local members = {}
  if current then
    for key in pairs(current.seen) do members[#members + 1] = key end
    table.sort(members)
  end
  return members
end

if ns.OnInit then
  ns.OnInit(function()
    ns.On("GROUP_STARTED", Track)
    ns.On("ROSTER_CHANGED", Track)
    ns.On("GROUP_ROSTER", Track)
    ns.On("GROUP_ENDED", Finish)
    -- Which of these exist and fire on Forever is unverified; the ones the client does
    -- not have are skipped by RegisterEvent.
    local function saw(event)
      if ns.Spike then ns.Spike.SawEvent(event) end
    end
    ns.RegisterEvent("ENCOUNTER_END", function(_, _, _, _, success)
      saw("ENCOUNTER_END")
      success = ns.Readable(success)
      if success == 1 or success == true then MarkCompleted() end
    end)
    for _, event in ipairs({ "LFG_COMPLETION_REWARD", "CHALLENGE_MODE_COMPLETED", "SCENARIO_COMPLETED" }) do
      ns.RegisterEvent(event, function()
        saw(event)
        MarkCompleted()
      end)
    end
  end)
end
