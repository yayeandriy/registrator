-- Live session policy: when a still is finished, which still is next,
-- when a verdict is stable enough to show, and when the board is lost.
--
-- Hosts own the clock and the camera; they call these ops once per
-- scored tick with the counters they were handed back last time.
--
-- Ops (`{ op = "<name>", ... }`):
--
--   completion  { verdict, zoned, zone_holds = { bool }, zone_count,
--                 multi_view, view_done, views_left, done_results = { "pass"|"fail" },
--                 ticks_on_view, fail_ticks, extra_ticks, window_frames,
--                 fail_frames, tick_ms, await?, finish? }
--     -> { action = "none"|"view"|"finish", result?, fail_ticks, extra_ticks? }
--     `extra_ticks`: how long surplus has shown, handed back.
--     `await`: the still on screen ends only when the operator finishes it;
--     `finish`: the operator did — it ends now with the `stop` result.
--   next_view   { proposals = { "<id>"|"" }, proposal, window_frames, tick_ms }
--     -> { proposals, adopt? }
--   settle      { verdict, published, candidate, hits, dirty,
--                 readings = { ocr_done, want_spatial, spatial_scored,
--                              want_presence, presence_scored } }
--     -> { publish, candidate, hits, fingerprint }
--   readings_ready { ocr_done, want_spatial, spatial_scored, want_presence,
--                    presence_scored } -> { ready }
--     Every engine asked for has finished its tick.
--   anchor_search { ticks, fail_frames, tick_ms } -> { ticks, missing }
--   router_completion { ready, any_value, defaultable, seen, started,
--                       fail_ticks, fail_frames, tick_ms }
--     -> { result? = "pass"|"fail", use_defaults?, fail_ticks, started }
--     `seen`: this picture read anything; `started` is handed back.
--     `defaultable`: what is still unread all has a default; after the grace
--     it passes with `use_defaults`.
--   ticks_for_frames { frames, tick_ms } -> { ticks }
--   stop        { verdict? } -> { result }  (operator stop: the still's result)
--   run_stop    { verdict?, on_view?, views = { "<id>" },
--                 done = { { view_id, result } } } -> { result }
--     The operator stops the run: `verdict` is the one shown, `on_view` the
--     view on camera, `done` the views kept. Over several views it passes
--     only when every one was seen and passed.
--   standing    { result?, verdict?, on_view?, views, done } -> { result? }
--     What the run amounts to as it stands: its `result` once over; else
--     fail when a view failed, pass when every view passed, nil while open.
--   rescan      { views_done = { { view_id, result } }, phase, view_id?,
--                 verdict?, result? } -> { failed, forget?, result? }
--     `failed`: the run ended failed, a view finished failed, or the view on
--     camera (`phase` "scored") reads failed. Then `forget` lists the failed
--     views, then that view, and the result clears; else `result` stays.
--
-- Zone latch / compose live in `session_zones.lua`.

local session = {}

-- The phone samples this many frames a second. A desktop tick is longer,
-- so a phone frame gate becomes ticks of the same wall-clock length.
local PHONE_FPS = 12.0
-- Consecutive equal verdicts before PASS / FAIL may show.
local SETTLE_AGREE = 2
-- A still must hold at least this many frames before a miss may end it.
local MIN_WINDOW_FRAMES = 8

local function same_view(a, b)
    return text.lower(a) == text.lower(b)
end

function session.ticks(frames, tick_ms)
    local secs = math.max(1, frames or 1) / PHONE_FPS
    local tick = math.max(1, tick_ms or 1) / 1000.0
    local n = math.floor(secs / tick + 0.5)
    return math.max(2, n)
end

function session.ticks_for_frames(input)
    return { ticks = session.ticks(input.frames, input.tick_ms) }
end

-- About 60% of the window must agree before a tip owns the next still.
local function quorum(window)
    window = math.max(1, window)
    return math.max((window * 3 + 4) // 5, window // 2 + 1)
end

local function stable_view(proposals, window)
    if #proposals < window then
        return nil
    end
    local order, count = {}, {}
    for _, id in ipairs(proposals) do
        if text.trim(id) ~= "" then
            local key
            for _, k in ipairs(order) do
                if same_view(k, id) then
                    key = k
                    break
                end
            end
            if key == nil then
                key = id
                order[#order + 1] = id
                count[id] = 0
            end
            count[key] = count[key] + 1
        end
    end
    local best, best_n = nil, -1
    for _, k in ipairs(order) do
        if count[k] >= best_n then
            best, best_n = k, count[k]
        end
    end
    if best ~= nil and best_n >= quorum(window) then
        return best
    end
    return nil
end

function session.next_view(input)
    local window = session.ticks(math.max(input.window_frames or 0, MIN_WINDOW_FRAMES), input.tick_ms)
    local seen = {}
    for _, id in ipairs(input.proposals or {}) do
        seen[#seen + 1] = id
    end
    seen[#seen + 1] = text.trim(input.proposal)
    while #seen > window do
        table.remove(seen, 1)
    end
    return { proposals = seen, adopt = stable_view(seen, window) }
end

-- One failed still fails the session.
local function union_result(results)
    for _, r in ipairs(results or {}) do
        if r == "fail" then
            return "fail"
        end
    end
    return "pass"
end

-- Only a complete PASS passes when the operator stops a still early.
function session.stop(input)
    local v = input.verdict or {}
    return { result = (v.result == "pass" and v.complete == true) and "pass" or "fail" }
end

-- A view passed when it was kept so, or when it is the one on camera and
-- shows a complete pass.
local function every_view_passed(input)
    local passed = {}
    for _, done in ipairs(input.done or {}) do
        passed[done.view_id] = done.result == "pass"
    end
    local on, v = input.on_view, input.verdict
    if on ~= nil and passed[on] == nil and v ~= nil and v.view_id == on then
        passed[on] = session.stop({ verdict = v }).result == "pass"
    end
    for _, id in ipairs(input.views or {}) do
        if not passed[id] then
            return false
        end
    end
    return true
end

function session.run_stop(input)
    if #(input.views or {}) <= 1 then
        return session.stop(input)
    end
    return { result = every_view_passed(input) and "pass" or "fail" }
end

function session.standing(input)
    if input.result ~= nil then
        return { result = input.result }
    end
    local shown = (input.verdict or {}).result
    if shown ~= "pass" and shown ~= "fail" then
        shown = nil
    end
    if #(input.views or {}) <= 1 then
        return { result = shown }
    end
    local failed = shown == "fail"
    for _, done in ipairs(input.done or {}) do
        failed = failed or done.result == "fail"
    end
    if failed then
        return { result = "fail" }
    end
    return { result = every_view_passed(input) and "pass" or nil }
end

function session.rescan(input)
    local scored = input.phase == "scored"
    local failed = input.result == "fail"
        or (scored and type(input.verdict) == "table" and input.verdict.result == "fail")
    local forget, listed = {}, {}
    for _, done in ipairs(input.views_done or {}) do
        if done.result == "fail" then
            failed = true
            forget[#forget + 1] = done.view_id
            listed[done.view_id] = true
        end
    end
    if not failed then
        return { failed = false, result = input.result }
    end
    if scored and input.view_id ~= nil and not listed[input.view_id] then
        forget[#forget + 1] = input.view_id
    end
    return { failed = true, forget = forget }
end

-- How many ticks a still of several views takes to settle.
function session.settle_ticks(window_frames, tick_ms)
    return session.ticks(math.max(window_frames or 0, MIN_WINDOW_FRAMES), tick_ms)
end

-- A complete PASS finishes the still at once. A multi-view still settles
-- before anything fails it: the part it took over from may still be on
-- its way out. The next part shows as surplus on its way in, so there
-- surplus must stay as long as a still takes to settle, and nothing else
-- fails the still while it shows. A single view fails on surplus at once.
-- A miss waits for the grace, so a dropout of one or two ticks never
-- decides the run.
local function sample(tick)
    if tick.complete_pass then
        return "pass"
    end
    if tick.multi_view and tick.ticks_on_view < tick.settle_ticks then
        return nil
    end
    if tick.extra_ticks > 0 then
        return (not tick.multi_view or tick.extra_ticks >= tick.settle_ticks) and "fail" or nil
    end
    if tick.fail_ticks >= math.max(1, tick.fail_grace) then
        return "fail"
    end
    return nil
end

function session.completion(input)
    local v = input.verdict or {}
    local fail_ticks, extra_ticks = input.fail_ticks or 0, input.extra_ticks or 0
    local finish = input.finish == true
    local waiting = input.await == true and not finish
    local none = { action = "none", fail_ticks = fail_ticks, extra_ticks = extra_ticks }
    if input.zoned then
        local holds = input.zone_holds or {}
        if waiting or (#holds < (input.zone_count or 0) and not finish) then
            return none
        end
        local all = #holds >= (input.zone_count or 0)
        for _, pass in ipairs(holds) do
            all = all and pass
        end
        return { action = "finish", result = all and "pass" or "fail", fail_ticks = fail_ticks }
    end
    if v.awaiting_view or waiting then
        return none
    end
    if not finish and (v.no_expectations or (v.total or 0) == 0) then
        return none
    end
    if input.multi_view and (text.trim(v.view_id) == "" or input.view_done) then
        return none
    end
    local result
    if finish then
        result = session.stop({ verdict = v }).result
    else
        local complete_pass = v.result == "pass" and v.complete == true
        fail_ticks = complete_pass and 0 or fail_ticks + 1
        extra_ticks = (v.extra or 0) > 0 and extra_ticks + 1 or 0
        result = sample({
            complete_pass = complete_pass,
            extra_ticks = extra_ticks,
            multi_view = input.multi_view,
            ticks_on_view = input.ticks_on_view or 0,
            settle_ticks = session.settle_ticks(input.window_frames, input.tick_ms),
            fail_ticks = fail_ticks,
            fail_grace = session.ticks(math.max(1, input.fail_frames or 1), input.tick_ms),
        })
    end
    if result == nil then
        return { action = "none", fail_ticks = fail_ticks, extra_ticks = extra_ticks }
    end
    if not input.multi_view then
        return { action = "finish", result = result, fail_ticks = fail_ticks }
    end
    if (input.views_left or 0) > 0 then
        return { action = "view", result = result, fail_ticks = 0 }
    end
    local all = {}
    for _, r in ipairs(input.done_results or {}) do
        all[#all + 1] = r
    end
    all[#all + 1] = result
    return { action = "finish", view_result = result, result = union_result(all), fail_ticks = 0 }
end

local function fingerprint(v)
    local zones = {}
    for _, z in ipairs(v.zone_chips or {}) do
        if z.pending then
            zones[#zones + 1] = z.hex .. ":open"
        else
            zones[#zones + 1] = string.format("%s:%d/%d", z.hex, z.matched, z.total)
        end
    end
    return string.format("%s:%d:%d:%d:%d:%s", v.result, v.matched or 0, v.incorrect or 0,
        v.missing or 0, v.extra or 0, table.concat(zones, ","))
end

-- One finished tick from each requested engine — not a full live window
-- and not the OCR settle ticks, which left Reading up while the overlay
-- already had every box.
local function readings_complete(r)
    return r.ocr_done == true
        and (not r.want_spatial or r.spatial_scored == true)
        and (not r.want_presence or r.presence_scored == true)
end

function session.readings_ready(input)
    return { ready = readings_complete(input or {}) }
end

-- How many times alike a verdict, or a zone's parts, must come back to hold.
session.SETTLE_AGREE = SETTLE_AGREE
session.MIN_WINDOW_FRAMES = MIN_WINDOW_FRAMES

-- Show a verdict only when it repeats the last published one, or the
-- same verdict has come back SETTLE_AGREE times in a row.
function session.settle(input)
    local fp = fingerprint(input.verdict or {})
    local candidate, hits = input.candidate or "", input.hits or 0
    local out = { publish = false, candidate = candidate, hits = hits, fingerprint = fp }
    if not readings_complete(input.readings or {}) or fp:sub(1, 8) == "pending:" then
        return out
    end
    local published = input.published or ""
    if published ~= "" and published == fp and not input.dirty then
        out.candidate, out.hits, out.publish = fp, SETTLE_AGREE, true
        return out
    end
    if candidate == fp then
        hits = hits + 1
    else
        candidate, hits = fp, 1
    end
    out.candidate, out.hits, out.publish = candidate, hits, hits >= SETTLE_AGREE
    return out
end

-- The anchor places every row. Once the search outlasts the grace a
-- miss gets, the board is not on the table.
function session.anchor_search(input)
    local ticks = (input.ticks or 0) + 1
    local grace = session.ticks(math.max(1, input.fail_frames or 1), input.tick_ms)
    return { ticks = ticks, missing = ticks >= grace }
end

-- Router scan: PASS once every value is in; FAIL only after the scan has
-- come up empty for the grace. The grace starts with the first read of
-- anything (text or code), so an empty table never fails. Any value read
-- resets it — date / time often land before the barcode does.
function session.router_completion(input)
    local started = input.started == true or input.seen == true
    if input.ready then
        return { result = "pass", fail_ticks = 0, started = started }
    end
    if not started or (input.any_value and not input.defaultable) then
        return { fail_ticks = 0, started = started }
    end
    local ticks = (input.fail_ticks or 0) + 1
    local grace = session.ticks(math.max(1, input.fail_frames or 1), input.tick_ms)
    if ticks < grace then
        return { fail_ticks = ticks, started = true }
    end
    -- All that is left to wait for has a default: the scan passes with them.
    if input.defaultable then
        return { result = "pass", use_defaults = true, fail_ticks = ticks, started = true }
    end
    return { result = "fail", fail_ticks = ticks, started = true }
end

return session
