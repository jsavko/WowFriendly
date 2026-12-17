-- WowFriendly: rating store. Pure Lua with no WoW API so it can run under plain Lua 5.1.
--
-- db.ratings[target][author] = { r = 2|1|-1|-2|0, t = authorTime, n = note|nil, rt = receivedTime }
--   r  : 2 two smiles, 1 one smile, -1 one frown, -2 two frowns, 0 no rating
--        r = 0 with a note is a note-only entry (live, shown and synced like a rating);
--        r = 0 without a note is the tombstone left by a clear
--   t  : the author's server timestamp for this entry; last-writer-wins per (target, author)
--   n  : optional note, at most MAX_NOTE characters
--   rt : when this client first stored this version (local only, never shipped)
--   src: the closest circle this entry reached us through (local only, never shipped):
--        "self" (written here by the player), "friend" (a Battle.net friend or trusted
--        character told us, their own or relayed) or "guild" (a guild member told us
--        their own). Once set it is only ever raised (guild -> friend -> self), never
--        lowered. Friends are sent "self" and "friend" entries; guild peers are sent
--        "self" entries only. An entry without src is treated as "friend".
local _, ns = ...

local Ratings = {}
ns.Ratings = Ratings

Ratings.MAX_NOTE = 100
Ratings.MAX_FUTURE = 86400 -- entries stamped more than a day in the future are rejected
Ratings.MAX_LEVEL = 2      -- ratings run from -MAX_LEVEL to MAX_LEVEL, skipping 0
Ratings.SRC_RANK = { self = 3, friend = 2, guild = 1 }

-- The higher-ranked of two sources; an unknown or missing source counts as "friend".
local function closerSrc(a, b)
  if not Ratings.SRC_RANK[a] then a = "friend" end
  if not Ratings.SRC_RANK[b] then b = "friend" end
  if Ratings.SRC_RANK[a] >= Ratings.SRC_RANK[b] then return a end
  return b
end

function Ratings.SrcOf(e)
  local src = type(e) == "table" and e.src or nil
  if Ratings.SRC_RANK[src] then return src end
  return "friend"
end

-- True for a live rating value (not a tombstone): 2, 1, -1 or -2.
function Ratings.IsLevel(r)
  return type(r) == "number" and r == math.floor(r) and r ~= 0
    and r >= -Ratings.MAX_LEVEL and r <= Ratings.MAX_LEVEL
end

-- True for an entry that should be shown: a rating, or a note without a rating.
-- False for a tombstone (r = 0 and no note).
function Ratings.IsLive(e)
  if type(e) ~= "table" then return false end
  return Ratings.IsLevel(e.r) or (e.r == 0 and e.n ~= nil)
end

-- Time source; tests override this.
Ratings.now = function()
  if GetServerTime then return GetServerTime() end
  return os.time()
end

local function isInteger(v)
  return type(v) == "number" and v == math.floor(v) and v > 0 and v ~= math.huge
end

-- Cuts a UTF-8 string to at most maxBytes without splitting a multibyte character.
local function utf8Truncate(s, maxBytes)
  if #s <= maxBytes then return s end
  local cut = maxBytes
  while cut > 0 do
    local b = s:byte(cut + 1)
    if not b or b < 0x80 or b >= 0xC0 then break end
    cut = cut - 1
  end
  return s:sub(1, cut)
end

-- Removes UI escape characters and control characters; nil when nothing is left.
function Ratings.SanitizeNote(note)
  if type(note) ~= "string" then return nil end
  note = note:gsub("|", ""):gsub("%c", " ")
  note = note:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  if note == "" then return nil end
  note = utf8Truncate(note, Ratings.MAX_NOTE)
  note = note:gsub("%s+$", "")
  if note == "" then return nil end
  return note
end

