-- UI.lua
-- Main window (Plan / Quests / Alts / Options), Blizzard settings entry, LDB launcher.
local ADDON, ns = ...
local UI = {}
ns.UI = UI

local floor, max, ceil = math.floor, math.max, math.ceil

local FRAME_W, FRAME_H = 720, 520
local ROW_H = 18
local TAB_NAMES = { "Plan", "Quests", "Alts", "Options" }

local frame
local tabButtons, panels = {}, {}
local currentTab = 1
local dirty = false

local COLOR_WHITE = { 1, 1, 1 }
local COLOR_GREY = { 0.5, 0.5, 0.5 }
local COLOR_RED = { 1, 0.3, 0.3 }
local COLOR_GOLD = { 1, 0.82, 0 }

-- Optional skinning hook (set by ElvUI.lua). Never errors.
local function skin(kind, widget)
    if ns.Skin then pcall(ns.Skin, kind, widget) end
    return widget
end

local function ClassColored(class, text)
    local c = RAID_CLASS_COLORS and class and RAID_CLASS_COLORS[class]
    if c then
        return string.format("|cff%02x%02x%02x%s|r",
            floor(c.r * 255 + 0.5), floor(c.g * 255 + 0.5), floor(c.b * 255 + 0.5), text)
    end
    return text
end

local function SetColor(fs, color)
    fs:SetTextColor(color[1], color[2], color[3])
end

local COLOR_GREEN = { 0.3, 1, 0.3 }

-- 200 -> "3m 20s", 45 -> "45s", nil/invalid -> em dash
local function FormatDuration(seconds)
    if type(seconds) ~= "number" or seconds <= 0 then return "\226\128\148" end
    local t = floor(seconds + 0.5)
    if t < 60 then return t .. "s" end
    local m, sec = floor(t / 60), t % 60
    if sec > 0 then return string.format("%dm %ds", m, sec) end
    return m .. "m"
end

