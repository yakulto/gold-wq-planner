-- Budget.lua
-- "How much time do you have today?" On the first login after the daily
-- reset (Options: askBudget; not while paused) a small window offers 30m /
-- 1h / 2h / 3h, Until <clock time>, No limit and Same as yesterday. Every
-- choice is stored as an end time (Planner.SetToday), so the plan counts
-- down as you play. The Plan tab's Time button and /goldwq time open it.
local ADDON, ns = ...
local Budget = {}
ns.Budget = Budget

local NAME = "GoldWQPlannerBudgetFrame"
local PROMPT_DELAY = 25 -- after login (the urgent-quest reminder comes at 20)
local win
local dismissed = false -- closed without a choice: don't ask again this session
local waitCombat = false -- the prompt waits for combat to end

local function Clock(ts)
    return (date or os.date)("%H:%M", ts)
end

local function ResetAt(now)
    return now + ns.api.GetSecondsUntilDailyReset()
end

local function Apply(choice)
    local now = ns.now()
    local t = ns.Planner.SetToday(ns.db, now, ResetAt(now), choice)
    if not t then return end
    if t.none then
        ns.print("Today: no time limit.")
    else
        ns.print(string.format("Today: until %s (%s). The plan counts down from here.", Clock(t.untilAt),
            ns.Planner.FormatMinutes((t.untilAt - now) / 60)))
    end
    if win then win:Hide() end
    dismissed = true
    ns.planDirty = true
    ns:Fire("DATA_UPDATED")
end

-- "Same as yesterday": the same length from now, the same clock time, or
-- no limit. nil when there's nothing to repeat (or the clock time is past).
local function LastChoice(now)
    local last = ns.db and ns.db.todayLast
    if type(last) ~= "table" then return nil end
    if last.kind == "none" then return { kind = "none" }, "no limit" end
    if last.kind == "mins" and (last.mins or 0) > 0 then
        return { kind = "mins", mins = last.mins }, ns.Planner.FormatMinutes(last.mins)
    end
    if last.kind == "until" and type(last.clock) == "table" then
        local at = ns.Planner.ClockTarget(now, last.clock.h, last.clock.m)  -- 24h clock: not ambiguous
        if at then
            return { kind = "until", at = at, clock = last.clock },
                string.format("until %02d:%02d", last.clock.h, last.clock.m)
        end
    end
    return nil
end

local function SetUntil(text)
    local h, m, ambiguous = ns.Planner.ParseClock(text)
    if not h then
        ns.print("Type a time like 22:30, 2230 or 10:30pm.")
        return
    end
    local at = ns.Planner.ClockTarget(ns.now(), h, m, nil, nil, ambiguous)
    if not at then
        ns.print(string.format("%02d:%02d has already passed (pick a time within the next 12 hours).", h, m))
        return
    end
    local t = (date or os.date)("*t", at)
    h, m = t.hour, t.min -- the half of the day actually picked
    Apply({ kind = "until", at = at, clock = { h = h, m = m } })
end

local function Window()
    if win then return win end
    local skin = ns.UIH and ns.UIH.skin or function(_, f) return f end
    win = CreateFrame("Frame", NAME, UIParent, "BasicFrameTemplateWithInset")
    tinsert(UISpecialFrames, NAME)
    win:SetSize(300, 176)
    win:SetPoint("CENTER", UIParent, "CENTER", 0, 120)
    win:SetFrameStrata("DIALOG")
    win:SetClampedToScreen(true)
    win:SetMovable(true)
    win:EnableMouse(true)
    win:RegisterForDrag("LeftButton")
    win:SetScript("OnDragStart", win.StartMoving)
    win:SetScript("OnDragStop", win.StopMovingOrSizing)
    skin("frame", win)
    if win.CloseButton then skin("close", win.CloseButton) end
    -- closing it any way (X, Esc, Later) counts as "not now" for the session
    win:SetScript("OnHide", function() dismissed = true end)
    local title = "Gold WQ: time for gold quests today?"
    if win.SetTitle then win:SetTitle(title) elseif win.TitleText then win.TitleText:SetText(title) end

    win.info = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    win.info:SetPoint("TOPLEFT", win, "TOPLEFT", 12, -30)
    win.info:SetPoint("RIGHT", win, "RIGHT", -12, 0)
    win.info:SetJustifyH("LEFT")

    local function button(text, w, x, y, onClick)
        local b = skin("button", CreateFrame("Button", nil, win, "UIPanelButtonTemplate"))
        b:SetSize(w, 22)
        b:SetPoint("TOPLEFT", win, "TOPLEFT", x, y)
        b:SetText(text)
        b:SetScript("OnClick", onClick)
        return b
    end
    -- row 1: quick lengths
    local quick = { { "30m", 30 }, { "1h", 60 }, { "2h", 120 }, { "3h", 180 } }
    for i, q in ipairs(quick) do
        button(q[1], 64, 12 + (i - 1) * 70, -50, function() Apply({ kind = "mins", mins = q[2] }) end)
    end
    -- row 2: until a clock time
    local label = win:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    label:SetPoint("TOPLEFT", win, "TOPLEFT", 14, -86)
    label:SetText("Until")
    local eb = skin("edit", CreateFrame("EditBox", nil, win, "InputBoxTemplate"))
    eb:SetSize(70, 20)
    eb:SetPoint("TOPLEFT", win, "TOPLEFT", 58, -82)
    eb:SetAutoFocus(false)
    eb:SetMaxLetters(8)
    eb:SetScript("OnEnterPressed", function(self) SetUntil(self:GetText()); self:ClearFocus() end)
    eb:SetScript("OnEscapePressed", function(self) self:ClearFocus(); win:Hide() end)
    win.untilBox = eb
    button("Set", 50, 136, -81, function() SetUntil(eb:GetText()); eb:ClearFocus() end)
    win.noLimit = button("No limit", 84, 194, -81, function() Apply({ kind = "none" }) end)
    -- row 3: same as yesterday / later
    win.same = button("Same as yesterday", 186, 12, -114, function()
        local c = LastChoice(ns.now())
        if c then Apply(c) end
    end)
    button("Later", 84, 204, -114, function() dismissed = true; win:Hide() end)

    win.ask = skin("check", CreateFrame("CheckButton", nil, win, "UICheckButtonTemplate"))
    win.ask:SetSize(20, 20)
    win.ask:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", 10, 8)
    win.ask:SetScript("OnClick", function(self)
        ns.db.settings.askBudget = self:GetChecked() and true or false
        ns:Fire("DATA_UPDATED")
    end)
    local askText = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    askText:SetPoint("LEFT", win.ask, "RIGHT", 2, 0)
    askText:SetText("Ask at the first login each day")
    win:Hide()
    return win
