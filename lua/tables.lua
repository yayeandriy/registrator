-- Table helpers shared by every module.
--
-- copy(t, over)      — shallow copy, then `over`'s fields on top
-- deep(v)            — full copy of nested tables
-- sorted(list, less) — a sorted copy; items `less` does not order keep
--                      their input order

local tables = {}

function tables.copy(t, over)
    local c = {}
    for k, v in pairs(t or {}) do
        c[k] = v
    end
    for k, v in pairs(over or {}) do
        c[k] = v
    end
    return c
end

function tables.deep(v)
    if type(v) ~= "table" then
        return v
    end
    local out = {}
    for k, x in pairs(v) do
        out[k] = tables.deep(x)
    end
    return out
end

function tables.sorted(list, less)
    local order = {}
    for i, v in ipairs(list or {}) do
        order[i] = { v = v, i = i }
    end
    table.sort(order, function(a, b)
        if less(a.v, b.v) then
            return true
        end
        if less(b.v, a.v) then
            return false
        end
        return a.i < b.i
    end)
    for i, item in ipairs(order) do
        order[i] = item.v
    end
    return order
end

return tables