-- Validates an entry from any source; returns ok, cleanEntryOrReason.
function Ratings.ValidateEntry(entry)
  if type(entry) ~= "table" then return false, "not a table" end
  local r, t = entry.r, entry.t
  if r ~= 0 and not Ratings.IsLevel(r) then return false, "bad rating" end
  if not isInteger(t) then return false, "bad time" end
  if t > Ratings.now() + Ratings.MAX_FUTURE then return false, "time in future" end
  if entry.n ~= nil and type(entry.n) ~= "string" then return false, "bad note" end
  -- r = 0 keeps its note: that is a note-only entry. Without one it is a tombstone.
  return true, { r = r, t = t, n = Ratings.SanitizeNote(entry.n) }
end

-- Deterministic ordering for equal timestamps so every peer picks the same winner.
-- Returns true when a should replace b.
function Ratings.Wins(a, b)
  if not b then return true end
  if a.t ~= b.t then return a.t > b.t end
  if a.r ~= b.r then return a.r > b.r end
  local an, bn = a.n or "", b.n or ""
  if an ~= bn then return an > bn end
  return false
end

local function bucket(db, target, create)
  local ratings = db.ratings
  local authors = ratings[target]
  if not authors and create then
    authors = {}
    ratings[target] = authors
  end
  return authors
end

function Ratings.GetByAuthor(db, target, author)
  local authors = bucket(db, target, false)
  return authors and authors[author] or nil
end

function Ratings.Get(db, target)
  return bucket(db, target, false)
end

-- Records the local player's rating. Guarantees a strictly newer timestamp than the
-- previous entry by the same author so peers never see a tie.
function Ratings.Set(db, target, author, value, note, t)
  assert(Ratings.IsLevel(value), "value must be 2, 1, -1 or -2")
  t = t or Ratings.now()
  local existing = Ratings.GetByAuthor(db, target, author)
  if existing and existing.t >= t then t = existing.t + 1 end
  local entry = { r = value, t = t, n = Ratings.SanitizeNote(note), rt = Ratings.now(), src = "self" }
  bucket(db, target, true)[author] = entry
  return entry
end

-- Records the local player's note for a target they have not rated (a note-only
-- entry). Same strictly-newer timestamp rule as Set.
function Ratings.SetNote(db, target, author, note, t)
  local clean = Ratings.SanitizeNote(note)
  assert(clean ~= nil, "note must not be empty")
  t = t or Ratings.now()
  local existing = Ratings.GetByAuthor(db, target, author)
  if existing and existing.t >= t then t = existing.t + 1 end
  local entry = { r = 0, t = t, n = clean, rt = Ratings.now(), src = "self" }
  bucket(db, target, true)[author] = entry
  return entry
end

-- Writes a tombstone so the clear propagates to peers.
function Ratings.Clear(db, target, author, t)
  t = t or Ratings.now()
  local existing = Ratings.GetByAuthor(db, target, author)
  if existing and existing.t >= t then t = existing.t + 1 end
  local entry = { r = 0, t = t, rt = Ratings.now(), src = "self" }
  bucket(db, target, true)[author] = entry
  return entry
end

-- Merges a remote entry. Returns "added", "updated" or "skipped" (plus a reason when skipped).
-- src is the circle it arrived through ("self", "friend" or "guild"; default "friend").
-- The stored entry keeps the closer of its old and new source, also when the incoming
-- copy loses on time: hearing a known rating again from a closer circle raises its source.
function Ratings.Merge(db, target, author, entry, src)
  local ok, clean = Ratings.ValidateEntry(entry)
  if not ok then return "skipped", clean end
  if not Ratings.SRC_RANK[src] then src = "friend" end
  local existing = Ratings.GetByAuthor(db, target, author)
  if existing then src = closerSrc(existing.src, src) end
  if existing and not Ratings.Wins(clean, existing) then
    existing.src = src
    return "skipped", "older"
  end
  clean.rt = Ratings.now()
  clean.src = src
  bucket(db, target, true)[author] = clean
  return existing and "updated" or "added"
