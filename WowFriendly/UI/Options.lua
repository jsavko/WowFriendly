-- WowFriendly: settings panel (Settings API, 11.0 signature).
local _, ns = ...
ns.UI = ns.UI or {}

local Options = {}
ns.UI.Options = Options

local category

local function circle(name)
  return function(value)
    if ns.Sync and ns.Sync.OnCircleChanged then ns.Sync.OnCircleChanged(name, value) end
  end
end

local SECTIONS = {
  {
    header = "Tooltip",
    items = {
      { key = "showOnTooltip", name = "Show ratings on player tooltips", tooltip = "Add WowFriendly lines to the tooltip of players anyone in your circles has rated." },
      { key = "showAuthors", name = "Show who gave each rating", tooltip = "List friends and guild members under their row. Whoever gave a frown is always named, also with this off." },
      { key = "showNotes", name = "Show notes", tooltip = "Include notes on the tooltip." },
    },
  },
  {
    -- One row per circle. Each is reciprocal: on means you send to it and listen to it.
    header = "Sharing",
    items = {
      { key = "shareFriends", name = "Friends", onChange = circle("friends"),
        tooltip = "Sent: your ratings and notes, and what your friends told you. To: Battle.net friends and characters you added with /wf trust, when they run WowFriendly. You receive the same from them. On by default." },
      { key = "shareGuild", name = "Guild", onChange = circle("guild"),
        tooltip = "Sent: your own ratings and notes, nothing your friends told you. To: guild members who run WowFriendly and turned this on. You receive their own ratings and notes." },
      { key = "shareGroup", name = "My group", onChange = circle("group"),
        tooltip = "Sent: your ratings of the other members of the group you are in, level only, no notes. To: group members who run WowFriendly and turned this on, by whisper, never to the player a rating is about. Forgotten when the group ends." },
      { key = "shareEveryone", name = "Everyone", onChange = circle("everyone"),
        tooltip = "Sent: your ratings of anyone, level only, no notes, under your character's name. To: players you group with who also turned this on, and through them to their friends. Named means public: anyone running the addon can see who gave each rating, including the player you rated. Turning this off deletes the public ratings you collected." },
    },
  },
  {
    header = "Groups",
    items = {
      { key = "groupAlerts", name = "Warn about group members with a frown", tooltip = "Print one chat line per group member when any circle has a frown for them, naming the friends and guild members who gave it." },
      { key = "promptAfterGroup", name = "Offer to rate my group afterwards", tooltip = "When a group that lasted ten minutes or finished something ends, open the Rate your group panel for the members you have not rated. /wf group opens it any time." },
      { key = "distrustFrowned", name = "Hide ratings from players I gave a frown", tooltip = "Leave raters you rated with a frown out of the Guild, Group and Everyone rows. Friends are never hidden. To mute one rater, use Ignore this player's ratings in their right-click menu." },
    },
  },
  {
    header = "Advanced",
    items = {
      { key = "syncBattleNet", name = "Battle.net friends count as Friends", tooltip = "With Friends on: exchange ratings with Battle.net friends who run WowFriendly, including the other faction." },
      { key = "syncTrusted", name = "Trusted characters count as Friends", tooltip = "With Friends on: exchange ratings with characters added via /wf trust." },
      { key = "debug", name = "Debug output in chat", tooltip = "Print sync details to the chat frame." },
    },
  },
}

local function AddHeader(text)
  if not (SettingsPanel and SettingsPanel.GetLayout and CreateSettingsListSectionHeaderInitializer) then return end
  pcall(function()
    local layout = SettingsPanel:GetLayout(category)
    layout:AddInitializer(CreateSettingsListSectionHeaderInitializer(text))
  end)
end

local function Register()
  if not (Settings and Settings.RegisterVerticalLayoutCategory and Settings.RegisterAddOnSetting
    and Settings.CreateCheckbox and Settings.RegisterAddOnCategory and Settings.VarType) then
    ns.Debug("options: Settings API not available; use /wf commands")
    return
  end
  category = Settings.RegisterVerticalLayoutCategory("WowFriendly")
  for _, section in ipairs(SECTIONS) do
    AddHeader(section.header)
    for _, def in ipairs(section.items) do
      local variable = "WOWFRIENDLY_" .. def.key:upper()
      local setting = Settings.RegisterAddOnSetting(category, variable, def.key, ns.db.settings,
        Settings.VarType.Boolean, def.name, ns.defaults[def.key])
      if def.onChange and setting.SetValueChangedCallback then
        setting:SetValueChangedCallback(function(_, value) def.onChange(value) end)
      end
      Settings.CreateCheckbox(category, setting, def.tooltip)
    end
  end
  Settings.RegisterAddOnCategory(category)
end

function Options.Open()
  if category and Settings and Settings.OpenToCategory then
    local id = category.GetID and category:GetID() or category
    Settings.OpenToCategory(id)
  else
    ns.Print("Settings panel unavailable. Toggle options with /wf commands or edit WowFriendlyDB.settings.")
  end
end

ns.OnInit(function()
  local ok, err = pcall(Register)
  if not ok then ns.Debug("options: %s", tostring(err)) end
end)
