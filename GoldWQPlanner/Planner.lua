-- Planner.lua
-- Pure planning logic. No WoW API calls and no frames in here, so it can be
-- loaded and tested under plain Lua 5.1 (see tests/planner_spec.lua).
local ADDON, ns = ...
ns = ns or {}

local Planner = {}
ns.Planner = Planner

local floor, max = math.floor, math.max

local DEFAULT_SETTINGS = {
    includeLowLevel = false,
    minGold = 0,
    minutesPerQuest = 4,
    minutesPerQuestLong = 10,  -- untimed elite / world boss / Special Assignment
    minutesPerZoneTravel = 3,
    minutesPerLogin = 2,
    dailyBudgetMinutes = 0,
    urgentHours = 12,
    excludePvP = true,
    excludePetBattle = true,
    excludeProfession = true,
    excludeElite = false,
    excludeWorldBoss = false,  -- world bosses (group content), separate from elite
    expiryWarnMinutes = 30,    -- warn in-game when this alt's quest expires within this (0 = off)
    excludeDungeon = true,
    useMeasuredTimes = true,   -- use timed quests instead of minutesPerQuest
    includeSpecialAssignments = true, -- weekly-cache WQs, planned even without gold
    loginAlert = true,         -- chat reminder of this alt's urgent quests at login
    showTimer = true,          -- pop-out window while a quest is being timed
    switchAlert = true,        -- tell you to switch alts when this one is done (urgent first)
    paused = false,            -- "not in the mood": no reminders, alerts or timer window
    askBudget = true,          -- ask how much time you have, first login each day
}
Planner.DEFAULT_SETTINGS = DEFAULT_SETTINGS

local DEFAULT_MAX_LEVEL = 90
local SA_UNLOCK = 3 -- world quests in the zone before its Special Assignment opens
local STALE_SECONDS = 24 * 3600

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

-- Returns a complete settings table (db.settings merged over defaults).
local function GetSettings(db)
    local src = (db and db.settings) or {}
    local s = {}
    for k, v in pairs(DEFAULT_SETTINGS) do
        local x = src[k]
        if x == nil then x = v end
        if type(v) == "number" then x = tonumber(x) or v end
        s[k] = x
    end
    return s
end
Planner.GetSettings = GetSettings

local function Round(n)
    return floor((n or 0) + 0.5)
end
Planner.Round = Round

local function Commas(n)
    local s = string.format("%d", floor(n or 0))
    local k
    repeat
        s, k = s:gsub("^(-?%d+)(%d%d%d)", "%1,%2")
    until k == 0
    return s
end

-- copper -> "1,234g" (plain text, whole gold)
function Planner.GoldText(copper)
    return Commas((copper or 0) / 10000) .. "g"
end
local GoldText = Planner.GoldText

