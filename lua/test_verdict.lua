-- A test's outcome: what a run on its Media ended with, against the
-- verdict the test expects. Hosts find the tests and word the lines.
--
-- Ops (`{ op = "<name>", ... }`):
--
--   got   { result, profile_id, views_done = { { view_id, verdict? = { rows } } },
--           view_id?, verdict? = { rows } }  -> Outcome
--     The rows of every view the run went through (each finished view's,
--     then the one on camera's when it is not one of them) that neither
--     matched nor are still pending; only an extra keeps its zone.
--   judge { expected = Outcome, member? = Outcome, got = Outcome,
--           known? = { "<object id>" } }
--     -> { holds, differences = { Difference } }
--     `member`: the suite's test of the profile the scan picked, for a
--     router's test; it gives the result and rows, and `expected` keeps its
--     profile when it names one. Rows of objects the profile no longer has
--     (`known`) expect nothing. A fail that expects no row off takes any.
--
-- Outcome    = { result, profile_id?, rows = { { object_id?, zone?, label, status } } }
-- Difference = { kind = "profile", expected, got? }
--            | { kind = "row", label, got, expected }  ("matched" on a side
--              where the row is not off)

local test_verdict = {}

-- Off its place, its angle, or both: any of these satisfies any other.
local MOVED = { mispositioned = true, misrotated = true, mispositioned_misrotated = true }

function test_verdict.got(input)
    local rows, finished = {}, {}
    local function keep(verdict)
        for _, row in ipairs(verdict and verdict.rows or {}) do
            local status = row.status
            if status ~= nil and status ~= "" and status ~= "matched" and status ~= "pending" then
                local zone = nil
                if status == "extra" then
                    zone = row.zone
                end
                rows[#rows + 1] = { object_id = row.object_id, zone = zone, label = row.label, status = status }
            end
        end
    end
    for _, done in ipairs(input.views_done or {}) do
        finished[done.view_id] = true
        keep(done.verdict)
    end
    if input.view_id == nil or not finished[input.view_id] then
        keep(input.verdict)
    end
    return { result = input.result, profile_id = input.profile_id, rows = rows }
end

local function without_gone(rows, known)
    if known == nil then
        return rows
    end
    local held = {}
    for _, id in ipairs(known) do
        held[id] = true
    end
    local kept = {}
    for _, row in ipairs(rows) do
        if (row.object_id == nil or held[row.object_id]) and (row.zone == nil or held[row.zone]) then
            kept[#kept + 1] = row
        end
    end
    return kept
end

-- The same part: by its object where both name one, else by its label, and,
-- where the expected row names a zone, the one it was found in.
local function same_row(expected, got)
    if expected.object_id ~= nil and got.object_id ~= nil then
        return expected.object_id == got.object_id
    end
    return expected.label == got.label and (expected.zone == nil or expected.zone == got.zone)
end

local function same_status(expected, got)
    return expected == got or (MOVED[expected] == true and MOVED[got] == true)
end

local function take(list, matches)
    for i, item in ipairs(list) do
        if matches(item) then
            return table.remove(list, i)
        end
    end
    return nil
end

local function row_differences(expected, got, out)
    local extra, wanted = {}, {}
    for i, row in ipairs(got) do
        extra[i] = row
    end
    -- A row that names its zone claims its own first, so one that holds
    -- anywhere does not take it.
    for _, zoned in ipairs({ true, false }) do
        for _, row in ipairs(expected) do
            if (row.zone ~= nil) == zoned then
                local found = take(extra, function(other)
                    return same_row(row, other) and same_status(row.status, other.status)
                end)
                if found == nil then
                    wanted[#wanted + 1] = row
                end
            end
        end
    end
    for _, row in ipairs(wanted) do
        local other = take(extra, function(candidate)
            return same_row(row, candidate)
        end)
        out[#out + 1] = {
            kind = "row", label = row.label,
            got = other and other.status or "matched", expected = row.status,
        }
    end
    for _, row in ipairs(extra) do
        out[#out + 1] = { kind = "row", label = row.label, got = row.status, expected = "matched" }
    end
end

function test_verdict.judge(input)
    local expected, got = input.expected or {}, input.got or {}
    local result, profile, rows = expected.result, expected.profile_id, expected.rows or {}
    if input.member ~= nil then
        result, rows = input.member.result, input.member.rows or {}
        profile = profile or got.profile_id
    end
    rows = without_gone(rows, input.known)
    local differences = {}
    if profile ~= nil and got.profile_id ~= profile then
        differences[#differences + 1] = { kind = "profile", expected = profile, got = got.profile_id }
    end
    if not (result == "fail" and #rows == 0) then
        row_differences(rows, got.rows or {}, differences)
    end
    return { holds = got.result == result and #differences == 0, differences = differences }
end

return test_verdict
