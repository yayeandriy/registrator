-- Profile kit: turns a profile's placements, the project's components and
-- the class catalog into what live scoring expects.
--
-- Input: {
--   objects    = { placement... },   -- id, profile_view_id, name, component_ids,
--                                     -- routines, x, y, width, height, rotation,
--                                     -- is_anchor, loose_match, children
--   components = { component... },   -- id, inspection_profile_id, name, class_ids,
--                                     -- text_values, symmetry, thresholds,
--                                     -- real_size = { long, lat } (mm),
--                                     -- wrapper_class_id | wrapper_text,
--                                     -- part_ids, wrapper_part_id
--   classes    = { class... },       -- id, label, vision_model_id
--   profile_id = "uuid",
--   draft      = { component_id, thresholds } | nil  -- unsaved thresholds
-- }
-- Output: {
--   expected = { object... },  -- placement geometry plus yolo_classes,
--                               -- yolo_class_refs, ocr_values, vision_model_id,
--                               -- symmetry, thresholds, real_size, wrapper, parts;
--                               -- children nested
--   catalog  = { component... }, -- this profile's components that can be seen:
--                                 -- id, name, yolo_classes, yolo_class_refs,
--                                 -- ocr_values
--   needles  = { "text"... },    -- OCR values the profile expects, tree order
--   presence = bool, spatial = bool  -- which routines live scoring runs;
--                                     -- a part the view must not hold
--                                     -- (`absence_validate`) runs Presence
-- }
--
-- Hosts may hand `nil` as a null sentinel; every field is read by type.

local DEFAULT_SYMMETRY = "inf"
local PRESENCE = "presence_validate"
local ABSENCE = "absence_validate"
local SPATIAL = "spatial_validate"

local function str(v)
    if type(v) == "string" then
        return v
    end
    return ""
end

local function list(v)
    return type(v) == "table" and v or {}
end

local function num(v)
    return type(v) == "number" and v or nil
end

