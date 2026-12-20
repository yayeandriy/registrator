-- Zoned inspect: each closed zone is one view of a board that does not
-- fit the frame. A zone is scored once, while fully visible, and the
-- session verdict keeps every zone. A still that is not zoned keeps every
-- part it has matched (`latch_rows`).
--
-- Ops (`{ op = "<name>", ... }`):
--
--   latch_rows { verdict = Verdict|nil, latched = { Row } }
--     -> { verdict = Verdict|nil, latched = { Row } }
--     A part matched once on the still on camera stays matched: a later
--     miss, pose fail or unsettled text shows the matched row it had.
--     Surplus is never latched. Hosts drop `latched` when the still changes.
--   latch   { holds = { ZoneHold }, visible = { Visible }, verdict = Verdict,
--             seen = { [object id] = { fp, hits } }?, agree = n? }
--     -> { holds, seen }
--     A visible zone locks once its parts have said the same `agree` times
--     (default 1), on ticks that saw it: ticks it is out of the frame
--     neither count nor reset the run. A part still unsettled counts for
--     nothing.
--   compose { zone_ids = { "<object id>" } (profile order),
--             live = Verdict, holds = { ZoneHold }, visible = { Visible } }
--     -> { verdict = Verdict, zones = { { object_id, matched, total, pending } } }
--
-- ZoneHold = { object_id, pass, rows = { Row } }
-- Visible  = { object_id, member_ids = { "<object id>" } }
-- Verdict / Row: see `verdict.lua`.

local zones = {}

local function set_of(list)
    local s = {}
    for _, v in ipairs(list or {}) do
        s[v] = true
    end
    return s
end

local function held_ids(holds)
    local s = {}
    for _, h in ipairs(holds or {}) do
        s[h.object_id] = true
    end
    return s
end

local function recount(rows)
    local matched, total, incorrect, missing, extra = 0, 0, 0, 0, 0
    for _, r in ipairs(rows) do
        if r.status == "extra" then
            extra = extra + 1
        else
            total = total + 1
            if r.status == "matched" then
                matched = matched + 1
            elseif r.status == "missing" then
                missing = missing + 1
            else
                incorrect = incorrect + 1
            end
        end
    end
    return matched, total, incorrect, missing, extra
end

