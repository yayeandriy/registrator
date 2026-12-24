-- Fill dropped labels, then the global spatial window.
-- Concatenated after live_spatial.lua.

-- The accumulated boxes, then, per label the latest registered frame holds
-- more of, that frame's boxes farthest from the kept ones.
local function registered_for_spatial_validation(accumulated, registered_frames)
    local out, have = {}, {}
    for i, d in ipairs(accumulated or {}) do
        out[i] = d
        have[d.label] = (have[d.label] or 0) + 1
    end
    local latest = {}
    for i = #registered_frames, 1, -1 do
        local dets = registered_frames[i].detections
        if dets and #dets > 0 then
            latest = dets
            break
        end
    end
    local labels, by_label = {}, {}
    for _, d in ipairs(latest) do
        if not by_label[d.label] then
            by_label[d.label] = {}
            labels[#labels + 1] = d.label
        end
        table.insert(by_label[d.label], d)
    end
    for _, label in ipairs(labels) do
        local gap = #by_label[label] - (have[label] or 0)
        if gap > 0 then
            local existing = {}
            for _, d in ipairs(out) do
                if d.label == label then
                    existing[#existing + 1] = d
                end
            end
            local function min_dist(d)
                local best = math.huge
                for _, e in ipairs(existing) do
                    best = math.min(best, boxes.center_dist(d, e))
                end
                return best
            end
            local ranked = tables.sorted(by_label[label], function(a, b)
                local da, db = min_dist(a), min_dist(b)
                if da ~= db then
                    return da > db
                end
                return (a.confidence or 0) > (b.confidence or 0)
            end)
            for i = 1, math.min(gap, #ranked) do
                out[#out + 1] = ranked[i]
            end
        end
    end
    return out
end

local function frame_aspect_of(opts)
    local aspect = tonumber(opts.frame_aspect) or 0
    if aspect == aspect and aspect > 1e-6 then
        return aspect
    end
    return 1.0
end

local function register(frames, tree, aspect)
    return registration({ detections = frames, expected = tree, frame_aspect = aspect })
end

local function register_with(t, detections)
    return registration({ op = "register_with", transform = t, detections = detections }).registered_detections
        or {}
end

local function accumulate(frames, thresholds)
    return accumulator({ frames = frames, thresholds = thresholds })
end

local function run_spatial_validation(tree, registered, thresholds, layout_on)
    local v = validation({
        expected = tree,
        registered_detections = registered,
        thresholds = thresholds,
    })
    local laid = layout({
        expected = tree,
        registered_detections = registered,
        validation = v,
        thresholds = thresholds,
        enabled = layout_on ~= false,
    })
    return ruller({
        expected = tree,
        registered_detections = registered,
        validation = laid,
        thresholds = thresholds,
    })
end

local function run_global_spatial_window(tree, expected, frames, opts)
    local aspect = frame_aspect_of(opts)
    local frame_transforms, frame_dets = {}, {}
    local seen = false
    for i, frame in ipairs(frames) do
        local reg = register({ frame }, tree, aspect)
        seen = seen or (reg.matched_anchors or 0) > 0
        frame_transforms[i] = reg.transform or false
        frame_dets[i] = reg.registered_detections or {}
    end
    local transform = consensus_transform(frame_transforms)
    if transform == nil then
        return missing_spatial_placeholder(tree), nil, seen
    end
    local registered_frames = {}
    for i, t in ipairs(frame_transforms) do
        local agrees = transform_agrees(t, transform)
        registered_frames[i] = { detections = agrees and frame_dets[i] or {} }
    end
    local accumulation = accumulate(registered_frames, opts.accumulator_thresholds)
    local registered = registered_for_spatial_validation(accumulation.detections, registered_frames)
    local result = run_spatial_validation(tree, registered, opts.validation_thresholds, opts.layout)
    strip_presence_only_spatial_extras(result, expected)
    strip_unlinked_spatial_extras(result, expected, opts.catalog)
    strip_tip_class_extras(result, object_tree.class_keys(tree, is_anchor))
    return result, transform, seen
end
