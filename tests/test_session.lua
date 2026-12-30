-- Exercises `session.lua`, `session_zones.lua` and `ocr_window.lua`.

local script_dir = (arg[0]):match("(.*/)")
local compose = dofile(script_dir .. "compose.lua")
compose.modules("text", "tables", "routines", "normalisator", "matcher", "ocr_window", "verdict_lines", "verdict")
local session = compose.modules("session")
local zones = compose.modules("session_zones")
local t = dofile(script_dir .. "asserts.lua")

-- Phone frames become desktop ticks of the same length, never under two.
t.eq(session.ticks(12, 700), 2, "12 frames at 700 ms")
t.eq(session.ticks(12, 100), 10, "12 frames at 100 ms")
t.eq(session.ticks(8, 100), 7, "8 frames at 100 ms")
t.eq(session.ticks(0, 2000), 2, "floor of two")

-- A tip owns the next still only with a quorum of the window.
local window = session.ticks(8, 700)
local seen = {}
local adopt
for _ = 1, window do
    local out = session.next_view({ proposals = seen, proposal = "a", window_frames = 8, tick_ms = 700 })
    seen, adopt = out.proposals, out.adopt
end
t.eq(adopt, "a", "a held tip is adopted")
local split = session.next_view({ proposals = { "x", "a", "b", "a", "" }, proposal = "b", window_frames = 8, tick_ms = 140 })
t.eq(#split.proposals, 5, "window trimmed to its length")
t.is_nil(split.adopt, "a split window does not adopt")

local function verdict(result, complete, extra)
    return { result = result, complete = complete, extra = extra or 0, total = 1, view_id = "v1" }
end
local base = { window_frames = 8, fail_frames = 12, tick_ms = 700, ticks_on_view = 99, fail_ticks = 0 }
local function tick(over)
    local x = {}
    for k, v in pairs(base) do x[k] = v end
    for k, v in pairs(over) do x[k] = v end
    return session.completion(x)
end

local pass = tick({ verdict = verdict("pass", true) })
t.eq(pass.action, "finish", "a complete pass finishes a single still")
t.eq(pass.result, "pass", "pass")

local surplus = tick({ verdict = verdict("fail", false, 1), ticks_on_view = 0 })
t.eq(surplus.result, "fail", "surplus fails without the grace")

local leaving = tick({ verdict = verdict("fail", false, 1), multi_view = true, ticks_on_view = 1, views_left = 1 })
t.eq(leaving.action, "none", "surplus on a fresh multi-view still waits for it to settle")
local shows = tick({ verdict = verdict("fail", false, 1), multi_view = true, views_left = 1, fail_ticks = 99 })
t.eq(shows.action, "none", "surplus just shown on a settled still may be passing, and holds off a miss")
t.eq(shows.extra_ticks, 1, "surplus counted")
local stays = tick({ verdict = verdict("fail", false, 1), multi_view = true, views_left = 1,
    extra_ticks = shows.extra_ticks })
t.eq(stays.action, "view", "surplus that stays fails the settled still")
t.eq(stays.result, "fail", "fail")
local cleared = tick({ verdict = verdict("fail", false), multi_view = true, views_left = 1, extra_ticks = 1 })
t.eq(cleared.extra_ticks, 0, "a picture without surplus starts its count over")

local miss1 = tick({ verdict = verdict("fail", false) })
t.eq(miss1.action, "none", "one miss waits")
t.eq(miss1.fail_ticks, 1, "miss counted")
local miss2 = tick({ verdict = verdict("fail", false), fail_ticks = miss1.fail_ticks })
t.eq(miss2.action, "finish", "a held miss fails")
t.eq(miss2.result, "fail", "fail")

local fresh = tick({ verdict = verdict("fail", false), multi_view = true, ticks_on_view = 1, fail_ticks = 9, views_left = 1 })
t.eq(fresh.action, "none", "a multi-view miss waits for the still to settle")

local next_still = tick({ verdict = verdict("pass", true), multi_view = true, views_left = 1 })
t.eq(next_still.action, "view", "a finished still hands over to the next")
local last = tick({ verdict = verdict("pass", true), multi_view = true, views_left = 0, done_results = { "fail" } })
t.eq(last.action, "finish", "the last still ends the run")
t.eq(last.result, "fail", "one failed still fails the session")
t.eq(last.view_result, "pass", "the still itself passed")

local zoned = session.completion({ zoned = true, zone_count = 2, zone_holds = { true } })
t.eq(zoned.action, "none", "zoned waits for every zone")
local zoned_done = session.completion({ zoned = true, zone_count = 2, zone_holds = { true, false } })
t.eq(zoned_done.result, "fail", "one failed zone fails")

-- Await mode: only the operator ends the still.
local held = tick({ verdict = verdict("pass", true), await = true })
t.eq(held.action, "none", "an awaiting still holds a complete pass")
local held_miss = tick({ verdict = verdict("fail", false), await = true, fail_ticks = 40 })
t.eq(held_miss.action, "none", "an awaiting still never fails on its own")
t.eq(held_miss.fail_ticks, 40, "an awaiting still counts no misses")
local finished = tick({ verdict = verdict("pass", true), await = true, finish = true })
t.eq(finished.action, "finish", "finish ends an awaiting still")
t.eq(finished.result, "pass", "a complete pass finishes as pass")
local finished_short = tick({ verdict = verdict("pass", false), await = true, finish = true })
t.eq(finished_short.result, "fail", "an incomplete still finishes as fail")
local finished_empty = tick({ verdict = { result = "pending", total = 0, view_id = "v1" }, finish = true })
t.eq(finished_empty.result, "fail", "finishing with nothing scored fails")
local handed = tick({ verdict = verdict("pass", true), multi_view = true, views_left = 1, await = true, finish = true })
t.eq(handed.action, "view", "finishing an awaiting still hands over to the next")
local unsettled = tick({ verdict = { result = "pass", complete = true, total = 1, view_id = "" }, multi_view = true, finish = true })
t.eq(unsettled.action, "none", "finish waits for a settled still")
local zone_wait = session.completion({ zoned = true, zone_count = 1, zone_holds = { true }, await = true })
t.eq(zone_wait.action, "none", "awaiting zones hold every zone")
local zone_finish = session.completion({ zoned = true, zone_count = 2, zone_holds = { true }, await = true, finish = true })
t.eq(zone_finish.result, "fail", "finishing before every zone holds fails")

-- Settle gate.
local v = { result = "pass", matched = 1, incorrect = 0, missing = 0, extra = 0, zone_chips = {} }
local read = { ocr_done = true }
local s1 = session.settle({ verdict = v, readings = read })
t.eq(s1.publish, false, "first sight is not enough")
local s2 = session.settle({ verdict = v, readings = read, candidate = s1.candidate, hits = s1.hits })
t.eq(s2.publish, true, "agreeing twice publishes")
local s3 = session.settle({ verdict = v, readings = read, published = s2.fingerprint })
t.eq(s3.publish, true, "a repeat of the published verdict shows at once")
t.eq(session.settle({ verdict = { result = "pending" }, readings = read }).publish, false, "pending never publishes")
local dirty = session.settle({ verdict = v, readings = read, published = s2.fingerprint, dirty = true })
t.eq(dirty.publish, false, "a changed scene must agree again")
t.eq(dirty.hits, 1, "a changed scene restarts the count")
local unscored = { ocr_done = true, want_spatial = true, spatial_scored = false }
t.eq(session.settle({ verdict = v, readings = unscored, published = s2.fingerprint }).publish, false,
    "a wanted engine that has not scored holds the verdict")
t.eq(session.settle({ verdict = v, readings = {}, published = s2.fingerprint }).publish, false,
    "an unfinished OCR tick holds the verdict")

-- Anchor search.
local a = { ticks = 0 }
for _ = 1, 2 do
    a = session.anchor_search({ ticks = a.ticks, fail_frames = 12, tick_ms = 700 })
end
t.eq(a.missing, true, "the search gives up after the grace")

-- router_completion
t.eq(session.router_completion({ ready = true, fail_ticks = 5 }).result, "pass", "every value in passes")
local partial = session.router_completion({ any_value = true, fail_ticks = 5, fail_frames = 12, tick_ms = 700 })
t.eq(partial.result, nil, "a partial read keeps reading")
t.eq(partial.fail_ticks, 0, "a partial read resets the grace")
local r = { fail_ticks = 0 }
for _ = 1, 5 do
    r = session.router_completion({ fail_ticks = r.fail_ticks, fail_frames = 12, tick_ms = 700 })
end
t.eq(r.result, nil, "nothing read yet never fails")
t.eq(r.fail_ticks, 0, "and the grace has not started")
t.eq(r.started, false, "the scan waits for a first read")
r = session.router_completion({ seen = true, fail_ticks = r.fail_ticks, fail_frames = 12, tick_ms = 700 })
t.eq(r.started, true, "a first read starts the scan")
t.eq(r.result, nil, "one unmatched tick is not a fail")
r = session.router_completion({ started = r.started, fail_ticks = r.fail_ticks, fail_frames = 12, tick_ms = 700 })
t.eq(r.result, "fail", "a started scan fails after the grace")

local waits = { any_value = true, defaultable = true, started = true, fail_ticks = 0, fail_frames = 12, tick_ms = 700 }
local first = session.router_completion(waits)
t.eq(first.result, nil, "a default waits out the grace")
t.eq(first.fail_ticks, 1, "even beside a value already read")
waits.fail_ticks = first.fail_ticks
local late = session.router_completion(waits)
t.eq(late.result, "pass", "then the scan passes with the defaults")
t.eq(late.use_defaults, true, "and says to take them")
local unseen = session.router_completion({ defaultable = true, fail_ticks = 9, fail_frames = 12, tick_ms = 700 })
t.eq(unseen.use_defaults, nil, "no default before anything is read")

-- Zones: a visible zone locks once; the other stays pending.
local live = { rows = { { object_id = "pin", label = "pin", status = "matched" } } }
local visible = { { object_id = "a", member_ids = { "pin" } } }
local h = zones.latch({ holds = {}, visible = visible, verdict = live }).holds
h = zones.latch({ holds = h, visible = visible, verdict = live }).holds
t.eq(#h, 1, "a zone locks once")
t.eq(h[1].pass, true, "zone passed")
t.eq(h[1].rows[1].zone, "a", "a held part wears the zone it landed in")
t.eq(live.rows[1].zone, nil, "the live row itself is left as it was")
local fresh = zones.compose({ zone_ids = { "a" }, live = live, holds = {}, visible = visible })
t.eq(fresh.verdict.rows[1].zone, "a", "a part scored live wears its zone too")
local sheet = zones.compose({ zone_ids = { "a", "b" }, live = live, holds = h, visible = {} })
t.eq(sheet.verdict.result, "scoring", "open zones keep scoring")
t.eq(#sheet.zones, 2, "one chip per zone")
t.eq(sheet.zones[2].pending, true, "unseen zone pending")
h[#h + 1] = { object_id = "b", pass = true, rows = {} }
t.eq(zones.compose({ zone_ids = { "a", "b" }, live = {}, holds = h, visible = {} }).verdict.result, "pass", "all zones held pass")

-- A zone locks once its own parts say the same twice, on any ticks that saw it.
local pending_pin = { rows = { { object_id = "pin", label = "pin", status = "pending" } } }
local seen_a = zones.latch({ holds = {}, visible = visible, verdict = live, agree = 2 })
t.eq(#seen_a.holds, 0, "one reading is not enough to lock a zone")
local gone = zones.latch({ holds = {}, visible = {}, verdict = live, seen = seen_a.seen, agree = 2 })
t.eq(#gone.holds, 0, "a tick that did not see it does not lock it")
local again = zones.latch({ holds = {}, visible = visible, verdict = live, seen = gone.seen, agree = 2 })
t.eq(#again.holds, 1, "the same reading on a later sighting locks it")
local changed = zones.latch({
    holds = {}, visible = visible, agree = 2,
    verdict = { rows = { { object_id = "pin", label = "pin", status = "missing" } } },
    seen = seen_a.seen,
})
t.eq(#changed.holds, 0, "a different reading starts over")
t.eq(#zones.latch({ holds = {}, visible = visible, verdict = pending_pin, agree = 1 }).holds, 0,
    "a part still unsettled locks nothing")

-- A surplus is told apart by its label and its zone, and one seen after
-- every zone is held still counts.
local with_extra = {
    rows = {
        { object_id = "pin", label = "pin", status = "matched" },
        { label = "nut", status = "extra", zone = "a" },
        { label = "nut", status = "extra" },
    },
}
local both = zones.latch({ holds = {}, visible = visible, verdict = with_extra, zone_ids = { "a" } }).holds
t.eq(#both, 1, "the zone locks")
local nuts = 0
for _, r in ipairs(both[1].rows) do
    if r.label == "nut" then
        nuts = nuts + 1
    end
end
t.eq(nuts, 2, "the same label in another zone is another surplus")
local late = { rows = { { label = "cap", status = "extra" }, { label = "nut", status = "extra" } } }
local after = zones.latch({ holds = both, visible = {}, verdict = late, zone_ids = { "a" } }).holds
local caps, repeats = 0, 0
for _, r in ipairs(after[1].rows) do
    caps = caps + (r.label == "cap" and 1 or 0)
    repeats = repeats + (r.label == "nut" and not r.zone and 1 or 0)
end
t.eq(caps, 1, "a surplus seen after every zone is held is kept")
t.eq(repeats, 1, "and one already held is not kept twice")
local open_zones = zones.latch({ holds = both, visible = {}, verdict = late, zone_ids = { "a", "b" } }).holds
t.eq(#open_zones[1].rows, #both[1].rows, "while a zone is open the live verdict carries it")

-- OCR window.
t.eq(ocr_window.hits("ab-12", "AB12"), true, "punctuation ignored")
t.eq(ocr_window.hits("", "AB12"), false, "empty label")
local wait = ocr_window.progress({ wants_ocr = true, backend_ran = true, needles = { "AB12" }, read_labels = { "xx" }, box_ticks = 1, empty_ticks = 3 })
t.eq(wait.ready, true, "settle ticks reached after a box was seen")
local reading = ocr_window.progress({ wants_ocr = true, backend_ran = true, needles = { "AB12" }, read_labels = { "AB12" }, box_ticks = 0 })
t.eq(reading.reads_expected, true, "expected text on camera")
t.eq(reading.read_hits[1], 1, "which read hit")
local frames = ocr_window.drop_stale({
    frames = { { t = 0, detections = { { label = "AB12", kind = "ocr", width = 0.1, height = 0.1 }, { label = "pin", kind = "yolo", width = 0.1, height = 0.1 } } } },
    live_labels = {}, needles = { "AB12" }, ocr_ticked = true,
}).frames
t.eq(#frames[1].detections, 1, "a stale read leaves the window")
local function stale(live, ticked)
    return ocr_window.drop_stale({
        frames = { { t = 0, detections = { { label = "ABC", kind = "ocr", width = 0.1, height = 0.05 } } } },
        live_labels = live, needles = { "ABC" }, ocr_ticked = ticked,
    }).frames[1].detections
end
t.eq(#stale({ "ABC" }, true), 1, "text still on camera stays in the window")
t.eq(#stale({}, false), 1, "no real OCR tick, nothing dropped")

-- OCR progress: { has_match, reads_expected, backend_ran, box, empty } -> { ready, box, empty }
local function progress(match, reads, ran, box, empty)
    return ocr_window.progress({
        wants_ocr = true, backend_ran = ran, needles = { "ABC" },
        read_labels = reads and { "ABC" } or {},
        rows = match and { { label = "ABC", status = "matched", match_kind = "ocr" } } or {},
        box_ticks = box, empty_ticks = empty,
    })
end
local cases = {
    { "first box without a match stays unsettled", { false, true, true, 0, 1 }, { false, 1, 0 } },
    { "an OCR match settles at once", { true, true, true, 0, 0 }, { true, 0, 0 } },
    { "no box waits for the absent ticks", { false, false, true, 0, 2 }, { false, 0, 3 } },
    { "absent ticks reached", { false, false, true, 0, 3 }, { true, 0, 4 } },
    { "backend not flagged still counts", { false, false, false, 0, 0 }, { false, 0, 1 } },
    { "backend not flagged settles too", { false, false, false, 0, 3 }, { true, 0, 4 } },
    { "expected text holds before settling", { false, true, true, 2, 3 }, { false, 3, 0 } },
    { "expected text settles after the hold", { false, true, true, 3, 0 }, { true, 4, 0 } },
    { "a miss after boxes settles on empty ticks", { false, false, true, 2, 3 }, { true, 2, 4 } },
}
for _, c in ipairs(cases) do
    local out = progress(table.unpack(c[2]))
    t.eq(out.ready, c[3][1], c[1] .. " (ready)")
    t.eq(out.box_ticks, c[3][2], c[1] .. " (box)")
    t.eq(out.empty_ticks, c[3][3], c[1] .. " (empty)")
end
t.eq(ocr_window.progress({ wants_ocr = true, read_labels = {}, needles = { "ABC" } }).tick_finished, false,
    "no backend and no box: the OCR tick is not finished")
t.eq(ocr_window.progress({ wants_ocr = true, read_labels = { "ABC" }, needles = { "ABC" } }).tick_finished, true,
    "an expected box finishes the OCR tick")
local yolo_hit = ocr_window.progress({ wants_ocr = true, backend_ran = true, needles = { "26050D" },
    rows = { { label = "26050D", matched_label = "26050D", status = "matched", match_kind = "yolo" } } })
t.eq(yolo_hit.has_match, true, "a spatial match of the expected text counts as an OCR match")

if not t.summary("session") then
    os.exit(1)
end