-- The members' rows; each wears `zone` (its tip's object id) when given, so
-- a verdict lists the parts that landed in a zone with it.
local function member_rows(rows, members, zone)
    local out = {}
    for _, r in ipairs(rows or {}) do
        if r.object_id ~= nil and members[r.object_id] then
            if zone ~= nil then
                local tagged = {}
                for k, v in pairs(r) do
                    tagged[k] = v
                end
                tagged.zone = zone
                r = tagged
            end
            out[#out + 1] = r
        end
    end
    return out
end

-- Every member matched and nothing left over.
local function passed(rows)
    for _, r in ipairs(rows) do
        if r.status ~= "matched" then
            return false
        end
    end
    return true
end

-- What a zone's parts said, to tell a repeat of it from a change.
local function rows_fingerprint(rows)
    local parts = {}
    for _, r in ipairs(rows) do
        parts[#parts + 1] = tostring(r.object_id or r.label) .. "=" .. tostring(r.status)
    end
    return table.concat(parts, ",")
end

local function unsettled(rows)
    for _, r in ipairs(rows) do
        if r.status == "pending" then
            return true
        end
    end
    return false
end

-- A surplus is told apart by its label and the zone it was found in.
local function extra_key(row)
    return tostring(row.label) .. "\0" .. tostring(row.zone or "")
end

function zones.latch(input)
    local holds = {}
    for _, h in ipairs(input.holds or {}) do
        holds[#holds + 1] = h
    end
    local already = held_ids(holds)
    local seen = {}
    for id, entry in pairs(input.seen or {}) do
        seen[id] = entry
    end
    local agree = input.agree or 1
    local live_rows = (input.verdict or {}).rows or {}
    local ready = {}
    for _, z in ipairs(input.visible or {}) do
        if not already[z.object_id] then
            local rows = member_rows(live_rows, set_of(z.member_ids), z.object_id)
            if not unsettled(rows) then
                local fp = rows_fingerprint(rows)
                local prior = seen[z.object_id]
                local hits = (prior ~= nil and prior.fp == fp) and prior.hits + 1 or 1
                seen[z.object_id] = { fp = fp, hits = hits }
                if hits >= agree then
                    ready[#ready + 1] = { zone = z, rows = rows }
                end
            end
        end
    end
    local held_extras = {}
    for _, h in ipairs(holds) do
        for _, r in ipairs(h.rows or {}) do
            if r.status == "extra" then
                held_extras[extra_key(r)] = true
            end
        end
    end
    for i, entry in ipairs(ready) do
        local rows = entry.rows
        -- Surplus belongs to the first zone that sees it, once.
        if i == 1 then
            for _, r in ipairs(live_rows) do
                if r.status == "extra" and not held_extras[extra_key(r)] then
                    rows[#rows + 1] = r
                end
            end
        end
        holds[#holds + 1] = { object_id = entry.zone.object_id, pass = passed(rows), rows = rows }
        for _, r in ipairs(rows) do
            if r.status == "extra" then
                held_extras[extra_key(r)] = true
            end
        end
    end
    -- With every zone held, a surplus seen later still counts: the last
    -- hold takes it, once.
    local zone_count = #(input.zone_ids or {})
    if zone_count > 0 and #holds >= zone_count then
        local rows = holds[#holds].rows
        for _, r in ipairs(live_rows) do
            if r.status == "extra" and not held_extras[extra_key(r)] then
                held_extras[extra_key(r)] = true
                rows[#rows + 1] = r
            end
        end
    end
    return { holds = holds, seen = seen }
end

local function copy(t)
    local out = {}
    for k, v in pairs(t or {}) do
        out[k] = v
    end
    return out
end

function zones.compose(input)
    local holds, live = input.holds or {}, input.live or {}
    local held = held_ids(holds)
    local fresh, members = {}, {}
    for _, z in ipairs(input.visible or {}) do
        if not held[z.object_id] then
            fresh[#fresh + 1] = z
            for _, id in ipairs(z.member_ids or {}) do
                members[id] = members[id] or z.object_id
            end
        end
    end
    local rows = {}
    for _, h in ipairs(holds) do
        for _, r in ipairs(h.rows or {}) do
            rows[#rows + 1] = r
        end
    end
    if #fresh > 0 then
        for _, r in ipairs(live.rows or {}) do
            if r.status == "extra" then
                rows[#rows + 1] = r
            end
        end
        for _, r in ipairs(live.rows or {}) do
            if r.status ~= "extra" and r.object_id ~= nil and members[r.object_id] then
                local tagged = copy(r)
                tagged.zone = members[r.object_id]
                rows[#rows + 1] = tagged
            end
        end
    end
    local matched, total, incorrect, missing, extra = recount(rows)
    local zone_ids = input.zone_ids or {}
    local n_held = 0
    for _ in pairs(held) do
        n_held = n_held + 1
    end
    local all_held = #zone_ids > 0 and n_held >= #zone_ids
    local pass = all_held and extra == 0 and incorrect == 0 and missing == 0 and matched == total
    local out = copy(live)
    out.rows = rows
    out.matched, out.total, out.incorrect, out.missing, out.extra = matched, total, incorrect, missing, extra
    out.complete = pass
    out.no_expectations = false
    out.awaiting_anchor = false
    out.anchor_missing = false
    -- "scoring" stays publishable; "pending" is held back by the settle gate.
    if not all_held then
        out.result = "scoring"
    elseif pass then
        out.result = "pass"
    else
        out.result = "fail"
    end
    local chips = {}
    for _, id in ipairs(zone_ids) do
        local chip = { object_id = id, matched = 0, total = 0, pending = true }
        for _, h in ipairs(holds) do
            if h.object_id == id then
                chip.matched, chip.total = recount(h.rows or {})
                chip.pending = false
                break
            end
        end
        if chip.pending then
            for _, z in ipairs(input.visible or {}) do
                if z.object_id == id then
                    chip.matched, chip.total = recount(member_rows(live.rows, set_of(z.member_ids)))
                    chip.pending = false
                end
            end
        end
        chips[#chips + 1] = chip
    end
    return { verdict = out, zones = chips }
end

local INCORRECT = {
    mispositioned = true,
    misrotated = true,
    mispositioned_misrotated = true,
    mismatched = true,
}

local function row_key(r)
    if r.object_id ~= nil and r.object_id ~= "" then
        return "id:" .. tostring(r.object_id)
    end
    return "label:" .. tostring(r.label or "")
end

local function latched_verdict(v, rows)
    local matched, total, incorrect, missing, pending = 0, 0, 0, 0, 0
    for _, r in ipairs(rows) do
        if r.status ~= "extra" then
            total = total + 1
            if r.status == "matched" then
                matched = matched + 1
            elseif r.status == "missing" then
                missing = missing + 1
            elseif INCORRECT[r.status] then
                incorrect = incorrect + 1
            else
                pending = pending + 1
            end
        end
    end
    local out = copy(v)
    local extra = v.extra or 0
    out.rows = rows
    out.matched, out.total, out.incorrect, out.missing = matched, total, incorrect, missing
    if v.no_expectations then
        return out
    end
    out.complete = matched == total and extra == 0 and incorrect == 0
    if out.complete then
        out.result = "pass"
    elseif pending > 0 and incorrect == 0 and missing == 0 and extra == 0 then
        out.result = "pending"
    else
        out.result = "fail"
    end
    return out
end

function zones.latch_rows(input)
    local kept, order = {}, {}
    local function keep(r)
        local k = row_key(r)
        if kept[k] == nil then
            order[#order + 1] = k
        end
        kept[k] = r
    end
    for _, r in ipairs(input.latched or {}) do
        keep(r)
    end
    local v = input.verdict
    local out
    if v ~= nil then
        local rows = {}
        for i, r in ipairs(v.rows or {}) do
            local held = kept[row_key(r)]
            if r.status == "matched" then
                keep(r)
                rows[i] = r
            elseif r.status ~= "extra" and held ~= nil then
                rows[i] = held
            else
                rows[i] = r
            end
        end
        out = latched_verdict(v, rows)
    end
    local latched = {}
    for _, k in ipairs(order) do
        latched[#latched + 1] = kept[k]
    end
    return { verdict = out, latched = latched }
end

return zones
