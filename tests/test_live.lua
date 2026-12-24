-- Live extras / searching gate / fill / transform agreement.

local script_dir = (arg[0]):match("(.*/)") or "./"
local compose = dofile(script_dir .. "compose.lua")
local root = script_dir .. "../"
local live = compose.load("live")
local inner = compose.internals("live", {
    "transform_agrees", "consensus_transform", "registered_for_spatial_validation",
})
local t = dofile(script_dir .. "asserts.lua")
local h = dofile(script_dir .. "helpers.lua")
local json = h.json

local round = h.wire

local function box(id, class, x, routines, anchor)
    local presence = false
    for _, r in ipairs(routines) do
        if r == "presence_validate" then
            presence = true
        end
    end
    return {
        id = id,
        yolo_classes = { class },
        boundary = { x = x, y = 0, width = 8, height = 8 },
        rotation = 0,
        is_anchor = anchor and true or false,
        routines = routines,
        presence = presence,
        vision_model_id = "2353bf0c-1d76-4d4d-a6ee-aa7287d725c0",
        children = {},
        ocr_values = {},
    }
end

-- Presence-only miss is listed.
local presence_miss = round(live({
    expected = { box("aaaaaaaa-0000-4000-8000-000000000001", "square", 20, { "presence_validate" }, true) },
    frames = {
        {
            t = 0,
            detections = {
                { label = "blocklock", confidence = 0.9, x = 0.1, y = 0.1, width = 0.2, height = 0.05 },
            },
        },
    },
    presence = true,
    spatial = false,
    frame_aspect = 1,
}))
t.eq(presence_miss.anchor, "not_required", "presence-only: no anchor wait")
t.not_nil(presence_miss.presence, "presence-only: result")
t.eq(presence_miss.presence.objects[1].status, "missing", "presence-only miss")
t.eq(presence_miss.presence.objects[1].match_kind, "yolo", "presence-only yolo row")

-- Unseen spatial anchor → searching, no rows.
local searching = round(live({
    expected = {
        box("aaaaaaaa-0000-4000-8000-000000000002", "block", 0, { "spatial_validate" }, true),
        box("aaaaaaaa-0000-4000-8000-000000000003", "pin-side", 12, { "spatial_validate" }, false),
    },
    frames = {
        {
            t = 0,
            detections = {
                { label = "pin-side", confidence = 0.9, x = 0.22, y = 0.10, width = 0.06, height = 0.10 },
            },
        },
    },
    presence = true,
    spatial = true,
    frame_aspect = 1,
}))
t.eq(searching.anchor, "searching", "unseen anchor searches")
t.is_nil(searching.spatial, "searching: no spatial rows")
t.is_nil(searching.presence, "searching: no presence rows")

local good = { tx = 0.052, ty = 0.146, a = 0.001144, b = 0, c = 0, d = 0.000644, px = 0, py = 0 }
local bad = { tx = 0.366, ty = 0.234, a = 0.000528, b = 0, c = 0, d = 0.000297, px = 0, py = 0 }
t.ok(inner.transform_agrees(good, good), "a transform agrees with itself")
t.ok(not inner.transform_agrees(good, bad), "second block transform does not agree")
local consensus = inner.consensus_transform({ good, good, false, good, good, bad, good })
t.close(consensus.tx, 0.052, 1e-9, "consensus picks the cluster")

local function pin(label, x)
    return { label = label, confidence = 0.9, x = x, y = 0, width = 8, height = 8, kind = "yolo" }
end
local filled = inner.registered_for_spatial_validation({ pin("pin-side", 0) }, {
    { detections = { pin("pin-side", 0) } },
    { detections = { pin("pin-side", 0), pin("blocklock", 40) } },
})
t.eq(#filled, 2, "fill restores a dropped label")
t.eq(filled[2].label, "blocklock", "fill takes it from the latest frame")

-- A scorer that cannot run says so instead of reporting every part missing.
t.ok(not pcall(live, {
    expected = { box("aaaaaaaa-0000-4000-8000-000000000004", "block", 0, { "spatial_validate" }, true) },
    frames = { { t = 0, detections = { { label = "block", confidence = 0.9, x = 0.2, y = 0.2 } } } },
    spatial = true,
    frame_aspect = 1,
}), "a detection without a size raises")

-- A mask quad is scored by its image bounds, not by the detector's box.
local quad = {
    { x = 0.2, y = 0.2 }, { x = 0.6, y = 0.2 }, { x = 0.6, y = 0.3 }, { x = 0.2, y = 0.3 },
}
local turned = { label = "square", confidence = 0.5, x = 0.4, y = 0.1, width = 0.1,
    height = 0.4, kind = "yolo", corners = quad }
local quadded = round(live({
    expected = { box("aaaaaaaa-0000-4000-8000-000000000005", "square", 20, { "presence_validate" }, true) },
    frames = { { t = 0, detections = { turned } } },
    presence_overlay = { pin("square", 0), turned },
    presence = true,
    frame_aspect = 1,
}))
local extra = quadded.presence.extra_detections[1]
t.close(extra.x, 0.2, 1e-9, "quad left edge")
t.close(extra.y, 0.2, 1e-9, "quad top edge")
t.close(extra.width, 0.4, 1e-9, "quad width")
t.close(extra.height, 0.1, 1e-9, "quad height")
t.is_nil(extra.corners, "the overlay is reported without its quad")

if not t.summary("live") then
    os.exit(1)
end
