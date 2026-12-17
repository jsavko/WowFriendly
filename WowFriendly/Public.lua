-- WowFriendly: the Everyone circle's store. Pure Lua with no WoW API.
--
-- db.public[target][author] = { r = 2|1|-1|-2, t = authorTime, rt = heardTime, via = friend|nil }
--   Public ratings carry a level and a time, never a note. The author is always the
--   character the game server named as the sender (heard first-hand, via = nil), or a
--   rating one of our friends heard first-hand and passed on (via = that friend).
--   rt is when we last heard this version: hearing the same rating again refreshes it,
--   an entry not heard for EXPIRY seconds is dropped, and the caps evict the oldest rt.
--   A clear (r = 0) deletes the entry; there are no tombstones here.
-- db.ignored[author] = true: raters the player muted. Nothing of theirs is stored.
local _, ns = ...

local Public = {}
ns.Public = Public

Public.MAX_PER_AUTHOR = 300
Public.MAX_TOTAL = 5000
Public.EXPIRY = 180 * 86400
Public.MAX_FUTURE = 86400
Public.MAX_LEVEL = 2

-- Time source; tests override this.
Public.now = function()
  if GetServerTime then return GetServerTime() end
  return os.time()
end

local function same(a, b)
  if a == b then return true end
  if ns.Identity and ns.Identity.Matches then return ns.Identity.Matches(a, b) end
  return false
end

local function isLevel(r)
  return type(r) == "number" and r == math.floor(r) and r ~= 0
    and r >= -Public.MAX_LEVEL and r <= Public.MAX_LEVEL
end

local function isTime(t)
  return type(t) == "number" and t == math.floor(t) and t > 0 and t ~= math.huge
end

-- True when the player muted this rater (by the same name, or by first name alone).
function Public.IsIgnored(db, author)
  local ignored = db.ignored
  if type(ignored) ~= "table" or type(author) ~= "string" then return false end
  if ignored[author] then return true end
  for name, on in pairs(ignored) do
    if on and same(name, author) then return true end
  end
  return false
end

-- Stores one public rating. entry = { r, t } (anything else on it, a note included, is
-- dropped); via = the friend who relayed it, nil when heard from the author.
-- Returns "added", "updated", "removed" or "skipped" (plus a reason when skipped).
function Public.Merge(db, target, author, entry, via)
  if type(target) ~= "string" or type(author) ~= "string" then return "skipped", "bad name" end
  if type(entry) ~= "table" then return "skipped", "not a table" end
  local r, t = entry.r, entry.t
  if r ~= 0 and not isLevel(r) then return "skipped", "bad rating" end
  if not isTime(t) then return "skipped", "bad time" end
  local tnow = Public.now()
  if t > tnow + Public.MAX_FUTURE then return "skipped", "time in future" end
  if Public.IsIgnored(db, author) then return "skipped", "ignored" end
  if type(via) ~= "string" then via = nil end

  db.public = db.public or {}
  local authors = db.public[target]
  local existing = authors and authors[author] or nil

  if r == 0 then
    if not existing or t < existing.t then return "skipped", "nothing to clear" end
    authors[author] = nil
    if next(authors) == nil then db.public[target] = nil end
    return "removed"
  end

  if existing then
    if t < existing.t then return "skipped", "older" end
    if t == existing.t then
      if r == existing.r then
        -- The same rating heard again: keep it alive, and prefer the first-hand copy.
        existing.rt = tnow
        if not via then existing.via = nil end
        return "skipped", "same"
      end
      if r < existing.r then return "skipped", "older" end -- same rule as Ratings.Wins
    end
  end
  if not authors then
    authors = {}
    db.public[target] = authors
  end
  authors[author] = { r = r, t = t, rt = tnow, via = via }
  return existing and "updated" or "added"
end

-- author -> entry for a target, or nil.
function Public.Get(db, target)
  return db.public and db.public[target] or nil
end

-- Number of entries, and number of players that have at least one.
function Public.Count(db)
  local entries, players = 0, 0
  for _, authors in pairs(db.public or {}) do
    local n = 0
    for _ in pairs(authors) do n = n + 1 end
    if n > 0 then players = players + 1 end
    entries = entries + n
  end
  return entries, players
end

-- Sorted list of players with at least one public rating.
function Public.AllTargets(db)
  local list = {}
  for target, authors in pairs(db.public or {}) do
    if next(authors) ~= nil then list[#list + 1] = target end
  end
  table.sort(list)
  return list
end

-- Forgets everything in the Everyone circle. Returns the number of entries dropped.
function Public.Drop(db)
  local n = Public.Count(db)
  db.public = {}
  return n
end

-- Removes every rating by one author (used when the player ignores them).
function Public.RemoveAuthor(db, author)
  local removed = 0
  for target, authors in pairs(db.public or {}) do
    for name in pairs(authors) do
      if same(name, author) then
        authors[name] = nil
        removed = removed + 1
      end
    end
    if next(authors) == nil then db.public[target] = nil end
  end
  return removed
end

-- Ratings heard from their author (not relayed) and stored at or after time t, as
-- { g, a, r, t }, oldest first. This is what a friend may be told.
function Public.FirstHandSince(db, t)
  t = t or 0
  local list = {}
  for target, authors in pairs(db.public or {}) do
    for author, e in pairs(authors) do
      if not e.via and (e.rt or e.t) >= t then
        list[#list + 1] = { g = target, a = author, r = e.r, t = e.t, _rt = e.rt or e.t }
      end
    end
  end
  table.sort(list, function(a, b)
    if a._rt ~= b._rt then return a._rt < b._rt end
    if a.g ~= b.g then return a.g < b.g end
    return a.a < b.a
  end)
  for _, e in ipairs(list) do e._rt = nil end
  return list
end

-- Applies the expiry and both caps. Returns the number of entries removed.
function Public.Enforce(db)
  db.public = db.public or {}
  local cutoff = Public.now() - Public.EXPIRY
  local removed = 0
  local all, byAuthor = {}, {}
  for target, authors in pairs(db.public) do
    for author, e in pairs(authors) do
      if type(e) ~= "table" or (e.rt or e.t or 0) < cutoff then
        authors[author] = nil
        removed = removed + 1
      else
        local item = { target = target, author = author, rt = e.rt or e.t }
        all[#all + 1] = item
        local list = byAuthor[author]
        if not list then
          list = {}
          byAuthor[author] = list
        end
        list[#list + 1] = item
      end
    end
  end

  local function oldestFirst(a, b)
    if a.rt ~= b.rt then return a.rt < b.rt end
    if a.target ~= b.target then return a.target < b.target end
    return a.author < b.author
  end
  local function evict(item)
    local authors = db.public[item.target]
    if authors and authors[item.author] then
      authors[item.author] = nil
      item.gone = true
      removed = removed + 1
    end
  end

  for _, list in pairs(byAuthor) do
    if #list > Public.MAX_PER_AUTHOR then
      table.sort(list, oldestFirst)
      for i = 1, #list - Public.MAX_PER_AUTHOR do evict(list[i]) end
    end
  end

  local live = {}
  for _, item in ipairs(all) do
    if not item.gone then live[#live + 1] = item end
  end
  if #live > Public.MAX_TOTAL then
    table.sort(live, oldestFirst)
    for i = 1, #live - Public.MAX_TOTAL do evict(live[i]) end
  end

  for target, authors in pairs(db.public) do
    if next(authors) == nil then db.public[target] = nil end
  end
  return removed
end
