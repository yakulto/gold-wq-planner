-- Plain Lua 5.1 tests for Planner.lua.  Run from the addon folder:
--   lua tests/planner_spec.lua
local base = (arg and arg[0] or ""):match("^(.*)[/\\]") or "."
local ns = {}
local chunk = assert(loadfile(base .. "/../Planner.lua"))
chunk("GoldWQPlanner", ns)
local P = ns.Planner

local NOW = 1000000
local H = 3600
local G = 10000 -- copper per gold

local passed, failed = 0, 0
local function check(cond, msg)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL: " .. msg)
    end
end
local function eq(a, b, msg)
    check(a == b, msg .. " (expected " .. tostring(b) .. ", got " .. tostring(a) .. ")")
end

local function newDB(settings)
    return { settings = settings or {}, chars = {}, quests = {} }
end
local function addChar(db, key, o)
    o = o or {}
    local c = {
        name = o.name or key, class = o.class or "WARRIOR",
        level = o.level or 90, maxLevel = o.maxLevel or 90,
        include = o.include, wqUnlocked = o.wqUnlocked ~= false,
        lastScan = o.lastScan or NOW, completed = o.completed or {},
        rewards = o.rewards,
    }
    db.chars[key] = c
    return c
end
local function addQuest(db, id, o)
    local q = {
        title = o.title or ("Q" .. id), mapID = o.mapID or 1, zone = o.zone or "Zone1",
        gold = (o.gold or 100) * G, expiresAt = NOW + (o.hours or 48) * H,
        elite = o.elite, pvp = o.pvp, petBattle = o.petBattle,
        profession = o.profession, dungeon = o.dungeon, special = o.special,
    }
    db.quests[id] = q
    return q
end
local function questIds(step)
    local ids = {}
    for _, b in ipairs(step.bundles) do
        for _, q in ipairs(b.quests) do ids[q.questID] = true end
    end
    return ids
