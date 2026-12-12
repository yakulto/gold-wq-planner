-- Scanner.lua
-- Scans gold world quests on Midnight maps and records completions.
local ADDON, ns = ...
local Scanner = {}
ns.Scanner = Scanner
local api = ns.api

local CONTINENT_MAP = 2537 -- Quel'Thalas
-- Eversong Woods, Silvermoon City, Zul'Aman, Harandar, Voidstorm,
-- Isle of Quel'Danas, The Coiled Isle, plus known sub-maps.
local ZONE_MAPS = { 2395, 2393, 2437, 2413, 2405, 2424, 2512, 2594, 2605, 2599, 2600 }

local Enum_Tag = (Enum and Enum.QuestTagType) or {}
local TAG = {
    Profession = Enum_Tag.Profession or 1,
    PvP = Enum_Tag.PvP or 3,
    PetBattle = Enum_Tag.PetBattle or 4,
    Dungeon = Enum_Tag.Dungeon or 6,
    Raid = Enum_Tag.Raid or 8,
    WorldBoss = Enum_Tag.WorldBoss or 18,
    Capstone = Enum_Tag.Capstone or 17, -- "Special Assignment" world quests
}
local SA_PREFIX = "Special Assignment"

-- "Special Assignment: Wraith Wrath" -> "Wraith Wrath"
local function ShortSATitle(title)
    if type(title) ~= "string" then return nil end
    return (title:gsub("^" .. SA_PREFIX .. ":%s*", ""))
end

-- Remember the quest ID of a real Special Assignment quest by its title
-- (ns.db.saLearned[short] = { [questID] = true }), so completion checks
-- work for assignments missing from the built-in table once any alt has
-- unlocked one.
local function LearnSAID(title, questID)
    local short = ShortSATitle(title)
    if not (short and type(questID) == "number" and questID > 0 and ns.db) then return end
    ns.db.saLearned = ns.db.saLearned or {}
    local t = ns.db.saLearned[short]
    if not t then t = {}; ns.db.saLearned[short] = t end
    t[questID] = true
end

local function Log(...)
    if ns.Log then ns.Log(...) end
end

-- Reward data can take a while to arrive (seen in-game: dozens of quests
-- still loading after 10s), so retry with backoff for ~2.5 minutes.
local RETRY_DELAYS = { 2, 2, 3, 5, 8, 15, 30, 45, 60 }
local MAX_RETRIES = #RETRY_DELAYS
local LOADED_GAP = 10 -- seconds after a scan before loaded data starts another
local MIN_INTERVAL = 60 -- seconds between event-triggered scans
-- A quest must have been known this long before a scan that doesn't see it
-- marks the character as locked out (avoids misjudging freshly spawned quests).
local LOCK_GRACE = 300

local lastScan = 0 -- GetTime() of last scan
local instanceSkipLogged = false -- "skipped: inside instance" logged for this stay
local lastSALogged = {}  -- charKey -> { [SA key] = count last written to the log }

-- Lighter scans: most of the ~118 Midnight maps (dungeons, delves, crypts)
-- never have world quests. A full scan (login, manual, zone change, every
-- FULL_EVERY seconds) remembers which maps had quests or Special Assignment
-- icons; quick scans in between only check those plus the main zone maps.
local FULL_EVERY = 600
local lastFull = nil      -- GetTime() of the last full scan
local productive = {}     -- mapID -> true: had entries in the last full scan
local FULL_REASONS = { login = true, manual = true, reset = true, zone = true, empty = true }
local lastWasFull = false -- retries follow up the scan before them in the same mode
local retries = 0
local deferred = false
local queuedDue = nil -- GetTime() the queued scan is due, nil = none
local queuedReason = nil
local queueToken = 0
local emptyRetries = 0
local EMPTY_RETRY_DELAYS = { 15, 60, 180 } -- seconds, after an empty scan

-- At most one scan queued at a time. A sooner one replaces it (or a slow
-- retry would hold up a zone change or turn-in for minutes); a later one is
-- dropped, so bursts of events can't starve the scan. Retries never jump the
-- queue: they back off on purpose. A full scan about to run (login: 5s) isn't
-- replaced by a lighter one, nor rushed by it: the data needs to settle.
local FULL_SOON = 5
local function Schedule(delay, reason)
    if not (C_Timer and C_Timer.After) then return end
    local due = GetTime() + delay
    if queuedDue and (due >= queuedDue or reason == "retry") then return end
    if queuedDue and FULL_REASONS[queuedReason] and not FULL_REASONS[reason]
        and queuedDue - GetTime() <= FULL_SOON then
        return
    end
    queuedDue, queuedReason = due, reason
    queueToken = queueToken + 1
    local token = queueToken
    C_Timer.After(delay, function()
        if token ~= queueToken then return end -- replaced
        queuedDue = nil
        Scanner.Scan(reason)
    end)
end
Scanner._Schedule = Schedule

-- Rewards read this session: the client drops loaded ones again, and asking
-- for all of them every minute never ends. questID -> { money, expiresAt };
-- a different expiry means the quest came back with a new reward.
local knownReward = {}

-- Midnight maps that aren't linked under Quel'Thalas in the map tree
-- (standalone / flight-style maps in the 12.x UiMap data).
-- (2481 is an Eastern Kingdoms map in-game, so it's not listed.)
local LOOSE_MAPS = { 2479, 2480, 2561 }
local looseSet = {}
for _, id in ipairs(LOOSE_MAPS) do looseSet[id] = true end

local CONTINENT_TYPE = (Enum and Enum.UIMapType and Enum.UIMapType.Continent) or 2

-- Walks a map's parents. Returns "midnight" (reaches Quel'Thalas or a loose
-- Midnight map), "foreign" (reaches another continent) or "orphan" (neither).
local chainCache = {}
local function MapOrigin(mapID)
    if not mapID then return "orphan" end
    if chainCache[mapID] then return chainCache[mapID] end
    local result, id = "orphan", mapID
    for _ = 1, 12 do
        if id == CONTINENT_MAP or looseSet[id] then result = "midnight"; break end
        local info = C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(id)
        if not info then break end
        if info.mapType == CONTINENT_TYPE then result = "foreign"; break end
        if not info.parentMapID or info.parentMapID == 0 then break end
        id = info.parentMapID
    end
    chainCache[mapID] = result
    return result