local function trim(s)
    return (str(s):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function contains(items, value)
    for _, item in ipairs(items) do
        if item == value then
            return true
        end
    end
    return false
end

local function push_unique(items, value)
    if not contains(items, value) then
        items[#items + 1] = value
    end
end

local function by_id(items, id)
    for _, item in ipairs(items) do
        if str(item.id) == id then
            return item
        end
    end
    return nil
end

-- The placement's components that exist, in placement order.
local function linked(o, components)
    local out = {}
    for _, cid in ipairs(list(o.component_ids)) do
        local comp = by_id(components, str(cid))
        if comp then
            out[#out + 1] = comp
        end
    end
    return out
end

-- Each linked component's classes that exist, in order.
local function linked_classes(comps, classes)
    local out = {}
    for _, comp in ipairs(comps) do
        for _, class_id in ipairs(list(comp.class_ids)) do
            local cl = by_id(classes, str(class_id))
            if cl then
                out[#out + 1] = cl
            end
        end
    end
    return out
end

local function has_text(comps)
    for _, comp in ipairs(comps) do
        for _, text in ipairs(list(comp.text_values)) do
            if trim(text) ~= "" then
                return true
            end
        end
    end
    return false
end

-- A text-only part never borrows a YOLO class from its name: that would be
-- a nameless presence miss and would leave the real OCR as an extra.
local function yolo_classes(o, comps, linked_cls, classes)
    local out = {}
    for _, cl in ipairs(linked_cls) do
        push_unique(out, str(cl.label))
    end
    if #out == 0 and not has_text(comps) then
        local name = trim(o.name)
        if name ~= "" then
            local lower = name:lower()
            for _, cl in ipairs(classes) do
                if str(cl.label):lower() == lower then
                    out[1] = str(cl.label)
                    return out
                end
            end
            out[1] = name
        end
    end
    return out
end

local function class_refs(linked_cls)
    local out, seen = {}, {}
    for _, cl in ipairs(linked_cls) do
        local id = str(cl.id)
        if not seen[id] then
            seen[id] = true
            out[#out + 1] = {
                class_id = id,
                label = str(cl.label),
                vision_model_id = str(cl.vision_model_id),
            }
        end
    end
    return out
end

-- Presence YOLO needs a model; it comes only from the linked classes.
local function vision_model(linked_cls)
    for _, cl in ipairs(linked_cls) do
        if trim(cl.vision_model_id) ~= "" then
            return str(cl.vision_model_id)
        end
    end
    return nil
end

-- An unfilled router formula is not something to read.
local function ocr_values(comps)
    local out = {}
    for _, comp in ipairs(comps) do
        for _, text in ipairs(list(comp.text_values)) do
            local value = trim(text)
            if value ~= "" and value:sub(1, 1) ~= "=" and not value:find("{", 1, true) then
                push_unique(out, value)
            end
        end
    end
    return out
end

local function thresholds_of(o, comps, draft)
    local source
    if draft and contains(list(o.component_ids), str(draft.component_id)) then
        source = draft.thresholds
    elseif comps[1] then
        source = comps[1].thresholds
    end
    if type(source) ~= "table" then
        return nil
    end
    local distance, rotation = num(source.distance), num(source.rotation)
    if distance == nil and rotation == nil then
        return nil
    end
    return { distance = distance, rotation = rotation }
end

-- Millimetres; the part's `thresholds.distance` is read in them.
local function real_size_of(comps)
    local size = comps[1] and comps[1].real_size
    if type(size) == "table" and (num(size.long) or 0) > 0 and (num(size.lat) or 0) > 0 then
        return { long = size.long, lat = size.lat }
    end
end

local function symmetry_of(comps)
    if comps[1] and trim(comps[1].symmetry) ~= "" then
        return str(comps[1].symmetry)
    end
    return DEFAULT_SYMMETRY
end

local function class_need(cl)
    return { class_id = str(cl.id), label = str(cl.label), vision_model_id = str(cl.vision_model_id) }
end

-- Catalog group whose wrapper_part_id is this placement's component.
local function group_of(comp, components)
    for _, c in ipairs(components) do
        if comp and str(c.wrapper_part_id) == str(comp.id) and contains(list(c.part_ids), comp.id) then
            return c
        end
    end
end

-- Classes and texts the wrapper box must hold of the group's other parts.
local function parts_of(group, comp, components, classes)
    local out = {}
    for _, part_id in ipairs(list(group and group.part_ids)) do
        local part = str(part_id) ~= str(comp.id) and by_id(components, str(part_id))
        if part then
            for _, ref in ipairs(class_refs(linked_classes({ part }, classes))) do
                out[#out + 1] = ref
            end
            for _, text in ipairs(ocr_values({ part })) do
                out[#out + 1] = { text = text }
            end
        end
    end
    return out
end

-- Other placements of this view that are parts of the same group.
local function member_ids_of(o, objects, group, comp)
    if group == nil or comp == nil then
        return {}
    end
    local out, parts = {}, list(group.part_ids)
    for _, other in ipairs(list(objects)) do
        if str(other.profile_view_id) == str(o.profile_view_id) and str(other.id) ~= str(o.id) then
            for _, cid in ipairs(list(other.component_ids)) do
                if contains(parts, cid) and str(cid) ~= str(comp.id) then
                    out[#out + 1] = str(other.id)
                    break
                end
            end
        end
    end
    return out
end

-- The detection that stands for the whole part (`wrapper.lua`); only while it
-- is still one of the part's detections and another one, or a part of its
-- group, is left to hold. A group's wrapper is held by its wrapper class, else
-- its first class.
local function wrapper_of(comps, cls, texts, parts)
    local comp = comps[1]
    if comp == nil or #cls + #texts + #parts < 2 then
        return nil
    end
    local class_id = trim(comp.wrapper_class_id)
    if class_id ~= "" and by_id(cls, class_id) then
        return class_need(by_id(cls, class_id))
    end
    if #parts > 0 then
        return class_need(cls[1])
    end
    if class_id ~= "" then
        return nil
    end
    local text = trim(comp.wrapper_text)
    if text ~= "" and contains(texts, text) then
        return { text = text }
    end
    return nil
end

local function expected(objects, components, classes, draft)
    local out = {}
    for _, o in ipairs(list(objects)) do
        local comps = linked(o, components)
        local cls = linked_classes(comps, classes)
        local texts = ocr_values(comps)
        local group = #cls > 0 and group_of(comps[1], components) or nil
        local parts = group and parts_of(group, comps[1], components, classes) or {}
        out[#out + 1] = {
            id = str(o.id),
            profile_view_id = str(o.profile_view_id),
            name = str(o.name),
            routines = list(o.routines),
            x = num(o.x) or 0,
            y = num(o.y) or 0,
            width = num(o.width) or 0,
            height = num(o.height) or 0,
            rotation = num(o.rotation) or 0,
            is_anchor = o.is_anchor == true,
            symmetry = symmetry_of(comps),
            loose_match = o.loose_match == true,
            thresholds = thresholds_of(o, comps, draft),
            real_size = real_size_of(comps),
            yolo_classes = yolo_classes(o, comps, cls, classes),
            yolo_class_refs = class_refs(cls),
            ocr_values = texts,
            vision_model_id = vision_model(cls),
            wrapper = wrapper_of(comps, cls, texts, parts),
            parts = parts,
            member_ids = member_ids_of(o, objects, group, comps[1]),
            children = expected(o.children, components, classes, draft),
        }
    end
    return out
end

-- Components from another profile of the project are not extras here.
local function catalog(components, classes, profile_id)
    local out = {}
    local wanted = trim(profile_id)
    for _, comp in ipairs(components) do
        local owner = trim(comp.inspection_profile_id)
        if wanted == "" or owner == "" or owner == wanted then
            local yolo, cls = {}, {}
            for _, class_id in ipairs(list(comp.class_ids)) do
                local cl = by_id(classes, str(class_id))
                local label = cl and trim(cl.label) or ""
                if label ~= "" then
                    push_unique(yolo, label)
                    cls[#cls + 1] = cl
                end
            end
            local ocr = {}
            for _, text in ipairs(list(comp.text_values)) do
                local value = trim(text)
                if value ~= "" then
                    ocr[#ocr + 1] = value
                end
            end
            if #yolo > 0 or #ocr > 0 then
                out[#out + 1] = {
                    id = str(comp.id),
                    name = str(comp.name),
                    yolo_classes = yolo,
                    yolo_class_refs = class_refs(cls),
                    ocr_values = ocr,
                }
            end
        end
    end
    return out
end

local function needles(objects, out)
    for _, o in ipairs(objects) do
        for _, value in ipairs(o.ocr_values) do
            push_unique(out, value)
        end
        needles(o.children, out)
    end
    return out
end

local function uses(objects, routine)
    for _, o in ipairs(objects) do
        if contains(o.routines, routine) or uses(o.children, routine) then
            return true
        end
    end
    return false
end

local function run(input)
    input = list(input)
    local op = str(input.op)
    if op ~= "" and op ~= "prepare" then
        error("kit: unknown op " .. op)
    end
    local components, classes = list(input.components), list(input.classes)
    local draft = type(input.draft) == "table" and input.draft or nil
    local objects = expected(input.objects, components, classes, draft)
    -- A profile that names no routine is still checked for placement.
    local presence = uses(objects, PRESENCE) or uses(objects, ABSENCE)
    return {
        expected = objects,
        catalog = catalog(components, classes, input.profile_id),
        needles = needles(objects, {}),
        presence = presence,
        spatial = uses(objects, SPATIAL) or (not presence and #objects > 0),
    }
end

return run
