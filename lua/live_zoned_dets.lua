-- Which frame detections a zone and its tip take. Concatenated after live_window.lua.

local function zone_candidates(tip, detections, tip_labels, keep_fn)
    local out = { tip }
    for _, det in ipairs(detections or {}) do
        local key = tostring(det.label or ""):gsub("^%s+", ""):gsub("%s+$", ""):lower()
        if not tip_labels[key] and not is_ocr_kind(det.kind) then
            if keep_fn((det.x or 0) + (det.width or 0) * 0.5, (det.y or 0) + (det.height or 0) * 0.5) then
                out[#out + 1] = det
            end
        end
    end
    return out
end

-- The reads whose centre `keep_fn` accepts. Registration never sees them
-- (a text carries no class to line a board up by); scoring does.
local function zone_reads(detections, keep_fn)
    local out = {}
    for _, det in ipairs(detections or {}) do
        if is_ocr_kind(det.kind) and keep_fn((det.x or 0) + (det.width or 0) * 0.5, (det.y or 0) + (det.height or 0) * 0.5) then
            out[#out + 1] = det
        end
    end
    return out
end

local function tagged(class_id)
    local tag = wrapper.part_class("")
    return tostring(class_id or ""):sub(1, #tag) == tag
end

-- The class a wrapped tip's box is tagged with (`wrapper.lua`), if any.
local function tip_tag(tip_tree)
    for _, ref in ipairs(tip_tree[1] and tip_tree[1].yolo_class_refs or {}) do
        if tagged(ref.class_id) then
            return tostring(ref.class_id)
        end
    end
    return nil
end

-- A wrapped tip takes only the box tagged for it, which a complex tip's box
-- gets only while it holds every part; a plain tip, an untagged box.
local function take_tip_detection(detections, labels, claimed, tag)
    for index, det in ipairs(detections or {}) do
        if not claimed[index] then
            local key = tostring(det.label or ""):gsub("^%s+", ""):gsub("%s+$", ""):lower()
            local own = tag and tostring(det.class_id or "") == tag or (tag == nil and not tagged(det.class_id))
            if labels[key] and own then
                claimed[index] = true
                return det
            end
        end
    end
    return nil
end

local function as_id_set(list)
    local set = {}
    if type(list) ~= "table" then
        return set
    end
    for _, id in ipairs(list) do
        set[tostring(id)] = true
    end
    for k, v in pairs(list) do
        if v == true and type(k) == "string" then
            set[k] = true
        end
    end
    return set
end
