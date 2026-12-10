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

-- 6. alt merge: plain fields from the newer scan, completions / rewards combined
do
    local NOW = 1000000
    local db = { chars = { ["A-R"] = { level = 90, gold = 1, lastScan = 100, include = true,
                    completed = { [1] = NOW + 500, [2] = NOW + 900 }, rewards = { [5] = 10, [6] = 20 },
                    timing = { n = 5, ratio = 1.1 } },
                ["B-R"] = { level = 90, gold = 1, lastScan = 300, priority = nil,
                    completed = { [1] = NOW + 100 }, rewards = { [5] = 10 }, timing = { n = 1, ratio = 1 } } },
        quests = { [3] = { expiresAt = NOW + 86400, lastSeen = 1 } } }
    local data = { chars = {
        ["A-R"] = { level = 91, gold = 9, lastScan = 200, include = false, priority = "high",
            completed = { [1] = NOW + 800, [3] = NOW + 500, [4] = NOW - 5000 },
            rewards = { [5] = 99, [7] = 70 }, timing = { n = 2, ratio = 2 } },
        ["B-R"] = { level = 80, gold = 9, lastScan = 250, include = true, priority = "low",
            completed = { [8] = NOW + 100 }, rewards = { [5] = 99, [9] = 5 }, timing = { n = 7, ratio = 3 } } },
        quests = {} }
    T.Merge(db, data)
    local a, b = db.chars["A-R"], db.chars["B-R"]
    check(a.level == 91 and a.gold == 9 and a.lastScan == 200, "newer import: plain fields taken")
    check(a.include == true and a.priority == "high", "local include kept, missing priority taken")
    check(a.completed[1] == NOW + 800 and a.completed[2] == NOW + 900, "completed: later time kept, local-only kept")
    check(a.completed[4] == nil, "completed: stale import entry dropped")
    check(a.completed[3] == nil, "completed: entry of an earlier run of a repeating quest dropped")
    check(a.rewards[5] == 99 and a.rewards[6] == 20 and a.rewards[7] == 70, "rewards: newer import wins per id, rest unioned")
    check(a.timing.n == 5, "char timing: more samples kept")
    check(b.level == 90 and b.gold == 1 and b.lastScan == 300, "older import: plain fields stay local")
    check(b.completed[1] == NOW + 100 and b.completed[8] == NOW + 100, "older import: completions still merged")
    check(b.rewards[5] == 10 and b.rewards[9] == 5, "older import: rewards fill gaps, local wins")
    check(b.timing.n == 7, "older import: more-sampled timing taken")
    check(b.include == true and b.priority == "low", "older import: unset include / priority filled")
end

-- 7. lowGold quests never zero a real gold amount
do
    local db = { quests = { [1] = { lastSeen = 100, gold = 500 },
                            [2] = { lastSeen = 300, lowGold = true, gold = 0 },
                            [3] = { lastSeen = 100, gold = 7 } } }
    T.Merge(db, { quests = { [1] = { lastSeen = 200, lowGold = true, gold = 0 },
                             [2] = { lastSeen = 100, gold = 800 },
                             [3] = { lastSeen = 200, gold = 9 } } })
    check(db.quests[1].gold == 500 and not db.quests[1].lowGold, "newer lowGold/0 import keeps local gold")
    check(db.quests[1].lastSeen == 200, "...but its sighting time is still taken")
    check(db.quests[2].gold == 800 and not db.quests[2].lowGold, "real import gold fills local lowGold/0")
    check(db.quests[3].gold == 9, "ordinary newer quest still wins")
end

-- 8. saLearned is title -> ids: inner tables merge
do
    local db = { saLearned = { ["Wraith Wrath"] = { [1] = true }, ["Other"] = { [5] = true } } }
    T.Merge(db, { saLearned = { ["Wraith Wrath"] = { [2] = true }, ["New"] = { [9] = true } } })
    check(db.saLearned["Wraith Wrath"][1] and db.saLearned["Wraith Wrath"][2], "saLearned inner ids merged")
    check(db.saLearned["Other"][5] and db.saLearned["New"][9], "saLearned other titles kept / added")
end

-- 9. sanitising and atomic import
do
    ns.Planner = { DEFAULT_SETTINGS = { urgentHours = 12, paused = false, minGold = 0 } }
    local scans = {}
    ns.Scanner = { Scan = function(reason) scans[#scans + 1] = reason end }
    local settings, chars, quests = { urgentHours = 6, paused = true, custom = 1 },
        { ["A-R"] = { level = 90, lastScan = 1, completed = { [1] = 2000000 } } }, {}
    ns.db = { settings = settings, chars = chars, quests = quests }
    local bad = { settings = { urgentHours = {}, paused = "yes", minGold = 5, junk = 1 },
        chars = { ["A-R"] = { level = "x", lastScan = 5, completed = 7, rewards = { [1] = "a", [2] = 3 }, gold = 4 },
                  ["B-R"] = 5, [3] = {} },
        quests = { [1] = { lastSeen = "now", gold = 100, expiresAt = 3000000 }, [2] = "x" },
        saLearned = { a = 5, b = { [1] = "no", [2] = true } } }
    local ok = T.Import(T.Export(bad))
    check(ok, "import with wrong types still succeeds")
    check(ns.db.settings == settings and ns.db.chars == chars and ns.db.quests == quests, "db subtables keep their identity")
    check(settings.urgentHours == 6 and settings.paused == true and settings.minGold == 5, "settings: wrong types dropped, valid taken")
    check(settings.junk == nil and settings.custom == 1, "settings: unknown keys not imported")
    local a = chars["A-R"]
    check(a.level == 90 and a.gold == 4 and type(a.completed) == "table" and a.completed[1] == 2000000, "alt: bad fields dropped, local kept")
    check(a.rewards and a.rewards[1] == nil and a.rewards[2] == 3, "alt: bad reward dropped")
    check(chars["B-R"] == nil and chars[3] == nil, "alt: bad records dropped")
    check(quests[1] and quests[1].lastSeen == nil and quests[1].gold == 100 and quests[2] == nil, "quest: bad field / record dropped")
    check(ns.db.saLearned and ns.db.saLearned.a == nil and ns.db.saLearned.b[2] and ns.db.saLearned.b[1] == nil, "saLearned sanitised")
    check(scans[#scans] == "import", "scan triggered after import")

    -- a merge that errors halfway leaves the db untouched
    local before = #scans
    local snapshot = T._Serialize(ns.db)
    local orig = T.Merge
    T.Merge = function(d, data)
        orig(d, data)
        d.chars["Half-R"] = { lastScan = 1 }
        error("boom")
    end
    local ok2, msg = T.Import(T.Export({ chars = { ["Q-R"] = { lastScan = 1 } } }))
    T.Merge = orig
    check(not ok2 and type(msg) == "string", "failing merge reports failure")
    check(ns.db.chars["Q-R"] == nil and ns.db.chars["Half-R"] == nil and #scans == before
        and T._Serialize(ns.db) == snapshot, "failing merge leaves db untouched, no scan")
    ns.Planner, ns.Scanner = nil, nil
end

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