-- Orders a zone's quest rows as a short walking path: start at the first
-- row (soonest to expire) and always go to the nearest unvisited quest.
-- Leaves the order alone unless every row has a position on the same map
-- (positions on different maps can't be compared).
function Planner.OrderByRoute(quests)
    local n = #quests
    if n < 3 then return quests end
    local mapID = quests[1].mapID
    for _, q in ipairs(quests) do
        if type(q.x) ~= "number" or type(q.y) ~= "number" or q.mapID ~= mapID then
            return quests
        end
    end
    local out, used = { quests[1] }, { [1] = true }
    local cur = quests[1]
    for _ = 2, n do
        local best, bestD
        for i, q in ipairs(quests) do
            if not used[i] then
                local dx, dy = q.x - cur.x, q.y - cur.y
                local d = dx * dx + dy * dy
                if not bestD or d < bestD then best, bestD = i, d end
            end
        end
        used[best] = true
        cur = quests[best]
        out[#out + 1] = cur
    end
    return out
end

-- Each quest's full share of its alt's step time: the quest itself plus its
-- part of the zone travel (bundle) and the login (step), split by quest
-- minutes. Shares of in-budget bundles add up to step.minutes, so Step 0's
-- per-quest rows add up to its header. Returns { [questRow] = minutes }.
function Planner.QuestShares(step)
    local shares = {}
    local inB = 0
    for _, b in ipairs(step.bundles or {}) do
        if not b.later then inB = inB + (b.minutes or 0) end
    end
    local login = max(0, (step.minutes or 0) - inB)
    for _, b in ipairs(step.bundles or {}) do
        local qsum = 0
        for _, q in ipairs(b.quests or {}) do qsum = qsum + max(0, q.minutes or 0) end
        local bTotal = b.minutes or 0
        if not b.later and inB > 0 then bTotal = bTotal + login * (b.minutes or 0) / inB end
        local nq = #(b.quests or {})
        for _, q in ipairs(b.quests or {}) do
            local w = qsum > 0 and max(0, q.minutes or 0) / qsum or (nq > 0 and 1 / nq or 0)
            shares[q] = bTotal * w
        end
    end
    return shares
end

-- "Today" progress across all alts: gold from gold world quests turned in
-- since the last daily reset. db.progress = { resetAt, gold, quests }.
-- resetAt is the server time of the next daily reset when counting began.
function Planner.Progress(db, now)
    local p = db and db.progress
    if type(p) ~= "table" or not p.resetAt or now >= p.resetAt then
        return 0, 0
    end
    return p.gold or 0, p.quests or 0
end

function Planner.RecordProgress(db, now, nextResetAt, copper)
    db.progress = db.progress or {}
    local p = db.progress
    if not p.resetAt or now >= p.resetAt then
        p.gold, p.quests = 0, 0
        p.resetAt = nextResetAt
    end
    p.gold = (p.gold or 0) + (copper or 0)
    p.quests = (p.quests or 0) + 1
end

local TODAY_HOLD = 4 * 3600
-- Today's time (db.today, set from the daily prompt). Every choice is an
-- end time, so the budget counts down as you play:
--   { untilAt = ts } until then; { none = true } no limit today.
-- resetAt = the daily reset it was set for; it lapses after that, but not
-- in the middle of a session: never within 4 hours of picking it, and an end
-- time past the reset holds until 4 hours after it.
-- db.todayLast keeps the choice itself for "Same as yesterday".
function Planner.TodayValid(db, now)
    local t = db and db.today
    if type(t) ~= "table" or type(t.resetAt) ~= "number" then return nil end
    local ends = max(t.resetAt, (tonumber(t.setAt) or 0) + TODAY_HOLD)
    if type(t.untilAt) == "number" and t.untilAt > t.resetAt then
        ends = max(ends, t.untilAt + TODAY_HOLD)
    end
    return now < ends and t or nil
end

-- choice: { kind = "mins", mins } | { kind = "until", at } | { kind = "none" }
function Planner.SetToday(db, now, resetAt, choice)
    local t = { resetAt = resetAt, setAt = now }
    if choice.kind == "none" then
        t.none = true
    elseif choice.kind == "mins" then
        t.untilAt = now + (choice.mins or 0) * 60
    elseif choice.kind == "until" then
        t.untilAt = choice.at
    else
        return nil
    end
    db.today = t
    -- "Same as yesterday": an "until" keeps its clock time (seconds into the day)
    local last = { kind = choice.kind, mins = choice.mins }
    if choice.kind == "until" and choice.at then last.clock = choice.clock end
    db.todayLast = last
    return t
end

-- "22:30", "2230", "22", "10:30pm", "10pm" -> hour, minute (24h), and
-- whether it could be either half of the day (1-12 with no am/pm), or nil.
function Planner.ParseClock(text)
    if type(text) ~= "string" then return nil end
    local t = text:lower():gsub("%s+", "")
    local ampm
    t, ampm = t:gsub("([ap])%.?m?%.?$", "%1"), nil
    local suffix = t:match("([ap])$")
    if suffix then t = t:sub(1, -2); ampm = suffix end
    local h, m = t:match("^(%d%d?)[:%.h](%d%d)$")
    if not h then
        local digits = t:match("^(%d+)$")
        if digits and #digits <= 2 then h, m = digits, "0"
        elseif digits and (#digits == 3 or #digits == 4) then h, m = digits:sub(1, -3), digits:sub(-2) end
    end
    h, m = tonumber(h), tonumber(m)
    if not h or not m or m > 59 then return nil end
    if ampm then
        if h < 1 or h > 12 then return nil end
        if ampm == "a" and h == 12 then h = 0 elseif ampm == "p" and h < 12 then h = h + 12 end
    end
    if h > 23 then return nil end
    return h, m, (not ampm and h >= 1 and h <= 12)
end

-- Next time the local clock shows h:m, within 12 hours from now: today; if
-- that's past and the time could be either half of the day (ambiguous:
-- "10:30" at 20:00), the evening one; else tomorrow (01:00 typed late at
-- night). nil when that's more than 12 hours away (a time just passed).
function Planner.ClockTarget(now, h, m, dateFn, timeFn, ambiguous)
    dateFn = dateFn or date or os.date
    timeFn = timeFn or time or os.time
    local t = dateFn("*t", now)
    t.hour, t.min, t.sec = h, m, 0
    local at = timeFn(t)
    if ambiguous and h == 12 then
        t.hour = 0 -- "12:30" around midnight: the next 00:30 or 12:30
        local early = timeFn(t)
        t.hour = h
        if early > now then at = early
        elseif at <= now then t.hour = 0 end
    elseif at <= now and ambiguous and h < 12 then
        t.hour = h + 12
        at = timeFn(t)
        t.hour = h
    end
    if at <= now then
        t.day = t.day + 1
        at = timeFn(t)
    end
    if at - now > 12 * 3600 then return nil end
    return at
end

-- Minutes the plan may use now (0 = unlimited) and what it's based on:
-- { source = "today" | "fixed" | nil, untilAt, none, left (minutes), timeUp }
function Planner.BudgetNow(db, s, now)
    local t = Planner.TodayValid(db, now)
    if t then
        if t.none then return 0, { source = "today", none = true } end
        if type(t.untilAt) == "number" then
            local left = (t.untilAt - now) / 60
            if left <= 0 then
                -- tiny but non-zero: everything is "later"
                return 0.001, { source = "today", untilAt = t.untilAt, left = 0, timeUp = true }
            end
            return left, { source = "today", untilAt = t.untilAt, left = left }
        end
    end
    local fixed = s.dailyBudgetMinutes or 0
    if fixed > 0 then return fixed, { source = "fixed", left = fixed } end
    return 0, {}
end

-- Alts in the order the plan visits them: Step 0 first, then the regular
-- steps; an alt in both is merged at its first position. Only work within
-- the daily budget counts (bundles marked later are left out).
-- Each entry: { charKey, charName, class, level, gold, minutes, quests,
--               urgent (has Step 0 work), stepIndex (regular step number or nil) }
function Planner.LoginOrder(plan)
    local order, byKey = {}, {}
    local function add(step, isUrgent, stepIndex)
        local gold, quests = 0, 0
        for _, b in ipairs(step.bundles or {}) do
            if not b.later then
                gold = gold + (b.gold or 0)
                quests = quests + #(b.quests or {})
            end
        end
        if quests == 0 then return end
        local e = byKey[step.charKey]
        if not e then
            e = { charKey = step.charKey, charName = step.charName, class = step.class,
                  level = step.level, gold = 0, minutes = 0, quests = 0 }
            byKey[step.charKey] = e
            order[#order + 1] = e
        end
        e.gold = e.gold + gold
        e.minutes = e.minutes + (step.minutes or 0)
        e.quests = e.quests + quests
        if isUrgent then e.urgent = true end
        if stepIndex and not e.stepIndex then e.stepIndex = stepIndex end
    end
    for _, step in ipairs((plan and plan.urgent and plan.urgent.steps) or {}) do add(step, true) end
    for i, step in ipairs((plan and plan.steps) or {}) do add(step, false, i) end
    return order
end

-- For "who do I log in next": returns current (this character's entry, or
-- nil when it has nothing left) and next (the first other alt in plan order).
function Planner.NextLogin(plan, charKey)
    local current, nextAlt
    for _, e in ipairs(Planner.LoginOrder(plan)) do
        if e.charKey == charKey then
            current = current or e
        elseif not nextAlt then
            nextAlt = e
        end
    end
    return current, nextAlt
end

-- Quests this character has only in bundles past the daily budget ("later").
-- NextLogin leaves those out, so "nothing left" must check this first.
function Planner.LaterCount(plan, charKey)
    local n = 0
    local function scan(steps)
        for _, step in ipairs(steps or {}) do
            if step.charKey == charKey then
                for _, b in ipairs(step.bundles or {}) do
                    if b.later then n = n + #(b.quests or {}) end
                end
            end
        end
    end
    scan(plan and plan.urgent and plan.urgent.steps)
    scan(plan and plan.steps)
    return n
end

-- This character's planned quests (within budget) that expire within secs,
-- soonest first: { {questID, title, zone, gold, special, expiresAt}, ... }
function Planner.ExpiringFor(plan, charKey, now, secs)
    local out, seen = {}, {}
    local function scan(steps)
        for _, step in ipairs(steps or {}) do
            if step.charKey == charKey then
                for _, b in ipairs(step.bundles or {}) do
                    if not b.later then
                        for _, q in ipairs(b.quests or {}) do
                            local left = (q.expiresAt or 0) - now
                            if left > 0 and left <= secs and not seen[q.questID] then
                                seen[q.questID] = true
                                out[#out + 1] = { questID = q.questID, title = q.title, zone = b.zone,
                                                  gold = q.gold, special = q.special, expiresAt = q.expiresAt }
                            end
                        end
                    end
                end
            end
        end
    end
    scan(plan and plan.urgent and plan.urgent.steps)
    scan(plan and plan.steps)
    table.sort(out, function(a, b) return a.expiresAt < b.expiresAt end)
    return out
end

-- This alt's Step 0 quests for the login reminder, soonest first:
-- { {questID, title, zone, gold, special, expiresAt}, ... }
function Planner.UrgentFor(plan, charKey)
    local out = {}
    for _, step in ipairs((plan and plan.urgent and plan.urgent.steps) or {}) do
        if step.charKey == charKey then
            for _, b in ipairs(step.bundles or {}) do
                if not b.later then
                    for _, q in ipairs(b.quests or {}) do
                        out[#out + 1] = { questID = q.questID, title = q.title, zone = b.zone, gold = q.gold,
                                          special = q.special, expiresAt = q.expiresAt }
                    end
                end
            end
        end
    end
    table.sort(out, function(a, b) return (a.expiresAt or 0) < (b.expiresAt or 0) end)
    return out
end

-- Should the player switch characters now? nil, or:
--   { kind = "urgent", nextKey, nextName, alts, quests, minutes, expiresIn, tight }
--     this character has no Step 0 work left but other alts do (minutes =
--     their urgent work incl. logins; tight = that barely fits before the
--     first of those quests expires)
--   { kind = "done", nextKey, nextName, quests, gold }
--     nothing left here at all (within budget): who to log in next
--     early = true when this character still has urgent quests, but they
--     expire well after the other alts' and finishing here first would risk
--     those (back = { title, expiresIn, count }): do the soonest ones
--     everywhere first, come back for these later. With time to spare it
--     says nothing, so each alt is done in one visit.
Planner.EARLY_SWITCH_GAP = 3600 -- other alts' quests must expire >= 1h sooner

-- mine (optional): this character's urgent quests still to do, soonest
-- first (default: all of them); RouteFor asks "what if these were left".
function Planner.SwitchAdvice(plan, charKey, now, mine)
    mine = mine or Planner.UrgentFor(plan, charKey)
    -- with urgent quests left here, only quests expiring well before ours count
    local before = nil
    if #mine > 0 then
        if not mine[1].expiresAt then return nil end
        before = mine[1].expiresAt - Planner.EARLY_SWITCH_GAP
    end
    local alts, quests, minutes, firstExp, first = 0, 0, 0, nil, nil
    local hereMin = 0   -- this character's urgent work
    local others = {}   -- { exp = soonest expiry that counts, min = a visit for just those quests }
    for _, step in ipairs((plan and plan.urgent and plan.urgent.steps) or {}) do
        if step.charKey == charKey then
            hereMin = hereMin + (step.minutes or 0)
        else
            local n, exp, last = 0, nil, nil
            local soonMin = step.minutes or 0 -- less whatever can wait there too
            for _, b in ipairs(step.bundles or {}) do
                if not b.later then
                    local n0, waitMin = n, 0
                    for _, q in ipairs(b.quests or {}) do
                        if not before or (q.expiresAt and q.expiresAt <= before) then
                            n = n + 1
                            if q.expiresAt and (not firstExp or q.expiresAt < firstExp) then firstExp = q.expiresAt end
                            if q.expiresAt and (not exp or q.expiresAt < exp) then exp = q.expiresAt end
                            if q.expiresAt and (not last or q.expiresAt > last) then last = q.expiresAt end
                        else
                            waitMin = waitMin + (q.minutes or 0)
                        end
                    end
                    -- nothing soon in this zone: the flight there can wait too
                    if n == n0 then waitMin = b.minutes or 0 end
                    soonMin = soonMin - waitMin
                end
            end
            if n > 0 then
                if exp then others[#others + 1] = { exp = exp, last = last, min = max(soonMin, 0) } end
                alts, quests = alts + 1, quests + n
                -- whole step (incl. its later-expiring quests): errs on the safe side
                minutes = minutes + (step.minutes or 0)
                first = first or step
            end
        end
    end
    if first then
        local left = (firstExp or now) - now
        local a = {
            kind = "urgent", nextKey = first.charKey, nextName = first.charName,
            alts = alts, quests = quests, minutes = minutes, expiresIn = left,
            tight = minutes * 60 >= left * 0.75,
        }
        if #mine > 0 then
            -- only leave if the trip there (and back) fits before ours expire;
            -- otherwise finish here first, as before
            -- finish here, then do just the sooner quests on the others,
            -- soonest first: if that gets to all of them in time, no need to
            -- leave (their later quests aren't what's at risk)
            -- (hereMin is all of this visit, so for RouteFor's "what if these
            -- were left" it covers the quests done before that point too)
            table.sort(others, function(x, y) return x.exp < y.exp end)
            local sum, risky = hereMin, false
            for _, o in ipairs(others) do
                sum = sum + o.min
                if sum * 60 >= (o.exp - now) * 0.75 then risky = true; break end
            end
            if not risky then return nil end
            -- the trip: just the sooner quests, and it's over at the latest
            -- when the last of those expires
            local trip, lastExp = 0, now
            for _, o in ipairs(others) do
                trip = trip + o.min
                lastExp = max(lastExp, o.last)
            end
            local backIn = mine[1].expiresAt - now
            if math.min(trip * 60, lastExp - now) >= backIn * 0.75 then return nil end
            a.early = true
            a.back = { title = mine[1].title, expiresIn = backIn, count = #mine }
        end
        return a
    end
    if #mine > 0 then return nil end
    local cur, nxt = Planner.NextLogin(plan, charKey)
    if not cur and nxt and Planner.LaterCount(plan, charKey) == 0 then
        return { kind = "done", nextKey = nxt.charKey, nextName = nxt.charName,
                 quests = nxt.quests, gold = nxt.gold }
    end
    return nil
end

-- The questIDs in this character's plan (later ones too).
function Planner.PlannedFor(plan, charKey)
    local ids = {}
    for _, list in ipairs({ (plan and plan.urgent and plan.urgent.steps) or {}, (plan and plan.steps) or {} }) do
        for _, step in ipairs(list) do
            if step.charKey == charKey then
                for _, b in ipairs(step.bundles or {}) do
                    for _, q in ipairs(b.quests or {}) do ids[q.questID] = true end
                end
            end
        end
    end
    return ids
end

-- Distance between two map positions, as a fraction of the map; nil when
-- they're on different maps (Route.lua passes real distances instead).
local function MapDistance(a, b)
    if not (a.x and a.y and b.x and b.y) or a.mapID ~= b.mapID then return nil end
    return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
end

-- Adds the extra world quests (no gold) a locked Special Assignment in these
-- quests still needs, right before it.
-- quests = a zone's plan rows in order; doable = Scanner.doable (questID ->
-- record); opts = { now, planned = questIDs to leave out, prefer = questIDs
-- picked last time (so the choice doesn't change while walking there),
-- from = { mapID, x, y } the player, hidden = db.hiddenQuests,
-- dist = function(a, b) -> distance or nil }
-- Returns the new list, and how many needed quests weren't found.
function Planner.WithUnlockQuests(quests, zoneKey, doable, opts)
    local sa
    for i, q in ipairs(quests) do
        if q.special and q.unlockNeed then sa = i; break end
    end
    if not sa then return quests, 0 end
    local now, prefer = opts.now, opts.prefer or {}
    local planned, hidden = opts.planned or {}, opts.hidden or {}
    local pool = {}
    for id, d in pairs(doable or {}) do
        if d.zoneKey == zoneKey and not d.elite and not planned[id] and not hidden[id]
            and d.expiresAt - now > 300 then
            pool[#pool + 1] = d
        end
    end
    -- nearest next (elites are never picked)
    local dist = opts.dist or MapDistance
    local cur = quests[sa - 1] or opts.from
    -- (coming from elsewhere: whatever is near the Special Assignment)
    if not (cur and dist(cur, quests[sa])) then cur = quests[sa] end
    local out = {}
    for i = 1, sa - 1 do out[i] = quests[i] end
    local need = quests[sa].unlockNeed
    while need > 0 and #pool > 0 do
        local best, bestRank, bestD
        for i, d in ipairs(pool) do
            local rank = prefer[d.questID] and 0 or 1
            local far = dist(cur, d) or math.huge
            if not best or rank < bestRank
                or (rank == bestRank and (far < bestD
                    or (far == bestD and d.questID < pool[best].questID))) then
                best, bestRank, bestD = i, rank, far
            end
        end
        local d = table.remove(pool, best)
        out[#out + 1] = {
            questID = d.questID, title = d.title, mapID = d.mapID, x = d.x, y = d.y,
            expiresAt = d.expiresAt, gold = 0, forUnlock = true,
        }
        cur = d
        need = need - 1
    end
    for i = sa, #quests do out[#out + 1] = quests[i] end
    return out, need
end

-- This character's quests up to the next switch, in plan (walking) order:
-- { zones = { {zone, mapID, quests = { plan quest rows }} }, count,
--   switch = SwitchAdvice once they're done (nil: none due), now = advice
--   right now when the route is empty (switch first), missing = how many of
--   the extra quests a locked Special Assignment needs aren't known }
-- extra (optional): { doable, prefer, from, hidden } for WithUnlockQuests.
-- Urgent quests come first. If another alt has urgent work, the route ends
-- after this alt's urgent quests (or earlier, where an early switch would
-- start); otherwise it carries on into this alt's regular steps.
function Planner.RouteFor(plan, charKey, now, extra)
    local mine = Planner.UrgentFor(plan, charKey)
    local take, cut = {}, #mine
    -- first point where SwitchAdvice would say "switch now"
    for k = 1, #mine do
        local rest = {}
        for i = k, #mine do rest[#rest + 1] = mine[i] end
        if Planner.SwitchAdvice(plan, charKey, now, rest) then cut = k - 1; break end
    end
    for i = 1, cut do take[mine[i].questID] = true end
    local switch
    if cut < #mine then
        local rest = {}
        for i = cut + 1, #mine do rest[#rest + 1] = mine[i] end
        switch = Planner.SwitchAdvice(plan, charKey, now, rest)
    else
        switch = Planner.SwitchAdvice(plan, charKey, now, {})
    end
    local regular = cut == #mine and not (switch and switch.kind == "urgent")
    local route = { zones = {}, count = 0, switch = switch }
    local seen = {}
    local function scan(steps, all)
        for _, step in ipairs(steps or {}) do
            if step.charKey == charKey then
                for _, b in ipairs(step.bundles or {}) do
                    if not b.later then
                        local z
                        for _, q in ipairs(b.quests or {}) do
                            if (all or take[q.questID]) and not seen[q.questID] then
                                seen[q.questID] = true
                                if not z then
                                    z = { zone = b.zone, zoneKey = b.zoneKey, mapID = b.mapID, quests = {} }
                                    route.zones[#route.zones + 1] = z
                                end
                                z.quests[#z.quests + 1] = q
                                route.count = route.count + 1
                            end
                        end
                    end
                end
            end
        end
    end
    scan(plan and plan.urgent and plan.urgent.steps, false)
    if regular then scan(plan and plan.steps, true) end
    route.missing = 0
    if extra then
        for _, z in ipairs(route.zones) do
            local before = #z.quests
            local missing
            z.quests, missing = Planner.WithUnlockQuests(z.quests, z.zoneKey, extra.doable, {
                now = now, planned = Planner.PlannedFor(plan, charKey),
                prefer = extra.prefer, from = extra.from, hidden = extra.hidden,
                dist = extra.dist,
            })
            route.count = route.count + #z.quests - before
            route.missing = route.missing + missing
        end
    end
    if route.count == 0 then route.now = Planner.SwitchAdvice(plan, charKey, now) end
    return route
end

-- Minutes -> "45 min" or "16h 43m" (no leading "~").
function Planner.FormatMinutes(m)
    m = Round(m or 0)
    if m < 60 then return m .. " min" end
    return string.format("%dh %02dm", floor(m / 60), m % 60)
end

-- Reward column text: Special Assignments also give a weekly cache.
function Planner.RewardText(q)
    if q and q.special then
        if (q.gold or 0) > 0 then return GoldText(q.gold) .. " + cache" end
        return "cache"
    end
    -- only a low-level alt gets gold from it (Quests tab)
    if q and q.lowGold and (q.gold or 0) == 0 then return "low-level" end
    return GoldText(q and q.gold)
end

function Planner.IsMax(char)
    return (char.level or 0) >= (char.maxLevel or DEFAULT_MAX_LEVEL)
end
local IsMax = Planner.IsMax

-- Returns ok, reason. reason is one of "locked", "excluded", "lowlevel".
function Planner.Eligibility(char, s)
    -- ticking an alt forces it in, even if no world quests were seen yet
    if char.include == true then return true end
    if char.include == false then return false, "excluded" end
    if not char.wqUnlocked then return false, "locked" end
    if IsMax(char) or s.includeLowLevel then return true end
    return false, "lowlevel"
end

-- All known characters, sorted: max level first, level descending, name.
-- User-set alt priority (Alts tab): "high" 2, normal 1, "low" 0.
function Planner.PriorityRank(char)
    local p = char and char.priority
    if p == "high" then return 2 elseif p == "low" then return 0 end
    return 1
end

function Planner.SortedChars(db)
    local list = {}
    for key, char in pairs((db and db.chars) or {}) do
        if type(char) == "table" then
            list[#list + 1] = { key = key, char = char }
        end
    end
    table.sort(list, function(a, b)
        local ap, bp = Planner.PriorityRank(a.char), Planner.PriorityRank(b.char)
        if ap ~= bp then return ap > bp end
        local am, bm = IsMax(a.char), IsMax(b.char)
        if am ~= bm then return am end
        local al, bl = a.char.level or 0, b.char.level or 0
        if al ~= bl then return al > bl end
        local an = string.lower(a.char.name or a.key)
        local bn = string.lower(b.char.name or b.key)
        if an ~= bn then return an < bn end
        return a.key < b.key
    end)
    return list
end

-- Returns the name of the filter hiding this quest, or nil.
local function Filtered(q, s)
    if q.special and not s.includeSpecialAssignments then return "Special Assignment" end
    if s.excludePvP and q.pvp then return "PvP" end
    if s.excludePetBattle and q.petBattle then return "pet battle" end
    if s.excludeProfession and q.profession then return "profession" end
    if s.excludeWorldBoss and q.worldBoss then return "world boss" end
    -- Special Assignments are solo content even if flagged elite
    if s.excludeElite and q.elite and not q.special and not q.worldBoss then return "elite" end
    if s.excludeDungeon and q.dungeon then return "dungeon" end
    return nil
end

-- Quests the user hid (Quests tab): db.hiddenQuests[questID] = true. A
-- Special Assignment is also hidden by title ("sa:<title>"), so its locked
-- map-icon copy and the real quest hide together. Kept when the quest
-- expires: world quests come back with the same ID.
local function IsHidden(db, id, q)
    local h = db and db.hiddenQuests
    if not h then return false end
    if h[id] then return true end
    return (q and q.special and q.title and h["sa:" .. q.title]) and true or false
end
Planner.IsHidden = IsHidden

function Planner.SetHidden(db, id, q, hidden)
    db.hiddenQuests = db.hiddenQuests or {}
    local v = hidden and true or nil
    db.hiddenQuests[id] = v
    if q and q.special and q.title then db.hiddenQuests["sa:" .. q.title] = v end
end

-- Active gold quests hidden by the type filters: total and count per filter.
function Planner.HiddenByFilters(db, now, s)
    s = s or GetSettings(db)
    local total, by = 0, {}
    for id, q in pairs((db and db.quests) or {}) do
        if type(q) == "table" and (q.expiresAt or 0) > now
            and ((q.gold or 0) > 0 or q.special) then
            local why = Filtered(q, s)
            if not why and IsHidden(db, id, q) then why = "hidden by you" end
            if why then
                total = total + 1
                by[why] = (by[why] or 0) + 1
            end
        end
    end
    return total, by
end

-- Candidate quests: not expired, gold > 0 and >= minGold (Special
-- Assignments are exempt from the gold rules), passing type filters, not
-- hidden by the user (unless includeHidden: the Quests tab lists them).
-- Hidden quests are out of the plan entirely, so they also don't count
-- toward a Special Assignment's unlock in the plan.
-- Sorted by expiry (soonest first), then questID.
function Planner.Candidates(db, now, s, includeHidden)
    s = s or GetSettings(db)
    local minCopper = (s.minGold or 0) * 10000
    local out = {}
    for id, q in pairs((db and db.quests) or {}) do
        local gold = type(q) == "table" and (q.gold or 0) or 0
        if type(q) == "table"
            and (q.expiresAt or 0) > now
            and (q.special or (gold > 0 and gold >= minCopper) or q.lowGold)
            and not Filtered(q, s)
            and (includeHidden or not IsHidden(db, id, q)) then
            q.gold = gold
            out[#out + 1] = { id = id, q = q }
        end
    end
    -- A locked Special Assignment is stored from its map POI (q.poi); once an
    -- alt unlocks it, the real quest is stored too. Keep only the real one.
    local realTitles = {}
    for id, q in pairs((db and db.quests) or {}) do
        if type(q) == "table" and q.special and not q.poi and q.title then
            realTitles[q.title] = true
        end
    end
    if next(realTitles) then
        local kept = {}
        for _, c in ipairs(out) do
            if not (c.q.poi and realTitles[c.q.title]) then kept[#kept + 1] = c end
        end
        out = kept
    end
    table.sort(out, function(a, b)
        if a.q.expiresAt ~= b.q.expiresAt then return a.q.expiresAt < b.q.expiresAt end
        return a.id < b.id
    end)
    return out
end

local function EligibleAlts(db, s)
    local alts = {}
    for _, e in ipairs(Planner.SortedChars(db)) do
        if Planner.Eligibility(e.char, s) then
            e.index = #alts + 1
            alts[#alts + 1] = e
        end
    end
    return alts
end

local function IsCompleted(char, questID)
    return char.completed ~= nil and char.completed[questID] ~= nil
end

-- Character can't do this quest (faction/renown/campaign gated), detected
-- by the scanner when another alt sees a quest this one doesn't.
local function IsLocked(char, questID)
    return char.locked ~= nil and char.locked[questID] ~= nil
end
Planner.IsLocked = IsLocked

-- Nothing left to earn from this quest on this character.
local function IsDone(char, questID)
    return IsCompleted(char, questID) or IsLocked(char, questID)
end

-- Prey hunts ("Prey: ..."): personal quests, only for the hunting character.
function Planner.IsPrey(q)
    return q ~= nil and (q.prey or (type(q.title) == "string" and q.title:sub(1, 5) == "Prey:")) and true or false
end

-- What this quest pays this alt (copper), or nil if it isn't a gold quest
-- for it. Max-level alts all get the shared (max-level) gold. Rewards
-- differ below max level, so a low-level alt uses what its own scan saw
-- (char.rewards); a quest it hasn't scanned isn't planned for it.
-- Special Assignments are planned for their cache either way.
function Planner.GoldFor(char, id, q, minCopper, charKey)
    minCopper = minCopper or 0
    -- a Prey quest only for the characters that saw it (their own hunt)
    if Planner.IsPrey(q) and not (charKey and type(q.owners) == "table" and q.owners[charKey]) then
        return nil
    end
    if IsMax(char) then
        if q.special then return q.gold or 0 end
        local g = q.gold or 0
        if g > 0 and g >= minCopper then return g end
        return nil
    end
    local own = char.rewards and char.rewards[id]
    if q.special then return own or 0 end
    if own and own > 0 and own >= minCopper then return own end
    return nil
end
local GoldFor = Planner.GoldFor

-- Gold (copper) and quest count a single character could still earn,
-- regardless of whether it is eligible for the plan.
function Planner.Remaining(db, now, charKey)
    local char = db and db.chars and db.chars[charKey]
    if not char then return 0, 0 end
    local minCopper = (GetSettings(db).minGold or 0) * 10000
    local gold, n = 0, 0
    for _, c in ipairs(Planner.Candidates(db, now)) do
        local g = GoldFor(char, c.id, c.q, minCopper, charKey)
        if g and not IsDone(char, c.id) then
            gold = gold + g
            n = n + 1
        end
    end
    return gold, n
end

-- Candidate quests with "done by X of Y eligible alts" counters (Quests tab).
function Planner.QuestStats(db, now)
    local s = GetSettings(db)
    local alts = EligibleAlts(db, s)
    local out = {}
    for _, c in ipairs(Planner.Candidates(db, now, s, true)) do
        local done, locked = 0, 0
        for _, a in ipairs(alts) do
            if IsLocked(a.char, c.id) then
                locked = locked + 1
            elseif IsCompleted(a.char, c.id) then
                done = done + 1
            end
        end
        out[#out + 1] = {
            id = c.id,
            q = c.q,
            done = done,
            locked = locked,
            eligible = #alts - locked,
            urgent = (c.q.expiresAt - now) <= s.urgentHours * 3600,
            hidden = IsHidden(db, c.id, c.q) or nil,
        }
    end
    -- hidden quests at the bottom, otherwise the expiry order stays
    local shown, hid = {}, {}
    for _, e in ipairs(out) do
        if e.hidden then hid[#hid + 1] = e else shown[#shown + 1] = e end
    end
    for _, e in ipairs(hid) do shown[#shown + 1] = e end
    return shown
end

---------------------------------------------------------------------------
-- Measured quest times
--   db.timing.quests[id] = { n, avg, best, worst, last, lastAt, lastChar }
--                          seconds in the quest area until turn-in; avg is
--                          normalised to an average-speed alt, best / worst /
--                          last are the raw runs (lastAt = time(), lastChar =
--                          the alt that did the last run)
--   db.timing.overall    = { n, avg }  same, over all timed quests
--   db.timing.gap        = { n, avg }  seconds between a turn-in and the next pickup
--   char.timing          = { n, ratio } alt's time / quest average (>1 = slower)
-- Averages are moving: the last ~10 samples dominate, so they follow gear.
---------------------------------------------------------------------------
local SAMPLE_MIN, SAMPLE_MAX = 15, 45 * 60 -- ignore accidental / AFK samples
Planner.SAMPLE_MIN, Planner.SAMPLE_MAX = SAMPLE_MIN, SAMPLE_MAX
local OUTLIER = 3                          -- reject > 3x a trusted quest average
local GAP_MIN, GAP_MAX = 5, 5 * 60
local ZONE_MIN, ZONE_MAX = 10, 15 * 60     -- zone-to-zone travel; longer = a break
local LOGIN_MAX = 15 * 60                  -- entering the world -> first quest
local MIN_SAMPLES = 3                      -- before an average is trusted
local DEFAULT_GAP = 60                     -- seconds, until gaps are measured
local WINDOW = 10

local function Clamp(x, lo, hi)
    if x < lo then return lo elseif x > hi then return hi end
    return x
end

local function AddSample(stat, x)
    stat.n = (stat.n or 0) + 1
    local w = stat.n < WINDOW and stat.n or WINDOW
    stat.avg = (stat.avg or x) + (x - (stat.avg or x)) / w
end

local function Timing(db)
    db.timing = db.timing or {}
    local T = db.timing
    T.quests = T.quests or {}
    T.overall = T.overall or { n = 0 }
    T.gap = T.gap or { n = 0 }
    return T
end
Planner.Timing = Timing

-- The alt's speed factor once it is trusted (>= MIN_SAMPLES), else 1.
local function SpeedFactor(char)
    local ct = char and char.timing
    if ct and (ct.n or 0) >= MIN_SAMPLES and ct.ratio then
        return Clamp(ct.ratio, 0.5, 2)
    end
    return 1
end
Planner.SpeedFactor = SpeedFactor

-- Records one in-area duration. Quest and overall averages are stored
-- normalised to an "average-speed alt" (secs / alt factor), so a slow alt's
-- runs don't make the quest look long for everyone, and the alt's factor is
-- applied exactly once in QuestMinutes. Returns true if the sample was used.
function Planner.RecordSample(db, charKey, questID, secs, when)
    if type(secs) ~= "number" or secs < SAMPLE_MIN or secs > SAMPLE_MAX then return false end
    local T = Timing(db)
    local qs = T.quests[questID]
    local char = db.chars and db.chars[charKey]
    local factor = SpeedFactor(char)
    local norm = secs / factor
    -- one AFK-in-area run must not wreck a well-established average
    if qs and qs.n >= MIN_SAMPLES and norm > OUTLIER * qs.avg then return false end
    -- the alt's speed is only judged against this same quest's history
    if char and qs and qs.n > 0 then
        char.timing = char.timing or { n = 0 }
        if (char.timing.n or 0) == 0 then char.timing.ratio = nil end
        local stat = { n = char.timing.n, avg = char.timing.ratio }
        AddSample(stat, Clamp(secs / qs.avg, 0.25, 4))
        char.timing.n, char.timing.ratio = stat.n, stat.avg
    end
    if not qs then qs = { n = 0 }; T.quests[questID] = qs end
    AddSample(qs, norm)
    qs.best = math.min(qs.best or secs, secs)
    qs.worst = math.max(qs.worst or secs, secs)
    qs.last, qs.lastAt, qs.lastChar = secs, when, charKey
    AddSample(T.overall, norm)
    return true
end

-- Records the travel gap between finishing one quest and starting the next.
function Planner.RecordGap(db, secs)
    if type(secs) ~= "number" or secs < GAP_MIN or secs > GAP_MAX then return false end
    AddSample(Timing(db).gap, secs)
    return true
end

-- Travel from the last turn-in in one zone to starting a quest in another
-- (flights, portals and loading screens included).
function Planner.RecordZoneTravel(db, secs)
    if type(secs) ~= "number" or secs < ZONE_MIN or secs > ZONE_MAX then return false end
    local T = Timing(db)
    T.zone = T.zone or { n = 0 }
    AddSample(T.zone, secs)
    return true
end

-- Entering the world after a login -> starting the first quest. That stretch
-- also contains the first flight, so the zone-travel average (once trusted)
-- is taken out, leaving the "getting going" part.
function Planner.RecordLogin(db, secs)
    if type(secs) ~= "number" or secs <= 0 or secs > LOGIN_MAX then return false end
    local T = Timing(db)
    local z = T.zone
    if z and (z.n or 0) >= MIN_SAMPLES and z.avg then secs = secs - z.avg end
    if secs < 0 then secs = 0 end
    T.login = T.login or { n = 0 }
    AddSample(T.login, secs)
    return true
end

-- Minutes per zone run and per alt login: measured averages once trusted
-- (and measured times are on), else the Options settings.
-- Return minutes, measured (bool).
function Planner.TravelMinutes(db, s)
    s = s or GetSettings(db)
    local z = s.useMeasuredTimes and db and db.timing and db.timing.zone
    if z and (z.n or 0) >= MIN_SAMPLES and z.avg then return z.avg / 60, true end
    return s.minutesPerZoneTravel, false
end

-- How far each measured average is from being used: a list of
-- { key, label, n = samples so far, left = samples still needed (0 = in use) }.
function Planner.TimingProgress(db)
    local T = db and db.timing or {}
    local out = {}
    local function add(key, label, stat)
        local n = (stat and stat.n) or 0
        out[#out + 1] = { key = key, label = label, n = n, left = math.max(0, MIN_SAMPLES - n) }
    end
    add("overall", "quest average", T.overall)
    add("gap", "walk between quests", T.gap)
    add("zone", "zone travel", T.zone)
    add("login", "login", T.login)
    local timed = 0
    for _, q in pairs(T.quests or {}) do
        if (q.n or 0) > 0 then timed = timed + 1 end
    end
    return out, timed
end

function Planner.LoginMinutes(db, s)
    s = s or GetSettings(db)
    local l = s.useMeasuredTimes and db and db.timing and db.timing.login
    if l and (l.n or 0) >= MIN_SAMPLES and l.avg then return l.avg / 60, true end
    return s.minutesPerLogin, false
end

-- Estimated minutes for this alt to do this quest, including the walk from
-- the previous quest. Returns minutes, source ("quest" | "average" |
-- "setting"), gapMinutes (the walk part; Build drops it for the first quest
-- of a zone, which is covered by the per-zone travel setting).
-- Elite / world boss quests and Special Assignments usually take longer
-- than a normal world quest.
local function IsLongQuest(db, questID)
    local q = questID and db and db.quests and db.quests[questID]
    return q and (q.elite or q.special or q.worldBoss) and true or false
end
Planner.IsLongQuest = IsLongQuest

-- Estimate, best source first:
--   1. "quest"   - this quest's own measured time (scaled by the alt's speed)
--   2. "manual"  - minutes the user set for this quest (db.manualMinutes)
--   3. "setting" - minutesPerQuestLong for elite / boss / SA quests
--   4. "average" - the overall measured average (mostly normal quests)
--   5. "setting" - minutesPerQuest
function Planner.QuestMinutes(db, charKey, questID, s)
    s = s or GetSettings(db)
    local T = db and db.timing
    local measured = s.useMeasuredTimes and T
    local char = db and db.chars and db.chars[charKey]
    local gap = (measured and T.gap and (T.gap.n or 0) >= MIN_SAMPLES and T.gap.avg) or DEFAULT_GAP

    local qs = measured and T.quests and questID and T.quests[questID]
    if qs and (qs.n or 0) > 0 then
        return (qs.avg * SpeedFactor(char) + gap) / 60, "quest", gap / 60
    end
    local man = questID and db and db.manualMinutes and db.manualMinutes[questID]
    if type(man) == "number" and man > 0 then
        return man, "manual", 0
    end
    if IsLongQuest(db, questID) then
        return s.minutesPerQuestLong, "setting", 0
    end
    if measured and T.overall and (T.overall.n or 0) >= MIN_SAMPLES then
        return (T.overall.avg * SpeedFactor(char) + gap) / 60, "average", gap / 60
    end
    return s.minutesPerQuest, "setting", 0
end

-- Sets (minutes > 0) or clears (nil / 0) the user's own estimate for a quest.
function Planner.SetManualMinutes(db, questID, minutes)
    db.manualMinutes = db.manualMinutes or {}
    if type(minutes) == "number" and minutes > 0 then
        db.manualMinutes[questID] = minutes
    else
        db.manualMinutes[questID] = nil
    end
end

---------------------------------------------------------------------------
-- Build
---------------------------------------------------------------------------

-- World bosses don't count toward a zone's Special Assignment unlock: seen
-- in-game for "Lair: Nymrissa Wavecaller" (The Coiled Isle), and forum posts
-- say outdoor world bosses don't either (not confirmed in-game yet).
-- "Lair:" in the title also catches older records saved before world bosses
-- had their own flag. If outdoor bosses turn out to count, change only
-- CountsTowardUnlock below.
local LAIR_PREFIX = "Lair:"
local function IsLair(q)
    local t = q and q.title
    return type(t) == "string" and t:sub(1, #LAIR_PREFIX) == LAIR_PREFIX
end
Planner.IsLair = IsLair

local function CountsTowardUnlock(q)
    -- Prey hunts don't count either
    return not (q.worldBoss or IsLair(q) or Planner.IsPrey(q))
end
Planner.CountsTowardUnlock = CountsTowardUnlock

-- Grouping key for a quest's zone: the zone NAME (top level, so sub-areas
-- like Slayer's Rise group with Voidstorm) set by the scanner. Records
-- saved before that fall back to their stored zone name too — falling back
-- to the map number split one zone into two runs when only some records
-- had been refreshed (seen in-game: The Coiled Isle twice).
local function ZoneKeyOf(q)
    return q.zoneKey or q.zone or q.mapID or 0
end
Planner.ZoneKeyOf = ZoneKeyOf

local function Better(a, b, loggedIn)
    -- urgent work (Step 0 = 3, rest of its zone = 2) comes first whatever
    -- the alt priority; below that the user's alt priority wins
    if a.tier ~= b.tier and max(a.tier, b.tier) >= 2 then return a.tier > b.tier end
    -- Step 0: soonest-expiring wave first, above alt priority (see AssignWaves)
    local aw, bw = a.wave or 0, b.wave or 0
    if aw ~= bw then return aw < bw end
    local ap, bp = Planner.PriorityRank(a.alt.char), Planner.PriorityRank(b.alt.char)
    if ap ~= bp then return ap > bp end
    if a.tier ~= b.tier then return a.tier > b.tier end
    -- max-level alts always come before low-level ones (user priority),
    -- otherwise a low alt with more undone quests looks "more efficient".
    if a.isMax ~= b.isMax then return a.isMax end
    if math.abs(a.rate - b.rate) > 1e-9 then return a.rate > b.rate end
    local la = loggedIn[a.alt.key] and 1 or 0
    local lb = loggedIn[b.alt.key] and 1 or 0
    if la ~= lb then return la > lb end
    if a.alt.index ~= b.alt.index then return a.alt.index < b.alt.index end
    return tostring(a.zone) < tostring(b.zone)
end

-- Groups the Step 0 bundles into waves by their soonest expiry: each wave
-- spans less than EARLY_SWITCH_GAP. SwitchAdvice sends you away from quests
-- that expire that much later than another alt's, so the plan must put those
-- alts first too: with any other order, the first alt in the plan can be one
-- that sends you straight on to the next (going in circles).
local function AssignWaves(bundles)
    local urgent = {}
    for _, b in ipairs(bundles) do
        if b.urgentRun then
            for _, q in ipairs(b.quests) do
                if not b.soonest or q.expiresAt < b.soonest then b.soonest = q.expiresAt end
            end
            urgent[#urgent + 1] = b
        end
    end
    table.sort(urgent, function(a, b) return a.soonest < b.soonest end)
    local wave, start = 0, nil
    for _, b in ipairs(urgent) do
        if not start or b.soonest - start >= Planner.EARLY_SWITCH_GAP then
            wave, start = wave + 1, b.soonest
        end
        b.wave = wave
    end
end

-- charKey (optional): the character being played. It pays no login time, and
-- other alts' quests that would expire before you could log in, fly there and
-- do them are left out.
function Planner.Build(db, now, charKey)
    db = db or ns.db or {}
    now = now or (ns.now and ns.now()) or 0
    local s = GetSettings(db)
    local urgentSecs = s.urgentHours * 3600
    local mpq = s.minutesPerQuest
    local travel = Planner.TravelMinutes(db, s)
    local loginCost = Planner.LoginMinutes(db, s)
    local budget, budgetInfo = Planner.BudgetNow(db, s, now)

    local alts = EligibleAlts(db, s)
    local cands = Planner.Candidates(db, now, s)

    local totals = {
        gold = 0, minutes = 0, goldLater = 0,
        urgentQuestCount = 0, questsAvailable = #cands, altsEligible = #alts,
        urgentGold = 0, urgentAlts = 0,
        allGold = 0, allMinutes = 0,
        overBudgetQuests = 0,
    }
    -- plan.urgent = "Step 0": every expiring quest, grouped by the alt that
    -- still needs it. Those quests are not repeated in plan.steps.
    local plan = { steps = {}, urgent = { steps = {} }, totals = totals, advice = {}, budget = budgetInfo }

    -- 1. bundles: one per (alt, zone, run) with the quests that alt has not
    --    done. Urgent quests get their own "urgent run" bundle per zone.
    --    (Special Assignments stay in the zone's normal run: they need 3
    --    other quests there first.)
    local bundles = {}
    local urgentSeen, urgentAltSeen = {}, {}
    local urgentInZone = {} -- alt.key|zoneKey -> urgent quests done in Step 0
    local urgentUnlockInZone = {} -- same, without world bosses (they don't count toward SA unlocks)
    -- where the current character is (scanner: db.here), if fresh (30 min)
    local here = db.here
    local hereChar, hereKey
    if type(here) == "table" and here.charKey and here.zoneKey
        and (now - (here.at or 0)) < 1800 then
        hereChar, hereKey = here.charKey, here.zoneKey
    end
    local minCopper = (s.minGold or 0) * 10000
    for _, alt in ipairs(alts) do
        local byZone = {}
        for _, c in ipairs(cands) do
            -- this alt's reward (low-level alts: their own scan's)
            local gold = GoldFor(alt.char, c.id, c.q, minCopper, alt.key)
            local q = c.q
            local mins, src, gapMins
            if gold then mins, src, gapMins = Planner.QuestMinutes(db, alt.key, c.id, s) end
            local inTime = not gold or not charKey or alt.key == charKey
                or (q.expiresAt - now) >= (loginCost + travel + mins - (gapMins or 0)) * 60
            if gold and inTime and not IsDone(alt.char, c.id) then
                local zk = ZoneKeyOf(q)
                local urgent = (q.expiresAt - now) <= urgentSecs
                local urgentRun = urgent and not q.special
                local bk = tostring(zk) .. (urgentRun and "|u" or "|n")
                local b = byZone[bk]
                if not b then
                    b = {
                        alt = alt,
                        zoneKey = zk,
                        urgentRun = urgentRun,
                        zone = q.zone or ("Map " .. tostring(q.mapID or "?")),
                        mapID = q.mapID,
                        quests = {}, gold = 0, urgentGold = 0,
                    }
                    byZone[bk] = b
                    bundles[#bundles + 1] = b
                end
                if urgentRun then
                    local k = alt.key .. "|" .. tostring(zk)
                    urgentInZone[k] = (urgentInZone[k] or 0) + 1
                    -- world bosses don't count toward a Special Assignment unlock
                    if CountsTowardUnlock(q) then
                        urgentUnlockInZone[k] = (urgentUnlockInZone[k] or 0) + 1
                    end
                end
                -- full minutes for now; the walk to whichever quest ends up
                -- first in the zone is dropped once the route order is known
                if q.special then
                    b.special = true
                    if not urgent then b.specialGold = (b.specialGold or 0) + gold end
                end
                b.quests[#b.quests + 1] = {
                    special = q.special,
                    minutes = mins,
                    gapMins = gapMins or 0,
                    timeSource = src,
                    questID = c.id,
                    title = q.title or ("Quest " .. tostring(c.id)),
                    gold = gold,
                    expiresAt = q.expiresAt,
                    urgent = urgent,
                    mapID = q.wpMapID or q.mapID,
                    x = q.x, y = q.y,
                    subzone = q.subzone,
                    worldBoss = q.worldBoss,
                }
                b.gold = b.gold + gold
                if urgent then
                    b.urgentGold = b.urgentGold + gold
                end
                if urgentRun then -- Step 0 (Special Assignments aren't in it)
                    totals.urgentGold = totals.urgentGold + gold
                    urgentSeen[c.id] = true
                    urgentAltSeen[alt.key] = true
                end
            end
        end
    end
    for _ in pairs(urgentSeen) do totals.urgentQuestCount = totals.urgentQuestCount + 1 end
    for _ in pairs(urgentAltSeen) do totals.urgentAlts = totals.urgentAlts + 1 end

    -- walk each zone's quests as a short path (nearest next) instead of by
    -- expiry; Special Assignments are moved last afterwards
    for _, b in ipairs(bundles) do
        b.quests = Planner.OrderByRoute(b.quests)
    end

    -- every stored copy of each Special Assignment, by title (the locked
    -- map-icon record and the real quest record): an alt's unlock count may
    -- be saved under either
    local saCopies = {}
    for key, rec in pairs(db.quests or {}) do
        if type(rec) == "table" and rec.special and rec.title then
            local t = saCopies[rec.title]
            if not t then t = {}; saCopies[rec.title] = t end
            t[#t + 1] = key
        end
    end

    -- Special Assignments unlock per character after SA_UNLOCK world quests in
    -- their zone: put them last in the run, and if the run plus the alt's
    -- earlier completions in that zone are short, add extra (non-gold) WQs.
    for _, b in ipairs(bundles) do
        if b.special then
            -- urgent quests this alt does in the zone in Step 0 count too
            -- (world bosses excluded)
            local others = urgentUnlockInZone[b.alt.key .. "|" .. tostring(b.zoneKey)] or 0
            for _, q in ipairs(b.quests) do
                -- world bosses don't count toward the unlock
                if not q.special and CountsTowardUnlock(q) then others = others + 1 end
            end
            local doneHere = 0
            for id in pairs(b.alt.char.completed or {}) do
                local dq = db.quests and db.quests[id]
                if dq and not dq.special and CountsTowardUnlock(dq) and ZoneKeyOf(dq) == b.zoneKey then
                    doneHere = doneHere + 1
                end
            end
            local need = SA_UNLOCK - others - doneHere
            -- the scan read this alt's real remaining count from the map
            -- tooltip ("Complete N world quests in <zone> to unlock"): that
            -- already includes its earlier completions; the run counts down
            local saNeed = b.alt.char.saNeed
            for _, q in ipairs(b.quests) do
                local n = q.special and saNeed and saNeed[q.questID]
                if n == nil and q.special and saNeed then
                    -- the plan may show the real quest (an alt that unlocked
                    -- it stored it) while this alt's count was read from the
                    -- locked map icon's copy: same Special Assignment, by title
                    for _, key in ipairs(saCopies[q.title or ""] or {}) do
                        if saNeed[key] ~= nil then n = saNeed[key]; break end
                    end
                end
                if type(n) == "number" then
                    -- others = this run's quests in the zone + its Step 0 ones
                    need = n - others
                    b.unlockRemaining = n > 0 and n or nil -- the game's own number
                    break
                end
            end
            if need > 0 then
                local per = Planner.QuestMinutes(db, b.alt.key, nil, s)
                b.unlockExtra = need
                b.questMinutes = (b.questMinutes or 0) + need * per
            end
            -- stable reorder: Special Assignments after the zone's other quests
            local normal, sa = {}, {}
            for _, q in ipairs(b.quests) do
                if q.special then
                    q.unlockNeed = need > 0 and need or nil
                    -- known from the map tooltip: the game's count, shown as is
                    q.unlockRemaining = b.unlockRemaining
                    sa[#sa + 1] = q
                else
                    normal[#normal + 1] = q
                end
            end
            for _, q in ipairs(sa) do normal[#normal + 1] = q end
            b.quests = normal
        end
    end

    for _, b in ipairs(bundles) do
        -- final order known: sum quest minutes, dropping the walk to the
        -- first quest (getting into the zone is minutesPerZoneTravel)
        for i, q in ipairs(b.quests) do
            if i == 1 then q.minutes = q.minutes - (q.gapMins or 0) end
            b.questMinutes = (b.questMinutes or 0) + q.minutes
        end
        -- the rest of a zone where this alt has a Step 0 quest: do it right
        -- after Step 0, while already there (no second flight)
        b.followsUrgent = (not b.urgentRun)
            and (urgentInZone[b.alt.key .. "|" .. tostring(b.zoneKey)] or 0) > 0 or nil
        -- the zone the current character is standing in (db.here, set by the
        -- scanner; sub-areas count as their zone): do it first, no flight.
        -- Unlike followsUrgent this still holds after the urgent quest there
        -- is done (seen in-game: Voidstorm lost priority after Slayer's Rise).
        b.hereNow = (not b.urgentRun) and hereKey ~= nil
            and b.alt.key == hereChar and b.zoneKey == hereKey or nil
        b.minutes = (b.questMinutes or 0) + ((b.followsUrgent or b.hereNow) and 0 or travel)
        b.urgent = b.urgentGold > 0
        -- tiers: 3 = urgent run (Step 0); 2 = rest of an urgent quest's zone,
        -- or the zone you're in; 1 = Special Assignment run (weekly cache
        -- with crests/gear, worth more than its direct gold shows); 0 = rest
        b.tier = b.urgentRun and 3 or ((b.followsUrgent or b.hereNow) and 2) or (b.special and 1) or 0
        b.isMax = IsMax(b.alt.char)
        local tierGold = b.gold
        if b.tier == 1 then tierGold = b.urgentGold + (b.specialGold or 0) end
        b.rate = tierGold / max(b.minutes, 1e-6)
    end

    -- 2. greedy ordering: urgent first, then gold/min; ties favour alts that
    --    are already logged in, then the alt sort order.
    AssignWaves(bundles)
    local remaining = bundles
    local loggedIn, allLogged = {}, {}
    if charKey then loggedIn[charKey] = true end
    local spent = 0
    local stepByKey = {}
    local altAll = {} -- key -> { gold, minutes } if one character did everything

    while #remaining > 0 do
        local bestI = 1
        for i = 2, #remaining do
            if Better(remaining[i], remaining[bestI], loggedIn) then bestI = i end
        end
        local b = table.remove(remaining, bestI)
        local key = b.alt.key

        -- all-in totals (ignore budget)
        local allLogin = allLogged[key] and 0 or loginCost
        allLogged[key] = true
        totals.allGold = totals.allGold + b.gold
        totals.allMinutes = totals.allMinutes + b.minutes + allLogin
        local aa = altAll[key]
        if not aa then aa = { gold = 0, minutes = 0, alt = b.alt }; altAll[key] = aa end
        aa.gold = aa.gold + b.gold
        aa.minutes = aa.minutes + b.minutes + allLogin

        -- budget
        local cost = b.minutes + (loggedIn[key] and 0 or loginCost)
        local later = budget > 0 and (spent + cost > budget)
        -- today's time counts down while you play: don't cut off the zone
        -- you're in partway (it may run over if it started in time)
        if later and budgetInfo.source == "today" and not budgetInfo.timeUp and spent < budget
            and key == hereChar and hereKey ~= nil and b.zoneKey == hereKey then
            later = false
        end

        local section = b.urgentRun and plan.urgent.steps or plan.steps
        local sk = (b.urgentRun and "u|" or "n|") .. key
        local step = stepByKey[sk]
        if not step then
            local c = b.alt.char
            step = {
                charKey = key,
                charName = c.name or key,
                class = c.class,
                level = c.level or 0,
                isMax = IsMax(c),
                urgent = b.urgentRun or nil,
                minutes = 0, gold = 0, goldLater = 0,
                bundles = {},
            }
            stepByKey[sk] = step
            section[#section + 1] = step
        end

        if later then
            step.goldLater = step.goldLater + b.gold
            totals.goldLater = totals.goldLater + b.gold
            totals.laterQuests = (totals.laterQuests or 0) + #b.quests
            if b.urgent then
                for _, q in ipairs(b.quests) do
                    if q.urgent then totals.overBudgetQuests = totals.overBudgetQuests + 1 end
                end
            end
        else
            spent = spent + cost
            loggedIn[key] = true
            step.minutes = step.minutes + cost
            step.gold = step.gold + b.gold
            totals.gold = totals.gold + b.gold
            totals.minutes = totals.minutes + cost
        end

        step.bundles[#step.bundles + 1] = {
            zone = b.zone,
            zoneKey = b.zoneKey,
            mapID = b.mapID,
            minutes = b.minutes,
            gold = b.gold,
            urgent = b.urgent,
            special = b.special,
            unlockExtra = b.unlockExtra,
            followsUrgent = b.followsUrgent,
            hereNow = b.hereNow,
            later = later,
            overBudget = later and b.urgent or false,
            quests = b.quests,
        }
    end

    do
        local u = plan.urgent
        u.gold, u.minutes, u.goldLater, u.quests = 0, 0, 0, 0
        for _, step in ipairs(u.steps) do
            u.gold = u.gold + step.gold
            u.minutes = u.minutes + step.minutes
            u.goldLater = u.goldLater + step.goldLater
            for _, b in ipairs(step.bundles) do u.quests = u.quests + #b.quests end
        end
    end

    -- 3. advice
    local advice = plan.advice
    if s.paused then
        advice[#advice + 1] = "Paused: no reminders, alerts or timer window. Click Pause again (or /goldwq pause) to resume."
    end
    if #alts == 0 then
        advice[#advice + 1] = "No eligible alts yet. Log in on each alt (max level by default) so its world quests and completions get recorded."
    end
    -- most important first: the Plan tab only has room for the first few
    if budgetInfo.timeUp then
        local n = totals.laterQuests or 0
        local line = "Time's up for today."
        if n > 0 then
            line = line .. string.format(" %d %s (~%s) still open", n, n == 1 and "quest" or "quests",
                GoldText(totals.goldLater))
            if totals.overBudgetQuests > 0 then
                line = line .. string.format(", %d urgent", totals.overBudgetQuests)
            end
            line = line .. "."
        end
        advice[#advice + 1] = line .. " Click Time (or /goldwq time) for more."
    elseif budget > 0 and totals.allGold > 0 then
        local line = budgetInfo.source == "today"
            and string.format("Within your ~%s left today: ~%s.", Planner.FormatMinutes(budget), GoldText(totals.gold))
            or string.format("Within your %d-min budget: ~%s.", Round(budget), GoldText(totals.gold))
        if totals.goldLater <= 0 then
            line = line .. " Everything fits."
        elseif totals.overBudgetQuests > 0 then
            line = line .. string.format(" %d urgent %s will expire unfinished.",
                totals.overBudgetQuests, totals.overBudgetQuests == 1 and "quest" or "quests")
        else
            line = line .. " Remaining quests last long enough for later sessions."
        end
        advice[#advice + 1] = line
    end

    if totals.urgentQuestCount > 0 then
        local n = totals.urgentQuestCount
        advice[#advice + 1] = string.format(
            "%d gold %s within %gh (%s, %d %s): do these first (Step 0).",
            n, n == 1 and "quest expires" or "quests expire", s.urgentHours,
            GoldText(totals.urgentGold), totals.urgentAlts,
            totals.urgentAlts == 1 and "alt" or "alts")
    end

    local stale = {}
    for _, a in ipairs(alts) do
        local ls = a.char.lastScan
        if not ls or (now - ls) > STALE_SECONDS then stale[#stale + 1] = a.char.name or a.key end
    end
    if #stale > 0 then
        local names = table.concat(stale, ", ", 1, math.min(3, #stale))
        if #stale > 3 then names = names .. string.format(" and %d more", #stale - 3) end
        advice[#advice + 1] = string.format("Log in %s to refresh %s completions.", names,
            #stale == 1 and "its" or "their")
    end

    local hidden, hiddenBy = Planner.HiddenByFilters(db, now, s)
    totals.hiddenByFilters = hidden
    if hidden > 0 then
        local parts = {}
        for name, n in pairs(hiddenBy) do parts[#parts + 1] = name .. " " .. n end
        table.sort(parts)
        advice[#advice + 1] = string.format(
            "%d gold %s hidden (%s) - change in Options or on the Quests tab.",
            hidden, hidden == 1 and "quest" or "quests", table.concat(parts, ", "))
    end
    -- quests seen by the last scan whose rewards hadn't loaded yet aren't
    -- in the plan; say so while it's recent (they join once loaded)
    local pr = db.pendingRewards
    if type(pr) == "table" and (pr.count or 0) > 0 and pr.at and (now - pr.at) < 600 then
        advice[#advice + 1] = string.format(
            "%d %s still loading rewards - they join the plan once loaded (Scan now retries).",
            pr.count, pr.count == 1 and "quest is" or "quests are")
    end
    if #cands == 0 and hidden == 0 then
        advice[#advice + 1] = "No gold world quests known yet. Log in and run /goldwq scan."
    end

    local saCount = 0
    for _, c in ipairs(cands) do
        if c.q.special then saCount = saCount + 1 end
    end
    totals.specialCount = saCount
    if saCount > 0 then
        advice[#advice + 1] = string.format(
            "%d Special %s active (weekly cache; each alt unlocks it with world quests in its zone).",
            saCount, saCount == 1 and "Assignment" or "Assignments")
    end

    if totals.allGold > 0 then
        local perHour = totals.allMinutes > 0 and (totals.allGold / totals.allMinutes * 60) or 0
        advice[#advice + 1] = string.format(
            "Every gold WQ on every alt: ~%s in ~%s (~%s/hour).",
            GoldText(totals.allGold), Planner.FormatMinutes(totals.allMinutes), GoldText(perHour))

        local best
        for _, aa in pairs(altAll) do
            if not best
                or aa.gold > best.gold
                or (aa.gold == best.gold and aa.minutes < best.minutes)
                or (aa.gold == best.gold and aa.minutes == best.minutes and aa.alt.index < best.alt.index) then
                best = aa
            end
        end
        if best then
            advice[#advice + 1] = string.format(
                "Best single character: %s (~%s, ~%s).",
                best.alt.char.name or best.alt.key, GoldText(best.gold), Planner.FormatMinutes(best.minutes))
        end
    end

    return plan
end
