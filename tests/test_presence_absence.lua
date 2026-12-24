-- A part the view must not hold (`absence_validate`, a Presence count of 0):
-- judged by Presence, passing while none shows and failing as an extra.

local script_dir = (arg[0]):match("(.*/)")
local h = dofile(script_dir .. "presence_helpers.lua")
local t = dofile(script_dir .. "asserts.lua")
local helpers = dofile(script_dir .. "helpers.lua")
local json = helpers.json
local compose = dofile(script_dir .. "compose.lua")
local kit = compose.load("kit")
local run, find_object, VISION = h.run, h.find_object, h.VISION

local COUNTED = "aaaaaaaa-0000-4000-8000-000000000001"
local BANNED = "aaaaaaaa-0000-4000-8000-000000000002"

local function part(id, routine, classes, texts)
    return {
        id = id,
        yolo_classes = classes or {},
        ocr_values = texts or {},
        presence = routine == "presence_validate",
        routines = { routine },
        vision_model_id = VISION,
        boundary = { x = 0, y = 0, width = 1, height = 1 },
        rotation = 0,
        is_anchor = false,
        children = {},
    }
end

local function box(label, x)
    return { label = label, confidence = 0.9, x = x, y = 0.1, width = 0.05, height = 0.05, kind = "yolo" }
end

local counted = part(COUNTED, "presence_validate", { "screw" })
local banned = part(BANNED, "absence_validate", { "square" })

local clean = run({ expected = { counted, banned }, detections = { box("screw", 0.1) } })
local row = find_object(clean.objects, BANNED)
t.ok(row ~= nil and row.status == "matched", "no such part in view: its row passes")
t.eq(clean.matched, 2, "the absent part counts as matched")
t.eq(clean.total, 2, "and toward the total")
t.eq(clean.extra, 0, "nothing extra")

local seen = run({ expected = { counted, banned }, detections = { box("screw", 0.1), box("square", 0.5) } })
t.is_nil(find_object(seen.objects, BANNED), "the part in view: no passing row")
t.eq(seen.extra, 1, "the part in view is an extra")
t.eq(seen.extra_detections[1].label, "square", "named by its class")
t.eq(seen.matched, seen.total, "the counted part still matches; the extra fails the view")

local alone = run({ expected = { banned }, detections = { box("square", 0.5) } })
t.eq(alone.extra, 1, "a view with only an absent part still lists the box as extra")
t.eq(alone.total, 0, "and has nothing else to match")

local shared = part(BANNED, "absence_validate", { "screw" })
local claimed = run({ expected = { counted, shared }, detections = { box("screw", 0.1) } })
t.eq(find_object(claimed.objects, BANNED).status, "matched",
    "a box another part counts is not held against the absent part")
local surplus = run({ expected = { counted, shared }, detections = { box("screw", 0.1), box("screw", 0.5) } })
t.is_nil(find_object(surplus.objects, BANNED), "a second, unclaimed box is")
t.eq(surplus.extra, 1, "and lists as extra")

local text_only = part(BANNED, "absence_validate", {}, { "LOT-7" })
text_only.vision_model_id = nil
local read = { label = "LOT-7", confidence = 0.8, x = 0.4, y = 0.4, width = 0.1, height = 0.05, kind = "ocr" }
local text_seen = run({ expected = { counted, text_only }, detections = { box("screw", 0.1), read } })
t.eq(text_seen.extra, 1, "a read of an absent text is an extra, unlike other unused reads")
t.eq(text_seen.extra_detections[1].kind, "ocr", "kept as the read")
local text_clean = run({ expected = { counted, text_only }, detections = { box("screw", 0.1) } })
t.eq(find_object(text_clean.objects, BANNED, "ocr").status, "matched", "no read: the text part passes")

