-- WowFriendly: the "Rate your group" panel. One row per group member: name, what your
-- circles say about them, four rating buttons and a note button. /wf group opens it for
-- the current group (or the last one); it also opens by itself after a group ends, for
-- the members you have not rated, once combat and the messaging lockdown are over.
local _, ns = ...
ns.UI = ns.UI or {}

local Group = {}
ns.UI.Group = Group

local ROW_HEIGHT = 26
local MAX_ROWS = 40
local FRAME_WIDTH = 640
local COL_NAME, COL_NAME_WIDTH = 8, 150
local COL_SUMMARY = 164
local BUTTON_WIDTH, BUTTON_GAP = 42, 2
local NOTE_WIDTH = 50

local frame, content, scroll, emptyText
local rows = {}
local members = {}
local pendingPrompt -- members to offer once the client is out of combat and lockdown

local function GetRow(i)
  if rows[i] then return rows[i] end
  local row = CreateFrame("Frame", nil, content)
  row:SetHeight(ROW_HEIGHT)
  row:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_HEIGHT)
  row:SetPoint("TOPRIGHT", 0, -(i - 1) * ROW_HEIGHT)

  row.bg = row:CreateTexture(nil, "BACKGROUND")
  row.bg:SetAllPoints()
  row.bg:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.05 or 0)

  row.name = CreateFrame("Button", nil, row)
  row.name:SetPoint("LEFT", COL_NAME, 0)
  row.name:SetSize(COL_NAME_WIDTH, ROW_HEIGHT)
  row.name.text = row.name:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  row.name.text:SetAllPoints()
  row.name.text:SetJustifyH("LEFT")
  row.name:SetScript("OnClick", function() if row.key then ns.Who(row.key) end end)
  row.name:SetScript("OnEnter", function(self)
    if not row.key or not GameTooltip then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine(row.key)
    ns.Tooltip.AddLines(GameTooltip, row.key)
    GameTooltip:Show()
  end)
  row.name:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)

  -- Right to left: note button, then the four levels (two smiles leftmost).
  row.note = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
  row.note:SetSize(NOTE_WIDTH, 20)
  row.note:SetPoint("RIGHT", -4, 0)
  row.note:SetText("Note")
  row.note:SetScript("OnClick", function() if row.key then ns.PromptNote(row.key) end end)

  row.levels = {}
  local levels = ns.LEVELS
  for index = #levels, 1, -1 do
    local level = levels[index]
    local b = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    b:SetSize(BUTTON_WIDTH, 20)
    local fromRight = #levels - index
    b:SetPoint("RIGHT", -(4 + NOTE_WIDTH + 6 + fromRight * (BUTTON_WIDTH + BUTTON_GAP)), 0)
    b:SetText(ns.IconFor(level))
    b:SetScript("OnClick", function()
      if not row.key then return end
      -- Clicking the level you already gave takes the rating back.
      if row.mine == level then ns.Rate(row.key, 0) else ns.Rate(row.key, level) end
    end)
    row.levels[level] = b
  end

  row.summary = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.summary:SetPoint("LEFT", COL_SUMMARY, 0)
  row.summary:SetPoint("RIGHT", row.levels[levels[1]], "LEFT", -6, 0)
  row.summary:SetJustifyH("LEFT")
  row.summary:SetWordWrap(false)

  rows[i] = row
  return row
end