end

-- Visible entries for a target: a count per level, happy/sad totals, the number of
-- note-only entries (notes), and entries sorted newest first (note-only ones have
-- r = 0). Nil when there is nothing live.
function Ratings.Aggregate(db, target)
  local authors = bucket(db, target, false)
  if not authors then return nil end
  local result = { happy = 0, sad = 0, notes = 0, counts = {}, entries = {} }
  for level = -Ratings.MAX_LEVEL, Ratings.MAX_LEVEL do
    if level ~= 0 then result.counts[level] = 0 end
  end
  for author, e in pairs(authors) do
    if Ratings.IsLevel(e.r) then
      result.counts[e.r] = result.counts[e.r] + 1
      if e.r > 0 then
        result.happy = result.happy + 1
      else
        result.sad = result.sad + 1
      end
      result.entries[#result.entries + 1] = { author = author, r = e.r, t = e.t, n = e.n }
    elseif Ratings.IsLive(e) then
      result.notes = result.notes + 1
      result.entries[#result.entries + 1] = { author = author, r = 0, t = e.t, n = e.n }
    end
  end
  if #result.entries == 0 then return nil end
  table.sort(result.entries, function(a, b)
    if a.t ~= b.t then return a.t > b.t end
    return a.author < b.author
  end)
  result.newest = result.entries[1]
  return result
end

-- True when an entry may be sent to the given audience: "friend" gets what we wrote and
-- what friends told us, "guild" gets only what we wrote, nil (local use) gets everything.
local function allowedFor(e, audience)
  if audience == nil then return true end
  local src = Ratings.SrcOf(e)
  if audience == "friend" then return src == "self" or src == "friend" end
  if audience == "guild" then return src == "self" end
  return false
end

-- Entries first stored locally at or after time t (uses rt so relayed data propagates
-- even when its author timestamp is old), limited to what the audience may receive.
-- Sorted oldest first.
function Ratings.EntriesSince(db, t, audience)
  t = t or 0
  local list = {}
  for target, authors in pairs(db.ratings) do
    for author, e in pairs(authors) do
      local stamp = e.rt or e.t
      if stamp >= t and allowedFor(e, audience) then
        list[#list + 1] = { g = target, a = author, r = e.r, t = e.t, n = e.n, _rt = stamp }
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

-- My live ratings (level only: no notes, no note-only entries) of the given targets, as
-- { g, r, t } with g being the name from the targets list. matches(a, b) decides whether a
-- stored target is one of them (default: equal strings).
function Ratings.OwnAbout(db, me, targets, matches)
  local list = {}
  if not me or type(targets) ~= "table" then return list end
  for _, wanted in ipairs(targets) do
    local best
    local direct = db.ratings[wanted] and db.ratings[wanted][me]
    if direct and Ratings.IsLevel(direct.r) then
      best = direct
    elseif matches then
      for target, authors in pairs(db.ratings) do
        local e = authors[me]
        if e and Ratings.IsLevel(e.r) and matches(target, wanted) and (not best or e.t > best.t) then
          best = e
        end
      end
    end
    if best then list[#list + 1] = { g = wanted, r = best.r, t = best.t } end
  end
  return list
end

-- My newest live ratings (level only) as { g, r, t }, newest first, at most limit.
function Ratings.OwnNewest(db, me, limit)
  local list = {}
  if not me then return list end
  for target, authors in pairs(db.ratings) do
    local e = authors[me]
    if e and Ratings.IsLevel(e.r) then list[#list + 1] = { g = target, r = e.r, t = e.t } end
  end
  table.sort(list, function(a, b)
    if a.t ~= b.t then return a.t > b.t end
    return a.g < b.g
  end)
  if limit then
    for i = #list, limit + 1, -1 do list[i] = nil end
  end
  return list
end

-- What export shares, in a shippable form (no local receive times or sources): what we
-- wrote and what friends told us. Ratings heard only from a guild member stay here.
function Ratings.ToTable(db)
  local out = { v = ns.PROTOCOL_VERSION or 1, e = {} }
  for target, authors in pairs(db.ratings) do
    for author, e in pairs(authors) do
      if allowedFor(e, "friend") then
        out.e[#out.e + 1] = { g = target, a = author, r = e.r, t = e.t, n = e.n }
      end
    end
  end
  table.sort(out.e, function(a, b)
    if a.g ~= b.g then return a.g < b.g end
    return a.a < b.a
  end)
  return out
end

-- Merges a table produced by ToTable (or received over the wire). isValidKey filters
-- names; skipTarget drops entries about a given player (yourself); srcOf(author) names
-- the source to store each entry under (default "friend"). Returns counts.
function Ratings.FromTable(db, tbl, isValidKey, skipTarget, srcOf)
  local added, updated, skipped = 0, 0, 0
  if type(tbl) ~= "table" or type(tbl.e) ~= "table" then return 0, 0, 0 end
  for _, e in ipairs(tbl.e) do
    local target, author = e.g, e.a
    if type(target) ~= "string" or type(author) ~= "string"
      or (isValidKey and not (isValidKey(target) and isValidKey(author)))
      or (skipTarget and target == skipTarget) then
      skipped = skipped + 1
    else
      local result = Ratings.Merge(db, target, author, e, srcOf and srcOf(author) or nil)
      if result == "added" then added = added + 1
      elseif result == "updated" then updated = updated + 1
      else skipped = skipped + 1 end
    end
  end
  return added, updated, skipped
end

-- Gives every entry without a source one: "self" when isMe(author), else "friend".
-- Returns the number of entries changed.
function Ratings.AssignSources(db, isMe)
  local changed = 0
  for _, authors in pairs(db.ratings) do
    for author, e in pairs(authors) do
      if type(e) == "table" and not Ratings.SRC_RANK[e.src] then
        e.src = (isMe and isMe(author)) and "self" or "friend"
        changed = changed + 1
      end
    end
  end
  return changed
end

-- Number of live (target, author) entries (ratings and note-only entries), and the
-- number of players that have at least one.
function Ratings.Count(db)
  local entries, players = 0, 0
  for _, authors in pairs(db.ratings) do
    local live = 0
    for _, e in pairs(authors) do
      if Ratings.IsLive(e) then live = live + 1 end
    end
    if live > 0 then players = players + 1 end
    entries = entries + live
  end
  return entries, players
end

-- Live entries per source: { self = n, friend = n, guild = n }.
function Ratings.CountBySrc(db)
  local counts = { self = 0, friend = 0, guild = 0 }
  for _, authors in pairs(db.ratings) do
    for _, e in pairs(authors) do
      if Ratings.IsLive(e) then
        local src = Ratings.SrcOf(e)
        counts[src] = counts[src] + 1
      end
    end
  end
  return counts
end

-- Sorted list of targets that have at least one live entry (rating or note).
function Ratings.AllTargets(db)
  local list = {}
  for target, authors in pairs(db.ratings) do
    for _, e in pairs(authors) do
      if Ratings.IsLive(e) then
        list[#list + 1] = target
        break
      end
    end
  end
  table.sort(list)
  return list
end

-- Drops tombstones older than maxAge seconds (default 90 days) and empty buckets.
function Ratings.Prune(db, maxAge)
  maxAge = maxAge or 90 * 86400
  local cutoff = Ratings.now() - maxAge
  local removed = 0
  for target, authors in pairs(db.ratings) do
    for author, e in pairs(authors) do
      if not Ratings.IsLive(e) and (e.rt or e.t) < cutoff then
        authors[author] = nil
        removed = removed + 1
      end
    end
    if next(authors) == nil then db.ratings[target] = nil end
  end
  return removed
end
