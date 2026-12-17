-- WowFriendly: unit tooltip lines.
--
--   WowFriendly
--   You        <smile>  "great tank, patient"
--   Friends    <smile><smile> 1   <frown> 1
--      <frown> Jaina Proudmoore: "ninja looted the sword"
--      <smile><smile> Uther Lightbringer
--   Guild      <frown> 2
--   Group      <frown><frown> 1   hold Shift for names
--   Everyone   <smile> 4   <frown><frown> 7   hold Shift for names
--   Grouped with you 3 times, last 1 Dec (The Nexus)
--
-- Five circles, closest first, each only when it has something. No blended score.
-- Frowns are always named: in Friends and Guild every frown is listed by name with its
-- note, worst first, and is never cut by the line limit, which only shortens the smiles.
local _, ns = ...

local MAX_AUTHOR_LINES = 5  -- lines under a Friends or Guild row; frowns do not count against it
local MAX_SHIFT_FROWNS = 15 -- frown names under a Group or Everyone row while Shift is held
local INDENT = "   "
local HINT = "|cff888888hold Shift for names|r"

local function ShiftDown()
  return IsShiftKeyDown ~= nil and ns.SafeCall("boolean", IsShiftKeyDown) == true
end

local function Line(tooltip, text, grey)
  if grey then
    tooltip:AddLine(text, 0.6, 0.6, 0.6, true)
  else
    tooltip:AddLine(text, 0.9, 0.9, 0.9, true)
  end
end

-- Lists a circle's authors under its row: every frown first (up to frownCap when given),
-- then the other entries up to `budget` lines, then one line counting what was left out.
local function ListAuthors(tooltip, circle, withNotes, budget, frownCap)
  local frowns = circle.frowns
  local shownFrowns = frownCap and math.min(#frowns, frownCap) or #frowns
  for i = 1, shownFrowns do
    Line(tooltip, INDENT .. ns.EntryText(frowns[i], withNotes))
  end
  if shownFrowns < #frowns then
    Line(tooltip, string.format("%s... and %d more frowns", INDENT, #frowns - shownFrowns), true)
  end
  local rest = {}
  for _, e in ipairs(circle.entries) do
    -- A note-only entry has nothing to show once notes are hidden.
    if e.r > 0 or (e.r == 0 and withNotes) then rest[#rest + 1] = e end
  end
  local hiddenNotes = false
  for i, e in ipairs(rest) do
    if i <= budget then
      Line(tooltip, INDENT .. ns.EntryText(e, withNotes))
    elseif e.r == 0 then
      hiddenNotes = true
    end
  end
  if #rest > budget then
    Line(tooltip, string.format("%s... and %d more%s", INDENT, #rest - budget, hiddenNotes and "" or " smiles"), true)
  end
end

local function AddCircle(tooltip, circle, settings, shift)
  local label = circle.label .. "  "
  local showNotes = settings.showNotes

  if circle.name == "you" then
    local e = circle.entries[1]
    local text = label
    if e.r ~= 0 then
      text = text .. ns.IconFor(e.r)
      if showNotes and e.n then text = text .. "  \"" .. e.n .. "\"" end
    elseif showNotes then
      text = text .. "\"" .. e.n .. "\""
    else
      text = text .. "1 note"
    end
    Line(tooltip, text)
    return
  end

  local head = label .. ns.SummaryText(circle, "   ")

  if circle.name == "friends" or circle.name == "guild" then
    local only = #circle.entries == 1 and circle.entries[1] or nil
    if only and (settings.showAuthors or only.r < 0) and (only.r ~= 0 or showNotes) then
      -- A single voice fits on the row itself; the count already shows its level.
      local who = only.author
      if showNotes and only.n then who = who .. ": \"" .. only.n .. "\"" end
      Line(tooltip, head .. INDENT .. who)
    elseif settings.showAuthors then
      Line(tooltip, head)
      ListAuthors(tooltip, circle, showNotes, math.max(0, MAX_AUTHOR_LINES - #circle.frowns))
    else
      -- Authors are hidden, but whoever frowned is still named.
      Line(tooltip, head)
      ListAuthors(tooltip, circle, showNotes, 0, nil)
      if #circle.frowns == 0 and showNotes and circle.newest and circle.newest.n then
        Line(tooltip, INDENT .. "\"" .. circle.newest.n .. "\"")
      end
    end
    return
  end

  -- Group and Everyone: counts, and the names while Shift is held (frowns first).
  if shift then
    Line(tooltip, head)
    ListAuthors(tooltip, circle, false, MAX_AUTHOR_LINES, MAX_SHIFT_FROWNS)
  else
    Line(tooltip, head .. INDENT .. HINT)
  end
end

local function AddLines(tooltip, key)
  local settings = ns.db.settings
  local rep = ns.ReputationFor(key)
  if not rep then return end
  local met = ns.EncounterText(rep.encounters)
  if rep.empty and not met then return end

  tooltip:AddLine("WowFriendly", 0.37, 0.83, 1)
  local shift = ShiftDown()
  for _, circle in ipairs(rep.list) do
    AddCircle(tooltip, circle, settings, shift)
  end
  if met then Line(tooltip, met, true) end

  if tooltip.Show then tooltip:Show() end
end

-- Finds the unit token the tooltip is showing, guarding every value against secrets.
local function ResolveUnit(tooltip, data)
  local unit
  if tooltip and tooltip.GetUnit then
    local ok, _, token = pcall(tooltip.GetUnit, tooltip)
    if ok then unit = ns.Readable(token, "string") end
  end
  if not unit and data and not ns.IsSecret(data) and type(data) == "table" then
    local guid = ns.Readable(data.guid, "string")
    if guid and UnitTokenFromGUID then
      unit = ns.SafeCall("string", UnitTokenFromGUID, guid)
    end
  end
  return unit
end

local function OnUnitTooltip(tooltip, data)
  if not ns.db or not ns.db.settings.showOnTooltip then return end
  if ns.IsSecret(tooltip) or type(tooltip) ~= "table" or not tooltip.AddLine then return end
  local unit = ResolveUnit(tooltip, data)
  if not unit then return end
  local key = ns.Identity.KeyForUnit(unit)
  if not key then return end
  local me = ns.Identity.SelfKey()
  if me and ns.Identity.Matches(key, me) then return end
  AddLines(tooltip, key)
end

ns.OnInit(function()
  if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall
    and Enum and Enum.TooltipDataType and Enum.TooltipDataType.Unit then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Unit, OnUnitTooltip)
    ns.Debug("tooltip: using TooltipDataProcessor")
  elseif GameTooltip and GameTooltip.HookScript then
    GameTooltip:HookScript("OnTooltipSetUnit", function(tt) OnUnitTooltip(tt, nil) end)
    ns.Debug("tooltip: using OnTooltipSetUnit hook")
  end
end)

ns.Tooltip = { AddLines = AddLines, OnUnitTooltip = OnUnitTooltip }
