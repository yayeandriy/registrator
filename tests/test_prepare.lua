-- prepare.lua: the Spatial branch and its tip.

local script_dir = (arg[0]):match("(.*/)") or "./"
local prepare = dofile(script_dir .. "compose.lua").load("prepare")
local t = dofile(script_dir .. "asserts.lua")

local function box_at(id, x, w, h, routines, anchor)
    return {
        id = id,
        boundary = { x = x, y = 0, width = w, height = h },
        rotation = 0,
        is_anchor = anchor and true or false,
        routines = routines,
        children = {},
        yolo_classes = {},
    }
end

local presence = box_at("p", 0, 1, 1, { "presence_validate" }, false)
local spatial = box_at("s", 2, 3, 3, { "spatial_validate" }, false)
local branch = prepare({ objects = { presence, spatial } })
t.eq(#branch.objects, 1, "presence-only nodes are dropped")
t.eq(branch.objects[1].id, "s", "Spatial nodes are kept")

-- A Spatial child of a dropped part keeps its place on the board.
local group = box_at("group", 100, 50, 50, { "presence_validate" }, false)
group.boundary.y = 100
local pin = box_at("pin", 1, 2, 2, { "spatial_validate" }, false)
pin.boundary.y = 2
group.children = { pin }
local promoted = prepare({ objects = { group } })
t.eq(promoted.objects[1].boundary.x, 101, "a promoted child is offset by its parent (x)")
t.eq(promoted.objects[1].boundary.y, 102, "a promoted child is offset by its parent (y)")
t.eq(group.children[1].boundary.x, 1, "the input tree is not moved")

local small = box_at("small", 0, 1, 1, { "spatial_validate" }, false)
local large = box_at("large", 2, 4, 4, { "spatial_validate" }, false)
local anchored = prepare({ objects = { small, large } })
t.ok(not anchored.objects[1].is_anchor, "small is not the implicit tip")
t.ok(anchored.objects[2].is_anchor, "largest spatial becomes the tip")

local marked = box_at("marked", 0, 1, 1, { "spatial_validate" }, true)
local other = box_at("other", 2, 9, 9, { "spatial_validate" }, false)
local kept = prepare({ objects = { marked, other } })
t.ok(kept.objects[1].is_anchor, "existing tip is kept")
t.ok(not kept.objects[2].is_anchor, "larger object is not stolen")

local none = prepare({ objects = { box_at("p1", 0, 1, 1, { "presence_validate" }, false) } })
t.eq(none.objects[1].id, "p1", "with nothing Spatial the whole tree stays")

if not t.summary("prepare") then
    os.exit(1)
end
