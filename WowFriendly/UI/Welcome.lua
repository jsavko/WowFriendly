-- WowFriendly: the first-run panel. Shown once (settings.firstRunShown), it asks which
-- circles to share with. The same switches are in the settings panel and behind
-- /wf friends|guild|group|everyone on|off.
local _, ns = ...
ns.UI = ns.UI or {}

local Welcome = {}
ns.UI.Welcome = Welcome

Welcome.ROWS = {
  { circle = "friends", key = "shareFriends", name = "Friends",
    text = "Battle.net friends and characters you /wf trust. You exchange ratings and notes, and pass on what your friends said." },
  { circle = "guild", key = "shareGuild", name = "Guild",
    text = "Guild members get your own ratings and notes, and you get theirs. Nothing your friends told you is passed on." },
  { circle = "group", key = "shareGroup", name = "My group",
    text = "In a group, you and the other addon users whisper each other your ratings of the other members. No notes, never to the player rated, forgotten when the group ends." },
  { circle = "everyone", key = "shareEveryone", name = "Everyone",
    text = "Your ratings, without notes, go to anyone you group with who also ticked this. They are named: anyone with the addon, including the player you rated, can see that you gave them." },
}

local frame

local function Build()
  frame = CreateFrame("Frame", "WowFriendlyWelcomeFrame", UIParent, "BasicFrameTemplateWithInset")
  frame:SetSize(520, 400)
  frame:SetPoint("CENTER")
  frame:SetMovable(true)
  frame:EnableMouse(true)
  frame:SetClampedToScreen(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
  frame:SetFrameStrata("DIALOG")
  frame:Hide()
  if frame.TitleText then frame.TitleText:SetText("WowFriendly - who do you share with?") end

  local intro = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  intro:SetPoint("TOPLEFT", 18, -34)
  intro:SetPoint("TOPRIGHT", -18, -34)
  intro:SetJustifyH("LEFT")
  intro:SetText("WowFriendly shows what the people you trust say about a player, closest voice first. Each circle below is a two-way street: ticked means you send to it and listen to it. Everything stays inside the game; there is no server.")

  frame.checks = {}
  local y = -84
  for _, row in ipairs(Welcome.ROWS) do
    local check = CreateFrame("CheckButton", nil, frame, "UICheckButtonTemplate")
    check:SetSize(26, 26)
    check:SetPoint("TOPLEFT", 16, y)
    check:SetScript("OnClick", function(self)
      local on = self:GetChecked() and true or false
      if ns.Sync then ns.Sync.SetCircle(row.circle, on) end
    end)
    frame.checks[row.key] = check

    local name = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    name:SetPoint("TOPLEFT", 48, y - 5)
    name:SetText(row.name)

    local text = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    text:SetPoint("TOPLEFT", 48, y - 22)
    text:SetPoint("TOPRIGHT", -18, y - 22)
    text:SetJustifyH("LEFT")
    text:SetJustifyV("TOP")
    text:SetHeight(40)
    text:SetText(row.text)
    y = y - 68
  end

  local done = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
  done:SetSize(110, 24)
  done:SetPoint("BOTTOMRIGHT", -14, 12)
  done:SetText(OKAY or "Okay")
  done:SetScript("OnClick", function() frame:Hide() end)

  local hint = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  hint:SetPoint("BOTTOMLEFT", 18, 18)
  hint:SetText("Change this any time: /wf config, or /wf welcome")
end

-- Returns true when the panel is on screen.
function Welcome.Show()
  if not ns.db or not CreateFrame or not UIParent then return false end
  if not frame then
    local ok, err = pcall(Build)
    if not ok then
      ns.Debug("welcome: could not build the panel: %s", tostring(err))
      if frame then frame:Hide() end
      frame = nil
      return false
    end
  end
  for key, check in pairs(frame.checks) do
    check:SetChecked(ns.db.settings[key] and true or false)
  end
  frame:Show()
  return true
end

local function FirstRun()
  if not ns.db or ns.db.settings.firstRunShown then return end
  ns.db.settings.firstRunShown = true
  if Welcome.Show() then return end
  -- No panel on this client: say it in chat instead.
  ns.Print("New: sharing circles. Friends is on; Guild, My group and Everyone are off until you turn them on.")
  ns.Print("  /wf guild on, /wf group on, /wf everyone on (each explains itself; /wf status shows all four).")
end

ns.OnLogin(function()
  if C_Timer and C_Timer.After then C_Timer.After(4, FirstRun) else FirstRun() end
end)
