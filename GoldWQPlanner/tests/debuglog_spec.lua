-- Plain Lua tests for DebugLog.lua's log storage (the window needs WoW).
-- Run from the addon folder:  lua tests/debuglog_spec.lua
local base = (arg and arg[0] or ""):match("^(.*)[/\\]") or "."

local passed, failed = 0, 0
local function check(cond, msg)
    if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. msg) end
end

local callbacks = {}
local ns = {}
function ns:RegisterCallback(event, fn) callbacks[event] = fn end

assert(loadfile(base .. "/../DebugLog.lua"))("GoldWQPlanner", ns)

-- lines logged before the DB exists are kept and moved into it later
ns.Log("early %d", 1)
ns.db = {}
callbacks.DB_READY()
check(type(ns.db.debugLog) == "table" and #ns.db.debugLog == 1, "early line flushed into DB")
check(ns.db.debugLog[1]:find("early 1", 1, true) ~= nil, "early line text kept")

-- formatting, bad format args don't throw
ns.Log("value %s", "x")
ns.Log("bad %d", "not a number")
check(ns.db.debugLog[2]:find("value x", 1, true) ~= nil, "formatted line")
check(#ns.db.debugLog == 3, "bad format still logged")

-- capped at 500 lines, oldest dropped
for i = 1, 600 do ns.Log("line %d", i) end
check(#ns.db.debugLog == 500, "log capped at 500 lines")
check(ns.db.debugLog[500]:find("line 600", 1, true) ~= nil, "newest line kept")
check(ns.db.debugLog[1]:find("line 101", 1, true) ~= nil, "oldest lines dropped")

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
