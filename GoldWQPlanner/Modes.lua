-- Modes.lua
-- Compact display modes: Mini (320 x 320 window) and Micro (one-line bar).
-- The Full window and the mode switching live in UI.lua; helpers come from ns.UIH.
local ADDON, ns = ...
local Modes = {}
ns.Modes = Modes

local floor, max, min, ceil = math.floor, math.max, math.min, math.ceil
local H = ns.UIH
local skin, ClassColored, SetColor = H.skin, H.ClassColored, H.SetColor
local COLOR_WHITE, COLOR_GREY, COLOR_RED, COLOR_GOLD = H.COLOR_WHITE, H.COLOR_GREY, H.COLOR_RED, H.COLOR_GOLD

local DOT = "\194\183"
local DASH = "\226\128\148"

local MINI_NAME = "GoldWQPlannerMiniFrame"
local MICRO_NAME = "GoldWQPlannerMicroFrame"
local MINI_W, MINI_H = 320, 320
local MICRO_H, MICRO_MIN_W, MICRO_MAX_W, MICRO_PAD = 22, 120, 460, 8
local MICRO_MAX_QUESTS = 6

local mini, micro
local miniDirty, microDirty = false, false

local function Locked()
    return ns.db and ns.db.ui and ns.db.ui.locked and true or false
end

local function SetFrameTitle(f, text)
    if f.SetTitle then
        f:SetTitle(text)
    elseif f.TitleText then
        f.TitleText:SetText(text)
    end
end

local function SavePosition(f, key)
    local point, _, relPoint, x, y = f:GetPoint(1)
    if not (ns.db and ns.db.ui) then return end
    ns.db.ui[key] = { point = point, relPoint = relPoint, x = x, y = y }
end

local function RestorePosition(f, key, defPoint, defX, defY)
    local p = ns.db and ns.db.ui and ns.db.ui[key]
    f:ClearAllPoints()
    if type(p) == "table" and p.point then
        f:SetPoint(p.point, UIParent, p.relPoint or p.point, p.x or 0, p.y or 0)
    else
        f:SetPoint(defPoint, UIParent, defPoint, defX or 0, defY or 0)
    end
end

