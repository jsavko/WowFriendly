-- WowFriendly: what the people you trust say about a player, closest voice first.
-- Pure Lua with no WoW API.
--
-- Five circles, always in this order: you, friends, guild, group, everyone. There is no
-- blended score. An author appears once, in the closest circle they reached us through.
-- Raters the player ignores (and, with distrustFrowned, raters the player gave a frown)
-- are left out of guild, group and everyone; friends are never hidden.
local _, ns = ...

local Reputation = {}
ns.Reputation = Reputation

Reputation.CIRCLES = { "you", "friends", "guild", "group", "everyone" }
Reputation.LABELS = { you = "You", friends = "Friends", guild = "Guild", group = "Group", everyone = "Everyone" }

local MAX_LEVEL = 2

local function same(a, b)
  if a == b then return true end
  if ns.Identity and ns.Identity.Matches then return ns.Identity.Matches(a, b) end
  return false
end

local function isLevel(r)
  return type(r) == "number" and r == math.floor(r) and r ~= 0 and r >= -MAX_LEVEL and r <= MAX_LEVEL
end

local function newCircle(name)
  local counts = {}
  for level = -MAX_LEVEL, MAX_LEVEL do
    if level ~= 0 then counts[level] = 0 end
  end
  return { name = name, label = Reputation.LABELS[name], counts = counts, notes = 0, entries = {}, frowns = {} }
end

local function add(circle, author, r, t, n, via)
  if isLevel(r) then
    circle.counts[r] = circle.counts[r] + 1
  elseif r == 0 and n ~= nil then
    circle.notes = circle.notes + 1
  else
    return false
  end
  local item = { author = author, r = r, t = t or 0, n = n, via = via, circle = circle.name }
  circle.entries[#circle.entries + 1] = item
  if r < 0 then circle.frowns[#circle.frowns + 1] = item end
  return true
end

local function newestFirst(a, b)
  if a.t ~= b.t then return a.t > b.t end
  return a.author < b.author
end

-- Worst first (two frowns before one frown), then newest first.
local function worstFirst(a, b)
  if a.r ~= b.r then return a.r < b.r end
  return newestFirst(a, b)
end

local function isIgnored(db, author)
  if ns.Public and ns.Public.IsIgnored then return ns.Public.IsIgnored(db, author) end
  return type(db.ignored) == "table" and db.ignored[author] == true
end

-- Names the player (me) currently rates with a frown.
function Reputation.FrownedBy(db, me)
  local list = {}
  if not me then return list end
  for target, authors in pairs(db.ratings or {}) do
    local e = authors[me]
    if e and isLevel(e.r) and e.r < 0 then list[#list + 1] = target end
  end
  return list
end

-- opts: me (the player's key), distrustFrowned (boolean), frowned (optional: the result
-- of Reputation.FrownedBy, to save recomputing it when asking about many players).
-- Returns { circles = { you, friends, guild, group, everyone } (nil when empty),
--           list = the non-empty circles in order, empty = boolean,
--           counts, notes (totals over every circle), newest (the newest entry of any
--           circle), encounters = db.encounters[key] or nil }.
-- Each circle has name, label, counts (per level), notes (note-only entries),
-- entries (newest first) and frowns (worst first, then newest).
function Reputation.For(db, session, key, opts)
  opts = opts or {}
  local me = opts.me
  local hidden = opts.distrustFrowned and (opts.frowned or Reputation.FrownedBy(db, me)) or nil

  local function isHidden(author)
    if isIgnored(db, author) then return true end
    if hidden then
      for _, name in ipairs(hidden) do
        if same(name, author) then return true end
      end
    end
    return false
  end

  local placedExact, placedList = {}, {}
  local function isPlaced(author)
    if placedExact[author] then return true end
    for _, name in ipairs(placedList) do
      if same(name, author) then return true end
    end
    return false
  end
  local function place(author)
    placedExact[author] = true
    placedList[#placedList + 1] = author
  end

  local circles = {}
  for _, name in ipairs(Reputation.CIRCLES) do circles[name] = newCircle(name) end

  -- You, friends and guild live in db.ratings; src says which circle told us.
  local authors = db.ratings and db.ratings[key]
  if authors then
    for author, e in pairs(authors) do
      if type(e) == "table" then
        local src = e.src
        local circle
        if (me and author == me) or src == "self" then
          circle = circles.you
        elseif src == "guild" then
          circle = (not isHidden(author)) and circles.guild or nil
        else
          circle = circles.friends
        end
        -- A tombstone still claims the author: a cleared rating must not resurface
        -- from a wider circle that has not heard the clear yet.
        place(author)
        if circle then add(circle, author, e.r, e.t, e.n) end
      end
    end
  end

  local groupAuthors = session and session.group and session.group[key]
  if groupAuthors then
    local fresh = {}
    for author, e in pairs(groupAuthors) do
      if type(e) == "table" and not isPlaced(author) and not isHidden(author) then
        if add(circles.group, author, e.r, e.t) then fresh[#fresh + 1] = author end
      end
    end
    for _, author in ipairs(fresh) do place(author) end
  end

  local publicAuthors = db.public and db.public[key]
  if publicAuthors then
    for author, e in pairs(publicAuthors) do
      if type(e) == "table" and not isPlaced(author) and not isHidden(author) then
        add(circles.everyone, author, e.r, e.t, nil, e.via)
      end
    end
  end

  local rep = { circles = {}, list = {}, counts = {}, notes = 0 }
  for level = -MAX_LEVEL, MAX_LEVEL do
    if level ~= 0 then rep.counts[level] = 0 end
  end
  for _, name in ipairs(Reputation.CIRCLES) do
    local circle = circles[name]
    if #circle.entries > 0 then
      table.sort(circle.entries, newestFirst)
      table.sort(circle.frowns, worstFirst)
      circle.newest = circle.entries[1]
      rep.circles[name] = circle
      rep.list[#rep.list + 1] = circle
      for level, n in pairs(circle.counts) do rep.counts[level] = rep.counts[level] + n end
      rep.notes = rep.notes + circle.notes
      if not rep.newest or newestFirst(circle.newest, rep.newest) then rep.newest = circle.newest end
    end
  end
  rep.empty = #rep.list == 0
  rep.encounters = db.encounters and db.encounters[key] or nil
  return rep
end

-- True when any circle holds a frown.
function Reputation.HasFrown(rep)
  if type(rep) ~= "table" then return false end
  for _, circle in ipairs(rep.list or {}) do
    if #circle.frowns > 0 then return true end
  end
  return false
end

-- Every entry of a circle in display order: frowns (worst first), then the rest newest first.
function Reputation.Ordered(circle)
  local out = {}
  for _, e in ipairs(circle.frowns) do out[#out + 1] = e end
  for _, e in ipairs(circle.entries) do
    if e.r >= 0 then out[#out + 1] = e end
  end
  return out
end
