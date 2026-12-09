-- DebugLog.lua
-- A small persistent debug log (GoldWQPlannerDB.debugLog, last MAX_LINES
-- lines) plus a window to copy it from: /goldwq log.
-- The log also lands in WTF\Account\<account>\SavedVariables\GoldWQPlanner.lua
-- after /reload or logout.
local ADDON, ns = ...

local MAX_LINES = 500
local early = {} -- lines logged before the DB is loaded

local function Store()
    local db = ns.db
    if not db then return early end
    if type(db.debugLog) ~= "table" then db.debugLog = {} end
    return db.debugLog
end

local function Trim(t)
    local extra = #t - MAX_LINES
    if extra > 0 then
        for _ = 1, extra do table.remove(t, 1) end
    end
end

-- ns.Log(fmt, ...) : one timestamped line (string.format style).
function ns.Log(fmt, ...)
    local ok, msg = pcall(string.format, tostring(fmt), ...)
    if not ok then msg = tostring(fmt) end
    local stamp = date and date("%m-%d %H:%M:%S") or "?"
    local t = Store()
    t[#t + 1] = stamp .. "  " .. msg
    Trim(t)
end

ns:RegisterCallback("DB_READY", function()
    local t = Store()
    for _, line in ipairs(early) do t[#t + 1] = line end
    early = {}
    Trim(t)
end)

-- Header with the context needed to read a log.
local function Header()
    local version = (C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON, "Version")) or "?"
    local build, _, _, iface = "?", nil, nil, "?"
    if GetBuildInfo then build, _, _, iface = GetBuildInfo() end
    local c = ns.charKey and ns.db and ns.db.chars and ns.db.chars[ns.charKey]
    local lines = {
        string.format("GoldWQPlanner %s | client %s (interface %s) | %s",
            tostring(version), tostring(build), tostring(iface), date and date("%Y-%m-%d %H:%M") or "?"),
        string.format("character %s | level %s/%s | wqUnlocked=%s scanEmpty=%s",
            tostring(ns.charKey), tostring(c and c.level), tostring(c and c.maxLevel),
            tostring(c and c.wqUnlocked), tostring(c and c.scanEmpty)),
    }
    if ns.db then
        local nq, nsa, nalts = 0, 0, 0
        for _, q in pairs(ns.db.quests or {}) do
            nq = nq + 1
            if q.special then nsa = nsa + 1 end
        end
        for _ in pairs(ns.db.chars or {}) do nalts = nalts + 1 end
        lines[#lines + 1] = string.format("stored: %d quests (%d Special Assignments), %d characters", nq, nsa, nalts)
    end
    return table.concat(lines, "\n")
end

---------------------------------------------------------------------------
-- Logs every widget in a UI widget set and whatever text the client gives
-- for it, trying each C_UIWidgetManager.Get*VisualizationInfo getter.
---------------------------------------------------------------------------
function ns.DumpWidgetSet(label, setID)
    local W = C_UIWidgetManager
    if not (W and W.GetAllWidgetsBySetID) then
        ns.Log("    %s %s: no widget API", tostring(label), tostring(setID))
        return
    end
    local ok, widgets = pcall(W.GetAllWidgetsBySetID, setID)
    if not ok or type(widgets) ~= "table" or #widgets == 0 then
        ns.Log("    %s %s: no widgets", tostring(label), tostring(setID))
        return
    end
    local getters = {}
    for name, fn in pairs(W) do
        if type(fn) == "function" and name:find("^Get") and name:find("VisualizationInfo$") then
            getters[#getters + 1] = name
        end
    end
    table.sort(getters)
    for _, w in ipairs(widgets) do
        local id = w.widgetID
        ns.Log("    %s %s: widget %s type %s", tostring(label), tostring(setID), tostring(id), tostring(w.widgetType))
        for _, name in ipairs(getters) do
            local gok, v = pcall(W[name], id)
            if gok and type(v) == "table" then
                local parts = {}
                for k, val in pairs(v) do
                    if type(val) ~= "table" and type(val) ~= "function" then
                        parts[#parts + 1] = tostring(k) .. "=" .. tostring(val)
                    end
                end
                table.sort(parts)
                ns.Log("      %s: %s", name, table.concat(parts, " "))
            end
        end
    end
end

---------------------------------------------------------------------------
-- Copy window
---------------------------------------------------------------------------
local win

local function Skin(kind, w)
    if ns.Skin then pcall(ns.Skin, kind, w) end
    return w
end

local function CreateWindow()
    if win then return win end
    win = CreateFrame("Frame", "GoldWQPlannerLogFrame", UIParent, "BasicFrameTemplateWithInset")
    tinsert(UISpecialFrames, "GoldWQPlannerLogFrame")
    win:SetSize(640, 420)
    win:SetPoint("CENTER")
    win:SetFrameStrata("DIALOG")
    win:SetClampedToScreen(true)
    win:SetMovable(true)
    win:EnableMouse(true)
    win:RegisterForDrag("LeftButton")
    win:SetScript("OnDragStart", win.StartMoving)
    win:SetScript("OnDragStop", win.StopMovingOrSizing)
    if win.SetTitle then
        win:SetTitle("Gold WQ Planner - debug log")
    elseif win.TitleText then
        win.TitleText:SetText("Gold WQ Planner - debug log")
    end
    Skin("frame", win)
    if win.CloseButton then Skin("close", win.CloseButton) end

    local hint = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    hint:SetPoint("TOPLEFT", win, "TOPLEFT", 12, -30)
    hint:SetText("Click in the box, press Ctrl+A then Ctrl+C, and paste it to Claude.")

    local scroll = CreateFrame("ScrollFrame", nil, win, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", win, "TOPLEFT", 12, -48)
    scroll:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -32, 40)
    Skin("scroll", scroll)

    local edit = CreateFrame("EditBox", nil, scroll)
    edit:SetMultiLine(true)
    edit:SetAutoFocus(false)
    edit:SetFontObject(ChatFontNormal)
    edit:SetWidth(580)
    edit:SetScript("OnEscapePressed", function() win:Hide() end)
    -- read-only: restore the text if the user types into it
    edit:SetScript("OnTextChanged", function(self, userInput)
        if userInput and win.text then self:SetText(win.text) end
    end)
    scroll:SetScrollChild(edit)
    win.edit = edit

    local function button(text, x, onClick)
        local b = Skin("button", CreateFrame("Button", nil, win, "UIPanelButtonTemplate"))
        b:SetSize(110, 22)
        b:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", x, 10)
        b:SetText(text)
        b:SetScript("OnClick", onClick)
        return b
    end
    button("Select all", 12, function()
        win.edit:SetFocus()
        win.edit:HighlightText()
    end)
    button("Run debug scan", 128, function()
        if ns.Scanner and ns.Scanner.Debug then ns.Scanner.Debug() end
        ns.ShowLog()
    end)
    button("Clear log", 244, function()
        if ns.db then ns.db.debugLog = {} end
        ns.ShowLog()
    end)
    return win
end

function ns.ShowLog()
    if InCombatLockdown() then
        ns.print("The log window opens after combat.")
        return
    end
    local w = CreateWindow()
    local lines = Store()
    w.text = Header() .. "\n----\n" .. (#lines > 0 and table.concat(lines, "\n") or "(log is empty)")
    w.edit:SetText(w.text)
    w:Show()
    w.edit:SetFocus()
    w.edit:HighlightText()
end
