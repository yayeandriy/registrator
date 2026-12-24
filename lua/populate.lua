-- Populate a view from what a model found on its still: which component
-- each found box is, which components are new, and where each box sits.
--
--   populate.place {
--     detections = { { label, confidence, x, y, width, height, rotation?, kind = "yolo"|"ocr", class_id? } },
--     components = { { id, name, class_ids, text_values } },
--     classes    = { { id, label } },     -- the view model's classes
--     placed     = { { component_id, x, y, width, height } } | nil,  -- on the view already
--     counted    = { component_id } | nil,  -- with Presence on the view
--     only       = { component_id } | nil,  -- place into these alone
--     picked     = { class_id } | nil,      -- read these classes' boxes alone; none of `classes` = all
--     none_picked = true | nil,             -- with `picked`, none of `classes` = none
--     reads      = "yolo"|"ocr"|"all" | nil, -- which boxes count; nil = all
--     kind       = "spatial"|"presence" | nil, -- what a box becomes; nil = spatial
--     areas      = { { { x, y } } } | nil,  -- polygons on the board; none = the whole board
--     iou        = 0.5 | nil,
--     separate   = true | nil,           -- each box its own component
--   } -> {
--     placements     = { { component_id? , new?, x, y, width, height, rotation } },
--     counts         = { { component_id?, new?, count } },  -- kind = "presence"
--     new_components = { { name, class_ids, text_values, width, height, geometry? } },
--     skipped        = <boxes with no label>,
--     duplicates     = <boxes already placed>,
--     outside        = <boxes none of `only` is>,
--     unpicked       = <class boxes of classes not `picked`>,
--     conflicts      = <boxes of components the view holds the other way>,
--     out_of_area    = <boxes whose middle lies in none of `areas`>,
--   }
--
-- Boxes are in board units. Overlapping class boxes collapse to the most
-- confident one, whatever their classes (class-agnostic NMS); text boxes
-- are kept as found. A class box takes the first text box whose middle lies
-- inside it as its text. A box is the component whose texts hold its text;
-- else, with no text, the one linked to its class; else one named like it,
-- though never, for a class box, one that only reads texts; else a new
-- component, made once per text or class. A placement names a
-- catalog component by `component_id` or a new one by `new` (its index in
-- `new_components`). A box of a catalog component that overlaps one of that
-- component's `placed` boxes by `iou` or more is already placed and dropped.
-- With `only`, a box goes to the first of those components whose texts hold
-- its text, else the first linked to its class; nothing is made, names do
-- not count, and a box none of them is counts as `outside`.
-- With `areas`, a box (class or text) whose middle lies in none of those
-- polygons is dropped first, as `out_of_area`.
-- `reads = "yolo"` drops the text boxes (no box takes a text); `"ocr"`
-- drops the class boxes. With `picked`, a class box whose label is none of
-- those classes is dropped before anything else, as `unpicked`; a `picked`
-- holding none of `classes` picks every class, or none with `none_picked`. A component is placed by Spatial boxes or counted
-- by Presence on a view, not both: Spatial skips the boxes of `counted`
-- components, Presence those of components with `placed` boxes, each as a
-- conflict. Presence makes no placements; each component's boxes become
-- its count, in the order first found.
--
-- With `separate`, a box goes to the first component it is that is free
-- (Spatial: holds no `placed` box; either: took no box earlier in this
-- call), else to a new one of its own, named after it and numbered past
-- the names taken ("square", "square 2"); Presence counts each so 1. A
-- Spatial box overlapping a `placed` box of any of them is a duplicate.
-- None free, a box goes to the first with `only`, and is a conflict when
-- the first is held the other way.
--
-- Needs `text`, `boxes` and `populate_match` (with its `zone`).

local populate = {}
local match = populate_match

local DEFAULT_IOU = 0.5

-- `picked`, unless it names none of `classes` and `none_picked` is unset.
local function picked_of(input)
    local picked = input.picked
    if picked == nil or input.none_picked then
        return picked
    end
    for _, class in ipairs(input.classes or {}) do
        if match.contains(picked, class.id) then
            return picked
        end
    end
    return nil
end