end
-- All steps in display order: Step 0 (urgent) first, then the regular steps.
local function allSteps(plan)
    local out = {}
    for _, s in ipairs(plan.urgent.steps) do out[#out + 1] = s end
    for _, s in ipairs(plan.steps) do out[#out + 1] = s end
    return out
end
-- One alt's bundles across Step 0 and its regular step, in display order.
local function stepFor(plan, key)
    local merged
    for _, s in ipairs(allSteps(plan)) do
        if s.charKey == key then
            merged = merged or { charKey = key, bundles = {} }
            for _, b in ipairs(s.bundles) do merged.bundles[#merged.bundles + 1] = b end
        end
    end
    return merged
end
local function adviceHas(plan, pattern)
    for _, a in ipairs(plan.advice) do
        if a:find(pattern) then return true end
    end
    return false
end

-- 1. urgent quests go to Step 0 (plan.urgent), not the alt's regular step,
--    even when non-urgent pays more per minute
do
    local db = newDB()
    addChar(db, "A-R")
    addQuest(db, 1, { gold = 100, hours = 2, mapID = 1, zone = "Urgent" })
    addQuest(db, 2, { gold = 5000, hours = 72, mapID = 2, zone = "Rich" })
    local plan = P.Build(db, NOW)
    eq(#plan.urgent.steps, 1, "one alt in Step 0")
    local u = plan.urgent.steps[1]
    check(u.urgent == true, "Step 0 step flagged urgent")
    eq(u.bundles[1].zone, "Urgent", "urgent zone in Step 0")
    check(u.bundles[1].urgent == true, "urgent bundle flagged")
    eq(#plan.steps[1].bundles, 1, "regular step has only the non-urgent zone")
    eq(plan.steps[1].bundles[1].zone, "Rich", "non-urgent zone in regular step")
    eq(plan.urgent.gold, 100 * G, "Step 0 gold total")
    eq(plan.urgent.quests, 1, "Step 0 quest count")
    eq(plan.totals.urgentQuestCount, 1, "one urgent quest")
end

-- 1c. urgent and non-urgent quests in the same zone are split: the urgent
--     one is done in Step 0, the rest later in that alt's regular run
do
    local db = newDB()
    addChar(db, "A-R")
    addChar(db, "B-R")
    addQuest(db, 1, { gold = 100, hours = 2, mapID = 1, zone = "Z" })
    addQuest(db, 2, { gold = 100, hours = 72, mapID = 1, zone = "Z" })
    local plan = P.Build(db, NOW)
    eq(#plan.urgent.steps, 2, "both alts in Step 0")
    for _, s in ipairs(plan.urgent.steps) do
        local ids = questIds(s)
        check(ids[1] and not ids[2], "Step 0 holds only the urgent quest (" .. s.charKey .. ")")
    end
    for _, s in ipairs(plan.steps) do
        local ids = questIds(s)
        check(ids[2] and not ids[1], "regular step holds only the non-urgent quest (" .. s.charKey .. ")")
    end
end

-- 1b. non-urgent bundles ordered by gold per minute
do
    local db = newDB()
    addChar(db, "A-R")
    addQuest(db, 1, { gold = 100, mapID = 1, zone = "Poor" })
    addQuest(db, 2, { gold = 900, mapID = 2, zone = "Rich" })
    local plan = P.Build(db, NOW)
    eq(plan.steps[1].bundles[1].zone, "Rich", "higher gold/min first")
end

-- 2. completed quests excluded per alt
do
    local db = newDB()
    addChar(db, "A-R", { completed = { [1] = NOW + 100 } })
    addChar(db, "B-R", { level = 89, include = true, maxLevel = 90, rewards = { [1] = 100 * G, [2] = 100 * G } })
    addQuest(db, 1, {})
    addQuest(db, 2, {})
    local plan = P.Build(db, NOW)
    local a, b = questIds(stepFor(plan, "A-R")), questIds(stepFor(plan, "B-R"))
    check(not a[1] and a[2], "A skips completed quest 1, keeps 2")
    check(b[1] and b[2], "B still has both")
    eq(plan.totals.gold, 300 * G, "total gold = 1 + 2 quests")
end

-- 3. low-level alt rules
do
    local db = newDB()
    addChar(db, "Max-R")
    addChar(db, "Low-R", { level = 50, rewards = { [1] = 100 * G } })
    addChar(db, "LowIn-R", { level = 40, include = true, rewards = { [1] = 100 * G } })
    addChar(db, "MaxOut-R", { include = false })
    addQuest(db, 1, {})
    local plan = P.Build(db, NOW)
    check(stepFor(plan, "Max-R") ~= nil, "max alt in plan")
    check(stepFor(plan, "Low-R") == nil, "low alt excluded by default")
    check(stepFor(plan, "LowIn-R") ~= nil, "low alt with include=true in plan")
    check(stepFor(plan, "MaxOut-R") == nil, "max alt with include=false excluded")
    eq(plan.totals.altsEligible, 2, "two eligible alts")

    db.settings.includeLowLevel = true
    plan = P.Build(db, NOW)
    check(stepFor(plan, "Low-R") ~= nil, "low alt included via includeLowLevel")
    check(stepFor(plan, "MaxOut-R") == nil, "explicit false still wins")
end

-- 4. wqUnlocked required, unless the user ticked the alt (include = true)
do
    local db = newDB()
    addChar(db, "Locked-R", { wqUnlocked = false })
    addQuest(db, 1, {})
    local plan = P.Build(db, NOW)
    eq(#plan.steps, 0, "no steps for locked alts")
    eq(plan.totals.altsEligible, 0, "no eligible alts")
    check(adviceHas(plan, "No eligible alts"), "advice explains no eligible alts")

    addChar(db, "LockedIn-R", { wqUnlocked = false, include = true })
    plan = P.Build(db, NOW)
    check(stepFor(plan, "LockedIn-R") ~= nil, "ticked alt planned even without seen WQs")
    check(stepFor(plan, "Locked-R") == nil, "unticked locked alt still excluded")
end

-- 5. type filters
do
    local db = newDB()
    addChar(db, "A-R")
    addQuest(db, 1, { pvp = true })
    addQuest(db, 2, { petBattle = true })
    addQuest(db, 3, { profession = true })
    addQuest(db, 4, { elite = true })
    addQuest(db, 5, { dungeon = true })
    addQuest(db, 6, {})
    local ids = questIds(P.Build(db, NOW).steps[1])
    check(not ids[1] and not ids[2] and not ids[3] and not ids[5], "pvp/pet/prof/dungeon excluded by default")
    check(ids[4] and ids[6], "elite and plain quests kept by default")

    db.settings = { excludePvP = false, excludePetBattle = false, excludeProfession = false,
                    excludeElite = true, excludeDungeon = false }
    ids = questIds(P.Build(db, NOW).steps[1])
    check(ids[1] and ids[2] and ids[3] and ids[5] and ids[6], "filters off keeps those types")
    check(not ids[4], "excludeElite removes elite")
end

-- 5b. minGold
do
    local db = newDB({ minGold = 500 })
    addChar(db, "A-R")
    addQuest(db, 1, { gold = 100 })
    addQuest(db, 2, { gold = 500 })
    local ids = questIds(P.Build(db, NOW).steps[1])
    check(not ids[1] and ids[2], "minGold threshold applied")
end

-- 5c. zero / unknown gold never planned
do
    local db = newDB()
    addChar(db, "A-R")
    addQuest(db, 1, { gold = 0 })
    local q = addQuest(db, 2, {})
    q.gold = nil
    eq(#P.Build(db, NOW).steps, 0, "gold 0 / nil quests not planned")
end

-- 6. expired quests ignored
do
    local db = newDB()
    addChar(db, "A-R")
    addQuest(db, 1, { hours = -1 })
    addQuest(db, 2, { hours = 5 })
    local plan = P.Build(db, NOW)
    local ids = questIds(stepFor(plan, "A-R"))
    check(not ids[1] and ids[2], "expired quest ignored")
    eq(plan.totals.questsAvailable, 1, "questsAvailable counts only live quests")
end

-- 7. budget: overflow goes to later, urgent overflow flagged
do
    -- costs: urgent zone 1 quest = 4 + 3 = 7, +2 login = 9; other zone = 7
    local db = newDB({ dailyBudgetMinutes = 10 })
    addChar(db, "A-R")
    addQuest(db, 1, { gold = 100, hours = 2, mapID = 1, zone = "Urgent" })
    addQuest(db, 2, { gold = 100, hours = 72, mapID = 2, zone = "Slow" })
    local plan = P.Build(db, NOW)
    local b = stepFor(plan, "A-R").bundles
    check(b[1].later == false and b[1].urgent, "urgent bundle fits budget")
    check(b[2].later == true and b[2].overBudget == false, "non-urgent overflow is later, not over budget")
    eq(plan.totals.gold, 100 * G, "only in-budget gold counted")
    eq(plan.totals.goldLater, 100 * G, "later gold tracked")
    eq(plan.totals.minutes, 9, "minutes include login once")
    eq(plan.totals.overBudgetQuests, 0, "no over-budget urgent quests")
    check(adviceHas(plan, "budget"), "budget advice present")
    check(adviceHas(plan, "later sessions"), "advice mentions later sessions")

    db.settings.dailyBudgetMinutes = 5
    plan = P.Build(db, NOW)
    b = stepFor(plan, "A-R").bundles
    check(b[1].urgent and b[1].later and b[1].overBudget, "urgent bundle over budget is flagged")
    eq(plan.totals.overBudgetQuests, 1, "one urgent quest will expire")
    eq(plan.totals.gold, 0, "nothing fits")
    check(adviceHas(plan, "expire unfinished"), "advice warns about expiring quests")
end

-- 7b. today's time: an end time that counts down, replaces the fixed budget
do
    -- costs: urgent zone = 4 + 3 = 7, +2 login = 9; other zone = 7
    local db = newDB({ dailyBudgetMinutes = 60 })
    addChar(db, "A-R")
    addQuest(db, 1, { gold = 100, hours = 2, mapID = 1, zone = "Urgent" })
    addQuest(db, 2, { gold = 100, hours = 72, mapID = 2, zone = "Slow" })
    local reset = NOW + 10 * H
    -- 10 minutes from now: only the urgent zone fits
    P.SetToday(db, NOW, reset, { kind = "mins", mins = 10 })
    eq(db.today.untilAt, NOW + 600, "10m -> end time")
    local plan = P.Build(db, NOW)
    local b = stepFor(plan, "A-R").bundles
    check(b[1].later == false and b[2].later == true, "today's 10 min replace the fixed 60")
    eq(plan.budget.source, "today", "plan says it's today's time")
    check(adviceHas(plan, "left today"), "advice: left today")
    -- 5 minutes later only 5 are left: nothing fits now
    plan = P.Build(db, NOW + 300)
    b = stepFor(plan, "A-R").bundles
    check(b[1].later and b[1].overBudget, "counts down: urgent no longer fits")
    -- after the end time: time's up
    plan = P.Build(db, NOW + 700)
    check(plan.budget.timeUp, "time's up after the end time")
    eq(plan.totals.gold, 0, "nothing planned when time's up")
    eq(plan.totals.laterQuests, 2, "both quests later")
    check(adviceHas(plan, "Time's up"), "advice: time's up")
    eq(P.NextLogin(plan, "A-R"), nil, "no next-login work when time's up")
    -- no limit today, even with a fixed budget set
    P.SetToday(db, NOW, reset, { kind = "none" })
    plan = P.Build(db, NOW)
    eq(plan.totals.goldLater, 0, "no limit: everything fits")
    eq(db.todayLast.kind, "none", "last choice remembered")
    -- until a clock time
    P.SetToday(db, NOW, reset, { kind = "until", at = NOW + 2 * H, clock = { h = 22, m = 30 } })
    local mins, info = P.BudgetNow(db, P.GetSettings(db), NOW)
    check(math.abs(mins - 120) < 0.01 and info.untilAt == NOW + 2 * H, "until: 2h left")
    eq(db.todayLast.clock.h, 22, "until keeps its clock time for tomorrow")
    -- lapses at the daily reset: back to the fixed budget
    mins, info = P.BudgetNow(db, P.GetSettings(db), reset + 1)
    eq(mins, 60, "after reset: fixed budget again")
    eq(info.source, "fixed", "source fixed")
    eq(P.TodayValid(db, reset + 1), nil, "today lapsed")
    -- no fixed budget either: unlimited
    db.settings.dailyBudgetMinutes = 0
    mins = P.BudgetNow(db, P.GetSettings(db), reset + 1)
    eq(mins, 0, "nothing set: unlimited")
end

-- clock parsing for "Until"
do
    local function hm(t) local h, m = P.ParseClock(t); return h and string.format("%02d:%02d", h, m) or "nil" end
    eq(hm("22:30"), "22:30", "22:30")
    eq(hm("2230"), "22:30", "2230")
    eq(hm("930"), "09:30", "930")
    eq(hm("22"), "22:00", "22")
    eq(hm("10:30pm"), "22:30", "10:30pm")
    eq(hm("10 PM"), "22:00", "10 PM")
    eq(hm("12am"), "00:00", "12am")
    eq(hm("12:15pm"), "12:15", "12:15pm")
    eq(hm("9.45"), "09:45", "9.45")
    eq(hm("25:00"), "nil", "25:00 rejected")
    eq(hm("13pm"), "nil", "13pm rejected")
    eq(hm("abc"), "nil", "text rejected")
    eq(hm("22:75"), "nil", "minutes > 59 rejected")
    -- ClockTarget with a fake clock: now = 20:00 on day 1
    local function fdate(_, ts)
        local secs = ts % 86400
        return { year = 2026, month = 1, day = 1 + math.floor(ts / 86400), hour = math.floor(secs / 3600),
                 min = math.floor(secs % 3600 / 60), sec = secs % 60 }
    end
    local function ftime(t) return (t.day - 1) * 86400 + t.hour * 3600 + t.min * 60 + t.sec end
    local now = 20 * H
    eq(P.ClockTarget(now, 22, 30, fdate, ftime), 22 * H + 1800, "later today")
    eq(P.ClockTarget(now, 1, 0, fdate, ftime), 86400 + H, "01:00 late at night: tomorrow")
    eq(P.ClockTarget(now, 19, 0, fdate, ftime), nil, "an hour ago: already past")
    eq(P.ClockTarget(now, 10, 30, fdate, ftime, true), 22 * H + 1800, "10:30 typed at 20:00 means 22:30")
    eq(P.ClockTarget(now, 10, 30, fdate, ftime, false), nil, "10:30am at 20:00: past, tomorrow is > 12h")
    eq(P.ClockTarget(23 * H, 16, 59, fdate, ftime), nil, "16:59 at 23:00: past, not tomorrow")
    eq(P.ClockTarget(now, 1, 0, fdate, ftime, true), 86400 + H, "1:00 typed at 20:00: 13:00 past, so tomorrow 01:00")
    local _, _, amb = P.ParseClock("10:30")
    check(amb, "10:30 is ambiguous")
    _, _, amb = P.ParseClock("22:30")
    check(not amb, "22:30 is not")
    _, _, amb = P.ParseClock("10:30pm")
    check(not amb, "10:30pm is not")
end

-- today's time: the zone you're in may run over instead of being cut off
do
    local db = newDB()
    addChar(db, "A-R")
    addQuest(db, 1, { gold = 100, hours = 72, mapID = 1, zone = "Here" })
    addQuest(db, 2, { gold = 100, hours = 72, mapID = 1, zone = "Here" })
    addQuest(db, 3, { gold = 900, hours = 72, mapID = 2, zone = "Away" })
    -- zone "Here" costs 4+4+3 = 11 (+2 login); only 5 minutes left
    P.SetToday(db, NOW - 3000, NOW + 10 * H, { kind = "mins", mins = 55 })
    local plan = P.Build(db, NOW)
    local function laterOf(zone)
        for _, s in ipairs(allSteps(plan)) do
            for _, b in ipairs(s.bundles) do if b.zone == zone then return b.later end end
        end
    end
    check(laterOf("Here") and laterOf("Away"), "not in the zone: both later with 5 min left")
    db.here = { charKey = "A-R", zoneKey = "Here", at = NOW }
    plan = P.Build(db, NOW)
    eq(laterOf("Here"), false, "standing in it: the zone runs over")
    eq(laterOf("Away"), true, "the next zone doesn't")
    -- time up: nothing runs over
    plan = P.Build(db, NOW + 400)
    eq(laterOf("Here"), true, "time's up: even the zone you're in is later")
end

-- 8. totals add up
do
    local db = newDB({ dailyBudgetMinutes = 20 })
    addChar(db, "A-R")
    addChar(db, "B-R", { level = 89 , include = true,
        rewards = { 100 * G, 200 * G, 300 * G, 400 * G, 500 * G, 600 * G } })
    for i = 1, 6 do
        addQuest(db, i, { gold = 100 * i, hours = (i % 2 == 0) and 3 or 50, mapID = (i % 3) + 1, zone = "Z" .. ((i % 3) + 1) })
    end
    local plan = P.Build(db, NOW)
    local g, m, gl = 0, 0, 0
    for _, s in ipairs(allSteps(plan)) do
        local sg, sgl = 0, 0
        for _, b in ipairs(s.bundles) do
            local qg = 0
            for _, q in ipairs(b.quests) do qg = qg + q.gold end
            eq(qg, b.gold, "bundle gold equals its quests")
            if b.later then sgl = sgl + b.gold else sg = sg + b.gold end
        end
        eq(sg, s.gold, "step gold equals in-budget bundles")
        g, m, gl = g + s.gold, m + s.minutes, gl + sgl
    end
    eq(g, plan.totals.gold, "totals.gold = sum of steps")
    eq(m, plan.totals.minutes, "totals.minutes = sum of steps")
    eq(gl, plan.totals.goldLater, "totals.goldLater = sum of later bundles")
    eq(plan.totals.gold + plan.totals.goldLater, plan.totals.allGold, "gold + later = allGold")
    check(plan.totals.minutes <= 20, "minutes within budget")
    eq(plan.totals.questsAvailable, 6, "questsAvailable")
    eq(plan.totals.altsEligible, 2, "altsEligible")
end

-- 9. advice strings
do
    local db = newDB()
    addChar(db, "A-R", { name = "Alpha" })
    addChar(db, "B-R", { name = "Bravo", lastScan = NOW - 3 * 24 * H })
    addQuest(db, 1, { gold = 1000, hours = 3 })
    addQuest(db, 2, { gold = 2000, hours = 60, mapID = 2, zone = "Z2" })
    local plan = P.Build(db, NOW)
    check(adviceHas(plan, "expires? within 12h"), "urgent advice")
    check(adviceHas(plan, "do these first"), "urgent advice call to action")
    check(adviceHas(plan, "Every gold WQ on every alt"), "all-in advice")
    check(adviceHas(plan, "/hour"), "gold per hour advice")
    check(adviceHas(plan, "Best single character"), "best character advice")
    check(adviceHas(plan, "Log in Bravo to refresh"), "stale alt advice")
    check(not adviceHas(plan, "Log in Alpha"), "fresh alt not flagged stale")
    check(not adviceHas(plan, "budget"), "no budget advice without a budget")
end

-- 10. alt ordering and rest of helpers
do
    local db = newDB()
    addChar(db, "Low-R", { level = 70, include = true })
    addChar(db, "B-R", { level = 90 })
    addChar(db, "A-R", { level = 90 })
    local list = P.SortedChars(db)
    eq(list[1].key, "A-R", "max level, name order")
    eq(list[2].key, "B-R", "max level, name order 2")
    eq(list[3].key, "Low-R", "low level last")
    eq(P.GoldText(12345678900), "1,234,567g", "GoldText with commas")

    addQuest(db, 1, { gold = 10 })
    addQuest(db, 2, { gold = 20 })
    db.chars["A-R"].completed[1] = NOW + 5
    local gold, n = P.Remaining(db, NOW, "A-R")
    eq(gold, 20 * G, "Remaining gold")
    eq(n, 1, "Remaining count")
    local stats = P.QuestStats(db, NOW)
    eq(#stats, 2, "QuestStats entries")
    eq(stats[1].done, 1, "QuestStats done count")
    eq(stats[1].eligible, 3, "QuestStats eligible count")
end

-- 11. max-level alts come before low-level alts even when the low alt's
--     bundle has a better gold/min (more undone quests in the zone)
do
    local db = newDB()
    addChar(db, "Max-R", { level = 90 })
    addChar(db, "Low-R", { level = 80, include = true, rewards = { [1] = 100 * G, [2] = 100 * G } })
    addQuest(db, 1, { gold = 100 })
    addQuest(db, 2, { gold = 100 })
    db.chars["Max-R"].completed[2] = NOW + 5 -- Max has fewer quests left -> lower rate
    local plan = P.Build(db, NOW)
    eq(plan.steps[1].charKey, "Max-R", "max-level alt planned first")
    eq(plan.steps[2].charKey, "Low-R", "low-level alt planned after")
end

-- 12. quests an alt is locked out of (faction/renown gated) are skipped for
--     that alt only, and not counted as eligible in QuestStats
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    addChar(db, "B-R", { level = 90 })
    addQuest(db, 1, { gold = 100 })
    addQuest(db, 2, { gold = 100 })
    db.chars["B-R"].locked = { [1] = NOW + 100 }
    local plan = P.Build(db, NOW)
    local perAlt = {}
    for _, step in ipairs(plan.steps) do
        local ids = {}
        for _, b in ipairs(step.bundles) do
            for _, q in ipairs(b.quests) do ids[q.questID] = true end
        end
        perAlt[step.charKey] = ids
    end
    check(perAlt["A-R"][1] and perAlt["A-R"][2], "unlocked alt keeps both quests")
    check(not perAlt["B-R"][1] and perAlt["B-R"][2], "locked alt skips quest 1 only")
    eq(plan.totals.allGold, 300 * G, "locked quest not counted in totals")
    local gold = P.Remaining(db, NOW, "B-R")
    eq(gold, 100 * G, "Remaining excludes locked quest")
    local stats = P.QuestStats(db, NOW)
    local s1 = stats[1].id == 1 and stats[1] or stats[2]
    eq(s1.eligible, 1, "locked alt not eligible for quest 1")
    eq(s1.locked, 1, "locked count reported")
end

-- 13. measured times: samples, per-alt speed, fallbacks, and use in Build
do
    local db = newDB()
    addChar(db, "Fast-R", { level = 90 })
    addChar(db, "Slow-R", { level = 90 })
    addQuest(db, 1, { gold = 100 })
    addQuest(db, 2, { gold = 100 })

    -- no data yet -> setting
    local m, src = P.QuestMinutes(db, "Fast-R", 1)
    eq(m, 4, "no timing -> minutesPerQuest")
    eq(src, "setting", "source is setting")

    -- outliers rejected
    check(not P.RecordSample(db, "Fast-R", 1, 5), "5s sample rejected")
    check(not P.RecordSample(db, "Fast-R", 1, 3 * 3600), "3h sample rejected")
    check(not P.RecordGap(db, 2), "2s gap rejected")

    -- quest 1 timed at 120s by Fast; quest-specific average used
    check(P.RecordSample(db, "Fast-R", 1, 120), "120s sample accepted")
    m, src = P.QuestMinutes(db, "Fast-R", 1)
    eq(src, "quest", "quest average used once timed")
    eq(m, (120 + 60) / 60, "quest avg + default 60s gap")

    -- quest 2 untimed, only 1 overall sample -> still setting
    m, src = P.QuestMinutes(db, "Fast-R", 2)
    eq(src, "setting", "overall average needs 3 samples")

    -- Slow takes twice as long on quest 1, three times -> ratio ~> 1
    for _ = 1, 3 do P.RecordSample(db, "Slow-R", 1, 240) end
    local ct = db.chars["Slow-R"].timing
    eq(ct.n, 3, "slow alt has 3 ratio samples")
    check(ct.ratio > 1.3, "slow alt ratio > 1 (" .. tostring(ct.ratio) .. ")")
    check(db.chars["Fast-R"].timing == nil, "first-ever sample has no baseline, no ratio")
    local slowM = P.QuestMinutes(db, "Slow-R", 1)
    local fastM = P.QuestMinutes(db, "Fast-R", 1)
    check(slowM > fastM, "slow alt estimated slower than fast alt")

    -- now 4 overall samples -> quest 2 uses the overall average
    m, src = P.QuestMinutes(db, "Fast-R", 2)
    eq(src, "average", "overall average used for untimed quest")

    -- measured gaps replace the 60s default after 3 samples
    for _ = 1, 3 do P.RecordGap(db, 30) end
    m = P.QuestMinutes(db, "Fast-R", 1)
    eq(m, (db.timing.quests[1].avg + 30) / 60, "measured gap used")

    -- a quest nobody has timed doesn't judge the alt's speed (would measure
    -- quest length, not alt speed)
    check(P.RecordSample(db, "Fast-R", 3, 600), "new quest sample accepted")
    check(db.chars["Fast-R"].timing == nil, "no speed sample against overall average")

    -- AFK outlier on a well-timed quest is rejected
    check(not P.RecordSample(db, "Fast-R", 1, 2000), "3x outlier rejected")

    -- slow alt's runs are stored normalised: quest avg is not simply its raw time
    check(db.timing.quests[1].avg < 240, "quest average normalised below slow alt's raw time")

    -- turning measured times off -> setting again
    db.settings.useMeasuredTimes = false
    m, src = P.QuestMinutes(db, "Slow-R", 1)
    eq(src, "setting", "useMeasuredTimes=false ignores timing")
    db.settings.useMeasuredTimes = true

    -- Build uses the per-alt estimates
    local plan = P.Build(db, NOW)
    local mins = {}
    for _, step in ipairs(plan.steps) do
        for _, b in ipairs(step.bundles) do
            for _, q in ipairs(b.quests) do
                if q.questID == 1 then mins[step.charKey] = q.minutes end
                check(q.timeSource ~= nil, "quest row has timeSource")
            end
        end
    end
    check(mins["Slow-R"] > mins["Fast-R"], "plan rows carry per-alt minutes")
end

-- 14. Special Assignments: planned without gold, ranked do-first, exempt
--     from minGold and the elite filter, toggleable
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    addQuest(db, 1, { gold = 900, mapID = 10, zone = "Big Gold Zone" })
    addQuest(db, 2, { gold = 0, special = true, elite = true, mapID = 20, zone = "SA Zone",
                      title = "Special Assignment: Test" })
    db.settings.minGold = 50
    db.settings.excludeElite = true
    local plan = P.Build(db, NOW)
    local bundles = plan.steps[1] and plan.steps[1].bundles or {}
    eq(#bundles, 2, "both bundles planned")
    eq(bundles[1] and bundles[1].zone, "SA Zone", "SA bundle ranked first despite 0 gold")
    check(bundles[1] and bundles[1].special, "bundle flagged special")
    check(bundles[1] and bundles[1].quests[1].special, "quest row flagged special")
    eq(plan.totals.specialCount, 1, "special count")
    check(adviceHas(plan, "Special Assignment"), "SA advice line")
    eq(P.RewardText({ special = true, gold = 0 }), "cache", "RewardText cache")
    eq(P.RewardText({ special = true, gold = 340000 }), "34g + cache", "RewardText gold + cache")
    eq(P.RewardText({ gold = 340000 }), "34g", "RewardText plain")

    db.settings.includeSpecialAssignments = false
    plan = P.Build(db, NOW)
    eq(plan.totals.specialCount, 0, "SA excluded when toggled off")
    eq(#(plan.steps[1].bundles), 1, "only the gold bundle remains")
end

-- 14a. a locked SA stored from its map POI is planned until the real quest
--      (same title) is known, then only the real quest is planned
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    local title = "Special Assignment: Ours Once More!"
    local p = addQuest(db, -7001, { gold = 0, special = true, title = title, mapID = 20, zone = "Zul'Aman" })
    p.poi = true
    local plan = P.Build(db, NOW)
    check(questIds(stepFor(plan, "A-R"))[-7001], "POI SA planned while no real quest known")
    addQuest(db, 95500, { gold = 34, special = true, title = title, mapID = 20, zone = "Zul'Aman" })
    plan = P.Build(db, NOW)
    local ids = questIds(stepFor(plan, "A-R"))
    check(ids[95500] and not ids[-7001], "real SA quest replaces the POI copy")
end

-- 14c. the per-alt unlock count read from the map tooltip (char.saNeed)
--      overrides the 3-quest estimate
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    addChar(db, "B-R", { level = 90 })
    local p = addQuest(db, -8585, { gold = 0, special = true, mapID = 20, zone = "Voidstorm",
                                    title = "Special Assignment: Precision Excision" })
    p.poi = true
    addQuest(db, 1, { gold = 100, mapID = 20, zone = "Voidstorm" })
    db.chars["A-R"].saNeed = { [-8585] = 3 }  -- needs 3, run has 1 -> 2 more
    db.chars["B-R"].saNeed = { [-8585] = 1 }  -- needs 1, run has 1 -> none
    local plan = P.Build(db, NOW)
    local a, b = stepFor(plan, "A-R"), stepFor(plan, "B-R")
    eq(a.bundles[1].unlockExtra, 2, "A: tooltip says 3, run has 1 -> 2 extra")
    eq(b.bundles[1].unlockExtra, nil, "B: tooltip says 1, run covers it")

    -- unlocked on this alt (saNeed 0): no unlock note even with no other
    -- quests in the zone run (the 3-quest estimate must not kick in)
    db.quests[1] = nil
    db.chars["A-R"].saNeed = { [-8585] = 0 }
    plan = P.Build(db, NOW)
    a = stepFor(plan, "A-R")
    eq(a.bundles[1].unlockExtra, nil, "unlocked alt: no extra unlock quests")
    local saRow = a.bundles[1].quests[#a.bundles[1].quests]
    eq(saRow.unlockNeed, nil, "unlocked alt: no +N to unlock on the row")
end

-- 14e. quests in a zone are walked as a short path (nearest next), starting
--      at the soonest-expiring one; total time is unchanged by the order
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    -- expiry order 1,2,3,4 but positions: 1 at (0,0), 2 far (0.9,0.9),
    -- 3 near 1 (0.1,0), 4 near 3 (0.2,0) -> route 1,3,4,2
    local function at(id, hours, x, y)
        local q = addQuest(db, id, { gold = 100, hours = hours, mapID = 20, zone = "Z" })
        q.x, q.y, q.wpMapID = x, y, 20
    end
    at(1, 20, 0.0, 0.0)
    at(2, 21, 0.9, 0.9)
    at(3, 22, 0.1, 0.0)
    at(4, 23, 0.2, 0.0)
    local plan = P.Build(db, NOW)
    local qs = plan.steps[1].bundles[1].quests
    local order = {}
    for i, q in ipairs(qs) do order[i] = q.questID end
    eq(table.concat(order, ","), "1,3,4,2", "nearest-next route through the zone")
    -- 4 quests at 4 min each, first one without the 60s walk... setting
    -- source has no walk component, so 16 + 3 travel
    eq(plan.steps[1].bundles[1].minutes, 4 * 4 + 3, "route order doesn't change total time")

    -- positions on different maps: order left alone (by expiry)
    db.quests[3].wpMapID = 99
    plan = P.Build(db, NOW)
    qs = plan.steps[1].bundles[1].quests
    order = {}
    for i, q in ipairs(qs) do order[i] = q.questID end
    eq(table.concat(order, ","), "1,2,3,4", "mixed maps keep expiry order")
end

-- 14f. UrgentFor: this alt's Step 0 quests, soonest first, none for others
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    addChar(db, "B-R", { level = 90, completed = { [1] = NOW + 5 * H, [2] = NOW + 3 * H } })
    addQuest(db, 1, { gold = 100, hours = 5, mapID = 1, zone = "Z1", title = "Later urgent" })
    addQuest(db, 2, { gold = 200, hours = 3, mapID = 2, zone = "Z2", title = "Sooner urgent" })
    addQuest(db, 3, { gold = 300, hours = 40, mapID = 1, zone = "Z1", title = "Not urgent" })
    local plan = P.Build(db, NOW)
    local a = P.UrgentFor(plan, "A-R")
    eq(#a, 2, "A has two urgent quests")
    eq(a[1].title, "Sooner urgent", "soonest first")
    eq(a[1].zone, "Z2", "zone carried")
    eq(#P.UrgentFor(plan, "B-R"), 0, "B already did both urgent quests")
end

-- 14g. today's progress: counts up, resets after the daily reset
do
    local db = newDB()
    local reset = NOW + 10 * H
    P.RecordProgress(db, NOW, reset, 1000 * G)
    P.RecordProgress(db, NOW + H, reset, 500 * G)
    local g, n = P.Progress(db, NOW + 2 * H)
    eq(g, 1500 * G, "progress gold adds up")
    eq(n, 2, "progress quest count")
    g, n = P.Progress(db, reset + 1)
    eq(n, 0, "progress reads 0 after the reset")
    P.RecordProgress(db, reset + 5, reset + 24 * H, 200 * G)
    g, n = P.Progress(db, reset + 10)
    eq(g, 200 * G, "new day starts from scratch")
    eq(n, 1, "new day count")
end

-- 14h. "still loading rewards" tip while the last scan is recent
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    addQuest(db, 1, {})
    db.pendingRewards = { count = 3, at = NOW - 60 }
    check(adviceHas(P.Build(db, NOW), "3 quests are still loading rewards"), "loading tip shown")
    db.pendingRewards = { count = 3, at = NOW - 3600 }
    check(not adviceHas(P.Build(db, NOW), "still loading"), "old loading info not shown")
    db.pendingRewards = { count = 0, at = NOW }
    check(not adviceHas(P.Build(db, NOW), "still loading"), "nothing loading -> no tip")
end

-- 14i. Step 0 per-quest shares add up to the Step 0 header
do
    local db = newDB()
    for _, k in ipairs({ "A-R", "B-R", "C-R" }) do addChar(db, k, { level = 90 }) end
    addQuest(db, 1, { gold = 100, hours = 2, mapID = 1, zone = "Z1" })
    addQuest(db, 2, { gold = 100, hours = 3, mapID = 2, zone = "Z2" })
    addQuest(db, 3, { gold = 100, hours = 4, mapID = 2, zone = "Z2" })
    local plan = P.Build(db, NOW)
    local sum = 0
    for _, step in ipairs(plan.urgent.steps) do
        for _, m in pairs(P.QuestShares(step)) do sum = sum + m end
    end
    check(math.abs(sum - plan.urgent.minutes) < 1e-6,
        "quest shares (" .. sum .. ") add up to the Step 0 header (" .. plan.urgent.minutes .. ")")
    -- one quest, one zone: share = quest + travel + login = 4 + 3 + 2
    local db2 = newDB()
    addChar(db2, "A-R", { level = 90 })
    addQuest(db2, 1, { gold = 100, hours = 2, mapID = 1, zone = "Z1" })
    local p2 = P.Build(db2, NOW)
    local only
    for _, m in pairs(P.QuestShares(p2.urgent.steps[1])) do only = m end
    eq(only, 9, "single urgent quest share includes travel and login")
end

-- 14j. estimate priority: measured quest > manual > long-quest default >
--      overall average > minutesPerQuest
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    addQuest(db, 1, { gold = 100 })                -- normal
    addQuest(db, 2, { gold = 100, elite = true })  -- world boss / elite
    addQuest(db, 3, { gold = 0, special = true })  -- Special Assignment
    local m, src = P.QuestMinutes(db, "A-R", 1)
    eq(m, 4, "normal untimed quest: minutesPerQuest")
    m, src = P.QuestMinutes(db, "A-R", 2)
    eq(m, 10, "elite untimed quest: minutesPerQuestLong")
    eq(src, "setting", "long default is a setting source (starred)")
    eq((P.QuestMinutes(db, "A-R", 3)), 10, "Special Assignment untimed: long default")

    P.SetManualMinutes(db, 1, 12)
    m, src = P.QuestMinutes(db, "A-R", 1)
    eq(m, 12, "manual minutes used")
    eq(src, "manual", "manual source")
    P.SetManualMinutes(db, 2, 25)
    eq((P.QuestMinutes(db, "A-R", 2)), 25, "manual beats the long default")

    -- a real measurement of the quest beats the manual value
    P.RecordSample(db, "A-R", 1, 300)
    m, src = P.QuestMinutes(db, "A-R", 1)
    eq(src, "quest", "measured time beats manual")

    -- overall average doesn't override the long default for elite quests
    for i = 1, 3 do P.RecordSample(db, "A-R", 100 + i, 120) end
    eq((P.QuestMinutes(db, "A-R", 3)), 10, "long default kept despite an overall average")

    -- clearing
    P.SetManualMinutes(db, 2, nil)
    eq((P.QuestMinutes(db, "A-R", 2)), 10, "cleared manual -> long default again")
    P.SetManualMinutes(db, 2, 0)
    check(db.manualMinutes[2] == nil, "0 clears too")

    -- manual still applies with measured times turned off
    db.settings.useMeasuredTimes = false
    eq((P.QuestMinutes(db, "A-R", 1)), 12, "manual applies with measured times off")
end

-- 14k. measured zone travel and login replace the settings after 3 samples
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    addQuest(db, 1, { gold = 100, mapID = 1, zone = "Z1" })
    local m, measured = P.TravelMinutes(db)
    check(m == 3 and not measured, "travel: setting until measured")
    check(not P.RecordZoneTravel(db, 5), "5s zone travel rejected")
    check(not P.RecordZoneTravel(db, 3600), "1h zone travel rejected (a break)")
    for _ = 1, 3 do P.RecordZoneTravel(db, 120) end
    m, measured = P.TravelMinutes(db)
    check(measured and math.abs(m - 2) < 1e-9, "travel: measured 2 min after 3 samples")
    for _ = 1, 3 do P.RecordLogin(db, 180) end    -- minus zone avg 120 -> 60s
    m, measured = P.LoginMinutes(db)
    check(measured and math.abs(m - 1) < 1e-9, "login: measured, zone travel taken out (1 min)")
    -- Build uses them: one quest (4) + travel (2) + login (1)
    local plan = P.Build(db, NOW)
    eq(plan.steps[1].minutes, 4 + 2 + 1, "plan uses measured travel and login")
    -- turning measured times off -> settings again
    db.settings.useMeasuredTimes = false
    eq(P.Build(db, NOW).steps[1].minutes, 4 + 3 + 2, "measured off -> settings")
end

-- 14l. login order and "next login"
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    addChar(db, "B-R", { level = 90 })
    addChar(db, "C-R", { level = 90 })
    -- urgent quest only B and C still need; a normal quest everyone needs
    addQuest(db, 1, { gold = 100, hours = 2, mapID = 1, zone = "Z1" })
    addQuest(db, 2, { gold = 500, hours = 48, mapID = 2, zone = "Z2" })
    db.chars["A-R"].completed[1] = NOW + 2 * H
    local plan = P.Build(db, NOW)
    local order = P.LoginOrder(plan)
    eq(#order, 3, "three alts in login order")
    check(order[1].urgent and order[2].urgent, "Step 0 alts come first")
    eq(order[3].charKey, "A-R", "alt without urgent work comes after")
    local b = order[1].charKey == "B-R" and order[1] or order[2]
    eq(b.quests, 2, "B: urgent + normal quest merged into one entry")
    eq(b.gold, 600 * G, "B: gold merged")

    local cur, nxt = P.NextLogin(plan, "A-R")
    eq(cur and cur.charKey, "A-R", "current alt found")
    check(nxt and nxt.charKey ~= "A-R", "next login is another alt")
    eq(nxt.charKey, order[1].charKey, "next login = first other alt in order")

    -- current alt has nothing left: current is nil, next still given
    db.chars["A-R"].completed[2] = NOW + 48 * H
    cur, nxt = P.NextLogin(P.Build(db, NOW), "A-R")
    check(cur == nil, "finished alt: no current entry")
    check(nxt ~= nil, "finished alt: still a next login")

    -- nobody left: no next
    for _, k in ipairs({ "B-R", "C-R" }) do
        db.chars[k].completed[1] = NOW + 2 * H
        db.chars[k].completed[2] = NOW + 48 * H
    end
    cur, nxt = P.NextLogin(P.Build(db, NOW), "A-R")
    check(cur == nil and nxt == nil, "all done: nothing next")
end

-- 14m. LaterCount: quests only past the daily budget
do
    local db = newDB({ dailyBudgetMinutes = 5 })   -- nothing fits (1 quest = 4+3+2)
    addChar(db, "A-R", { level = 90 })
    addQuest(db, 1, { gold = 100, hours = 48 })
    addQuest(db, 2, { gold = 100, hours = 48 })
    local plan = P.Build(db, NOW)
    local cur = P.NextLogin(plan, "A-R")
    check(cur == nil, "over-budget only: no 'current' work")
    eq(P.LaterCount(plan, "A-R"), 2, "but 2 quests later")
    db.settings.dailyBudgetMinutes = 0
    eq(P.LaterCount(P.Build(db, NOW), "A-R"), 0, "no budget: nothing later")
end

-- 14n. sub-areas group with their zone (zoneKey), e.g. Slayer's Rise in
--      Voidstorm: one bundle, one flight
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    local a = addQuest(db, 1, { gold = 100, mapID = 2405, zone = "Voidstorm" })
    local b = addQuest(db, 2, { gold = 100, mapID = 2444, zone = "Voidstorm" })
    a.zoneKey, b.zoneKey, b.subzone = "Voidstorm", "Voidstorm", "Slayer's Rise"
    local plan = P.Build(db, NOW)
    eq(#plan.steps[1].bundles, 1, "Slayer's Rise grouped into the Voidstorm run")
    eq(plan.steps[1].bundles[1].minutes, 4 + 4 + 3, "one flight for the whole zone")
    local sub
    for _, q in ipairs(plan.steps[1].bundles[1].quests) do
        if q.questID == 2 then sub = q.subzone end
    end
    eq(sub, "Slayer's Rise", "quest row keeps its sub-area name")
end

-- 14n2. regression: a refreshed record (zoneKey) and an older one (no
--       zoneKey, different map number, same zone name) are one zone run
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    local sa = addQuest(db, -8927, { gold = 0, special = true, mapID = 2512, zone = "The Coiled Isle",
                                     title = "Special Assignment: Wraith Wrath" })
    sa.poi, sa.zoneKey = true, "The Coiled Isle"
    addQuest(db, 97128, { gold = 983, mapID = 2437, zone = "The Coiled Isle",
                          title = "Lair: Nymrissa Wavecaller" })   -- older record, no zoneKey
    local plan = P.Build(db, NOW)
    local coiled = 0
    for _, b in ipairs(plan.steps[1].bundles) do
        if b.zone == "The Coiled Isle" then coiled = coiled + 1 end
    end
    eq(coiled, 1, "The Coiled Isle is one run, not two")
end

-- 14n3. regression: the plan shows the real SA quest (stored by an alt
--       that unlocked it) while this alt's count is saved under the locked
--       map-icon copy -> the count is still used (seen in-game: +2 vs +1)
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    local title = "Special Assignment: Wraith Wrath"
    addQuest(db, 95918, { gold = 0, special = true, mapID = 2512, zone = "The Coiled Isle", title = title })
    local poi = addQuest(db, -8927, { gold = 0, special = true, mapID = 2512, zone = "The Coiled Isle", title = title })
    poi.poi = true
    addQuest(db, 97128, { gold = 983, mapID = 2512, zone = "The Coiled Isle" })   -- one other quest in the run
    db.chars["A-R"].saNeed = { [-8927] = 2 }   -- tooltip: 2 more needed
    local plan = P.Build(db, NOW)
    local saRow
    for _, b in ipairs(plan.steps[1].bundles) do
        for _, q in ipairs(b.quests) do if q.special then saRow = q end end
    end
    eq(saRow and saRow.questID, 95918, "plan uses the real SA quest record")
    eq(saRow and saRow.unlockNeed, 1, "count from the map-icon copy: 2 needed - 1 in the run = +1")
    eq(saRow and saRow.unlockRemaining, 2, "the game's own count kept for the tooltip")

    -- the in-game case: game says 1 more, the run already has the boss -> 0 extra
    db.chars["A-R"].saNeed = { [-8927] = 1 }
    plan = P.Build(db, NOW)
    for _, b in ipairs(plan.steps[1].bundles) do
        for _, q in ipairs(b.quests) do if q.special then saRow = q end end
    end
    eq(saRow.unlockNeed, nil, "1 needed, covered by the boss in the run: no +N note")
    eq(saRow.unlockRemaining, 1, "tooltip still knows the game says 1")
    eq(plan.steps[1].bundles[1].unlockExtra, nil, "no extra unlock quests added to the time")
end

-- 14n4. "Lair:" world bosses don't count toward a Special Assignment unlock
--       (in-game: Lair: Nymrissa Wavecaller didn't count for Wraith Wrath —
--       it completes inside the lair), but other world bosses do
do
    local function saRowOf(plan)
        for _, b in ipairs(plan.steps[1].bundles) do
            for _, q in ipairs(b.quests) do if q.special then return q end end
        end
    end
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    local title = "Special Assignment: Wraith Wrath"
    local sa = addQuest(db, -8927, { gold = 0, special = true, mapID = 2512, zone = "The Coiled Isle", title = title })
    sa.poi = true
    local lair = addQuest(db, 97128, { gold = 983, mapID = 2512, zone = "The Coiled Isle",
                                       title = "Lair: Nymrissa Wavecaller" })
    lair.worldBoss = true
    db.chars["A-R"].saNeed = { [-8927] = 1 }
    eq(saRowOf(P.Build(db, NOW)).unlockNeed, 1, "Lair boss in the run doesn't cover the 1 needed -> +1")

    -- a completed Lair quest doesn't count either (estimate path)
    db.chars["A-R"].saNeed = nil
    db.chars["A-R"].completed[97128] = NOW + 48 * H
    eq(saRowOf(P.Build(db, NOW)).unlockNeed, 3, "completed Lair quest not counted: estimate stays 3")

    -- outdoor world bosses don't count either (forum reports; flagged by tag)
    db.chars["A-R"].completed[97128] = nil
    db.quests[97128] = nil
    local wb = addQuest(db, 92123, { gold = 500, mapID = 2512, zone = "The Coiled Isle", title = "Cragpine" })
    wb.worldBoss = true
    db.chars["A-R"].saNeed = { [-8927] = 1 }
    eq(saRowOf(P.Build(db, NOW)).unlockNeed, 1, "outdoor world boss doesn't cover it either")

    -- nor does this character's own Prey hunt
    addQuest(db, 92150, { gold = 300, mapID = 2512, zone = "The Coiled Isle",
                          title = "Prey: Concealed Threat" }).owners = { ["A-R"] = true }
    eq(saRowOf(P.Build(db, NOW)).unlockNeed, 1, "Prey quest in the run doesn't cover it")

    -- a normal world quest in the run does count
    addQuest(db, 92200, { gold = 200, mapID = 2512, zone = "The Coiled Isle", title = "Normal Quest" })
    eq(saRowOf(P.Build(db, NOW)).unlockNeed, nil, "normal world quest in the run covers it")
end

-- 14o. the rest of an urgent quest's zone comes right after Step 0, with
--      no second flight; that alt's other zones come after it
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    addQuest(db, 1, { gold = 100, hours = 2, mapID = 1, zone = "Zul'Aman" })    -- urgent
    addQuest(db, 2, { gold = 100, hours = 48, mapID = 1, zone = "Zul'Aman" })   -- same zone
    addQuest(db, 3, { gold = 900, hours = 48, mapID = 2, zone = "Rich Zone" })  -- pays more
    local plan = P.Build(db, NOW)
    local bs = plan.steps[1].bundles
    eq(bs[1].zone, "Zul'Aman", "urgent quest's zone first in the regular step")
    check(bs[1].followsUrgent, "flagged as following Step 0")
    eq(bs[1].minutes, 4, "no flight counted: already there after Step 0")
    eq(bs[2].zone, "Rich Zone", "other zones after it, even if they pay more")
    check(not bs[2].followsUrgent, "other zone not flagged")
end

-- 14p. alt priority: high before normal before low; urgent work still first
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    addChar(db, "B-R", { level = 90 })
    addChar(db, "C-R", { level = 90 })
    addQuest(db, 1, { gold = 100, hours = 48 })
    db.chars["C-R"].priority = "high"
    db.chars["A-R"].priority = "low"
    local plan = P.Build(db, NOW)
    eq(plan.steps[1].charKey, "C-R", "high-priority alt first")
    eq(plan.steps[3].charKey, "A-R", "low-priority alt last")
    -- an urgent quest for the low alt still goes to Step 0 first
    addQuest(db, 2, { gold = 100, hours = 2, mapID = 9, zone = "Z9" })
    db.chars["B-R"].completed[2] = NOW + 2 * H
    db.chars["C-R"].completed[2] = NOW + 2 * H
    plan = P.Build(db, NOW)
    eq(plan.urgent.steps[1].charKey, "A-R", "low-priority alt's urgent quest still in Step 0")
end

-- 14q. world bosses: own filter; elite filter no longer hides them; long default
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    local wb = addQuest(db, 1, { gold = 1000 })
    wb.worldBoss = true
    addQuest(db, 2, { gold = 100, elite = true })
    db.settings.excludeElite = true
    local ids = questIds(stepFor(P.Build(db, NOW), "A-R"))
    check(ids[1] and not ids[2], "elite filter hides elites but not world bosses")
    db.settings.excludeElite = false
    db.settings.excludeWorldBoss = true
    ids = questIds(stepFor(P.Build(db, NOW), "A-R"))
    check(not ids[1] and ids[2], "world-boss filter hides world bosses only")
    check(adviceHas(P.Build(db, NOW), "world boss 1"), "hidden-by-filter tip names world bosses")
    eq((P.QuestMinutes(db, "A-R", 1)), 10, "world boss uses the long-quest default")
end

-- 14r. ExpiringFor: this alt's quests expiring within the window
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    addChar(db, "B-R", { level = 90, completed = { [1] = NOW + 600 } })
    addQuest(db, 1, { gold = 100, hours = 600 / H })     -- 10 min
    addQuest(db, 2, { gold = 100, hours = 1500 / H })    -- 25 min
    addQuest(db, 3, { gold = 100, hours = 2 })           -- 2 h
    local plan = P.Build(db, NOW)
    local a = P.ExpiringFor(plan, "A-R", NOW, 30 * 60)
    eq(#a, 2, "two quests within 30 min")
    eq(a[1].questID, 1, "soonest first")
    local b = P.ExpiringFor(plan, "B-R", NOW, 30 * 60)
    eq(#b, 1, "B already did quest 1")
end

-- 14s. the zone the current character is in comes first, with no flight,
--      even after the urgent quest that brought it there is done
--      (in-game: told to go to The Coiled Isle while already in Voidstorm)
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    addChar(db, "B-R", { level = 90 })
    local function zq(id, gold, zone)
        local q = addQuest(db, id, { gold = gold, hours = 48, mapID = id, zone = zone })
        q.zoneKey = zone
    end
    zq(1, 2000, "The Coiled Isle")   -- pays more per minute
    zq(2, 300, "Voidstorm")
    db.here = { charKey = "A-R", zoneKey = "Voidstorm", at = NOW - 60 }
    local plan = P.Build(db, NOW)
    local a = stepFor(plan, "A-R")
    eq(a.bundles[1].zone, "Voidstorm", "the zone you're in comes first")
    check(a.bundles[1].hereNow, "flagged 'you're here'")
    eq(a.bundles[1].minutes, 4, "no flight counted for the zone you're in")
    eq(a.bundles[2].zone, "The Coiled Isle", "then the rest")
    local b = stepFor(plan, "B-R")
    eq(b.bundles[1].zone, "The Coiled Isle", "other alts unaffected")
    -- stale location (over 30 min old) is ignored
    db.here.at = NOW - 3600
    plan = P.Build(db, NOW)
    eq(stepFor(plan, "A-R").bundles[1].zone, "The Coiled Isle", "stale location ignored")
end

-- 14d. FormatMinutes
eq(P.FormatMinutes(45), "45 min", "minutes under an hour")
eq(P.FormatMinutes(1003), "16h 43m", "hours and minutes")
eq(P.FormatMinutes(60), "1h 00m", "exactly one hour")

-- 14b. quests hidden by filters are reported, not silently dropped
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    addQuest(db, 1, { gold = 100, pvp = true })
    addQuest(db, 2, { gold = 100, pvp = true })
    addQuest(db, 3, { gold = 100, petBattle = true })
    addQuest(db, 4, { gold = 100 })
    local plan = P.Build(db, NOW)
    eq(plan.totals.hiddenByFilters, 3, "3 quests hidden by filters")
    check(adviceHas(plan, "3 gold quests hidden %(PvP 2, pet battle 1%)"),
        "hidden-by-filter tip lists counts per filter")
    db.settings.excludePvP = false
    db.settings.excludePetBattle = false
    plan = P.Build(db, NOW)
    eq(plan.totals.hiddenByFilters, 0, "nothing hidden once filters are off")
    check(not adviceHas(plan, "quests? hidden %("), "no tip when nothing hidden")
    eq(plan.totals.questsAvailable, 4, "PvP quests planned once allowed")
end

-- 15. per-character SA unlock: SA last in the run; missing unlock quests are
--     counted (run + earlier completions in the zone) and add time
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    addChar(db, "B-R", { level = 90 })
    addQuest(db, 1, { gold = 0, special = true, mapID = 20, zone = "SA Zone", hours = 2 })
    addQuest(db, 2, { gold = 100, mapID = 20, zone = "SA Zone", hours = 40 })
    addQuest(db, 3, { gold = 100, mapID = 20, zone = "SA Zone", hours = 40 })
    -- B already did quest 2 in this zone earlier: counts toward the unlock
    db.chars["B-R"].completed[2] = NOW + 40 * H
    local plan = P.Build(db, NOW)
    local byAlt = {}
    for _, step in ipairs(plan.steps) do byAlt[step.charKey] = step.bundles[1] end
    local a, b = byAlt["A-R"], byAlt["B-R"]
    eq(a.quests[#a.quests].questID, 1, "SA is last in A's run (despite expiring first)")
    eq(a.unlockExtra, 1, "A: 2 quests in run -> needs 1 more")
    eq(a.quests[#a.quests].unlockNeed, 1, "SA row carries unlockNeed")
    -- SA is a "long" quest: 10 min untimed; the rest 4 min each
    eq(a.minutes, 4 + 4 + 10 + 4 + 3, "A: 2 quests + SA (10) + 1 extra unlock quest, + 3 travel")
    -- B: quest 3 in the run + quest 2 done earlier = 2 -> still needs 1
    eq(b.unlockExtra, 1, "B: earlier completion counted -> needs 1 more")
    eq(b.minutes, 4 + 10 + 4 + 3, "B: quest 3 + SA (10) + 1 extra, + travel")
    -- once a third zone quest is done earlier, no extra is needed
    db.chars["B-R"].completed[4] = NOW + 40 * H
    addQuest(db, 4, { gold = 100, mapID = 20, zone = "SA Zone", hours = 40 })
    plan = P.Build(db, NOW)
    for _, step in ipairs(plan.steps) do byAlt[step.charKey] = step.bundles[1] end
    eq(byAlt["B-R"].unlockExtra, nil, "B: unlock already covered")
    eq(byAlt["B-R"].quests[#byAlt["B-R"].quests].unlockNeed, nil, "no unlock note when covered")
end

-- TimingProgress: samples so far and how many more each average needs
do
    local db = { timing = { overall = { n = 2, avg = 100 }, gap = { n = 5, avg = 40 },
                            quests = { [1] = { n = 2, avg = 100 }, [2] = { n = 0 } } } }
    local list, timed = P.TimingProgress(db)
    check(list[1].key == "overall" and list[1].n == 2 and list[1].left == 1, "progress: overall 2, 1 more")
    check(list[2].key == "gap" and list[2].left == 0, "progress: gap in use")
    check(list[3].n == 0 and list[3].left == 3 and list[4].left == 3, "progress: zone/login none yet")
    check(timed == 1, "progress: 1 quest timed")
    local empty = P.TimingProgress({})
    check(#empty == 4 and empty[1].left == 3, "progress: empty db")
end

-- RecordSample keeps fastest / slowest / last run (raw seconds) per quest
do
    local db = { chars = { ["A-R"] = {}, ["B-R"] = {} } }
    P.RecordSample(db, "A-R", 7, 120, 1000)
    P.RecordSample(db, "B-R", 7, 90, 2000)
    P.RecordSample(db, "A-R", 7, 150, 3000)
    local q = db.timing.quests[7]
    check(q.n == 3 and q.best == 90 and q.worst == 150, "best / worst kept")
    check(q.last == 150 and q.lastAt == 3000 and q.lastChar == "A-R", "last run kept")
end

-- Hidden quests (Quests tab): out of the plan and its SA unlock maths,
-- still listed by QuestStats (flagged, at the bottom), counted in the tip
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    addQuest(db, 1, { gold = 0, special = true, mapID = 20, zone = "SA Zone", hours = 30, title = "Special Assignment: X" })
    addQuest(db, 2, { gold = 100, mapID = 20, zone = "SA Zone", hours = 40 })
    addQuest(db, 3, { gold = 100, mapID = 20, zone = "SA Zone", hours = 40 })
    addQuest(db, 4, { gold = 100, mapID = 20, zone = "SA Zone", hours = 5 })
    local plan = P.Build(db, NOW)
    local function planned(id)
        for _, st in ipairs(allSteps(plan)) do if questIds(st)[id] then return true end end
        return false
    end
    local function saBundle()
        for _, st in ipairs(plan.steps) do
            for _, b in ipairs(st.bundles) do if b.special then return b end end
        end
    end
    eq(saBundle().unlockExtra, nil, "3 zone quests: SA unlocks in the run")
    P.SetHidden(db, 3, db.quests[3], true)
    check(P.IsHidden(db, 3, db.quests[3]), "quest 3 hidden")
    plan = P.Build(db, NOW)
    check(not planned(3), "hidden quest not in the plan")
    check(planned(2), "other quests still planned")
    eq(saBundle().unlockExtra, 1, "hidden quest doesn't count toward the SA unlock")
    check(adviceHas(plan, "hidden by you 1"), "tip counts quests hidden by you")
    -- hiding an urgent quest takes it out of Step 0 (and its unlock count) too
    P.SetHidden(db, 4, db.quests[4], true)
    plan = P.Build(db, NOW)
    check(not planned(4), "hidden urgent quest not in Step 0")
    eq(saBundle().unlockExtra, 2, "hidden urgent quest doesn't count either")
    -- Quests tab still lists them, flagged, after the others
    local stats = P.QuestStats(db, NOW)
    eq(#stats, 4, "QuestStats lists hidden quests too")
    check(stats[3].hidden and stats[4].hidden and not stats[1].hidden and not stats[2].hidden,
        "hidden quests flagged and listed last")
    -- a Special Assignment hides by title: its locked map-icon copy too
    db.quests[-500] = { title = "Special Assignment: X", special = true, poi = true, gold = 0,
                        mapID = 20, zone = "SA Zone", expiresAt = NOW + 30 * H }
    P.SetHidden(db, 1, db.quests[1], true)
    check(P.IsHidden(db, -500, db.quests[-500]), "SA locked copy hidden with the real one")
    plan = P.Build(db, NOW)
    check(not planned(1) and not planned(-500), "hidden SA out of the plan")
    -- unhide restores
    P.SetHidden(db, 1, db.quests[1], false)
    P.SetHidden(db, 3, db.quests[3], false)
    P.SetHidden(db, 4, db.quests[4], false)
    check(not P.IsHidden(db, -500, db.quests[-500]), "unhide clears the SA title too")
    plan = P.Build(db, NOW)
    check(planned(3) and planned(4) and planned(1), "unhidden quests back in the plan")
    check(not adviceHas(plan, "hidden by you"), "no tip once nothing is hidden")
end

-- SwitchAdvice: when to tell the player to switch alts
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    addChar(db, "B-R", { level = 90 })
    addQuest(db, 1, { gold = 500, hours = 3, zone = "Z1" })    -- urgent
    addQuest(db, 2, { gold = 100, hours = 40, zone = "Z1" })   -- normal
    -- both alts still have the urgent quest: A is not told to switch
    local plan = P.Build(db, NOW)
    eq(P.SwitchAdvice(plan, "A-R", NOW), nil, "A has urgent work: no switch")
    -- A did the urgent quest; B still needs it: switch to B (A still has quest 2)
    db.chars["A-R"].completed[1] = NOW + 3 * H
    plan = P.Build(db, NOW)
    local a = P.SwitchAdvice(plan, "A-R", NOW)
    check(a and a.kind == "urgent" and a.nextKey == "B-R", "A done with Step 0, B has urgent: switch to B")
    eq(a and a.quests, 1, "1 urgent quest left on other alts")
    eq(a and a.alts, 1, "on 1 alt")
    check(a and math.abs(a.expiresIn - 3 * H) < 1, "first expiry in 3h")
    check(a and not a.tight, "plenty of time: not tight")
    -- tight: urgent work barely fits before expiry
    db.quests[1].expiresAt = NOW + 10 * 60
    plan = P.Build(db, NOW)
    a = P.SwitchAdvice(plan, "A-R", NOW)
    check(a and a.tight, "10 min left for ~9+ min of work: tight")
    -- B finished everything urgent too, A has nothing left: done -> next alt
    db.quests[1].expiresAt = NOW + 3 * H
    db.chars["B-R"].completed[1] = NOW + 3 * H
    db.chars["A-R"].completed[2] = NOW + 40 * H
    plan = P.Build(db, NOW)
    a = P.SwitchAdvice(plan, "A-R", NOW)
    check(a and a.kind == "done" and a.nextKey == "B-R", "A has nothing left: log in B next")
    -- B still has work of its own: B isn't told anything
    eq(P.SwitchAdvice(plan, "B-R", NOW), nil, "B has work left: no advice")
end

-- SwitchAdvice early: urgent left here, but other alts' quests expire sooner
do
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    addChar(db, "B-R", { level = 90 })
    db.settings.minutesPerQuest = 20 -- doing everything here first would risk B's 1h quest
    addQuest(db, 1, { gold = 500, hours = 1, zone = "Z1", mapID = 1 })   -- 1h left
    addQuest(db, 2, { gold = 500, hours = 5, zone = "Z2", mapID = 2 })   -- 5h left
    local plan = P.Build(db, NOW)
    eq(P.SwitchAdvice(plan, "A-R", NOW), nil, "A still has the 1h quest: stay")
    -- A did the 1h quest; B still needs it, A's 5h one can wait
    db.chars["A-R"].completed[1] = NOW + 1 * H
    plan = P.Build(db, NOW)
    local a = P.SwitchAdvice(plan, "A-R", NOW)
    check(a and a.kind == "urgent" and a.early and a.nextKey == "B-R", "1h quest done: switch to B early")
    eq(a and a.quests, 1, "only B's sooner quest counts")
    check(a and math.abs(a.expiresIn - 1 * H) < 1, "first expiry in 1h")
    check(a and a.back and a.back.title == "Q2" and a.back.count == 1, "come back for Q2")
    check(a and a.back and math.abs(a.back.expiresIn - 5 * H) < 1, "Q2 expires in 5h")
    -- with time to spare, finish here instead of coming back later
    db.settings.minutesPerQuest = 4
    plan = P.Build(db, NOW)
    eq(P.SwitchAdvice(plan, "A-R", NOW), nil, "time for both in one visit: stay")
    eq(P.RouteFor(plan, "A-R", NOW).count, 1, "and the route has the 5h quest")
    -- ...until it gets tight
    local a2 = P.SwitchAdvice(P.Build(db, NOW + 40 * 60), "A-R", NOW + 40 * 60)
    check(a2 and a2.early and a2.nextKey == "B-R", "20 min left on B's quest: switch")
    db.settings.minutesPerQuest = 20
    plan = P.Build(db, NOW)
    -- B never gets early advice while it still has the 1h quest
    eq(P.SwitchAdvice(plan, "B-R", NOW), nil, "B has the soonest quest: stay")
    -- expiries close together (1h vs 1h30): finish here first
    db.quests[2].expiresAt = NOW + 90 * 60
    plan = P.Build(db, NOW)
    eq(P.SwitchAdvice(plan, "A-R", NOW), nil, "less than 1h apart: no early switch")
    db.settings.minutesPerQuest = 4
    -- B's quest expires in 12 min, A's in 1h13m: B's ~9+ min trip fits
    db.quests[1].expiresAt = NOW + 12 * 60
    db.quests[2].expiresAt = NOW + 73 * 60
    plan = P.Build(db, NOW)
    a = P.SwitchAdvice(plan, "A-R", NOW)
    check(a and a.early, "12 min vs 1h13m: early switch fits")
    -- no time for B's trip before A's own quest expires: finish here
    local s0
    for _, st in ipairs(plan.urgent.steps) do if st.charKey == "B-R" then s0 = st end end
    local saved = s0.minutes
    s0.minutes = 60 -- can't all be done, but after 12 min it's over anyway
    check(P.SwitchAdvice(plan, "A-R", NOW), "the trip is over when B's quests expire: still fits")
    -- B's long work (3h50) runs until close to A's own 5h
    local x1, x2 = db.quests[1].expiresAt, db.quests[2].expiresAt
    db.quests[1].expiresAt, db.quests[2].expiresAt = NOW + 235 * 60, NOW + 300 * 60
    plan = P.Build(db, NOW)
    for _, st in ipairs(plan.urgent.steps) do if st.charKey == "B-R" then s0 = st end end
    s0.minutes = 234
    eq(P.SwitchAdvice(plan, "A-R", NOW), nil, "B's work wouldn't fit before A's quest expires: stay")
    s0.minutes = saved
    db.quests[1].expiresAt, db.quests[2].expiresAt = x1, x2
    -- B did it too: A's remaining urgent quest is its own, no switch
    db.chars["B-R"].completed[1] = NOW + 1 * H
    plan = P.Build(db, NOW)
    eq(P.SwitchAdvice(plan, "A-R", NOW), nil, "nothing sooner elsewhere: stay and finish")
end

-- only the other alts' sooner quest is at risk, so only that one counts
-- (seen in-game: Binibini was sent away from a 2 min quest next to it, as the
-- check charged 6 alts for that same 9h quest too)
do
    local db = newDB()
    for _, k in ipairs({ "A-R", "B-R", "C-R", "D-R", "E-R", "F-R" }) do addChar(db, k, { level = 90 }) end
    addQuest(db, 1, { gold = 991, hours = 1.4, zone = "Voidstorm", mapID = 1 })
    addQuest(db, 2, { gold = 988, hours = 9.4, zone = "Voidstorm", mapID = 1 })
    db.chars["A-R"].completed[1] = NOW + 1.4 * H
    local plan = P.Build(db, NOW)
    local full = 0
    for _, st in ipairs(plan.urgent.steps) do full = full + st.minutes end
    check(full * 60 > 1.4 * H * 0.75, "both quests everywhere wouldn't fit comfortably")
    eq(P.SwitchAdvice(plan, "A-R", NOW), nil, "the 1.4h quest alone fits: finish here")
    eq(P.RouteFor(plan, "A-R", NOW).count, 1, "the route keeps the quest next to you")
    plan = P.Build(db, NOW + 24 * 60) -- 1h left
    local a = P.SwitchAdvice(plan, "A-R", NOW + 24 * 60)
    check(a and a.early, "1h left for 5 alts: switch")
end

-- switching never goes in circles: wherever an alt is sent has work to do there
-- (seen in-game: a finished alt -> Yakulto -> Yakulette, as Yakulto's only
-- urgent quest expired 8h later than everyone else's)
do
    local db = newDB()
    for _, k in ipairs({ "A-R", "B-R", "C-R", "D-R" }) do addChar(db, k, { level = 90 }) end
    db.settings.minutesPerQuest = 45 -- tight, so the early switch applies
    addQuest(db, 1, { gold = 100, hours = 3, zone = "Z1", mapID = 1 })
    addQuest(db, 2, { gold = 900, hours = 11, zone = "Z2", mapID = 2 }) -- better gold, later
    addQuest(db, 3, { gold = 500, hours = 7, zone = "Z3", mapID = 3 })
    db.chars["A-R"].completed = { [1] = NOW + 3 * H, [3] = NOW + 7 * H }  -- only the 11h one left
    db.chars["B-R"].completed = { [1] = NOW + 3 * H }                     -- 7h and 11h left
    db.chars["D-R"].completed = { [1] = NOW + 3 * H, [2] = NOW + 11 * H, [3] = NOW + 7 * H } -- all done
    db.chars["A-R"].priority = "high" -- must not jump the queue
    local plan = P.Build(db, NOW)
    eq(plan.urgent.steps[1].charKey, "C-R", "soonest-expiring alt is first in Step 0")
    for _, k in ipairs({ "A-R", "B-R", "D-R" }) do
        local a = P.SwitchAdvice(plan, k, NOW)
        eq(a and a.nextKey, "C-R", k .. " is sent to the alt with the soonest quest")
        local _, nxt = P.NextLogin(plan, k)
        eq(nxt and nxt.charKey, "C-R", k .. ": next login agrees with the alert")
    end
    eq(P.SwitchAdvice(plan, "C-R", NOW), nil, "C has the soonest quest: stay")

    -- follow the advice from D to the end, doing one quest per stop
    local cur, hops, idle, hopped = "D-R", 0, 0, false
    for _ = 1, 60 do
        plan = P.Build(db, NOW)
        local a = P.SwitchAdvice(plan, cur, NOW)
        if a then
            if hopped then idle = idle + 1 end -- sent on without doing anything
            cur, hops, hopped = a.nextKey, hops + 1, true
        else
            local r = P.RouteFor(plan, cur, NOW)
            local q = r.zones[1] and r.zones[1].quests[1]
            if not q then break end
            db.chars[cur].completed[q.questID] = q.expiresAt
            hopped = false
        end
    end
    eq(idle, 0, "never sent on from an alt without doing a quest there")
    for _, k in ipairs({ "A-R", "B-R", "C-R" }) do
        for id = 1, 3 do check(db.chars[k].completed[id], k .. " did quest " .. id) end
    end
end

-- RouteFor: this alt's quests up to the next switch
do
    local function ids(route)
        local out = {}
        for _, z in ipairs(route.zones) do
            for _, q in ipairs(z.quests) do out[#out + 1] = q.questID end
        end
        return table.concat(out, ",")
    end
    -- one alt: urgent first, then the rest of its plan
    local db = newDB()
    addChar(db, "A-R", { level = 90 })
    addQuest(db, 1, { gold = 500, hours = 3, zone = "Z1", mapID = 1 })
    addQuest(db, 2, { gold = 300, hours = 40, zone = "Z2", mapID = 2 })
    local r = P.RouteFor(P.Build(db, NOW), "A-R", NOW)
    eq(ids(r), "1,2", "single alt: urgent then regular")
    eq(r.count, 2, "count")
    eq(r.switch, nil, "no switch due")
    eq(#r.zones, 2, "two zones")
    -- another alt needs the urgent quest too: stop after it
    addChar(db, "B-R", { level = 90 })
    local plan = P.Build(db, NOW)
    r = P.RouteFor(plan, "A-R", NOW)
    eq(ids(r), "1", "other alt has urgent work: route ends after A's urgent quest")
    check(r.switch and r.switch.kind == "urgent" and r.switch.nextKey == "B-R", "then switch to B")
    -- early switch: 1h quest everywhere first, the 5h one later
    db = newDB()
    addChar(db, "A-R", { level = 90 })
    addChar(db, "B-R", { level = 90 })
    db.settings.minutesPerQuest = 20 -- tight
    addQuest(db, 1, { gold = 500, hours = 1, zone = "Z1", mapID = 1 })
    addQuest(db, 2, { gold = 500, hours = 5, zone = "Z2", mapID = 2 })
    db.settings.minutesPerQuest = 4 -- not tight: both in one visit
    r = P.RouteFor(P.Build(db, NOW), "A-R", NOW)
    eq(ids(r), "1,2", "time to spare: the route has both")
    db.settings.minutesPerQuest = 20
    plan = P.Build(db, NOW)
    r = P.RouteFor(plan, "A-R", NOW)
    eq(ids(r), "1", "early switch: only the 1h quest")
    check(r.switch and r.switch.early and r.switch.nextKey == "B-R", "then early switch to B")
    -- after the 1h quest: nothing until the switch
    db.chars["A-R"].completed[1] = NOW + H
    r = P.RouteFor(P.Build(db, NOW), "A-R", NOW)
    eq(r.count, 0, "1h quest done: empty route")
    check(r.now and r.now.early and r.now.nextKey == "B-R", "switch to B first")
    -- back on A after B is done: the 5h quest
    db.chars["B-R"].completed[1] = NOW + H
    r = P.RouteFor(P.Build(db, NOW), "A-R", NOW)
    eq(ids(r):sub(1, 1), "2", "back on A: the 5h quest")
    -- rows keep their positions for waypoints
    db = newDB()
    addChar(db, "A-R", { level = 90 })
    local q = addQuest(db, 7, { zone = "Z1", mapID = 1 })
    q.x, q.y, q.wpMapID = 0.4, 0.6, 1
    r = P.RouteFor(P.Build(db, NOW), "A-R", NOW)
    local row = r.zones[1] and r.zones[1].quests[1]
    check(row and row.x == 0.4 and row.y == 0.6 and row.mapID == 1, "route rows carry x/y/mapID")
end

-- Paused ("not in the mood"): the plan still builds, with a Tips line
do
    local db = newDB({ paused = true })
    addChar(db, "A-R", { level = 90 })
    addQuest(db, 1, { gold = 100, hours = 40 })
    local plan = P.Build(db, NOW)
    check(adviceHas(plan, "^Paused:"), "paused: tip says so")
    eq(#plan.steps, 1, "paused: plan still built")
    db.settings.paused = false
    plan = P.Build(db, NOW)
    check(not adviceHas(plan, "^Paused:"), "not paused: no tip")
end

-- Low-level alts: planned from their own scanned rewards, not the
-- max-level gold; quests only they get gold from aren't planned for max alts
do
    local db = newDB()
    addChar(db, "Max-R", { level = 90 })
    addChar(db, "Low-R", { level = 80, include = true,
        rewards = { [1] = 0, [2] = 250 * G, [3] = 40 * G } })
    addQuest(db, 1, { gold = 100 })   -- max gets 100g, low gets nothing
    addQuest(db, 2, { gold = 100 })   -- low gets 250g
    local q3 = addQuest(db, 3, { gold = 0 })    -- only the low alt gets gold
    q3.gold, q3.lowGold = 0, true
    addQuest(db, 4, { gold = 100 })   -- low alt never scanned it
    local plan = P.Build(db, NOW)
    local max, low = questIds(stepFor(plan, "Max-R")), questIds(stepFor(plan, "Low-R"))
    check(max[1] and max[2] and max[4] and not max[3], "max alt: max-level gold quests only")
    check(not low[1], "low alt: no gold for it -> not planned")
    check(low[2] and low[3], "low alt: its own gold quests planned")
    check(not low[4], "low alt: unscanned quest not planned")
    local lowGold = 0
    for _, b in ipairs(stepFor(plan, "Low-R").bundles) do lowGold = lowGold + b.gold end
    eq(lowGold, 290 * G, "low alt's gold is its own rewards (250 + 40)")
    local g, n = P.Remaining(db, NOW, "Low-R")
    eq(g, 290 * G, "Remaining uses the low alt's rewards")
    eq(n, 2, "Remaining counts only its gold quests")
    -- min gold applies to the low alt's own amount
    db.settings.minGold = 100
    plan = P.Build(db, NOW)
    low = questIds(stepFor(plan, "Low-R"))
    check(low[2] and not low[3], "min gold filters the low alt's own amounts")
end

-- another alt's quest that can't be reached any more isn't planned
do
    local db = newDB()
    addChar(db, "A-R"); addChar(db, "B-R")
    addQuest(db, 1, { hours = 1 })
    addQuest(db, 2, { hours = 5, zone = "Zone2" })
    db.chars["A-R"].completed[1] = NOW + H
    local function at(minsLeft)
        local t = NOW + H - minsLeft * 60
        local plan = P.Build(db, t, "A-R")
        local sees = false
        for _, st in ipairs(plan.urgent.steps) do
            if st.charKey == "B-R" and questIds(st)[1] then sees = true end
        end
        return sees, P.SwitchAdvice(plan, "A-R", t)
    end
    local sees, a = at(15)
    check(sees and a and a.nextKey == "B-R", "15 min left: B can still make it")
    sees, a = at(5)
    check(not sees, "5 min left: login + flight + quest = 9 min, dropped")
    eq(a, nil, "and no alert for it")
    -- the character being played is already there: never dropped
    local t = NOW + H - 5 * 60
    local plan = P.Build(db, t, "B-R")
    check(questIds(plan.urgent.steps[1])[1], "own quest with 5 min left stays")
end

-- the character being played isn't charged a login out of today's time
do
    local db = newDB()
    addChar(db, "A-R")
    addQuest(db, 1, {})
    P.SetToday(db, NOW, NOW + 10 * H, { kind = "mins", mins = 8 }) -- 3 + 4 min
    eq(P.Build(db, NOW, "A-R").totals.laterQuests or 0, 0, "fits without a login")
    eq(P.Build(db, NOW, "B-R").totals.laterQuests, 1, "doesn't fit with one")
end

-- a time choice survives the daily reset when it runs past it
do
    local db = newDB()
    P.SetToday(db, NOW, NOW + H, { kind = "mins", mins = 180 })
    local mins = P.BudgetNow(db, P.GetSettings(db), NOW + 2 * H)
    eq(mins, 60, "an hour after the reset: an hour left")
    local _, info = P.BudgetNow(db, P.GetSettings(db), NOW + 3 * H + 60)
    check(info.timeUp, "then time's up, not asked again at once")
    eq(P.TodayValid(db, NOW + 20 * H), nil, "lapsed the next day")
    P.SetToday(db, NOW, NOW + 20 * H, { kind = "mins", mins = 60 })
    check(P.TodayValid(db, NOW + 19 * H), "before the reset: still today's")
    eq(P.TodayValid(db, NOW + 21 * H), nil, "lapses at the reset")
end

-- "12:30" late in the evening is just after midnight
do
    local base0 = os.time({ year = 2026, month = 3, day = 10, hour = 23, min = 0, sec = 0 })
    local h, m, amb = P.ParseClock("12:30")
    check(amb, "12:30 could be either")
    eq(P.ClockTarget(base0, h, m, os.date, os.time, amb), base0 + 90 * 60, "12:30 at 23:00 -> 00:30")
    eq(P.ClockTarget(base0 + 70 * 60, h, m, os.date, os.time, amb), base0 + 90 * 60, "12:30 at 00:10 -> 00:30")
    eq(P.ClockTarget(base0 - 13 * H, h, m, os.date, os.time, amb), base0 - 13 * H + 150 * 60, "12:30 at 10:00 -> noon")
    local _, _, pm = P.ParseClock("12:30pm")
    check(not pm, "12:30pm is noon")
end

-- Step 0's count leaves out Special Assignments; time advice comes first
do
    local db = newDB()
    addChar(db, "A-R")
    addQuest(db, 1, { hours = 2 })
    addQuest(db, 2, { hours = 2 }).special = true
    db.today = { resetAt = NOW + 10 * H, untilAt = NOW - 60 }
    local plan = P.Build(db, NOW, "A-R")
    eq(plan.totals.urgentQuestCount, 1, "the Special Assignment isn't in Step 0")
    check(plan.advice[1]:find("^Time's up"), "time's up is the first tip")
end

-- Route: nearest first, but soon-expiring before and specials after
do
    local rns = { Planner = P, now = function() return NOW end, RegisterCallback = function() end }
    local oldMap = C_Map
    -- map 2 is the same area at half the scale
    C_Map = { GetWorldPosFromMapPos = function(m, v)
        local f = m == 2 and 2000 or 1000
        return 0, { GetXY = function() return v.x * f, v.y * f end }
    end }
    CreateVector2D = function(x, y) return { x = x, y = y } end
    UnitPosition = function() return 100, 100, 0, 0 end
    assert(loadfile(base .. "/../Route.lua"))("GoldWQPlanner", rns)
    local function q(id, x, hours, special)
        return { questID = id, mapID = 1, x = x, y = x, expiresAt = NOW + hours * H, special = special }
    end
    local out = rns.Route._FromPlayer({ q(1, 0.5, 10), q(2, 0.2, 10), q(3, 0.9, 0.5), q(4, 0.1, 50, true) })
    local ids = {}
    for _, e in ipairs(out) do ids[#ids + 1] = e.questID end
    eq(table.concat(ids, ","), "3,1,2,4", "route order")
    local m2 = q(5, 0.06, 10); m2.mapID = 2
    out = rns.Route._FromPlayer({ q(1, 0.5, 10), m2 })
    eq(out[1].questID, 5, "positions on different maps compared in yards")
    CreateVector2D, UnitPosition = nil, nil
    C_Map = oldMap
end

-- Route: a locked Special Assignment's extra (non-gold) quests come before it
do
    local db = newDB()
    local c = addChar(db, "A-R")
    addQuest(db, -5, { gold = 0, zone = "Z" }).special = true
    db.quests[-5].x, db.quests[-5].y = 0.5, 0.5
    c.saNeed = { [-5] = 2 }
    local function d(id, x, o)
        o = o or {}
        return { questID = id, title = "D" .. id, mapID = 1, x = x, y = 0.5,
                 zoneKey = o.zone or "Z", expiresAt = NOW + (o.left or 9000), elite = o.elite }
    end
    local doable = { [11] = d(11, 0.1), [12] = d(12, 0.2), [13] = d(13, 0.9),
        [14] = d(14, 0.11, { elite = true }), [15] = d(15, 0.12, { zone = "Other" }),
        [16] = d(16, 0.13, { left = 60 }), [17] = d(17, 0.14) }
    local function ids(extra)
        local r = P.RouteFor(P.Build(db, NOW, "A-R"), "A-R", NOW, extra)
        local t = {}
        for _, z in ipairs(r.zones) do for _, q in ipairs(z.quests) do t[#t + 1] = q.questID end end
        return table.concat(t, ","), r
    end
    local here = { mapID = 1, x = 0.0, y = 0.5 }
    local s, r = ids({ doable = doable, from = here, hidden = { [17] = true } })
    eq(s, "11,12,-5", "two nearest quests of the zone, then the Special Assignment")
    eq(r.count, 3, "they count"); eq(r.missing, 0, "none missing")
    s = ids({ doable = doable, from = here, hidden = { [17] = true }, prefer = { [13] = true } })
    eq(s, "13,12,-5", "keeps going to the one picked before")
    db.quests[-5].x = 0.95
    s = ids({ doable = doable, from = { mapID = 9, x = 0.1, y = 0.5 } })
    eq(s, "13,12,-5", "from another zone: nearest to the Special Assignment")
    db.quests[-5].x = 0.5
    s, r = ids({ doable = { [11] = doable[11], [14] = doable[14] }, from = here })
    eq(s, "11,-5", "never an elite"); eq(r.missing, 1, "one missing instead")
    s, r = ids({ doable = { [11] = doable[11] }, from = here })
    eq(s, "11,-5", "not enough known"); eq(r.missing, 1, "says one is missing")
    -- a gold quest in the zone already covers one
    addQuest(db, 1, { gold = 100, zone = "Z" })
    db.quests[1].x, db.quests[1].y = 0.8, 0.5
    doable[1] = d(1, 0.8)
    s = ids({ doable = doable, from = here })
    eq(s, "1,13,-5", "the gold quest counts; one more, near it")
    c.saNeed[-5] = 0
    s = ids({ doable = doable, from = here })
    eq(s, "1,-5", "unlocked: no extras")
end

-- a Prey quest is only for the character hunting it
do
    local db = newDB()
    addChar(db, "A-R"); addChar(db, "B-R")
    addQuest(db, 1, { title = "Prey: Concealed Threat" }).owners = { ["A-R"] = true }
    addQuest(db, 2, { title = "Prey: Old Record" }) -- saved before owners were kept
    local plan = P.Build(db, NOW)
    local a, b = questIds(stepFor(plan, "A-R")), questIds(stepFor(plan, "B-R") or { bundles = {} })
    check(a[1] and not b[1], "only the hunter gets it")
    check(not a[2] and not b[2], "unknown owner: nobody")
    eq(select(2, P.Remaining(db, NOW, "B-R")), 0, "nothing left for B")
end

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
