-- Spatial tree prepare: drop presence-only nodes, ensure a tip.
--
-- Input: { objects = { ... } }
-- Output: { objects = { ... } }
-- The Spatial objects (all of them when none is Spatial), one marked
-- `is_anchor`: the marked one, else the largest, Spatial first. A dropped
-- node's Spatial descendants move up, keeping their place on the board.
--
-- Needs `tables`, `routines` and `object_tree` (bundle `prepare`).

local function has_spatial(o)
    return routines.has(o, routines.SPATIAL)
end

local function walk_pick(objects, best)
    object_tree.walk(objects, function(object)
        local spatial = has_spatial(object)
        local b = object.boundary or {}
        local area = math.abs(b.width or 0) * math.abs(b.height or 0)
        local take = best.id == nil
        if not take then
            if spatial ~= best.spatial then
                take = spatial
            else
                take = area > best.area
            end
        end
        if take then
            best.id = object.id
            best.area = area
            best.spatial = spatial
        end
    end)
end

local function set_anchor(objects, id)
    for _, object in ipairs(objects or {}) do
        if tostring(object.id) == tostring(id) then
            object.is_anchor = true
            return true
        end
        if set_anchor(object.children, id) then
            return true
        end
    end
    return false
end

local function ensure_spatial_anchor(objects)
    if object_tree.any(objects, function(o) return o.is_anchor end) then
        return objects
    end
    local best = {}
    walk_pick(objects, best)
    if best.id ~= nil then
        set_anchor(objects, best.id)
    end
    return objects
end

return function(input)
    local objects = tables.deep((input or {}).objects or {})
    local spatial = object_tree.keep(objects, has_spatial)
    if #spatial == 0 then
        spatial = objects
    end
    return { objects = ensure_spatial_anchor(spatial) }
end
