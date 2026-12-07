-- `session.reopen_run` through the composed session host, over JSON as
-- hosts call it: a finished run opens again and the view seen first is
-- scanned over.

local script_dir = (arg[0]):match("(.*/)")
local t = dofile(script_dir .. "asserts.lua")
local json = dofile(script_dir .. "../lua/json.lua")
local host = dofile(script_dir .. "compose.lua").load("session")

local function call(op, args)
    return json.decode(host(json.encode({ module = "session", op = op, args = args })))
end

local FRONT, BACK = "front", "back"
local RULES = {
    window = 3, miss_hold = 3, view_dwell = 8, next_view = 8, anchor_timeout = 3,
    finish = true, text_reads = "frame",
}

local function run_of(views)
    return { needles = {}, zone_ids = {}, views = views, presence = true, spatial = false,
        objects = { { id = "o1", routines = { "presence_validate" } } } }
end

local MULTI = run_of({ { id = FRONT, await = false }, { id = BACK, await = false } })

local function scored(result, view_id)
    local verdict
    if result ~= nil then
        verdict = {
            result = result, matched = result == "pass" and 1 or 0, total = 1, incorrect = 0,
            missing = result == "pass" and 0 or 1, extra = 0, complete = result == "pass",
            no_expectations = false,
            rows = { { object_id = "o1", label = "Label", status = result == "pass" and "matched" or "missing" } },
        }
    end
    return {
        presence = result ~= nil, spatial = false, presence_verdict = verdict, view_id = view_id,
        awaiting_view = false, awaiting_anchor = false, visible_zones = {},
    }
end

local function ticks(s, run, from, count, facts)
    local snap, score
    for i = from, from + count - 1 do
        local read = call("reads", { state = s, run = run, rules = RULES, reads = {}, text_read = false, t = i * 0.1 })
        s, score = read.state, read.score or score
        if not read.done then
            local out = call("tick", { state = s, run = run, rules = RULES, scored = facts })
            s, snap = out.state, out.snapshot
        end
    end
    return s, snap, score
end

local function done_ids(snap)
    local out = {}
    for _, done in ipairs(snap.views_done or {}) do
        out[#out + 1] = done.view_id .. ":" .. done.result
    end
    return table.concat(out, ",")
end

-- Front passes, back fails: the run is over.
local s = ticks(nil, MULTI, 0, 6, scored("pass", FRONT))
s = ticks(s, MULTI, 6, 12, scored(nil, BACK))
local ended
s, ended = ticks(s, MULTI, 18, 6, scored("fail", BACK))
t.eq(ended.result, "fail", "the run is over")
t.eq(ended.reopenable, true, "a finished run of several views opens again")

local reopened = call("reopen_run", { state = s, run = MULTI })
t.is_nil(reopened.snapshot.result, "the end clears")
t.eq(reopened.snapshot.phase, "next_view", "the run waits for a view")
t.eq(done_ids(reopened.snapshot), "front:pass,back:fail", "every view keeps its result")
t.eq(reopened.snapshot.reopenable, false, "an open run does not open again")

-- Any view may show, finished or not; the first seen drops its result.
local _, _, score = ticks(reopened.state, MULTI, 24, 1, scored(nil, FRONT))
t.eq(#score.completed_view_ids, 0, "no view is closed to the camera")
local adopted, asnap = ticks(reopened.state, MULTI, 24, 14, scored(nil, BACK))
t.eq(asnap.view_id, BACK, "the back view is adopted")
t.eq(done_ids(asnap), "front:pass", "the back view is scanned over")
local _, _, after = ticks(adopted, MULTI, 38, 1, scored(nil, BACK))
t.eq(table.concat(after.completed_view_ids, ","), FRONT, "the kept views close again")

-- Scanned over, the view ends the run with the kept ones.
local _, last = ticks(adopted, MULTI, 38, 6, scored("pass", BACK))
t.eq(done_ids(last), "front:pass,back:pass", "the view's new result")
t.eq(last.result, "pass", "the run passes")

-- Stopped before a view shows, the run ends on the views it kept.
local stopped = call("stop_run", { state = reopened.state, run = MULTI }).snapshot
t.eq(stopped.result, "fail", "the kept back view still fails the run")
t.eq(done_ids(stopped), "front:pass,back:fail", "nothing dropped")

-- A one-view run, or one still going, does not open.
local single = run_of({ { id = FRONT, await = false } })
local one = ticks(nil, single, 0, 6, scored("pass"))
t.eq(call("reopen_run", { state = one, run = single }).snapshot.result, "pass", "a one-view run stays over")
local going = ticks(nil, MULTI, 0, 6, scored("pass", FRONT))
t.eq(call("reopen_run", { state = going, run = MULTI }).snapshot.phase, "next_view", "a run still going is left")

if not t.summary("session_reopen") then
    os.exit(1)
end
