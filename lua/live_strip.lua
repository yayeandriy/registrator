-- Live extras strip. Concatenated into live.lua's chunk.
-- Locals from the host wrap: text, tables, routines, object_tree,
-- class_match, normalisator, spatial.

local function has_spatial(o)
    return routines.has(o, routines.SPATIAL)
end

local function is_anchor(o)
    return o.is_anchor
end

local function has_presence(o)
    return routines.has(o, routines.PRESENCE)
end

-- Counted, or one the view must not hold: Presence judges it either way.
local function presence_judged(o)
    return has_presence(o) or routines.has(o, routines.ABSENCE)
end

local function expected_has_ocr(nodes)
    return object_tree.any(nodes, function(o)
        for _, v in ipairs(o.ocr_values or {}) do
            if text.non_empty(v) then
                return true
            end
        end
        return false
    end)
end

local function detections_as_presence(dets)
    local out = {}
    for _, d in ipairs(dets or {}) do
        local kind = d.kind
        if type(kind) ~= "string" or kind == "" then
            kind = "yolo"
        end
        out[#out + 1] = {
            label = d.label,
            confidence = d.confidence,
            x = d.x,
            y = d.y,
            width = d.width,
            height = d.height,
            kind = kind,
            misses = 0,
            matched_label = d.matched_label,
            class_id = d.class_id,
            vision_model_id = d.vision_model_id,
        }
    end
    return out
end

local function filter_extras(result, keep)
    local kept = {}
    for _, d in ipairs(result.extra_detections or {}) do
        if keep(d) then
            kept[#kept + 1] = d
        end
    end
    result.extra_detections = kept
    result.extra = #kept
end

local function scored_class_keys(expected, catalog)
    local keys = object_tree.class_keys(expected)
    for k in pairs(object_tree.class_keys(catalog)) do
        keys[k] = true
    end
    return keys
end

local function keep_profile_surplus_extra(label, matched_label, profile)
    if profile[class_match.key(label)] then
        return true
    end
    return type(matched_label) == "string" and profile[class_match.key(matched_label)] == true
end

local function strip_unlinked_presence_extras(result, expected, catalog)
    local profile = scored_class_keys(expected, catalog)
    filter_extras(result, function(d)
        return d.absent or keep_profile_surplus_extra(d.label, d.matched_label, profile)
    end)
end

local function strip_unlinked_spatial_extras(result, expected, catalog)
    local profile = scored_class_keys(expected, catalog)
    filter_extras(result, function(d)
        return keep_profile_surplus_extra(d.label, nil, profile)
    end)
end

local function strip_tip_class_extras(result, tip_labels)
    filter_extras(result, function(d)
        return not tip_labels[class_match.key(d.label)]
    end)
end

local function strip_spatial_class_extras(result, spatial_tree)
    strip_tip_class_extras(result, object_tree.class_keys(spatial_tree, has_spatial))
end

local function strip_ocr_presence_extras(result)
    filter_extras(result, function(d)
        return d.absent or not text.is_ocr(d.kind)
    end)
end

local function fold_value(s)
    local r = normalisator({ value = s })
    if type(r) == "table" and type(r.value) == "string" then
        return r.value
    end
    return s
end

local function presence_only_labels(expected)
    local labels = {}
    local function insert(raw)
        if type(raw) ~= "string" then
            return
        end
        local trimmed = text.trim(raw)
        if trimmed == "" then
            return
        end
        labels[trimmed] = true
        local folded = fold_value(trimmed)
        if type(folded) == "string" and folded ~= "" then
            labels[folded] = true
        end
    end
    object_tree.walk(expected, function(o)
        if presence_judged(o) and not has_spatial(o) then
            for _, c in ipairs(o.yolo_classes or {}) do
                insert(c)
            end
            for _, v in ipairs(o.ocr_values or {}) do
                insert(v)
            end
        end
    end)
    return labels
end

local function strip_presence_only_spatial_extras(result, expected)
    local labels = presence_only_labels(expected)
    filter_extras(result, function(d)
        if text.is_ocr(d.kind) or labels[d.label] then
            return false
        end
        local folded = fold_value(d.label)
        return not (type(folded) == "string" and folded ~= "" and labels[folded])
    end)
end

local function recount_spatial(result)
    local objects, extras = result.objects or {}, result.extra_detections or {}
    for k, v in pairs(spatial.envelope(objects, extras)) do
        result[k] = v
    end
end

local function strip_settled_anchor_spatial(result)
    local kept = {}
    for _, o in ipairs(result.objects or {}) do
        if not o.is_anchor then
            kept[#kept + 1] = o
        end
    end
    result.objects = kept
    recount_spatial(result)
end
