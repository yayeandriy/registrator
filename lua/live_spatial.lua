-- Live spatial trees, placeholders and frame transforms. Concatenated after
-- live_strip.lua. Uses registration/accumulator/validation/layout/ruller/
-- zone as chunk locals.

local function strip_settled_anchor_presence(result, expected)
    local tip_labels = object_tree.class_keys(expected, is_anchor)
    strip_tip_class_extras(result, tip_labels)
    strip_settled_anchor_spatial(result)
end

local function spatial_only_tree(expected)
    return object_tree.keep(expected, has_spatial)
end

local function drop_anchors(nodes)
    return object_tree.keep(nodes, function(o)
        return not o.is_anchor
    end)
end

-- Every Spatial placement of `tree`, unmatched: nothing registered it yet.
local function missing_spatial_placeholder(tree)
    local objects = {}
    object_tree.walk(tree, function(o)
        if has_spatial(o) then
            objects[#objects + 1] = {
                id = o.id,
                yolo_classes = o.yolo_classes or {},
                ocr_values = o.ocr_values or {},
                is_anchor = o.is_anchor and true or false,
                status = "missing",
            }
        end
    end)
    return spatial.envelope(objects, {})
end

local function anchor_expected(spatial_expected, zones)
    return #zone.usable_zones(zones) >= 2 or object_tree.any(spatial_expected, is_anchor)
end

local function shift_tree(nodes, dx, dy)
    local out = {}
    for i, object in ipairs(nodes or {}) do
        out[i] = object_tree.moved(object, dx, dy)
    end
    return out
end

local function shift_origin(t, ox, oy)
    return {
        tx = t.tx - t.a * ox - t.b * oy,
        ty = t.ty - t.c * ox - t.d * oy,
        a = t.a,
        b = t.b,
        c = t.c,
        d = t.d,
        px = t.px or 0,
        py = t.py or 0,
    }
end

local function tip_origin(boxes, object_id)
    for _, b in ipairs(boxes or {}) do
        if tostring(b.id) == tostring(object_id) then
            return b.x or 0, b.y or 0
        end
    end
    return 0.0, 0.0
end

local function transform_agrees(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then
        return false
    end
    local sa, sb = homography.scale(a), homography.scale(b)
    local smax = math.max(sa, sb, 1e-12)
    if math.abs(sa - sb) / smax > 0.35 then
        return false
    end
    local dt = math.sqrt((a.tx - b.tx) ^ 2 + (a.ty - b.ty) ^ 2)
    return dt < 0.12
end

-- The frame transform most others agree with. `ts` is one entry per frame,
-- `false` where the frame did not register.
local function consensus_transform(ts)
    local vals = {}
    for _, t in ipairs(ts) do
        if type(t) == "table" and t.tx ~= nil then
            vals[#vals + 1] = t
        end
    end
    local best_i, best_n = 1, 0
    for i = 1, #vals do
        local count = 0
        for j = 1, #vals do
            if transform_agrees(vals[i], vals[j]) then
                count = count + 1
            end
        end
        if count > best_n then
            best_n = count
            best_i = i
        end
    end
    return vals[best_i]
end
