-- Which component a found box is (`populate.lua`): class and text identity,
-- the candidates, board areas and fresh names.
--
-- Needs `text` and `boxes`, and `zone` for `in_areas`.

local populate_match = {}

local function key(s)
    return (text.trim(s):upper():gsub("%s+", ""))
end
populate_match.key = key

local function contains(list, value)
    for _, v in ipairs(list or {}) do
        if v == value then
            return true
        end
    end
    return false
end
populate_match.contains = contains

function populate_match.already_placed(placed, component_id, box, threshold)
    for _, p in ipairs(placed or {}) do
        if p.component_id == component_id and boxes.iou(p, box) >= threshold then
            return true
        end
    end
    return false
end

-- Whether the middle of `d` lies in `box`.
function populate_match.inside(box, d)
    local cx, cy = boxes.center(d)
    return cx >= box.x and cx <= box.x + box.width and cy >= box.y and cy <= box.y + box.height
end

function populate_match.in_areas(areas, d)
    if areas == nil or #areas == 0 then
        return true
    end
    local cx, cy = boxes.center(d)
    for _, points in ipairs(areas) do
        if zone.point_in_zone(points, cx, cy) then
            return true
        end
    end
    return false
end

-- A class box's class: the one its `class_id` names (the model's class
-- mapping), else the one labelled like it.
function populate_match.class_of(d, classes)
    local id = text.trim(d.class_id)
    local wanted = key(d.label)
    for _, c in ipairs(classes or {}) do
        if (id ~= "" and c.id == id) or (id == "" and key(c.label) == wanted) then
            return c
        end
    end
    return nil
end

local function holds_text(c, read)
    for _, t in ipairs(c.text_values or {}) do
        if key(t) == key(read) then
            return true
        end
    end
    return false
end

-- Every component a box is, best first: those reading its text, else
-- (no text) those linked to its class; then those named like it, never,
-- for a class box, one that only reads texts.
function populate_match.matching(components, read, class, name)
    local out, seen = {}, {}
    local function add(c)
        if not seen[c] then
            seen[c] = true
            out[#out + 1] = c
        end
    end
    for _, c in ipairs(components) do
        if read ~= "" then
            if holds_text(c, read) then
                add(c)
            end
        elseif class ~= nil and contains(c.class_ids, class.id) then
            add(c)
        end
    end
    for _, c in ipairs(components) do
        local reads_only = #(c.class_ids or {}) == 0 and #(c.text_values or {}) > 0
        if key(c.name) == key(name) and not (class ~= nil and reads_only) then
            add(c)
        end
    end
    return out
end

-- Of `only`, those reading the box's text, then those linked to its class.
function populate_match.only_matching(components, only, read, class)
    local out = {}
    for _, c in ipairs(components) do
        if contains(only, c.id) and read ~= "" and holds_text(c, read) then
            out[#out + 1] = c
        end
    end
    for _, c in ipairs(components) do
        if contains(only, c.id) and class ~= nil and contains(c.class_ids, class.id) then
            out[#out + 1] = c
        end
    end
    return out
end

-- `base`, else `base 2`, `base 3`…: the first no component is named.
function populate_match.free_name(base, used)
    local n = 2
    if not used[key(base)] then
        return base
    end
    while used[key(base .. " " .. n)] do
        n = n + 1
    end
    return base .. " " .. n
end

return populate_match
