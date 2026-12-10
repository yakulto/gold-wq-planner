-- Core.lua
-- Namespace, DB init/defaults, API wrappers, helpers, event frame, slash commands.
local ADDON, ns = ...
ns.ADDON = ADDON
ns.callbacks = {}
ns.planDirty = true

local floor, max = math.floor, math.max

---------------------------------------------------------------------------
-- Tiny callback system
---------------------------------------------------------------------------
function ns:RegisterCallback(event, fn)
    local t = ns.callbacks[event]
    if not t then
        t = {}
        ns.callbacks[event] = t
    end
    t[#t + 1] = fn
end

function ns:Fire(event, ...)
    if event == "DATA_UPDATED" then ns.planDirty = true end
    local t = ns.callbacks[event]
    if not t then return end
    for i = 1, #t do
        local ok, err = pcall(t[i], ...)
        if not ok then
            if ns.Log then ns.Log("ERROR in %s handler: %s", tostring(event), tostring(err)) end
            if geterrorhandler then geterrorhandler()(err) end
        end
    end
end

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------
function ns.now()
    if GetServerTime then return GetServerTime() end
    return time()
end

function ns.print(msg)
    print("|cffffd100GoldWQ:|r " .. tostring(msg))
end

-- Coin-texture string (for tooltips).
function ns.FormatMoney(copper)
    copper = copper or 0
    if C_CurrencyInfo and C_CurrencyInfo.GetCoinTextureString then
        return C_CurrencyInfo.GetCoinTextureString(copper)
    end
    if GetMoneyString then return GetMoneyString(copper) end
    return ns.Planner.GoldText(copper)
end

function ns.FormatTimeLeft(sec)
    if not sec or sec <= 0 then return "expired" end
    local d = floor(sec / 86400)
    local h = floor((sec % 86400) / 3600)
    local m = floor((sec % 3600) / 60)
    if d > 0 then return d .. "d " .. h .. "h" end
    if h > 0 then return h .. "h " .. m .. "m" end
    return max(m, 1) .. "m"
end

function ns.FormatAge(ts)
    if not ts then return "never" end
    local d = ns.now() - ts
    if d < 60 then return "just now" end
    if d < 3600 then return floor(d / 60) .. "m ago" end
    if d < 86400 then return floor(d / 3600) .. "h ago" end
    return floor(d / 86400) .. "d ago"
end

-- "Daily reset 7h 12m · Weekly 3d 6h" from the game's own reset timers
-- (nil if the client doesn't report them). The fallbacks in ns.api are for
-- expiry estimates only; a countdown must not show made-up values.
function ns.ResetText()
    local D = C_DateAndTime
    if not D then return nil end
    local parts = {}
    if D.GetSecondsUntilDailyReset then
        local ok, s = pcall(D.GetSecondsUntilDailyReset)
        if ok and type(s) == "number" and s > 0 then parts[#parts + 1] = "Daily reset " .. ns.FormatTimeLeft(s) end
    end
    if D.GetSecondsUntilWeeklyReset then
        local ok, s = pcall(D.GetSecondsUntilWeeklyReset)
        if ok and type(s) == "number" and s > 0 then parts[#parts + 1] = "Weekly " .. ns.FormatTimeLeft(s) end
    end
    if #parts == 0 then return nil end
    return table.concat(parts, "  \194\183  ")
end

local planCache, planAt = nil, 0
function ns.GetPlan()
    local now = ns.now()
    if ns.planDirty or not planCache or (now - planAt) > 30 then
        planCache = ns.Planner.Build(ns.db, now, ns.charKey)
        planAt = now
        ns.planDirty = false
    end
    return planCache
end

---------------------------------------------------------------------------
-- API wrappers (current name first, then legacy; always nil-safe)
---------------------------------------------------------------------------
local api = {}
ns.api = api

function api.GetQuestsOnMap(mapID)
    if not C_TaskQuest then return nil end
    local fn = C_TaskQuest.GetQuestsOnMap or C_TaskQuest.GetQuestsForPlayerByMapID
    if not fn then return nil end
    local ok, res = pcall(fn, mapID)
    if ok then return res end
end

function api.IsWorldQuest(questID)
    if C_QuestLog and C_QuestLog.IsWorldQuest then
        local ok, res = pcall(C_QuestLog.IsWorldQuest, questID)
        return ok and res and true or false
    end
    return false
end

function api.GetTimeLeftSeconds(questID)
    if not C_TaskQuest then return nil end
    if C_TaskQuest.GetQuestTimeLeftSeconds then
        local ok, s = pcall(C_TaskQuest.GetQuestTimeLeftSeconds, questID)
        if ok and s then return s end
    end
    if C_TaskQuest.GetQuestTimeLeftMinutes then
        local ok, m = pcall(C_TaskQuest.GetQuestTimeLeftMinutes, questID)
        if ok and m then return m * 60 end
    end
    return nil
end

-- Area POIs (map banners/icons). Locked Special Assignments are shown this
-- way instead of as task quests.
function api.GetAreaPOIsForMap(mapID)
    if C_AreaPoiInfo and C_AreaPoiInfo.GetAreaPOIForMap then
        local ok, res = pcall(C_AreaPoiInfo.GetAreaPOIForMap, mapID)
        if ok and type(res) == "table" then return res end
    end
    return {}
end

function api.GetAreaPOIInfo(mapID, poiID)
    if C_AreaPoiInfo and C_AreaPoiInfo.GetAreaPOIInfo then
        local ok, res = pcall(C_AreaPoiInfo.GetAreaPOIInfo, mapID, poiID)
        if ok then return res end
    end
    return nil
end

function api.GetAreaPOISecondsLeft(poiID)
    if C_AreaPoiInfo and C_AreaPoiInfo.GetAreaPOISecondsLeft then
        local ok, s = pcall(C_AreaPoiInfo.GetAreaPOISecondsLeft, poiID)
        if ok and type(s) == "number" and s > 0 then return s end
    end
    return nil
end

-- Seconds until the daily reset (fallback: 24h).
function api.GetSecondsUntilDailyReset()
    if C_DateAndTime and C_DateAndTime.GetSecondsUntilDailyReset then
        local ok, s = pcall(C_DateAndTime.GetSecondsUntilDailyReset)
        if ok and type(s) == "number" and s > 0 then return s end
    end
    return 86400
end

-- Seconds until the weekly reset (fallback: 3 days).
function api.GetSecondsUntilWeeklyReset()
    if C_DateAndTime and C_DateAndTime.GetSecondsUntilWeeklyReset then
        local ok, s = pcall(C_DateAndTime.GetSecondsUntilWeeklyReset)
        if ok and type(s) == "number" and s > 0 then return s end
    end
    return 3 * 86400
end

-- True while the player is inside a world quest's area. A world quest is in
-- the quest log only while you're in its area, so that is the signal.
-- (C_TaskQuest.IsActive is true for any available world quest, anywhere:
-- using it made every gold quest look "running" from login.)
function api.IsTaskActive(questID)
    if C_QuestLog and C_QuestLog.IsOnQuest then
        local ok, res = pcall(C_QuestLog.IsOnQuest, questID)
        if ok then return res and true or false end
    end
    if C_QuestLog and C_QuestLog.GetLogIndexForQuestID then
        local ok, idx = pcall(C_QuestLog.GetLogIndexForQuestID, questID)
        if ok then return idx ~= nil end
    end
    return false
end

-- True if the quest's objectives are already partly done (kills counted,
-- progress bar above 0%): picked up again after a disconnect, /reload or
-- logout away from the area. Unknown / not loaded yet counts as no progress.
function api.QuestHasProgress(questID)
    if C_QuestLog and C_QuestLog.GetQuestObjectives then
        local ok, objs = pcall(C_QuestLog.GetQuestObjectives, questID)
        if ok and type(objs) == "table" then
            for _, o in ipairs(objs) do
                if type(o) == "table" and ((tonumber(o.numFulfilled) or 0) > 0 or o.finished) then
                    return true
                end
            end
        end
    end
    if GetQuestProgressBarPercent then
        local ok, pct = pcall(GetQuestProgressBarPercent, questID)
        if ok and (tonumber(pct) or 0) > 0 then return true end
    end
    return false
end

function api.HaveRewardData(questID)
    if HaveQuestRewardData then
        local ok, res = pcall(HaveQuestRewardData, questID)
        return ok and res and true or false
    end
    return true
end

function api.RequestRewardData(questID)
    if C_TaskQuest and C_TaskQuest.RequestPreloadRewardData then
        pcall(C_TaskQuest.RequestPreloadRewardData, questID)
    end
end

function api.GetRewardMoney(questID)
    if GetQuestLogRewardMoney then
        local ok, res = pcall(GetQuestLogRewardMoney, questID)
        if ok then return res or 0 end
    end
    return 0
end

function api.GetQuestTitle(questID)
    if C_TaskQuest and C_TaskQuest.GetQuestInfoByQuestID then
        local ok, title = pcall(C_TaskQuest.GetQuestInfoByQuestID, questID)
        if ok and title and title ~= "" then return title end
    end
    if C_QuestLog and C_QuestLog.GetTitleForQuestID then
        local ok, title = pcall(C_QuestLog.GetTitleForQuestID, questID)
        if ok and title and title ~= "" then return title end
    end
    return nil
end

function api.GetQuestZoneID(questID)
    if C_TaskQuest and C_TaskQuest.GetQuestZoneID then
        local ok, id = pcall(C_TaskQuest.GetQuestZoneID, questID)
        if ok and id and id ~= 0 then return id end
    end
    return nil
end

function api.GetMapName(mapID)
    if mapID and C_Map and C_Map.GetMapInfo then
        local ok, info = pcall(C_Map.GetMapInfo, mapID)
        if ok and info then return info.name end
    end
    return nil
end

function api.GetMapChildren(mapID)
    if C_Map and C_Map.GetMapChildrenInfo then
        local ok, res = pcall(C_Map.GetMapChildrenInfo, mapID, nil, true)
        if ok then return res end
    end
    return nil
end

function api.IsCompleted(questID)
    if C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted then
        local ok, res = pcall(C_QuestLog.IsQuestFlaggedCompleted, questID)
        return ok and res and true or false
    end
    return false
end

function api.GetTagInfo(questID)
    if C_QuestLog and C_QuestLog.GetQuestTagInfo then
        local ok, res = pcall(C_QuestLog.GetQuestTagInfo, questID)
        if ok then return res end
    end
    return nil
end

function api.GetMaxLevel()
    if GetMaxLevelForPlayerExpansion then
        local ok, res = pcall(GetMaxLevelForPlayerExpansion)
        if ok and res then return res end
    end
    return 90
end

---------------------------------------------------------------------------
-- SavedVariables
---------------------------------------------------------------------------
function ns.Prune(now)
    local db = ns.db
    if not db then return end
    for id, q in pairs(db.quests) do
        if type(q) ~= "table" or type(q.expiresAt) ~= "number" or q.expiresAt < now then
            db.quests[id] = nil
        end
    end
    -- grace period: re-scans can shift a quest's expiry by about a minute
    for _, c in pairs(db.chars) do
        if type(c) == "table" then
            -- unlock counts for Special Assignments that are gone (expired /
            -- rotated out of the stored quests)
            if type(c.saNeed) == "table" then
                for key in pairs(c.saNeed) do
                    if not db.quests[key] then c.saNeed[key] = nil end
                end
            end
            -- a low-level alt's own rewards, for quests still stored
            if type(c.rewards) == "table" then
                for id in pairs(c.rewards) do
                    if not db.quests[id] then c.rewards[id] = nil end
                end
            end
            for _, field in ipairs({ "completed", "locked" }) do
                local t = c[field]
                if type(t) == "table" then
                    for id, exp in pairs(t) do
                        if type(exp) ~= "number" or exp < now - 600 then
                            t[id] = nil
                        end
                    end
                end
            end
        end
    end
end

function ns.InitDB()
    GoldWQPlannerDB = GoldWQPlannerDB or {}
    local db = GoldWQPlannerDB
    db.version = db.version or 1
    db.settings = db.settings or {}
    for k, v in pairs(ns.Planner.DEFAULT_SETTINGS) do
        if db.settings[k] == nil then db.settings[k] = v end
    end
    db.chars = db.chars or {}
    db.quests = db.quests or {}
    db.ui = db.ui or {}
    ns.db = db
    ns.Prune(ns.now())
end

local function CharKey()
    local name = UnitName("player")
    local realm = GetNormalizedRealmName and GetNormalizedRealmName()
    if not realm or realm == "" then
        realm = (GetRealmName() or ""):gsub("%s", "")
    end
    return name .. "-" .. realm, name, realm
end

-- Creates/updates the record for the logged-in character and returns it.
function ns.RegisterCurrentChar()
    local key, name, realm = CharKey()
    ns.charKey = key
    local c = ns.db.chars[key]
    if not c then
        c = { completed = {} }
        ns.db.chars[key] = c
    end
    c.completed = c.completed or {}
    c.name, c.realm = name, realm
    c.class = select(2, UnitClass("player"))
    c.level = UnitLevel("player")
    c.maxLevel = api.GetMaxLevel()
    c.gold = GetMoney()
    return c
end

---------------------------------------------------------------------------
-- Login reminder: this alt's urgent (Step 0) quests, once per UI load,
-- after the first scans have had time to finish.
---------------------------------------------------------------------------
local ALERT_DELAY = 20
local function LoginAlert()
    if not (ns.db and ns.charKey and ns.Planner) then return end
    local st = ns.Planner.GetSettings(ns.db)
    if not st.loginAlert or st.paused then return end
    local plan = ns.GetPlan()
    local list = ns.Planner.UrgentFor(plan, ns.charKey)
    if #list == 0 then
        -- nothing urgent: if this character is done, say who to log in next
        local cur, nxt = ns.Planner.NextLogin(plan, ns.charKey)
        -- quests only past the daily budget still count as "left"
        if not cur and nxt and ns.Planner.LaterCount(plan, ns.charKey) == 0 then
            ns.print(string.format("nothing left on this character \226\128\148 next login: %s (%d %s, %s).",
                tostring(nxt.charName), nxt.quests or 0, (nxt.quests or 0) == 1 and "quest" or "quests",
                ns.Planner.GoldText(nxt.gold or 0)))
        end
        return
    end
    local now = ns.now()
    ns.print(string.format("%d urgent gold %s for this character (Step 0):",
        #list, #list == 1 and "quest" or "quests"))
    for i = 1, math.min(3, #list) do
        local q = list[i]
        print(string.format("  |cffff5050%s|r - %s - %s - expires in %s",
            tostring(q.title), tostring(q.zone or "?"), ns.Planner.RewardText(q),
            ns.FormatTimeLeft((q.expiresAt or now) - now)))
    end
    if #list > 3 then print(string.format("  ...and %d more. /goldwq to see the plan.", #list - 3)) end
end
ns.LoginAlert = LoginAlert

ns:RegisterCallback("LOGIN", function()
    if C_Timer and C_Timer.After then C_Timer.After(ALERT_DELAY, LoginAlert) end
end)

---------------------------------------------------------------------------
-- Expiry warning while playing: once per quest per session, when one of
-- this character's planned quests is about to expire (expiryWarnMinutes).
---------------------------------------------------------------------------
local warned = {}
local function ExpiryCheck()
    if not (ns.db and ns.charKey and ns.Planner) then return end
    local st = ns.Planner.GetSettings(ns.db)
    local mins = st.expiryWarnMinutes or 0
    if mins <= 0 or st.paused then return end
    local now = ns.now()
    for _, q in ipairs(ns.Planner.ExpiringFor(ns.GetPlan(), ns.charKey, now, mins * 60)) do
        if not warned[q.questID] then
            warned[q.questID] = true
            local msg = string.format("%s (%s, %s) expires in %s",
                tostring(q.title), tostring(q.zone or "?"), ns.Planner.RewardText(q),
                ns.FormatTimeLeft(q.expiresAt - now))
            ns.print("|cffff5050Expiring soon:|r " .. msg)
            if UIErrorsFrame and UIErrorsFrame.AddMessage then
                pcall(UIErrorsFrame.AddMessage, UIErrorsFrame, "Gold WQ: " .. msg, 1, 0.31, 0.31)
            end
            if PlaySound and SOUNDKIT and SOUNDKIT.RAID_WARNING then
                pcall(PlaySound, SOUNDKIT.RAID_WARNING)
            end
        end
    end
end
ns.ExpiryCheck = ExpiryCheck

ns:RegisterCallback("LOGIN", function()
    if C_Timer and C_Timer.NewTicker then C_Timer.NewTicker(60, ExpiryCheck) end
end)

---------------------------------------------------------------------------
-- Switch alert: when this character has no urgent (Step 0) quests left but
-- other alts do (or the ones left here expire well after theirs), say so loudly (chat, on-screen, sound) and repeat every
-- 10 min while you stay; when it has nothing left at all, say who's next
-- (once). Checked after plan updates (turn-ins) and every minute.
---------------------------------------------------------------------------
local SWITCH_REPEAT = 600
local switchKey, switchAt = nil, 0
local switchReady = false -- not before the login reminder has run

-- What makes it a new alert. Not the quest count: that changes by itself as
-- quests expire. "Done here" is said once, whoever turns out to be next.
local function SwitchKey(a)
    if a.kind == "done" then return "done" end
    return a.kind .. (a.early and "-early|" or "|") .. tostring(a.nextKey)
end

local function SwitchCheck()
    if not (switchReady and ns.db and ns.charKey and ns.Planner) then return end
    local st = ns.Planner.GetSettings(ns.db)
    if not st.switchAlert or st.paused then return end
    if InCombatLockdown and InCombatLockdown() then return end
    local now = ns.now()
    local a = ns.Planner.SwitchAdvice(ns.GetPlan(), ns.charKey, now)
    if not a then switchKey = nil; return end
    local key = SwitchKey(a)
    local repeatDue = a.kind == "urgent" and (now - switchAt) >= SWITCH_REPEAT
    if key == switchKey and not repeatDue then return end
    switchKey, switchAt = key, now
    local msg
    if a.kind == "urgent" then
        msg = string.format("Switch to %s now: %d urgent %s on %d %s, first expires in %s (~%s of urgent work left).",
            tostring(a.nextName), a.quests, a.quests == 1 and "quest" or "quests",
            a.alts, a.alts == 1 and "alt" or "alts", ns.FormatTimeLeft(a.expiresIn),
            ns.Planner.FormatMinutes(a.minutes))
        if a.tight then msg = msg .. " Running out of time!" end
        if a.back then
            msg = msg .. string.format(" Come back here for %s%s (expires in %s).",
                tostring(a.back.title),
                a.back.count > 1 and string.format(" and %d more", a.back.count - 1) or "",
                ns.FormatTimeLeft(a.back.expiresIn))
        end
    else
        msg = string.format("Done here. Log in %s next (%d %s, %s).", tostring(a.nextName),
            a.quests or 0, (a.quests or 0) == 1 and "quest" or "quests", ns.Planner.GoldText(a.gold or 0))
    end
    ns.print((a.kind == "urgent" and "|cffff5050" or "|cff66dd66") .. msg .. "|r")
    if a.kind == "urgent" then
        if RaidNotice_AddMessage and RaidWarningFrame and ChatTypeInfo and ChatTypeInfo["RAID_WARNING"] then
            pcall(RaidNotice_AddMessage, RaidWarningFrame, "Gold WQ: " .. msg, ChatTypeInfo["RAID_WARNING"])
        elseif UIErrorsFrame and UIErrorsFrame.AddMessage then
            pcall(UIErrorsFrame.AddMessage, UIErrorsFrame, "Gold WQ: " .. msg, 1, 0.31, 0.31)
        end
        if PlaySound and SOUNDKIT and SOUNDKIT.RAID_WARNING then
            pcall(PlaySound, SOUNDKIT.RAID_WARNING)
        end
    elseif UIErrorsFrame and UIErrorsFrame.AddMessage then
        pcall(UIErrorsFrame.AddMessage, UIErrorsFrame, "Gold WQ: " .. msg, 0.4, 0.87, 0.4)
    end
end
ns.SwitchCheck = SwitchCheck

-- "Not in the mood": pause / resume every reminder, alert and the timer
-- window. Scanning and timing keep running, so data stays current.
function ns.SetPaused(paused)
    if not (ns.db and ns.db.settings) then return end
    ns.db.settings.paused = paused and true or false
    ns.print(paused and "Paused: no reminders, alerts or timer window. /goldwq pause to resume."
        or "Resumed: reminders, alerts and the timer window are back.")
    if not paused then switchKey = nil end -- say where things stand again
    if ns.Timer then ns.Timer.Refresh() end
    ns:Fire("DATA_UPDATED")
end

function ns.IsPaused()
    return ns.db and ns.Planner.GetSettings(ns.db).paused and true or false
end

ns:RegisterCallback("LOGIN", function()
    if not (C_Timer and C_Timer.After) then return end
    C_Timer.After(ALERT_DELAY + 5, function()
        -- the login reminder already named the next alt when this one has
        -- nothing left; don't repeat that, but do raise the urgent case
        local a = ns.db and ns.charKey and ns.Planner.SwitchAdvice(ns.GetPlan(), ns.charKey, ns.now())
        if a and a.kind == "done" then
            switchKey = SwitchKey(a)
        end
        switchReady = true
        SwitchCheck()
        if C_Timer.NewTicker then C_Timer.NewTicker(60, SwitchCheck) end
    end)
end)
-- after a turn-in the plan changes: check shortly after (scans settle)
local switchPending = false
ns:RegisterCallback("DATA_UPDATED", function()
    if not switchReady or switchPending or not (C_Timer and C_Timer.After) then return end
    switchPending = true
    C_Timer.After(2, function() switchPending = false; SwitchCheck() end)
end)

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 == ADDON then
            ns.InitDB()
            ns:Fire("DB_READY")
        end
    elseif event == "PLAYER_LOGIN" then
        if not ns.db then ns.InitDB() end
        ns.RegisterCurrentChar()
        ns:Fire("LOGIN")
        ns:Fire("DATA_UPDATED")
    end
end)

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------
StaticPopupDialogs["GOLDWQPLANNER_RESET"] = {
    text = "Gold WQ Planner: delete ALL stored quests, characters and settings?",
    button1 = YES,
    button2 = NO,
    OnAccept = function()
        if not ns.db then return end
        wipe(ns.db)
        ns.InitDB()
        ns.RegisterCurrentChar()
        -- mode, lock and toggles back to the fresh defaults
        if ns.UI and ns.UI.ResetState then pcall(ns.UI.ResetState) end
        ns:Fire("DATA_UPDATED")
        if ns.Scanner then ns.Scanner.Scan("reset", true) end
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

---------------------------------------------------------------------------
-- Addon compartment (the addon button by the minimap). The .toc names these
-- globals via AddonCompartmentFunc / FuncOnEnter / FuncOnLeave.
---------------------------------------------------------------------------
function GoldWQPlanner_OnAddonCompartmentClick()
    if ns.UI then ns.UI.Toggle() end
end

function GoldWQPlanner_OnAddonCompartmentEnter(_, button)
    if not GameTooltip then return end
    GameTooltip:SetOwner(button or UIParent, "ANCHOR_LEFT")
    GameTooltip:AddLine("Gold WQ Planner")
    if ns.db and ns.charKey and ns.Planner then
        local ok, gold, n = pcall(ns.Planner.Remaining, ns.db, ns.now(), ns.charKey)
        if ok and n and n > 0 then
            GameTooltip:AddLine(string.format("%d gold quests left on this character: %s",
                n, ns.Planner.GoldText(gold)), 1, 1, 1)
        end
    end
    if ns.NextLoginText and ns.db and ns.Planner then
        local ok, line = pcall(function() return ns.NextLoginText(ns.GetPlan()) end)
        if ok and line then GameTooltip:AddLine(line, 1, 1, 1) end
    end
    local reset = ns.ResetText()
    if reset then GameTooltip:AddLine(reset, 0.6, 0.8, 1) end
    GameTooltip:AddLine("Click to open or close.", 0.7, 0.7, 0.7)
    GameTooltip:Show()
end

function GoldWQPlanner_OnAddonCompartmentLeave()
    if GameTooltip then GameTooltip:Hide() end
end

-- not /gwq: another addon already uses it
SLASH_GOLDWQPLANNER1 = "/goldwq"
SLASH_GOLDWQPLANNER2 = "/gwqp"
SlashCmdList["GOLDWQPLANNER"] = function(msg)
    local cmd = strlower(strtrim(msg or ""))
    if cmd == "" or cmd == "toggle" or cmd == "show" then
        if ns.UI then ns.UI.Toggle() end
    elseif cmd == "scan" then
        if ns.Scanner then ns.Scanner.Scan("manual", true) end
    elseif cmd == "reset" then
        StaticPopup_Show("GOLDWQPLANNER_RESET")
    elseif cmd == "debug" then
        if ns.Scanner then ns.Scanner.Debug() end
        if ns.ShowLog then ns.ShowLog() end
    elseif cmd == "warn" or cmd:match("^warn%s") then
        local n = tonumber(cmd:match("^warn%s+(%d+)"))
        if ns.db and ns.db.settings then
            if n then ns.db.settings.expiryWarnMinutes = n end
            local cur = ns.Planner.GetSettings(ns.db).expiryWarnMinutes
            ns.print(cur > 0 and string.format("Expiry warning: %d min before this character's quests expire.", cur)
                or "Expiry warning: off.")
            if not n then print("  /goldwq warn <minutes> to change, /goldwq warn 0 to turn off") end
        end
    elseif cmd == "alert" then
        local s = ns.db and ns.db.settings
        if s then
            s.loginAlert = not ns.Planner.GetSettings(ns.db).loginAlert
            ns.print("Login reminder for urgent quests: " .. (s.loginAlert and "on" or "off") .. ".")
            if s.loginAlert then LoginAlert() end
        end
    elseif cmd == "export" then
        if ns.Transfer then ns.Transfer.ShowExport() end
    elseif cmd == "import" then
        if ns.Transfer then ns.Transfer.ShowImport() end
    elseif cmd == "pause" then
        ns.SetPaused(not ns.IsPaused())
    elseif cmd == "time" or cmd == "budget" then
        if ns.Budget then ns.Budget.Toggle() end
    elseif cmd == "route" then
        if ns.Route then ns.Route.Toggle() end
    elseif cmd == "switch" then
        local s = ns.db and ns.db.settings
        if s then
            s.switchAlert = not ns.Planner.GetSettings(ns.db).switchAlert
            ns.print("Switch-alt alert: " .. (s.switchAlert and "on" or "off") .. ".")
        end
    elseif cmd == "timer" then
        if ns.Timer then ns.Timer.Toggle() end
    elseif cmd == "log" then
        if ns.ShowLog then ns.ShowLog() end
    elseif cmd == "log clear" then
        if ns.db then ns.db.debugLog = {} end
        ns.print("Debug log cleared.")
    else
        ns.print("commands:")
        print("  /goldwq - toggle the window")
        print("  /goldwq scan - scan world quests on this character now")
        print("  /goldwq reset - delete all stored data (asks first)")
        print("  /goldwq debug - log every quest on the Midnight maps and why it's kept or skipped, then show the log")
        print("  /goldwq log - show the debug log to copy (/goldwq log clear empties it)")
        print("  /goldwq alert - turn the login reminder for urgent quests on/off")
        print("  /goldwq warn <minutes> - warn when this character's quests expire within that (0 = off)")
        print("  /goldwq timer - turn the quest timer window on/off")
        print("  /goldwq switch - turn the switch-alt alert on/off")
        print("  /goldwq pause - pause / resume all reminders, alerts and the timer window")
        print("  /goldwq time - how much time you have today (the plan counts down from it)")
        print("  /goldwq route - waypoints for this character's quests until the next switch (again to clear)")
        print("  /goldwq export - copy your data to use the addon on another machine")
        print("  /goldwq import - paste data exported on another machine (merged with this one's)")
        print("  /goldwq help - this list")
    end
end
