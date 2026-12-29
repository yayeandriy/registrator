-- Which reads make up one component's box, and which are an anchor's.
--
--   units.mark(marks, rows, reads, objects) -> marks
--     reads   = { { kind, label, x, y, width, height } }
--     objects = { { id, group?, anchor?, classes?, texts?,
--                   inner_classes?, inner_texts? } }
--
-- Adds to `marks` (`verdict_lines.marks`), aligned with `reads`:
--   unit, unit_tone  the component box the read is a part of: its object's,
--                    or its complex's (`group`). A unit holds the read each
--                    of its rows is paired with, the unpaired reads of a
--                    complex's inner parts inside it, and the nearest
--                    unpaired read of each other class and text the object
--                    expects. A surplus read is of no unit. `unit_tone` is
--                    `incorrect` while a row of the unit fails, `unscored`
--                    while one waits, else `found`.
--   anchor           the read is of an anchor that has not failed: paired
--                    to its row, or unpaired with a class or text that only
--                    anchors expect.
--
-- Needs `text`, `class_match`, `ocr_window` and `verdict_lines`.

local units = {}

-- The share of an inner read that must lie inside its complex's box.
local INSIDE = 0.6

local function key_of(label)
    return class_match.key({ label = label })
end

local function wanted(classes, texts)
    local out = { classes = {}, keys = {}, texts = texts or {} }
    for _, label in ipairs(classes or {}) do
        local key = key_of(label)
        if not out.keys[key] then
            out.keys[key] = true
            out.classes[#out.classes + 1] = key
        end
    end
    return out
end

local function expects(set, read)
    if not text.is_ocr(read.kind) then
        return set.keys[key_of(read.label)] == true
    end
    for _, value in ipairs(set.texts) do
        if ocr_window.hits(read.label, value) then
            return true
        end
    end
    return false
end

local function facts_by_id(objects)
    local by_id = {}
    for _, object in ipairs(objects or {}) do
        by_id[object.id] = {
            unit = object.group or object.id,
            anchor = object.anchor == true,
            own = wanted(object.classes, object.texts),
            inner = wanted(object.inner_classes, object.inner_texts),
        }
    end
    return by_id
end

local function center(read)
    return (read.x or 0) + (read.width or 0) / 2, (read.y or 0) + (read.height or 0) / 2
end

local function distance(a, b)
    local ax, ay = center(a)
    local bx, by = center(b)
    return (ax - bx) ^ 2 + (ay - by) ^ 2
end

local function inside_share(inner, outer)
    local w, h = inner.width or 0, inner.height or 0
    if w <= 0 or h <= 0 then
        return 0
    end
    local x0, y0 = math.max(inner.x or 0, outer.x or 0), math.max(inner.y or 0, outer.y or 0)
    local x1 = math.min((inner.x or 0) + w, (outer.x or 0) + (outer.width or 0))
    local y1 = math.min((inner.y or 0) + h, (outer.y or 0) + (outer.height or 0))
    if x1 <= x0 or y1 <= y0 then
        return 0
    end
    return (x1 - x0) * (y1 - y0) / (w * h)
end

-- The row each read belongs to: paired ones, then each paired part's inner
-- and companion reads.
local function owners(marks, rows, reads, by_id)
    local owner, primaries = {}, {}
    for i, mark in ipairs(marks) do
        local row = mark.row and rows[mark.row]
        owner[i] = mark.row
        local part = row and row.status ~= "extra" and row.object_id and by_id[row.object_id]
        if part then
            primaries[#primaries + 1] = { at = mark.row, read = reads[i], part = part }
        end
    end
    table.sort(primaries, function(a, b)
        return a.at < b.at
    end)
    for _, primary in ipairs(primaries) do
        for i, read in ipairs(reads) do
            if owner[i] == nil and expects(primary.part.inner, read) and inside_share(read, primary.read) >= INSIDE then
                owner[i] = primary.at
            end
        end
    end
    local function claim_nearest(primary, holds)
        if holds(primary.read) then
            return
        end
        local best, best_distance
        for i, read in ipairs(reads) do
            if owner[i] == nil and holds(read) then
                local d = distance(read, primary.read)
                if best == nil or d < best_distance then
                    best, best_distance = i, d
                end
            end
        end
        if best then
            owner[best] = primary.at
        end
    end
    for _, primary in ipairs(primaries) do
        for _, key in ipairs(primary.part.own.classes) do
            claim_nearest(primary, function(read)
                return not text.is_ocr(read.kind) and key_of(read.label) == key
            end)
        end
        for _, value in ipairs(primary.part.own.texts) do
            claim_nearest(primary, function(read)
                return text.is_ocr(read.kind) and ocr_window.hits(read.label, value)
            end)
        end
    end
    return owner
end

local function unit_tones(rows, by_id)
    local tones = {}
    local rank = { found = 1, unscored = 2, incorrect = 3 }
    local tone_of = { pass = "found", pending = "unscored", fail = "incorrect" }
    for _, row in ipairs(rows) do
        local part = row.status ~= "extra" and row.object_id and by_id[row.object_id]
        if part then
            local tone = tone_of[verdict_lines.outcome(row.status)]
            if tones[part.unit] == nil or rank[tone] > rank[tones[part.unit]] then
                tones[part.unit] = tone
            end
        end
    end
    return tones
end

local function anchors_only(rows, by_id)
    local failed = {}
    for _, row in ipairs(rows) do
        if row.object_id and verdict_lines.outcome(row.status) == "fail" then
            failed[row.object_id] = true
        end
    end
    return function(read)
        local anchor = false
        for id, part in pairs(by_id) do
            if expects(part.own, read) or expects(part.inner, read) then
                if not part.anchor or failed[id] then
                    return false
                end
                anchor = true
            end
        end
        return anchor
    end
end

function units.mark(marks, rows, reads, objects)
    rows, reads = rows or {}, reads or {}
    local by_id = facts_by_id(objects)
    local owner = owners(marks, rows, reads, by_id)
    local tones = unit_tones(rows, by_id)
    local anchor_read = anchors_only(rows, by_id)
    for i, mark in ipairs(marks) do
        local row = owner[i] and rows[owner[i]]
        if row then
            local part = row.status ~= "extra" and row.object_id and by_id[row.object_id]
            if part then
                mark.unit, mark.unit_tone = part.unit, tones[part.unit]
                mark.anchor = part.anchor and verdict_lines.outcome(row.status) ~= "fail" or nil
            end
        else
            mark.anchor = anchor_read(reads[i]) or nil
        end
    end
    return marks
end

return units
