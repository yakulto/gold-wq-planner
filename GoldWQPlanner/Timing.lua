-- Timing.lua
-- Measures how long each alt takes to do a gold world quest: time spent inside
-- the quest area (C_TaskQuest.IsActive) until turn-in, pausing outside it.
-- When several quests are active at once, elapsed time is split between them,
-- so stacking overlapping quests doesn't make an alt look slow.
-- Also measures the travel gap between one turn-in and the start of the next
-- quest that actually gets completed (fly-throughs don't count).
-- Samples go to Planner.RecordSample / RecordGap (moving averages in the DB).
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
local lastCredit = nil  -- GetTime() of the last time slice handed out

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

local function AnyRunning()
    for _, t in pairs(track) do if t.running then return true end end
    return false
end

local function Update(id, active, now)
    if finished[id] then return end
    local t = track[id]
    if active then
        if not t then
            -- Untainted only if we saw the quest being picked up; a quest that
            -- is simply active (login, /reload, missed event) has an unknown start.
            t = { acc = 0, tainted = not accepted[id] }
            if lastTurnIn and not AnyRunning() then t.gap = now - lastTurnIn end
            track[id] = t
        end
        t.running = true
    elseif t then
        t.running = false
    end
end

local function Sync()
    if not ns.db then return end
    local now = GetTime()
    Credit(now)
    local quests = ns.db.quests or {}
    for id in pairs(quests) do Update(id, api.IsTaskActive(id), now) end
    -- tracked quests that left the DB (pruned / reset) must still pause
    for id in pairs(track) do
        if not quests[id] then Update(id, api.IsTaskActive(id), now) end
    end
end

local function OnTurnedIn(questID)
    if not ns.db then return end
    local now = GetTime()
    Credit(now)
    finished[questID] = true
    local t = track[questID]
    track[questID] = nil
    lastTurnIn = now
    if not t then return end
    if t.tainted then
        if ns.Log then ns.Log("timing %d: not timed (already active at login/reload/loading screen)", questID) end
        return
    end
    local used = ns.Planner.RecordSample(ns.db, ns.charKey, questID, t.acc)
    if ns.Log then
        ns.Log("timing %d: %ds in area, gap %s -> %s", questID, math.floor(t.acc + 0.5),
            t.gap and (math.floor(t.gap + 0.5) .. "s") or "-", used and "recorded" or "rejected (outlier)")
    end
    if used and t.gap then ns.Planner.RecordGap(ns.db, t.gap) end
    if used then ns:Fire("DATA_UPDATED") end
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
        lastTurnIn = nil
        Sync()
    else
        if event == "QUEST_ACCEPTED" then
            -- modern clients pass questID; older ones (questLogIndex, questID)
            local id = arg2 or arg1
            if id then
                accepted[id] = true
                -- a log update may have seen it active a moment before this event
                local t = track[id]
                if t and t.tainted and t.acc < 5 then t.tainted = false end
            end
        end
        Sync()
    end
end)

-- exposed for tests
Timing._Sync, Timing._OnTurnedIn = Sync, OnTurnedIn
