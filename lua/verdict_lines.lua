-- Where each verdict row is listed: its outcome, the routine it sits under,
-- and the complex component it is a part of. Hosts group and word the
-- lines; these decide which group.
--
--   verdict.lines { rows = { Row }, objects = { { id, routines, group?, wrapper? } } }
--     -> { lines = { { outcome = "pass"|"pending"|"fail",
--                      routine = "presence"|"spatial"|"both"|"absence"|"extra",
--                      group?, group_outcome? } } }
--
-- A row's `group` is its object's, else that of the wrapper whose zone it
-- landed in (`row.zone`); `group_outcome` is the worst of the group's rows.
--
-- `lines` is aligned with `rows`. Matched passes, pending waits, any other
-- status (extra and unknown spellings too) fails. An extra row is listed
-- as extra; another row under its object's routines (Absence for a part the
-- view must not hold), Presence when the object runs none or is not in
-- `objects`.
--
--   lines.marks(rows, reads = { { kind, label } })
--     -> { { label, tone = "found"|"incorrect"|"wrong"|"unscored", row? } }
--
-- `marks` is aligned with `reads`: the row each read is painted for, first
-- come first served. A scored row (not missing or pending) takes the read
-- its `matched_label` (else label) names, by `class_match.key`, then, for a
-- text row, a read holding that text; a text row takes only text reads, a
-- class row only boxes, a surplus either. `found` for a matched row, `wrong`
-- for a surplus, `incorrect` otherwise. `session` snapshots carry them.
--
-- Needs `tables`, `routines`, `class_match` and `ocr_window`.

local lines = {}

local function outcome(status)
    if status == "matched" then
        return "pass"
    elseif status == "pending" or status == nil or status == "" then
        return "pending"
    end
    return "fail"
end

lines.outcome = outcome

local RANK = { fail = 1, pending = 2, pass = 3 }

local function facts_by_id(objects)
    local by_id = {}
    for _, object in ipairs(objects or {}) do
        local runs = {}
        for _, routine in ipairs(object.routines or {}) do
            runs[routine] = true
        end
        by_id[object.id] = { runs = runs, group = object.group, wrapper = object.wrapper }
    end
    return by_id
end

local function group_of(row, by_id)
    local own = row.object_id and by_id[row.object_id]
    if own and own.group then
        return own.group
    end
    local tip = row.zone and by_id[row.zone]
    return tip and tip.wrapper and tip.group or nil
end

local function routine(row, by_id)
    if row.status == "extra" then
        return "extra"
    end
    local own = row.object_id and by_id[row.object_id]
    local runs = own and own.runs or {}
    if runs[routines.ABSENCE] then
        return "absence"
    elseif runs[routines.SPATIAL] and runs[routines.PRESENCE] then
        return "both"
    elseif runs[routines.SPATIAL] then
        return "spatial"
    end
    return "presence"
end

function lines.lines(input)
    local by_id = facts_by_id(input.objects)
    local out, worst = {}, {}
    for i, row in ipairs(input.rows or {}) do
        local line = { outcome = outcome(row.status), routine = routine(row, by_id), group = group_of(row, by_id) }
        out[i] = line
        local held = line.group and worst[line.group]
        if line.group and (held == nil or RANK[line.outcome] < RANK[held]) then
            worst[line.group] = line.outcome
        end
    end
    for _, line in ipairs(out) do
        line.group_outcome = line.group and worst[line.group]
    end
    return { lines = out }
end

local function seen_as(row)
    local matched = row.matched_label
    if type(matched) == "string" and text.non_empty(matched) then
        return matched
    end
    return row.label or ""
end

local function reads_of_kind(row, read)
    return row.match_kind == nil or text.is_ocr(row.match_kind) == text.is_ocr(read.kind)
end

function lines.marks(rows, reads)
    local marks, paired = {}, {}
    for i, read in ipairs(reads or {}) do
        marks[i] = { label = read.label, tone = "unscored" }
    end
    local function pair(at, row, holds)
        if paired[at] or row.status == "missing" or outcome(row.status) == "pending" then
            return
        end
        for i, read in ipairs(reads or {}) do
            if marks[i].row == nil and reads_of_kind(row, read) and holds(read, seen_as(row)) then
                local tone = row.status == "matched" and "found" or row.status == "extra" and "wrong" or "incorrect"
                marks[i].tone, marks[i].row, paired[at] = tone, at, true
                return
            end
        end
    end
    for at, row in ipairs(rows or {}) do
        pair(at, row, function(read, seen)
            return class_match.key({ label = read.label }) == class_match.key({ label = seen })
        end)
    end
    for at, row in ipairs(rows or {}) do
        if text.is_ocr(row.match_kind) then
            pair(at, row, function(read, seen)
                return ocr_window.hits(read.label, seen)
            end)
        end
    end
    return marks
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
            local row = tables.copy(bucket.row)
            row._spatial = nil
            row.zone = bucket.s > 0 and bucket.zones[i] or nil
            out[#out + 1] = row
        end
    end
    return out, extra
end

return lines
