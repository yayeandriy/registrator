-- Which checks a placement runs (`routines`).
--
-- has(o, name) — `o.routines` lists `name`

local routines = {
    PRESENCE = "presence_validate",
    SPATIAL = "spatial_validate",
    ABSENCE = "absence_validate",
}

function routines.has(o, name)
    for _, r in ipairs(o and o.routines or {}) do
        if r == name then
            return true
        end
    end
    return false
end

return routines