---------------------------------------------------------------------------
-- This character's remaining work, in route order
---------------------------------------------------------------------------
-- rows: zone headers and quest rows (Step 0 first, then the regular step);
-- flat: the quests inside the daily budget, in the same order.
local function CollectRows(plan, charKey)
    local rows, flat = {}, {}
    local function add(steps, isUrgentStep)
        for _, step in ipairs(steps or {}) do
            if step.charKey == charKey then
                for _, b in ipairs(step.bundles or {}) do
                    local qs = b.quests or {}
                    if #qs > 0 then
                        rows[#rows + 1] = { kind = "zone", b = b, urgent = isUrgentStep }
                        for _, q in ipairs(qs) do
                            local u = (isUrgentStep or q.urgent) and true or false
                            rows[#rows + 1] = { kind = "quest", q = q, b = b, urgent = u }
                            if not b.later then flat[#flat + 1] = { q = q, b = b, urgent = u } end
                        end
                    end
                end
            end
        end
    end
    add(plan and plan.urgent and plan.urgent.steps, true)
    add(plan and plan.steps, false)
    return rows, flat
end

local function CharInfo()
    local c = ns.db and ns.db.chars and ns.charKey and ns.db.chars[ns.charKey]
    return c and c.name or "?", c and c.class
end

---------------------------------------------------------------------------
-- Mini rows: title | reward | time left
---------------------------------------------------------------------------
local function CreateMiniRow(parent)
    local r = CreateFrame("Button", nil, parent)
    r:RegisterForClicks("LeftButtonUp")
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.bg:SetColorTexture(1, 1, 1, 0)
    r.hl = r:CreateTexture(nil, "HIGHLIGHT")
    r.hl:SetAllPoints()
    r.hl:SetColorTexture(1, 1, 1, 0.08)

    local function fs(x, w, justify)
        local f = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        f:SetPoint("LEFT", r, "LEFT", x, 0)
        f:SetWidth(w)
        f:SetJustifyH(justify)
        f:SetWordWrap(false)
        return f
    end
    r.c1 = fs(4, 150, "LEFT")
    r.c2 = fs(158, 70, "RIGHT")
    r.c3 = fs(232, 46, "RIGHT")

    r.pin = H.CreatePin(r)

    r:SetScript("OnClick", function(self)
        if IsShiftKeyDown() and self.onShiftClick then
            self.onShiftClick()
        elseif self.onClick then
            self.onClick()
        end
    end)
    r:SetScript("OnEnter", function(self)
        if self.tip then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(self.tip[1], 1, 1, 1)
            if self.tip[2] then GameTooltip:AddLine(self.tip[2], 0.8, 0.8, 0.8, true) end
            GameTooltip:Show()
        end
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return r
end

-- Rows are recycled: reset every field UpdateMiniRow may set.
local function ResetMiniRow(r)
    r.onClick, r.onShiftClick, r.tip = nil, nil, nil
    r.pin:Hide()
    r.pin:ClearAllPoints()
    r.pin:SetPoint("LEFT", r, "LEFT", 4, 0)
    r.c1:ClearAllPoints()
    r.c1:SetPoint("LEFT", r, "LEFT", 4, 0)
    r.c1:SetWidth(150)
    r.c1:SetText("")
    r.c2:SetText("")
    r.c3:SetText("")
    SetColor(r.c1, COLOR_WHITE)
    SetColor(r.c2, COLOR_GOLD)
    SetColor(r.c3, COLOR_WHITE)
    r.bg:SetColorTexture(1, 1, 1, 0)
end

local function UpdateMiniRow(r, d)
    ResetMiniRow(r)
    local b = d.b
    if d.kind == "zone" then
        local label = tostring(b.zone or "?")
        if d.urgent then label = "|cffff5050Urgent|r " .. DOT .. " " .. label end
        if b.later then
            label = label .. "  (later)"
        elseif b.hereNow then
            label = label .. "  |cff55ff55(you're here)|r"
        elseif b.followsUrgent then
            label = label .. "  |cff88ccff(after Step 0)|r"
        end
        r.c1:SetWidth(274)
        r.c1:SetText(label)
        SetColor(r.c1, b.later and COLOR_GREY or COLOR_GOLD)
        r.bg:SetColorTexture(1, 0.82, 0, 0.10)
        return
    end
    local q = d.q
    local now = ns.now()
    -- Mini's title column is narrow: "+N" only (the tooltip explains),
    -- in front so a long title doesn't cut it off
    local title = H.UnlockNoteShort(q) .. H.DisplayTitle(q)
    if q.subzone then
        title = title .. "  |cffaaaaaa" .. DOT .. " " .. q.subzone .. "|r"
    end
    if q.mapID and q.x and q.y then
        local fb = H.ShowPin(r, 4)
        if fb ~= "" then
            title = fb .. title
        else
            -- pin shown: indent by anchor, not spaces
            r.c1:ClearAllPoints()
            r.c1:SetPoint("LEFT", r, "LEFT", 20, 0)
            r.c1:SetWidth(134)
        end
    end
    r.c1:SetText(title)
    r.c2:SetText(ns.Planner.RewardText(q))
    r.c3:SetText(ns.FormatTimeLeft((q.expiresAt or now) - now))
    if b.later then
        SetColor(r.c1, COLOR_GREY); SetColor(r.c2, COLOR_GREY); SetColor(r.c3, COLOR_GREY)
    elseif d.urgent then
        SetColor(r.c1, COLOR_RED); SetColor(r.c3, COLOR_RED)
    end
    local lines = {}
    local ut = H.UnlockTip(q, b.zone)
    if ut then lines[#lines + 1] = ut end
    lines[#lines + 1] = "Click to set a map waypoint."
    lines[#lines + 1] = H.TimeHint(q.questID, q.timeSource)
    r.tip = { q.title or "", table.concat(lines, "\n") }
    r.onClick = function() H.SetWaypoint(q) end
    r.onShiftClick = H.AskMinutes(q.questID, q.title)
end

---------------------------------------------------------------------------
-- Mini frame
---------------------------------------------------------------------------
local function ApplyMiniLock()
    local locked = Locked()
    for i = #UISpecialFrames, 1, -1 do
        if UISpecialFrames[i] == MINI_NAME then table.remove(UISpecialFrames, i) end
    end
    if not locked then tinsert(UISpecialFrames, MINI_NAME) end
    if mini and mini.lockButton then
        mini.lockButton:SetNormalTexture(locked and H.ICON_LOCKED or H.ICON_UNLOCKED)
    end
end

-- Mini and Micro are plain (non-protected) frames, so they refresh even in
-- combat: deferring left the Micro bar empty after a reload mid-combat.
local function RefreshMini()
    if not (mini and mini:IsShown()) then return end
    miniDirty = false
    local plan = ns.GetPlan()
    local cur, nxt = ns.Planner.NextLogin(plan, ns.charKey)

    local name, class = CharInfo()
    SetFrameTitle(mini, "Gold WQ " .. DASH .. " " .. ClassColored(class, name)
        .. ((ns.IsPaused and ns.IsPaused()) and " |cffff5050(paused)|r" or ""))
    mini.resetText:SetText(ns.ResetText() or "")

    if cur then
        local bl = ns.Budget and ns.Budget.Label()
        mini.summary:SetText(string.format("%s %s %s %s ~%s", H.QuestWord(cur.quests or 0), DOT,
            ns.Planner.GoldText(cur.gold or 0), DOT, ns.Planner.FormatMinutes(cur.minutes or 0))
            .. (bl and (" " .. DOT .. " " .. bl) or ""))
        SetColor(mini.summary, COLOR_WHITE)
    else
        local later = ns.Planner.LaterCount(plan, ns.charKey)
        if later > 0 then
            local bl = ns.Budget and ns.Budget.Label()
            mini.summary:SetText(string.format("%s %s %s later",
                bl == "time's up" and "Time's up for today" or "Nothing within today's budget", DOT,
                H.QuestWord(later)))
        else
            mini.summary:SetText("Nothing left on this character.")
        end
        SetColor(mini.summary, COLOR_GREY)
    end

    local rows = CollectRows(plan, ns.charKey)
    mini.list:SetData(rows)

    if nxt then
        mini.nextLogin:SetText("Next login: " .. H.LoginTarget(nxt))
    else
        mini.nextLogin:SetText("All alts done for now.")
    end
end

local function CreateMini()
    if mini then return mini end
    local f = CreateFrame("Frame", MINI_NAME, UIParent, "BasicFrameTemplateWithInset")
    mini = f
    f:SetSize(MINI_W, MINI_H)
    f:SetToplevel(true)
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self)
        if not Locked() then self:StartMoving() end
    end)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        SavePosition(self, "mini")
    end)
    RestorePosition(f, "mini", "CENTER", 0, 0)
    SetFrameTitle(f, "Gold WQ")
    skin("frame", f)
    -- opaque backing, below the title bar (same as the Full window)
    f.solidBg = f:CreateTexture(nil, "BACKGROUND", nil, 7)
    f.solidBg:SetPoint("TOPLEFT", f, "TOPLEFT", 4, -24)
    f.solidBg:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -4, 4)
    f.solidBg:SetColorTexture(0.06, 0.06, 0.08, 0.96)
    if f.CloseButton then skin("close", f.CloseButton) end

    -- reset countdown under the title
    f.resetText = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    f.resetText:SetPoint("TOPLEFT", f, "TOPLEFT", 10, -28)
    f.resetText:SetTextColor(0.6, 0.8, 1)

    -- controls row (y -44): mode toggle | Scan | padlock
    local modes = H.CreateModeToggle(f, "mini")
    modes:SetPoint("TOPLEFT", f, "TOPLEFT", 10, -44)

    local lock = CreateFrame("Button", nil, f)
    lock:SetSize(22, 22)
    lock:SetPoint("TOPRIGHT", f, "TOPRIGHT", -10, -42)
    lock:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    lock:SetScript("OnClick", H.ToggleLock)
    lock:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine(Locked() and "Locked" or "Unlocked")
        GameTooltip:AddLine("Locked: Esc doesn't close the window, it can't be dragged, and it reopens after /reload or login.",
            1, 1, 1, true)
        GameTooltip:AddLine("Click to toggle.", 0.7, 0.7, 0.7)
        GameTooltip:Show()
    end)
    lock:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f.lockButton = lock

    local scan = skin("button", CreateFrame("Button", nil, f, "UIPanelButtonTemplate"))
    scan:SetSize(64, 18)
    scan:SetPoint("TOPRIGHT", f, "TOPRIGHT", -36, -44)
    scan:SetText("Scan now")
    scan:SetScript("OnClick", function(self)
        if ns.Scanner then ns.Scanner.Scan("manual", true) end
        self:Disable()
        C_Timer.After(3, function() self:Enable() end)
    end)
    scan:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("Scan now")
        GameTooltip:AddLine("Rescans the world quests and this character's completions (same as /goldwq scan).",
            1, 1, 1, true)
        GameTooltip:Show()
    end)
    scan:SetScript("OnLeave", function() GameTooltip:Hide() end)

    -- route: between the mode toggle (ends at 134) and Scan (starts at 220)
    local route = skin("button", CreateFrame("Button", nil, f, "UIPanelButtonTemplate"))
    route:SetSize(64, 18)
    route:SetPoint("TOPLEFT", f, "TOPLEFT", 146, -44)
    route:SetText("Route")
    route:SetScript("OnClick", function() if ns.Route then ns.Route.Toggle() end end)
    route:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:AddLine(ns.Route and ns.Route.IsActive() and "Clear route" or "Route")
        GameTooltip:AddLine("Waypoints for this character's quests until the next switch (same as /goldwq route). "
            .. "Click again to clear.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    route:SetScript("OnLeave", function() GameTooltip:Hide() end)
    if ns.UI and ns.UI.AddRouteButton then ns.UI.AddRouteButton(route) end

    -- summary for this character
    f.summary = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.summary:SetPoint("TOPLEFT", f, "TOPLEFT", 10, -70)
    f.summary:SetPoint("TOPRIGHT", f, "TOPRIGHT", -10, -70)
    f.summary:SetJustifyH("LEFT")
    f.summary:SetWordWrap(false)
    f.summary:SetHeight(12)

    -- quest list: y -88 .. 44 above the bottom (about 188 high)
    f.list = H.NewList(f, CreateMiniRow, UpdateMiniRow)
    f.list.scroll:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -88)
    f.list.scroll:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -28, 46)

    -- bottom: separator + next login (up to two lines)
    local line = f:CreateTexture(nil, "ARTWORK")
    line:SetColorTexture(1, 0.82, 0, 0.35)
    line:SetHeight(1)
    line:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 8, 42)
    line:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -8, 42)
    f.nextLogin = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.nextLogin:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 10, 10)
    f.nextLogin:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -10, 10)
    f.nextLogin:SetHeight(28)
    f.nextLogin:SetJustifyH("LEFT")
    f.nextLogin:SetJustifyV("MIDDLE")
    f.nextLogin:SetWordWrap(true)
    f.nextLogin:SetMaxLines(2)

    local ticker
    f:SetScript("OnShow", function()
        RefreshMini()
        if not ticker and C_Timer and C_Timer.NewTicker then
            ticker = C_Timer.NewTicker(30, RefreshMini)
        end
    end)
    f:SetScript("OnHide", function()
        if ticker then ticker:Cancel(); ticker = nil end
    end)

    ApplyMiniLock()
    f:Hide()
    return f
