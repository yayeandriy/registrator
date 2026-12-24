-- The Validator's shared algorithm library.
--
-- Where `registration.lua` finds *the* transformation between an
-- ExpectedLayout and a DetectionLog's frames, this script is the next
-- step: given that transformation already applied (i.e. a registration
-- run's own `registered_detections`, already expressed in the expected
-- layout's board-unit space), check every expected reference object for
-- a correspondingly-classed detection nearby, in both position *and*
-- orientation. When a lock is paired, those deltas live in the lock's
-- frame (the lock vs itself is the origin). The same "single source of truth in Lua, run identically
-- everywhere" rationale as `registration.lua` applies here too, since
-- "how close is close enough" is exactly the kind of per-deployment
-- tuning knob that shouldn't fork into separate native implementations.
--
-- Input (a single Lua table, passed as this chunk's first argument):
--   {
--     expected = { { yolo_classes, boundary = { x, y, width, height }, rotation, is_anchor, children = {...} }, ... },
--     registered_detections = { { label, confidence, x, y, width, height, rotation }, ... },
--     thresholds = { position = <board units>, rotation = <degrees> } | nil,
--   }
-- `expected` and `registered_detections` mirror `registration.lua`'s own
-- `expected` input and `registered_detections` output exactly (both
-- already in the same board-unit coordinate space — that's the entire
-- point of running registration first). `thresholds` is optional; see
-- `DEFAULT_THRESHOLDS` below for what's used when omitted or partial.
--
-- Output:
--   {
--     objects = {
--       {
--         id, yolo_classes, is_anchor,
--         status = "matched" | "missing" | "mismatched" | "mispositioned" | "misrotated" | "mispositioned_misrotated",
--         matched_label, matched_confidence,   -- nil when status == "missing"
--         delta_position,                      -- board units; nil when status == "missing"
--         delta_rotation,                       -- degrees; nil when status == "missing", "mismatched", or neither side has an orientation to compare. Range depends on the object's symmetry period (≤ period/2; for "180" that is 0..90).
--       },
--       ...
--     },
--     extra_detections = { { label, confidence, x, y, width, height, rotation, kind }, ... },
--     score = 0.0..1.0,  -- fraction of `objects` with status == "matched"
--     matched = <n>,
--     total = <n>,
--     extra = <n>,  -- #extra_detections
--   }
-- `mismatched` is "missing" own close cousin: no same-class detection
-- matched at all, but *something* was detected close enough to this
-- object's expected position to be the same physical thing, just
-- classified wrong — worth surfacing separately from a plain "nothing's
-- there", since it points at a detector class-confusion problem rather
-- than a placement one. `extra_detections` is the converse: detections
-- that never explained *any* expected object (not even a `mismatched`
-- one) — a real thing on the board the layout didn't ask for, or a
-- spurious false positive; either way, not something any `objects`
-- entry already accounts for. Unused OCR (`kind` starting `ocr`) is
-- never listed as extra — same rule as `presence_validator.lua`.
-- Needs `expected`, `pose` and `spatial` (composed by `bundles.json`).

-- Nearest same-class (or same-text) detection to this expected object's
-- center among detections not yet claimed by another expected object.
local function nearest_match(o, detections, claimed)
    local ex, ey = pose.center(o)
    local best, best_dist = nil, math.huge
    for _, d in ipairs(detections) do
        if not claimed[d._idx] and expected.matches_object(d, o) then
            local dx, dy = pose.center(d)
            local dist = pose.distance(ex, ey, dx, dy)
            if dist < best_dist then
                best, best_dist = d, dist
            end
        end
    end
    return best, best_dist
end

local function validation(input)
    local thresholds = pose.thresholds(input.thresholds)
    local expected_flat = spatial.placements(input.expected)
    local detections = spatial.tag(input.registered_detections)

    -- Claim same-class matches first (so neighbors don't steal each other),
    -- then score pose in the lock's frame when a lock is paired. A removed
    -- part next to a correctly matched sibling must be "missing", not
    -- "incorrect · wrong type" via the sibling's detection.
    local claimed = {}
    local paired = {}
    for i, o in ipairs(expected_flat) do
        local det = nearest_match(o, detections, claimed)
        if det then
            claimed[det._idx] = true
            paired[i] = det
        end
    end
    local objects = spatial.rows(expected_flat, paired, detections, thresholds, claimed)
    return spatial.result(objects, detections, claimed)
end

return validation
