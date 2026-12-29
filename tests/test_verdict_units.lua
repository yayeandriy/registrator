-- Which reads make a component's box or an anchor's, asked through a tick.

local script_dir = (arg[0]):match("(.*/)")
local t = dofile(script_dir .. "asserts.lua")
local h = dofile(script_dir .. "helpers.lua")
local session = h.caller(dofile(script_dir .. "compose.lua").load("session"))

local function marks(objects, rows, reads)
    local run = { needles = {}, zone_ids = {}, views = {}, presence = true, spatial = false, objects = objects }
    local rules = { window = 1, miss_hold = 3, view_dwell = 8, next_view = 8, anchor_timeout = 3, finish = false }
    local state = session("session", "reads", { run = run, rules = rules, reads = reads, t = 0 }).state
    state.verdict = { result = "fail", rows = rows }
    state.result = "fail"
    return session("session", "stop_run", { state = state, run = run }).snapshot.marks
end

-- `unit:unit_tone` per read, `a` after an anchor's, `-` for no unit.
local function told(objects, rows, reads)
    local out = {}
    for i, mark in ipairs(marks(objects, rows, reads)) do
        local unit = mark.unit and (mark.unit .. ":" .. mark.unit_tone) or "-"
        out[i] = unit .. (mark.anchor and " a" or "")
    end
    return table.concat(out, ",")
end

local function read(label, x, kind)
    return { label = label, kind = kind or "yolo", x = x or 0, y = 0, width = 0.1, height = 0.1 }
end

local function row(id, label, status)
    return { object_id = id, label = label, status = status or "matched", matched_label = label }
end

local two = { { id = "o", classes = { "lid", "tab" } } }
t.eq(told(two, { row("o", "lid") }, { read("tab", 0.9), read("lid", 0.1), read("tab", 0.2) }),
    "-,o:found,o:found", "a part with two classes takes the nearest read of its other class")
t.eq(told(two, { row("o", "lid") }, { read("lid") }), "o:found", "one read is a unit of its own")
t.eq(told(two, { row("o", "lid", "missing") }, { read("lid") }), "-", "a missing part has no box")

local texted = { { id = "o", classes = { "plate" }, texts = { "AB12" } } }
t.eq(told(texted, { row("o", "plate") }, { read("plate"), read("AB12", 0, "ocr"), read("ZZ99", 0, "ocr") }),
    "o:found,o:found,-", "its text joins its box")

local pair = { { id = "l", classes = { "screw" } }, { id = "r", classes = { "screw" } } }
t.eq(told(pair, { row("l", "screw"), row("r", "screw") }, { read("screw"), read("screw", 0.5) }),
    "l:found,r:found", "each of two parts keeps its own read")

local complex = { { id = "base", group = "g", classes = { "base" }, inner_classes = { "pin" } } }
local inside = { label = "pin", kind = "yolo", x = 0.02, y = 0.02, width = 0.02, height = 0.02 }
local outside = { label = "pin", kind = "yolo", x = 0.8, y = 0.02, width = 0.02, height = 0.02 }
t.eq(told(complex, { row("base", "base") }, { read("base"), inside, inside, outside }),
    "g:found,g:found,g:found,-", "every inner part inside the wrapper joins it")

local grouped = { { id = "a", group = "g", classes = { "a" } }, { id = "b", group = "g", classes = { "b" } } }
t.eq(told(grouped, { row("a", "a"), row("b", "b", "missing") }, { read("a") }),
    "g:incorrect", "a failed part fails its complex's box")
t.eq(told(grouped, { row("a", "a"), row("b", "b", "pending") }, { read("a") }),
    "g:unscored", "a waiting part leaves the box unscored")
t.eq(told(grouped, { row("a", "a"), { label = "a", status = "extra" } }, { read("a"), read("a", 0.5) }),
    "g:found,-", "a surplus is of no unit")

local anchored = { { id = "k", anchor = true, classes = { "key" } }, { id = "o", classes = { "cap" } } }
t.eq(told(anchored, { row("k", "key"), row("o", "cap") }, { read("key"), read("cap") }),
    "k:found a,o:found", "an anchor's read is told apart")
t.eq(told(anchored, {}, { read("key"), read("cap") }), "- a,-", "before a verdict, by its class")
t.eq(told(anchored, { row("k", "key", "mispositioned") }, { read("key") }),
    "k:incorrect", "a failed anchor is shown")
t.eq(told(anchored, { row("k", "key", "missing") }, { read("key") }), "-", "and so is a missing one's read")
local shared = { { id = "k", anchor = true, classes = { "key" } }, { id = "o", classes = { "key" } } }
t.eq(told(shared, {}, { read("key") }), "-", "a class others share is not the anchor's alone")

if not t.summary("verdict_units") then
    os.exit(1)
end
