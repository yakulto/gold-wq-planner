-- Plain Lua tests for Scanner.lua's locked-quest detection, with the WoW API
-- stubbed out.  Run from the addon folder:
--   lua tests/scanner_spec.lua
local base = (arg and arg[0] or ""):match("^(.*)[/\\]") or "."

local passed, failed = 0, 0
local function check(cond, msg)
    if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. msg) end
end

-- ---- world state the stubs read -------------------------------------------
local NOW = 1000000
local MAP = 2405 -- Voidstorm
local world = {
    onMap = {},     -- [mapID] = { questID, ... } visible to the current char
    completed = {}, -- [questID] = true for the current char
    money = {},     -- [questID] = copper override (default 500g)
    tag = {},       -- [questID] = tag info table
    title = {},     -- [questID] = title override
}

-- ---- WoW globals used by Scanner.lua --------------------------------------
function InCombatLockdown() return false end
function GetTime() return 0 end
function CreateFrame()
    return { RegisterEvent = function() end, SetScript = function() end }
end
-- timers are collected; flushTimers() runs the queued callbacks
local timers = {}
C_Timer = { After = function(delay, fn) timers[#timers + 1] = { delay = delay, fn = fn } end }
local function flushTimers()
    local list = timers
    timers = {}
    for _, t in ipairs(list) do t.fn() end
end

-- ---- addon namespace stubs ------------------------------------------------
local db = { quests = {}, chars = {} }
local current = "A-R"
local ns = {
    db = db,
    now = function() return NOW end,
    Prune = function() end,
    print = function() end,
    Fire = function() end,
}
function ns.RegisterCurrentChar()
    local c = db.chars[current]
    if not c then c = { completed = {}, level = 90, maxLevel = 90 }; db.chars[current] = c end
    return c
end
ns.api = {
    GetMapChildren = function() return nil end,
    GetQuestsOnMap = function(mapID)
        local out = {}
        for _, id in ipairs(world.onMap[mapID] or {}) do
            out[#out + 1] = { questID = id, mapID = mapID, x = 0.5, y = 0.5 }
        end
        return out
    end,
    IsWorldQuest = function() return true end,
    GetTimeLeftSeconds = function() return 3600 * 20 end,
    HaveRewardData = function() return true end,
    RequestRewardData = function() end,
    GetRewardMoney = function(id) return world.money[id] or 500 * 10000 end,
    GetTagInfo = function(id) return world.tag[id] end,
    GetQuestTitle = function(id) return world.title[id] or ("Quest " .. id) end,
    GetQuestZoneID = function() return MAP end,
    GetMapName = function() return "Voidstorm" end,
    IsCompleted = function(id) return world.completed[id] == true end,
    GetSecondsUntilWeeklyReset = function() return 3 * 86400 end,
    GetAreaPOIsForMap = function(mapID)
        local out = {}
        for poiID in pairs((world.pois or {})[mapID] or {}) do out[#out + 1] = poiID end
        return out
    end,
    GetAreaPOIInfo = function(mapID, poiID) return ((world.pois or {})[mapID] or {})[poiID] end,
    GetAreaPOISecondsLeft = function() return nil end,
}

local chunk = assert(loadfile(base .. "/../Scanner.lua"))
chunk("GoldWQPlanner", ns)
local Scan = ns.Scanner.Scan

-- 1. Alt A (faction X) sees quests 1 (faction-locked) and 2.
world.onMap[MAP] = { 1, 2 }
Scan("test")
check(db.quests[1] and db.quests[2], "A recorded both quests")
check(not next(db.chars["A-R"].locked), "A is not locked out of anything")

-- 2. Alt B scans right away: quest 1 is too fresh to judge (grace period).
current = "B-R"
world.onMap[MAP] = { 2 }
Scan("test")
check(db.chars["B-R"].locked[1] == nil, "fresh quest not marked locked")

-- 3. Ten minutes later B scans again and still can't see quest 1 -> locked.
NOW = NOW + 600
Scan("test")
check(db.chars["B-R"].locked[1] ~= nil, "B locked out of quest 1")
check(db.chars["B-R"].locked[2] == nil, "B not locked out of quest 2")

-- 4. Alt C completed quest 1 already (completed WQs vanish from the map):
--    that is a completion, not a lock.
current = "C-R"
world.completed = { [1] = true }
Scan("test")
check(db.chars["C-R"].completed[1] ~= nil, "C has quest 1 completed")
check(db.chars["C-R"].locked[1] == nil, "completed quest not marked locked")
world.completed = {}

-- 5. Map returned no data at all (not loaded yet): no locks inferred.
current = "D-R"
world.onMap[MAP] = {}
Scan("test")
check(db.chars["D-R"].locked == nil or not next(db.chars["D-R"].locked),
    "empty map scan infers no locks")

-- 6. If B later sees quest 1 (e.g. after switching faction), the lock clears.
current = "B-R"
world.onMap[MAP] = { 1, 2 }
Scan("test")
check(db.chars["B-R"].locked[1] == nil, "lock cleared once the quest is visible")

-- 7. Special Assignments: kept without gold (Capstone tag or title prefix),
--    and never inferred as locked for an alt that can't see them yet
current = "A-R"
world.onMap[MAP] = { 1, 2, 20, 21, 22 }
world.money[20] = 0; world.tag[20] = { worldQuestType = 17 }           -- Capstone
world.money[21] = 0; world.title[21] = "Special Assignment: Shade and Claw"
world.money[22] = 0                                                    -- plain 0g WQ
Scan("test")
check(db.quests[20] and db.quests[20].special, "Capstone-tagged SA recorded")
check(db.quests[20] and db.quests[20].gold == 0, "SA recorded with 0 gold")
check(db.quests[21] and db.quests[21].special, "title-prefix SA recorded")
check(db.quests[22] == nil, "normal 0g world quest still ignored")

current = "E-R" -- hasn't unlocked the SAs: they're hidden from its map
world.onMap[MAP] = { 1, 2 }
NOW = NOW + 600
Scan("test")
check(db.chars["E-R"].locked[20] == nil and db.chars["E-R"].locked[21] == nil,
    "hidden SA not marked locked")

-- 7b. SA with no timer and not flagged as a world quest is still kept,
--     expiring at the weekly reset
local realIsWQ, realLeft = ns.api.IsWorldQuest, ns.api.GetTimeLeftSeconds
ns.api.IsWorldQuest = function(id) return id ~= 30 and realIsWQ(id) end
ns.api.GetTimeLeftSeconds = function(id) if id == 30 then return nil end return realLeft(id) end
ns.api.GetSecondsUntilWeeklyReset = function() return 2 * 86400 end
current = "A-R"
world.onMap[MAP] = { 1, 2, 30 }
world.money[30] = 0; world.tag[30] = { worldQuestType = 17 }
Scan("test")
check(db.quests[30] and db.quests[30].special, "SA without WQ flag / timer recorded")
check(db.quests[30] and db.quests[30].expiresAt == NOW + 2 * 86400, "SA expires at weekly reset")
ns.api.IsWorldQuest, ns.api.GetTimeLeftSeconds = realIsWQ, realLeft

-- 7c. locked Special Assignment shown only as a map POI is recorded under
--     -poiID; other POIs are ignored
world.pois = {
    [MAP] = {
        [7001] = { name = "Special Assignment: Ours Once More!", atlasName = "worldquest-icon-specialassignment-locked" },
        [7002] = { name = "Some Flight Point", atlasName = "taxinode" },
        [7003] = { name = "Unnamed", atlasName = "Worldquest-Capstone-Locked" },
    },
}
current = "B-R"
world.onMap[MAP] = { 1, 2 }
Scan("test")
local poiQ = db.quests[-7001]
check(poiQ and poiQ.special and poiQ.poi, "SA POI recorded as special")
check(poiQ and poiQ.title == "Special Assignment: Ours Once More!", "SA POI title kept")
-- "Ours Once More!" has known quest IDs; the stub reports 20h for them
check(poiQ and poiQ.expiresAt == NOW + 3600 * 20, "SA POI time taken from its quest ID")
check(poiQ and poiQ.timeSource == "quest id", "SA time source recorded")
local unk = db.quests[-7003]
check(unk and unk.expiresAt == NOW + ns.api.GetSecondsUntilWeeklyReset(), "unknown SA falls back to weekly reset")
check(db.quests[-7002] == nil, "non-SA POI ignored")
check(db.quests[-7003] and db.quests[-7003].special, "SA detected by atlas name")
check(db.chars["B-R"].locked[-7001] == nil, "SA POI never inferred as locked")
-- 7d. an alt that sees neither the SA POI nor the real SA quest (while the
--     map's POIs load) has completed it; an alt that sees the POI hasn't
world.pois = {
    [MAP] = {
        [7001] = { name = "Special Assignment: Ours Once More!", atlasName = "worldquest-icon-specialassignment-locked" },
        [7002] = { name = "Some Flight Point", atlasName = "taxinode" },
    },
}
current = "B-R"
Scan("test")
check(not (db.chars["B-R"].completed or {})[-7001], "alt seeing the locked POI hasn't completed it")
world.pois = { [MAP] = { [7002] = { name = "Some Flight Point", atlasName = "taxinode" } } }
current = "Quick-R"
Scan("test")   -- a quick scan: "not seen" could mean "not looked at"
check(not (db.chars["Quick-R"].completed or {})[-7001], "quick scan doesn't infer completion from visibility")
current = "Done-R"
Scan("manual") -- a full scan
check(db.chars["Done-R"].completed[-7001] ~= nil, "alt seeing no POI and no quest has completed it (full scan)")
-- an alt with the SA's quest ID flagged completed is done, even if the POI
-- were still visible
world.pois = {
    [MAP] = {
        [7001] = { name = "Special Assignment: Ours Once More!", atlasName = "worldquest-icon-specialassignment-locked" },
    },
}
world.completed = { [91796] = true }
current = "QDone-R"
Scan("test")
check(db.chars["QDone-R"].completed[-7001] ~= nil, "SA completion detected via its quest ID")
world.completed = {}
-- an alt whose map POIs didn't load at all: no inference
world.pois = {}
current = "NoData-R"
Scan("test")
check(not (db.chars["NoData-R"].completed or {})[-7001], "no POI data -> no completion inferred")
world.pois = nil

-- 7g. unlocking a Special Assignment clears the "+N to unlock" for that alt
do
    -- (a) icon switches from the locked graphic to an unlocked one
    world.pois = {
        [MAP] = {
            [7001] = { name = "Special Assignment: Ours Once More!", atlasName = "worldquest-Capstone-questmarker-epic" },
        },
    }
    current = "Unl-R"
    world.onMap[MAP] = { 1, 2 }
    Scan("test")
    check(db.chars["Unl-R"].saNeed[-7001] == 0, "unlocked icon -> 0 needed")

    -- (b) the real SA quest becomes visible (and the icon is gone)
    world.pois = { [MAP] = { [7002] = { name = "Some Flight Point", atlasName = "taxinode" } } }
    world.onMap[MAP] = { 1, 2, 50 }
    world.money[50] = 0
    world.title[50] = "Special Assignment: Ours Once More!"
    world.tag[50] = { worldQuestType = 17 }
    current = "Unl2-R"
    Scan("test")
    check(db.chars["Unl2-R"].saNeed[50] == 0, "real SA quest visible -> 0 needed for it")
    check(db.chars["Unl2-R"].saNeed[-7001] == 0, "...and for its map-icon copy")
    check(not db.chars["Unl2-R"].completed[-7001], "unlocked (quest visible) is not treated as completed")
    world.pois = nil
    world.onMap[MAP] = { 1, 2 }
end

-- 7h. TopZone: sub-areas resolve to their zone (Slayer's Rise -> Voidstorm)
do
    local maps = {
        [12444] = { name = "Slayer's Rise", parentMapID = 12405, mapType = 5 },
        [12405] = { name = "Voidstorm", parentMapID = 2537, mapType = 3 },
        [2537] = { name = "Quel'Thalas", parentMapID = 13, mapType = 2 },
        [12479] = { name = "Voidstorm", parentMapID = 0, mapType = 3 }, -- orphan copy
    }
    C_Map = { GetMapInfo = function(id) return maps[id] end }
    local id, name = ns.Scanner.TopZone(12444)
    check(id == 12405 and name == "Voidstorm", "Slayer's Rise -> Voidstorm")
    id, name = ns.Scanner.TopZone(12405)
    check(id == 12405 and name == "Voidstorm", "a zone resolves to itself")
    id, name = ns.Scanner.TopZone(12479)
    check(name == "Voidstorm", "orphan copy keeps its zone name (grouped by name)")
    C_Map = nil
end

-- 7h2. "(you're here)": the zone you stand in, but not while resting
--      (Silvermoon is a child of Eversong Woods)
do
    local maps = {
        [13001] = { name = "Silvermoon City", parentMapID = 13002, mapType = 3 },
        [13002] = { name = "Eversong Woods", parentMapID = 2537, mapType = 3 },
        [2537] = { name = "Quel'Thalas", parentMapID = 13, mapType = 2 },
    }
    local here = 13001
    C_Map = { GetMapInfo = function(id) return maps[id] end,
              GetBestMapForUnit = function() return here end }
    local oldKey = ns.charKey
    ns.charKey = "Here-R"
    db.here = nil
    local resting = true
    IsResting = function() return resting end
    ns.Scanner.UpdateHere()
    check(db.here == nil, "resting in Silvermoon: no (you're here)")
    check(ns.Scanner.UpdateHere() == false, "no change reported while nothing changes")
    resting = false
    check(ns.Scanner.UpdateHere() == true, "leaving the rest area reports a change")
    check(db.here and db.here.zoneKey == "Eversong Woods", "not resting: Eversong Woods is here")
    resting = true
    check(ns.Scanner.UpdateHere() == true and db.here == nil, "resting again clears it")
    IsResting, C_Map = nil, nil
    db.here, ns.charKey = nil, oldKey
end

-- 7j. a low-level alt's scan keeps its own rewards and never changes the
--     shared (max-level) gold; a max alt corrects a quest that pays it nothing
do
    local oldCurrent, oldKey, oldPlanner = current, ns.charKey, ns.Planner
    ns.Planner = { IsMax = function(c) return (c.level or 0) >= (c.maxLevel or 90) end }
    current = "Low-R"; ns.charKey = "Low-R"
    db.chars["Low-R"] = { completed = {}, level = 80, maxLevel = 90 }
    db.quests[901] = { title = "Shared", gold = 1000 * 10000, expiresAt = NOW + 3600, mapID = MAP }
    world.onMap[MAP] = { 901, 902, 903 }
    world.money[901] = 300 * 10000   -- low alt gets less
    world.money[902] = 0             -- low alt gets nothing
    world.money[903] = 200 * 10000   -- only the low alt gets gold
    Scan("test")
    local low = db.chars["Low-R"]
    check(db.quests[901].gold == 1000 * 10000, "low scan leaves the shared gold alone")
    check(low.rewards and low.rewards[901] == 300 * 10000, "low alt keeps its own reward")
    check(low.rewards[902] == 0, "low alt records no gold for it")
    check(db.quests[903] and db.quests[903].gold == 0 and db.quests[903].lowGold,
        "low-only gold quest stored with no max-level gold")
    -- a max alt scans: 903 pays it nothing -> stays 0; 901 pays 1000g
    current = "MaxScan-R"; ns.charKey = "MaxScan-R"
    world.money[901] = 1000 * 10000
    world.money[903] = 0
    db.quests[904] = { title = "Stale", gold = 50 * 10000, expiresAt = NOW + 3600, mapID = MAP }
    world.onMap[MAP] = { 901, 903, 904 }
    world.money[904] = 0
    Scan("test")
    check(db.quests[904].gold == 0, "max alt corrects a quest that pays max alts nothing")
    check(db.chars["MaxScan-R"].rewards == nil, "max alt keeps no own rewards")
    world.money[901], world.money[902], world.money[903], world.money[904] = nil, nil, nil, nil
    db.quests[901], db.quests[902], db.quests[903], db.quests[904] = nil, nil, nil, nil
    current, ns.charKey, ns.Planner = oldCurrent, oldKey, oldPlanner
end

-- 7i. turning in a world quest lowers that zone's Special Assignment count
--     right away (world bosses don't count), then a rescan confirms
do
    local CT = ns.Scanner._CountTowardUnlock
    db.quests[-9001] = { special = true, poi = true, title = "Special Assignment: X",
                         zone = "Voidstorm", zoneKey = "Voidstorm", expiresAt = NOW + 3 * 86400 }
    local c = { completed = {}, saNeed = { [-9001] = 3 } }
    local realZone = ns.api.GetQuestZoneID
    ns.api.GetQuestZoneID = function() return MAP end   -- MAP's name is "Voidstorm" in the stubs
    check(CT(c, 777) and c.saNeed[-9001] == 2, "normal world quest: 3 -> 2")
    world.tag[778] = { worldQuestType = 18 }              -- world boss
    check(not CT(c, 778) and c.saNeed[-9001] == 2, "world boss doesn't count")
    world.title[779] = "Lair: Someone"
    check(not CT(c, 779) and c.saNeed[-9001] == 2, "Lair quest doesn't count")
    world.title[781] = "Prey: Concealed Threat"
    check(not CT(c, 781) and c.saNeed[-9001] == 2, "Prey quest doesn't count")
    world.title[781] = nil
    c.saNeed[-9001] = 0
    check(not CT(c, 780) and c.saNeed[-9001] == 0, "already unlocked: stays 0")
    ns.api.GetQuestZoneID = realZone
    world.tag[778], world.title[779] = nil, nil
    db.quests[-9001] = nil
end

-- 7j. a real Special Assignment quest teaches its quest ID by title, so
--     completion checks work for assignments missing from the built-in table
do
    current = "Learn-R"
    world.onMap[MAP] = { 1, 2, 61 }
    world.money[61] = 0
    world.title[61] = "Special Assignment: Agents of the Shield"
    world.tag[61] = { worldQuestType = 17 }
    Scan("test")
    local learned = db.saLearned and db.saLearned["Agents of the Shield"]
    check(learned and learned[61], "quest ID learned by title")
    local ids = ns.Scanner.SAQuestIDs("Special Assignment: Agents of the Shield")
    check(ids and ids[1] == 61, "learned ID returned for that title")
    local known = ns.Scanner.SAQuestIDs("Special Assignment: Wraith Wrath")
    check(known and #known == 1 and known[1] == 95918, "built-in primary ID still returned")
    -- regression: the same-named level-80 variant (94866) is not used, so an
    -- alt that did it long ago isn't reported as having done the SA
    -- (an earlier section taught a test ID for this title too, so check
    -- membership rather than the exact list)
    local oom, has = ns.Scanner.SAQuestIDs("Special Assignment: Ours Once More!"), {}
    for _, id in ipairs(oom or {}) do has[id] = true end
    check(has[91796] and not has[94866], "Ours Once More! uses 91796, not the 94866 variant")
    world.onMap[MAP] = { 1, 2 }
    world.title[61], world.tag[61], world.money[61] = nil, nil, nil
end

-- 7e. parsing the map tooltip's widget texts (as seen in 12.1.7)
local PD, PU = ns.Scanner.ParseDuration, ns.Scanner.ParseUnlockNeed
check(PD("Time Left: 6 |4Day:Days; 19 |4Hour:Hours;") == 6 * 86400 + 19 * 3600, "parse days+hours")
check(PD("Time Left: 3 |4Day:Days; 7 |4Hour:Hours;") == 3 * 86400 + 7 * 3600, "parse 3d 7h")
check(PD("Time Left: 45 |4Minute:Minutes;") == 45 * 60, "parse minutes")
check(PD("Time Left: 1 |4Day:Days;") == 86400, "parse singular day")
check(PD("no numbers here") == nil, "unparseable -> nil")
check(PU("Complete 1 |4world quest:world quests; in Zul'Aman to unlock") == 1, "unlock need 1")
check(PU("Complete 3 |4world quest:world quests; in Voidstorm to unlock") == 3, "unlock need 3")

-- 7f. a quest whose timer is briefly unreported keeps its known expiry
--     (regression: urgent quests jumped to the weekly reset and Step 0
--     emptied); normal quests with no timer and no known expiry are skipped
do
    local realLeft = ns.api.GetTimeLeftSeconds
    current = "A-R"
    world.onMap[MAP] = { 40, 41 }
    ns.api.GetTimeLeftSeconds = function(id) if id == 40 then return 2 * 3600 end return realLeft(id) end
    Scan("test")
    local before = db.quests[40] and db.quests[40].expiresAt
    check(before == NOW + 2 * 3600, "urgent quest recorded with 2h left")
    ns.api.GetTimeLeftSeconds = function(id) if id == 40 or id == 41 then return nil end return realLeft(id) end
    db.quests[41] = nil
    Scan("test")
    check(db.quests[40] and db.quests[40].expiresAt == before, "missing timer keeps the known expiry")
    check(db.quests[41] == nil, "plain quest with no timer and no known expiry not recorded")
    ns.api.GetTimeLeftSeconds = realLeft
end

-- 8. max-level alt in a spot with no quest data (e.g. a PvP zone): an empty
--    scan isn't "not unlocked"; it's flagged scanEmpty and retried
flushTimers()          -- let any retry queued by earlier sections run
timers = {}
current = "F-R"
world.onMap[MAP] = {}
NOW = NOW + 600
Scan("login")
local F = db.chars["F-R"]
check(F.scanEmpty == true, "empty scan flagged as no data")
check(not F.wqUnlocked, "empty scan doesn't claim unlocked")
check(timers[1] and timers[1].delay == 15, "retry scheduled after empty scan")
flushTimers()
check(timers[1] and timers[1].delay == 60, "second retry backs off to 60s")
timers = {}

-- 9. completing a tracked WQ proves WQs are unlocked, even with an empty map
current = "G-R"
world.completed = { [2] = true }
Scan("login")
check(db.chars["G-R"].wqUnlocked == true, "completion marks alt unlocked")
world.completed = {}

-- 10. inside an instance: no scan at all
function IsInInstance() return true, "pvp" end
current = "H-R"
Scan("login")
check(db.chars["H-R"] == nil, "no scan inside an instance")
IsInInstance = nil

-- 11. a sooner scan replaces a queued later one; a retry never does
flushTimers(); flushTimers(); timers = {}
current = "A-R"
world.onMap[MAP] = { 1, 2 }
world.completed = {}
ns.Scanner._Schedule(-1, "test") -- replaces whatever earlier sections left queued
flushTimers(); timers = {}
ns.Scanner._Schedule(60, "retry")
local before = #timers
ns.Scanner._Schedule(90, "quest log")
check(#timers == before, "a later request is dropped")
ns.Scanner._Schedule(1, "retry")
check(#timers == before, "a retry doesn't jump the queue")
ns.Scanner._Schedule(3, "turnin")
check(#timers == before + 1 and timers[#timers].delay == 3, "a sooner one replaces it")
do
    local list, scans = timers, 0
    timers = {}
    local real = ns.Scanner.Scan
    ns.Scanner.Scan = function() scans = scans + 1 end
    for _, t in ipairs(list) do t.fn() end
    ns.Scanner.Scan = real
    check(scans == 1, "and only one of them scans")
end

-- 11b. a full scan about to run isn't replaced by a lighter one
do
    timers = {}
    ns.Scanner._Schedule(5, "login")
    ns.Scanner._Schedule(2, "quest log")
    check(#timers == 1, "login scan isn't replaced by a quest log one")
    local real = ns.Scanner.Scan
    ns.Scanner.Scan = function() end
    for _, t in ipairs(timers) do t.fn() end
    timers = {}
    ns.Scanner._Schedule(60, "empty")
    ns.Scanner._Schedule(2, "quest log")
    check(#timers == 2, "a slow retry after an empty scan is")
    for _, t in ipairs(timers) do t.fn() end
    timers = {}
    ns.Scanner.Scan = real
end

-- 12. rewards read once this session aren't waited for again
do
    Scan("test")
    local asked = 0
    ns.api.HaveRewardData = function() return false end
    ns.api.RequestRewardData = function() asked = asked + 1 end
    Scan("test")
    check(asked == 0 and db.pendingRewards.count == 0, "known rewards don't count as loading")
    world.onMap[MAP] = { 1, 2, 99 }
    local gm = ns.api.GetRewardMoney
    ns.api.GetRewardMoney = function(id) if id == 99 then return 0 end return gm(id) end
    Scan("test")
    check(asked == 1 and db.pendingRewards.count == 1, "a new quest's does")
    ns.api.HaveRewardData = function() return true end
    ns.api.GetRewardMoney = gm
    world.onMap[MAP] = { 1, 2 }
end

-- 13. non-gold world quests are kept for the Route (not stored as gold ones)
do
    world.money[70] = 0; world.title[71] = "Lair: Boss"; world.tag[72] = { worldQuestType = 4 }
    world.onMap[MAP] = { 1, 70, 71, 72 }
    Scan("manual")
    local d = ns.Scanner.doable
    check(d[70] and d[70].zoneKey == "Voidstorm" and not db.quests[70], "non-gold quest kept, not stored")
    check(d[1], "gold ones too")
    check(not d[71], "Lair quests don't count")
    world.onMap[MAP] = { 1 }
    Scan("manual")
    check(not d[70], "dropped once it's off the map")
end

-- 14. a Prey quest belongs to the character that saw it
do
    world.title[80] = "Prey: Concealed Threat"
    world.onMap[MAP] = { 1, 80 }
    ns.charKey = "P-R"
    Scan("manual")
    check(db.quests[80] and db.quests[80].prey and db.quests[80].owners["P-R"], "Prey quest owned by its hunter")
    ns.charKey = nil
    world.onMap[MAP] = { 1 }
end

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
