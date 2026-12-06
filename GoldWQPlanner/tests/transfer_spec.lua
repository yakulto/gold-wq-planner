-- Plain Lua tests for Transfer.lua (export / import) with the WoW API stubbed.
-- Run from the addon folder:  lua tests/transfer_spec.lua
local base = (arg and arg[0] or ""):match("^(.*)[/\\]") or "."

local passed, failed = 0, 0
local function check(cond, msg)
    if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. msg) end
end

local fired = 0
local ns = {
    now = function() return 1000000 end,
    Fire = function() fired = fired + 1 end,
    print = function() end,
}
assert(loadfile(base .. "/../Transfer.lua"))("GoldWQPlanner", ns)
local T = ns.Transfer

-- 1. serialization round trip (nested tables, negative / float / big numbers,
--    strings with separators and pipes, booleans)
do
    local v = { a = 1, b = "x:y;{}|cffff", [91796] = { avg = 141.01816666666, n = 2 },
                [-8612] = true, f = false, big = 123456789012345, nested = { { 1, 2 }, { s = "" } } }
    local back = T._Deserialize(T._Serialize(v))
    check(back and back.a == 1 and back.b == "x:y;{}|cffff", "strings and numbers survive")
    check(back[91796] and math.abs(back[91796].avg - 141.01816666666) < 1e-9 and back[91796].n == 2, "numeric keys and floats")
    check(back[-8612] == true and back.f == false, "negative keys and booleans")
    check(back.big == 123456789012345, "big numbers")
    check(back.nested[1][2] == 2 and back.nested[2].s == "", "nested tables, empty string")
    check(T._Deserialize("{s5:abc") == nil, "truncated data rejected")
    check(T._Deserialize("{n1;n2;}x") == nil, "trailing data rejected")
    check(T._Deserialize("print('hi')") == nil, "code is not data")
end

-- 2. base64 round trip, all byte values and padding lengths
do
    local all = {}
    for i = 0, 255 do all[#all + 1] = string.char(i) end
    local s = table.concat(all)
    for _, sample in ipairs({ s, "a", "ab", "abc", "" }) do
        check(T._Dec64(T._Enc64(sample)) == sample, "base64 round trip (" .. #sample .. " bytes)")
    end
    check(T._Dec64("abc") == nil, "bad base64 length rejected")
end

-- 3. export -> decode (no C_EncodingUtil: uncompressed "b" format)
do
    local db = { settings = { minGold = 5 }, chars = { ["A-R"] = { level = 90, lastScan = 5 } },
                 quests = { [1] = { title = "Q", gold = 100, lastSeen = 5 } }, ui = { x = 1 },
                 debugLog = { "secret" } }
    local str = T.Export(db)
    check(str:sub(1, 8) == "GWQP1:b:", "uncompressed export prefix")
    local data = T.Decode("  " .. str:sub(1, 20) .. "\n" .. str:sub(21) .. "  ")
    check(data and data.settings.minGold == 5 and data.chars["A-R"].level == 90, "decodes (whitespace ignored)")
    check(data and data.ui == nil and data.debugLog == nil, "ui and debug log not exported")
    check(T.Decode("hello") == nil, "non-export rejected")
    check(T.Decode("GWQP1:b:!!!!") == nil, "damaged export rejected")
    check(T.Decode("GWQP1:z:AAAA") == nil, "compressed export needs C_EncodingUtil")
end

-- 4. merge rules
do
    local db = {
        settings = { minGold = 1, paused = false },
        chars = { ["A-R"] = { level = 90, lastScan = 100, tag = "local" },
                  ["B-R"] = { level = 90, lastScan = 300, tag = "local" } },
        quests = { [1] = { lastSeen = 100, firstSeen = 50, gold = 1 },
                   [2] = { lastSeen = 300, firstSeen = 300, gold = 2 } },
        timing = { overall = { n = 5, avg = 100 }, quests = { [1] = { n = 1, avg = 60 } } },
        hiddenQuests = { [7] = true },
        progress = { resetAt = 10, gold = 50 },
    }
    local data = {
        settings = { minGold = 9, paused = true },
        chars = { ["A-R"] = { level = 90, lastScan = 200, tag = "import" },   -- newer
                  ["B-R"] = { level = 90, lastScan = 250, tag = "import" },   -- older
                  ["C-R"] = { level = 80, lastScan = 10, tag = "import" } },  -- new
        quests = { [1] = { lastSeen = 200, firstSeen = 150, gold = 10 },        -- newer
                   [2] = { lastSeen = 200, firstSeen = 100, gold = 20 },        -- older, earlier firstSeen
                   [3] = { lastSeen = 200, firstSeen = 200, gold = 30 } },      -- new
        timing = { overall = { n = 3, avg = 999 }, gap = { n = 4, avg = 40 },
                   quests = { [1] = { n = 4, avg = 70 }, [9] = { n = 1, avg = 30 } } },
        hiddenQuests = { [8] = true },
        progress = { resetAt = 10, gold = 80 },
    }
    local s = T.Merge(db, data)
    check(db.chars["A-R"].tag == "import", "newer alt scan wins")
    check(db.chars["B-R"].tag == "local", "older imported alt ignored")
    check(db.chars["C-R"] and db.chars["C-R"].tag == "import", "new alt added")
    check(s.charsNew == 1 and s.charsUpdated == 1, "alt summary")
    check(db.quests[1].gold == 10 and db.quests[1].firstSeen == 50, "newer quest wins, earliest firstSeen kept")
    check(db.quests[2].gold == 2 and db.quests[2].firstSeen == 100, "older quest ignored, earlier firstSeen taken")
    check(db.quests[3] and db.quests[3].gold == 30, "new quest added")
    check(s.questsNew == 1 and s.questsUpdated == 1, "quest summary")
    check(db.timing.overall.avg == 100, "timing: more samples kept (local)")
    check(db.timing.gap and db.timing.gap.n == 4, "timing: missing average taken")
    check(db.timing.quests[1].avg == 70 and db.timing.quests[9], "timing per quest: more samples wins")
    check(db.hiddenQuests[7] and db.hiddenQuests[8], "hidden quests combined")
    check(db.settings.minGold == 9 and db.settings.paused == true, "settings from the import")
    check(db.progress.gold == 80, "today's progress: same reset, more gold")
end

-- 5. Import end to end
do
    ns.db = { chars = {}, quests = {} }
    local src = { chars = { ["Z-R"] = { level = 90, lastScan = 1 } }, quests = {} }
    local before = fired
    local ok, msg = T.Import(T.Export(src))
    check(ok and ns.db.chars["Z-R"], "import adds the alt")
    check(msg and msg:find("1 new"), "import message")
    check(fired > before, "plan refreshed after import")
    local ok2 = T.Import("garbage")
    check(not ok2, "garbage import fails cleanly")
end

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