-- The live pipeline keeps that read through its strips.
local live = compose.load("live")
local scored = helpers.wire(live({
    expected = { counted, text_only },
    frames = { { detections = { box("screw", 0.1), read } } },
    presence = true,
}))
t.eq(scored.presence.extra, 1, "live keeps the absent part's read as an extra")

-- Kit: a profile of only absent parts still runs Presence.
local prepared = kit({
    objects = { { id = "o", component_ids = { "k" }, routines = { "absence_validate" }, children = {} } },
    components = { { id = "k", name = "Square", class_ids = { "c" }, text_values = {} } },
    classes = { { id = "c", label = "square", vision_model_id = "m" } },
})
t.ok(prepared.presence and not prepared.spatial, "absent parts run Presence, not Spatial")

-- Lines: an absent part's row lists under Absence.
local host = compose.load("session")
local lines = json.decode(host(json.encode({
    module = "verdict", op = "lines",
    args = { rows = { { object_id = "o", status = "matched" } },
             objects = { { id = "o", routines = { "absence_validate" } } } },
}))).lines
t.eq(lines[1].routine, "absence", "listed under Absence")
t.eq(lines[1].outcome, "pass", "and passes")

-- Views: an absent part does not tell its view apart.
local inspect_view = compose.load("inspect_view")
local A = "11111111-1111-4111-8111-111111111111"
local B = "22222222-2222-4222-8222-222222222222"
local function placed(id, view, class, routine)
    local o = part(id, routine, { class })
    o.profile_view_id = view
    return o
end
local views = {
    placed("aaaaaaaa-0000-4000-8000-00000000000a", A, "bolt", "presence_validate"),
    placed("aaaaaaaa-0000-4000-8000-00000000000b", A, "square", "absence_validate"),
    placed("aaaaaaaa-0000-4000-8000-00000000000c", B, "nut", "presence_validate"),
}
local function scope(label)
    return helpers.wire(inspect_view({
        op = "scope", objects = views, detections = { { label = label, confidence = 0.9 } },
    }))
end
t.ok(scope("square").awaiting_view, "the absent part's class does not pick its view")
t.eq(scope("bolt").view_id, A, "the view's counted part still does")

-- A forbidden text read on the part fails the run, not only its row: the
-- live result goes through the verdict to `session.tick`.
local live, host = compose.load("live"), compose.load("session")
local call = helpers.caller(host)
local tree = {
    part(COUNTED, "presence_validate", {}, { "A11" }),
    part(BANNED, "absence_validate", {}, { "X04" }),
}
local reads = { box("A11", 0.1), box("X04", 0.5) }
reads[1].kind, reads[2].kind = "ocr", "ocr"
local presence = helpers.wire(
    live({ expected = tree, presence = true, frames = { { t = 0, detections = reads } } })).presence
local verdict = call("verdict", "from_presence", { presence = presence, expected = tree }).verdict
local run_args = {
    needles = { "A11", "X04" }, zone_ids = {}, views = { { id = "v" } }, presence = true,
    spatial = false, objects = tree,
}
local rules = {
    window = 3, miss_hold = 3, view_dwell = 8, next_view = 8, anchor_timeout = 3,
    finish = true, text_reads = "frame",
}
local state, snapshot
for tick = 0, 8 do
    local read = call("session", "reads",
        { state = state, run = run_args, rules = rules, reads = reads, text_read = true, t = tick * 0.1 })
    if read.done then
        break
    end
    local out = call("session", "tick", {
        state = read.state, run = run_args, rules = rules,
        scored = {
            presence = true, spatial = false, presence_verdict = verdict, view_id = "v",
            awaiting_view = false, awaiting_anchor = false, visible_zones = {},
        },
    })
    state, snapshot = out.state, out.snapshot or snapshot
end
t.eq(snapshot.verdict.result, "fail", "a forbidden text in view fails the verdict")
t.ok(snapshot.result ~= "pass", "and never passes the run")

if not t.summary("presence_absence") then
    os.exit(1)
end
