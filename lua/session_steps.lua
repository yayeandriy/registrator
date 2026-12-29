-- The steps `session_run.lua` takes on one tick's score: anchor search,
-- merge, zones, latch, settle and completion, and the resets between views.
-- Each step calls the session op hosts used to call one by one, on a copy
-- of its input as if it had crossed the host boundary.
--
-- Needs `text`, `tables`, `session`, `session_zones`, `ocr_window`, `verdict`,
-- `verdict_lines` and `verdict_units` in scope.

local steps = {}

function steps.call(op, input)
    return op(tables.deep(input))
end

local function blank()
    return {
        result = "", matched = 0, total = 0, incorrect = 0, missing = 0, extra = 0,
        complete = false, no_expectations = false, rows = {},
    }
end

-- A new view starts its own window, hold, kept text reads and matches.
function steps.restart(s)
    s.epoch = (s.epoch or 0) + 1
    s.spatial_hold = nil
    s.matched_rows = {}
    s.extra_ticks, s.away_ticks, s.clean = 0, 0, nil
end

-- Fresh window, fresh latch, nothing shown for the new view yet. On a run
-- opened again, the view drops the result it had.
function steps.adopt(s, view_id)
    if s.reopened then
        local kept = {}
        for _, done in ipairs(s.views_done) do
            if done.view_id ~= view_id then
                kept[#kept + 1] = done
            end
        end
        s.views_done, s.reopened = kept, nil
    end
    s.awaiting_next = false
    s.proposals = {}
    s.latched_view = view_id
    steps.restart(s)
    s.view_t = s.last_t
    s.view_ticks, s.fail_ticks = 0, 0
    s.published, s.candidate, s.hits = "", "", 0
    s.ocr_box_ticks, s.ocr_empty_ticks = 0, 0
    s.dirty = true
    s.verdict = nil
    s.phase = "reading"
end

-- The finished card stays up while the next tip settles.
function steps.await_next_view(s)
    s.awaiting_next = true
    s.proposals = {}
    s.latched_view = nil
    steps.restart(s)
    s.view_ticks = 0
    s.candidate, s.hits = "", 0
    s.phase = "next_view"
end

local function hold_view(s, view_id, result)
    local kept = {}
    for _, done in ipairs(s.views_done) do
        if done.view_id ~= view_id then
            kept[#kept + 1] = done
        end
    end
    local took
    if s.view_t ~= nil and s.last_t ~= nil then
        took = math.max(0.0, s.last_t - s.view_t)
    end
    kept[#kept + 1] = { view_id = view_id, result = result, verdict = tables.deep(s.verdict), took = took }
    s.views_done = kept
    s.fail_ticks = 0
end

-- The verdict shown, each row listed by `verdict.lines`.
local function show(s, run, v)
    if type(v) == "table" and type(v.rows) == "table" then
        local listed = verdict.lines({ rows = v.rows, objects = run.objects or {} }).lines
        for i, row in ipairs(v.rows) do
            row.outcome, row.routine = listed[i].outcome, listed[i].routine
            row.group, row.group_outcome = listed[i].group, listed[i].group_outcome
        end
    end
    s.verdict = v
    if type(v) == "table" and (v.extra or 0) == 0 then
        s.clean = v
    end
    s.phase = "scored"
end

local function compose(s, run, live, visible)
    return steps.call(session_zones.compose, {
        zone_ids = run.zone_ids or {}, live = live, holds = s.zone_holds, visible = visible or {},
    }).verdict
end

-- Whether the still of `view_id` is in await mode. A single-view profile
-- stills its only view whatever the latch says.
function steps.awaits(run, view_id)
    local views = run.views or {}
    if #views == 1 then
        return views[1].await == true
    end
    if view_id == nil then
        return false
    end
    local id = text.trim(view_id)
    for _, view in ipairs(views) do
        if view.id == id and view.await == true then
            return true
        end
    end
    return false
end

local function is_done(s, id)
    for _, done in ipairs(s.views_done) do
        if done.view_id == id then
            return true
        end
    end
    return false
end

-- `session.completion` on a settled verdict: this view, or the run, may be
-- done. `finish` ends the still now: the operator's Finish on an await one,
-- or a still another view replaced.
function steps.complete(s, run, rules, v, view_id, finish)
    local zone_ids = run.zone_ids or {}
    local zoned = #zone_ids > 0
    local views = run.views or {}
    local multi_view = #views > 1
    local id = view_id and text.trim(view_id) or ""
    view_id = id ~= "" and id or nil
    if view_id ~= nil and type(v) == "table" then
        v.view_id = view_id
    end
    local views_left, holds, results = 0, {}, {}
    for _, view in ipairs(views) do
        if not is_done(s, view.id) and view.id ~= view_id then
            views_left = views_left + 1
        end
    end
    for i, hold in ipairs(s.zone_holds) do
        holds[i] = hold.pass
    end
    for i, done in ipairs(s.views_done) do
        results[i] = done.result
    end
    local out = steps.call(session.completion, {
        verdict = v, zoned = zoned, zone_holds = holds, zone_count = #zone_ids,
        multi_view = multi_view, view_done = view_id ~= nil and is_done(s, view_id),
        views_left = views_left, done_results = results, ticks_on_view = s.view_ticks,
        fail_ticks = s.fail_ticks, extra_ticks = s.extra_ticks, window_frames = rules.view_dwell,
        fail_frames = rules.miss_hold, tick_ms = s.tick_ms, await = steps.awaits(run, view_id),
        finish = finish,
    })
    s.fail_ticks, s.extra_ticks = out.fail_ticks or 0, out.extra_ticks or 0
    show(s, run, v)
    local view_result = out.view_result or out.result
    if view_result == nil then
        return
    end
    if out.action == "view" then
        if view_id ~= nil and multi_view then
            hold_view(s, view_id, view_result)
            steps.await_next_view(s)
        end
    elseif out.action == "finish" and (rules.finish or finish) then
        if view_id ~= nil and multi_view and not zoned then
            hold_view(s, view_id, view_result)
        end
        s.result = out.result or view_result
    end
end

-- The next part has taken a view's place once the picture shows another
-- view's tips and none of its own (`picture_view_id`) SETTLE_AGREE ticks
-- running, or the window already scores another view. A settled view then
-- ends on what it had shown before surplus did: while the next part slid
-- in, its pieces may have stood in this view's places. One complete but for
-- the surplus passes. True when this tick is not to be judged.
function steps.replaced(s, run, rules, scored)
    local left = s.latched_view
    local function another(id)
        id = text.trim(id or "")
        return left ~= nil and id ~= "" and id ~= left
    end
    local moved = another(scored.view_id)
    if #(run.views or {}) < 2 or #(run.zone_ids or {}) > 0
        or not (moved or another(scored.picture_view_id)) then
        s.away_ticks = 0
        return false
    end
    s.away_ticks = (s.away_ticks or 0) + 1
    if (moved or s.away_ticks >= session.SETTLE_AGREE) and s.verdict ~= nil and not is_done(s, left)
        and not steps.awaits(run, left)
        and s.view_ticks >= session.settle_ticks(rules.view_dwell, s.tick_ms) then
        local last = verdict.without_surplus(s.verdict)
        if not last.complete and s.clean ~= nil then
            last = tables.deep(s.clean)
        end
        steps.complete(s, run, rules, last, left, true)
        return true
    end
    return not moved
end

-- No anchor in the picture: zones keep what they latched; otherwise the
-- search runs until it times out and fails the run.
function steps.seek_anchor(s, run, rules)
    if #(run.zone_ids or {}) > 0 then
        s.anchor_ticks = 0
        show(s, run, compose(s, run, blank()))
        return
    end
    s.spatial_hold = nil
    s.dirty = true
    local search = session.anchor_search({
        ticks = s.anchor_ticks, fail_frames = rules.anchor_timeout, tick_ms = s.tick_ms,
    })
    s.anchor_ticks = search.ticks
    if search.missing then
        s.result = "fail"
        s.phase = "anchor_missing"
    else
        s.phase = "searching_anchor"
    end
end

-- Publishes the verdict once it has held, then lets completion move the
-- run on.
local function settle(s, run, rules, scored, v, readings, hold)
    local zoned = #(run.zone_ids or {}) > 0
    local settled = steps.call(session.settle, {
        verdict = v, published = s.published, candidate = s.candidate, hits = s.hits,
        dirty = s.dirty, readings = readings,
    })
    s.candidate, s.hits = settled.candidate, settled.hits
    if not settled.publish then
        if zoned then
            show(s, run, v)
        elseif s.verdict == nil then
            s.phase = "reading"
        end
        return
    end
    s.spatial_hold = hold
    s.dirty = false
    s.published = settled.fingerprint
    steps.complete(s, run, rules, v, scored.view_id, false)
end

-- Merges what scored into one verdict, then settles it.
function steps.judge(s, run, rules, scored)
    local zoned = #(run.zone_ids or {}) > 0
    local presence = scored.presence and not zoned and scored.presence_verdict or nil
    local spatial = scored.spatial and scored.spatial_verdict or nil
    if presence == nil and spatial == nil then
        if zoned then
            show(s, run, compose(s, run, blank()))
            return
        end
        s.dirty = true
        s.phase = "reading"
        return
    end
    local facts, needles = s.facts or {}, run.needles or {}
    local merged = steps.call(verdict.merge, {
        presence = presence, spatial = spatial, ocr_labels = facts.ocr_labels or {}, needles = needles,
        ocr = {
            wants_ocr = #needles > 0, engine_off = false, backend_ran = facts.ocr_ticked == true,
            read_labels = facts.read_labels or {}, box_ticks = s.ocr_box_ticks,
            empty_ticks = s.ocr_empty_ticks,
        },
    })
    local ocr = merged.ocr or {}
    s.ocr_box_ticks, s.ocr_empty_ticks = ocr.box_ticks or 0, ocr.empty_ticks or 0
    local readings = {
        ocr_done = ocr.tick_finished == true, want_spatial = run.spatial == true,
        spatial_scored = spatial ~= nil, want_presence = run.presence == true,
        presence_scored = presence ~= nil,
    }
    local v
    if zoned then
        -- A zone locks on its own parts' agreement, whichever other zones
        -- are in the picture.
        if steps.call(session.readings_ready, readings).ready then
            local latched = steps.call(session_zones.latch, {
                holds = s.zone_holds, visible = scored.visible_zones or {}, verdict = merged.verdict,
                seen = s.zone_seen, agree = session.SETTLE_AGREE, zone_ids = run.zone_ids,
            })
            s.zone_holds, s.zone_seen = latched.holds or {}, latched.seen or {}
        end
        v = compose(s, run, merged.verdict, scored.visible_zones)
    else
        local latched = steps.call(session_zones.latch_rows, { verdict = merged.verdict, latched = s.matched_rows })
        s.matched_rows = latched.latched or {}
        v = latched.verdict
    end
    local hold = spatial ~= nil and scored.spatial_hold or nil
    settle(s, run, rules, scored, v, readings, hold)
end

function steps.rescan_input(s)
    return {
        views_done = s.views_done, phase = s.phase, view_id = s.latched_view,
        verdict = s.verdict, result = s.result,
    }
end

-- What the run-level rules judge. A zoned run's verdict covers every zone,
-- so it has no views to wait for; before it shows one, its holds speak.
function steps.run_facts(s, run)
    local zoned = #(run.zone_ids or {}) > 0
    local views = {}
    for i, view in ipairs(not zoned and run.views or {}) do
        views[i] = view.id
    end
    local shown = s.verdict
    if shown == nil and zoned then
        shown = compose(s, run, blank())
    end
    return { result = s.result, verdict = shown, on_view = s.latched_view, views = views, done = s.views_done }
end

function steps.snapshot(s, run)
    local took
    if s.result ~= nil and s.first_t ~= nil and s.last_t ~= nil then
        took = math.max(0.0, s.last_t - s.first_t)
    end
    local rows = s.verdict and s.verdict.rows
    return {
        phase = s.phase,
        verdict = s.verdict,
        view_id = s.latched_view,
        views_done = s.views_done,
        result = s.result,
        standing = session.standing(steps.run_facts(s, run)).result,
        took = took,
        finishable = s.result == nil and s.phase == "scored" and steps.awaits(run, s.latched_view),
        rescannable = #(run.views or {}) > 1 and session.rescan(steps.rescan_input(s)).failed,
        reopenable = s.result ~= nil and #(run.views or {}) > 1,
        marks = verdict_units.mark(verdict_lines.marks(rows, s.reads), rows, s.reads, run.objects),
    }
end

return steps
