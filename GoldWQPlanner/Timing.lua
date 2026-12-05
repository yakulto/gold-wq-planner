-- Timing.lua
-- Measures how long each alt takes to do a world quest: time spent inside
-- the quest area (quest in the log: api.IsTaskActive) until turn-in, pausing
-- outside it.
-- When several quests are active at once, elapsed time is split between them,
-- so stacking overlapping quests doesn't make an alt look slow.
-- Every Midnight world quest picked up is timed, not just the gold ones
-- (Scanner.IsTimeable: no pet battles or profession quests), so averages
-- fill faster and travel isn't inflated by non-gold quests done in between.
-- Also measures travel, recorded only when the next quest is completed
-- (fly-throughs don't count):
--   gap        last turn-in -> next quest start, same zone
--   zone       last turn-in -> next quest start, different zone (flights,
--              portals and loading screens included)
--   login      entering the world after a login -> first quest start
-- Samples go to Planner.RecordSample / RecordGap / RecordZoneTravel /
-- RecordLogin (moving averages in the DB).
local ADDON, ns = ...
local Timing = {}
ns.Timing = Timing
local api = ns.api

-- Per session (GetTime() is monotonic within a session):
--   track[id] = { running = bool, acc = seconds, tainted = bool, gap = seconds|nil }
local track = {}
local accepted = {}     -- QUEST_ACCEPTED seen for id since entering the world
local finished = {}     -- turned in this session: never track again
local lastTurnIn = nil  -- GetTime() of the last turn-in
local lastTurnInZone = nil -- that quest's zone (mapID)
local loginAt = nil     -- GetTime() of entering the world after a login,
                        -- until the first quest starts
local lastCredit = nil  -- GetTime() of the last time slice handed out
local extra = {}        -- non-gold world quests picked up this session
local enteredAt = nil   -- GetTime() of the last PLAYER_ENTERING_WORLD
-- A quest first seen active this soon after a loading screen may have been
-- running through it (quest data can lag a few seconds behind the event).
local ENTER_GRACE = 10

-- The quest's zone (top level: Slayer's Rise counts as Voidstorm), so moving
-- between sub-areas of one zone isn't timed as zone-to-zone travel.
local function ZoneOf(id)
    local q = ns.db and ns.db.quests and ns.db.quests[id]
    if q then return q.zoneKey or q.zone or q.mapID end
    return ns.Scanner and ns.Scanner.ZoneKeyOf and ns.Scanner.ZoneKeyOf(id) or nil
end

-- Hand the time since the last call to the running quests, split evenly.
local function Credit(now)
    if lastCredit then
        local dt = now - lastCredit
        local n = 0
        for _, t in pairs(track) do if t.running then n = n + 1 end end
        if n > 0 and dt > 0 then
            for _, t in pairs(track) do
                if t.running then t.acc = t.acc + dt / n end
            end
        end
    end
    lastCredit = now
end

local changed = false   -- a quest started / paused / resumed during this Sync

local function AnyRunning()
    for _, t in pairs(track) do if t.running then return true end end
    return false
end

local function Update(id, active, now)
    if finished[id] then return end
    local t = track[id]
    if active then
        if not t then
            -- Unknown start only if it was already active when we entered the
            -- world (login, /reload, loading screen). World quests don't
            -- reliably send QUEST_ACCEPTED as you enter the area, so a quest
            -- that turns active later counts as started now.
            local atEnter = not enteredAt or (now - enteredAt) < ENTER_GRACE
            t = { acc = 0, tainted = atEnter and not accepted[id] }
            -- Already partly done (picked up again after a disconnect, /reload
            -- or logout away from the area): only the rest would be timed.
            if api.QuestHasProgress and api.QuestHasProgress(id) then
                t.tainted, t.progress = true, true
            end
            if ns.Log then
                ns.Log("timing %d: started%s", id, t.progress and " (already partly done, won't be timed)"
                    or t.tainted and " (already active, won't be timed)" or "")
            end
            if not AnyRunning() then
                if lastTurnIn then
                    local zone = ZoneOf(id)
                    if zone and lastTurnInZone and zone ~= lastTurnInZone then
                        t.zoneGap = now - lastTurnIn
                    else
                        t.gap = now - lastTurnIn
                    end
                elseif loginAt then
                    t.loginGap = now - loginAt
                end
            end
            loginAt = nil -- only the first quest after a login measures login
            track[id] = t
            changed = true
        end
        if not t.running then changed = true end
        t.running = true
    elseif t then
        if t.running then t.pausedAt = now; changed = true end
        t.running = false
    end
end

local function Sync()
    if not ns.db then return end
    local now = GetTime()
    Credit(now)
    changed = false
    local quests = ns.db.quests or {}
    for id in pairs(quests) do Update(id, api.IsTaskActive(id), now) end
    for id in pairs(extra) do
        if not quests[id] and not track[id] then Update(id, api.IsTaskActive(id), now) end
    end
    -- tracked quests that left the DB (pruned / reset) must still pause
    for id in pairs(track) do
        if not quests[id] then Update(id, api.IsTaskActive(id), now) end
    end
    if changed then ns:Fire("TIMING_CHANGED") end