end

---------------------------------------------------------------------------
-- Micro bar
---------------------------------------------------------------------------
local function MicroText(cur, nxt, later)
    local s
    if cur then
        s = string.format("WQ %d left %s %s", cur.quests or 0, DOT, ns.Planner.GoldText(cur.gold or 0))
        if cur.urgent then s = "|cffff3333!|r " .. s end
    elseif (later or 0) > 0 then
        s = string.format("WQ 0 today %s %d later", DOT, later)
    else
        s = "WQ done"
    end
    if nxt then
        s = s .. string.format(" %s Next: %s", DOT, ClassColored(nxt.class, nxt.charName or "?"))
    end
    return s
end

local function RefreshMicro()
    if not (micro and micro:IsShown()) then return end
    microDirty = false
    local plan = ns.GetPlan()
    local cur, nxt = ns.Planner.NextLogin(plan, ns.charKey)
    micro.text:SetWidth(0) -- auto width, so the measurement is of the full text
    micro.text:SetText(MicroText(cur, nxt, ns.Planner.LaterCount(plan, ns.charKey)))
    local w = ceil(micro.text:GetStringWidth() or 0) + MICRO_PAD * 2
    w = max(MICRO_MIN_W, min(MICRO_MAX_W, w))
    micro:SetWidth(w)
    micro.text:SetWidth(w - MICRO_PAD * 2)
