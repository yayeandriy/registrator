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

local function latest_detections(frames, opts)
    if opts.presence_overlay then
        return opts.presence_overlay
    end
    local last = frames[#frames]
    return detections_as_presence(last and last.detections)
end

-- How many parts of each class the view places outside every zone: they
-- are not scored in a zoned run, so a detection outside the zones may be
-- one of them rather than a surplus.
local function unzoned_class_counts(expected, zones)
    local zoned = {}
    for _, ids in ipairs(zone.zone_member_ids(zone.flatten_abs(expected), zones)) do
        for _, id in ipairs(ids) do
            zoned[tostring(id)] = true
        end
    end
    local counts = {}
    local function walk(nodes)
        for _, o in ipairs(nodes or {}) do
            if not zoned[tostring(o.id or "")] then
                for _, c in ipairs(o.yolo_classes or {}) do
                    local key = class_match.key(c)
                    counts[key] = (counts[key] or 0) + 1
                end
            end
            walk(o.children)
        end
    end
    walk(expected)
    return counts
end

-- With every zone seen whole, a profile class found outside all of them,
-- beyond the parts the view places there, is a surplus that belongs to no
-- zone, listed with Spatial's: a zoned run reads no Presence. While a zone is out of view its parts cannot be told from a stray
-- one, so nothing is judged.
local function outside_zone_extras(expected, frames, opts, regions)
    if #opts.zones == 0 or #regions < #opts.zones then
        return {}
    end
    local latest = latest_detections(frames, opts)
    local inside = {}
    for _, d in ipairs(zone.inside_regions(regions, latest)) do
        inside[d] = true
    end
    local result = { extra_detections = {} }
    for _, d in ipairs(latest) do
        if not inside[d] and not tostring(d.kind or "yolo"):find("^ocr") then
            result.extra_detections[#result.extra_detections + 1] = d
        end
    end
    strip_unlinked_presence_extras(result, expected, opts.catalog)
    table.sort(result.extra_detections, function(a, b)
        return (a.confidence or 0) > (b.confidence or 0)
    end)
    local room = unzoned_class_counts(expected, opts.zones)
    local out = {}
    for _, d in ipairs(result.extra_detections) do
        local key = class_match.key(d.label)
        if (room[key] or 0) > 0 then
            room[key] = room[key] - 1
        else
            out[#out + 1] = d
        end
    end
    return out
end

local function add_extras(result, extras)
    for _, d in ipairs(extras) do
        result.extra_detections[#result.extra_detections + 1] = d
    end
    result.extra = #result.extra_detections
end

local function run_presence(expected, frames, opts, spatial_expected, regions)
    local latest = latest_detections(frames, opts)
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
    local outside = outside_zone_extras(expected, frames, opts, regions_of(zone_regions))
    if spatial and #outside > 0 then
        add_extras(spatial, outside)
    end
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
