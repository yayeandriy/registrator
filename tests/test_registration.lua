-- Exercises `registration.lua` the same way a JSON-boundary host (e.g. a
-- future Swift/C-Lua harness) would: fixture JSON -> `json.decode` ->
-- the script -> `json.encode` -> `json.decode` again, then assert on the
-- round-tripped result. Mirrors a subset of `inventor-api`'s own
-- `registration.rs` unit tests so both hosts are checked against
-- equivalent scenarios.

local script_dir = (arg[0]):match("(.*/)")
local h = dofile(script_dir .. "helpers.lua")
local json = h.json
local compose = dofile(script_dir .. "compose.lua")
local registration = compose.load("registration")
local t = dofile(script_dir .. "asserts.lua")

local read_file = h.read_file

local function run_fixture(name)
    local raw = read_file(script_dir .. "fixtures/" .. name)
    local input = json.decode(raw)
    local result = registration(input)
    -- Round-trip through JSON exactly as a real Swift-hosted call would,
    -- to prove the result itself is JSON-safe (no NaN/inf, no stray Lua
    -- values `json.encode` can't represent) — not just that the Lua
    -- function returned something.
    return h.wire(result)
end

-- registration_single_anchor.json: a single 10x10 board-unit anchor,
-- detected as a 0.2x0.2 normalized box at (0.4, 0.4) — same scenario as
-- `registration.rs`'s own `single_anchor_maps_its_own_center_onto_the_detection`.
local result = run_fixture("registration_single_anchor.json")
t.eq(result.matched_anchors, 1, "single anchor: matched_anchors")
t.not_nil(result.transform, "single anchor: transform is present")
t.close(result.transform.a, 0.02, 1e-9, "single anchor: transform.a (x scale)")
t.close(result.transform.d, 0.02, 1e-9, "single anchor: transform.d (y scale)")
t.close(result.transform.b, 0.0, 1e-9, "single anchor: transform.b (no shear)")
t.close(result.transform.c, 0.0, 1e-9, "single anchor: transform.c (no shear)")
t.eq(#result.registered_detections, 1, "single anchor: one registered detection")
t.close(result.registered_detections[1].x, 0.0, 1e-9, "single anchor: registered x")
t.close(result.registered_detections[1].y, 0.0, 1e-9, "single anchor: registered y")
t.close(result.registered_detections[1].width, 10.0, 1e-9, "single anchor: registered width")
t.close(result.registered_detections[1].height, 10.0, 1e-9, "single anchor: registered height")
t.is_nil(result.error, "single anchor: no error")

-- No anchor in the layout is ever detected -> registration must fail
-- gracefully with a zero score, not error out.
local no_anchor_result = (function()
    local input = {
        detections = { { t = 0.0, detections = { { label = "button", confidence = 0.9, x = 0.1, y = 0.1, width = 0.2, height = 0.2 } } } },
        expected = { { id = "8e7f6b3a-0000-4000-8000-00000000000a", yolo_classes = { "connector" }, boundary = { x = 0.0, y = 0.0, width = 10.0, height = 10.0 }, rotation = 0.0, is_anchor = true, children = {} } },
    }
    return h.wire(registration(input))
end)()
t.eq(no_anchor_result.matched_anchors, 0, "no anchor: matched_anchors is zero")
t.eq(no_anchor_result.score, 0.0, "no anchor: score is zero")
t.eq(#no_anchor_result.registered_detections, 0, "no anchor: no registered detections")
t.not_nil(no_anchor_result.error, "no anchor: error is present")

-- Two anchors 10 board-units apart on the x-axis, detected 0.2 apart on
-- the y-axis in-frame -> a 90 degree rotation + uniform 0.02 scale (same
-- scenario as `registration.rs`'s own `two_anchors_recover_rotation_and_scale`).
local two_anchor_result = (function()
    local input = {
        detections = {
            {
                t = 0.0,
                detections = {
                    { label = "anchor_a", confidence = 0.9, x = 0.4, y = 0.4, width = 0.02, height = 0.02 },
                    { label = "anchor_b", confidence = 0.9, x = 0.4, y = 0.6, width = 0.02, height = 0.02 },
                },
            },
        },
        expected = {
            { id = "8e7f6b3a-0000-4000-8000-00000000000b", yolo_classes = { "anchor_a" }, boundary = { x = 0.0, y = 0.0, width = 1.0, height = 1.0 }, rotation = 0.0, is_anchor = true, children = {} },
            { id = "8e7f6b3a-0000-4000-8000-00000000000c", yolo_classes = { "anchor_b" }, boundary = { x = 10.0, y = 0.0, width = 1.0, height = 1.0 }, rotation = 0.0, is_anchor = true, children = {} },
        },
    }
    return h.wire(registration(input))
end)()
t.eq(two_anchor_result.matched_anchors, 2, "two anchors: matched_anchors")
t.close(two_anchor_result.transform.a, 0.0, 1e-6, "two anchors: transform.a (90deg rotation)")
t.close(two_anchor_result.transform.d, 0.0, 1e-6, "two anchors: transform.d (90deg rotation)")
t.close(two_anchor_result.transform.c, 0.02, 1e-6, "two anchors: transform.c")
t.close(two_anchor_result.transform.b, -0.02, 1e-6, "two anchors: transform.b")

-- A near-square plate turned -6° under its parts: its quarter-turn
-- pairings fit the corners a hair better, the parts pick the true turn.
local turned_plate = (function()
    local function part(cls, x, y, w, h, rotation, anchor)
        return { yolo_classes = { cls }, boundary = { x = x, y = y, width = w, height = h },
            rotation = rotation, is_anchor = anchor or false, symmetry = "90", children = {} }
    end
    local function det(label, x, y, w, h, corners)
        return { label = label, confidence = 0.9, x = x, y = y, width = w, height = h, corners = corners }
    end
    local input = {
        detections = { { t = 0.0, detections = {
            det("square", 0.47178, 0.32814, 0.16085, 0.15924, {
                { x = 0.49211, y = 0.48738 }, { x = 0.47178, y = 0.34874 },
                { x = 0.61229, y = 0.32814 }, { x = 0.63263, y = 0.46677 } }),
            det("boltik", 0.48430, 0.38094, 0.01538, 0.01758),
            det("boltik", 0.56342, 0.36995, 0.01831, 0.01685),
            det("wintik", 0.54803, 0.42928, 0.01538, 0.01612),
            det("wintik", 0.51507, 0.40657, 0.01465, 0.01685),
            det("wintik", 0.60151, 0.42196, 0.00879, 0.01465),
        } } },
        expected = {
            part("square", 630.31, 454.36, 225.94, 228.92, 357.95, true),
            part("wintik", 734.24, 602.72, 24.51, 25.96, 0.0),
            part("boltik", 768.13, 508.27, 28.84, 30.28, 90.0),
            part("boltik", 636.19, 514.76, 28.84, 30.28, 0.0),
            part("wintik", 685.21, 560.90, 23.07, 25.96, 0.0),
            part("wintik", 823.65, 596.95, 24.51, 24.51, 90.0),
        },
    }
    return h.wire(registration(input))
end)()
local turn = math.deg(math.atan(turned_plate.transform.c, turned_plate.transform.a))
t.ok(turn < 0.0 and turn > -10.0, "turned plate: the parts pick the -6° turn, not a quarter turn")

-- A box square to the frame says nothing of which way the part is turned,
-- a quad that is not does.
local function registered_rotation(corners)
    local input = {
        detections = { { t = 0.0, detections = { { label = "button", confidence = 0.9, x = 0.4, y = 0.4, width = 0.2, height = 0.2, corners = corners } } } },
        expected = { { id = "8e7f6b3a-0000-4000-8000-00000000000a", yolo_classes = { "button" }, boundary = { x = 0.0, y = 0.0, width = 10.0, height = 10.0 }, rotation = 0.0, is_anchor = true, children = {} } },
    }
    return h.wire(registration(input)).registered_detections[1].rotation
end
t.is_nil(
    registered_rotation({ { x = 0.4, y = 0.4 }, { x = 0.6, y = 0.4 }, { x = 0.6, y = 0.6 }, { x = 0.4, y = 0.6 } }),
    "an upright quad carries no turn"
)
t.ok(
    registered_rotation({ { x = 0.5, y = 0.4 }, { x = 0.6, y = 0.5 }, { x = 0.5, y = 0.6 }, { x = 0.4, y = 0.5 } }) ~= nil,
    "a turned quad carries its turn"
)

-- A detection on the horizon of the transform has no board place.
local horizon = registration({
    op = "register_with",
    transform = { tx = 0, ty = 0, a = 1, b = 0, c = 0, d = 1, px = 1, py = 0 },
    detections = { { label = "a", confidence = 0.9, x = 0.9, y = 0.1, width = 0.1, height = 0.1 } },
})
t.eq(#horizon.registered_detections, 0, "a box at the horizon is left out")

local flat = registration({
    expected = { { id = "a", yolo_classes = { "block" }, is_anchor = true, children = {},
        boundary = { x = 0, y = 0, width = 0, height = 10 } } },
    detections = { { detections = { { label = "block", confidence = 0.9, x = 0.4, y = 0.4, width = 0,
        height = 0 } } } },
})
t.is_nil(flat.transform, "an anchor without a size registers nothing")

-- Anchor ranks read rows top to bottom whatever order the parts arrive in,
-- even when each neighbour pair is within a row's tolerance.
local anchors = compose.modules("tables", "registration_anchors")
local a, b, c = { id = "a", x = 3, y = 0 }, { id = "b", x = 2, y = 0.7 }, { id = "c", x = 1, y = 1.4 }
for _, given in ipairs({ { a, b, c }, { c, b, a }, { b, c, a } }) do
    local read = anchors.reading_order(given, 1.0, function(p) return p.x, p.y end)
    t.eq(read[1].id .. read[2].id .. read[3].id, "bac", "one reading order for any input order")
end

if not t.summary("registration") then
    os.exit(1)
end
