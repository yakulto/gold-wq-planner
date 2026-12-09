-- Timer.lua
-- Small pop-out window while a world quest is being timed: one line per
-- quest with a live timer (and its usual time), "paused" when you step out
-- of the area, "not timed" for quests that were already active at a loading
-- screen, and the result for a few seconds after turn-in.
-- Data comes from Timing.Snapshot and the TIMING_CHANGED / TIMING_RESULT
-- events. Settings: showTimer (Options, /goldwq timer); position: ui.timer.
local ADDON, ns = ...
local Timer = {}
ns.Timer = Timer

local floor = math.floor
local H = ns.UIH
local skin = H.skin

local NAME = "GoldWQPlannerTimerFrame"
local W, ROW_H, PAD, MAX_ROWS = 290, 15, 6, 5
local TIME_W = 120
local PAUSED_KEEP = 120 -- seconds a paused quest stays listed
-- fly-throughs: a running quest shows after this long in its area, a paused
-- one only if it built up this much (so crossing a zone doesn't pop it up)
local SHOW_AFTER, PAUSED_MIN = 5, 20
local RESULT_KEEP = 6   -- seconds the turn-in result stays up

local frame
local result -- { name, text, untilT }
local titles = {} -- last title shown per quest (the API may not have it after turn-in)

local function Enabled()
    if not ns.db then return false end
    local s = ns.Planner.GetSettings(ns.db)
    return s.showTimer ~= false and not s.paused
end

local function Locked()
    return ns.db and ns.db.ui and ns.db.ui.locked and true or false
end

local function Clock(secs)
    secs = floor((secs or 0) + 0.5)
    return string.format("%d:%02d", floor(secs / 60), secs % 60)
end

local function Title(id)
    local q = ns.db and ns.db.quests and ns.db.quests[id]
    local t = (q and q.title) or (ns.api.GetQuestTitle and ns.api.GetQuestTitle(id)) or titles[id]
    if not t then return "Quest " .. id end
    titles[id] = t
    return (t:gsub("^Special Assignment:%s*", "SA: "))
end

local function UsualTime(id)
    local qs = ns.db and ns.db.timing and ns.db.timing.quests and ns.db.timing.quests[id]
    if not (qs and (qs.n or 0) > 0 and qs.avg) then return nil end
    -- the stored average is for an average-speed alt: scale to this one
    local char = ns.db.chars and ns.db.chars[ns.charKey]
    return qs.avg * ns.Planner.SpeedFactor(char)
end

-- the quests worth listing: running, or paused for a short while
local function Visible()
    local list = {}
    if not (ns.Timing and ns.Timing.Snapshot) then return list end
    for _, e in ipairs(ns.Timing.Snapshot()) do
        if (e.running and e.secs >= SHOW_AFTER)
            or (e.pausedFor and e.pausedFor < PAUSED_KEEP and e.secs >= PAUSED_MIN) then
            list[#list + 1] = e
        end
    end
    -- running first
    table.sort(list, function(a, b)
        if a.running ~= b.running then return a.running end
        return a.id < b.id
    end)
    return list
end

local function SavePosition(f)
    local point, _, relPoint, x, y = f:GetPoint(1)
    if ns.db and ns.db.ui then
        ns.db.ui.timer = { point = point, relPoint = relPoint, x = x, y = y }
    end
end

local function Create()
    if frame then return frame end
    local f = CreateFrame("Frame", NAME, UIParent, "BackdropTemplate")
    frame = f
    f:SetSize(W, 40)
    f:SetFrameStrata("MEDIUM")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    local p = ns.db and ns.db.ui and ns.db.ui.timer
    if type(p) == "table" and p.point then
        f:SetPoint(p.point, UIParent, p.relPoint or p.point, p.x or 0, p.y or 0)
    else
        f:SetPoint("TOP", UIParent, "TOP", 0, -160)
    end
    if f.SetBackdrop then
        pcall(f.SetBackdrop, f, {
            bgFile = "Interface\\Buttons\\WHITE8x8",
            edgeFile = "Interface\\Buttons\\WHITE8x8",
            edgeSize = 1,
        })
        pcall(f.SetBackdropColor, f, 0.06, 0.06, 0.08, 0.9)
        pcall(f.SetBackdropBorderColor, f, 0, 0, 0, 1)
    end
    skin("frame", f)

    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    f.title:SetPoint("TOPLEFT", f, "TOPLEFT", PAD, -PAD)
    f.title:SetText("Quest timer")

    f.rows = {}
    for i = 1, MAX_ROWS + 1 do -- + 1 for the result line
        local name = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        name:SetPoint("TOPLEFT", f, "TOPLEFT", PAD, -PAD - 14 - (i - 1) * ROW_H)
        name:SetWidth(W - PAD * 2 - TIME_W - 2)
        name:SetJustifyH("LEFT")
        name:SetWordWrap(false)
        local time = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        time:SetPoint("TOPRIGHT", f, "TOPRIGHT", -PAD, -PAD - 14 - (i - 1) * ROW_H)
        time:SetWidth(TIME_W)
        time:SetJustifyH("RIGHT")
        time:SetWordWrap(false)
        f.rows[i] = { name = name, time = time }
    end

    f:SetScript("OnDragStart", function(self)
        if not Locked() then self:StartMoving() end
    end)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        SavePosition(self)
    end)
    f:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Quest timer", 1, 1, 1)
        GameTooltip:AddLine("Time in the quest area, pausing while you're outside it. "
            .. "Quests already active at a loading screen, or already partly done (half done) when you come back to them, aren't timed.", 0.8, 0.8, 0.8, true)
        GameTooltip:AddLine("Drag to move (unlock first). /goldwq timer turns it off.", 0.6, 0.6, 0.6, true)
        GameTooltip:Show()
    end)
    f:SetScript("OnLeave", function() GameTooltip:Hide() end)

    local elapsed = 0
    f:SetScript("OnUpdate", function(self, dt)
        elapsed = elapsed + dt
        if elapsed < 0.25 then return end
        elapsed = 0
        Timer.Refresh()
    end)
    f:Hide()
    return f
