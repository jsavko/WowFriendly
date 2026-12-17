-- WowFriendly: the Group and Everyone circles. What happens when addon users meet in a
-- group.
--
--   * A hello from a group member who has Group on is answered with a whispered O: my
--     own ratings of the other members, level only. Never on the party or raid channel,
--     and never anything about the member it is sent to.
--   * When both sides also have Everyone on, a second O carries my newest public
--     ratings of anyone: this swap is how the Everyone circle fills up.
--   * A member joining later triggers an O about them to the group peers already known.
--   * An incoming O is stored under the sender's name (the O has no author field) and
--     never causes anything to be sent.
--   * When the group ends, everything heard for the group only is forgotten.
local _, ns = ...

local Meet = {}
ns.Meet = Meet

local Comms, Trust, Sync = ns.Comms, ns.Trust, ns.Sync

Meet.MAX_PEERS = 10        -- group members we exchange with; the rest of a raid is skipped
Meet.SWAP_LIMIT = 100      -- my newest public ratings offered in a swap
Meet.MAX_OPINIONS = 200    -- entries accepted per O message

local peers = {}   -- peerKey -> { target = whisper target, flags, told = { [targetKey] = true }, swapped }
local peerCount = 0
local warned = {}  -- roster key -> true once the frown warning was printed this group

local function myKey() return ns.Identity.SelfKey() end
local function settings() return ns.db and ns.db.settings or ns.defaults end

local function SendOpinions(peer, entries, prio)
  if #entries == 0 then return end
  if ns.Spike then ns.Spike.Count("out WHISPER O") end
  Comms.SendList({ via = "ADDON", dist = "WHISPER", target = peer.target }, "O", entries, prio or "NORMAL")
end

