-- WowFriendly: window listing every player any circle has rated, or that you grouped with.
-- The circle button narrows it: All, Mine, Friends, Guild, Everyone, Grouped with.
local _, ns = ...
ns.UI = ns.UI or {}

local List = {}
ns.UI.List = List

local ROW_HEIGHT = 22
local MAX_AUTHORS = 3
local FRAME_WIDTH = 690
-- Column x offsets inside a row. The ratings column holds up to four buckets with
-- double icons (two smiles 2, one smile 1, one frown 1, two frowns 2).
local COL_ICONS, COL_ICONS_WIDTH = 4, 150
local COL_NAME, COL_NAME_WIDTH = 158, 160
local COL_INFO = 324
local COL_DATE_RIGHT, COL_DATE_WIDTH = -60, 76
local COL_CLEAR_WIDTH = 52
local SCROLL_LEFT, SCROLL_RIGHT = 12, -32

local MAX_ROWS = 300 -- rows are real frames; past this the count line asks for a filter

-- The circle filter cycles through these. `circle` names a Reputation circle that must
-- have something; "met" lists the players in db.encounters.
local MODES = {
  { label = "All" },
  { label = "Mine", circle = "you" },
  { label = "Friends", circle = "friends" },
  { label = "Guild", circle = "guild" },
  { label = "Everyone", circle = "everyone" },
  { label = "Grouped with", met = true },
}
local CHIP = { you = "me", friends = "friend", guild = "guild", group = "group", everyone = "all" }

local frame, scroll, content, filterBox, countText, modeButton
local rows = {}
local mode = 1

local function GetRow(i)
  if rows[i] then return rows[i] end
  local row = CreateFrame("Frame", nil, content)
  row:SetHeight(ROW_HEIGHT)
  row:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_HEIGHT)
  row:SetPoint("TOPRIGHT", 0, -(i - 1) * ROW_HEIGHT)

  row.bg = row:CreateTexture(nil, "BACKGROUND")
  row.bg:SetAllPoints()
  row.bg:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.05 or 0)

  row.icons = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  row.icons:SetPoint("LEFT", COL_ICONS, 0)
  row.icons:SetWidth(COL_ICONS_WIDTH)
  row.icons:SetJustifyH("LEFT")

  row.name = CreateFrame("Button", nil, row)
  row.name:SetPoint("LEFT", COL_NAME, 0)
  row.name:SetSize(COL_NAME_WIDTH, ROW_HEIGHT)
  row.name.text = row.name:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  row.name.text:SetAllPoints()
  row.name.text:SetJustifyH("LEFT")
  row.name:SetScript("OnClick", function() if row.key then ns.Who(row.key) end end)

  row.info = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.info:SetPoint("LEFT", COL_INFO, 0)
  row.info:SetPoint("RIGHT", COL_DATE_RIGHT - COL_DATE_WIDTH - 4, 0)
  row.info:SetJustifyH("LEFT")
  row.info:SetWordWrap(false)

  row.date = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  row.date:SetPoint("RIGHT", COL_DATE_RIGHT, 0)
  row.date:SetWidth(COL_DATE_WIDTH)
  row.date:SetJustifyH("RIGHT")

  row.clear = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
  row.clear:SetSize(COL_CLEAR_WIDTH, 18)
  row.clear:SetPoint("RIGHT", -4, 0)
  row.clear:SetText("Clear")
  row.clear:SetScript("OnClick", function() if row.key then ns.Rate(row.key, 0) end end)

  row:SetScript("OnEnter", function(self)
    if not self.key or not GameTooltip then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine(self.key)
    ns.Tooltip.AddLines(GameTooltip, self.key)
    GameTooltip:Show()
  end)
  row:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)

  rows[i] = row
  return row
end

