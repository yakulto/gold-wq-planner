-- Route.lua
-- Waypoints for this character's quests up to the next switch (Plan "Route"
-- button, Mini "Route", /goldwq route). With TomTom: one numbered waypoint per
-- quest and the arrow on the first; without it, the game's own map pin on
-- the next quest. Follows the plan: a turn-in moves the route on, and it
-- clears itself when the switch alert takes over (or nothing is left).
-- Only waypoints this addon added are ever removed.
local ADDON, ns = ...
local Route = {}
ns.Route = Route

local active = false
local uids = {}      -- TomTom waypoints we added (route or zone row)
local ourPin        -- { mapID, x, y } of the game's user waypoint we set
local lastKey        -- quest set the waypoints were made for

local function TomTom()
    local TT = _G.TomTom
    return (TT and TT.AddWaypoint) and TT or nil
end

-- Is the game's user waypoint the one we set? nil = there's no pin.
local function PinIsOurs()
    if not (C_Map and C_Map.GetUserWaypoint) then return nil end
    local ok, mine = pcall(function()
        local p = C_Map.GetUserWaypoint()
        if not p then return nil end
        if not ourPin or p.uiMapID ~= ourPin.mapID or not p.position then return false end
        local x, y = p.position:GetXY()
        return math.abs(x - ourPin.x) < 0.001 and math.abs(y - ourPin.y) < 0.001
    end)
    if not ok then return nil end
    return mine
end

local function ClearOwn()
    local TT = _G.TomTom
    if TT and TT.RemoveWaypoint then
        for _, uid in ipairs(uids) do pcall(TT.RemoveWaypoint, TT, uid) end
    end
    uids = {}
    -- the game's pin: only if it's still the one we set
    if ourPin and PinIsOurs() and C_Map.ClearUserWaypoint then pcall(C_Map.ClearUserWaypoint) end
    ourPin = nil
end

-- The game's single map pin (+ super-tracking). true if it was set.
function Route.SetPin(q)
    if not (q and q.mapID and q.x and q.y) then return false end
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
    return ok
end

