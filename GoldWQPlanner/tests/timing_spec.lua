-- Plain Lua tests for Timing.lua with the WoW API stubbed out.
-- Run from the addon folder:  lua tests/timing_spec.lua
local base = (arg and arg[0] or ""):match("^(.*)[/\\]") or "."

local passed, failed = 0, 0
local function check(cond, msg)
    if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. msg) end
end

local clock = 1000
local active = {}   -- [questID] = true while the player is in the quest area
local handler       -- the event frame's OnEvent

function GetTime() return clock end
function CreateFrame()
    return {
        RegisterEvent = function() end,
        SetScript = function(_, _, fn) handler = fn end,
    }
end

local ns = {
    db = { quests = { [1] = {}, [2] = {}, [3] = {}, [4] = {}, [5] = {} },
           chars = { ["A-R"] = { completed = {} } } },
    charKey = "A-R",
    Fire = function() end,
    api = { IsTaskActive = function(id) return active[id] == true end },
}
assert(loadfile(base .. "/../Planner.lua"))("GoldWQPlanner", ns)
assert(loadfile(base .. "/../Timing.lua"))("GoldWQPlanner", ns)
local function fire(event, arg1) handler(nil, event, arg1) end
local function enter(id) active[id] = true; fire("QUEST_ACCEPTED", id) end
local function leave(id) active[id] = nil; fire("QUEST_LOG_UPDATE") end
local function turnIn(id) fire("QUEST_TURNED_IN", id); active[id] = nil; fire("QUEST_REMOVED", id) end
local function T() return ns.db.timing end
local function avg(id) return T() and T().quests[id] and T().quests[id].avg end
local function near(a, b) return a and math.abs(a - b) < 1e-6 end

fire("PLAYER_ENTERING_WORLD")

-- 1. enter quest 1 at t=1000, finish at t=1150 -> 150s sample
enter(1)
clock = 1150; turnIn(1)
check(near(avg(1), 150), "150s sample recorded")

-- 2. log update between turn-in and removal must not re-track the quest
--    (and must not eat the gap for the next quest)
active[1] = true; fire("QUEST_LOG_UPDATE"); active[1] = nil; fire("QUEST_LOG_UPDATE")

-- 3. fly through quest 5's area (never completed), then quest 2: gap is
--    measured from the last turn-in to quest 2's start and recorded when
--    quest 2 is completed. Leaving for 300s pauses quest 2.
clock = 1170; enter(5)
clock = 1180; leave(5)
clock = 1190; enter(2)
clock = 1250; leave(2)                 -- 60s in area
clock = 1550; enter(2)                 -- back 300s later
clock = 1640; turnIn(2)                -- +90s
check(near(avg(2), 150), "paused time excluded (150s)")
check(T().gap.n == 1 and near(T().gap.avg, 40), "gap 40s recorded on completion, fly-through ignored")

-- 4. two overlapping quests: time is split while both are active
clock = 2000; enter(3)
clock = 2060; enter(4)                 -- 3 alone for 60s
clock = 2120; turnIn(3)                -- both for 60s -> 30s each -> 3 = 90s
clock = 2180; turnIn(4)                -- 4: 30 + 60 = 90s
check(near(avg(3), 90), "overlap split: quest 3 = 90s (" .. tostring(avg(3)) .. ")")
check(near(avg(4), 90), "overlap split: quest 4 = 90s (" .. tostring(avg(4)) .. ")")

-- 5. quest active at a loading screen / reload (no QUEST_ACCEPTED) -> no sample
local n1 = T().quests[1].n
clock = 3000; active[1] = true
fire("PLAYER_ENTERING_WORLD")
clock = 3100; turnIn(1)
check(T().quests[1].n == n1, "quest 1 already finished this session is not re-timed")
active[3] = true; fire("PLAYER_ENTERING_WORLD") -- 3 finished too; use a fresh id
ns.db.quests[6] = {}
active[6] = true; fire("QUEST_LOG_UPDATE")      -- active without an accept event
clock = 3200; turnIn(6); active[3] = nil
check(T().quests[6] == nil, "quest active without QUEST_ACCEPTED is not timed")

