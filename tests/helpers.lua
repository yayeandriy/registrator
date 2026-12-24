-- Shared by the suites: the wire round trip the hosts put values through,
-- the session host's call shape, and a scorer's answer made up per tick.

local here = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local json = dofile(here .. "../lua/json.lua")

local helpers = { json = json }

function helpers.read_file(path)
    local f = assert(io.open(path, "r"))
    local contents = f:read("*a")
    f:close()
    return contents
end

-- `v` as a host reads it back.
function helpers.wire(v)
    return json.decode(json.encode(v))
end

-- `call(module, op, args)` on a composed session host.
function helpers.caller(host)
    return function(module, op, args)
        return json.decode(host(json.encode({ module = module, op = op, args = args })))
    end
end

-- `call(op, args)` of one session host module.
function helpers.module_caller(host, module)
    local call = helpers.caller(host)
    return function(op, args)
        return call(module, op, args)
    end
end

-- A settled one-object verdict.
function helpers.verdict(result)
    local passed = result == "pass"
    return {
        result = result, matched = passed and 1 or 0, total = 1, incorrect = 0,
        missing = passed and 0 or 1, extra = 0, complete = passed, no_expectations = false,
        rows = { { object_id = "o1", label = "Label", status = passed and "matched" or "missing" } },
    }
end

-- A tick's scorer answer: `result` nil scores no Presence.
function helpers.scored(result, view_id)
    return {
        presence = result ~= nil, spatial = false,
        presence_verdict = result and helpers.verdict(result), view_id = view_id,
        awaiting_view = false, awaiting_anchor = false, visible_zones = {},
    }
end

-- A snapshot's finished views as `"view:result,…"`.
function helpers.done_ids(snap)
    local out = {}
    for _, done in ipairs(snap.views_done or {}) do
        out[#out + 1] = done.view_id .. ":" .. done.result
    end
    return table.concat(out, ",")
end

return helpers