end

function Timer.Refresh()
    if not Enabled() then
        if frame then frame:Hide() end
        return
    end
    local now = GetTime()
    if result and now >= result.untilT then result = nil end
    local list = Visible()
    if #list == 0 and not result then
        if frame then frame:Hide() end
        return
    end
    local f = Create()
    -- click-through while locked, so it never blocks the game world
    f:EnableMouse(not Locked())
    local n = 0
    for _, e in ipairs(list) do
        if n >= MAX_ROWS then break end
        n = n + 1
        local r = f.rows[n]
        r.name:SetText(Title(e.id))
        local usual = UsualTime(e.id)
        if e.tainted then
            r.name:SetTextColor(0.6, 0.6, 0.6)
            r.time:SetTextColor(0.6, 0.6, 0.6)
            r.time:SetText(e.progress and "not timed (half done)" or "not timed")
        elseif not e.running then
            r.name:SetTextColor(0.6, 0.6, 0.6)
            r.time:SetTextColor(0.6, 0.6, 0.6)
            r.time:SetText(Clock(e.secs) .. " paused")
        else
            r.name:SetTextColor(1, 1, 1)
            r.time:SetTextColor(1, 1, 1)
            if usual then
                local slow = e.secs > usual
                r.time:SetText(string.format("%s |cff%s/ avg %s|r", Clock(e.secs),
                    slow and "ff9966" or "88ccff", Clock(usual)))
            else
                r.time:SetText(Clock(e.secs))
            end
        end
    end
    if result then
        n = n + 1
        local r = f.rows[n]
        r.name:SetText(result.name)
        r.name:SetTextColor(1, 1, 1)
        r.time:SetText(result.text)
        r.time:SetTextColor(1, 1, 1)
    end
    for i = n + 1, #f.rows do
        f.rows[i].name:SetText("")
        f.rows[i].time:SetText("")
    end
    f:SetHeight(PAD * 2 + 14 + n * ROW_H)
    f:Show()
end

ns:RegisterCallback("TIMING_CHANGED", function()
    Timer.Refresh()
    -- a quest that just started shows once it has SHOW_AFTER seconds
    if C_Timer and C_Timer.After then C_Timer.After(SHOW_AFTER + 0.2, Timer.Refresh) end
end)
ns:RegisterCallback("TIMING_RESULT", function(id, secs, why)
    local text
    if why == "recorded" then
        text = "|cff66dd66recorded " .. Clock(secs) .. "|r"
    elseif why == "untimed" then
        text = "|cff999999not timed|r"
    elseif why == "short" then
        text = "|cffff9966too short|r"
    elseif why == "long" then
        text = "|cffff9966too long|r"
    else
        text = "|cffff9966" .. Clock(secs) .. " (outlier)|r"
    end
    result = { name = Title(id), text = text, untilT = GetTime() + RESULT_KEEP }
    Timer.Refresh()
end)
ns:RegisterCallback("DATA_UPDATED", function()
    if frame and frame:IsShown() then Timer.Refresh() end
end)

-- /goldwq timer
function Timer.Toggle()
    if not (ns.db and ns.db.settings) then return end
    ns.db.settings.showTimer = ns.Planner.GetSettings(ns.db).showTimer == false
    ns.print("Quest timer window: " .. (ns.db.settings.showTimer and "on" or "off") .. ".")
    Timer.Refresh()
    ns:Fire("DATA_UPDATED")
end