end

function Budget.Show()
    if not ns.db then return end
    local w = Window()
    local now = ns.now()
    local t = ns.Planner.TodayValid(ns.db, now)
    if t and t.none then
        w.info:SetText("Now: no limit today.")
    elseif t and t.untilAt then
        local left = (t.untilAt - now) / 60
        w.info:SetText(left > 0 and string.format("Now: until %s (%s left).", Clock(t.untilAt),
            ns.Planner.FormatMinutes(left)) or string.format("Now: time's up (was until %s).", Clock(t.untilAt)))
    else
        local fixed = ns.Planner.GetSettings(ns.db).dailyBudgetMinutes or 0
        w.info:SetText(fixed > 0 and string.format("Now: your fixed %s budget (Options).",
            ns.Planner.FormatMinutes(fixed)) or "Pick one; the plan counts down as you play.")
    end
    local _, sameText = LastChoice(now)
    if sameText then
        w.same:SetText("Same as yesterday (" .. sameText .. ")")
        w.same:Enable()
    else
        w.same:SetText("Same as yesterday")
        w.same:Disable()
    end
    w.ask:SetChecked(ns.Planner.GetSettings(ns.db).askBudget ~= false)
    w.untilBox:SetText("")
    w:Show()
end

function Budget.Toggle()
    if win and win:IsShown() then win:Hide() else Budget.Show() end
end

-- Short label for buttons / headers: "1h 20m left", "no limit", "time's up",
-- or nil when no time is set for today.
function Budget.Label(now)
    if not ns.db then return nil end
    local info = select(2, ns.Planner.BudgetNow(ns.db, ns.Planner.GetSettings(ns.db), now or ns.now()))
    if info.source ~= "today" then return nil end
    if info.none then return "no limit" end
    if info.timeUp then return "time's up" end
    return ns.Planner.FormatMinutes(info.left) .. " left"
end

local function MaybePrompt()
    if dismissed or not ns.db then return end
    local s = ns.Planner.GetSettings(ns.db)
    if not s.askBudget or s.paused then return end
    if ns.Planner.TodayValid(ns.db, ns.now()) then return end
    if win and win:IsShown() then return end
    if InCombatLockdown and InCombatLockdown() then
        if not waitCombat then
            waitCombat = true
            local f = CreateFrame("Frame")
            f:RegisterEvent("PLAYER_REGEN_ENABLED")
            f:SetScript("OnEvent", function(self)
                self:UnregisterAllEvents()
                waitCombat = false
                if C_Timer and C_Timer.After then C_Timer.After(2, MaybePrompt) else MaybePrompt() end
            end)
        end
        return
    end
    Budget.Show()
end

ns:RegisterCallback("LOGIN", function()
    -- yesterday's choice: drop it now, so the ticker doesn't ask a second time
    if ns.db and type(ns.db.today) == "table" and not ns.Planner.TodayValid(ns.db, ns.now()) then
        ns.db.today = nil
    end
    if not (C_Timer and C_Timer.After) then return end
    C_Timer.After(PROMPT_DELAY, MaybePrompt)
    if C_Timer.NewTicker then
        local lastLeft, lastUntil
        C_Timer.NewTicker(60, function()
            if not ns.db then return end
            local now = ns.now()
            local t = ns.db.today
            -- it lapsed while online (daily reset): ask for the new day
            if type(t) == "table" and not ns.Planner.TodayValid(ns.db, now) then
                ns.db.today = nil
                ns.planDirty = true
                ns:Fire("DATA_UPDATED")
                dismissed = false -- a new day: ask again
                MaybePrompt()
                return
            end
            -- counting down: rebuild each minute so the plan and labels follow
            t = ns.Planner.TodayValid(ns.db, now)
            if t and t.untilAt then
                if t.untilAt ~= lastUntil then lastUntil, lastLeft = t.untilAt, nil end
                -- whole minutes left, rounded up: 0 only once it's really up
                local left = math.ceil((t.untilAt - now) / 60)
                -- once per minute while counting, once more at zero, then quiet
                if left ~= lastLeft and not (lastLeft and lastLeft <= 0 and left <= 0) then
                    if left <= 0 and lastLeft and lastLeft > 0
                        and not ns.Planner.GetSettings(ns.db).paused then
                        ns.print("Time's up for today. Remaining quests are marked later (Time button or /goldwq time for more).")
                    end
                    lastLeft = left
                    ns.planDirty = true
                    ns:Fire("DATA_UPDATED")
                end
            else
                lastLeft, lastUntil = nil, nil
            end
        end)
    end
end)