-- Whispers my ratings of the given roster members to a group peer: once per peer per
-- member, and never about the peer.
local function TellAbout(peerKey, peer, targets)
  local me = myKey()
  if not me then return end
  local wanted = {}
  for _, target in ipairs(targets) do
    if not peer.told[target] and not ns.Identity.Matches(target, peerKey) then
      peer.told[target] = true
      wanted[#wanted + 1] = target
    end
  end
  local entries = ns.Ratings.OwnAbout(ns.db, me, wanted)
  local public = settings().shareEveryone and 1 or nil
  for _, e in ipairs(entries) do e.p = public end
  SendOpinions(peer, entries, "NORMAL")
end

-- The Everyone swap: my newest ratings of anyone, once per peer per group, when both
-- sides opted in.
local function Swap(peerKey, peer)
  if peer.swapped or not settings().shareEveryone then return end
  if not Sync.HasFlag(peer.flags, Sync.FLAG_EVERYONE) then return end
  local me = myKey()
  if not me then return end
  peer.swapped = true
  local entries = {}
  for _, e in ipairs(ns.Ratings.OwnNewest(ns.db, me, Meet.SWAP_LIMIT)) do
    if not ns.Identity.Matches(e.g, peerKey) then
      e.p = 1
      entries[#entries + 1] = e
    end
  end
  SendOpinions(peer, entries, "BULK")
end

-- A hello from a group member (Sync has already applied the once-a-minute limit).
function Meet.OnHello(ctx, msg)
  if not ns.db or not settings().shareGroup then return end
  local flags = type(msg.f) == "number" and msg.f or 0
  if not Sync.HasFlag(flags, Sync.FLAG_GROUP) then return end
  if not Trust.InRoster(ctx.peerKey) then return end
  local peer = peers[ctx.peerKey]
  if not peer then
    if peerCount >= Meet.MAX_PEERS then
      ns.Debug("meet: already exchanging with %d group members; skipping %s", peerCount, tostring(ctx.peerKey))
      return
    end
    peer = { told = {} }
    peers[ctx.peerKey] = peer
    peerCount = peerCount + 1
  end
  peer.target = ctx.sender
  peer.flags = flags
  TellAbout(ctx.peerKey, peer, Trust.RosterList())
  Swap(ctx.peerKey, peer)
end

local function sessionSet(target, author, r, t)
  local group = ns.session.group
  local authors = group[target]
  if r == 0 then
    if authors and authors[author] and t >= authors[author].t then
      authors[author] = nil
      if next(authors) == nil then group[target] = nil end
      return true
    end
    return false
  end
  if authors and authors[author] and authors[author].t >= t then return false end
  if not authors then
    authors = {}
    group[target] = authors
  end
  authors[author] = { r = r, t = t }
  return true
end

local function validOpinion(e)
  if type(e) ~= "table" then return false end
  local r, t = e.r, e.t
  if type(r) ~= "number" or r ~= math.floor(r) or r < -ns.Ratings.MAX_LEVEL or r > ns.Ratings.MAX_LEVEL then return false end
  if type(t) ~= "number" or t ~= math.floor(t) or t <= 0 or t == math.huge then return false end
  if t > ns.Now() + ns.Ratings.MAX_FUTURE then return false end
  return true
end

-- Opinions from a group member or a friend. The author is the sender; only a friend may
-- name another author, and only for a public rating. Nothing is sent in response.
function Meet.OnOpinions(msg, ctx)
  if not ns.db or type(msg.e) ~= "table" then return end
  local s = settings()
  local me = myKey()
  local sender = ctx.peerKey
  local isFriend = ctx.trust == "friend" or ctx.trust == "bnet"
  if ns.Public.IsIgnored(ns.db, sender) then
    ns.Debug("meet: dropped opinions from ignored %s", tostring(sender))
    return
  end
  local changed = 0
  for i, e in ipairs(msg.e) do
    if i > Meet.MAX_OPINIONS then break end
    local target = validOpinion(e) and ns.Identity.KeyFromSender(e.g) or nil
    if target and not (me and ns.Identity.Matches(target, me)) then
      if e.a ~= nil then
        -- Relayed: accepted from friends only, for the Everyone circle only.
        local author = isFriend and e.p == 1 and ns.Identity.KeyFromSender(e.a) or nil
        if author and s.shareEveryone and not ns.Identity.Matches(author, target)
          and not (me and ns.Identity.Matches(author, me)) then
          local result = ns.Public.Merge(ns.db, target, author, e, sender)
          if result ~= "skipped" then changed = changed + 1 end
        end
      elseif not ns.Identity.Matches(target, sender)
        and not (ctx.senderKey and ns.Identity.Matches(target, ctx.senderKey)) then
        -- First-hand: the sender's own rating.
        if e.p == 1 and s.shareEveryone then
          local result = ns.Public.Merge(ns.db, target, sender, e, nil)
          if result ~= "skipped" then changed = changed + 1 end
        end
        local rosterKey = s.shareGroup and Trust.InRoster(target)
        if rosterKey and Trust.InRoster(sender) then
          if sessionSet(rosterKey, sender, e.r, e.t) then changed = changed + 1 end
        end
      end
    end
  end
  if ns.Spike then ns.Spike.Count(changed > 0 and "in O kept" or "in O nothing kept") end
  ns.Debug("meet: %d opinions from %s (%s), %d kept", #msg.e, tostring(sender), tostring(ctx.trust), changed)
  if changed > 0 then
    ns.Public.Enforce(ns.db)
    ns.Fire("RATING_CHANGED")
    Meet.CheckWarnings()
  end
end

-- My rating of a group member changed: whisper the new level to the group peers.
function Meet.OnMyRatingChanged(key, entry)
  if not ns.db or not entry or not settings().shareGroup then return end
  local rosterKey = Trust.InRoster(key)
  if not rosterKey or rosterKey ~= key then return end
  warned[rosterKey] = true -- no need to warn me about a rating I just gave
  local level = ns.Ratings.IsLevel(entry.r) and entry.r or 0
  local public = settings().shareEveryone and 1 or nil
  for peerKey, peer in pairs(peers) do
    if not ns.Identity.Matches(peerKey, rosterKey) and (level ~= 0 or peer.told[rosterKey]) then
      peer.told[rosterKey] = true
      SendOpinions(peer, { { g = rosterKey, r = level, t = entry.t, p = public } }, "NORMAL")
    end
  end
end

---------------------------------------------------------------------------
-- Group warning
---------------------------------------------------------------------------

local FROWN_WORDS = { [-1] = "one frown", [-2] = "two frowns" }

-- "Friends: two frowns from Jaina Proudmoore: ninja looted the sword; Everyone: <frown> 2"
function Meet.WarningText(rep)
  local parts = {}
  for _, circle in ipairs(rep.list) do
    if #circle.frowns > 0 then
      local text
      if circle.name == "you" then
        local e = circle.frowns[1]
        text = FROWN_WORDS[e.r] .. (e.n and (": " .. e.n) or "")
      elseif circle.name == "friends" or circle.name == "guild" then
        local named = {}
        for _, e in ipairs(circle.frowns) do
          named[#named + 1] = FROWN_WORDS[e.r] .. " from " .. e.author .. (e.n and (": " .. e.n) or "")
        end
        text = table.concat(named, ", ")
      else
        local counted = {}
        for _, level in ipairs({ -2, -1 }) do
          local n = circle.counts[level]
          if n > 0 then counted[#counted + 1] = ns.IconFor(level) .. " " .. n end
        end
        text = table.concat(counted, "  ")
      end
      parts[#parts + 1] = circle.label .. ": " .. text
    end
  end
  return table.concat(parts, "; ")
end

-- Prints one line per group member the first time any circle has a frown for them.
function Meet.CheckWarnings()
  if not ns.db or not settings().groupAlerts then return end
  for _, key in ipairs(Trust.RosterList()) do
    if not warned[key] then
      local rep = ns.ReputationFor(key)
      if rep and ns.Reputation.HasFrown(rep) then
        warned[key] = true
        ns.Print("%s is in your group. %s", key, Meet.WarningText(rep))
      end
    end
  end
end

---------------------------------------------------------------------------
-- Roster
---------------------------------------------------------------------------

-- Forgets everything that belonged to the group: what was heard for it, who was told what.
function Meet.Reset()
  local group = ns.session.group
  for target in pairs(group) do group[target] = nil end
  peers = {}
  peerCount = 0
  warned = {}
end

function Meet.Peers() return peers end

ns.OnInit(function()
  ns.On("ROSTER_CHANGED", function(added, removed)
    for _, key in ipairs(removed or {}) do
      if peers[key] then
        peers[key] = nil
        peerCount = peerCount - 1
      end
      warned[key] = nil
    end
    if settings().shareGroup and added and #added > 0 then
      for peerKey, peer in pairs(peers) do TellAbout(peerKey, peer, added) end
    end
    Meet.CheckWarnings()
  end)
  ns.On("GROUP_ENDED", function() Meet.Reset() end)
end)
