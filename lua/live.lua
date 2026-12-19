-- Live inspect orchestrator. Concatenated last; returns the callable.

local function run_spatial_window(tree, expected, frames, opts)
    if #opts.zones > 0 then
        return run_zoned_spatial_window(tree, expected, frames, opts, opts.zones)
    end
    local result, transform, seen = run_global_spatial_window(tree, expected, frames, opts, nil)
    return result, transform, {}, {}, seen
end

local function rewrite_frames(frames)
    local ok, out = pcall(normalisator, { frames = frames })
    if ok and type(out) == "table" and type(out.frames) == "table" then
        return out.frames
    end
    return frames
end

local function rewrite_dets(dets)
    local ok, out = pcall(normalisator, { detections = dets })
    if ok and type(out) == "table" and type(out.detections) == "table" then
        return out.detections
    end
    return dets
end

-- Every text the tree expects, wrapper texts included.
local function needles_of(objects, out)
    for _, o in ipairs(objects or {}) do
        for _, v in ipairs(o.ocr_values or {}) do
            out[#out + 1] = v
        end
        if type(o.wrapper) == "table" and type(o.wrapper.text) == "string" then
            out[#out + 1] = o.wrapper.text
        end
        needles_of(o.children, out)
    end
    return out
end

-- One read per expected text it holds, before anything scores them.
local function split_reads(needles, dets)
    if type(dets) ~= "table" then
        return dets
    end
    return matcher({ detections = dets, needles = needles }).detections
end

local function split_frames(needles, frames)
    local out = {}
    for i, frame in ipairs(frames) do
        local f = {}
        for k, v in pairs(frame) do
            f[k] = v
        end
        f.detections = split_reads(needles, frame.detections)
        out[i] = f
    end
    return out
end

local function wrap_frames(expected, frames)
    local out = {}
    for i, frame in ipairs(frames) do
        local f = {}
        for k, v in pairs(frame) do
            f[k] = v
        end
        f.detections = wrapper.detections(expected, frame.detections)
        out[i] = f
    end
    return out
end

-- The frame regions of the zones seen whole; with zones on the view, only
-- what lies in them counts for Presence.
local function regions_of(visible_zones)
    local out = {}
    for _, seen in ipairs(visible_zones or {}) do
        if type(seen.region) == "table" and #seen.region >= 3 then
            out[#out + 1] = seen.region
        end
    end
    return out
end

local function run_presence(expected, frames, opts, spatial_expected, regions)
    local latest
    if opts.presence_overlay then
        latest = opts.presence_overlay
    else
        local last = frames[#frames]
        latest = detections_as_presence(last and last.detections)
    end
    if #opts.zones > 0 then
        latest = zone.inside_regions(regions, latest)
    end
    if expected_has_ocr(expected) then
        latest = rewrite_dets(latest)
    end
    local input = { expected = expected, detections = latest }
    if opts.catalog and #opts.catalog > 0 then
        input.catalog = opts.catalog
        input.opts = { anchor_extras = true }
    end
    local ok, raw = pcall(presence_validator, input)
    if not ok or type(raw) ~= "table" then
        raw = missing_presence_placeholder(expected)
    end
    strip_ocr_presence_extras(raw)
    if opts.spatial then
        strip_spatial_class_extras(raw, spatial_expected)
    end
    strip_unlinked_presence_extras(raw, expected, opts.catalog)
    if #opts.zones > 0 then
        strip_settled_anchor_presence(raw, expected)
    end
    return raw
end

local function run_live_inspect(input)
    input = input or {}
    local expected = input.expected or {}
    local frames = input.frames or {}
    local opts = {
        presence = input.presence == true,
        spatial = input.spatial == true,
        layout = input.layout ~= false,
        frame_aspect = input.frame_aspect,
        accumulator_thresholds = input.accumulator_thresholds,
        validation_thresholds = input.validation_thresholds,
        presence_overlay = input.presence_overlay,
        catalog = input.catalog or {},
        zones = input.zones or {},
        completed_zone_ids = input.completed_zone_ids or {},
    }
    if #expected == 0 or #frames == 0 or (not opts.presence and not opts.spatial) then
        return {
            presence = nil,
            spatial = nil,
            transform = nil,
            zone_transforms = {},
            visible_zones = {},
            anchor = "not_required",
        }
    end
    if expected_has_ocr(expected) then
        local needles = needles_of(expected, {})
        frames = split_frames(needles, rewrite_frames(frames))
        opts.presence_overlay = split_reads(needles, opts.presence_overlay)
    end
    local last = frames[#frames]
    local lacks = wrapper.lacks(expected, opts.presence_overlay or (last and last.detections))
    frames = wrap_frames(expected, frames)
    if opts.presence_overlay then
        opts.presence_overlay = wrapper.detections(expected, opts.presence_overlay)
    end
    expected = wrapper.expected(expected)
    local spatial_expected = spatial_only_tree(expected)
    opts.zones = opts.spatial and zone.zones_on(opts.zones, spatial_expected) or {}
    local spatial, transform, zone_transforms, visible_zones, zone_regions = nil, nil, {}, {}, {}
    local anchor = "not_required"
    if opts.spatial then
        if #spatial_expected == 0 then
            return {
                presence = opts.presence and run_presence(expected, frames, opts, spatial_expected, {}) or nil,
                spatial = nil,
                transform = nil,
                zone_transforms = {},
                visible_zones = {},
                anchor = anchor,
                lacks = lacks,
            }
        end
        local result, t, zt, vz, seen, regions = run_spatial_window(spatial_expected, expected, frames, opts)
        if #opts.zones > 0 then
            strip_settled_anchor_spatial(result)
        end
        spatial, transform = result, t
        zone_transforms, visible_zones, zone_regions = zt or {}, vz or {}, regions or {}
        if anchor_expected(spatial_expected, opts.zones) then
            if seen then
                anchor = "found"
            else
                anchor = "searching"
            end
        end
    end
    if anchor == "searching" then
        return {
            presence = nil,
            spatial = nil,
            transform = nil,
            zone_transforms = {},
            visible_zones = {},
            anchor = anchor,
            lacks = lacks,
        }
    end
    local presence = nil
    if opts.presence then
        presence = run_presence(expected, frames, opts, spatial_expected, regions_of(visible_zones))
    end
    presence, spatial = complex.demote(expected, presence, spatial)
    return {
        presence = presence,
        spatial = spatial,
        transform = transform,
        zone_transforms = zone_transforms,
        visible_zones = visible_zones,
        zone_regions = zone_regions,
        anchor = anchor,
        lacks = lacks,
    }
end

local function live(input)
    input = input or {}
    local op = input.op
    if op == "transform_agrees" then
        return { agrees = transform_agrees(input.a, input.b) and true or false }
    end
    if op == "consensus_transform" then
        return { transform = consensus_transform(input.transforms) }
    end
    if op == "fill" then
        return {
            detections = registered_for_spatial_validation(input.accumulated, input.frames),
        }
    end
    return run_live_inspect(input)
end

return live