StaticPopupDialogs["GOLDWQPLANNER_RESET_TIMES"] = {
    text = "Gold WQ Planner: delete all measured quest times?",
    button1 = YES,
    button2 = NO,
    OnAccept = function()
        if ns.Timing and ns.Timing.Reset then ns.Timing.Reset() end
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

-- Shift-click a quest: type how many minutes it takes (empty/0 clears).
local function PopupEditBox(popup)
    return popup.editBox or popup.EditBox or (popup.GetEditBox and popup:GetEditBox())
end

local function ApplyMinutes(popup, questID)
    local eb = PopupEditBox(popup)
    local v = eb and tonumber(eb:GetText())
    if not ns.db or not questID then return end
    ns.Planner.SetManualMinutes(ns.db, questID, v)
    ns:Fire("DATA_UPDATED")
end

StaticPopupDialogs["GOLDWQPLANNER_SET_MINUTES"] = {
    text = "Minutes for %s?\n(leave empty to clear)",
    button1 = OKAY,
    button2 = CANCEL,
    hasEditBox = 1,
    maxLetters = 4,
    OnShow = function(self, questID)
        local eb = PopupEditBox(self)
        local cur = ns.db and ns.db.manualMinutes and ns.db.manualMinutes[questID]
        if eb then
            eb:SetText(cur and tostring(cur) or "")
            eb:SetFocus()
            eb:HighlightText()
        end
    end,
    OnAccept = function(self, questID) ApplyMinutes(self, questID) end,
    EditBoxOnEnterPressed = function(self)
        local popup = self:GetParent()
        ApplyMinutes(popup, popup.data)
        popup:Hide()
    end,
    EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

local function AskMinutes(questID, title)
    return function()
        if not questID then return end
        StaticPopup_Show("GOLDWQPLANNER_SET_MINUTES", tostring(title or questID), nil, questID)
    end
end

-- Tooltip line describing the estimate's source and the Shift-click.
local function TimeHint(questID, timeSource)
    local man = questID and ns.db and ns.db.manualMinutes and ns.db.manualMinutes[questID]
    if timeSource == "quest" then
        return "Time: measured. Shift-click to set your own (used until measured)."
    elseif timeSource == "manual" or man then
        return string.format("Time: your estimate (%s min). Shift-click to change.", tostring(man))
    end
    return "Time: estimated from Options. Shift-click to set this quest's time."
end

StaticPopupDialogs["GOLDWQPLANNER_FORGET_ALT"] = {
    text = "Forget %s? Its saved quests and timings are deleted.",
    button1 = YES,
    button2 = NO,
    OnAccept = function(_, data)
        if data and ns.db and ns.db.chars then
            ns.db.chars[data] = nil
            ns:Fire("DATA_UPDATED")
        end
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

---------------------------------------------------------------------------
-- Display helpers
---------------------------------------------------------------------------
local SA_PREFIX = "Special Assignment: "

-- Shortened title for Special Assignments (q.title itself is never changed).
-- Special Assignment unlock note on a quest row: only the EXTRA world
-- quests needed beyond the ones already in this run (e.g. the game says 1
-- more, the run has a world boss there -> no note). The game's own count
-- is in the tooltip (UnlockTip).
local LOCK_ICON = "|TInterface\\LFGFrame\\UI-LFG-ICON-LOCK:0|t"
local function UnlockNote(q)
    if q.special and q.unlockNeed then
        return string.format("  |cffff9933+%d to unlock|r", q.unlockNeed)
    end
    return ""
end

-- Compact form for narrow rows (Mini): a lock and "+N", put in front of
-- the title so a long one can't cut it off; the tooltip explains.
local function UnlockNoteShort(q)
    if q.special and q.unlockNeed then
        return string.format("%s|cffff9933+%d|r ", LOCK_ICON, q.unlockNeed)
    end
    return ""
end

-- Matching tooltip line (nil when nothing is needed).
local function UnlockTip(q, zone)
    if not q.special then return nil end
    zone = tostring(zone or "the zone")
    if q.unlockRemaining then
        if q.unlockNeed then
            return string.format("Complete %d more world %s in %s to unlock. This run covers %d; do %d more (any world quest there).",
                q.unlockRemaining, q.unlockRemaining == 1 and "quest" or "quests", zone,
                q.unlockRemaining - q.unlockNeed, q.unlockNeed)
        end
        return string.format("Complete %d more world %s in %s to unlock. The quests before it in this run cover that.",
            q.unlockRemaining, q.unlockRemaining == 1 and "quest" or "quests", zone)
    elseif q.unlockNeed then
        return string.format("Estimated: about %d more world %s in %s to unlock (log in on this alt for the exact count).",
            q.unlockNeed, q.unlockNeed == 1 and "quest" or "quests", zone)
    end
    return nil
end

local function DisplayTitle(q)
    local t = q.title or ""
    if q.special then
        if t:sub(1, #SA_PREFIX) == SA_PREFIX then t = t:sub(#SA_PREFIX + 1) end
        return "|cff66ccffSA|r " .. t
    end
    return t
end

-- "~45 min" / "~16h 43m"
local function MinText(m)
    return "~" .. ns.Planner.FormatMinutes(m or 0)
end

-- gold, plus the weekly cache when a Special Assignment is involved
local function GoldOrCache(gold, hasSA)
    gold = gold or 0
    if hasSA then
        if gold > 0 then return ns.Planner.GoldText(gold) .. " + cache" end
        return "cache"
    end
    return ns.Planner.GoldText(gold)
end

local function StepHasSpecial(step)
    for _, b in ipairs(step.bundles or {}) do
        if b.special then return true end
    end
    return false
end

-- Map-pin atlas for "click sets a waypoint" rows; false -> text fallback.
local PIN_ATLAS -- nil = not resolved yet
local PIN_FALLBACK = "\194\187 " -- "» "
local function AtlasExists(name)
    if C_Texture and C_Texture.GetAtlasInfo then
        local ok, info = pcall(C_Texture.GetAtlasInfo, name)
        return ok and info ~= nil
    end
    return true
end
local function ResolvePinAtlas(tex)
    if PIN_ATLAS ~= nil then return end
    PIN_ATLAS = false
    for _, name in ipairs({ "Waypoint-MapPin-Untracked", "Waypoint-MapPin-Tracked" }) do
        if AtlasExists(name) and pcall(tex.SetAtlas, tex, name) then
            PIN_ATLAS = name
            return
        end
    end
end

---------------------------------------------------------------------------
-- Waypoint
---------------------------------------------------------------------------
local function SetWaypoint(q)
    if not (q.mapID and q.x and q.y) then
        ns.print("No location stored for this quest.")
        return
    end
    -- a running Route (without TomTom) drives the game's own pin: setting one
    -- by hand would silently end its updates, so stop it first
    local tomTom = _G.TomTom and _G.TomTom.AddWaypoint
    if not tomTom and ns.Route and ns.Route.IsActive and ns.Route.IsActive() then
        ns.Route.Stop(true)
    end
    local ok = pcall(function()
        if not (C_Map and C_Map.SetUserWaypoint and UiMapPoint) then error("unavailable") end
        if C_Map.CanSetUserWaypointOnMap and not C_Map.CanSetUserWaypointOnMap(q.mapID) then
            error("cannot set on this map")
        end
        C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(q.mapID, q.x, q.y))
        if C_SuperTrack and C_SuperTrack.SetSuperTrackedUserWaypoint then
            C_SuperTrack.SetSuperTrackedUserWaypoint(true)
        end
    end)
    if ok then
        ns.print("Waypoint set: " .. tostring(q.title))
    else
        ns.print("Could not set a waypoint for this quest.")
    end
end

---------------------------------------------------------------------------
-- Virtualised list: only enough rows to fill the view are ever created.
---------------------------------------------------------------------------
local function NewList(parent, createRow, updateRow)
    local list = { data = {}, rows = {} }
    local scroll = CreateFrame("ScrollFrame", nil, parent, "UIPanelScrollFrameTemplate")
    local child = CreateFrame("Frame", nil, scroll)
    child:SetSize(1, 1)
    scroll:SetScrollChild(child)
    list.scroll, list.child = scroll, child
    skin("scroll", scroll)

    function list:Layout()
        local count = #self.data
        child:SetHeight(max(count * ROW_H, 1))
        local viewH = scroll:GetHeight() or 0
        if viewH <= 0 then viewH = FRAME_H end
        local need = ceil(viewH / ROW_H) + 2
        while #self.rows < need do
            local r = createRow(child)
            r:SetHeight(ROW_H)
            self.rows[#self.rows + 1] = r
        end
        local first = floor((scroll:GetVerticalScroll() or 0) / ROW_H)
        for i, r in ipairs(self.rows) do
            local idx = first + i
            local d = self.data[idx]
            if d then
                local y = -(idx - 1) * ROW_H
                r:ClearAllPoints()
                r:SetPoint("TOPLEFT", child, "TOPLEFT", 0, y)
                r:SetPoint("TOPRIGHT", child, "TOPRIGHT", 0, y)
                updateRow(r, d, idx)
                r:Show()
            else
                r:Hide()
            end
        end
    end

    function list:SetData(data)
        self.data = data
        self:Layout()
    end

    scroll:HookScript("OnVerticalScroll", function() list:Layout() end)
    scroll:SetScript("OnSizeChanged", function(_, w)
        child:SetWidth(max((w or 1), 1))
        list:Layout()
    end)
    return list
end

---------------------------------------------------------------------------
-- Fixed column header row with a thin separator underneath.
-- cols = { { x, width, justify, text }, ... }; caller anchors the returned frame.
---------------------------------------------------------------------------
local HEADER_H = 14
local function CreateHeaderRow(parent, cols)
    local h = CreateFrame("Frame", nil, parent)
    h:SetHeight(HEADER_H)
    for _, c in ipairs(cols) do
        local f = h:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        f:SetPoint("LEFT", h, "LEFT", c[1], 0)
        f:SetWidth(c[2])
        f:SetJustifyH(c[3])
        f:SetWordWrap(false)
        f:SetText(c[4])
    end
    local line = h:CreateTexture(nil, "ARTWORK")
    line:SetColorTexture(1, 0.82, 0, 0.35)
    line:SetHeight(1)
    line:SetPoint("BOTTOMLEFT", h, "BOTTOMLEFT", 0, -2)
    line:SetPoint("BOTTOMRIGHT", h, "BOTTOMRIGHT", 0, -2)
    return h
end

---------------------------------------------------------------------------
-- Column rows (Plan and Quests tabs)
-- c1 title | c2 zone | c3 gold | c4 time | c5 est/avg time | c6 done
---------------------------------------------------------------------------
local function CreateColumnRow(parent)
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
    r.c1 = fs(4, 230, "LEFT")
    r.c2 = fs(238, 110, "LEFT")
    r.c3 = fs(352, 84, "RIGHT")
    r.c4 = fs(442, 70, "RIGHT")
    r.c5 = fs(518, 66, "RIGHT")
    r.c6 = fs(588, 50, "RIGHT")

    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetSize(12, 12)
    r.icon:SetPoint("LEFT", r, "LEFT", 4, 0)
    r.icon:Hide()

    r.pin = r:CreateTexture(nil, "OVERLAY")
    r.pin:SetSize(12, 12)
    ResolvePinAtlas(r.pin)
    if PIN_ATLAS then r.pin:SetAtlas(PIN_ATLAS) end
    r.pin:Hide()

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
            for i = 2, #self.tip do GameTooltip:AddLine(self.tip[i], 0.8, 0.8, 0.8, true) end
            GameTooltip:Show()
        end
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return r
end

local function ResetColumnRow(r)
    r.onClick, r.onShiftClick, r.tip = nil, nil, nil
    r.icon:Hide()
    r.icon:ClearAllPoints()
    r.icon:SetPoint("LEFT", r, "LEFT", 4, 0)
    r.pin:Hide()
    r.pin:ClearAllPoints()
    r.pin:SetPoint("LEFT", r, "LEFT", 14, 0)
    r.c1:ClearAllPoints()
    r.c1:SetPoint("LEFT", r, "LEFT", 4, 0)
    r.c1:SetWidth(230)
    SetColor(r.c2, COLOR_WHITE)
    -- clear every column: rows are recycled, and alt/zone rows don't write
    -- c4 (Time left), so old quest times showed through on them
    r.c1:SetText("")
    r.c2:SetText("")
    r.c3:SetText("")
    r.c4:SetText("")
    r.c5:SetText("")
    r.c6:SetText("")
    r.bg:SetColorTexture(1, 1, 1, 0)
    SetColor(r.c1, COLOR_WHITE)
    SetColor(r.c5, COLOR_WHITE)
    SetColor(r.c6, COLOR_WHITE)
    SetColor(r.c3, COLOR_GOLD)
    SetColor(r.c4, COLOR_WHITE)
end

-- Shows the waypoint pin at x; returns the text prefix to use when no pin
-- atlas exists ("" when the pin texture is shown).
local function ShowPin(r, x)
    if PIN_ATLAS then
        r.pin:ClearAllPoints()
        r.pin:SetPoint("LEFT", r, "LEFT", x, 0)
        r.pin:Show()
        return ""
    end
    return PIN_FALLBACK
end

---------------------------------------------------------------------------
-- Plan tab
---------------------------------------------------------------------------
local planPanel

local ICON_PLUS = "Interface\\Buttons\\UI-PlusButton-Up"
local ICON_MINUS = "Interface\\Buttons\\UI-MinusButton-Up"
local BULLET = "\226\128\162"
local DOT = "\194\183"
local DASH = "\226\128\148"

-- Collapsed state is stored per character key in ns.db.ui.collapsed.
local function GetCollapsed()
    local u = ns.db and ns.db.ui
    if not u then return {} end
    if type(u.collapsed) ~= "table" then u.collapsed = {} end
    return u.collapsed
end

local function QuestWord(n)
    return n .. (n == 1 and " quest" or " quests")
end

---------------------------------------------------------------------------
-- Next login: who to switch to once this character is done
---------------------------------------------------------------------------
-- "Step 2 · 7 quests · 4,045g" ("urgent" instead of the step when the alt has Step 0 work)
local function LoginDetail(e)
    local parts = {}
    if e.urgent then
        parts[#parts + 1] = "urgent"
    elseif e.stepIndex then
        parts[#parts + 1] = "Step " .. e.stepIndex
    end
    parts[#parts + 1] = QuestWord(e.quests or 0)
    parts[#parts + 1] = ns.Planner.GoldText(e.gold or 0)
    return table.concat(parts, " " .. DOT .. " ")
end

-- "<class-coloured name> (Step 2 · 7 quests · 4,045g)"
local function LoginTarget(e)
    return ClassColored(e.class, e.charName or "?") .. " (" .. LoginDetail(e) .. ")"
end

-- One line for tooltips (nil when there is no plan to look at).
function ns.NextLoginText(plan)
    if not (plan and ns.Planner and ns.Planner.NextLogin) then return nil end
    local cur, nxt = ns.Planner.NextLogin(plan, ns.charKey)
    if nxt then return "Next login: " .. LoginTarget(nxt) end
    if cur then return "No other alts have work." end
    return "All alts done for now."
end

-- Plan tab version: also says to finish this character first.
local function PlanLoginText(plan)
    local cur, nxt = ns.Planner.NextLogin(plan, ns.charKey)
    if cur and nxt then
        return string.format("Finish here first (%s), then log in %s", QuestWord(cur.quests or 0), LoginTarget(nxt))
    elseif cur then
        return string.format("Finish here first (%s). No other alts have work.", QuestWord(cur.quests or 0))
    elseif nxt then
        return "Next login: " .. LoginTarget(nxt)
    end
    return "All alts done for now."
end

-- Shared with Modes.lua (Mini / Micro frames).
ns.UIH = {
    UnlockNote = UnlockNote,
    UnlockNoteShort = UnlockNoteShort,
    UnlockTip = UnlockTip,
    skin = skin,
    ClassColored = ClassColored,
    SetColor = SetColor,
    NewList = NewList,
    ROW_H = ROW_H,
    DisplayTitle = DisplayTitle,
    SetWaypoint = SetWaypoint,
    AskMinutes = AskMinutes,
    TimeHint = TimeHint,
    QuestWord = QuestWord,
    LoginTarget = LoginTarget,
    ShowPin = ShowPin,
    CreatePin = function(r)
        local t = r:CreateTexture(nil, "OVERLAY")
        t:SetSize(12, 12)
        ResolvePinAtlas(t)
        if PIN_ATLAS then t:SetAtlas(PIN_ATLAS) end
        t:Hide()
        return t
    end,
    COLOR_WHITE = COLOR_WHITE, COLOR_GREY = COLOR_GREY, COLOR_RED = COLOR_RED, COLOR_GOLD = COLOR_GOLD,
}

local URGENT_KEY = "__urgent" -- collapse key of the Step 0 section

-- "scanned 2d ago" (orange) when an alt's data is older than a day: its
-- plan may list quests it already did or can't do until it logs in again.
local STALE_SECONDS = 24 * 3600
local function StaleText(charKey)
    local c = ns.db and ns.db.chars and ns.db.chars[charKey]
    local ls = c and c.lastScan
    if not ls then return "|cffff9933never scanned|r" end
    if ns.now() - ls > STALE_SECONDS then
        return "|cffff9933scanned " .. ns.FormatAge(ls) .. "|r"
    end
    return nil
end

-- Zone run waypoints (Route.lua): with TomTom, one per quest in route
-- order; without it, the game's single map pin on the first quest.
local function ZoneWaypoints(b)
    if ns.Route then ns.Route.Zone(b) end
end

-- Collapse key for an alt row: regular steps use the charKey (kept from
-- earlier versions), Step 0 alts get their own key.
local function AltKey(step)
    return step.urgent and ("u|" .. step.charKey) or step.charKey
end

local function AddStepRows(rows, step, label, zonePrefix, collapsed)
    local key = AltKey(step)
    local isCollapsed = collapsed[key] and true or false
    local count = 0
    for _, b in ipairs(step.bundles) do count = count + #b.quests end
    rows[#rows + 1] = { kind = "alt", step = step, label = label, key = key,
                        count = count, collapsed = isCollapsed }
    if isCollapsed then return end
    for j, b in ipairs(step.bundles) do
        rows[#rows + 1] = { kind = "zone", step = step, bundle = b,
                            label = zonePrefix .. "." .. j, count = #b.quests }
        for _, q in ipairs(b.quests) do
            rows[#rows + 1] = { kind = "quest", step = step, bundle = b, quest = q }
        end
    end
end

-- Expanded Step 0 quests (collapsed by default): ns.db.ui.expandedUrgent[questID]
local function GetExpandedUrgent()
    local u = ns.db and ns.db.ui
    if not u then return {} end
    if type(u.expandedUrgent) ~= "table" then u.expandedUrgent = {} end
    return u.expandedUrgent
end

-- each quest's full share of its alt's Step 0 time (see Planner)
local function QuestShares(step) return ns.Planner.QuestShares(step) end

-- Step 0 steps are per alt; regroup them per quest.
local function BuildUrgentQuests(urgentSteps)
    local list, byId = {}, {}
    for _, step in ipairs(urgentSteps or {}) do
        local shares = QuestShares(step)
        for _, b in ipairs(step.bundles or {}) do
            for _, q in ipairs(b.quests or {}) do
                local e = byId[q.questID]
                if not e then
                    e = {
                        questID = q.questID, title = q.title, zone = b.zone, subzone = q.subzone,
                        gold = q.gold,
                        expiresAt = q.expiresAt, special = q.special, mapID = q.mapID,
                        x = q.x, y = q.y, unlockNeed = q.unlockNeed,
                        unlockRemaining = q.unlockRemaining, alts = {}, total = 0,
                    }
                    byId[q.questID] = e
                    list[#list + 1] = e
                end
                local late = b.later and true or false
                local share = shares[q] or q.minutes or 0
                e.alts[#e.alts + 1] = {
                    charKey = step.charKey, charName = step.charName, class = step.class,
                    level = step.level, minutes = share, timeSource = q.timeSource, quest = q,
                    later = late, overBudget = b.overBudget and true or false,
                }
                -- totals and the ×k multiplier count only alts within the daily budget
                if late then
                    e.lateCount = (e.lateCount or 0) + 1
                else
                    e.inBudget = (e.inBudget or 0) + 1
                    e.total = e.total + share
                end
            end
        end
    end
    table.sort(list, function(a, b)
        if (a.expiresAt or 0) ~= (b.expiresAt or 0) then return (a.expiresAt or 0) < (b.expiresAt or 0) end
        if (a.title or "") ~= (b.title or "") then return (a.title or "") < (b.title or "") end
        return (a.questID or 0) < (b.questID or 0)
    end)
    return list
end

local function BuildPlanRows(plan)
    local rows = {}
    local collapsed = GetCollapsed()
    local urgent = plan.urgent
    local expanded = GetExpandedUrgent()
    if urgent and #urgent.steps > 0 then
        local uqList = BuildUrgentQuests(urgent.steps)
        -- forget expanded state of quests no longer in Step 0
        local live = {}
        for _, uq in ipairs(uqList) do live[uq.questID] = true end
        for id in pairs(expanded) do
            if not live[id] then expanded[id] = nil end
        end
        local isCollapsed = collapsed[URGENT_KEY] and true or false
        rows[#rows + 1] = { kind = "section", urgent = urgent, collapsed = isCollapsed,
                            count = #uqList }
        if not isCollapsed then
            for i, uq in ipairs(uqList) do
                local isExp = expanded[uq.questID] and true or false
                rows[#rows + 1] = { kind = "uquest", uq = uq, label = "0." .. i, expanded = isExp }
                if isExp then
                    for _, a in ipairs(uq.alts) do
                        rows[#rows + 1] = { kind = "ualt", uq = uq, alt = a }
                    end
                end
            end
        end
    else
        for id in pairs(expanded) do expanded[id] = nil end
    end
    for n, step in ipairs(plan.steps) do
        AddStepRows(rows, step, "Step " .. n, tostring(n), collapsed)
    end
    return rows
end

local function UpdatePlanRow(r, d)
    ResetColumnRow(r)
    local now = ns.now()
    local step, b = d.step, d.bundle
    local function toggle(key)
        return function()
            local c = GetCollapsed()
            if c[key] then c[key] = nil else c[key] = true end
            UI.Refresh()
        end
    end
    if d.kind == "section" then
        local u = d.urgent
        local hours = ns.Planner.GetSettings(ns.db).urgentHours
        r.icon:SetTexture(d.collapsed and ICON_PLUS or ICON_MINUS)
        r.icon:Show()
        r.c1:ClearAllPoints()
        r.c1:SetPoint("LEFT", r, "LEFT", 20, 0)
        r.c1:SetWidth(214)
        r.c1:SetText(string.format("|cffff5050Step 0 %s Urgent|r (expiring within %gh)", DASH, hours))
        -- distinct quests (rows below), shown only when more than one
        r.c2:SetText((d.count or 0) > 1 and QuestWord(d.count) or "")
        SetColor(r.c2, COLOR_GREY)
        r.c3:SetText(ns.Planner.GoldText(u.gold or 0))
        r.c5:SetText(MinText(u.minutes))
        r.bg:SetColorTexture(1, 0.2, 0.2, 0.18)
        r.tip = { "Do these first", "Quests that expire soon, for every alt that still needs them. " ..
            "Each alt's other quests are in the steps below." }
        r.onClick = toggle(URGENT_KEY)
    elseif d.kind == "uquest" then
        local uq = d.uq
        local k = #uq.alts
        r.icon:ClearAllPoints()
        r.icon:SetPoint("LEFT", r, "LEFT", 16, 0)
        r.icon:SetTexture(d.expanded and ICON_MINUS or ICON_PLUS)
        r.icon:Show()
        r.c1:ClearAllPoints()
        r.c1:SetPoint("LEFT", r, "LEFT", 32, 0)
        r.c1:SetWidth(202)
        -- the sub-area is more useful than the zone here (Slayer's Rise)
        r.c1:SetText(d.label .. "  " .. DisplayTitle(uq) .. "  |cffaaaaaa" .. DOT .. "  " ..
            tostring(uq.subzone or uq.zone or "") .. "|r")
        if k == 1 then
            r.c2:SetText(ClassColored(uq.alts[1].class, uq.alts[1].charName or "?"))
        else
            r.c2:SetText(k .. " alts")
            SetColor(r.c2, COLOR_GREY)
        end
        local kIn = uq.inBudget or 0
        local reward = ns.Planner.RewardText(uq)
        if kIn > 1 and reward ~= "cache" then reward = reward .. " \195\151" .. kIn end
        r.c3:SetText(reward)
        r.c4:SetText(ns.FormatTimeLeft((uq.expiresAt or now) - now))
        SetColor(r.c4, COLOR_RED)
        r.c5:SetText(MinText(uq.total))
        r.bg:SetColorTexture(1, 0.2, 0.2, 0.08)
        if kIn == 0 then
            -- every alt that needs it is past the daily budget
            SetColor(r.c1, COLOR_GREY); SetColor(r.c3, COLOR_GREY); SetColor(r.c5, COLOR_GREY)
        end
        local names = {}
        for _, a in ipairs(uq.alts) do
            names[#names + 1] = ClassColored(a.class, a.charName or "?") ..
                (a.later and " |cffff5050(over budget)|r" or "")
        end
        local lines = { tostring(uq.zone or "") }
        if (uq.lateCount or 0) > 0 then
            lines[#lines + 1] = string.format("|cffff5050%d %s past your daily budget: will expire unfinished.|r",
                uq.lateCount, uq.lateCount == 1 and "alt is" or "alts are")
        end
        if UnlockTip(uq, uq.zone) then
            lines[#lines + 1] = UnlockTip(uq, uq.zone)
        end
        lines[#lines + 1] = table.concat(names, ", ")
        lines[#lines + 1] = TimeHint(uq.questID, uq.alts[1] and uq.alts[1].timeSource)
        r.tip = { uq.title or "", table.concat(lines, "\n") }
        r.onShiftClick = AskMinutes(uq.questID, uq.title)
        local id = uq.questID
        r.onClick = function()
            local e = GetExpandedUrgent()
            if e[id] then e[id] = nil else e[id] = true end
            UI.Refresh()
        end
    elseif d.kind == "ualt" then
        local a = d.alt
        local own = a.charKey == ns.charKey
        local lead = ""
        if own and a.quest and a.quest.mapID and a.quest.x and a.quest.y then
            lead = ShowPin(r, 20)
        end
        r.c1:ClearAllPoints()
        r.c1:SetPoint("LEFT", r, "LEFT", 34, 0)
        r.c1:SetWidth(200)
        r.c1:SetText(lead .. ClassColored(a.class, a.charName or "?") ..
            (own and "  |cff55ff55(you)|r" or "") ..
            (a.later and "  |cffff5050(over budget)|r" or ""))
        r.c2:SetText(StaleText(a.charKey) or "")
        if type(a.minutes) == "number" then
            r.c5:SetText("~" .. max(1, floor(a.minutes + 0.5)) .. "m" ..
                (a.timeSource == "setting" and "*" or ""))
        end
        if a.later then SetColor(r.c5, COLOR_GREY) end
        if own then
            r.tip = { d.uq.title or "", "Time includes flying there and logging in.\nClick to set a map waypoint." }
            r.onClick = function() SetWaypoint(a.quest) end
        else
            r.tip = { d.uq.title or "", "Waypoints can only be set while logged in on " ..
                tostring(a.charName) .. "." }
        end
    elseif d.kind == "alt" then
        local you = (step.charKey == ns.charKey) and "  |cff55ff55(you)|r" or ""
        local indent = step.urgent and 12 or 0
        r.icon:ClearAllPoints()
        r.icon:SetPoint("LEFT", r, "LEFT", 4 + indent, 0)
        r.icon:SetTexture(d.collapsed and ICON_PLUS or ICON_MINUS)
        r.icon:Show()
        r.c1:ClearAllPoints()
        r.c1:SetPoint("LEFT", r, "LEFT", 20 + indent, 0)
        r.c1:SetWidth(214 - indent)
        r.c1:SetText(d.label .. " " .. DASH .. " " .. ClassColored(step.class, step.charName) ..
            "  |cffaaaaaaLv " .. tostring(step.level) .. "|r" .. you)
        -- old data beats the count: it's the reason the list may be wrong
        r.c2:SetText(StaleText(step.charKey) or (d.count > 1 and QuestWord(d.count)) or "")
        SetColor(r.c2, COLOR_GREY)
        r.c3:SetText(GoldOrCache(step.gold, StepHasSpecial(step)))
        r.c5:SetText(MinText(step.minutes))
        if step.urgent then
            r.bg:SetColorTexture(1, 0.2, 0.2, 0.08)
        else
            r.bg:SetColorTexture(1, 0.82, 0, 0.10)
        end
        r.tip = { d.collapsed and "Click to expand" or "Click to collapse",
            "Shows or hides this character's zones and quests." }
        r.onClick = toggle(d.key)
    elseif d.kind == "zone" then
        local label = "   " .. d.label .. "  " .. b.zone
        if b.overBudget then
            label = label .. "  |cffff5050(will expire - over budget)|r"
        elseif b.later then
            label = label .. "  (later)"
        elseif b.hereNow then
            label = label .. "  |cff55ff55(you're here)|r"
        elseif b.followsUrgent then
            label = label .. "  |cff88ccff(already here after Step 0)|r"
        elseif b.urgent and not step.urgent then
            label = label .. "  |cffff5050(urgent)|r"
        end
        r.c1:SetText(label)
        r.c2:SetText(d.count > 1 and QuestWord(d.count) or "")
        SetColor(r.c2, COLOR_GREY)
        r.c3:SetText(GoldOrCache(b.gold, b.special))
        r.c5:SetText(MinText(b.minutes))
        if b.later then
            SetColor(r.c1, COLOR_GREY); SetColor(r.c3, COLOR_GREY); SetColor(r.c5, COLOR_GREY)
        end
        -- current character: click for this zone run's waypoints
        if step.charKey == ns.charKey then
            local TT = _G.TomTom
            r.tip = { b.zone or "", (TT and TT.AddWaypoint)
                and "Click to add TomTom waypoints for this zone's quests, in route order."
                or "Click to set a waypoint on the first quest of this zone's run (install TomTom for one per quest)." }
            r.onClick = function() ZoneWaypoints(b) end
        end
    else
        local q = d.quest
        -- a lock in front of a Special Assignment that's still locked
        local title = (q.special and q.unlockNeed and LOCK_ICON .. " " or "")
            .. DisplayTitle(q) .. UnlockNote(q)
        if q.subzone then
            title = title .. "  |cffaaaaaa" .. DOT .. " " .. q.subzone .. "|r"
        end
        local own = step.charKey == ns.charKey
        local lead = "        "
        if own and q.mapID and q.x and q.y then
            local fb = ShowPin(r, 14)
            if fb ~= "" then
                lead = "      " .. fb
            else
                -- pin icon shown: indent by anchor, not spaces (font widths
                -- vary, e.g. with ElvUI fonts, so spaces could overlap the pin)
                lead = ""
                r.c1:ClearAllPoints()
                r.c1:SetPoint("LEFT", r, "LEFT", 30, 0)
                r.c1:SetWidth(204)
            end
        end
        r.c1:SetText(lead .. title)
        r.c3:SetText(ns.Planner.RewardText(q))
        r.c4:SetText(ns.FormatTimeLeft(q.expiresAt - now))
        if type(q.minutes) == "number" then
            r.c5:SetText("~" .. max(1, floor(q.minutes + 0.5)) .. "m" ..
                (q.timeSource == "setting" and "*" or ""))
        end
        if b.later then
            SetColor(r.c1, COLOR_GREY); SetColor(r.c3, COLOR_GREY); SetColor(r.c4, COLOR_GREY)
            SetColor(r.c5, COLOR_GREY)
        elseif q.urgent then
            SetColor(r.c1, COLOR_RED); SetColor(r.c4, COLOR_RED)
        end
        local lines = {}
        local ut = UnlockTip(q, b.zone)
        if ut then lines[#lines + 1] = ut end
        if own then
            lines[#lines + 1] = "Click to set a map waypoint."
            r.onClick = function() SetWaypoint(q) end
        else
            lines[#lines + 1] = "Waypoints can only be set while logged in on " .. step.charName .. "."
        end
        lines[#lines + 1] = TimeHint(q.questID, q.timeSource)
        r.onShiftClick = AskMinutes(q.questID, q.title)
        r.tip = { q.title, table.concat(lines, "\n") }
    end
end

local MAX_TIPS = 6       -- advice strings shown
local MAX_TIP_LINES = 8  -- rendered lines (tips may wrap)
local TIP_LINE_H = 12

local function BuildPlanPanel(parent)
    local p = CreateFrame("Frame", nil, parent)

    -- Heading + totals (fixed at the top)
    p.heading = p:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    p.heading:SetPoint("TOPLEFT", p, "TOPLEFT", 4, -2)
    p.heading:SetText("Your route " .. DASH .. " do these in order")

    p.totals = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    p.totals:SetPoint("TOPLEFT", p, "TOPLEFT", 4, -24)
    p.totals:SetJustifyH("LEFT")

    -- "Next login" line under the totals
    p.nextLogin = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    p.nextLogin:SetPoint("TOPLEFT", p, "TOPLEFT", 4, -38)
    p.nextLogin:SetPoint("TOPRIGHT", p, "TOPRIGHT", -4, -38)
    p.nextLogin:SetJustifyH("LEFT")
    p.nextLogin:SetWordWrap(false)
    p.nextLogin:SetHeight(12)

    local function smallButton(text, x, onClick)
        local b = skin("button", CreateFrame("Button", nil, p, "UIPanelButtonTemplate"))
        b:SetSize(86, 18)
        b:SetPoint("TOPRIGHT", p, "TOPRIGHT", x, -2)
        b:SetText(text)
        b:SetScript("OnClick", onClick)
        return b
    end
    p.collapseAll = smallButton("Collapse all", -4, function()
        -- collapses each alt (Step 0 stays open, showing its alts folded)
        local c = GetCollapsed()
        local plan = ns.GetPlan()
        for _, step in ipairs(plan.steps) do c[AltKey(step)] = true end
        for _, step in ipairs((plan.urgent and plan.urgent.steps) or {}) do c[AltKey(step)] = true end
        local e = GetExpandedUrgent()
        for k in pairs(e) do e[k] = nil end
        UI.Refresh()
    end)
    p.time = smallButton("Time", -274, function() if ns.Budget then ns.Budget.Toggle() end end)
    p.time:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:AddLine("Time for gold quests today")
        GameTooltip:AddLine("30m / 1h / 2h / 3h, until a clock time, or no limit. The plan counts down as you play: "
            .. "what doesn't fit in the time left is marked later. Same as /goldwq time.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    p.time:SetScript("OnLeave", function() GameTooltip:Hide() end)
    p.route = smallButton("Route", -184, function() if ns.Route then ns.Route.Toggle() end end)
    p.route:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:AddLine(ns.Route and ns.Route.IsActive() and "Clear route" or "Route")
        GameTooltip:AddLine("Waypoints for this character's quests until the next switch, in walking order "
            .. "(the first zone starts at the quest nearest to you). Follows your turn-ins and clears itself "
            .. "when it's time to switch. With TomTom: one waypoint per quest; without: a map pin on the next one. "
            .. "Same as /goldwq route.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    p.route:SetScript("OnLeave", function() GameTooltip:Hide() end)
    UI.AddRouteButton(p.route)
    p.expandAll = smallButton("Expand all", -94, function()
        local c = GetCollapsed()
        for k in pairs(c) do c[k] = nil end
        local e = GetExpandedUrgent()
        local plan = ns.GetPlan()
        for _, uq in ipairs(BuildUrgentQuests(plan.urgent and plan.urgent.steps)) do
            e[uq.questID] = true
        end
        UI.Refresh()
    end)

    -- Tips block (header is clickable: folds the advice lines)
    p.tipsHeader = p:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    p.tipsHeader:Hide()
    p.tipsIcon = p:CreateTexture(nil, "ARTWORK")
    p.tipsIcon:SetSize(12, 12)
    p.tipsIcon:Hide()
    p.tipsButton = CreateFrame("Button", nil, p)
    p.tipsButton:SetSize(120, 14)
    p.tipsButton:Hide()
    p.tipsButton:SetScript("OnClick", function()
        local u = ns.db and ns.db.ui
        if u then u.tipsCollapsed = (not u.tipsCollapsed) or nil end
        UI.Refresh()
    end)
    p.tipsButton:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Click to show or hide the tips", 1, 1, 1)
        GameTooltip:Show()
    end)
    p.tipsButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

    p.advice = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    p.advice:SetJustifyH("LEFT")
    p.advice:SetJustifyV("TOP")
    p.advice:SetMaxLines(MAX_TIP_LINES)

    p.legend = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    p.legend:SetTextColor(COLOR_GREY[1], COLOR_GREY[2], COLOR_GREY[3])
    p.legend:SetText("* estimated from Options (not yet timed)")
    p.legend:Hide()

    -- Column headers (fixed, above the scrolling list)
    p.header = CreateHeaderRow(p, {
        { 4, 230, "LEFT", "Character / Zone / Quest" },
        { 238, 110, "LEFT", "Quests" },
        { 352, 84, "RIGHT", "Reward" },
        { 442, 70, "RIGHT", "Time left" },
        { 518, 66, "RIGHT", "Est." },
    })

    p.list = NewList(p, CreateColumnRow, UpdatePlanRow)

    p.empty = p:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    p.empty:SetPoint("TOP", p.list.scroll, "TOP", 0, -40)
    p.empty:SetWidth(460)
    p.empty:SetJustifyH("CENTER")
    SetColor(p.empty, COLOR_GREY)
    p.empty:SetText("No plan yet " .. DASH .. " log in on your alts and run /goldwq scan.")
    p.empty:Hide()

    function p:Refresh()
        local plan = ns.GetPlan()
        local bl = ns.Budget and ns.Budget.Label()
        if not bl then
            self.time:SetText("Time")
        elseif bl == "time's up" then
            self.time:SetText("|cffff5050Time's up|r")
        else
            self.time:SetText((bl:gsub(" left$", "")))
        end
        local steps = plan.steps or {}
        local urgentSteps = (plan.urgent and plan.urgent.steps) or {}
        local totals = plan.totals or {}

        -- totals line + quest count (Step 0 and the regular steps)
        -- (quests and alts past the daily budget, "later", are not counted)
        local quests, laterQuests = 0, 0
        local starred = false
        local alts, nalts = {}, 0
        for _, list in ipairs({ urgentSteps, steps }) do
            for _, step in ipairs(list) do
                for _, b in ipairs(step.bundles) do
                    if b.later then
                        laterQuests = laterQuests + #b.quests
                    else
                        if not alts[step.charKey] then alts[step.charKey] = true; nalts = nalts + 1 end
                        quests = quests + #b.quests
                    end
                    for _, q in ipairs(b.quests) do
                        if q.timeSource == "setting" then starred = true end
                    end
                end
            end
        end
        local line = "Total: " .. ns.Planner.GoldText(totals.gold or 0) .. " in " ..
            MinText(totals.minutes) .. " " .. DOT .. " " .. nalts ..
            (nalts == 1 and " alt " or " alts ") .. DOT .. " " .. QuestWord(quests)
        if laterQuests > 0 then line = line .. " (+" .. laterQuests .. " later)" end
        if (totals.goldLater or 0) > 0 then
            line = line .. " " .. DOT .. " " .. ns.Planner.GoldText(totals.goldLater) .. " later"
        end
        -- today's progress across all alts (gold WQs turned in since reset)
        local pg, pq = ns.Planner.Progress(ns.db, ns.now())
        if pq > 0 then
            line = line .. "   |cff55ff55Today: " .. ns.Planner.GoldText(pg) .. " from " ..
                QuestWord(pq) .. "|r"
        end
        self.totals:SetText(line)
        self.nextLogin:SetText(PlanLoginText(plan))

        -- Layout (offsets below the panel top): heading -2, totals -24,
        -- next login -38 (12 high), tips from -54
        local y = -54
        local tips = {}
        for i = 1, math.min(MAX_TIPS, #(plan.advice or {})) do
            tips[#tips + 1] = BULLET .. " " .. tostring(plan.advice[i])
        end
        if #tips > 0 then
            local u = ns.db and ns.db.ui
            local tipsCollapsed = u and u.tipsCollapsed and true or false
            self.tipsButton:ClearAllPoints()
            self.tipsButton:SetPoint("TOPLEFT", p, "TOPLEFT", 4, y)
            self.tipsButton:Show()
            self.tipsIcon:ClearAllPoints()
            self.tipsIcon:SetPoint("LEFT", self.tipsButton, "LEFT", 0, 0)
            self.tipsIcon:SetTexture(tipsCollapsed and ICON_PLUS or ICON_MINUS)
            self.tipsIcon:Show()
            self.tipsHeader:ClearAllPoints()
            self.tipsHeader:SetPoint("LEFT", self.tipsButton, "LEFT", 16, 0)
            self.tipsHeader:SetText("Tips (" .. #tips .. ")")
            self.tipsHeader:Show()
            y = y - 14
            if tipsCollapsed then
                self.advice:SetText("")
                self.advice:Hide()
                y = y - 4
            else
                self.advice:ClearAllPoints()
                self.advice:SetPoint("TOPLEFT", p, "TOPLEFT", 4, y)
                self.advice:SetPoint("TOPRIGHT", p, "TOPRIGHT", -4, y)
                self.advice:SetText(table.concat(tips, "\n"))
                -- long tips wrap: size to the real text height, capped
                local h = math.min(self.advice:GetStringHeight() or 0, MAX_TIP_LINES * TIP_LINE_H + 2)
                if h < TIP_LINE_H then h = #tips * TIP_LINE_H end
                self.advice:SetHeight(h)
                self.advice:Show()
                y = y - h - 4
            end
        else
            self.tipsHeader:Hide()
            self.tipsIcon:Hide()
            self.tipsButton:Hide()
            self.advice:SetText("")
            self.advice:Hide()
        end

        self.legend:ClearAllPoints()
        self.legend:SetPoint("TOPLEFT", p, "TOPLEFT", 4, y)
        if starred then
            local list = ns.Planner.TimingProgress(ns.db)
            local left = list[1].left -- the overall quest average
            self.legend:SetText(left > 0
                and string.format("* estimated from Options (not yet timed; %d more timed quest%s for an average)",
                    left, left == 1 and "" or "s")
                or "* estimated from Options (not yet timed)")
        end
        self.legend:SetShown(starred)
        if starred then y = y - 14 end

        self.header:ClearAllPoints()
        self.header:SetPoint("TOPLEFT", p, "TOPLEFT", 0, y)
        self.header:SetPoint("TOPRIGHT", p, "TOPRIGHT", -26, y)
        y = y - (HEADER_H + 4)

        self.list.scroll:ClearAllPoints()
        self.list.scroll:SetPoint("TOPLEFT", p, "TOPLEFT", 0, y)
        self.list.scroll:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", -26, 0)

        local any = (#steps + #urgentSteps) > 0
        self.empty:SetShown(not any)
        self.expandAll:SetEnabled(any)
        self.collapseAll:SetEnabled(any)
        self.list:SetData(BuildPlanRows({ steps = steps, urgent = plan.urgent }))
    end
    return p
end

---------------------------------------------------------------------------
-- Quests tab
---------------------------------------------------------------------------
-- The Quests tab has its own row pool, so its rows can use a 7-column
-- layout (adds "Discovered") without affecting the Plan tab's rows.
-- { x, width, justify } for c1..c7; header labels below use the same table.
local QUEST_COLS = {
    { 4, 170, "LEFT" },    -- Quest
    { 178, 92, "LEFT" },   -- Zone
    { 274, 72, "RIGHT" },  -- Reward
    { 350, 58, "RIGHT" },  -- Time left
    { 412, 76, "RIGHT" },  -- Avg time
    { 492, 34, "RIGHT" },  -- Done
    { 530, 66, "RIGHT" },  -- Discovered
}
local HIDE_X, HIDE_W = 602, 44 -- Hide / Show button

local function LayoutQuestRow(r)
    if not r.c7 then
        r.c7 = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        r.c7:SetWordWrap(false)
    end
    if not r.hideBtn then
        local b = skin("button", CreateFrame("Button", nil, r, "UIPanelButtonTemplate"))
        b:SetSize(HIDE_W, ROW_H - 2)
        b:SetPoint("LEFT", r, "LEFT", HIDE_X, 0)
        b:SetNormalFontObject("GameFontNormalSmall")
        b:SetHighlightFontObject("GameFontHighlightSmall")
        b:SetScript("OnClick", function(self)
            local d = r.data
            if not (d and ns.db) then return end
            ns.Planner.SetHidden(ns.db, d.id, d.q, not d.hidden)
            ns:Fire("DATA_UPDATED")
        end)
        b:SetScript("OnEnter", function(self)
            local d = r.data
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            if d and d.hidden then
                GameTooltip:SetText("Show in the plan again", 1, 1, 1)
            else
                GameTooltip:SetText("Hide from the plan", 1, 1, 1)
                GameTooltip:AddLine("The plan skips it on every alt and doesn't count it toward a Special Assignment unlock. "
                    .. "It stays hidden when the quest comes back; Show to undo.", 0.8, 0.8, 0.8, true)
            end
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function() GameTooltip:Hide() end)
        r.hideBtn = b
    end
    r.hideBtn:Show()
    for i, col in ipairs(QUEST_COLS) do
        local f = r["c" .. i]
        f:ClearAllPoints()
        f:SetPoint("LEFT", r, "LEFT", col[1], 0)
        f:SetWidth(col[2])
        f:SetJustifyH(col[3])
    end
    r.c7:SetText("")
    SetColor(r.c7, COLOR_GREY)
end

local function AltName(key)
    local c = key and ns.db and ns.db.chars and ns.db.chars[key]
    return (c and c.name) or (key and key:match("^[^-]+")) or "?"
end

-- Timing details for a quest: tooltip lines (also printed on click).
local function QuestTimingLines(questID)
    local lines = {}
    local t = ns.db and ns.db.timing and ns.db.timing.quests and ns.db.timing.quests[questID]
    if t and (t.n or 0) > 0 then
        lines[#lines + 1] = string.format("Timed %d run%s: average %s (for an average-speed alt)",
            t.n, t.n == 1 and "" or "s", FormatDuration(t.avg))
        if t.best and t.worst and t.n > 1 then
            lines[#lines + 1] = string.format("Fastest %s, slowest %s", FormatDuration(t.best), FormatDuration(t.worst))
        end
        if t.last then
            lines[#lines + 1] = string.format("Last run: %s by %s%s", FormatDuration(t.last),
                AltName(t.lastChar), t.lastAt and (", " .. ns.FormatAge(t.lastAt)) or "")
        end
    else
        lines[#lines + 1] = "Not timed yet: it's timed from entering the quest area to turn-in."
    end
    local mins, source, gapMin = ns.Planner.QuestMinutes(ns.db, ns.charKey, questID)
    local from = ({ quest = "measured", manual = "your estimate", average = "your measured average",
        setting = "Options" })[source] or source
    local walk = (gapMin and gapMin > 0) and string.format(", incl. %s walk", FormatDuration(gapMin * 60)) or ""
    lines[#lines + 1] = string.format("Planned for %s: %s (%s%s)", AltName(ns.charKey),
        FormatDuration(mins * 60), from, walk)
    return lines
end

local function UpdateQuestRow(r, d)
    ResetColumnRow(r)
    LayoutQuestRow(r)
    local now = ns.now()
    local q = d.q
    -- when the addon first recorded this quest (any alt's scan)
    r.c7:SetText(q.firstSeen and ns.FormatAge(q.firstSeen) or "\226\128\148")
    r.c1:SetText(q.title and DisplayTitle(q) or ("Quest " .. d.id))
    -- the specific area (Slayer's Rise) is more useful than its zone here
    r.c2:SetText(q.subzone or q.zone or "")
    r.c3:SetText(ns.Planner.RewardText(q))
    r.c4:SetText(ns.FormatTimeLeft(q.expiresAt - now))
    local t = ns.db and ns.db.timing and ns.db.timing.quests and ns.db.timing.quests[d.id]
    local man = ns.db and ns.db.manualMinutes and ns.db.manualMinutes[d.id]
    if t and (t.n or 0) > 0 then
        -- measured: average and number of timed runs
        r.c5:SetText(string.format("%s (%d)", FormatDuration(t.avg), t.n))
    elseif man then
        -- no measurement yet: show the user's own estimate
        r.c5:SetText(man .. "m (you)")
        SetColor(r.c5, COLOR_GOLD)
    else
        -- not timed: the estimate the plan uses, marked like the Plan tab
        -- (* = from Options, ~ = your overall measured average)
        local mins, source = ns.Planner.QuestMinutes(ns.db, ns.charKey, d.id)
        r.c5:SetText(source == "setting" and (FormatDuration(mins * 60) .. "*")
            or ("~" .. FormatDuration(mins * 60)))
        SetColor(r.c5, COLOR_GREY)
    end
    r.c6:SetText(d.done .. "/" .. d.eligible)
    r.data = d
    r.hideBtn:SetText(d.hidden and "Show" or "Hide")
    if d.hidden then
        r.c1:SetText((q.title and DisplayTitle(q) or ("Quest " .. d.id)) .. " (hidden)")
        for i = 1, 7 do SetColor(r["c" .. i], COLOR_GREY) end
    elseif d.urgent then
        SetColor(r.c1, COLOR_RED); SetColor(r.c4, COLOR_RED)
    end
    local title = q.title or ("Quest " .. d.id)
    local timing = QuestTimingLines(d.id)
    r.tip = { title }
    for _, l in ipairs(timing) do r.tip[#r.tip + 1] = l end
    r.tip[#r.tip + 1] = TimeHint(d.id, (t and (t.n or 0) > 0) and "quest" or nil) .. " Click to print these details."
    r.onShiftClick = AskMinutes(d.id, q.title)
    r.onClick = function()
        print("|cffffd100Gold WQ Planner|r: " .. title)
        for _, l in ipairs(timing) do print("  " .. l) end
    end
end

local function BuildQuestsPanel(parent)
    local p = CreateFrame("Frame", nil, parent)
    local labels = { "Quest", "Zone", "Reward", "Time left", "Avg time", "Done", "Discovered" }
    local cols = {}
    for i, c in ipairs(QUEST_COLS) do cols[i] = { c[1], c[2], c[3], labels[i] } end
    local hdr = CreateHeaderRow(p, cols)
    hdr:SetPoint("TOPLEFT", p, "TOPLEFT", 0, -2)
    hdr:SetPoint("TOPRIGHT", p, "TOPRIGHT", -26, -2)

    p.list = NewList(p, CreateColumnRow, UpdateQuestRow)
    p.list.scroll:SetPoint("TOPLEFT", p, "TOPLEFT", 0, -22)
    p.list.scroll:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", -26, 0)

    function p:Refresh()
        self.list:SetData(ns.Planner.QuestStats(ns.db, ns.now()))
    end
    return p
end

---------------------------------------------------------------------------
-- Alts tab
---------------------------------------------------------------------------
local STATUS_TEXT = {
    locked = "No WQs seen (tick to add)",
    excluded = "Excluded",
    lowlevel = "Low level (off)",
}

local function CreateAltRow(parent)
    local r = CreateFrame("Frame", nil, parent)
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.bg:SetColorTexture(1, 1, 1, 0)

    r.check = skin("check", CreateFrame("CheckButton", nil, r, "UICheckButtonTemplate"))
    r.check:SetSize(22, 22)
    r.check:SetPoint("LEFT", r, "LEFT", 2, 0)
    r.check:SetScript("OnClick", function(self)
        local d = r.data
        if d and ns.db.chars[d.key] then
            ns.db.chars[d.key].include = self:GetChecked() and true or false
            ns:Fire("DATA_UPDATED")
        end
    end)

    local function fs(x, w, justify)
        local f = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        f:SetPoint("LEFT", r, "LEFT", x, 0)
        f:SetWidth(w)
        f:SetJustifyH(justify)
        f:SetWordWrap(false)
        return f
    end
    r.name = fs(30, 140, "LEFT")
    r.level = fs(172, 24, "RIGHT")
    r.age = fs(264, 60, "LEFT")
    r.remaining = fs(328, 76, "RIGHT")
    r.speed = fs(412, 44, "RIGHT")
    r.status = fs(472, 140, "LEFT")

    -- priority: left-click raises (Low -> Normal -> High), right-click lowers
    local PRIO_UP = { low = "normal", normal = "high", high = "high" }
    local PRIO_DOWN = { high = "normal", normal = "low", low = "low" }
    local function ShowPrioTip(self)
        local c = r.data and ns.db.chars[r.data.key]
        local cur = (c and c.priority) or "normal"
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Priority: " .. cur:sub(1, 1):upper() .. cur:sub(2), 1, 1, 1)
        GameTooltip:AddLine("High alts are planned before others, Low after (urgent quests still come first).",
            0.8, 0.8, 0.8, true)
        GameTooltip:AddLine("Left-click: raise. Right-click: lower.", 0.4, 0.87, 0.4)
        GameTooltip:Show()
    end
    r.prio = CreateFrame("Button", nil, r)
    r.prio:SetSize(48, 16)
    r.prio:SetPoint("LEFT", r, "LEFT", 206, 0)
    r.prio:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    r.prio:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    r.prio.text = r.prio:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    r.prio.text:SetAllPoints()
    r.prio.text:SetJustifyH("CENTER")
    r.prio:SetScript("OnClick", function(self, button)
        local d = r.data
        local c = d and ns.db.chars[d.key]
        if c then
            local cur = c.priority or "normal"
            local nxt = (button == "RightButton" and PRIO_DOWN or PRIO_UP)[cur] or "normal"
            c.priority = (nxt ~= "normal") and nxt or nil
            ns:Fire("DATA_UPDATED")
            if GameTooltip:IsOwned(self) then ShowPrioTip(self) end
        end
    end)
    r.prio:SetScript("OnEnter", ShowPrioTip)
    r.prio:SetScript("OnLeave", function() GameTooltip:Hide() end)

    local function button(x, text, onClick)
        local b = skin("button", CreateFrame("Button", nil, r, "UIPanelButtonTemplate"))
        b:SetSize(50, 18)
        b:SetPoint("LEFT", r, "LEFT", x, 0)
        b:SetText(text)
        b:SetScript("OnClick", onClick)
        return b
    end
    r.reset = button(560, "Reset", function()
        local d = r.data
        if d and ns.db.chars[d.key] then
            ns.db.chars[d.key].include = nil
            ns:Fire("DATA_UPDATED")
        end
    end)
    r.forget = button(616, "Forget", function()
        local d = r.data
        if d then
            local c = ns.db.chars[d.key]
            StaticPopup_Show("GOLDWQPLANNER_FORGET_ALT", (c and c.name) or d.key, nil, d.key)
        end
    end)
    r.forget:SetSize(44, 18)
    -- quiet, muted label (no gold)
    r.forget:SetNormalFontObject("GameFontDisableSmall")
    r.forget:SetHighlightFontObject("GameFontHighlightSmall")
    return r
end

local function UpdateAltRow(r, d)
    r.data = d
    local c = d.char
    r.check:SetChecked(d.ok)
    r.name:SetText(ClassColored(c.class, c.name or d.key))
    r.level:SetText(tostring(c.level or "?"))
    r.age:SetText(ns.FormatAge(c.lastScan))
    r.remaining:SetText(ns.Planner.GoldText(d.remaining))
    SetColor(r.remaining, COLOR_GOLD)
    local tm = c.timing
    if type(tm) == "table" and type(tm.n) == "number" and tm.n >= 3 and type(tm.ratio) == "number" then
        r.speed:SetText(string.format("%.1fx", tm.ratio))
        if tm.ratio < 0.9 then SetColor(r.speed, COLOR_GREEN)
        elseif tm.ratio > 1.1 then SetColor(r.speed, COLOR_RED)
        else SetColor(r.speed, COLOR_WHITE) end
    else
        r.speed:SetText("\226\128\148")
        SetColor(r.speed, COLOR_GREY)
    end
    local status = d.ok and "In plan" or (STATUS_TEXT[d.reason] or "")
    if not d.ok and d.reason == "locked" and c.scanEmpty then
        status = "No data here - rescanning"
    end
    r.status:SetText(status)
    SetColor(r.status, d.ok and COLOR_WHITE or COLOR_GREY)
    r.reset:SetShown(c.include ~= nil)
    -- long statuses may run on past where Reset sits when it's hidden
    r.status:SetWidth(c.include ~= nil and 84 or 140)
    if c.priority == "high" then
        r.prio.text:SetText("High")
        SetColor(r.prio.text, COLOR_GREEN)
    elseif c.priority == "low" then
        r.prio.text:SetText("Low")
        SetColor(r.prio.text, { 1, 0.5, 0.2 })
    else
        r.prio.text:SetText("Normal")
        SetColor(r.prio.text, COLOR_GREY)
    end
end

local function BuildAltsPanel(parent)
    local p = CreateFrame("Frame", nil, parent)

    p.low = skin("check", CreateFrame("CheckButton", nil, p, "UICheckButtonTemplate"))
    p.low:SetSize(24, 24)
    p.low:SetPoint("TOPLEFT", p, "TOPLEFT", 0, 0)
    p.lowText = p:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    p.lowText:SetPoint("LEFT", p.low, "RIGHT", 4, 0)
    p.lowText:SetText("Include low-level alts (below max level) in the plan")
    p.low:SetScript("OnClick", function(self)
        ns.db.settings.includeLowLevel = self:GetChecked() and true or false
        ns:Fire("DATA_UPDATED")
    end)

    local hdr = CreateHeaderRow(p, {
        { 0, 28, "CENTER", "Use" },
        { 30, 140, "LEFT", "Character" },
        { 172, 24, "RIGHT", "Lv" },
        { 206, 48, "CENTER", "Priority" },
        { 264, 60, "LEFT", "Last scan" },
        { 328, 76, "RIGHT", "Gold left" },
        { 412, 44, "RIGHT", "Speed" },
        { 472, 84, "LEFT", "Status" },
    })
    hdr:SetPoint("TOPLEFT", p, "TOPLEFT", 0, -30)
    hdr:SetPoint("TOPRIGHT", p, "TOPRIGHT", -26, -30)

    p.list = NewList(p, CreateAltRow, UpdateAltRow)
    p.list.scroll:SetPoint("TOPLEFT", p, "TOPLEFT", 0, -50)
    p.list.scroll:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", -26, 0)

    function p:Refresh()
        local db, now = ns.db, ns.now()
        local s = ns.Planner.GetSettings(db)
        self.low:SetChecked(s.includeLowLevel)
        local data = {}
        for _, e in ipairs(ns.Planner.SortedChars(db)) do
            local ok, reason = ns.Planner.Eligibility(e.char, s)
            data[#data + 1] = {
                key = e.key, char = e.char, ok = ok, reason = reason,
                remaining = (ns.Planner.Remaining(db, now, e.key)),
            }
        end
        self.list:SetData(data)
    end
    return p
end

---------------------------------------------------------------------------
-- Options tab
---------------------------------------------------------------------------
local NUMERIC_OPTIONS = {
    { "minutesPerQuest", "Minutes per quest" },
    { "minutesPerQuestLong", "Minutes per long quest (elite, world boss, Special Assignment)" },
    { "minutesPerZoneTravel", "Minutes of travel per zone" },
    { "minutesPerLogin", "Minutes per alt login" },
    { "dailyBudgetMinutes", "Daily budget, minutes (0 = none)" },
    { "urgentHours", "Urgent if expiring within (hours)" },
}
local CHECK_OPTIONS = {
    { "excludePvP", "Exclude PvP quests" },
    { "excludePetBattle", "Exclude pet battle quests" },
    { "excludeProfession", "Exclude profession quests" },
    { "excludeElite", "Exclude elite quests" },
    { "excludeWorldBoss", "Exclude world bosses (group content)" },
    { "excludeDungeon", "Exclude dungeon / raid quests" },
    { "includeSpecialAssignments", "Include Special Assignments (weekly cache, even without gold)" },
}

local function BuildOptionsPanel(parent)
    local p = CreateFrame("Frame", nil, parent)
    local edits, checks, labels = {}, {}, {}
    local y = -2

    -- gold heading + thin separator; content starts 20px below
    local function heading(text)
        local fs = p:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        fs:SetPoint("TOPLEFT", p, "TOPLEFT", 4, y)
        fs:SetJustifyH("LEFT")
        SetColor(fs, COLOR_GOLD)
        fs:SetText(text)
        local line = p:CreateTexture(nil, "ARTWORK")
        line:SetColorTexture(1, 0.82, 0, 0.35)
        line:SetHeight(1)
        line:SetPoint("TOPLEFT", p, "TOPLEFT", 0, y - 16)
        line:SetPoint("TOPRIGHT", p, "TOPRIGHT", -26, y - 16)
        y = y - 20
    end

    local function commit(edit, key)
        local v = tonumber(edit:GetText())
        if v and v >= 0 then
            if ns.db.settings[key] ~= v then
                ns.db.settings[key] = v
                ns:Fire("DATA_UPDATED")
            end
        else
            edit:SetText(tostring(ns.db.settings[key] or ""))
        end
    end

    -- one numeric setting: edit box + label, then move down a row
    local function numberRow(key, label)
        local eb = skin("edit", CreateFrame("EditBox", nil, p, "InputBoxTemplate"))
        eb:SetSize(70, 20)
        eb:SetAutoFocus(false)
        eb:SetPoint("TOPLEFT", p, "TOPLEFT", 12, y)
        eb:SetScript("OnEnterPressed", function(self) commit(self, key); self:ClearFocus() end)
        eb:SetScript("OnEditFocusLost", function(self) commit(self, key) end)
        eb:SetScript("OnEscapePressed", function(self)
            self:SetText(tostring(ns.db.settings[key] or ""))
            self:ClearFocus()
        end)
        local fs = p:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        fs:SetPoint("LEFT", eb, "RIGHT", 10, 0)
        fs:SetText(label)
        edits[key] = eb
        labels[key] = { fs = fs, text = label }
        y = y - 22
    end

    heading("Time estimates")
    for _, opt in ipairs(NUMERIC_OPTIONS) do numberRow(opt[1], opt[2]) end
    -- on the daily budget row: the daily "how much time today?" prompt
    local acb = skin("check", CreateFrame("CheckButton", nil, p, "UICheckButtonTemplate"))
    acb:SetSize(22, 22)
    acb:SetPoint("LEFT", edits.dailyBudgetMinutes, "LEFT", 420, 0)
    acb:SetScript("OnClick", function(self)
        ns.db.settings.askBudget = self:GetChecked() and true or false
    end)
    acb:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Ask each day")
        GameTooltip:AddLine("At the first login after the daily reset, ask how much time you have (30m, 1h, ..., "
            .. "until a clock time, or no limit). That replaces this budget for the day. Time button on the Plan tab "
            .. "or /goldwq time to change it.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    acb:SetScript("OnLeave", function() GameTooltip:Hide() end)
    local afs = p:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    afs:SetPoint("LEFT", acb, "RIGHT", 2, 0)
    afs:SetText("Ask me each day")

    y = y - 4
    heading("Quest filters")
    -- the minimum-gold threshold decides which quests count: a filter
    numberRow("minGold", "Minimum gold per quest (g)")
    for _, opt in ipairs(CHECK_OPTIONS) do
        local key, label = opt[1], opt[2]
        local cb = skin("check", CreateFrame("CheckButton", nil, p, "UICheckButtonTemplate"))
        cb:SetSize(24, 24)
        cb:SetPoint("TOPLEFT", p, "TOPLEFT", 6, y)
        cb:SetScript("OnClick", function(self)
            ns.db.settings[key] = self:GetChecked() and true or false
            ns:Fire("DATA_UPDATED")
        end)
        local fs = p:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        fs:SetPoint("LEFT", cb, "RIGHT", 4, 0)
        fs:SetText(label)
        checks[key] = cb
        y = y - 21
    end

    y = y - 4
    heading("Measured times")
    local mcb = skin("check", CreateFrame("CheckButton", nil, p, "UICheckButtonTemplate"))
    mcb:SetSize(24, 24)
    mcb:SetPoint("TOPLEFT", p, "TOPLEFT", 6, y)
    mcb:SetScript("OnClick", function(self)
        ns.db.settings.useMeasuredTimes = self:GetChecked() and true or false
        ns:Fire("DATA_UPDATED")
    end)
    local mfs = p:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    mfs:SetPoint("LEFT", mcb, "RIGHT", 4, 0)
    mfs:SetText("Use measured quest times")
    local tcb = skin("check", CreateFrame("CheckButton", nil, p, "UICheckButtonTemplate"))
    tcb:SetSize(24, 24)
    tcb:SetPoint("TOPLEFT", p, "TOPLEFT", 300, y)
    tcb:SetScript("OnClick", function(self)
        ns.db.settings.showTimer = self:GetChecked() and true or false
        if ns.Timer then ns.Timer.Refresh() end
    end)
    local tfs = p:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    tfs:SetPoint("LEFT", tcb, "RIGHT", 4, 0)
    tfs:SetText("Show quest timer window")
    local hint = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    hint:SetPoint("TOPLEFT", p, "TOPLEFT", 34, y - 24)
    hint:SetTextColor(COLOR_GREY[1], COLOR_GREY[2], COLOR_GREY[3])
    hint:SetText("Times each world quest per alt; falls back to Minutes per quest until data exists.")
    local rbtn = skin("button", CreateFrame("Button", nil, p, "UIPanelButtonTemplate"))
    rbtn:SetSize(160, 22)
    rbtn:SetPoint("TOPLEFT", p, "TOPLEFT", 12, y - 42)
    rbtn:SetText("Reset measured times")
    rbtn:SetScript("OnClick", function() StaticPopup_Show("GOLDWQPLANNER_RESET_TIMES") end)
    -- timed completions so far, and how many more each average needs
    local prog = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    prog:SetPoint("LEFT", rbtn, "RIGHT", 10, 0)
    prog:SetPoint("RIGHT", p, "RIGHT", -26, 0)
    prog:SetJustifyH("LEFT")
    prog:SetWordWrap(true)

    function p:Refresh()
        local s = ns.Planner.GetSettings(ns.db)
        mcb:SetChecked(s.useMeasuredTimes ~= false)
        acb:SetChecked(s.askBudget ~= false)
        tcb:SetChecked(s.showTimer ~= false)
        local list, timed = ns.Planner.TimingProgress(ns.db)
        local parts = {}
        for _, e in ipairs(list) do
            if e.left == 0 then
                parts[#parts + 1] = string.format("|cff66dd66%s %d (in use)|r", e.label, e.n)
            else
                parts[#parts + 1] = string.format("%s %d, |cffffcc44%d more|r", e.label, e.n, e.left)
            end
        end
        prog:SetText(string.format("Timed: %d quest%s. ", timed, timed == 1 and "" or "s")
            .. table.concat(parts, " · "))
        for key, eb in pairs(edits) do
            if not eb:HasFocus() then eb:SetText(tostring(s[key])) end
        end
        for key, cb in pairs(checks) do cb:SetChecked(s[key]) end
        -- travel settings: show the measured value the plan uses instead
        local measuredFns = {
            minutesPerZoneTravel = ns.Planner.TravelMinutes,
            minutesPerLogin = ns.Planner.LoginMinutes,
        }
        -- daily budget: today's choice (Time button) is used instead
        do
            local l = labels.dailyBudgetMinutes
            local bl = l and ns.Budget and ns.Budget.Label()
            if l then
                l.fs:SetText(bl and (l.text .. "  |cff88ccff(today: " .. bl .. ")|r") or l.text)
            end
        end
        for key, fn in pairs(measuredFns) do
            local l = labels[key]
            if l then
                local m, measured = fn(ns.db, s)
                if measured then
                    l.fs:SetText(l.text .. string.format("  |cff88ccff(measured: %s, used instead)|r",
                        FormatDuration(m * 60)))
                else
                    l.fs:SetText(l.text)
                end
            end
        end
    end
    return p
end

---------------------------------------------------------------------------
-- Main frame
---------------------------------------------------------------------------
local function SelectTab(i)
    currentTab = i
    ns.db.ui.tab = i
    for idx, panel in ipairs(panels) do
        if idx == i then panel:Show() else panel:Hide() end
        if tabButtons[idx] then
            if idx == i then tabButtons[idx]:LockHighlight() else tabButtons[idx]:UnlockHighlight() end
            if tabButtons[idx].underline then tabButtons[idx].underline:SetShown(idx == i) end
        end
    end
    UI.Refresh()
end

local function SavePosition()
    local point, _, relPoint, x, y = frame:GetPoint(1)
    local u = ns.db.ui
    u.point, u.relPoint, u.x, u.y = point, relPoint, x, y
end

local FRAME_NAME = "GoldWQPlannerFrame"
local ICON_LOCKED = "Interface\\Buttons\\LockButton-Locked-Up"
local ICON_UNLOCKED = "Interface\\Buttons\\LockButton-Unlocked-Up"

-- Locked: Esc / other panels don't close it (not in UISpecialFrames), it
-- can't be dragged, and it reopens after /reload or login if it was open.
local function ApplyLock()
    local locked = ns.db and ns.db.ui and ns.db.ui.locked
    for i = #UISpecialFrames, 1, -1 do
        if UISpecialFrames[i] == FRAME_NAME then table.remove(UISpecialFrames, i) end
    end
    if not locked then tinsert(UISpecialFrames, FRAME_NAME) end
    if frame and frame.lockButton then
        frame.lockButton:SetNormalTexture(locked and ICON_LOCKED or ICON_UNLOCKED)
    end
    if ns.Modes and ns.Modes.ApplyLock then ns.Modes.ApplyLock() end
end

local function ToggleLock()
    ns.db.ui.locked = not ns.db.ui.locked or nil
    ApplyLock()
    ns.print(ns.db.ui.locked and "Window locked: stays open and in place, reopens after /reload."
        or "Window unlocked.")
end

---------------------------------------------------------------------------
-- Display mode: "full" | "mini" | "micro" (ns.db.ui.mode)
---------------------------------------------------------------------------
local MODE_LABELS = { { "full", "Full", "Full window" }, { "mini", "Mini", "Mini window" },
                      { "micro", "Micro", "One-line bar" } }
local modeToggles = {}

function UI.GetMode()
    local m = ns.db and ns.db.ui and ns.db.ui.mode
    if m == "mini" or m == "micro" then return m end
    return "full"
end

-- Each toggle underlines the window it sits in ("you are here"), so a
-- quick look at Mini from Micro mode still shows "Mini".
local function UpdateModeToggles()
    local cur = UI.GetMode()
    for _, t in ipairs(modeToggles) do
        local here = t.own or cur
        for _, b in ipairs(t.buttons) do
            if b.mode == here then b:LockHighlight() else b:UnlockHighlight() end
            b.underline:SetShown(b.mode == here)
        end
    end
end

-- Three compact buttons (Full / Mini / Micro); 124 x 18. Anchor the result.
local MODE_BTN_W, MODE_BTN_GAP = 40, 2
local function CreateModeToggle(parent, ownMode)
    local t = CreateFrame("Frame", nil, parent)
    t.own = ownMode
    t:SetSize(#MODE_LABELS * MODE_BTN_W + (#MODE_LABELS - 1) * MODE_BTN_GAP, 18)
    t.buttons = {}
    for i, def in ipairs(MODE_LABELS) do
        local b = skin("button", CreateFrame("Button", nil, t, "UIPanelButtonTemplate"))
        b:SetSize(MODE_BTN_W, 18)
        b:SetPoint("LEFT", t, "LEFT", (i - 1) * (MODE_BTN_W + MODE_BTN_GAP), 0)
        b:SetText(def[2])
        b.mode = def[1]
        b.underline = b:CreateTexture(nil, "OVERLAY")
        b.underline:SetColorTexture(1, 0.82, 0, 1)
        b.underline:SetHeight(2)
        b.underline:SetPoint("BOTTOMLEFT", b, "BOTTOMLEFT", 4, 2)
        b.underline:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -4, 2)
        b.underline:Hide()
        b:SetScript("OnClick", function() UI.SetMode(def[1]) end)
        b:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
            GameTooltip:SetText(def[3], 1, 1, 1)
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function() GameTooltip:Hide() end)
        t.buttons[i] = b
    end
    modeToggles[#modeToggles + 1] = t
    UpdateModeToggles()
    return t
end

local function CreateMainFrame()
    if frame then return frame end
    frame = CreateFrame("Frame", FRAME_NAME, UIParent, "BasicFrameTemplateWithInset")
    frame:SetSize(FRAME_W, FRAME_H)
    frame:SetToplevel(true)
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", function(self)
        if not ns.db.ui.locked then self:StartMoving() end
    end)
    frame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        SavePosition()
    end)

    local u = ns.db.ui
    if u.point then
        frame:SetPoint(u.point, UIParent, u.relPoint or u.point, u.x or 0, u.y or 0)
    else
        frame:SetPoint("CENTER")
    end

    if frame.SetTitle then
        frame:SetTitle("Gold WQ Planner")
    elseif frame.TitleText then
        frame.TitleText:SetText("Gold WQ Planner")
    end
    skin("frame", frame)
    -- opaque backing so the game world / nameplates don't show through
    frame.solidBg = frame:CreateTexture(nil, "BACKGROUND", nil, 7)
    -- start below the title bar so the template's title art stays visible
    frame.solidBg:SetPoint("TOPLEFT", frame, "TOPLEFT", 4, -24)
    frame.solidBg:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -4, 4)
    frame.solidBg:SetColorTexture(0.06, 0.06, 0.08, 0.96)
    if frame.CloseButton then skin("close", frame.CloseButton) end

    -- reset countdown, left side of the title bar; ticks only while open
    local resetText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    resetText:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -5)
    resetText:SetTextColor(0.6, 0.8, 1)
    local function UpdateReset() resetText:SetText(ns.ResetText() or "") end
    local resetTicker
    frame:SetScript("OnShow", function()
        UpdateReset()
        if not resetTicker and C_Timer and C_Timer.NewTicker then
            resetTicker = C_Timer.NewTicker(30, UpdateReset)
        end
        UI.Refresh()
    end)
    frame:SetScript("OnHide", function()
        if resetTicker then resetTicker:Cancel(); resetTicker = nil end
    end)

    -- lock toggle (top right, under the title bar)
    local lock = CreateFrame("Button", nil, frame)
    lock:SetSize(24, 24)
    lock:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -14, -29)
    lock:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    lock:SetScript("OnClick", ToggleLock)
    lock:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine(ns.db.ui.locked and "Locked" or "Unlocked")
        GameTooltip:AddLine("Locked: Esc doesn't close the window, it can't be dragged, and it reopens after /reload or login.",
            1, 1, 1, true)
        GameTooltip:AddLine("Click to toggle.", 0.7, 0.7, 0.7)
        GameTooltip:Show()
    end)
    lock:SetScript("OnLeave", function() GameTooltip:Hide() end)
    frame.lockButton = lock

    -- scan button
    local scan = skin("button", CreateFrame("Button", nil, frame, "UIPanelButtonTemplate"))
    scan:SetSize(90, 22)
    scan:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -42, -30)
    scan:SetText("Scan now")
    scan:SetScript("OnClick", function(self)
        if ns.Scanner then ns.Scanner.Scan("manual", true) end
        -- brief cooldown so repeated clicks don't stack scans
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
    ApplyLock()

    -- pause toggle ("not in the mood"), between the tabs (end at 390) and
    -- the mode toggle (starts at 458)
    local pause = skin("button", CreateFrame("Button", nil, frame, "UIPanelButtonTemplate"))
    pause:SetSize(60, 22)
    pause:SetPoint("TOPLEFT", frame, "TOPLEFT", 394, -30)
    pause:SetScript("OnClick", function() ns.SetPaused(not ns.IsPaused()) end)
    pause:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:AddLine(ns.IsPaused() and "Paused" or "Pause")
        GameTooltip:AddLine("Not in the mood for gold WQs: no login reminder, expiry warnings, switch alerts or timer window. "
            .. "Scanning and timing keep going. Click again (or /goldwq pause) to resume.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    pause:SetScript("OnLeave", function() GameTooltip:Hide() end)
    frame.pauseButton = pause
    UI.UpdatePause()

    -- display mode toggle, left of "Scan now" (x 458..582; tabs end at 390)
    local modes = CreateModeToggle(frame, "full")
    modes:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -138, -32)

    -- tabs
    for i, name in ipairs(TAB_NAMES) do
        local b = skin("tab", CreateFrame("Button", nil, frame, "UIPanelButtonTemplate"))
        b:SetSize(90, 22)
        b:SetPoint("TOPLEFT", frame, "TOPLEFT", 14 + (i - 1) * 94, -30)
        b:SetText(name)
        b:SetScript("OnClick", function() SelectTab(i) end)
        b.underline = b:CreateTexture(nil, "OVERLAY")
        b.underline:SetColorTexture(1, 0.82, 0, 1)
        b.underline:SetHeight(2)
        b.underline:SetPoint("BOTTOMLEFT", b, "BOTTOMLEFT", 4, 2)
        b.underline:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -4, 2)
        b.underline:Hide()
        tabButtons[i] = b
    end

    -- panels
    local builders = { BuildPlanPanel, BuildQuestsPanel, BuildAltsPanel, BuildOptionsPanel }
    for i, build in ipairs(builders) do
        local p = build(frame)
        p:SetPoint("TOPLEFT", frame, "TOPLEFT", 16, -60)
        p:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -16, 14)
        p:Hide()
        panels[i] = p
    end

    frame:Hide()
    SelectTab(ns.db.ui.tab or 1)
    return frame
end

-- Route buttons (Plan tab, Mini) say whether a route is running.
local routeButtons = {}
function UI.AddRouteButton(b) routeButtons[#routeButtons + 1] = b; UI.UpdateRoute() end
function UI.UpdateRoute()
    local on = ns.Route and ns.Route.IsActive()
    for _, b in ipairs(routeButtons) do
        b:SetText(on and "|cff66dd66Route on|r" or "Route")
    end
end

-- Pause button text and the window title follow the paused setting.
function UI.UpdatePause()
    if not frame then return end
    local paused = ns.IsPaused and ns.IsPaused()
    if frame.pauseButton then
        frame.pauseButton:SetText(paused and "|cffff5050Paused|r" or "Pause")
    end
    local title = paused and "Gold WQ Planner (paused)" or "Gold WQ Planner"
    if frame.SetTitle then frame:SetTitle(title) elseif frame.TitleText then frame.TitleText:SetText(title) end
end

function UI.Refresh()
    if not (frame and frame:IsShown()) then return end
    UI.UpdatePause()
    if InCombatLockdown() then
        dirty = true
        return
    end
    dirty = false
    local p = panels[currentTab]
    if p and p.Refresh then p:Refresh() end
end

function UI.Toggle()
    if InCombatLockdown() then
        ns.print("The window is unavailable during combat.")
        return
    end
    if not ns.db then return end
    local mode = UI.GetMode()
    -- Micro mode with a quick look open: close the quick look, keep the bar
    if mode == "micro" and ns.Modes
        and ((frame and frame:IsShown()) or ns.Modes.IsShown("mini")) then
        UI.HideFull()
        ns.Modes.HideAll("micro")
        ns.Modes.Show("micro")
        return
    end
    if mode ~= "full" and ns.Modes then
        if frame and frame:IsShown() then frame:Hide() end
        ns.Modes.Toggle(mode)
        return
    end
    CreateMainFrame()
    if frame:IsShown() then
        frame:Hide()
    else
        if ns.Modes then ns.Modes.HideAll() end
        frame:Show()
    end
end

function UI.HideFull()
    if frame and frame:IsShown() then frame:Hide() end
end

-- Switch the display mode: hides the current frame, shows the new one.
function UI.SetMode(mode)
    if not (ns.db and ns.db.ui and ns.Modes) then return end
    if mode ~= "full" and mode ~= "mini" and mode ~= "micro" then return end
    if InCombatLockdown() then
        ns.print("Can't switch the display mode during combat.")
        return
    end
    ns.db.ui.mode = mode
    if mode ~= "full" then UI.HideFull() end
    ns.Modes.HideAll(mode)
    if mode == "full" then
        CreateMainFrame()
        frame:Show()
    else
        ns.Modes.Show(mode)
    end
    UpdateModeToggles()
end

-- Shift-click on the Micro bar: open Full or Mini for a quick look without
-- changing the mode; the bar stays. Closing the window leaves the bar.
function UI.QuickLook(mode)
    if not (ns.db and ns.Modes) then return end
    if InCombatLockdown() then
        ns.print("The window is unavailable during combat.")
        return
    end
    -- the same Shift-click again closes it (a toggle)
    if mode == "full" and frame and frame:IsShown() then frame:Hide(); return end
    if mode == "mini" and ns.Modes.IsShown("mini") then ns.Modes.HideAll("micro"); return end
    if mode == "full" then
        if ns.Modes.IsShown("mini") then ns.Modes.HideAll("micro") end
        CreateMainFrame()
        frame:Show()
    elseif mode == "mini" then
        UI.HideFull()
        ns.Modes.Show("mini")
    end
end
-- After /goldwq reset wiped the saved data: back to Full, unlocked, toggles
-- and lock icons matching the fresh settings.
function UI.ResetState()
    if ns.Modes then ns.Modes.HideAll() end
    UpdateModeToggles()
    ApplyLock()
end

ns.UIH.ToggleLock = ToggleLock
ns.UIH.CreateModeToggle = CreateModeToggle
ns.UIH.ICON_LOCKED = ICON_LOCKED
ns.UIH.ICON_UNLOCKED = ICON_UNLOCKED

ns:RegisterCallback("DATA_UPDATED", UI.Refresh)

local regen = CreateFrame("Frame")
regen:RegisterEvent("PLAYER_REGEN_ENABLED")
regen:SetScript("OnEvent", function()
    if dirty then UI.Refresh() end
end)

---------------------------------------------------------------------------
-- Blizzard settings entry + LibDataBroker launcher
---------------------------------------------------------------------------
local function SetupSettingsPanel()
    if not (Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory) then return end
    local panel = CreateFrame("Frame")
    panel.name = "Gold WQ Planner"
    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText("Gold WQ Planner")
    local btn = skin("button", CreateFrame("Button", nil, panel, "UIPanelButtonTemplate"))
    btn:SetSize(200, 26)
    btn:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -16)
    btn:SetText("Open Gold WQ Planner")
    btn:SetScript("OnClick", function()
        if InCombatLockdown() then return end
        pcall(function() if SettingsPanel then HideUIPanel(SettingsPanel) end end)
        UI.Toggle()
    end)
    local category = Settings.RegisterCanvasLayoutCategory(panel, "Gold WQ Planner")
    Settings.RegisterAddOnCategory(category)
end

local function SetupLDB()
    local LS = _G.LibStub
    if not LS then return end
    local ldb = LS("LibDataBroker-1.1", true)
    if not ldb then return end
    ldb:NewDataObject("GoldWQPlanner", {
        type = "launcher",
        text = "Gold WQ",
        icon = "Interface\\Icons\\INV_Misc_Coin_02",
        OnClick = function() UI.Toggle() end,
        OnTooltipShow = function(tt)
            tt:AddLine("Gold WQ Planner")
            local plan = ns.GetPlan()
            local u = plan.urgent
            if u and #u.steps > 0 then
                tt:AddDoubleLine("Step 0 - Urgent", ns.Planner.GoldText(u.gold or 0) .. "  " ..
                    MinText(u.minutes), 1, 0.31, 0.31, 1, 0.31, 0.31)
            end
            for i = 1, math.min(5, #plan.steps) do
                local s = plan.steps[i]
                tt:AddDoubleLine(s.charName, ns.Planner.GoldText(s.gold) .. "  " ..
                    MinText(s.minutes))
            end
            local nl = ns.NextLoginText(plan)
            if nl then tt:AddLine(nl, 1, 1, 1) end
            local reset = ns.ResetText()
            if reset then tt:AddLine(reset, 0.6, 0.8, 1) end
            tt:AddLine("Click to open.", 0.7, 0.7, 0.7)
        end,
    })
end

ns:RegisterCallback("LOGIN", function()
    pcall(SetupSettingsPanel)
    pcall(SetupLDB)
    -- a window that was open at logout / reload opens again: Full and Mini
    -- only when locked, the Micro bar (a HUD) regardless of the lock
    local u = ns.db and ns.db.ui
    -- the Micro bar has its own flag (a quick look at Full/Mini doesn't
    -- change it)
    if u and u.microOpen and UI.GetMode() == "micro" and ns.Modes then
        ns.Modes.Show("micro")
    end
    if u and u.open then
        local mode = UI.GetMode()
        if mode == "micro" then
            -- handled above
        elseif u.locked then
            -- the windows are plain (unprotected) frames, so they can open in
            -- combat; their content refreshes when combat ends (UI.Refresh)
            if mode == "mini" and ns.Modes then
                ns.Modes.Show("mini")
            elseif mode == "full" then
                CreateMainFrame()
                frame:Show()
            end
        end
    end
end)

-- remember whether the window was open (checked at logout, not on hide:
-- logging out hides everything)
local logout = CreateFrame("Frame")
logout:RegisterEvent("PLAYER_LOGOUT")
logout:SetScript("OnEvent", function()
    if ns.db and ns.db.ui then
        local mode = UI.GetMode()
        local shown
        if mode == "full" then
            shown = frame and frame:IsShown()
        elseif mode == "mini" then
            shown = ns.Modes and ns.Modes.IsShown("mini")
        end
        ns.db.ui.open = shown and true or nil
        ns.db.ui.microOpen = (ns.Modes and ns.Modes.IsShown("micro")) and true or nil
    end
end)
