-- Exercises `verdict.lua` (needs `ocr_window` and `verdict_lines` in scope).

local script_dir = (arg[0]):match("(.*/)")
local json = dofile(script_dir .. "../lua/json.lua")
normalisator = dofile(script_dir .. "../lua/normalisator.lua")
matcher = dofile(script_dir .. "../lua/matcher.lua")
ocr_window = dofile(script_dir .. "../lua/ocr_window.lua")
verdict_lines = dofile(script_dir .. "../lua/verdict_lines.lua")
local verdict = dofile(script_dir .. "../lua/verdict.lua")
local t = dofile(script_dir .. "asserts.lua")

local function rt(v)
    return json.decode(json.encode(v))
end

-- Presence: counts decide, an incorrect object blocks pass.
local p = rt(verdict.from_presence({
    presence = {
        matched = 2, total = 2, extra = 0,
        objects = {
            { id = "a", status = "matched", yolo_classes = { "pin" } },
            { id = "b", status = "matched", ocr_values = { "AB12" }, match_kind = "ocr" },
        },
    },
})).verdict
t.eq(p.result, "pass", "presence all matched passes")
t.eq(p.complete, true, "presence complete")
t.eq(p.rows[2].label, "AB12", "ocr row labelled by its text")

local empty = rt(verdict.from_presence({ presence = { matched = 0, total = 0, extra = 0, objects = {} } })).verdict
t.eq(empty.result, "pending", "no expectations stays pending")
t.eq(#empty.rows, 0, "empty rows encode as an array")

local pose = rt(verdict.from_presence({
    presence = {
        matched = 1, total = 1, extra = 0,
        objects = { { id = "a", status = "mispositioned", yolo_classes = { "pin" } } },
    },
})).verdict
t.eq(pose.result, "fail", "incorrect object fails even with matched == total")
t.eq(pose.complete, true, "complete is counts only")

-- Spatial: soft fail is held one tick after a match.
local matched = { id = "a", status = "matched", yolo_classes = { "pin" } }
local first = verdict.from_spatial({ spatial = { matched = 1, total = 1, extra = 0, objects = { matched } } })
local wobble = verdict.from_spatial({
    hold = first.hold,
    spatial = { matched = 0, total = 1, extra = 0, objects = { { id = "a", status = "misrotated", yolo_classes = { "pin" } } } },
})
t.eq(wobble.objects[1].status, "matched", "one soft fail stays matched")
t.eq(wobble.hold[1].fail_streak, 1, "streak counted")
local again = verdict.from_spatial({
    hold = wobble.hold,
    spatial = { matched = 0, total = 1, extra = 0, objects = { { id = "a", status = "misrotated", yolo_classes = { "pin" } } } },
})
t.eq(again.objects[1].status, "misrotated", "a repeated soft fail shows")

local extras = verdict.from_spatial({
    spatial = {
        matched = 1, total = 1, extra = 1,
        objects = { matched },
        extra_detections = { { label = "screw", confidence = 0.9 } },
    },
}).verdict
t.eq(extras.result, "fail", "surplus fails spatial")
t.eq(extras.rows[2].status, "extra", "extra row appended")

-- A surplus found in a zone keeps it, one row for each, when merged.
local zoned = rt(verdict.merge({
    presence = { result = "pass", matched = 0, total = 0, incorrect = 0, missing = 0, extra = 0,
        complete = true, no_expectations = true, rows = {} },
    spatial = verdict.from_spatial({ spatial = {
        matched = 0, total = 0, extra = 2,
        objects = {},
        extra_detections = {
            { label = "screw", confidence = 0.9, zone = "tip-a" },
            { label = "screw", confidence = 0.8, zone = "tip-b" },
        },
    } }).verdict,
    ocr_labels = {}, needles = {},
    ocr = { wants_ocr = false, engine_off = false, backend_ran = false, read_labels = {} },
})).verdict
t.eq(#zoned.rows, 2, "both surplus rows stay")
t.eq(zoned.rows[1].zone, "tip-a", "the first keeps its zone")
t.eq(zoned.rows[2].zone, "tip-b", "the second keeps its own")

-- Merge: pose failure beats a presence match; OCR extras drop.
local merged = rt(verdict.merge({
    presence = { result = "pass", matched = 1, total = 1, incorrect = 0, missing = 0, extra = 0,
        complete = true, no_expectations = false,
        rows = { { object_id = "a", label = "pin", status = "matched" } } },
    spatial = { result = "fail", matched = 0, total = 1, incorrect = 1, missing = 0, extra = 1,
        complete = false, no_expectations = false,
        rows = { { object_id = "a", label = "pin", status = "mispositioned" },
                 { label = "AB12", status = "extra" } } },
    ocr_labels = { "AB12" },
    needles = {},
    ocr = { wants_ocr = false },
}))
t.eq(merged.verdict.rows[1].status, "mispositioned", "pose failure wins the union")
t.eq(merged.verdict.result, "fail", "merged fails")
t.eq(merged.verdict.extra, 0, "OCR surplus is not a part")

local only = rt(verdict.merge({
    spatial = { result = "pass", matched = 1, total = 1, incorrect = 0, missing = 0, extra = 0,
        complete = true, no_expectations = false, rows = { { object_id = "a", label = "pin", status = "matched" } } },
    ocr = { wants_ocr = false },
}))
t.eq(only.verdict.result, "pass", "one side passes through")

t.eq(next(verdict.merge({})), nil, "nothing scored")

-- Unsettled OCR: a text miss waits while OCR has not run.
local held = rt(verdict.merge({
    presence = { result = "fail", matched = 0, total = 1, incorrect = 0, missing = 1, extra = 0,
        complete = false, no_expectations = false,
        rows = { { object_id = "t", label = "AB12", status = "missing", match_kind = "ocr" } } },
    needles = { "AB12" },
    ocr = { wants_ocr = true, engine_off = false, backend_ran = false, read_labels = {} },
}))
t.eq(held.verdict.rows[1].status, "pending", "text miss held")
t.eq(held.verdict.result, "pending", "verdict pending while OCR has not run")
t.eq(held.ocr.tick_finished, false, "tick not finished")

local mixed = rt(verdict.merge({
    presence = { result = "fail", matched = 0, total = 2, incorrect = 0, missing = 2, extra = 0,
        complete = false, no_expectations = false,
        rows = { { object_id = "t", label = "AB12", status = "missing", match_kind = "ocr" },
                 { object_id = "s", label = "square", status = "missing", match_kind = "yolo" } } },
    needles = { "AB12" },
    ocr = { wants_ocr = true, backend_ran = false, read_labels = {} },
}))
t.eq(mixed.verdict.rows[2].status, "missing", "a held text miss does not hide a part miss")
t.eq(mixed.verdict.missing, 1, "only the text miss is held")
t.eq(mixed.verdict.result, "fail", "the part miss still fails")

-- Merge keeps the presence-only text row and one row per shared part.
local union = rt(verdict.merge({
    presence = { result = "pass", matched = 2, total = 2, incorrect = 0, missing = 0, extra = 0,
        complete = true, no_expectations = false,
        rows = { { object_id = "text", label = "26050D", status = "matched", match_kind = "ocr" },
                 { object_id = "sq", label = "square", status = "matched", match_kind = "yolo" } } },
    spatial = { result = "pass", matched = 1, total = 1, incorrect = 0, missing = 0, extra = 0,
        complete = true, no_expectations = false,
        rows = { { object_id = "sq", label = "square", status = "matched", match_kind = "yolo" } } },
    ocr = { wants_ocr = false },
}))
t.eq(union.verdict.total, 2, "union total")
t.eq(union.verdict.matched, 2, "union matched")
t.eq(#union.verdict.rows, 2, "one row per object")

-- A part checked by class and text is one row, in a Presence-only view too.
local both = rt(verdict.merge({
    presence = { result = "fail", matched = 1, total = 2, incorrect = 0, missing = 1, extra = 0,
        complete = false, no_expectations = false,
        rows = { { object_id = "p", label = "tube", status = "matched", match_kind = "yolo" },
                 { object_id = "p", label = "P06", status = "missing", match_kind = "ocr" } } },
    needles = { "P06" },
    ocr = { wants_ocr = false },
}))
t.eq(#both.verdict.rows, 1, "one row for the part")
t.eq(both.verdict.rows[1].match_kind, "ocr", "the failed text check stands for it")
t.eq(both.verdict.result, "fail", "the unread text fails it")
local lost = rt(verdict.merge({
    presence = { result = "fail", matched = 0, total = 2, incorrect = 0, missing = 2, extra = 0,
        complete = false, no_expectations = false,
        rows = { { object_id = "p", label = "tube", status = "missing", match_kind = "yolo" },
                 { object_id = "p", label = "P06", status = "missing", match_kind = "ocr" } } },
    needles = { "P06" },
    ocr = { wants_ocr = true, backend_ran = false, read_labels = {} },
}))
t.eq(lost.verdict.rows[1].match_kind, "yolo", "a missing part outranks its unread text")
t.eq(lost.verdict.result, "fail", "and is not held as pending")
t.eq(#lost.verdict.rows[1].lacks, 2, "a lost part names both checks it missed")
t.eq(both.verdict.rows[1].lacks[1].label, "P06", "a part with one missed check names it")
t.eq(both.verdict.rows[1].lacks[1].kind, "text", "and says it is a text")

local twice = rt(verdict.merge({
    presence = { result = "fail", matched = 0, total = 1, incorrect = 0, missing = 1, extra = 0,
        complete = false, no_expectations = false,
        rows = { { object_id = "s", label = "pin", status = "missing", match_kind = "yolo" } } },
    spatial = { result = "fail", matched = 0, total = 1, incorrect = 0, missing = 1, extra = 0,
        complete = false, no_expectations = false,
        rows = { { object_id = "s", label = "pin", status = "missing", match_kind = "spatial" } } },
    ocr = { wants_ocr = false },
}))
t.is_nil(twice.verdict.rows[1].lacks, "one detection missed by two checks needs no detail")

local wrapped = rt(verdict.from_presence({
    presence = { matched = 0, total = 1, extra = 0, objects = {
        { id = "w", yolo_classes = { "tube" }, status = "missing", match_kind = "yolo" },
    } },
    lacks = { w = { { label = "P06", kind = "text", why = "outside" } } },
})).verdict.rows[1]
t.eq(wrapped.lacks[1].why, "outside", "the live lacks reach a failed row")
local held_ok = rt(verdict.from_presence({
    presence = { matched = 1, total = 1, extra = 0, objects = {
        { id = "w", yolo_classes = { "tube" }, status = "matched", match_kind = "yolo" },
    } },
    lacks = { w = { { label = "P06", kind = "text", why = "outside" } } },
})).verdict.rows[1]
t.is_nil(held_ok.lacks, "a matched row lacks nothing")

-- Presence extras: each one a row, so a failed view says what is extra.
local extras = rt(verdict.from_presence({ presence = {
    matched = 1, total = 1, extra = 1,
    objects = { { id = "a", status = "matched", yolo_classes = { "crab" }, match_kind = "yolo" } },
    extra_detections = { { label = "square", confidence = 0.8, kind = "yolo" } },
} })).verdict
t.eq(extras.result, "fail", "an extra fails the view")
t.eq(#extras.rows, 2, "and lists as a row")
t.eq(extras.rows[2].status, "extra", "with the extra status")
t.eq(extras.rows[2].label, "square", "named by what was seen")

-- Presence labels: text rows by their expected text, parts by class.
local labels = rt(verdict.from_presence({ presence = { matched = 0, total = 3, extra = 0, objects = {
    { id = "a", yolo_classes = {}, ocr_values = { "26050D" }, status = "missing", match_kind = "ocr" },
    { id = "b", yolo_classes = {}, ocr_values = { "26050D" }, status = "matched", match_kind = "ocr", matched_label = "2605OD" },
    { id = "c", yolo_classes = { " ", "square" }, ocr_values = {}, status = "missing", match_kind = "yolo" },
} } })).verdict.rows
t.eq(labels[1].label, "26050D", "a missing text row shows the expected text")
t.eq(labels[2].label, "26050D", "a matched text row prefers the expected text")
t.eq(labels[3].label, "square", "a part row skips blank classes")

if not t.summary("verdict") then
    os.exit(1)
end
