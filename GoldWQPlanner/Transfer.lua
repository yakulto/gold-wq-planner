-- Transfer.lua
-- Export / import the addon's data as a copy-paste string, to use it on
-- another machine (addons can't read or write files themselves).
--   /goldwq export -> a window with the string to copy
--   /goldwq import -> a window to paste it into; importing MERGES:
--     alts:    the newer scan wins (lastScan) for level, gold etc.; finished
--              quests and per-quest rewards are combined; your include /
--              priority choices stay
--     quests:  the newer sighting wins (lastSeen); earliest firstSeen kept
--     timing:  per average, the side with more samples
--     your quest times, hidden quests, learned SA IDs: combined (import wins)
--     settings: taken from the import; window positions stay local
--     Malformed fields are dropped, and the merge happens on a copy that
--     replaces your data only if it worked.
-- Format: "GWQP1:z:" + base64(compressed) when the client has
-- C_EncodingUtil, else "GWQP1:b:" + base64 (uncompressed). The payload is a
-- small self-made serialization (no code is ever run from an import).
local ADDON, ns = ...
local Transfer = {}
ns.Transfer = Transfer

local PREFIX = "GWQP1:"
-- top-level keys carried over (ui, debug log, "here" etc. stay local)
local EXPORT_KEYS = { "settings", "chars", "quests", "timing", "manualMinutes",
    "hiddenQuests", "saLearned", "progress" }

---------------------------------------------------------------------------
-- Serialization: tables, strings, numbers, booleans
---------------------------------------------------------------------------
local function Ser(v, out)
    local t = type(v)
    if t == "number" then
        out[#out + 1] = "n" .. string.format("%.17g", v) .. ";"
    elseif t == "string" then
        out[#out + 1] = "s" .. #v .. ":" .. v
    elseif t == "boolean" then
        out[#out + 1] = v and "T" or "F"
    elseif t == "table" then
        out[#out + 1] = "{"
        for k, val in pairs(v) do
            local kt, vt = type(k), type(val)
            if (kt == "number" or kt == "string" or kt == "boolean")
                and (vt == "number" or vt == "string" or vt == "boolean" or vt == "table") then
                Ser(k, out)
                Ser(val, out)
            end
        end
        out[#out + 1] = "}"
    end
end

local function Serialize(v)
    local out = {}
    Ser(v, out)
    return table.concat(out)
end
Transfer._Serialize = Serialize

-- returns value, nextPos; errors on malformed input (caller pcalls)
local function Des(s, pos, depth)
    if depth > 30 then error("too deep") end
    local c = s:sub(pos, pos)
    if c == "n" then
        local e = s:find(";", pos, true)
        if not e then error("bad number") end
        local n = tonumber(s:sub(pos + 1, e - 1))
        if not n then error("bad number") end
        return n, e + 1
    elseif c == "s" then
        local colon = s:find(":", pos, true)
        if not colon then error("bad string") end
        local len = tonumber(s:sub(pos + 1, colon - 1))
        if not len or len < 0 then error("bad string") end
        local str = s:sub(colon + 1, colon + len)
        if #str ~= len then error("truncated string") end
        return str, colon + len + 1
    elseif c == "T" then
        return true, pos + 1
    elseif c == "F" then
        return false, pos + 1
    elseif c == "{" then
        local t = {}
        pos = pos + 1
        while true do
            if pos > #s then error("unterminated table") end
            if s:sub(pos, pos) == "}" then return t, pos + 1 end
            local k, v
            k, pos = Des(s, pos, depth + 1)
            v, pos = Des(s, pos, depth + 1)
            t[k] = v
        end
    end
    error("bad data at " .. pos)
end

local function Deserialize(s)
    local ok, v, nextPos = pcall(Des, s, 1, 0)
    if not ok then return nil, tostring(v) end
    if nextPos ~= #s + 1 then return nil, "trailing data" end
    return v
end
Transfer._Deserialize = Deserialize

---------------------------------------------------------------------------
-- Base64 (pure Lua 5.1, no bit library) for clients without C_EncodingUtil
---------------------------------------------------------------------------
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64INV = {}
for i = 1, 64 do B64INV[B64:sub(i, i)] = i - 1 end

local function Enc64(s)
    local out = {}
    for i = 1, #s, 3 do
        local a, b, c = s:byte(i, i + 2)
        local n = a * 65536 + (b or 0) * 256 + (c or 0)
        local c1 = math.floor(n / 262144) % 64
        local c2 = math.floor(n / 4096) % 64
        local c3 = math.floor(n / 64) % 64
        local c4 = n % 64
        out[#out + 1] = B64:sub(c1 + 1, c1 + 1) .. B64:sub(c2 + 1, c2 + 1)
            .. (b and B64:sub(c3 + 1, c3 + 1) or "=") .. (c and B64:sub(c4 + 1, c4 + 1) or "=")
    end
    return table.concat(out)
end

local function Dec64(s)
    s = s:gsub("[^%w%+/=]", "")
    if #s % 4 ~= 0 then return nil end
    local out = {}
    for i = 1, #s, 4 do
        local q = s:sub(i, i + 3)
        local v1, v2 = B64INV[q:sub(1, 1)], B64INV[q:sub(2, 2)]
        local p3, p4 = q:sub(3, 3), q:sub(4, 4)
        local v3, v4 = B64INV[p3], B64INV[p4]
        if not (v1 and v2) or (not v3 and p3 ~= "=") or (not v4 and p4 ~= "=") then return nil end
        local n = v1 * 262144 + v2 * 4096 + (v3 or 0) * 64 + (v4 or 0)
        local a, b, c = math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256
        out[#out + 1] = string.char(a)
        if p3 ~= "=" then out[#out + 1] = string.char(b) end
        if p4 ~= "=" then out[#out + 1] = string.char(c) end
    end
    return table.concat(out)
end
Transfer._Enc64, Transfer._Dec64 = Enc64, Dec64

local function EU() return C_EncodingUtil end

---------------------------------------------------------------------------
-- Export / import strings
---------------------------------------------------------------------------
function Transfer.Export(db)
    local data = { exportedAt = ns.now and ns.now() or nil }
    for _, k in ipairs(EXPORT_KEYS) do data[k] = db[k] end
    local raw = Serialize(data)
    local eu = EU()
    if eu and eu.CompressString and eu.EncodeBase64 then
        local ok, packed = pcall(eu.CompressString, raw)
        if ok and type(packed) == "string" then
            local ok2, b64 = pcall(eu.EncodeBase64, packed)
            if ok2 and type(b64) == "string" then return PREFIX .. "z:" .. b64 end
        end
    end
    return PREFIX .. "b:" .. Enc64(raw)
end

-- Returns the data table, or nil and a reason.
function Transfer.Decode(str)
    if type(str) ~= "string" then return nil, "nothing pasted" end
    str = str:gsub("%s", "")
    local mode, body = str:match("^GWQP1:(%a):(.+)$")
    if not mode then return nil, "not a Gold WQ Planner export" end
    local raw
    if mode == "z" then
        local eu = EU()
        if not (eu and eu.DecodeBase64 and eu.DecompressString) then
            return nil, "this client can't read compressed exports"
        end
        local ok, packed = pcall(eu.DecodeBase64, body)
        if not ok or type(packed) ~= "string" then return nil, "damaged export (base64)" end
        local ok2, r = pcall(eu.DecompressString, packed)
        if not ok2 or type(r) ~= "string" then return nil, "damaged export (compression)" end
        raw = r
    elseif mode == "b" then
        raw = Dec64(body)
        if not raw then return nil, "damaged export (base64)" end
    else
        return nil, "unknown export format"
    end
    local data, err = Deserialize(raw)
    if type(data) ~= "table" then return nil, "damaged export (" .. tostring(err or "data") .. ")" end
    return data
end

---------------------------------------------------------------------------
-- Sanitising: an import is data from outside, so keep only well-typed fields
---------------------------------------------------------------------------
local function IsNum(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function IsScalar(v)
    local t = type(v)
    return t == "string" or t == "boolean" or (t == "number" and IsNum(v))
end

local function KeyOK(k)
    return type(k) == "string" or IsNum(k)
end

-- table of key -> value where every value has valType ("any" = any scalar)
local function CleanMap(t, valType)
    local out = {}
    if type(t) ~= "table" then return out end
    for k, v in pairs(t) do
        if KeyOK(k) then
            if valType == "any" then
                if IsScalar(v) then out[k] = v end
            elseif valType == "number" then
                if IsNum(v) then out[k] = v end
            elseif type(v) == valType then
                out[k] = v
            end
        end
    end
    return out
end

-- a record: fields in `types` must have that type (else dropped); other
-- scalar fields are kept; other tables are dropped unless named in `maps`
-- (name -> value type) or `flat` (name -> true, a flat table of scalars)
local function CleanRecord(t, types, maps, flat)
    local out = {}
    for k, v in pairs(t) do
        if type(k) == "string" then
            local want = types[k]
            if maps and maps[k] then
                if type(v) == "table" then out[k] = CleanMap(v, maps[k]) end
            elseif flat and flat[k] then
                if type(v) == "table" then out[k] = CleanMap(v, "any") end
            elseif want then
                if want == "number" then
                    if IsNum(v) then out[k] = v end
                elseif type(v) == want then
                    out[k] = v
                end
            elseif IsScalar(v) then
                out[k] = v
            end
        end
    end
    return out
end

local CHAR_TYPES = { level = "number", maxLevel = "number", gold = "number", lastScan = "number",
    name = "string", realm = "string", class = "string", priority = "string",
    wqUnlocked = "boolean", include = "boolean" }
local CHAR_MAPS = { completed = "number", locked = "number", rewards = "number", saNeed = "number" }
local CHAR_FLAT = { timing = true }
local QUEST_TYPES = { gold = "number", lastSeen = "number", firstSeen = "number", expiresAt = "number",
    mapID = "number", wpMapID = "number", x = "number", y = "number", title = "string",
    lowGold = "boolean", special = "boolean" }
local PROGRESS_TYPES = { resetAt = "number", gold = "number", quests = "number" }

local function CleanRecords(src, keyType, types, maps, flat)
    local out = {}
    if type(src) ~= "table" then return out end
    for k, v in pairs(src) do
        if (keyType == "string" and type(k) == "string" or keyType ~= "string" and KeyOK(k))
            and type(v) == "table" then
            out[k] = CleanRecord(v, types, maps, flat)
        end
    end
    return out
end

-- Returns a fresh table holding only the well-typed parts of an imported
-- data table. Never errors.
local function Sanitize(data)
    local out = {}
    if type(data) ~= "table" then return out end
    out.chars = CleanRecords(data.chars, "string", CHAR_TYPES, CHAR_MAPS, CHAR_FLAT)
    out.quests = CleanRecords(data.quests, "any", QUEST_TYPES, { owners = "boolean" })
    if type(data.timing) == "table" then
        local T, I = {}, data.timing
        for _, k in ipairs({ "overall", "gap", "zone", "login" }) do
            if type(I[k]) == "table" then T[k] = CleanMap(I[k], "any") end
        end
        T.quests = {}
        if type(I.quests) == "table" then
            for id, st in pairs(I.quests) do
                if KeyOK(id) and type(st) == "table" then T.quests[id] = CleanMap(st, "any") end
            end
        end
        out.timing = T
    end
    out.manualMinutes = CleanMap(data.manualMinutes, "number")
    out.hiddenQuests = CleanMap(data.hiddenQuests, "boolean")
    out.saLearned = {}
    if type(data.saLearned) == "table" then
        for title, ids in pairs(data.saLearned) do
            if type(title) == "string" and type(ids) == "table" then
                local inner = {}
                for id, v in pairs(ids) do
                    if IsNum(id) and v == true then inner[id] = true end
                end
                out.saLearned[title] = inner
            end
        end
    end
    if type(data.settings) == "table" then
        local defaults = ns.Planner and ns.Planner.DEFAULT_SETTINGS
        out.settings = {}
        for k, v in pairs(data.settings) do
            if type(k) == "string" and IsScalar(v) then
                -- known keys must match the default's type; unknown keys
                -- are dropped (every setting the addon saves has a default)
                if defaults == nil or (defaults[k] ~= nil and type(defaults[k]) == type(v)) then
                    out.settings[k] = v
                end
            end
        end
    end
    if type(data.progress) == "table" then
        out.progress = CleanRecord(data.progress, PROGRESS_TYPES)
    end
    return out
end
Transfer._Sanitize = Sanitize

---------------------------------------------------------------------------
-- Merge
---------------------------------------------------------------------------
local function MoreSamples(a, b)
    if type(b) ~= "table" then return a end
    if type(a) ~= "table" then return b end
    return ((b.n or 0) > (a.n or 0)) and b or a
end

-- a quest only a low-level alt saw: listed, but no real gold known
local function WeakGold(q)
    return q.lowGold and (q.gold or 0) == 0
end

-- A completion is id -> the quest's expiry (Prune drops it 10 minutes after).
-- Skip one that is already stale, or that belongs to an earlier run of a
-- repeating quest (the stored quest now expires later than the completion;
-- by hours, as a Special Assignment's time is only known to about an hour).
local SAME_RUN = 2 * 3600
local function CompletionValid(id, exp, now, quests)
    if type(exp) ~= "number" then return false end
    if now and exp < now - 600 then return false end
    local q = quests and quests[id]
    if type(q) == "table" and type(q.expiresAt) == "number" and q.expiresAt > exp + SAME_RUN then
        return false
    end
    return true
end

-- fields of an alt that are combined rather than taken from the newer scan
local CHAR_COMBINED = { completed = true, rewards = true, include = true, priority = true, timing = true }

local function MergeChar(mine, c, now, quests)
    local newer = (c.lastScan or 0) > (mine.lastScan or 0)
    if newer then
        for k, v in pairs(c) do
            if not CHAR_COMBINED[k] then mine[k] = v end
        end
        mine.scanEmpty = c.scanEmpty -- cleared by a good scan
    end
    if type(c.completed) == "table" then
        if type(mine.completed) ~= "table" then mine.completed = {} end
        for id, exp in pairs(c.completed) do
            if CompletionValid(id, exp, now, quests)
                and (type(mine.completed[id]) ~= "number" or exp > mine.completed[id]) then
                mine.completed[id] = exp
            end
        end
    end
    if type(c.rewards) == "table" then
        if type(mine.rewards) ~= "table" then mine.rewards = {} end
        for id, v in pairs(c.rewards) do
            if newer or mine.rewards[id] == nil then mine.rewards[id] = v end
        end
    end
    if mine.include == nil then mine.include = c.include end
    if mine.priority == nil then mine.priority = c.priority end
    local t = MoreSamples(mine.timing, c.timing)
    if t ~= nil then mine.timing = t end
    return newer
end

-- Merges imported data into db. Returns a summary table.
function Transfer.Merge(db, data)
    local sum = { charsNew = 0, charsUpdated = 0, questsNew = 0, questsUpdated = 0 }
    local now = ns.now and ns.now() or nil
    if type(db.chars) ~= "table" then db.chars = {} end
    if type(db.quests) ~= "table" then db.quests = {} end
    for id, q in pairs(type(data.quests) == "table" and data.quests or {}) do
        if type(q) == "table" then
            local mine = db.quests[id]
            if type(mine) ~= "table" then
                db.quests[id] = q
                sum.questsNew = sum.questsNew + 1
            else
                local first = math.min(mine.firstSeen or math.huge, q.firstSeen or math.huge)
                local importNewer = (q.lastSeen or 0) > (mine.lastSeen or 0)
                local winner, other = mine, q
                if importNewer then winner, other = q, mine end
                -- a low-level alt's sighting has no gold: don't let it zero
                -- a real amount (and the reverse: real gold fills in a gap)
                if WeakGold(winner) and (other.gold or 0) > 0 and not WeakGold(other) then
                    winner.gold = other.gold
                    winner.lowGold = other.lowGold
                end
                if importNewer then
                    db.quests[id] = q
                    sum.questsUpdated = sum.questsUpdated + 1
                end
                if first ~= math.huge then db.quests[id].firstSeen = first end
            end
        end
    end
    for key, c in pairs(type(data.chars) == "table" and data.chars or {}) do
        if type(c) == "table" then
            local mine = db.chars[key]
            if type(mine) ~= "table" then
                db.chars[key] = c
                sum.charsNew = sum.charsNew + 1
            elseif MergeChar(mine, c, now, db.quests) then
                sum.charsUpdated = sum.charsUpdated + 1
            end
        end
    end
    if type(data.timing) == "table" then
        if type(db.timing) ~= "table" then db.timing = {} end
        local T, I = db.timing, data.timing
        for _, k in ipairs({ "overall", "gap", "zone", "login" }) do
            T[k] = MoreSamples(T[k], I[k])
        end
        if type(T.quests) ~= "table" then T.quests = {} end
        for id, st in pairs(type(I.quests) == "table" and I.quests or {}) do
            T.quests[id] = MoreSamples(T.quests[id], st)
        end
    end
    for _, k in ipairs({ "manualMinutes", "hiddenQuests" }) do
        if type(data[k]) == "table" then
            if type(db[k]) ~= "table" then db[k] = {} end
            for id, v in pairs(data[k]) do db[k][id] = v end
        end
    end
    if type(data.saLearned) == "table" then
        -- title -> { [questID] = true }: merge the inner tables
        if type(db.saLearned) ~= "table" then db.saLearned = {} end
        for title, ids in pairs(data.saLearned) do
            if type(ids) == "table" then
                if type(db.saLearned[title]) ~= "table" then db.saLearned[title] = {} end
                for id, v in pairs(ids) do db.saLearned[title][id] = v end
            end
        end
    end
    if type(data.settings) == "table" then
        if type(db.settings) ~= "table" then db.settings = {} end
        for k, v in pairs(data.settings) do db.settings[k] = v end
    end
    local p, ip = db.progress, data.progress
    if type(ip) == "table" and (type(p) ~= "table" or (ip.resetAt or 0) > (p.resetAt or 0)
        or ((ip.resetAt or 0) == (p.resetAt or 0) and (ip.gold or 0) > (p.gold or 0))) then
        db.progress = ip
    end
    return sum
end

local function DeepCopy(v, depth)
    if type(v) ~= "table" then return v end
    if depth > 12 then error("data too deep") end
    local out = {}
    for k, x in pairs(v) do out[k] = DeepCopy(x, depth + 1) end
    return out
end

-- Make dst hold exactly src's contents, keeping dst's own table (and those
-- of its subtables) so references held elsewhere stay valid.
local function SyncInto(dst, src)
    for k in pairs(dst) do
        if src[k] == nil then dst[k] = nil end
    end
    for k, v in pairs(src) do
        if type(v) == "table" and type(dst[k]) == "table" then
            SyncInto(dst[k], v)
        else
            dst[k] = v
        end
    end
end

-- Import a pasted string into the live data. Returns ok, message.
-- The merge runs on a copy and is swapped in only if it succeeded, so a bad
-- import leaves the data untouched.
function Transfer.Import(str)
    if not ns.db then return false, "addon data not loaded" end
    local data, err = Transfer.Decode(str)
    if not data then return false, err end
    local db = ns.db
    local ok, s, work = pcall(function()
        local clean = Sanitize(data)
        local w = {}
        for _, k in ipairs(EXPORT_KEYS) do w[k] = DeepCopy(db[k], 0) end
        return Transfer.Merge(w, clean), w
    end)
    if not ok then return false, "damaged export (" .. tostring(s) .. ")" end
    for _, k in ipairs(EXPORT_KEYS) do
        if type(work[k]) == "table" and type(db[k]) == "table" then
            SyncInto(db[k], work[k])
        else
            db[k] = work[k]
        end
    end
    if ns.Prune then pcall(ns.Prune, ns.now()) end
    ns:Fire("DATA_UPDATED")
    -- refresh this alt's own data (the import may have replaced its record)
    if ns.Scanner and ns.Scanner.Scan then pcall(ns.Scanner.Scan, "import") end
    return true, string.format("imported: %d new / %d updated alts, %d new / %d updated quests.",
        s.charsNew, s.charsUpdated, s.questsNew, s.questsUpdated)
end

---------------------------------------------------------------------------
-- Window (one for both: export shows the string, import takes a paste)
---------------------------------------------------------------------------
local win
local function Window()
    if win then return win end
    local skin = ns.UIH and ns.UIH.skin or function(_, f) return f end
    win = CreateFrame("Frame", "GoldWQPlannerTransferFrame", UIParent, "BasicFrameTemplateWithInset")
    tinsert(UISpecialFrames, "GoldWQPlannerTransferFrame")
    win:SetSize(560, 360)
    win:SetPoint("CENTER")
    win:SetFrameStrata("DIALOG")
    win:SetClampedToScreen(true)
    win:SetMovable(true)
    win:EnableMouse(true)
    win:RegisterForDrag("LeftButton")
    win:SetScript("OnDragStart", win.StartMoving)
    win:SetScript("OnDragStop", win.StopMovingOrSizing)
    skin("frame", win)
    if win.CloseButton then skin("close", win.CloseButton) end

    win.hint = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    win.hint:SetPoint("TOPLEFT", win, "TOPLEFT", 12, -30)
    win.hint:SetPoint("RIGHT", win, "RIGHT", -12, 0)
    win.hint:SetJustifyH("LEFT")

    local scroll = CreateFrame("ScrollFrame", nil, win, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", win, "TOPLEFT", 12, -60)
    scroll:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -32, 40)
    skin("scroll", scroll)
    local edit = CreateFrame("EditBox", nil, scroll)
    edit:SetMultiLine(true)
    edit:SetAutoFocus(false)
    edit:SetFontObject(ChatFontNormal)
    edit:SetWidth(500)
    edit:SetScript("OnEscapePressed", function() win:Hide() end)
    edit:SetScript("OnTextChanged", function(self, userInput)
        -- export is read-only: restore the text if typed into
        if userInput and win.mode == "export" and win.text then self:SetText(win.text) end
    end)
    scroll:SetScrollChild(edit)
    win.edit = edit

    local function button(text, x)
        local b = skin("button", CreateFrame("Button", nil, win, "UIPanelButtonTemplate"))
        b:SetSize(110, 22)
        b:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", x, 10)
        b:SetText(text)
        return b
    end
    win.selectBtn = button("Select all", 12)
    win.selectBtn:SetScript("OnClick", function() win.edit:SetFocus(); win.edit:HighlightText() end)
    win.importBtn = button("Import", 128)
    win.importBtn:SetScript("OnClick", function()
        local ok, msg = Transfer.Import(win.edit:GetText())
        ns.print(ok and ("|cff66dd66" .. msg .. "|r") or ("|cffff5050Import failed: " .. tostring(msg) .. "|r"))
        if ok then win:Hide() end
    end)
    win:Hide()
    return win
end

local function SetTitle(w, text)
    if w.SetTitle then w:SetTitle(text) elseif w.TitleText then w.TitleText:SetText(text) end
end

function Transfer.ShowExport()
    if InCombatLockdown and InCombatLockdown() then ns.print("Export opens after combat."); return end
    if not ns.db then return end
    local w = Window()
    w.mode = "export"
    SetTitle(w, "Gold WQ Planner - export")
    w.hint:SetText("Copy this (Select all, Ctrl+C) and on the other machine type /goldwq import and paste it. "
        .. "It holds your alts, quests, timings and settings.")
    w.text = Transfer.Export(ns.db)
    w.edit:SetText(w.text)
    w.importBtn:Hide()
    w:Show()
    w.edit:SetFocus()
    w.edit:HighlightText()
end

function Transfer.ShowImport()
    if InCombatLockdown and InCombatLockdown() then ns.print("Import opens after combat."); return end
    local w = Window()
    w.mode = "import"
    w.text = nil
    SetTitle(w, "Gold WQ Planner - import")
    w.hint:SetText("Paste an export (Ctrl+V), then click Import. It's merged with this machine's data: "
        .. "newer alt scans and quest sightings win, settings come from the import.")
    w.edit:SetText("")
    w.importBtn:Show()
    w:Show()
    w.edit:SetFocus()
end