end

local function MicroTooltip(self)
    local plan = ns.GetPlan()
    local _, flat = CollectRows(plan, ns.charKey)
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:AddLine("Gold WQ Planner")
    local now = ns.now()
    if #flat == 0 then
        GameTooltip:AddLine("Nothing left on this character.", 0.7, 0.7, 0.7)
    end
    for i = 1, min(MICRO_MAX_QUESTS, #flat) do
        local e = flat[i]
        local q = e.q
        local right = ns.Planner.RewardText(q) .. "  " ..
            ns.FormatTimeLeft((q.expiresAt or now) - now)
        if e.urgent then
            GameTooltip:AddDoubleLine(H.DisplayTitle(q), right, 1, 0.31, 0.31, 1, 0.31, 0.31)
        else
            GameTooltip:AddDoubleLine(H.DisplayTitle(q), right, 1, 1, 1, 1, 0.82, 0)
        end
    end
    if #flat > MICRO_MAX_QUESTS then
        GameTooltip:AddLine(string.format("...and %d more", #flat - MICRO_MAX_QUESTS), 0.7, 0.7, 0.7)
    end
    GameTooltip:AddLine(" ")
    local nl = ns.NextLoginText(plan)
    if nl then GameTooltip:AddLine(nl, 1, 1, 1) end
    local reset = ns.ResetText()
    if reset then GameTooltip:AddLine(reset, 0.6, 0.8, 1) end
    GameTooltip:AddLine("Left-click: switch to Mini. Right-click: switch to Full. (Click \"Micro\" there to come back.)", 0.7, 0.7, 0.7)
    GameTooltip:AddLine("Shift-click: quick look at Mini / Full (Shift-click again, Esc or /goldwq to close); the bar stays.", 0.7, 0.7, 0.7)
    GameTooltip:Show()
end

local function CreateMicro()
    if micro then return micro end
    local f = CreateFrame("Button", MICRO_NAME, UIParent, "BackdropTemplate")
    micro = f
    f:SetSize(MICRO_MIN_W, MICRO_H)
    f:SetToplevel(true)
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    RestorePosition(f, "micro", "TOP", 0, -40)
    if f.SetBackdrop then
        pcall(f.SetBackdrop, f, {
            bgFile = "Interface\\Buttons\\WHITE8x8",
            edgeFile = "Interface\\Buttons\\WHITE8x8",
            edgeSize = 1,
        })
        pcall(f.SetBackdropColor, f, 0.06, 0.06, 0.08, 0.96)
        pcall(f.SetBackdropBorderColor, f, 0, 0, 0, 1)
    end
    skin("frame", f)
    f.solidBg = f:CreateTexture(nil, "BACKGROUND", nil, 7)
    f.solidBg:SetPoint("TOPLEFT", f, "TOPLEFT", 1, -1)
    f.solidBg:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -1, 1)
    f.solidBg:SetColorTexture(0.06, 0.06, 0.08, 0.96)

    f.text = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.text:SetPoint("LEFT", f, "LEFT", MICRO_PAD, 0)
    f.text:SetJustifyH("LEFT")
    f.text:SetWordWrap(false)

    f:SetScript("OnMouseDown", function(self) self.dragging = false end)
    f:SetScript("OnDragStart", function(self)
        -- mark the drag even when locked, so releasing it isn't taken as a click
        self.dragging = true
        if Locked() then return end
        self:StartMoving()
    end)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        SavePosition(self, "micro")
    end)
    f:SetScript("OnClick", function(self, button)
        if self.dragging then
            self.dragging = false
            return
        end
        GameTooltip:Hide()
        local target = button == "RightButton" and "full" or "mini"
        if not ns.UI then return end
        if IsShiftKeyDown() and ns.UI.QuickLook then
            -- quick look: the window opens, the bar stays, the mode stays Micro
            ns.UI.QuickLook(target)
        else
            -- switch the mode; the bar hides (the "Micro" toggle in those
            -- windows brings it back)
            ns.UI.SetMode(target)
        end
    end)
    f:SetScript("OnEnter", function(self) pcall(MicroTooltip, self) end)
    f:SetScript("OnLeave", function() GameTooltip:Hide() end)

    local ticker
    f:SetScript("OnShow", function()
        RefreshMicro()
        if not ticker and C_Timer and C_Timer.NewTicker then
            ticker = C_Timer.NewTicker(60, RefreshMicro)
        end
    end)
    f:SetScript("OnHide", function()
        if ticker then ticker:Cancel(); ticker = nil end
    end)
    f:Hide()
    return f
end

---------------------------------------------------------------------------
-- API used by UI.lua
---------------------------------------------------------------------------
function Modes.ApplyLock()
    ApplyMiniLock()
end

function Modes.IsShown(mode)
    if mode == "mini" then return mini and mini:IsShown() and true or false end
    if mode == "micro" then return micro and micro:IsShown() and true or false end
    return false
end

function Modes.Show(mode)
    if not ns.db then return end
    if mode == "mini" then
        CreateMini():Show()
    elseif mode == "micro" then
        CreateMicro():Show()
    end
end

-- Hides Mini and Micro, except the one named by keep.
function Modes.HideAll(keep)
    if keep ~= "mini" and mini and mini:IsShown() then mini:Hide() end
    if keep ~= "micro" and micro and micro:IsShown() then micro:Hide() end
end

function Modes.Toggle(mode)
    if Modes.IsShown(mode) then
        if mode == "mini" then mini:Hide() else micro:Hide() end
    else
        Modes.HideAll(mode)
        Modes.Show(mode)
    end
end

ns:RegisterCallback("DATA_UPDATED", function()
    RefreshMini()
    RefreshMicro()
end)

local regen = CreateFrame("Frame")
regen:RegisterEvent("PLAYER_REGEN_ENABLED")
regen:SetScript("OnEvent", function()
    if miniDirty then RefreshMini() end
    if microDirty then RefreshMicro() end
end)