end
Scanner.MapOrigin = MapOrigin

-- The zone a map belongs to: walk up until the parent is the continent (or
-- the chain ends), e.g. Slayer's Rise / Val / Naigtal -> Voidstorm.
-- Returns topMapID, topName. Without map data, the map itself.
local topCache = {}
local function TopZone(mapID)
    if not mapID then return nil, nil end
    if topCache[mapID] then return topCache[mapID][1], topCache[mapID][2] end
    local id, name = mapID, api.GetMapName(mapID)
    if C_Map and C_Map.GetMapInfo then
        for _ = 1, 12 do
            local info = C_Map.GetMapInfo(id)
            if not info then break end
            name = info.name or name
            local p = info.parentMapID
            if not p or p == 0 or p == CONTINENT_MAP then break end
            local pinfo = C_Map.GetMapInfo(p)
            if not pinfo or pinfo.mapType == CONTINENT_TYPE then break end
            id = p
        end
    end
    topCache[mapID] = { id, name }
    return id, name
end
Scanner.TopZone = TopZone

-- Stores zone fields on a quest record: q.zone = the zone (top level),
-- q.subzone = the sub-area name when different, q.zoneKey = grouping key.
-- The key is the zone NAME, so duplicate maps of one zone (e.g. the
-- flight-style "Voidstorm" map) group together.
local function SetZone(q, mapID)
    local _, topName = TopZone(mapID)
    local own = api.GetMapName(mapID)
    q.zone = topName or own or q.zone
    q.subzone = (own and topName and own ~= topName) and own or nil
    q.zoneKey = q.zone or mapID
end