local function Build()
  frame = CreateFrame("Frame", "WowFriendlyListFrame", UIParent, "BasicFrameTemplateWithInset")
  frame:SetSize(FRAME_WIDTH, 440)
  frame:SetPoint("CENTER")
  frame:SetMovable(true)
  frame:EnableMouse(true)
  frame:SetClampedToScreen(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
  frame:SetFrameStrata("DIALOG")
  frame:Hide()
  if frame.TitleText then frame.TitleText:SetText("WowFriendly - players") end
  if UISpecialFrames then table.insert(UISpecialFrames, frame:GetName()) end

  local filterLabel = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  filterLabel:SetPoint("TOPLEFT", 16, -36)
  filterLabel:SetText("Filter")

  filterBox = CreateFrame("EditBox", nil, frame, "InputBoxTemplate")
  filterBox:SetSize(200, 20)
  filterBox:SetPoint("LEFT", filterLabel, "RIGHT", 12, 0)
  filterBox:SetAutoFocus(false)
  filterBox:SetScript("OnTextChanged", function() List.Refresh() end)
  filterBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

  modeButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
  modeButton:SetSize(150, 22)
  modeButton:SetPoint("LEFT", filterBox, "RIGHT", 14, 0)
  modeButton:SetText("Circle: " .. MODES[mode].label)
  modeButton:SetScript("OnClick", function(self)
    mode = mode % #MODES + 1
    self:SetText("Circle: " .. MODES[mode].label)
    List.Refresh()
  end)

  countText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  countText:SetPoint("TOPRIGHT", -16, -40)

  -- One header per column, anchored at the same offsets the rows use.
  local function Header(text, point, x)
    local h = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    h:SetPoint(point, x, -66)
    h:SetText(text)
    return h
  end
  Header("Ratings", "TOPLEFT", SCROLL_LEFT + COL_ICONS + 4)
  Header("Player", "TOPLEFT", SCROLL_LEFT + COL_NAME)
  Header("Who said what (frowns first)", "TOPLEFT", SCROLL_LEFT + COL_INFO)
  Header("Last rated", "TOPRIGHT", SCROLL_RIGHT + COL_DATE_RIGHT)

  scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", SCROLL_LEFT, -82)
  scroll:SetPoint("BOTTOMRIGHT", SCROLL_RIGHT, 44)
  scroll:SetScript("OnSizeChanged", function() List.Refresh() end)

  content = CreateFrame("Frame", nil, scroll)
  content:SetSize(1, 1)
  scroll:SetScrollChild(content)

  local function button(text, anchor, x, onClick)
    local b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    b:SetSize(96, 24)
    b:SetPoint(anchor, x, 12)
    b:SetText(text)
    b:SetScript("OnClick", onClick)
    return b
  end
  button("Export", "BOTTOMLEFT", 14, function() ns.UI.Export.Show("export") end)
  button("Import", "BOTTOMLEFT", 116, function() ns.UI.Export.Show("import") end)
  button("Sync now", "BOTTOMLEFT", 218, function() if ns.Comms then ns.Comms.SyncNow(true) end ns.Print("Sync requested.") end)
  button("Settings", "BOTTOMRIGHT", -14, function() ns.UI.Options.Open() end)
end

local function matches(key, rep, filter)
  if filter == "" then return true end
  if key:lower():find(filter, 1, true) then return true end
  for _, circle in ipairs(rep.list) do
    for _, e in ipairs(circle.entries) do
      if e.author:lower():find(filter, 1, true) then return true end
      if e.n and e.n:lower():find(filter, 1, true) then return true end
    end
  end
  return false
end

-- Every player the list could show: rated in any circle, or grouped with.
local function Candidates()
  local seen, list = {}, {}
  local function take(key)
    if not seen[key] then
      seen[key] = true
      list[#list + 1] = key
    end
  end
  for _, key in ipairs(ns.Ratings.AllTargets(ns.db)) do take(key) end
  for _, key in ipairs(ns.Public.AllTargets(ns.db)) do take(key) end
  for key in pairs(ns.session.group) do take(key) end
  for key in pairs(ns.db.encounters) do take(key) end
  table.sort(list)
  return list
end

-- "<frown><frown>Jaina Proudmoore (friend), <smile>Uther (guild) +3": frowns first.
local function AuthorChips(rep)
  local chips, total = {}, 0
  local function add(e)
    total = total + 1
    if #chips < MAX_AUTHORS then
      chips[#chips + 1] = string.format("%s%s |cff888888(%s)|r", ns.IconFor(e.r), e.author, CHIP[e.circle] or e.circle)
    end
  end
  for _, circle in ipairs(rep.list) do
    for _, e in ipairs(circle.frowns) do add(e) end
  end
  for _, circle in ipairs(rep.list) do
    for _, e in ipairs(circle.entries) do
      if e.r >= 0 then add(e) end
    end
  end
  local text = table.concat(chips, ", ")
  if total > #chips then text = text .. string.format(" +%d", total - #chips) end
  return text
end

function List.Refresh()
  if not frame or not frame:IsShown() or not ns.db then return end
  local filter = (filterBox:GetText() or ""):lower()
  local me = ns.Identity.SelfKey()
  local current = MODES[mode]
  local frowned = ns.db.settings.distrustFrowned and ns.Reputation.FrownedBy(ns.db, me) or nil
  local shown, matched, total = 0, 0, 0
  for _, key in ipairs(Candidates()) do
    local rep = ns.ReputationFor(key, frowned)
    local inMode
    if current.met then
      inMode = rep.encounters ~= nil
    elseif current.circle then
      inMode = rep.circles[current.circle] ~= nil
    else
      inMode = not rep.empty
    end
    if inMode then
      total = total + 1
      if matches(key, rep, filter) then
        matched = matched + 1
        if shown < MAX_ROWS then
          shown = shown + 1
          local row = GetRow(shown)
          row.key = key
          row.icons:SetText(ns.SummaryText(rep, " "))
          row.name.text:SetText(key)
          local info = AuthorChips(rep)
          local newest = rep.newest
          if newest and newest.n then info = info .. "  |cffbbbbbb\"" .. newest.n .. "\"|r" end
          if current.met or rep.empty then
            local met = ns.EncounterText(rep.encounters)
            if met then info = (info ~= "" and (info .. "  ") or "") .. "|cff888888" .. met .. "|r" end
          end
          row.info:SetText(info)
          local stamp = newest and newest.t or (rep.encounters and rep.encounters.last)
          row.date:SetText(stamp and date and date("%Y-%m-%d", stamp) or "")
          local mine = me and ns.Ratings.GetByAuthor(ns.db, key, me)
          if ns.Ratings.IsLive(mine) then row.clear:Show() else row.clear:Hide() end
          row:Show()
        end
      end
    end
  end
  for i = shown + 1, #rows do rows[i]:Hide() end
  local width = scroll:GetWidth()
  content:SetWidth(width and width > 0 and width or (FRAME_WIDTH - SCROLL_LEFT + SCROLL_RIGHT))
  content:SetHeight(math.max(1, shown * ROW_HEIGHT))
  local what = current.met and "players grouped with" or "rated players"
  if shown < matched then
    countText:SetText(string.format("first %d of %d %s, type a filter", shown, matched, what))
  elseif matched == total then
    countText:SetText(string.format("%d %s", total, what))
  else
    countText:SetText(string.format("%d of %d %s", matched, total, what))
  end
end

function List.Show()
  if not ns.db then return end
  if not frame then Build() end
  frame:Show()
  List.Refresh()
end

function List.Hide()
  if frame then frame:Hide() end
end

function List.Toggle()
  if frame and frame:IsShown() then List.Hide() else List.Show() end
end

ns.OnInit(function()
  ns.On("RATING_CHANGED", function() List.Refresh() end)
end)

-- Exposed for tests.
List._rows = function() return rows end
List._modeButton = function() return modeButton end