-- Replaces our waypoints with these quests (in order). Returns how many
-- were set, whether TomTom was used, how many quests had a position, and
-- the first of those. keepPin: don't replace a map pin the player set
-- themselves (automatic updates; a click may replace it).
function Route.SetWaypoints(quests, keepPin)
    local foreignPin = keepPin and not TomTom() and PinIsOurs() == false
    ClearOwn()
    local list = {}
    for _, q in ipairs(quests or {}) do
        if q.mapID and q.x and q.y then list[#list + 1] = q end
    end
    if #list == 0 then return 0, false, 0 end
    local TT = TomTom()
    if TT then
        for i, q in ipairs(list) do
            local ok, uid = pcall(TT.AddWaypoint, TT, q.mapID, q.x, q.y, {
                title = string.format("%d. %s", i, tostring(q.title)),
                persistent = false, minimap = true, world = true, crazy = (i == 1),
            })
            if ok and uid then uids[#uids + 1] = uid end
        end
        -- point the arrow at the first stop, not the nearest one
        if uids[1] and TT.SetCrazyArrow then
            pcall(TT.SetCrazyArrow, TT, uids[1], 15, string.format("1. %s", tostring(list[1].title)))
        end
        return #uids, true, #list, list[1]
    end
    if foreignPin then return 0, false, #list, list[1] end
    if Route.SetPin(list[1]) then
        ourPin = { mapID = list[1].mapID, x = list[1].x, y = list[1].y }
        return 1, false, #list, list[1]
    end
    return 0, false, #list, list[1]
end

-- Start the first zone at the quest nearest to the player (when they're on
-- that zone's map); the plan's walking order otherwise. Quests about to expire
-- still come first, and Special Assignments (which the others unlock) last.
local HURRY = 3600
local function FromPlayer(quests)
    if #quests < 2 or not (C_Map and C_Map.GetBestMapForUnit and C_Map.GetPlayerMapPosition) then
        return quests
    end
    local mapID = quests[1].mapID
    for _, q in ipairs(quests) do
        if q.mapID ~= mapID or type(q.x) ~= "number" or type(q.y) ~= "number" then return quests end
    end
    local ok, px, py = pcall(function()
        if C_Map.GetBestMapForUnit("player") ~= mapID then return nil end
        local pos = C_Map.GetPlayerMapPosition(mapID, "player")
        if not pos then return nil end
        return pos:GetXY()
    end)
    if not (ok and px and py) then return quests end
    local now = ns.now()
    local groups = { {}, {}, {} } -- hurry, normal, special
    for _, q in ipairs(quests) do
        local g = q.special and 3 or ((q.expiresAt or math.huge) - now < HURRY and 1) or 2
        groups[g][#groups[g] + 1] = q
    end
    local out = {}
    local from = { x = px, y = py, mapID = mapID }
    for _, group in ipairs(groups) do
        local list = { from }
        for _, q in ipairs(group) do list[#list + 1] = q end
        local ordered = ns.Planner.OrderByRoute(list)
        for i = 2, #ordered do
            out[#out + 1] = ordered[i]
            from = ordered[i]
        end
    end
    return out
end
Route._FromPlayer = FromPlayer

local function SetKey(route)
    local ids = {}
    for _, z in ipairs(route.zones) do
        for _, q in ipairs(z.quests) do ids[#ids + 1] = tostring(q.questID) end
    end
    table.sort(ids)
    return table.concat(ids, ",")
end

local function SwitchText(a)
    if not a then return nil end
    if a.kind == "urgent" then
        return string.format("then switch to %s (urgent quests there)", tostring(a.nextName))
    end
    return string.format("then log in %s", tostring(a.nextName))
end

-- Builds the route and sets waypoints; quiet = only speak when it changes
-- in a way worth saying (finished / switch).
local function Apply(quiet)
    if not (ns.db and ns.charKey) then return end
    local route = ns.Planner.RouteFor(ns.GetPlan(), ns.charKey, ns.now())
    if route.count == 0 then
        -- (don't wipe zone-row waypoints when no route was running)
        if active then Route.Stop(true) end
        local a = route.now
        if a and a.early then
            ns.print(string.format("Route: switch to %s first (urgent quests there expire sooner), then come back.",
                tostring(a.nextName)))
        elseif a and a.kind == "urgent" then
            ns.print(string.format("Route done here: switch to %s (urgent quests there).", tostring(a.nextName)))
        elseif a and a.kind == "done" then
            ns.print(string.format("Route: nothing left here. Log in %s next.", tostring(a.nextName)))
        else
            ns.print(quiet and "Route finished." or "Route: no planned quests on this character.")
        end
        return
    end
    local key = SetKey(route)
    if quiet and key == lastKey then return end
    lastKey = key
    local quests = {}
    for i, z in ipairs(route.zones) do
        local zq = (i == 1) and FromPlayer(z.quests) or z.quests
        for _, q in ipairs(zq) do quests[#quests + 1] = q end
    end
    local n, tomtom, located = Route.SetWaypoints(quests, quiet)
    active = true
    if ns.UI and ns.UI.UpdateRoute then ns.UI.UpdateRoute() end
    if quiet then return end
    local zones = {}
    for _, z in ipairs(route.zones) do zones[#zones + 1] = tostring(z.zone) end
    local tail = SwitchText(route.switch)
    local msg
    if n == 0 then
        msg = string.format("Route: %d %s (%s), but %s.", route.count,
            route.count == 1 and "quest" or "quests", table.concat(zones, ", "),
            located == 0 and "no map positions are stored yet" or "no waypoint could be set")
    elseif tomtom then
        msg = string.format("Route: %d TomTom %s (%s)", n, n == 1 and "waypoint" or "waypoints",
            table.concat(zones, ", "))
    else
        msg = string.format("Route: %d %s (%s). Map pin on the next one (install TomTom for all of them)",
            route.count, route.count == 1 and "quest" or "quests", table.concat(zones, ", "))
    end
    if n > 0 then msg = msg .. (tail and (", " .. tail .. ".") or ".") end
    ns.print(msg)
end

function Route.IsActive() return active end

function Route.Start() Apply(false) end

function Route.Stop(silent)
    local was = active
    active, lastKey = false, nil
    ClearOwn()
    if was and not silent then ns.print("Route cleared.") end
    if ns.UI and ns.UI.UpdateRoute then ns.UI.UpdateRoute() end
end

function Route.Toggle()
    if active then Route.Stop() else Route.Start() end
end

-- Zone row click (Plan tab): that zone only; replaces any running route.
function Route.Zone(b)
    if active then Route.Stop(true) end
    local n, tomtom, located, first = Route.SetWaypoints(b and b.quests)
    if located == 0 then
        ns.print("No location stored for these quests.")
    elseif n == 0 then
        ns.print("Could not set a waypoint for these quests.")
    elseif tomtom then
        ns.print(string.format("TomTom: %d waypoints for %s, in route order.", n, tostring(b.zone)))
    else
        ns.print("Waypoint set: " .. tostring(first and first.title))
    end
end

-- follow the plan: turn-ins and rescans move the route on
local pending = false
ns:RegisterCallback("DATA_UPDATED", function()
    if not active or pending then return end
    if not (C_Timer and C_Timer.After) then Apply(true); return end
    pending = true
    C_Timer.After(1, function() pending = false; if active then Apply(true) end end)
end)

-- time passes too: other alts' quests move into Step 0 and can move the
-- switch point (the switch alert checks every minute as well)
ns:RegisterCallback("LOGIN", function()
    if C_Timer and C_Timer.NewTicker then
        C_Timer.NewTicker(60, function() if active then Apply(true) end end)
    end
end)
