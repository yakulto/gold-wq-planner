-- ElvUI.lua
-- Optional ElvUI integration: skins our widgets and registers a "Gold WQ" DataText.
-- Everything is wrapped in pcall so ElvUI API changes can never break the addon.
local ADDON, ns = ...

local E, S, DT

local function Init()
    if E then return true end
    local ok = pcall(function()
        local ElvUI = _G.ElvUI
        if type(ElvUI) ~= "table" then error("no ElvUI") end
        E = unpack(ElvUI)
        if not E then error("no engine") end
        S = E:GetModule("Skins", true)
        DT = E:GetModule("DataTexts", true)
    end)
    if not ok then E, S, DT = nil, nil, nil end
    return E ~= nil
end

---------------------------------------------------------------------------
-- Skinning (called from UI.lua via ns.Skin)
---------------------------------------------------------------------------
function ns.Skin(kind, widget)
    if not (Init() and S and widget) then return end
    pcall(function()
        if kind == "frame" then
            S:HandleFrame(widget, true)
            if widget.Inset and widget.Inset.StripTextures then widget.Inset:StripTextures() end
        elseif kind == "close" then
            S:HandleCloseButton(widget)
        elseif kind == "button" or kind == "tab" then
            S:HandleButton(widget)
        elseif kind == "scroll" then
            S:HandleScrollBar(widget.ScrollBar or widget)
        elseif kind == "check" then
            S:HandleCheckBox(widget)
        elseif kind == "edit" then
            S:HandleEditBox(widget)
        end
    end)
end

---------------------------------------------------------------------------
-- DataText
---------------------------------------------------------------------------
local panels = {}

-- ElvUI reuses its slot frames: once the user assigns another DataText to a
-- slot, or none, forget it. A panel's .name is the assigned DataText (nil =
-- none, or an ElvUI that doesn't set it: panels[panel] is what it was when
-- the slot was ours, or true if it wasn't set).
local function StillOurs(panel)
    local name = panel.name
    if name == nil then return panels[panel] == true end
    return name == "Gold WQ"
end

local function UpdatePanel(panel)
    if not (panel and panel.text and ns.db and ns.charKey) then return end
    if not StillOurs(panel) then panels[panel] = nil; return end
    if panel.name then panels[panel] = panel.name end
    local gold = ns.Planner.Remaining(ns.db, ns.now(), ns.charKey)
    panel.text:SetFormattedText("WQ: %s", ns.Planner.GoldText(gold))
end

local function OnEvent(self)
    panels[self] = self.name or true
    UpdatePanel(self)
end

local function OnClick()
    if ns.UI then ns.UI.Toggle() end
end

local function OnEnter(self)
    pcall(function()
        if DT.SetupTooltip then DT:SetupTooltip(self) end
        local tt = DT.tooltip
        tt:ClearLines()
        tt:AddLine("Gold WQ Planner")
        local plan = ns.GetPlan()
        local u = plan.urgent
        if u and #u.steps > 0 then
            tt:AddDoubleLine("Step 0 - Urgent", ns.Planner.GoldText(u.gold or 0) .. "  ~" ..
                ns.Planner.FormatMinutes(u.minutes or 0), 1, 0.31, 0.31, 1, 0.31, 0.31)
        end
        if #plan.steps == 0 and not (u and #u.steps > 0) then
            tt:AddLine("Nothing planned.", 0.7, 0.7, 0.7)
        end
        for i = 1, math.min(5, #plan.steps) do
            local s = plan.steps[i]
            tt:AddDoubleLine(s.charName, ns.Planner.GoldText(s.gold) .. "  ~" ..
                ns.Planner.FormatMinutes(s.minutes), 1, 1, 1, 1, 0.82, 0)
        end
        tt:AddLine(" ")
        local nl = ns.NextLoginText and ns.NextLoginText(plan)
        if nl then tt:AddLine(nl, 1, 1, 1) end
        local reset = ns.ResetText and ns.ResetText()
        if reset then tt:AddLine(reset, 0.6, 0.8, 1) end
        tt:AddLine("Click to open the planner.", 0.7, 0.7, 0.7)
        tt:Show()
    end)
end

local function OnLeave()
    pcall(function() if DT.tooltip then DT.tooltip:Hide() end end)
end

local function RegisterDataText()
    if not (Init() and DT and DT.RegisterDatatext) then return end
    local function register(category)
        DT:RegisterDatatext("Gold WQ", category, { "PLAYER_ENTERING_WORLD" },
            OnEvent, nil, OnClick, OnEnter, OnLeave, "Gold WQ")
    end
    if not pcall(register, "Gold WQ Planner") then pcall(register, nil) end
end

-- ElvUI loads before us (OptionalDeps) and builds its panels at its own
-- PLAYER_LOGIN, so register now, at file load time.
pcall(RegisterDataText)

ns:RegisterCallback("DATA_UPDATED", function()
    for panel in pairs(panels) do UpdatePanel(panel) end
end)