-- The boxes that count, the overlapping class boxes collapsed and the text
-- boxes after them; why the others do not, tallied into `out`.
local function sift(input, threshold, out)
    local found, texts = {}, {}
    local picked, reads = picked_of(input), input.reads or "all"
    for _, d in ipairs(input.detections or {}) do
        local ocr = text.is_ocr(d.kind)
        if (ocr and reads == "yolo") or (not ocr and reads == "ocr") then
            -- not read
        elseif not match.in_areas(input.areas, d) then
            out.out_of_area = out.out_of_area + 1
        elseif text.trim(d.label) == "" then
            out.skipped = out.skipped + 1
        elseif ocr then
            texts[#texts + 1] = d
        else
            local class = picked ~= nil and match.class_of(d, input.classes) or nil
            if picked ~= nil and not (class ~= nil and match.contains(picked, class.id)) then
                out.unpicked = out.unpicked + 1
            else
                found[#found + 1] = d
            end
        end
    end
    local kept = boxes.nms(found, function(k, d)
        return boxes.iou(k, d) >= threshold
    end)
    for _, d in ipairs(texts) do
        kept[#kept + 1] = d
    end
    return kept, texts
end

-- The text a box carries and its class.
local function read_of(d, texts, classes)
    if text.is_ocr(d.kind) then
        return text.trim(d.label), nil
    end
    local class = match.class_of(d, classes)
    for _, t in ipairs(texts) do
        if match.inside(d, t) then
            return text.trim(t.label), class
        end
    end
    return "", class
end

-- One more box of the component `by` ("component_id" or "new") `id`.
local function tally(run, by, id)
    local k = by .. ":" .. tostring(id)
    local entry = run.count_of[k]
    if entry == nil then
        entry = { count = 0 }
        entry[by] = id
        run.count_of[k] = entry
        run.out.counts[#run.out.counts + 1] = entry
    end
    entry.count = entry.count + 1
end

-- The component a box goes to, and whether it is already placed.
local function choose(run, placement, candidates)
    if not run.separate then
        return candidates[1], false
    end
    local existing, duplicate = nil, false
    for _, c in ipairs(candidates) do
        duplicate = duplicate
            or (not run.presence and match.already_placed(run.input.placed, c.id, placement, run.threshold))
        if existing == nil and not run.taken[c.id] and not match.contains(run.other, c.id) then
            existing = c
        end
    end
    local first = candidates[1]
    if existing == nil and first ~= nil and (run.input.only ~= nil or match.contains(run.other, first.id)) then
        existing = first
    end
    return existing, duplicate
end

-- The index of the new component a box is, made on its first box.
local function new_component(run, d, name, read, class)
    local k = match.key(name)
    local index = not run.separate and run.by_key[k] or nil
    if index == nil then
        local named = run.separate and match.free_name(name, run.used) or name
        run.used[match.key(named)] = true
        local fresh = run.out.new_components
        fresh[#fresh + 1] = {
            name = named,
            class_ids = class ~= nil and { class.id } or {},
            text_values = read ~= "" and { read } or {},
            width = d.width,
            height = d.height,
            geometry = class ~= nil and class.geometry or nil,
        }
        index = #fresh
        run.by_key[k] = index
    end
    return index
end

-- Places or counts one box.
local function take(run, d, read, class)
    local out, only = run.out, run.input.only
    local name = read ~= "" and read or text.trim(d.label)
    local placement = { x = d.x, y = d.y, width = d.width, height = d.height, rotation = d.rotation or 0 }
    local candidates = only ~= nil and match.only_matching(run.components, only, read, class)
        or match.matching(run.components, read, class, name)
    local existing, duplicate = choose(run, placement, candidates)
    if duplicate then
        out.duplicates = out.duplicates + 1
        return
    elseif existing == nil and only ~= nil then
        out.outside = out.outside + 1
        return
    elseif existing ~= nil and match.contains(run.other, existing.id) then
        out.conflicts = out.conflicts + 1
        return
    end
    if existing == nil then
        local index = new_component(run, d, name, read, class)
        if run.presence then
            return tally(run, "new", index)
        end
        placement.new = index
    else
        if not run.presence and match.already_placed(run.input.placed, existing.id, placement, run.threshold) then
            out.duplicates = out.duplicates + 1
            return
        end
        run.taken[existing.id] = true
        if run.presence then
            return tally(run, "component_id", existing.id)
        end
        placement.component_id = existing.id
    end
    out.placements[#out.placements + 1] = placement
end

function populate.place(input)
    local out = {
        placements = {}, counts = {}, new_components = {},
        skipped = 0, duplicates = 0, outside = 0, unpicked = 0, conflicts = 0, out_of_area = 0,
    }
    local run = {
        input = input,
        out = out,
        threshold = tonumber(input.iou) or DEFAULT_IOU,
        presence = input.kind == "presence",
        separate = input.separate == true,
        components = input.components or {},
        count_of = {},
        by_key = {},
        taken = {},
        used = {},
    }
    local holders = {}
    for _, p in ipairs(input.placed or {}) do
        holders[#holders + 1] = p.component_id
    end
    run.other = run.presence and holders or (input.counted or {})
    for _, id in ipairs(run.presence and {} or holders) do
        run.taken[id] = true
    end
    for _, c in ipairs(run.components) do
        run.used[match.key(c.name)] = true
    end
    local kept, texts = sift(input, run.threshold, out)
    for _, d in ipairs(kept) do
        take(run, d, read_of(d, texts, input.classes))
    end
    return out
end

return populate
