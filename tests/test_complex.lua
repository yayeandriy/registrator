-- Complex component gate: members must match for the wrapper to pass.

local script_dir = (arg[0]):match("(.*/)") or "./"
local t = dofile(script_dir .. "asserts.lua")
local complex = dofile(script_dir .. "compose.lua").modules("text", "tables", "class_match", "normalisator",
    "matcher", "expected", "pose", "spatial", "complex")

local function obj(id, status)
    return { id = id, status = status, yolo_classes = { "square" } }
end

local expected = {
    {
        id = "sq",
        is_anchor = true,
        member_ids = { "label", "bolt" },
        children = {},
    },
}

local p, s = complex.demote(expected, {
    objects = {
        obj("sq", "matched"),
        obj("label", "missing"),
        obj("bolt", "matched"),
    },
    matched = 2,
    total = 3,
}, {
    objects = {
        obj("sq", "matched"),
        obj("bolt", "matched"),
    },
    matched = 2,
    total = 2,
})
t.eq(p.objects[1].status, "missing", "a matched wrapper with a failed member is demoted")
t.eq(s.objects[1].status, "missing", "Spatial demotes the same wrapper")
t.eq(p.matched, 1, "Presence matched recounts after demote")
t.close(p.score, 1 / 3, 1e-9, "and the score follows")

local unscored = complex.demote(expected, { objects = { obj("sq", "matched") } }, nil)
t.eq(unscored.objects[1].status, "matched", "a member no routine scored this tick does not demote")


if not t.summary("complex") then
    os.exit(1)
end
