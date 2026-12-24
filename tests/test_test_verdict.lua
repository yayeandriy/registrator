-- `test.got` / `test.judge` through the composed session host, over JSON as
-- hosts call them.

local script_dir = (arg[0]):match("(.*/)")
local t = dofile(script_dir .. "asserts.lua")
local json = dofile(script_dir .. "../lua/json.lua")
local host = dofile(script_dir .. "compose.lua").load("session")

local function call(op, args)
    return json.decode(host(json.encode({ module = "test", op = op, args = args })))
end

local function row(object, label, status, zone)
    return { object_id = object, label = label, status = status, zone = zone }
end

local function got(result, profile, rows)
    return call("got", { result = result, profile_id = profile, verdict = { rows = rows or {} } })
end

local function outcome(result, profile, rows)
    return { result = result, profile_id = profile, rows = rows or {} }
end

local function said(rows)
    local out = {}
    for i, r in ipairs(rows) do
        out[i] = r.label .. ":" .. r.status .. (r.zone and ("@" .. r.zone) or "")
    end
    return table.concat(out, ",")
end

local function lines(judged)
    local out = {}
    for i, d in ipairs(judged.differences) do
        if d.kind == "profile" then
            out[i] = "profile " .. d.expected .. "/" .. tostring(d.got)
        else
            out[i] = d.label .. " " .. d.got .. "/" .. d.expected
        end
    end
    return table.concat(out, "; ")
end

local function judge(expected, actual, more)
    local args = { expected = expected, got = actual }
    for key, value in pairs(more or {}) do
        args[key] = value
    end
    return call("judge", args)
end

-- A run keeps only its rows off; only an extra keeps its zone.
local kept = got("fail", "p", {
    row("a", "wintik", "matched"), row("b", "boltik", "missing", "z"), row("c", "nut", "pending"),
    row(nil, "wint", "extra", "z"), row("d", "cap", ""),
})
t.eq(kept.profile_id, "p", "the profile it ran")
t.eq(said(kept.rows), "boltik:missing,wint:extra@z", "rows off")

-- A run keeps the rows of every view: the finished ones and the live one.
local one = { view_id = "one", verdict = { rows = { row("a", "wint 2", "missing") } } }
local two = { view_id = "two", verdict = { rows = { row("b", "bolt 2", "missing") } } }
local live = call("got", { result = "fail", profile_id = "p", view_id = "two", views_done = { one },
    verdict = two.verdict })
t.eq(#live.rows, 2, "the live view joins")
local over = call("got", { result = "fail", profile_id = "p", view_id = "two", views_done = { one, two },
    verdict = two.verdict })
t.eq(#over.rows, 2, "a finished live view counts once")

local missed = got("fail", "p", { row("b", "boltik", "missing") })
t.eq(lines(judge(missed, missed)), "", "the same verdict has no differences")
t.ok(judge(outcome("pass"), got("pass", "other")).holds, "a test without a profile takes any")

-- A fail expecting no row off takes any; the result is told apart.
local any_fail = outcome("fail", "p")
t.ok(judge(any_fail, missed).holds, "any row off")
local passed = judge(any_fail, got("pass", "p"))
t.eq(#passed.differences, 0, "no lines for the result")
t.ok(not passed.holds, "but it does not hold")

-- Moved takes it off its place, its angle, or both.
local moved = outcome("fail", "p", { row("b", "boltik", "mispositioned") })
for _, status in ipairs({ "misrotated", "mispositioned_misrotated" }) do
    t.ok(judge(moved, got("fail", "p", { row("b", "boltik", status) })).holds, status .. " is moved")
end
t.eq(lines(judge(moved, missed)), "boltik missing/mispositioned", "missing is not moved")

local two_off = outcome("fail", "p", { row("a", "wintik", "missing"), row("b", "boltik", "mispositioned") })
local other = got("pass", "q", { row("a", "wintik", "extra"), row("c", "nut", "mispositioned_misrotated") })
t.eq(lines(judge(two_off, other)),
    "profile p/q; wintik extra/missing; boltik matched/mispositioned; nut mispositioned_misrotated/matched",
    "each difference is one line")

-- Rows of objects the profile lost expect nothing.
local gone, bolt = row("old", "wintik 2", "missing"), row("b", "bolt 2", "missing")
local extra = row(nil, "wint", "extra")
local with_gone = outcome("fail", "p", { gone, bolt, extra })
local seen = outcome("fail", "p", { bolt, extra })
t.ok(not judge(with_gone, seen).holds, "the lost object is missed")
t.ok(judge(with_gone, seen, { known = { "b" } }).holds, "until the profile's objects are told")

-- An extra expected in a zone is found in that zone.
local function zoned(zone)
    return outcome("fail", nil, { row(nil, "wint", "extra", zone) })
end
t.ok(judge(zoned("a"), zoned("a")).holds, "its zone")
t.ok(not judge(zoned("a"), zoned("b")).holds, "another zone's")
t.ok(not judge(zoned("a"), zoned(nil)).holds, "found in none")
t.ok(judge(zoned(nil), zoned("b")).holds, "anywhere")

-- An extra in a zone and the same one anywhere are two extras.
local in_a, anywhere = row(nil, "wint", "extra", "a"), row(nil, "wint", "extra")
local both = outcome("fail", nil, { in_a, anywhere })
t.ok(judge(outcome("fail", nil, { anywhere, in_a }), both).holds, "either order")
t.ok(judge(both, both).holds, "and the other")
t.ok(not judge(outcome("fail", nil, { anywhere }), both).holds, "the second is not expected")

-- A router's test holds when the scan and the suite's test do.
local member = got("fail", "p2", { row("b", "bolt", "missing") })
local routed = outcome("pass", "p2")
t.ok(judge(routed, member, { member = member }).holds, "the suite's test gives result and rows")
local wrong = got("fail", "p1", { row("b", "bolt", "missing") })
t.ok(not judge(routed, wrong, { member = member }).holds, "the scan picked another profile")
local picked = got("pass", "p1")
t.ok(judge(outcome("pending"), picked, { member = picked }).holds, "a test naming no profile takes the pick")

-- A router's test is judged by the member, not its own verdict.
local own = judge(outcome("pass"), got("fail", "p2"), { member = outcome("fail", "p2") })
t.ok(own.holds, "the member's verdict counts")

if not t.summary("test_verdict") then
    os.exit(1)
end
