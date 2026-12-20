-- Live inspect with an anchor's zone: one zone is enough, a zone of
-- another view's tip is left out, and Presence counts only what lies in
-- the zone's region as the tip places it in the frame.

local script_dir = (arg[0]):match("(.*/)") or "./"
local compose = dofile(script_dir .. "compose.lua")
local root = script_dir .. "../"
local live = compose.load("live")
local t = dofile(script_dir .. "asserts.lua")
local json = dofile(root .. "lua/json.lua")

local function round(v)
    return json.decode(json.encode(v))
end

local TIP = "bbbbbbbb-0000-4000-8000-000000000001"
local INSIDE = "bbbbbbbb-0000-4000-8000-000000000002"
local OUTSIDE = "bbbbbbbb-0000-4000-8000-000000000003"

local function box(id, class, x, anchor)
    return {
        id = id,
        yolo_classes = { class },
        boundary = { x = x, y = 0, width = 8, height = 8 },
        rotation = 0,
        is_anchor = anchor,
        routines = { "presence_validate", "spatial_validate" },
        presence = true,
        vision_model_id = "2353bf0c-1d76-4d4d-a6ee-aa7287d725c0",
        children = {},
        ocr_values = {},
    }
end

local expected = {
    box(TIP, "block", 0, true),
    box(INSIDE, "pin", 12, false),
    box(OUTSIDE, "pin", 60, false),
}

-- Board units are a hundredth of the frame; the tip sits at (0.1, 0.1).
local function frame()
    return {
        t = 0,
        detections = {
            { label = "block", confidence = 0.9, x = 0.10, y = 0.10, width = 0.08, height = 0.08 },
            { label = "pin", confidence = 0.9, x = 0.22, y = 0.10, width = 0.08, height = 0.08 },
            { label = "pin", confidence = 0.9, x = 0.70, y = 0.10, width = 0.08, height = 0.08 },
        },
    }
end

local around_tip = {
    object_id = TIP,
    points = { { x = -2, y = -2 }, { x = 22, y = -2 }, { x = 22, y = 10 }, { x = -2, y = 10 } },
}

local function run(zones)
    return round(live({
        expected = expected,
        frames = { frame(), frame(), frame() },
        presence = true,
        spatial = true,
        frame_aspect = 1,
        zones = zones,
    }))
end

local function missing(result)
    local count = 0
    for _, row in ipairs(result.presence and result.presence.objects or {}) do
        if row.status == "missing" then
            count = count + 1
        end
    end
    return count
end

local plain = run({})
t.eq(#plain.visible_zones, 0, "no zone: nothing zoned")
t.eq(missing(plain), 0, "no zone: both pins count for Presence")

local zoned = run({ around_tip })
t.eq(zoned.anchor, "found", "one zone: the tip is found")
t.eq(#zoned.visible_zones, 1, "one zone is enough to zone the view")
local seen = zoned.visible_zones[1]
t.eq(seen.object_id, TIP, "the tip's zone is seen")
t.eq(#zoned.zone_regions, 1, "a zone seen whole is placed on the picture")
t.close(zoned.zone_regions[1].region[1].x, 0.08, 1e-6, "the region follows the tip into the frame")
t.eq(missing(zoned), 1, "the pin outside the region does not count for Presence")


local late = round(live({
    expected = expected,
    frames = { { t = 0, detections = {} }, frame(), frame() },
    presence = true,
    spatial = true,
    frame_aspect = 1,
    zones = { around_tip },
}))
t.eq(late.anchor, "found", "a tip missing from the first frames is still found in the window")
t.eq(#late.zone_regions, 1, "and its zone is placed")

local finished = round(live({
    expected = expected,
    frames = { frame(), frame(), frame() },
    presence = true,
    spatial = true,
    frame_aspect = 1,
    zones = { around_tip },
    completed_zone_ids = { TIP },
}))
t.eq(#finished.visible_zones, 0, "a zone scored for good is not scored again")
t.eq(#finished.zone_regions, 1, "but it is still placed on the picture")
t.eq(finished.zone_regions[1].object_id, TIP, "by its tip")

local elsewhere = run({ { object_id = "bbbbbbbb-0000-4000-8000-0000000000ff", points = around_tip.points } })
t.eq(#elsewhere.visible_zones, 0, "a zone of another view's tip is left out")
t.eq(missing(elsewhere), 0, "and filters nothing")

-- A Spatial surplus found inside a zone's region wears the zone's tip.
local with_extra = frame()
with_extra.detections[#with_extra.detections + 1] =
    { label = "pin", confidence = 0.9, x = 0.18, y = 0.10, width = 0.04, height = 0.04 }
local surplus = round(live({
    expected = expected,
    frames = { with_extra, with_extra, with_extra },
    presence = false,
    spatial = true,
    frame_aspect = 1,
    zones = { around_tip },
}))
local pins = 0
for _, d in ipairs(surplus.spatial.extra_detections or {}) do
    if d.label == "pin" then
        pins = pins + 1
        t.eq(d.zone, TIP, "the surplus names the zone it is in")
    end
end
t.eq(pins, 1, "the surplus is listed once")

-- A profile class outside every zone, beyond the parts placed there, is a
-- surplus of no zone, listed with Spatial's; it is not judged while a zone is out of view.
local stray = frame()
stray.detections[#stray.detections + 1] =
    { label = "pin", confidence = 0.8, x = 0.50, y = 0.60, width = 0.04, height = 0.04 }
local function strays(frames, zones)
    local out = round(live({
        expected = expected,
        frames = frames,
        presence = true,
        spatial = true,
        frame_aspect = 1,
        zones = zones,
    }))
    local found = {}
    for _, d in ipairs(out.spatial and out.spatial.extra_detections or {}) do
        found[#found + 1] = d
    end
    return found
end
local loose = strays({ stray, stray, stray }, { around_tip })
t.eq(#loose, 1, "one surplus outside the zones (the pin placed there is not one)")
t.eq(loose[1] and loose[1].label, "pin", "named by its class")
t.eq(loose[1] and loose[1].zone, nil, "of no zone")
local none_seen = strays({ { t = 0, detections = { stray.detections[3] } } }, { around_tip })
t.eq(#none_seen, 0, "nothing is judged while the zone is out of view")

if not t.summary("live zones") then
    os.exit(1)
end
