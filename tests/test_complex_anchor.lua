-- Complex components as anchors: two tips of one class told apart by the
-- parts placed inside them. Each zone binds the box that holds its own
-- parts, whatever order the detections come in; a plain tip takes a box
-- no complex tip holds.

local script_dir = (arg[0]):match("(.*/)") or "./"
local compose = dofile(script_dir .. "compose.lua")
local root = script_dir .. "../"
local live = compose.load("live")
local t = dofile(script_dir .. "asserts.lua")
local json = dofile(root .. "lua/json.lua")

local MODEL = "2353bf0c-1d76-4d4d-a6ee-aa7287d725c0"
local SQUARE = { class_id = "sq", label = "square", vision_model_id = MODEL }
local PIN = { class_id = "pin", label = "pin", vision_model_id = MODEL }

local function round(v)
    return json.decode(json.encode(v))
end

local function placement(id, x, size, fields)
    local o = {
        id = id,
        yolo_classes = {},
        yolo_class_refs = {},
        boundary = { x = x, y = 2, width = size, height = size },
        rotation = 0,
        is_anchor = false,
        routines = { "spatial_validate" },
        vision_model_id = MODEL,
        children = {},
        ocr_values = {},
    }
    for k, v in pairs(fields) do
        o[k] = v
    end
    return o
end

local function tip(id, x, parts)
    local o = placement(id, x, 10, {
        yolo_classes = { "square" },
        yolo_class_refs = { SQUARE },
        is_anchor = true,
        wrapper = parts and SQUARE or nil,
        parts = parts or {},
    })
    o.boundary.y = 0
    return o
end

local function text(id, x, value)
    return placement(id, x, 6, { ocr_values = { value }, routines = { "presence_validate" } })
end

local function pin(id, x)
    return placement(id, x, 6, { yolo_classes = { "pin" }, yolo_class_refs = { PIN } })
end

local function board(a_parts, b_parts)
    return {
        tip("a", 0, a_parts),
        text("a-text", 2, "C144"),
        pin("a-pin", 12),
        tip("b", 40, b_parts),
        text("b-text", 42, "C145"),
        pin("b-pin", 52),
    }
end

local function rect(x0, x1)
    return { { x = x0, y = -2 }, { x = x1, y = -2 }, { x = x1, y = 12 }, { x = x0, y = 12 } }
end

local ZONES = { { object_id = "a", points = rect(-2, 22) }, { object_id = "b", points = rect(38, 62) } }

-- Board units are a hundredth of the frame. The board stands turned
-- round: "b" is seen first, on the left, and "a" on the right.
local function frame()
    local function det(ref, x, size, kind)
        local d = { label = ref.label, kind = kind, confidence = 0.9, x = x, y = 0.12, width = size, height = size }
        d.class_id = ref.class_id
        return d
    end
    local b_square, a_square = det(SQUARE, 0.10, 0.10), det(SQUARE, 0.50, 0.10)
    b_square.y, a_square.y = 0.10, 0.10
    return {
        t = 0,
        detections = {
            b_square,
            det({ label = "C145" }, 0.12, 0.06, "ocr"),
            det(PIN, 0.22, 0.06),
            a_square,
            det({ label = "C144" }, 0.52, 0.06, "ocr"),
            det(PIN, 0.62, 0.06),
        },
    }
end

local function run(expected, zones)
    return round(live({
        expected = expected,
        frames = { frame(), frame(), frame() },
        spatial = true,
        frame_aspect = 1,
        zones = zones or ZONES,
    }))
end

local function region_x(result, id)
    for _, seen in ipairs(result.visible_zones or {}) do
        if seen.object_id == id then
            local sum = 0
            for _, p in ipairs(seen.region) do
                sum = sum + p.x
            end
            return sum / #seen.region
        end
    end
    return nil
end

local function status(result, id)
    for _, row in ipairs(result.spatial and result.spatial.objects or {}) do
        if row.id == id then
            return row.status
        end
    end
    return nil
end

local plain = run(board())
t.ok(region_x(plain, "a") < 0.4, "without parts the first tip takes the first square")

local parted = run(board({ { text = "C144" } }, { { text = "C145" } }))
t.ok(region_x(parted, "a") > 0.4, "the tip holding C144 places its zone on the right")
t.ok(region_x(parted, "b") < 0.4, "the tip holding C145 places its zone on the left")
t.eq(status(parted, "a-pin"), "matched", "each zone scores its own pin")
t.eq(status(parted, "b-pin"), "matched", "the other zone's pin too")

local one = run(board({ { text = "C144" } }))
t.ok(region_x(one, "a") > 0.4, "a complex tip takes the square holding its part")
t.ok(region_x(one, "b") < 0.4, "a plain tip takes the square no complex tip holds")

local unread = run(board({ { text = "C144" }, PIN }), { ZONES[1] })
t.eq(#unread.visible_zones, 0, "a tip whose box misses a part binds nothing")
t.eq(unread.lacks and unread.lacks.a and unread.lacks.a[1].label, "pin", "and says which part it misses")

-- A settled zoned tip drops its own row; its members still let it score.
local gated = board({ { text = "C144" } }, { { text = "C145" } })
gated[1].member_ids = { "a-text", "a-pin" }
gated[4].member_ids = { "b-text", "b-pin" }
local scored = run(gated)
t.eq(scored.anchor, "found", "a complex tip holding its parts is the anchor")
t.eq(status(scored, "a-pin"), "matched", "and the view is scored")

-- A text placed Spatially inside a zone is read there like any other part.
local texted = board({ { text = "C144" } }, { { text = "C145" } })
texted[2].routines = { "spatial_validate" }
texted[5].routines = { "spatial_validate" }
local read = run(texted)
t.eq(status(read, "a-text"), "matched", "a zone scores the text of its own tip")
t.eq(status(read, "b-text"), "matched", "and the other zone its own")

if not t.summary("complex_anchor") then
    os.exit(1)
end
