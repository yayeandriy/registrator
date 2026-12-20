-- Where each verdict row is listed: its outcome, and the routine it sits
-- under. Hosts group and word the lines; these decide which group.
--
--   verdict.lines { rows = { Row }, objects = { { id, routines } } }
--     -> { lines = { { outcome = "pass"|"pending"|"fail",
--                      routine = "presence"|"spatial"|"both"|"absence"|"extra" } } }
--
-- `lines` is aligned with `rows`. Matched passes, pending waits, any other
-- status (extra and unknown spellings too) fails. An extra row is listed
-- as extra; another row under its object's routines (Absence for a part the
-- view must not hold), Presence when the object runs none or is not in
-- `objects`.

local lines = {}

local PRESENCE = "presence_validate"
local SPATIAL = "spatial_validate"
local ABSENCE = "absence_validate"

local function outcome(status)
    if status == "matched" then
        return "pass"
    elseif status == "pending" or status == nil or status == "" then
        return "pending"
    end
    return "fail"
end

local function routines_by_id(objects)
    local by_id = {}
    for _, object in ipairs(objects or {}) do
        local runs = {}
        for _, routine in ipairs(object.routines or {}) do
            runs[routine] = true
        end
        by_id[object.id] = runs
    end
    return by_id
end

local function routine(row, by_id)
    if row.status == "extra" then
        return "extra"
    end
    local runs = (row.object_id and by_id[row.object_id]) or {}
    if runs[ABSENCE] then
        return "absence"
    elseif runs[SPATIAL] and runs[PRESENCE] then
        return "both"
    elseif runs[SPATIAL] then
        return "spatial"
    end
    return "presence"
end

function lines.lines(input)
    local by_id = routines_by_id(input.objects)
    local out = {}
    for i, row in ipairs(input.rows or {}) do
        out[i] = { outcome = outcome(row.status), routine = routine(row, by_id) }
    end
    return { lines = out }
end


-- Surplus rows: when both routines list the same label, keep Spatial's
-- count (Presence already drops spatial-class leftovers when Spatial runs).
-- A Spatial surplus keeps the zone it was found in, one row each.
function lines.merge_extras(rows)
    local by_label, order = {}, {}
    for _, row in ipairs(rows) do
        local label = tostring(row.label or "")
        local bucket = by_label[label]
        if bucket == nil then
            order[#order + 1] = label
            by_label[label] = { p = 0, s = 0, row = row, zones = {} }
            bucket = by_label[label]
        end
        if row._spatial then
            bucket.s = bucket.s + 1
            bucket.zones[#bucket.zones + 1] = row.zone or false
        else
            bucket.p = bucket.p + 1
        end
        if (row.confidence or 0) > (bucket.row.confidence or 0) then
            bucket.row = row
        end
    end
    local out, extra = {}, 0
    for _, label in ipairs(order) do
        local bucket = by_label[label]
        local n = bucket.s > 0 and bucket.s or bucket.p
        extra = extra + n
        for i = 1, n do
            local row = {}
            for k, v in pairs(bucket.row) do
                if k ~= "_spatial" then
                    row[k] = v
                end
            end
            row.zone = bucket.s > 0 and bucket.zones[i] or nil
            out[#out + 1] = row
        end
    end
    return out, extra
end

return lines