end

local function OnTurnedIn(questID)
    if not ns.db then return end
    local now = GetTime()
    Credit(now)
    finished[questID] = true
    extra[questID] = nil
    local t = track[questID]
    track[questID] = nil
    lastTurnIn = now
    lastTurnInZone = ZoneOf(questID)
    if not t then return end
    if t.tainted then
        if ns.Log then
            ns.Log("timing %d: not timed (%s)", questID, t.progress and "already partly done when timing started"
                or "already active at login/reload/loading screen")
        end
        ns:Fire("TIMING_RESULT", questID, t.acc, "untimed")
        return
    end
    local used = ns.Planner.RecordSample(ns.db, ns.charKey, questID, t.acc, ns.now and ns.now() or nil)
    local P = ns.Planner
    local why = used and "recorded" or (t.acc < P.SAMPLE_MIN and "short")
        or (t.acc > P.SAMPLE_MAX and "long") or "outlier"
    ns:Fire("TIMING_RESULT", questID, t.acc, why)
    if ns.Log then
        local function s(v) return v and (math.floor(v + 0.5) .. "s") or "-" end
        ns.Log("timing %d: %ds in area, gap %s, zone travel %s, login %s -> %s", questID,
            math.floor(t.acc + 0.5), s(t.gap), s(t.zoneGap), s(t.loginGap),
            used and "recorded" or "rejected (outlier)")
    end
    if used and t.gap then ns.Planner.RecordGap(ns.db, t.gap) end
    if used and t.zoneGap then ns.Planner.RecordZoneTravel(ns.db, t.zoneGap) end
    if used and t.loginGap then ns.Planner.RecordLogin(ns.db, t.loginGap) end
    if used then ns:Fire("DATA_UPDATED") end
end

-- The quests being timed right now, for the timer window:
-- { id, secs (live, including the share since the last event), running,
--   tainted, pausedFor (seconds since it paused, nil while running) }.
function Timing.Snapshot()
    local now = GetTime()
    local n = 0
    for _, t in pairs(track) do if t.running then n = n + 1 end end
    local pending = (lastCredit and n > 0) and (now - lastCredit) / n or 0
    local out = {}
    for id, t in pairs(track) do
        out[#out + 1] = {
            id = id,
            secs = t.acc + (t.running and pending or 0),
            running = t.running and true or false,
            tainted = t.tainted and true or false,
            progress = t.progress and true or false, -- tainted because already partly done
            pausedFor = (not t.running and t.pausedAt) and (now - t.pausedAt) or nil,
        }
    end
    table.sort(out, function(a, b) return a.id < b.id end)
    return out
end

function Timing.Reset()
    if not ns.db then return end
    ns.db.timing = nil
    for _, c in pairs(ns.db.chars or {}) do
        if type(c) == "table" then c.timing = nil end
    end
    ns:Fire("DATA_UPDATED")
end

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_ENTERING_WORLD")
f:RegisterEvent("QUEST_ACCEPTED")
f:RegisterEvent("QUEST_REMOVED")
f:RegisterEvent("QUEST_LOG_UPDATE")
f:RegisterEvent("QUEST_TURNED_IN")
f:SetScript("OnEvent", function(_, event, arg1, arg2)
    if not ns.db then return end
    if event == "QUEST_TURNED_IN" then
        OnTurnedIn(arg1)
    elseif event == "PLAYER_ENTERING_WORLD" then
        -- A loading screen breaks continuity only for quests running right
        -- now; paused quests keep their (valid) accumulated time.
        Credit(GetTime())
        for _, t in pairs(track) do
            if t.running then t.tainted = true end
        end
        accepted = {}
        enteredAt = GetTime()
        if arg1 then
            -- a real login (isInitialLogin): start the login clock
            lastTurnIn, lastTurnInZone = nil, nil
            loginAt = GetTime()
        end
        -- other loading screens (portals, instances, /reload) keep the last
        -- turn-in: they're part of travelling to the next zone
        Sync()
    else
        if event == "QUEST_ACCEPTED" then
            -- modern clients pass questID; older ones (questLogIndex, questID)
            local id = arg2 or arg1
            if id then
                accepted[id] = true
                if not (ns.db.quests and ns.db.quests[id]) and ns.Scanner
                    and ns.Scanner.IsTimeable and ns.Scanner.IsTimeable(id) then
                    extra[id] = true
                end
                -- a log update may have seen it active a moment before this event
                local t = track[id]
                if t and t.tainted and not t.progress and t.acc < 5 then
                    t.tainted = false
                    if ns.Log then ns.Log("timing %d: picked up just now after all, will be timed", id) end
                end
            end
        end
        Sync()
    end
end)

-- exposed for tests
Timing._Sync, Timing._OnTurnedIn = Sync, OnTurnedIn