local function BuildMapSet()
    local set, list = {}, {}
    local function add(id)
        if id and not set[id] then
            set[id] = true
            list[#list + 1] = id
        end
    end
    for _, id in ipairs(ZONE_MAPS) do add(id) end
    for _, id in ipairs(LOOSE_MAPS) do add(id) end
    local children = api.GetMapChildren(CONTINENT_MAP)
    if type(children) == "table" then
        for _, info in ipairs(children) do add(info and info.mapID) end
    end
    -- also the map the player is on, if it's part of Midnight (new sub-zones)
    local here = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    if here and MapOrigin(here) == "midnight" then add(here) end
    return set, list
end

local function Classify(entry, info)
    local wt = (info and info.worldQuestType) or entry.questTagType
    local tagID = info and info.tagID
    local trade = info and info.tradeskillLineID
    return {
        pvp = wt == TAG.PvP,
        petBattle = wt == TAG.PetBattle,
        profession = wt == TAG.Profession or (trade ~= nil and trade ~= 0),
        dungeon = wt == TAG.Dungeon or wt == TAG.Raid,
        elite = (info and info.isElite) and true or false,
        -- world bosses are group content: their own flag and filter
        worldBoss = (wt == TAG.WorldBoss or tagID == TAG.WorldBoss) and true or false,
        special = wt == TAG.Capstone or entry.questTagType == TAG.Capstone,
    }
end

-- Timing.lua times every Midnight world quest, gold or not (more samples for
-- the averages; rewards rotate, so today's resource quest may be gold next
-- week). Pet battles and profession quests take a different kind of time.
function Scanner.IsTimeable(questID)
    if not questID or not api.IsWorldQuest(questID) then return false end
    local mapID = api.GetQuestZoneID(questID)
    if not mapID or MapOrigin(mapID) ~= "midnight" then return false end
    local f = Classify({}, api.GetTagInfo(questID))
    return not (f.petBattle or f.profession)
end

-- The zone key (top-level zone name, as SetZone) for any quest.
function Scanner.ZoneKeyOf(questID)
    local mapID = questID and api.GetQuestZoneID(questID)
    if not mapID then return nil end
    local _, name = TopZone(mapID)
    return name or api.GetMapName(mapID) or mapID
end

-- Special Assignment check: Capstone tag, or the "Special Assignment" title.
-- Returns special (bool), flags, title.
local function Inspect(entry)
    local id = entry.questID
    local flags = Classify(entry, api.GetTagInfo(id))
    local title = api.GetQuestTitle(id)
    local special = flags.special
        or (type(title) == "string" and title:sub(1, #SA_PREFIX) == SA_PREFIX)
    return special and true or false, flags, title
end

-- World quests of any reward this character can do now: the ones without gold
-- aren't stored, but a locked Special Assignment needs them done first, and
-- the Route leads there. This session and character only.
-- questID -> { questID, title, mapID, x, y, zoneKey, expiresAt, elite }
local doable = {}
Scanner.doable = doable

local function NoteDoable(entry, now, mapID)
    local id = entry.questID
    local was = doable[id]
    doable[id] = nil
    if not api.IsWorldQuest(id) or api.IsCompleted(id) then return end
    local special, flags, title = Inspect(entry)
    -- world bosses, "Lair:" and "Prey:" quests don't count toward an unlock;
    -- the rest here take other things than flying over and doing it
    if special or flags.worldBoss or flags.pvp or flags.petBattle or flags.profession
        or flags.dungeon or (type(title) == "string"
            and (title:sub(1, 5) == "Lair:" or title:sub(1, 5) == "Prey:")) then
        return
    end
    local known = ns.db.quests[id]
    local secs = api.GetTimeLeftSeconds(id)
    local expiresAt = secs and now + secs or (known and known.expiresAt) or (was and was.expiresAt)
    if not expiresAt or expiresAt <= now or not (entry.x and entry.y) then return end
    doable[id] = {
        questID = id, title = title or ("Quest " .. id),
        mapID = mapID, x = entry.x, y = entry.y, zoneKey = Scanner.ZoneKeyOf(id),
        expiresAt = expiresAt, elite = flags.elite or nil,
    }
end

-- Returns: sawWorldQuest (bool), pendingReward (bool), reason (string, for /goldwq debug)
local function ProcessEntry(entry, now, mapID)
    local id = entry.questID
    local special, flags, title = Inspect(entry)
    local secs = api.GetTimeLeftSeconds(id)
    local fallback = false
    if secs == nil then
        local known = ns.db.quests[id]
        if known and not known.fallbackExpiry and (known.expiresAt or 0) > now then
            -- the timer just isn't loaded right now (common right after login
            -- and during rescans): keep the expiry we already know, or an
            -- urgent quest would jump to the weekly reset and leave Step 0
            secs = known.expiresAt - now
        elseif special or flags.elite or flags.worldBoss then
            -- Special Assignments and world bosses really have no timer;
            -- they last until the weekly reset
            secs, fallback = api.GetSecondsUntilWeeklyReset(), true
        end
    end
    if not secs or secs <= 0 then return false, false, "no time left reported" end

    local quests = ns.db.quests
    local have = api.HaveRewardData(id)
    local money = api.GetRewardMoney(id)
    local known = knownReward[id]
    if known and math.abs(known.expiresAt - (now + secs)) > 3600 then known = nil end
    if have then
        knownReward[id] = { money = money or 0, expiresAt = now + secs }
    elseif known then
        have, money = true, known.money
    else
        api.RequestRewardData(id)
    end

    -- Rewards differ below max level (other quests give gold, other
    -- amounts): a low-level alt keeps its own (char.rewards[id] = copper,
    -- 0 = no gold for it) and never changes the shared gold, which is the
    -- max-level reward every max alt gets.
    local char = ns.charKey and ns.db.chars and ns.db.chars[ns.charKey]
    local isMax = not char or ns.Planner.IsMax(char)
    if char and not isMax and have then
        char.rewards = char.rewards or {}
        char.rewards[id] = money or 0
    end

    -- Special Assignments are kept even without direct gold: their main
    -- reward is a weekly cache the money API doesn't see.
    if (money and money > 0) or special then
        local q = quests[id] or {}
        quests[id] = q
        q.pvp, q.petBattle, q.profession = flags.pvp, flags.petBattle, flags.profession
        q.dungeon, q.elite = flags.dungeon, flags.elite
        q.worldBoss = flags.worldBoss or nil
        q.special = special or nil
        q.title = title or q.title or ("Quest " .. id)
        -- a Prey hunt's quest belongs to the character hunting it
        if type(q.title) == "string" and q.title:sub(1, 5) == "Prey:" and ns.charKey then
            q.prey = true
            q.owners = q.owners or {}
            q.owners[ns.charKey] = true
        end
        if special then LearnSAID(q.title, id) end
        q.mapID = api.GetQuestZoneID(id) or entry.mapID or mapID
        q.wpMapID = mapID -- x/y are relative to the map we queried
        q.x, q.y = entry.x, entry.y
        SetZone(q, q.mapID)
        if isMax then
            q.gold = money or q.gold or 0
        else
            -- a quest only a low-level alt sees with gold: listed, but not
            -- planned for max alts (gold 0) until a max alt confirms it
            q.gold = q.gold or 0
            if money and money > 0 then q.lowGold = true end
        end
        q.expiresAt = now + secs
        q.fallbackExpiry = fallback or nil
        q.lastSeen = now
        q.firstSeen = q.firstSeen or now
        -- a special assignment's direct gold may still be loading
        return true, special and not have or false,
            special and "kept: Special Assignment" or "kept: gold"
    end

    if not have then
        -- reward data not loaded yet: keep any existing record, retry later
        return true, true, "reward data still loading"
    end
    -- data loaded and no gold reward for this character: skip it, but don't
    -- delete a record another alt saw with gold (Prune expires it later).
    -- A max alt does correct the shared gold: a low-level alt's scan may
    -- have stored a quest that pays max-level alts nothing.
    if isMax and quests[id] and not quests[id].special and (quests[id].gold or 0) > 0 then
        quests[id].gold = 0
    end
    return true, false, "no gold reward"
end

---------------------------------------------------------------------------
-- Locked Special Assignments: the client hides them from the task-quest list
-- and shows a map POI instead. Record them under a negative key (-poiID);
-- the planner prefers the real quest (same title) once an alt unlocks it.
---------------------------------------------------------------------------
local function IsSpecialPOI(info)
    if type(info) ~= "table" then return false end
    local name = info.name
    if type(name) == "string" and name:sub(1, #SA_PREFIX) == SA_PREFIX then return true end
    local atlas = type(info.atlasName) == "string" and info.atlasName:lower() or ""
    return atlas:find("specialassignment", 1, true) ~= nil or atlas:find("capstone", 1, true) ~= nil
end
Scanner.IsSpecialPOI = IsSpecialPOI

-- Known quest IDs behind Midnight Special Assignments (warcraft.wiki.gg /
-- Wowhead, 12.1.7), keyed by the title after "Special Assignment: ".
-- Only the primary IDs: Wowhead also lists same-named variants (e.g. 94866,
-- an older level-80 "Emissary" version of Ours Once More!), and an alt that
-- did such a variant long ago made the completion check wrongly report the
-- Special Assignment as done (seen in-game). Real IDs are also learned at
-- run time from the quest itself (LearnSAID). 91796 and 95918 are confirmed
-- in-game. Missing ones fall back to POI visibility.
local SA_QUEST_IDS = {
    ["Shade and Claw"] = { 92139 },
    ["Push Back the Light"] = { 93013 },
    ["Precision Excision"] = { 93438 },
    ["Wraith Wrath"] = { 95918 },
    ["Demand and Supply"] = { 95921 },
    ["Face the Swarm"] = { 95922 },
    ["Ours Once More!"] = { 91796 },
}
Scanner.SA_QUEST_IDS = SA_QUEST_IDS

-- Built-in IDs plus any learned from real quests seen in game.
local function SAQuestIDs(title)
    local short = ShortSATitle(title)
    if not short then return nil end
    local out, have = {}, {}
    for _, id in ipairs(SA_QUEST_IDS[short] or {}) do
        out[#out + 1] = id; have[id] = true
    end
    local learned = ns.db and ns.db.saLearned and ns.db.saLearned[short]
    for id in pairs(learned or {}) do
        if not have[id] then out[#out + 1] = id end
    end
    if #out == 0 then return nil end
    table.sort(out)
    return out
end
Scanner.SAQuestIDs = SAQuestIDs

-- Text-with-state widgets in a POI's tooltip widget set (what the map
-- tooltip shows): returns timerText, otherText.
-- Seen in 12.1.7: "Time Left: 6 |4Day:Days; 19 |4Hour:Hours;" (hasTimer)
-- and "Complete 3 |4world quest:world quests; in Voidstorm to unlock".
local function POIWidgetTexts(setID)
    local W = C_UIWidgetManager
    if type(setID) ~= "number" or not (W and W.GetAllWidgetsBySetID and W.GetTextWithStateWidgetVisualizationInfo) then
        return nil, nil
    end
    local ok, widgets = pcall(W.GetAllWidgetsBySetID, setID)
    if not ok or type(widgets) ~= "table" then return nil, nil end
    local timerText, otherText
    for _, w in ipairs(widgets) do
        local wok, v = pcall(W.GetTextWithStateWidgetVisualizationInfo, w.widgetID)
        if wok and type(v) == "table" and type(v.text) == "string" and v.text ~= "" then
            if v.hasTimer then timerText = timerText or v.text
            else otherText = otherText or v.text end
        end
    end
    return timerText, otherText
end

local UNIT_SECONDS = { d = 86400, h = 3600, m = 60, s = 1 }

-- "Time Left: 6 |4Day:Days; 19 |4Hour:Hours;" -> seconds (English units;
-- other locales fall through to the next time source).
local function ParseDuration(text)
    if type(text) ~= "string" then return nil end
    -- |4singular:plural; -> singular
    local s = text:gsub("|4([^:;]*):[^;]*;", "%1")
    local total, found = 0, false
    for num, unit in s:gmatch("(%d+)%s*(%a+)") do
        local mult = UNIT_SECONDS[unit:sub(1, 1):lower()]
        if mult then total, found = total + tonumber(num) * mult, true end
    end
    return found and total > 0 and total or nil
end
Scanner.ParseDuration = ParseDuration

-- "Complete 1 |4world quest:world quests; in Zul'Aman to unlock" -> 1
local function ParseUnlockNeed(text)
    if type(text) ~= "string" then return nil end
    local n = text:match("(%d+)")
    return n and tonumber(n) or nil
end
Scanner.ParseUnlockNeed = ParseUnlockNeed

-- Best available time left for a Special Assignment POI, and its source.
local function SATimeLeft(info, poiID)
    local timerText = POIWidgetTexts(info.tooltipWidgetSet)
    local w = ParseDuration(timerText)
    if w then return w, "map tooltip" end
    if type(info.secondsLeft) == "number" and info.secondsLeft > 0 then
        return info.secondsLeft, "poi field"
    end
    local s = api.GetAreaPOISecondsLeft(poiID)
    if s then return s, "poi timer" end
    local best
    for _, id in ipairs(SAQuestIDs(info.name) or {}) do
        local qs = api.GetTimeLeftSeconds(id)
        if qs and qs > 0 and (not best or qs > best) then best = qs end
    end
    if best then return best, "quest id" end
    return api.GetSecondsUntilWeeklyReset(), "weekly reset"
end

local function POIPosition(info)
    local pos = info and info.position
    if pos and pos.GetXY then
        local ok, x, y = pcall(pos.GetXY, pos)
        if ok then return x, y end
    end
    return nil, nil
end

-- Returns the number of Special Assignment POIs recorded, the set of POI
-- keys seen (-poiID) and the set of maps whose POI list loaded.
local function ScanSpecialPOIs(mapList, now)
    local quests, seenPoi, n = ns.db.quests, {}, 0
    local seenKeys, poiMaps = {}, {}
    for _, mapID in ipairs(mapList) do
        if mapID ~= CONTINENT_MAP then
            local pois = api.GetAreaPOIsForMap(mapID)
            if #pois > 0 then poiMaps[mapID] = true end
            for _, poiID in ipairs(pois) do
                if not seenPoi[poiID] then
                    local info = api.GetAreaPOIInfo(mapID, poiID)
                    if IsSpecialPOI(info) then
                        seenPoi[poiID] = true
                        n = n + 1
                        local key = -poiID
                        seenKeys[key] = true
                        local _, unlockText = POIWidgetTexts(info.tooltipWidgetSet)
                        -- the locked icon is "...-Locked"; any other SA icon
                        -- means this character has unlocked it
                        local atlas = type(info.atlasName) == "string" and info.atlasName:lower() or ""
                        local unlockedIcon = atlas ~= "" and not atlas:find("locked", 1, true)
                        seenKeys[key] = ParseUnlockNeed(unlockText) or (unlockedIcon and 0) or true
                        local q = quests[key] or {}
                        quests[key] = q
                        q.special, q.poi = true, true
                        q.title = info.name or q.title or ("Special Assignment " .. poiID)
                        q.mapID, q.wpMapID = mapID, mapID
                        q.x, q.y = POIPosition(info)
                        SetZone(q, mapID)
                        q.gold = q.gold or 0
                        local left, src = SATimeLeft(info, poiID)
                        q.expiresAt = now + left
                        q.timeSource = src
                        q.saQuestIDs = SAQuestIDs(info.name)
                        q.lastSeen = now
                        q.firstSeen = q.firstSeen or now
                    end
                end
            end
        end
    end
    return n, seenKeys, poiMaps
end

-- A Special Assignment known from its POI that this character sees neither
-- as a locked POI nor as a real quest (on a map whose POIs loaded) has been
-- completed by this character: locked alts see the POI, unlocked alts see
-- the quest, finished alts see nothing.
-- allowVisibility: only on full scans (a quick scan skips maps, so "not
-- seen" could mean "not looked at"); the quest-ID check runs on any scan.
local function InferSpecialCompletions(char, seenKeys, poiMaps, seenTitles, allowVisibility)
    char.completed = char.completed or {}
    for key, q in pairs(ns.db.quests) do
        -- direct check first: any known quest ID for it flagged completed
        if q.poi and q.special and not char.completed[key] then
            -- always the current list: it grows as IDs are learned
            for _, id in ipairs(SAQuestIDs(q.title) or {}) do
                if api.IsCompleted(id) then
                    char.completed[key] = q.expiresAt
                    Log("SA %s (%s): quest %d completed on this character", tostring(q.title), tostring(key), id)
                    break
                end
            end
        end
        if allowVisibility and q.poi and q.special and not char.completed[key]
            and not seenKeys[key] and not seenTitles[q.title or ""]
            and q.wpMapID and poiMaps[q.wpMapID] then
            if not char.completed[key] then
                char.completed[key] = q.expiresAt
                Log("SA %s (%s): not visible on this character -> treated as completed",
                    tostring(q.title), tostring(key))
            end
        end
    end
end

-- Where the current character is: ns.db.here = { charKey, zoneKey, at }
-- (top-level zone name, so Slayer's Rise counts as Voidstorm), or nil
-- outside Midnight. The planner puts that zone first for this character.
-- Returns true if it changed.
local function UpdateHere()
    if not ns.db then return false end
    local m = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    local zone
    -- Not while resting (city or inn): Silvermoon is a child of Eversong
    -- Woods, so a trip to the hub would put Eversong first every time.
    local resting = IsResting and IsResting()
    if m and not resting and MapOrigin(m) == "midnight" then
        local _, name = TopZone(m)
        zone = name
    end
    local old = ns.db.here
    if zone then
        ns.db.here = { charKey = ns.charKey, zoneKey = zone, at = ns.now() }
    else
        ns.db.here = nil
    end
    if not old and not zone then return false end
    return (old and old.zoneKey) ~= zone or (old and old.charKey) ~= ns.charKey
end
Scanner.UpdateHere = UpdateHere

-- Which entries of a map listing are worth processing: world quests, plus
-- Special Assignments even if the client doesn't flag them as world quests.
-- Returns ok, reason.
local function Wanted(entry, mapSet)
    -- Only reject pins that clearly belong to another continent; sub-zones or
    -- standalone maps missing from our list (e.g. new areas) are accepted.
    if entry.mapID ~= nil and not mapSet[entry.mapID] and MapOrigin(entry.mapID) == "foreign" then
        return false, "pin from another continent (map " .. tostring(entry.mapID) .. ")"
    end
    if api.IsWorldQuest(entry.questID) then return true end
    if Inspect(entry) then return true end
    return false, "not a world quest"
end

function Scanner.Scan(reason, manual)
    if not ns.db then return end
    if InCombatLockdown() then
        deferred = true
        if manual then ns.print("In combat - scan will run when combat ends.") end
        return
    end
    -- Inside instances (PvP, arena, dungeon, scenario) the open-world quest
    -- data isn't available; scan again when back in the world.
    local inInstance, instanceType = false, nil
    if IsInInstance then inInstance, instanceType = IsInInstance() end
    if inInstance and instanceType ~= "none" then
        -- log once per stay, and count it as a scan for the throttle, so the
        -- quest log doesn't trigger a skipped scan every minute in there
        if not instanceSkipLogged then
            Log("scan(%s) skipped: inside instance (%s); resumes outside", tostring(reason), tostring(instanceType))
            instanceSkipLogged = true
        end
        lastScan = GetTime()
        if manual then ns.print("Can't scan inside an instance - it will scan when you're back in the open world.") end
        return
    end
    instanceSkipLogged = false
    -- (the once-a-minute quest log scan doesn't restart the reward retries)
    if reason ~= "retry" and reason ~= "loaded" and reason ~= "quest log" then retries = 0 end
    -- only a new situation restarts the backoff (not every quest log event)
    if reason == "login" or reason == "manual" or reason == "zone" then emptyRetries = 0 end

    local now = ns.now()
    ns.Prune(now)
    local char = ns.RegisterCurrentChar()
    pcall(UpdateHere)

    local mapSet, fullList = BuildMapSet()
    -- retries after a full scan stay full: right after login some maps load
    -- late, and a quick retry would skip them for up to FULL_EVERY
    local full = FULL_REASONS[reason] or not lastFull or (GetTime() - lastFull) > FULL_EVERY
        or not next(productive) or ((reason == "retry" or reason == "loaded") and lastWasFull)
    lastWasFull = full and true or false
    local mapList = fullList
    if not full then
        local base = {}
        for _, id in ipairs(ZONE_MAPS) do base[id] = true end
        for _, id in ipairs(LOOSE_MAPS) do base[id] = true end
        local here = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
        if here then base[here] = true end
        mapList = {}
        for _, id in ipairs(fullList) do
            if base[id] or productive[id] then mapList[#mapList + 1] = id end
        end
    end
    local seen = {}
    local mapLoaded = {} -- maps that returned data this scan
    local sawWQ, pending = false, 0

    for _, mapID in ipairs(mapList) do
        local list = api.GetQuestsOnMap(mapID)
        if type(list) == "table" then
            if #list > 0 then mapLoaded[mapID] = true end
            for _, entry in ipairs(list) do
                local id = entry and entry.questID
                -- listed on a neighbour's map first: use the position on its
                -- own map, so distances within a zone can be compared
                if id and seen[id] and entry.x and entry.y and api.GetQuestZoneID(id) == mapID then
                    local d, q = doable[id], ns.db.quests[id]
                    if d then d.mapID, d.x, d.y = mapID, entry.x, entry.y end
                    if q and q.lastSeen == now then q.wpMapID, q.x, q.y = mapID, entry.x, entry.y end
                end
                if id and not seen[id] and Wanted(entry, mapSet) then
                    seen[id] = true
                    local ok, saw, pend = pcall(ProcessEntry, entry, now, mapID)
                    pcall(NoteDoable, entry, now, mapID)
                    if ok then
                        if saw then sawWQ = true end
                        if pend then pending = pending + 1 end
                    end
                end
            end
        end
    end

    if next(mapLoaded) then Scanner.scanned = true end
    -- gone from a map that did load: expired, done or not available here
    for id, d in pairs(doable) do
        if not seen[id] and (mapLoaded[d.mapID] or d.expiresAt <= now) then doable[id] = nil end
    end

    local poiSA = 0
    do
        local ok, n, seenKeys, poiMaps = pcall(ScanSpecialPOIs, mapList, now)
        if full then
            -- remember which maps are worth checking on quick scans
            productive = {}
            for id in pairs(mapLoaded) do productive[id] = true end
            for id in pairs((ok and poiMaps) or {}) do productive[id] = true end
            lastFull = GetTime()
        end
        if ok then
            poiSA = n or 0
            -- titles of real Special Assignment quests visible to this character
            local seenTitles = {}
            for id in pairs(seen) do
                local q = ns.db.quests[id]
                if q and q.special and not q.poi and q.title then seenTitles[q.title] = true end
            end
            -- only for characters that can see Midnight WQs at all (low-level
            -- alts see no Special Assignments either, without having done them)
            -- completion inference needs the full picture: a quick scan
            -- skips maps, so "not seen" could just mean "not looked at"
            if sawWQ then
                pcall(InferSpecialCompletions, char, seenKeys or {}, poiMaps or {}, seenTitles, full)
            end
            -- per-character unlock progress read from the POI tooltip:
            -- "Complete N world quests in <zone> to unlock". A full scan
            -- rebuilds it; a quick scan only updates what it saw.
            if full or not char.saNeed then char.saNeed = {} end
            for key, v in pairs(seenKeys or {}) do
                if type(v) == "number" then
                    -- counts only go down within a week: on a quick scan
                    -- (e.g. 3s after a turn-in) a tooltip that hasn't
                    -- caught up yet must not undo the turn-in's decrement
                    local cur = char.saNeed[key]
                    if not full and type(cur) == "number" and cur < v then v = cur end
                    char.saNeed[key] = v
                end
            end
            -- a real Special Assignment quest visible to this character means
            -- it's unlocked here: nothing left to do for the unlock, for the
            -- quest and for its map-icon copy (same title)
            for id in pairs(seen) do
                local q = ns.db.quests[id]
                if q and q.special and not q.poi then
                    char.saNeed[id] = 0
                    for key, pq in pairs(ns.db.quests) do
                        if pq.poi and pq.title == q.title then char.saNeed[key] = 0 end
                    end
                end
            end
            -- log only changes (every scan repeating every count flooded the
            -- 500-line log within a couple of hours)
            lastSALogged[ns.charKey or ""] = lastSALogged[ns.charKey or ""] or {}
            local seenLog = lastSALogged[ns.charKey or ""]
            for key, n in pairs(char.saNeed) do
                if seenLog[key] ~= n then
                    seenLog[key] = n
                    local q = ns.db.quests[key]
                    Log("SA %s: %s", tostring(q and q.title or key),
                        n == 0 and "unlocked on this character" or (n .. (n == 1 and " more world quest to unlock" or " more world quests to unlock")))
                end
            end
        end
    end

    char.lastScan = now
    lastScan = GetTime()

    -- completions for this character
    char.completed = char.completed or {}
    for id, q in pairs(ns.db.quests) do
        -- only add: a just-turned-in quest may not be flagged yet, and
        -- Prune removes completions once the quest expires
        if api.IsCompleted(id) then
            char.completed[id] = q.expiresAt
        end
    end

    -- Unlocked if this scan saw Midnight WQs, or the character has completed
    -- one (you can't complete a WQ that isn't unlocked).
    if sawWQ or next(char.completed) then char.wqUnlocked = true end

    -- A max-level alt seeing nothing while other alts know active quests
    -- usually means the data isn't loaded here (PvP zones, right after
    -- login), not that WQs are locked: retry, and mark the scan as empty.
    local knownActive = false
    for _, q in pairs(ns.db.quests) do
        if (q.expiresAt or 0) > now and q.firstSeen and q.firstSeen < now - LOCK_GRACE then
            knownActive = true
            break
        end
    end
    local isMax = (char.level or 0) >= (char.maxLevel or 90)
    char.scanEmpty = (not sawWQ and isMax and knownActive) or nil
    if not char.scanEmpty then emptyRetries = 0 end
    if char.scanEmpty and emptyRetries < #EMPTY_RETRY_DELAYS then
        emptyRetries = emptyRetries + 1
        Schedule(EMPTY_RETRY_DELAYS[emptyRetries], "empty")
    end

    -- Locked quests (faction, renown or campaign gated): another alt saw the
    -- quest, but this character's scan of the same, loaded map doesn't list
    -- it and it hasn't completed it -> this character can't do it.
    char.locked = char.locked or {}
    if sawWQ then
        for id, q in pairs(ns.db.quests) do
            if seen[id] or char.completed[id] or q.special then
                -- Special Assignments unlock by doing 3 WQs in the zone, which
                -- the plan's own zone run does; never treat them as locked.
                char.locked[id] = nil
            elseif q.firstSeen and q.firstSeen < now - LOCK_GRACE
                and q.wpMapID and mapLoaded[q.wpMapID] then
                char.locked[id] = q.expiresAt
            end
        end
    end

    do
        local loaded, kept, sa = 0, 0, 0
        for _ in pairs(mapLoaded) do loaded = loaded + 1 end
        for id in pairs(seen) do
            local q = ns.db.quests[id]
            if q and q.lastSeen == now then
                kept = kept + 1
                if q.special then sa = sa + 1 end
            end
        end
        local nlocked = 0
        for _ in pairs(char.locked or {}) do nlocked = nlocked + 1 end
        Log("scan(%s, %s) %s: maps with data %d/%d, quests seen %d, kept %d (SA %d), locked SA POIs %d, rewards loading %d, locked %d, unlocked=%s, empty=%s",
            tostring(reason), full and "full" or "quick", tostring(ns.charKey), loaded, #mapList, (function()
                local n = 0; for _ in pairs(seen) do n = n + 1 end; return n end)(),
            kept, sa, poiSA, pending, nlocked, tostring(char.wqUnlocked), tostring(char.scanEmpty))
    end

    -- for the "still loading rewards" tip
    ns.db.pendingRewards = { count = pending, at = now }

    if pending > 0 and retries < MAX_RETRIES then
        retries = retries + 1
        Schedule(RETRY_DELAYS[retries], "retry")
    elseif pending == 0 then
        retries = 0
    end

    if manual then
        local n = 0
        for _ in pairs(ns.db.quests) do n = n + 1 end
        ns.print(string.format("Scan done: %d gold quest(s) known%s.", n,
            pending > 0 and (", " .. pending .. " still loading rewards") or ""))
    end
    ns:Fire("DATA_UPDATED")
end

---------------------------------------------------------------------------
-- /goldwq debug: list every quest the client reports on the Midnight maps and
-- what the scanner does with it (also records it, like a normal scan).
---------------------------------------------------------------------------
function Scanner.Debug()
    if not ns.db then return end
    if InCombatLockdown() then ns.print("Not in combat."); return end
    local now = ns.now()
    local mapSet, mapList = BuildMapSet()
    local seen, total, specials = {}, 0, 0
    local inInstance, instanceType = false, nil
    if IsInInstance then inInstance, instanceType = IsInInstance() end
    local mapNow = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    ns.Log("=== debug scan: player map %s (%s), origin=%s, instance=%s/%s ===", tostring(mapNow),
        tostring(mapNow and api.GetMapName(mapNow)), tostring(mapNow and MapOrigin(mapNow)),
        tostring(inInstance), tostring(instanceType))
    -- the player's map parent chain, to place unknown areas
    do
        local chain, id = {}, mapNow
        for _ = 1, 12 do
            if not id then break end
            local info = C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(id)
            if not info then break end
            chain[#chain + 1] = string.format("%d %s (type %s)", id, tostring(info.name), tostring(info.mapType))
            if not info.parentMapID or info.parentMapID == 0 then break end
            id = info.parentMapID
        end
        if #chain > 0 then ns.Log("map chain: %s", table.concat(chain, " < ")) end
    end
    for _, mapID in ipairs(mapList) do
        local list = api.GetQuestsOnMap(mapID)
        if type(list) ~= "table" then
            ns.Log("map %d %s: no data (nil)", mapID, api.GetMapName(mapID) or "?")
        elseif #list == 0 then
            ns.Log("map %d %s: 0 quests", mapID, api.GetMapName(mapID) or "?")
        else
            ns.Log("map %d %s: %d quests", mapID, api.GetMapName(mapID) or "?", #list)
            for _, entry in ipairs(list) do
                local id = entry and entry.questID
                if id and not seen[id] then
                    seen[id] = true
                    total = total + 1
                    local special, flags, title = Inspect(entry)
                    local info = api.GetTagInfo(id)
                    local tag = (info and info.worldQuestType) or entry.questTagType
                    local left = api.GetTimeLeftSeconds(id)
                    local money = api.GetRewardMoney(id)
                    local ok, reason = Wanted(entry, mapSet)
                    if ok then
                        local pok, _, _, r = pcall(ProcessEntry, entry, now, mapID)
                        reason = pok and r or "error"
                    end
                    if special then specials = specials + 1 end
                    ns.Log("  %d %s%s | wq=%s tag=%s left=%s gold=%s -> %s",
                        id, special and "[SA] " or "", tostring(title or "?"),
                        api.IsWorldQuest(id) and "y" or "n", tostring(tag),
                        left and ns.FormatTimeLeft(left) or "nil",
                        money and ns.Planner.GoldText(money) or "nil", tostring(reason))
                end
            end
        end
    end
    -- map POIs (locked Special Assignments show up here, not as quests)
    local seenPoi = {}
    for _, mapID in ipairs(mapList) do
        local pois = api.GetAreaPOIsForMap(mapID)
        local lines = {}
        for _, poiID in ipairs(pois) do
            if not seenPoi[poiID] then
                seenPoi[poiID] = true
                local info = api.GetAreaPOIInfo(mapID, poiID)
                if info then
                    lines[#lines + 1] = string.format("  poi %d %s%s | atlas=%s locked=%s left=%s widget=%s",
                        poiID, IsSpecialPOI(info) and "[SA] " or "", tostring(info.name),
                        tostring(info.atlasName), tostring(info.isLocked),
                        tostring(api.GetAreaPOISecondsLeft(poiID)), tostring(info.widgetSetID))
                end
            end
        end
        if #lines > 0 then
            ns.Log("map %d %s: %d POIs", mapID, api.GetMapName(mapID) or "?", #lines)
            for _, l in ipairs(lines) do ns.Log("%s", l) end
        end
    end

    -- Full detail for Special Assignment POIs: every info field, plus the
    -- text of any UI widgets attached to them (the map tooltip's timer has
    -- to come from somewhere).
    local dumped = {}
    for _, mapID in ipairs(mapList) do
        for _, poiID in ipairs(api.GetAreaPOIsForMap(mapID)) do
            local info = not dumped[poiID] and api.GetAreaPOIInfo(mapID, poiID)
            if info and IsSpecialPOI(info) then
                dumped[poiID] = true
                ns.Log("SA poi %d detail:", poiID)
                local timed, hideTimer
                if C_AreaPoiInfo and C_AreaPoiInfo.IsAreaPOITimed then
                    local ok, a, b = pcall(C_AreaPoiInfo.IsAreaPOITimed, poiID)
                    if ok then timed, hideTimer = a, b end
                end
                local left, src = SATimeLeft(info, poiID)
                ns.Log("    IsAreaPOITimed = %s (hideTimer %s); time left used: %s (%s)",
                    tostring(timed), tostring(hideTimer), ns.FormatTimeLeft(left), src)
                for _, id in ipairs(SAQuestIDs(info.name) or {}) do
                    ns.Log("    quest %d: timeLeft=%s completed=%s worldQuest=%s", id,
                        tostring(api.GetTimeLeftSeconds(id)), tostring(api.IsCompleted(id)),
                        tostring(api.IsWorldQuest(id)))
                end
                local keys = {}
                for k in pairs(info) do keys[#keys + 1] = tostring(k) end
                table.sort(keys)
                for _, k in ipairs(keys) do
                    local v = info[k]
                    if type(v) == "table" and v.GetXY then
                        local ok, x, y = pcall(v.GetXY, v)
                        v = ok and string.format("(%.3f, %.3f)", x or 0, y or 0) or "vector"
                    end
                    ns.Log("    %s = %s", k, tostring(v))
                end
                for _, k in ipairs(keys) do
                    local setID = info[k]
                    if type(setID) == "number" and k:lower():find("widget", 1, true) then
                        ns.DumpWidgetSet(k, setID)
                    end
                end
            end
        end
    end
    pcall(ScanSpecialPOIs, mapList, now)

    local known = 0
    for _, q in pairs(ns.db.quests) do if q.special then known = known + 1 end end
    local summary = string.format("debug: %d quests listed, %d look like Special Assignments, %d Special Assignments stored.",
        total, specials, known)
    ns.Log("%s", summary)
    ns.print(summary)
    ns:Fire("DATA_UPDATED")
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
-- A world quest turned in counts toward its zone's Special Assignment
-- unlock (world bosses, Lair and Prey quests don't): lower this character's count right away,
-- then rescan shortly to read the real count from the map tooltip.
-- Works for any world quest, gold or not. Returns true if a count changed.
local function CountTowardUnlock(char, questID)
    if not (char.saNeed and next(char.saNeed)) then return false end
    if not api.IsWorldQuest(questID) then return false end
    local info = api.GetTagInfo(questID)
    local wt = info and info.worldQuestType
    local title = api.GetQuestTitle(questID)
    if wt == TAG.WorldBoss or (info and info.tagID == TAG.WorldBoss)
        or (type(title) == "string" and (title:sub(1, 5) == "Lair:" or title:sub(1, 5) == "Prey:")) then
        return false
    end
    local mapID = api.GetQuestZoneID(questID)
    local rec = ns.db.quests[questID]
    local _, zone = TopZone(mapID)
    zone = zone or (rec and (rec.zoneKey or rec.zone)) or (doable[questID] and doable[questID].zoneKey)
    if not zone then return false end
    local changed = false
    for key, n in pairs(char.saNeed) do
        local sa = ns.db.quests[key]
        if type(n) == "number" and n > 0 and sa and (sa.zoneKey or sa.zone) == zone then
            char.saNeed[key] = n - 1
            changed = true
            Log("SA %s: %d -> %d after turning in %s", tostring(sa.title), n, n - 1, tostring(title or questID))
        end
    end
    return changed
end
Scanner._CountTowardUnlock = CountTowardUnlock

local function OnTurnedIn(questID, moneyReward)
    if not ns.db then return end
    local q = ns.db.quests[questID]
    local char = ns.RegisterCurrentChar()
    local counted = CountTowardUnlock(char, questID)
    doable[questID] = nil
    if counted then
        ns:Fire("DATA_UPDATED")
        Schedule(3, "turnin") -- confirm from the map tooltip
    end
    if q then
        char.completed[questID] = q.expiresAt
        -- today's progress (all alts): the gold this turn-in paid
        local copper = (type(moneyReward) == "number" and moneyReward > 0) and moneyReward or (q.gold or 0)
        if copper > 0 then
            local now = ns.now()
            ns.Planner.RecordProgress(ns.db, now, now + api.GetSecondsUntilDailyReset(), copper)
            Log("progress: %s +%s", tostring(q.title), ns.Planner.GoldText(copper))
        end
        ns:Fire("DATA_UPDATED")
    elseif Scanner.IsTimeable(questID) then
        -- not stored yet (its reward hadn't loaded): still note it's done, or
        -- this alt gets planned for it once another alt finds it
        char.completed = char.completed or {}
        char.completed[questID] = ns.now() + (api.GetTimeLeftSeconds(questID) or 86400)
    end
end

local function Throttled(reason)
    if GetTime() - lastScan > MIN_INTERVAL then Schedule(2, reason) end
end

-- Opening the world map loads quest reward data, so rescan then (quick,
-- and at most every 15s): gold quests stuck at "rewards loading" show up.
local MAP_RESCAN_GAP = 15
local mapHooked = false
local function HookWorldMap()
    if mapHooked or not WorldMapFrame or not WorldMapFrame.HookScript then return end
    mapHooked = true
    WorldMapFrame:HookScript("OnShow", function()
        if ns.db and GetTime() - lastScan > MAP_RESCAN_GAP then Schedule(1, "map") end
    end)
end

local f = CreateFrame("Frame")
f:RegisterEvent("ADDON_LOADED")
f:RegisterEvent("PLAYER_ENTERING_WORLD")
f:RegisterEvent("QUEST_LOG_UPDATE")
f:RegisterEvent("ZONE_CHANGED_NEW_AREA")
f:RegisterEvent("PLAYER_UPDATE_RESTING")
f:RegisterEvent("QUEST_TURNED_IN")
f:RegisterEvent("QUEST_DATA_LOAD_RESULT")
f:RegisterEvent("PLAYER_REGEN_ENABLED")
f:SetScript("OnEvent", function(_, event, arg1, arg2, arg3)
    if event == "ADDON_LOADED" then
        -- the world map's code can load after this addon
        if arg1 == "Blizzard_WorldMap" then HookWorldMap() end
        return
    end
    if not ns.db then return end
    if event == "PLAYER_ENTERING_WORLD" then
        HookWorldMap()
        Schedule(5, "login")
    elseif event == "QUEST_LOG_UPDATE" then
        Throttled("quest log")
    elseif event == "PLAYER_UPDATE_RESTING" then
        -- entering / leaving a city or inn changes "(you're here)"
        local ok, changed = pcall(UpdateHere)
        if ok and changed then ns:Fire("DATA_UPDATED") end
    elseif event == "ZONE_CHANGED_NEW_AREA" then
        -- the plan puts the zone you're in first: update it right away
        local ok, changed = pcall(UpdateHere)
        if ok and changed then ns:Fire("DATA_UPDATED") end
        -- an alt with no quest data yet rescans on every zone change
        local c = ns.charKey and ns.db.chars[ns.charKey]
        if c and (c.scanEmpty or not c.wqUnlocked) then
            Schedule(3, "zone")
        else
            Throttled("zone")
        end
    elseif event == "QUEST_TURNED_IN" then
        -- QUEST_TURNED_IN: questID, xpReward, moneyReward
        OnTurnedIn(arg1, arg3)
    elseif event == "QUEST_DATA_LOAD_RESULT" then
        -- reward data may have arrived: rescan ahead of a slow retry, but not
        -- for every one of a burst of these
        if retries > 0 and retries < MAX_RETRIES and GetTime() - lastScan > LOADED_GAP then
            Schedule(1, "loaded")
        end
    elseif event == "PLAYER_REGEN_ENABLED" then
        if deferred then
            deferred = false
            Schedule(1, "regen")
        end
    end
end)