-- 5b. world quest that turns active well after the loading screen, with no
--     QUEST_ACCEPTED (seen in game): timed
ns.db.quests[60] = {}
clock = 3500; fire("PLAYER_ENTERING_WORLD")
clock = 3560; active[60] = true; fire("QUEST_LOG_UPDATE")
clock = 3680; turnIn(60)
check(near(avg(60), 120), "quest active a minute after loading, no accept event: timed")
-- ...but one first seen within the grace window after loading is not
ns.db.quests[61] = {}
clock = 3700; fire("PLAYER_ENTERING_WORLD")
clock = 3703; active[61] = true; fire("QUEST_LOG_UPDATE")
clock = 3800; turnIn(61)
check(T().quests[61] == nil, "quest active right after a loading screen: not timed")

-- 6. log update seeing the quest a moment before QUEST_ACCEPTED: still timed
ns.db.quests[7] = {}
clock = 4000; active[7] = true; fire("QUEST_LOG_UPDATE"); fire("QUEST_ACCEPTED", 7)
clock = 4100; turnIn(7)
check(near(avg(7), 100), "accept event right after log update still timed")

-- 7. paused quest survives a loading screen; running one is tainted
ns.db.quests[8], ns.db.quests[9] = {}, {}
clock = 5000; enter(8)
clock = 5100; leave(8)                 -- 8 paused with 100s
enter(9)                               -- 9 running
fire("PLAYER_ENTERING_WORLD")
clock = 5150; enter(8); leave(9)
clock = 5200; turnIn(8)                -- 100 + 50 = 150s
check(near(avg(8), 150), "paused quest keeps its time across a loading screen")
clock = 5300; turnIn(9)
check(T().quests[9] == nil, "quest running during a loading screen not timed")

