-- The expected-object tree. A child's `boundary` is relative to its
-- parent's origin.
--
-- walk(objects, visit) — `visit(o, x, y)` depth-first, `x, y` the object's
--                        absolute origin
-- any(objects, test)   — whether some object passes `test(o)`
-- moved(o, dx, dy)     — a copy of `o` with its boundary shifted
-- keep(objects, test)  — the objects passing `test(o)`, their subtrees
--                        filtered alike; a dropped object's kept
--                        descendants move up, offset by its origin
-- class_keys(objects, test) — the `class_match.key` set of the
--                        `yolo_classes` of the objects passing `test`
--
-- Needs `tables` and `class_match` (the latter for `class_keys` only).

local object_tree = {}

function object_tree.walk(objects, visit, ox, oy)
    for _, o in ipairs(objects or {}) do
        local b = o.boundary or {}
        local x, y = (ox or 0) + (b.x or 0), (oy or 0) + (b.y or 0)
        visit(o, x, y)
        object_tree.walk(o.children, visit, x, y)
    end
end

function object_tree.any(objects, test)
    for _, o in ipairs(objects or {}) do
        if test(o) or object_tree.any(o.children, test) then
            return true
        end
    end
    return false
end

function object_tree.moved(o, dx, dy)
    local b = o.boundary or {}
    return tables.copy(o, { boundary = tables.copy(b, { x = (b.x or 0) + dx, y = (b.y or 0) + dy }) })
end

function object_tree.keep(objects, test)
    local out = {}
    for _, o in ipairs(objects or {}) do
        local kids = object_tree.keep(o.children, test)
        if test(o) then
            out[#out + 1] = tables.copy(o, { children = kids })
        else
            local b = o.boundary or {}
            for _, kid in ipairs(kids) do
                out[#out + 1] = object_tree.moved(kid, b.x or 0, b.y or 0)
            end
        end
    end
    return out
end

function object_tree.class_keys(objects, test)
    local keys = {}
    object_tree.walk(objects, function(o)
        if test == nil or test(o) then
            for _, c in ipairs(o.yolo_classes or {}) do
                local k = class_match.key(c)
                if k ~= "" then
                    keys[k] = true
                end
            end
        end
    end)
    return keys
end

return object_tree
