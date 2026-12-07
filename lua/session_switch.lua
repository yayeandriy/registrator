-- When a run gives way to the next: the camera must stay clear of anything
-- the inspection looks for for `delay` seconds, which stops a running run
-- (its verdicts stay); after that the next run starts on the first read
-- the inspection looks for again.
--
-- Needs `class_match` and `ocr_window` (with the `matcher` it reads) in
-- scope.
--
--   wait { delay, t, running, reads = { { kind, label, class_id?, vision_model_id? } },
--          expected = { <expected object> }, needles = { "<text>" }, state? }
--     -> { state, stop, due, clear, progress }
--   `state` is handed back. `stop`: the running run ends now. `due`: the
--   next run starts now. `clear`: the camera has been clear for `delay`.
--   `progress` (0–1) is how much of `delay` has passed clear.

local session_switch = {}

local function expected_refs(objects, out)
    for _, object in ipairs(objects or {}) do
        for _, ref in ipairs(class_match.expected_list(object)) do
            out[#out + 1] = ref
        end
        expected_refs(object.children, out)
    end
    return out
end

local function is_text(read)
    return type(read.kind) == "string" and read.kind:lower() == "ocr"
end

-- Text counts when it reads an expected text, a box when it is an
-- expected class; anything else on camera is background.
local function looked_for(reads, refs, needles)
    for _, read in ipairs(reads or {}) do
        if is_text(read) then
            for _, needle in ipairs(needles or {}) do
                if ocr_window.hits(read.label, needle) then
                    return true
                end
            end
        elseif class_match.in_expected(read, refs) then
            return true
        end
    end
    return false
end

-- A running run waits for the part before the camera can go clear, so a
-- run started on an empty camera is not stopped before the part arrives.
function session_switch.wait(input)
    local delay = tonumber(input.delay) or 0
    local s = input.state or {}
    if delay <= 0 then
        return { state = {}, stop = false, due = false, clear = false, progress = 0 }
    end
    local seen = looked_for(input.reads, expected_refs(input.expected, {}), input.needles)
    if s.clear then
        return { state = s, stop = false, due = seen, clear = true, progress = 1 }
    end
    if seen then
        return { state = { seen = true }, stop = false, due = false, clear = false, progress = 0 }
    end
    if input.running and not s.seen then
        return { state = s, stop = false, due = false, clear = false, progress = 0 }
    end
    local t = tonumber(input.t) or 0
    local since = tonumber(s.since) or t
    local waited = math.max(0, t - since)
    local clear = waited >= delay
    return {
        state = { seen = s.seen, since = since, clear = clear },
        stop = clear and input.running == true,
        due = false,
        clear = clear,
        progress = math.min(1, waited / delay),
    }
end

return session_switch