-- 8. quest pruned from the DB while active still pauses (doesn't block gaps)
ns.db.quests[10] = {}
clock = 6000; enter(10)
ns.db.quests[10] = nil
leave(10)
-- nothing should be considered running now: next quest gets a gap
ns.db.quests[11] = {}
local gapN = T().gap.n
fire("QUEST_TURNED_IN", 999)           -- some other turn-in sets lastTurnIn
clock = 6030; enter(11)
clock = 6130; turnIn(11)
check(T().gap.n == gapN + 1, "pruned quest paused; gap still recorded")

-- 8b. zone-to-zone travel: last turn-in in zone A -> quest start in zone B,
--     across a loading screen (portal), recorded when the B quest completes
ns.db.quests[20] = { mapID = 100 }
ns.db.quests[21] = { mapID = 200 }
clock = 7000; enter(20)
clock = 7100; turnIn(20)                -- done in zone 100
local gapBefore = T().gap.n
fire("PLAYER_ENTERING_WORLD", false)    -- portal loading screen (not a login)
clock = 7220; enter(21)                 -- 120s later, zone 200
clock = 7320; turnIn(21)
check(T().zone and T().zone.n == 1 and near(T().zone.avg, 120), "zone travel 120s recorded across a portal")
check(T().gap.n == gapBefore, "zone travel not counted as an in-zone gap")

-- 8c. login: entering the world after a login -> first quest start; later
--     quests don't count as login
ns.db.quests[22] = { mapID = 200 }
ns.db.quests[23] = { mapID = 200 }
clock = 8000
fire("PLAYER_ENTERING_WORLD", true)     -- isInitialLogin
clock = 8090; enter(22)                 -- 90s after login
clock = 8190; turnIn(22)
check(T().login and T().login.n == 1 and near(T().login.avg, 90), "login time 90s recorded")
clock = 8220; enter(23)
clock = 8320; turnIn(23)
check(T().login.n == 1, "second quest after login doesn't count as login")

-- 8d. login sample has the trusted zone-travel average taken out
for _ = 1, 3 do ns.Planner.RecordZoneTravel(ns.db, 60) end
ns.db.quests[24] = { mapID = 300 }
clock = 9000
fire("PLAYER_ENTERING_WORLD", true)
local zoneAvg = T().zone.avg
clock = 9000 + 200; enter(24)           -- 200s incl. the first flight
clock = 9300; turnIn(24)
local expected = 200 - zoneAvg
-- moving average over two samples (90 and 200 - zoneAvg)
check(near(T().login.avg, 90 + (expected - 90) / 2), "login sample minus the zone-travel average")

-- 8e. non-gold Midnight world quests (not in db.quests) are timed too;
--     pet battles / non-Midnight quests (IsTimeable false) are not
ns.Scanner = {
    IsTimeable = function(id) return id == 50 or id == 52 end,
    ZoneKeyOf = function(id) return id == 52 and "Elsewhere" or "Zone300" end,
}
ns.db.quests[24].zoneKey = "Zone300"
clock = 10000; enter(50)
clock = 10120; turnIn(50)
check(near(avg(50), 120), "non-gold world quest timed (120s)")
clock = 10130; enter(51)
clock = 10200; turnIn(51)
check(avg(51) == nil, "untimeable quest (pet battle / not Midnight) ignored")
clock = 10260; enter(52)                -- other zone: zone travel from quest 51's turn-in
local zn = T().zone.n
clock = 10360; turnIn(52)
check(T().zone.n == zn + 1, "non-gold quest's zone from Scanner.ZoneKeyOf")

-- 8f. Snapshot (timer window) and TIMING_CHANGED / TIMING_RESULT events
do
    local fired = {}
    local oldFire = ns.Fire
    ns.Fire = function(_, ev, ...) fired[#fired + 1] = { ev, ... } end
    ns.db.quests[70], ns.db.quests[71] = {}, {}
    clock = 11000; enter(70)
    clock = 11030; enter(71)
    clock = 11050
    local snap = ns.Timing.Snapshot()
    local s70, s71
    for _, e in ipairs(snap) do
        if e.id == 70 then s70 = e elseif e.id == 71 then s71 = e end
    end
    -- 70: 30s alone + 20s shared = 40s; 71: 10s (live, before any event)
    check(s70 and near(s70.secs, 40) and s70.running, "snapshot: live time with overlap split")
    check(s71 and near(s71.secs, 10), "snapshot: second quest's share")
    leave(71)
    snap = ns.Timing.Snapshot()
    for _, e in ipairs(snap) do if e.id == 71 then s71 = e end end
    check(not s71.running and s71.pausedFor == 0, "snapshot: paused quest")
    local changed = false
    for _, f in ipairs(fired) do if f[1] == "TIMING_CHANGED" then changed = true end end
    check(changed, "TIMING_CHANGED fired on start / pause")
    clock = 11100; turnIn(70)
    local res
    for _, f in ipairs(fired) do if f[1] == "TIMING_RESULT" then res = f end end
    check(res and res[2] == 70 and near(res[3], 90) and res[4] == "recorded", "TIMING_RESULT recorded 90s")
    ns.Fire = oldFire
end

-- 8g. quest already partly done when timing starts (back after a disconnect
--     away from the area): not timed, even with an accept event
do
    local progress = { [80] = true }
    ns.api.QuestHasProgress = function(id) return progress[id] == true end
    ns.db.quests[80], ns.db.quests[81] = {}, {}
    clock = 12000; enter(80)              -- enter() also fires QUEST_ACCEPTED
    clock = 12100; turnIn(80)
    check(T().quests[80] == nil, "quest with progress at start is not timed")
    clock = 12200; enter(81)              -- no progress: timed as usual
    clock = 12300; turnIn(81)
    check(near(avg(81), 100), "quest without progress still timed")
    ns.api.QuestHasProgress = nil
end

-- 9. Reset wipes everything
ns.db.chars["A-R"].timing = { n = 3, ratio = 1 }
ns.Timing.Reset()
check(ns.db.timing == nil and ns.db.chars["A-R"].timing == nil, "Reset clears timing")

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