local function Build()
  frame = CreateFrame("Frame", "WowFriendlyGroupFrame", UIParent, "BasicFrameTemplateWithInset")
  frame:SetSize(FRAME_WIDTH, 260)
  frame:SetPoint("CENTER")
  frame:SetMovable(true)
  frame:EnableMouse(true)
  frame:SetClampedToScreen(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
  frame:SetFrameStrata("DIALOG")
  frame:Hide()
  if UISpecialFrames then table.insert(UISpecialFrames, frame:GetName()) end

  local hint = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  hint:SetPoint("TOPLEFT", 16, -32)
  hint:SetText("Click a face to rate, click it again to take it back. Click a name for the details in chat.")

  scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", 12, -50)
  scroll:SetPoint("BOTTOMRIGHT", -32, 12)

  content = CreateFrame("Frame", nil, scroll)
  content:SetSize(FRAME_WIDTH - 44, 1)
  scroll:SetScrollChild(content)

  emptyText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  emptyText:SetPoint("CENTER")
  emptyText:SetText("Nobody to rate.")
end

function Group.Refresh()
  if not frame or not frame:IsShown() or not ns.db then return end
  local me = ns.Identity.SelfKey()
  local frowned = ns.db.settings.distrustFrowned and ns.Reputation.FrownedBy(ns.db, me) or nil
  local shown = 0
  for _, key in ipairs(members) do
    if shown >= MAX_ROWS then break end
    shown = shown + 1
    local row = GetRow(shown)
    row.key = key
    row.name.text:SetText(key)
    local rep = ns.ReputationFor(key, frowned)
    local summary = ns.SummaryText(rep, " ")
    local frowners = ns.FrownAuthorsText(rep, 2)
    if frowners ~= "" then summary = summary .. "  |cffff7070" .. frowners .. "|r" end
    if summary == "" then
      summary = "|cff888888" .. (ns.EncounterText(rep.encounters) or "nothing known") .. "|r"
    end
    row.summary:SetText(summary)
    local mine = me and ns.Ratings.GetByAuthor(ns.db, key, me)
    row.mine = mine and ns.Ratings.IsLevel(mine.r) and mine.r or nil
    for level, b in pairs(row.levels) do
      if row.mine == level then b:LockHighlight() else b:UnlockHighlight() end
    end
    row.note:SetText(mine and mine.n and "Note *" or "Note")
    row:Show()
  end
  for i = shown + 1, #rows do rows[i]:Hide() end
  content:SetHeight(math.max(1, shown * ROW_HEIGHT))
  frame:SetHeight(math.min(440, math.max(140, 70 + shown * ROW_HEIGHT)))
  if shown == 0 then emptyText:Show() else emptyText:Hide() end
end

-- Opens the panel for the given members (default: the current group, else the last
-- one). Returns true when it is on screen.
function Group.Show(list, title)
  if not ns.db or not CreateFrame or not UIParent then return false end
  if not list then
    list = ns.Trust.RosterList()
    if #list == 0 then
      list = ns.lastGroup or {}
      title = title or "WowFriendly - your last group"
    end
  end
  if #list == 0 then return false end
  if not frame then
    local ok, err = pcall(Build)
    if not ok then
      ns.Debug("group panel: could not build: %s", tostring(err))
      if frame then frame:Hide() end
      frame = nil
      return false
    end
  end
  members = list
  if frame.TitleText then frame.TitleText:SetText(title or "WowFriendly - your group") end
  frame:Show()
  local ok, err = pcall(Group.Refresh)
  if not ok then
    ns.Debug("group panel: %s", tostring(err))
    frame:Hide()
    return false
  end
  return true
end

function Group.Hide()
  if frame then frame:Hide() end
end

-- Exposed for tests.
Group._rows = function() return rows end

-- The members of a finished group the player has not given a rating.
function Group.Unrated(list)
  local me = ns.Identity.SelfKey()
  local out = {}
  for _, key in ipairs(list or {}) do
    local mine = me and ns.Ratings.GetByAuthor(ns.db, key, me)
    if not (mine and ns.Ratings.IsLevel(mine.r)) then out[#out + 1] = key end
  end
  return out
end

local function Busy()
  if InCombatLockdown and ns.SafeCall("boolean", InCombatLockdown) then return true end
  if ns.Comms and ns.Comms.CanSend and not ns.Comms.CanSend() then return true end
  return false
end

local function TryPrompt()
  if not pendingPrompt or not ns.db then return end
  if not ns.db.settings.promptAfterGroup then
    pendingPrompt = nil
    return
  end
  if Busy() then return end -- RESTRICTIONS_CHANGED brings us back
  local list = Group.Unrated(pendingPrompt)
  pendingPrompt = nil
  if #list == 0 then return end
  if not Group.Show(list, "WowFriendly - rate your group") then
    ns.Print("Your group ended. /wf group lists its members so you can rate them.")
  end
end

ns.OnInit(function()
  ns.On("RATING_CHANGED", function() Group.Refresh() end)
  ns.On("GROUP_FINISHED", function(list, recorded)
    if not recorded or not ns.db.settings.promptAfterGroup then return end
    pendingPrompt = list
    if C_Timer and C_Timer.After then C_Timer.After(2, TryPrompt) else TryPrompt() end
  end)
  ns.On("RESTRICTIONS_CHANGED", function()
    if pendingPrompt and C_Timer and C_Timer.After then C_Timer.After(2, TryPrompt) end
  end)
end)
