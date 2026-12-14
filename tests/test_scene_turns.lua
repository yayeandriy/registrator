-- A plate seen as one upright anchor box: turned half way round, with a
-- part moved a hole over, and with parts gone beside a bare hole read
-- weakly as a part. Registration then layout, as the live window runs.

local script_dir = (arg[0]):match("(.*/)")
local compose = dofile(script_dir .. "compose.lua")
local registration = compose.load("registration")
local layout = compose.load("layout")
local t = dofile(script_dir .. "asserts.lua")

-- A 200×200 plate with 5×5 holes 40 apart; parts are 16 across.
local function hole(row, col)
    return 20.0 + 40.0 * (col - 1), 20.0 + 40.0 * (row - 1)
end

local function part(id, class, row, col)
    local x, y = hole(row, col)
    return {
        id = id,
        yolo_classes = { class },
        boundary = { x = x - 8.0, y = y - 8.0, width = 16.0, height = 16.0 },
        rotation = 0.0,
        is_anchor = false,
        children = {},
    }
end

local expected = {
    {
        id = "plate",
        yolo_classes = { "square" },
        boundary = { x = 0.0, y = 0.0, width = 200.0, height = 200.0 },
        rotation = 0.0,
        is_anchor = true,
        children = {},
    },
    part("b1", "boltik", 2, 1),
    part("b2", "boltik", 2, 4),
    part("w1", "wintik", 3, 2),
    part("w2", "wintik", 4, 3),
    part("w3", "wintik", 4, 5),
}

-- The board turned 180° at 0.001 of the frame per unit.
local function seen(class, row, col, confidence)
    local x, y = hole(row, col)
    local fx, fy = 0.6 - 0.001 * x, 0.6 - 0.001 * y
    return {
        label = class,
        confidence = confidence or 0.9,
        x = fx - 0.008,
        y = fy - 0.008,
        width = 0.016,
        height = 0.016,
        kind = "yolo",
    }
end

local plate = { label = "square", confidence = 0.95, x = 0.4, y = 0.4, width = 0.2, height = 0.2, kind = "yolo" }

local function statuses(detections)
    local reg = registration({ expected = expected, detections = { { t = 0.0, detections = detections } } })
    local result = layout({
        expected = expected,
        registered_detections = reg.registered_detections,
        thresholds = { position = 15.0, rotation = 30.0 },
    })
    local out = {}
    for _, o in ipairs(result.objects) do
        out[o.id] = o.status
    end
    return out, result, reg
end

do
    local got, _, reg = statuses({
        plate,
        seen("boltik", 2, 1),
        seen("boltik", 2, 4),
        seen("wintik", 3, 2),
        seen("wintik", 4, 3),
        seen("wintik", 4, 5),
    })
    local turn = math.deg(math.atan(reg.transform.c, reg.transform.a))
    t.close(math.abs(turn), 180.0, 1.0, "upright plate box: the scene finds the half turn")
    for _, id in ipairs({ "b1", "b2", "w1", "w2", "w3" }) do
        t.eq(got[id], "matched", "turned plate: " .. id .. " on its slot")
    end
end

do
    local got = statuses({
        plate,
        seen("boltik", 2, 2),
        seen("boltik", 2, 4),
        seen("wintik", 3, 2),
        seen("wintik", 4, 3),
        seen("wintik", 3, 5),
    })
    t.eq(got.b1, "mispositioned", "moved boltik is off its slot")
    t.eq(got.w3, "mispositioned", "moved wintik is off its slot")
    for _, id in ipairs({ "b2", "w1", "w2" }) do
        t.eq(got[id], "matched", "moved parts do not bend the fit: " .. id)
    end
end

do
    local got, result = statuses({
        plate,
        seen("boltik", 2, 1),
        seen("wintik", 3, 2),
        seen("wintik", 4, 3),
        seen("wintik", 2, 3, 0.6),
    })
    t.eq(got.b2, "missing", "gone boltik is missing")
    t.eq(got.w3, "missing", "a weak read on a bare hole does not stand in for a gone part")
    for _, id in ipairs({ "b1", "w1", "w2" }) do
        t.eq(got[id], "matched", "parts beside the gone ones stay on their slots: " .. id)
    end
    t.eq(result.extra, 0, "the weak read is not an extra part")
end

if not t.summary("scene_turns") then
    os.exit(1)
end
