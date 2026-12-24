-- `verdict.lines` through the composed session host, as hosts call it.

local script_dir = (arg[0]):match("(.*/)")
local t = dofile(script_dir .. "asserts.lua")
local h = dofile(script_dir .. "helpers.lua")
local host = dofile(script_dir .. "compose.lua").load("session")

local objects = {
    { id = "p", routines = { "presence_validate" } },
    { id = "s", routines = { "spatial_validate" } },
    { id = "b", routines = { "presence_validate", "spatial_validate" } },
    { id = "n", routines = {} },
}

local function lines(rows)
    return h.caller(host)("verdict", "lines", { rows = rows, objects = objects }).lines
end

local got = lines({
    { object_id = "p", status = "matched" },
    { object_id = "s", status = "pending" },
    { object_id = "b", status = "missing" },
    { object_id = "n", status = "misrotated" },
    { status = "extra" },
    { object_id = "gone", status = "brand_new" },
    { label = "d" },
})
local function field(name)
    local out = {}
    for i, line in ipairs(got) do
        out[i] = line[name]
    end
    return table.concat(out, ",")
end
t.eq(field("outcome"), "pass,pending,fail,fail,fail,fail,pending",
    "matched passes, pending or no status waits, the rest fails")
t.eq(field("routine"), "presence,spatial,both,presence,extra,presence,presence",
    "listed under the object's routines; neither, unknown or none is Presence; extras apart")
t.eq(#lines({}), 0, "no rows, no lines")

-- A complex component holds the worst of its parts, those that landed in
-- its wrapper's zone too.
local complex = h.caller(host)("verdict", "lines", {
    objects = {
        { id = "sq", group = "g", wrapper = true }, { id = "bolt", group = "g" },
        { id = "nut" }, { id = "ring", group = "r" },
    },
    rows = {
        { object_id = "sq", status = "matched" }, { object_id = "bolt", status = "matched" },
        { object_id = "nut", status = "missing", zone = "sq" }, { object_id = "ring", status = "pending" },
        { status = "extra", zone = "bolt" }, { object_id = "ring", status = "matched" },
    },
}).lines
local function held(i)
    return tostring(complex[i].group) .. "/" .. tostring(complex[i].group_outcome)
end
t.eq(table.concat({ held(1), held(2), held(3), held(4), held(5), held(6) }, ","),
    "g/fail,g/fail,g/fail,r/pending,nil/nil,r/pending",
    "a part in the wrapper's zone joins; only a wrapper's zone holds")

-- Each read is marked by the row that saw its label, asked through a tick.
local session = h.caller(host)
local function marked(rows, reads)
    local run = { needles = {}, zone_ids = {}, views = {}, presence = true, spatial = false, objects = {} }
    local rules = { window = 1, miss_hold = 3, view_dwell = 8, next_view = 8, anchor_timeout = 3, finish = false }
    local state = session("session", "reads", { run = run, rules = rules, reads = reads, t = 0 }).state
    state.verdict = { result = "fail", rows = rows }
    state.result = "fail"
    local snap = session("session", "stop_run", { state = state, run = run }).snapshot
    local out = {}
    for i, mark in ipairs(snap.marks) do
        out[i] = mark.tone .. (mark.row and (":" .. mark.row) or "")
    end
    return table.concat(out, ",")
end
local function read(label, kind)
    return { label = label, kind = kind or "yolo" }
end
t.eq(marked({
    { label = "Cap", status = "matched", matched_label = "cap", match_kind = "yolo" },
    { label = "Screw", status = "mismatched", matched_label = "bolt", match_kind = "spatial" },
    { label = "Nut", status = "missing" },
    { label = "cap", status = "extra" },
}, { read("cap"), read("Bolt"), read("cap"), read("dust") }), "found:1,incorrect:2,wrong:4,unscored",
    "first come first served, missing rows take none")
t.eq(marked({ { label = "a_1 lower", status = "matched", match_kind = "yolo" } }, { read("a_1_lower") }),
    "found:1", "labels compare as class names do")
t.eq(marked({
    { label = "D268", status = "matched", matched_label = "D268", match_kind = "ocr" },
    { label = "cap", status = "matched", matched_label = "cap", match_kind = "yolo" },
}, { read("cap", "ocr"), read("D268 05/24", "ocr"), read("cap") }), "unscored,found:1,found:2",
    "a text row takes a read holding its text; a class row takes only boxes")

if not t.summary("verdict_lines") then
    os.exit(1)
end
