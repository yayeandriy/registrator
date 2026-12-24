-- Zoned spatial window: each tip owns its polygon. Concatenated after live_window.lua.

local ZONE_DISC_MARGIN = 1.15

local function member_marks(tree, keep, ox, oy)
    local out = {}
    object_tree.walk(tree, function(object, x, y)
        local classes = {}
        for _, c in ipairs(object.yolo_classes or {}) do
            local key = class_match.key(c)
            if key ~= "" then
                classes[#classes + 1] = key
            end
        end
        if keep[tostring(object.id or "")] and #classes > 0 then
            local b = object.boundary or {}
            out[#out + 1] = {
                x = x + (b.width or 0) * 0.5,
                y = y + (b.height or 0) * 0.5,
                classes = classes,
            }
        end
    end, -ox, -oy)
    return out
end

local function turn_about(t, px, py, deg)
    local s, c = math.sin(math.rad(deg)), math.cos(math.rad(deg))
    local vx, vy = px - (c * px - s * py), py - (s * px + c * py)
    local k = (t.px or 0) * vx + (t.py or 0) * vy + 1.0
    if math.abs(k) < 1e-12 then
        k = 1.0
    end
    return {
        tx = (t.tx + t.a * vx + t.b * vy) / k,
        ty = (t.ty + t.c * vx + t.d * vy) / k,
        a = (t.a * c + t.b * s) / k,
        b = (-t.a * s + t.b * c) / k,
        c = (t.c * c + t.d * s) / k,
        d = (-t.c * s + t.d * c) / k,
        px = ((t.px or 0) * c + (t.py or 0) * s) / k,
        py = (-(t.px or 0) * s + (t.py or 0) * c) / k,
    }
end

local function class_in(classes, label)
    local key = class_match.key(label)
    for _, c in ipairs(classes) do
        if c == key then
            return true
        end
    end
    return false
end

local function settle_zone_turn(t, pivot, square_tip, marks, detections, cap)
    local turns = square_tip and { 0.0, 90.0, 180.0, 270.0 } or { 0.0, 180.0 }
    local cap2 = cap * cap
    local function cost(cand)
        local sum, n = 0.0, 0
        for _, mark in ipairs(marks) do
            local fx, fy = homography.apply(cand, mark.x, mark.y)
            if fx then
                local best = math.huge
                for _, d in ipairs(detections) do
                    if class_in(mark.classes, d.label) then
                        local dx = (d.x or 0) + (d.width or 0) * 0.5 - fx
                        local dy = (d.y or 0) + (d.height or 0) * 0.5 - fy
                        best = math.min(best, dx * dx + dy * dy)
                    end
                end
                if best < math.huge then
                    sum = sum + math.min(best, cap2)
                    n = n + 1
                end
            end
        end
        if n > 0 then
            return sum
        end
        return nil
    end
    local best_cost = cost(t)
    if not best_cost then
        return t
    end
    local best = t
    for i = 2, #turns do
        local cand = turn_about(t, pivot[1], pivot[2], turns[i])
        local c = cost(cand)
        if c and c < best_cost * 0.8 - 1e-12 then
            best_cost = c
            best = cand
        end
    end
    return best
end

local function same_heading(a, b)
    local da = math.deg(math.atan(a.c, a.a) - math.atan(b.c, b.a)) % 360.0
    return math.min(da, 360.0 - da) < 30.0
end

local function merge_zone_results(parts)
    local objects, extra_detections, seen = {}, {}, {}
    for _, part in ipairs(parts) do
        for _, o in ipairs(part.objects or {}) do
            local id = tostring(o.id or "")
            if not seen[id] then
                seen[id] = true
                objects[#objects + 1] = o
            end
        end
        for _, d in ipairs(part.extra_detections or {}) do
            extra_detections[#extra_detections + 1] = d
        end
    end
    return spatial.envelope(objects, extra_detections)
end

-- What a tip's zone is placed and scored by: the tip's own box, the parts
-- the zone holds and the zone's polygon, all in the tip's frame of reference.
-- `nil` while the tip is not in the tree.
local function zone_context(tree, boxes_abs, z, members, tip_ids)
    local tip_tree_abs = zone.filter_keep(tree, { z.object_id })
    if #tip_tree_abs == 0 then
        return nil
    end
    local ox, oy = tip_origin(boxes_abs, z.object_id)
    local tip_tree = shift_tree(tip_tree_abs, -ox, -oy)
    local score_list = {}
    for _, id in ipairs(members) do
        if not tip_ids[id] then
            score_list[#score_list + 1] = id
        end
    end
    local pivot, square_tip = { 0.0, 0.0 }, false
    for _, b in ipairs(boxes_abs) do
        if tostring(b.id) == tostring(z.object_id) then
            local ratio = (b.height or 0) > 1e-9 and ((b.width or 0) / b.height) or 0.0
            pivot = { (b.width or 0) * 0.5, (b.height or 0) * 0.5 }
            square_tip = ratio >= 0.8 and ratio <= 1.25
        end
    end
    local local_zone = {}
    for _, p in ipairs(z.points or {}) do
        local_zone[#local_zone + 1] = { x = (p.x or 0) - ox, y = (p.y or 0) - oy }
    end
    return {
        ox = ox,
        oy = oy,
        tip_tree = tip_tree,
        tip_labels = object_tree.class_keys(tip_tree),
        score_list = score_list,
        val_tree = drop_anchors(shift_tree(zone.filter_keep(tree, score_list), -ox, -oy)),
        zone_tree = shift_tree(zone.filter_keep(tree, members), -ox, -oy),
        marks = member_marks(tree, as_id_set(score_list), ox, oy),
        pivot = pivot,
        square_tip = square_tip,
        local_zone = local_zone,
    }
end

-- The tip's transform in `frame`, turned to the way its parts sit, the zone's
-- polygon through it and the radius round the tip that holds it. `nil`
-- while the tip cannot be registered.
local function place_zone(c, tip, frame, aspect)
    local t0 = register({ { t = frame.t, detections = { tip } } }, c.tip_tree, aspect).transform
    if not t0 then
        return nil
    end
    local tcx, tcy = boxes.center(tip)
    local radius = 0.0
    for _, p in ipairs(c.local_zone) do
        local fx, fy = homography.apply(t0, p.x, p.y)
        if fx then
            radius = math.max(radius, math.sqrt((fx - tcx) ^ 2 + (fy - tcy) ^ 2))
        end
    end
    radius = radius * ZONE_DISC_MARGIN
    local near = zone_candidates(tip, frame.detections, c.tip_labels, function(x, y)
        return math.sqrt((x - tcx) ^ 2 + (y - tcy) ^ 2) <= radius
    end)
    local t1 = settle_zone_turn(t0, c.pivot, c.square_tip, c.marks, near, radius)
    local region = {}
    for _, p in ipairs(c.local_zone) do
        local fx, fy = homography.apply(t1, p.x, p.y)
        if fx then
            region[#region + 1] = { x = fx, y = fy }
        end
    end
    return t1, region, radius
end

-- One frame of a zone: the parts it shows registered onto the board, the
-- transform that placed them and the zone's region. `nil` unless the whole
-- zone is in frame.
local function zone_frame(c, tip, frame, aspect)
    local t1, region, radius = place_zone(c, tip, frame, aspect)
    if not (t1 and zone.polygon_in_frame(region)) then
        return nil
    end
    local function within(x, y)
        return zone.point_in_zone(region, x, y)
    end
    local scoped = zone_candidates(tip, frame.detections, c.tip_labels, within)
    local t2 = register({ { t = frame.t, detections = scoped } }, c.zone_tree, aspect).transform
    if t2 then
        t2 = settle_zone_turn(t2, c.pivot, c.square_tip, c.marks, scoped, radius)
        if not (transform_agrees(t2, t1) and same_heading(t2, t1)) then
            t2 = nil
        end
    end
    local t = t2 or t1
    local members = {}
    for i = 2, #scoped do
        members[#members + 1] = scoped[i]
    end
    for _, read in ipairs(zone_reads(frame.detections, within)) do
        members[#members + 1] = read
    end
    return { detections = register_with(t, members) }, t, region
end

-- The window's whole-zone frames, their consensus transform and the zone's
-- region while the latest frame shows it whole.
local function zone_window(c, tips, frames, aspect)
    local scored, transforms, latest = {}, {}, nil
    for frame_i, frame in ipairs(frames) do
        local registered, t, region
        if tips[frame_i] then
            registered, t, region = zone_frame(c, tips[frame_i], frame, aspect)
        end
        if registered then
            scored[#scored + 1] = registered
            transforms[#transforms + 1] = t
            if frame_i == #frames then
                latest = region
            end
        end
    end
    return scored, consensus_transform(transforms), latest
end

local function score_zone(c, z, scored, expected, opts, all_tip_labels)
    local accumulation = accumulate(scored, opts.accumulator_thresholds)
    local registered = registered_for_spatial_validation(accumulation.detections, scored)
    local result = run_spatial_validation(c.val_tree, registered, opts.validation_thresholds, opts.layout)
    strip_presence_only_spatial_extras(result, expected)
    strip_unlinked_spatial_extras(result, expected, opts.catalog)
    strip_tip_class_extras(result, all_tip_labels)
    for _, d in ipairs(result.extra_detections or {}) do
        d.zone = tostring(z.object_id)
    end
    return result
end

-- Each zone's tip box in each frame, claimed so no two zones share one, and
-- the class keys of every tip.
local function assign_tips(tree, zones, frames)
    local trees, labels, all_labels, tips = {}, {}, {}, {}
    for zone_i, z in ipairs(zones) do
        trees[zone_i] = zone.filter_keep(tree, { z.object_id })
        labels[zone_i] = object_tree.class_keys(trees[zone_i])
        for k in pairs(labels[zone_i]) do
            all_labels[k] = true
        end
        tips[zone_i] = {}
    end
    for frame_i, frame in ipairs(frames) do
        local claimed = {}
        for zone_i = 1, #zones do
            local tag = tip_tag(trees[zone_i])
            tips[zone_i][frame_i] = take_tip_detection(frame.detections, labels[zone_i], claimed, tag)
        end
    end
    return tips, all_labels
end

local function run_zoned_spatial_window(tree, expected, frames, opts, zones)
    local boxes_abs = zone.flatten_abs(tree)
    local members = zone.zone_member_ids(boxes_abs, zones)
    local tip_ids = {}
    for _, z in ipairs(zones) do
        tip_ids[tostring(z.object_id)] = true
    end
    local parts, zone_transforms, visible_zones, placed = {}, {}, {}, {}
    local done = as_id_set(opts.completed_zone_ids)
    local tips, all_tip_labels = assign_tips(tree, zones, frames)
    local aspect = frame_aspect_of(opts)
    local anchor_seen = false
    for zone_i, z in ipairs(zones) do
        anchor_seen = anchor_seen or next(tips[zone_i]) ~= nil
        local id = tostring(z.object_id)
        local c = zone_context(tree, boxes_abs, z, members[zone_i], tip_ids)
        if c and done[id] then
            -- A zone scored for good is not scored again, but it is still
            -- placed on the picture.
            local tip = tips[zone_i][#frames]
            if tip then
                local _, region = place_zone(c, tip, frames[#frames], aspect)
                if region and zone.polygon_in_frame(region) then
                    placed[#placed + 1] = { object_id = id, region = region }
                end
            end
        elseif c then
            local scored, transform, region = zone_window(c, tips[zone_i], frames, aspect)
            if region then
                placed[#placed + 1] = { object_id = id, region = region }
                local abs = shift_origin(transform, c.ox, c.oy)
                zone_transforms[#zone_transforms + 1] = { id, abs }
                for _, member in ipairs(c.score_list) do
                    zone_transforms[#zone_transforms + 1] = { member, abs }
                end
                if #c.val_tree > 0 then
                    parts[#parts + 1] = score_zone(c, z, scored, expected, opts, all_tip_labels)
                end
                visible_zones[#visible_zones + 1] = { object_id = id, member_ids = c.score_list, region = region }
            end
        end
    end
    return merge_zone_results(parts), nil, zone_transforms, visible_zones, anchor_seen, placed
end
