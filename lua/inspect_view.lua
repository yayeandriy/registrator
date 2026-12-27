-- Live inspect: settle which ProfileView to score, then scope placements.
--
-- Identity is class_id, else (model, label), else the `class_match.key` label.
-- Needs `text`, `tables`, `routines`, `class_match` and `object_tree`
-- (bundle `inspect_view`).
--
-- Input: { op, objects, detections, latched, completed, kind, class_id,
--          vision_model_id, view_class_ids, view_models, catalog }
-- ops: settle | scope | filter_detections | collect_anchors
-- `scope` also takes `picture` (the latest detections alone) and answers
-- `picture_view_id`.

local NIL_ID = "00000000-0000-0000-0000-000000000000"

local function is_nil_id(id)
    if id == nil then
        return true
    end
    local s = tostring(id)
    return s == "" or s == NIL_ID
end

local function normalize_class(label)
    return class_match.key(tostring(label or ""))
end

local function class_identity(class_id, model_id, label)
    if not is_nil_id(class_id) then
        return "c:" .. tostring(class_id)
    end
    local lab = normalize_class(label)
    if not is_nil_id(model_id) then
        return "m:" .. tostring(model_id) .. ":" .. lab
    end
    return lab
end

local function ref_identity(r)
    return class_identity(r.class_id, r.vision_model_id, r.label)
end

local function object_class_keys(object)
    local refs = object.yolo_class_refs
    if type(refs) == "table" and #refs > 0 then
        local keys = {}
        for _, r in ipairs(refs) do
            local k = ref_identity(r)
            if k ~= "" then
                keys[#keys + 1] = k
            end
        end
        return keys
    end
    local keys = {}
    for _, c in ipairs(object.yolo_classes or {}) do
        local k = normalize_class(c)
        if k ~= "" then
            keys[#keys + 1] = k
        end
    end
    return keys
end

local function anchor_class_keys(object)
    local keys = object_class_keys(object)
    local have = {}
    for _, k in ipairs(keys) do
        have[k] = true
    end
    local function push(raw)
        local key = normalize_class(raw)
        if key ~= "" and not have[key] then
            have[key] = true
            keys[#keys + 1] = key
        end
    end
    for _, label in ipairs(object.yolo_classes or {}) do
        push(label)
    end
    for _, r in ipairs(object.yolo_class_refs or {}) do
        push(r.label)
    end
    return keys
end

local function presence_only(o)
    return routines.has(o, routines.PRESENCE) and not routines.has(o, routines.SPATIAL)
end

-- The placements that tell views apart: each view's anchors, or every
-- placement of a view with no anchor whose placements are all Presence. A
-- part the view must not hold neither tells it apart nor stops the others.
local function view_tips(objects)
    local open, all = {}, {}
    object_tree.walk(objects, function(o)
        local vid = tostring(o.profile_view_id or NIL_ID)
        if not routines.has(o, routines.ABSENCE) then
            all[#all + 1] = o
            open[vid] = open[vid] ~= false and not o.is_anchor and presence_only(o)
        end
    end)
    local tips = {}
    for _, o in ipairs(all) do
        if o.is_anchor or (not is_nil_id(o.profile_view_id) and open[tostring(o.profile_view_id)]) then
            tips[#tips + 1] = o
        end
    end
    return tips
end

local function completed_set(list)
    local set = {}
    for _, id in ipairs(list or {}) do
        set[tostring(id)] = true
    end
    return set
end

local function collect_anchors_excluding(objects, completed)
    local done, out = completed_set(completed), {}
    for _, object in ipairs(view_tips(objects)) do
        if not done[tostring(object.profile_view_id or NIL_ID)] then
            out[#out + 1] = tables.copy(object, { children = {} })
        end
    end
    return out
end

-- The view ids in placement order, and as a set.
local function placement_view_ids(objects)
    local ids, list = {}, {}
    object_tree.walk(objects, function(o)
        local id = tostring(o.profile_view_id or "")
        if not is_nil_id(o.profile_view_id) and not ids[id] then
            ids[id] = true
            list[#list + 1] = id
        end
    end)
    return list, ids
end

local function completed_tip_keys(tips, completed, keys)
    for _, object in ipairs(tips) do
        if completed[tostring(object.profile_view_id or "")] then
            for _, k in ipairs(anchor_class_keys(object)) do
                keys[k] = true
            end
        end
    end
end

local function pick_scored_view(scores, latched)
    local best_id, best_score, ties = nil, nil, 0
    for id, score in pairs(scores) do
        if best_score == nil or score > best_score + 1e-9 then
            best_id, best_score, ties = id, score, 1
        elseif math.abs(score - best_score) < 1e-9 then
            ties = ties + 1
        end
    end
    if ties > 1 then
        if latched and scores[latched] then
            return latched
        end
        return nil
    end
    return best_id
end

local function contains(list, value)
    for _, v in ipairs(list) do
        if v == value then
            return true
        end
    end
    return false
end

local function tip_view_scores(tips, hits, completed, processed, identity_scores, label_scores)
    for _, object in ipairs(tips) do
        local vid = tostring(object.profile_view_id or NIL_ID)
        if not is_nil_id(object.profile_view_id) and not completed[vid] then
            local keys = {}
            for _, key in ipairs(anchor_class_keys(object)) do
                if not processed[key] then
                    keys[#keys + 1] = key
                end
            end
            for _, hit in ipairs(hits or {}) do
                local identity = class_identity(hit.class_id, hit.vision_model_id, hit.label)
                local label = normalize_class(hit.label)
                local conf = math.max(tonumber(hit.confidence) or 0, 0.01)
                if identity ~= "" and contains(keys, identity) then
                    identity_scores[vid] = (identity_scores[vid] or 0) + conf
                elseif label ~= "" and contains(keys, label) then
                    label_scores[vid] = (label_scores[vid] or 0) + conf
                end
            end
        end
    end
end

local function settle(objects, detections, latched, completed_list)
    local list, idset = placement_view_ids(objects)
    if #list <= 1 then
        return list[1] or latched
    end
    local completed = completed_set(completed_list)
    if latched and completed[tostring(latched)] then
        latched = nil
    end
    local tips, processed = view_tips(objects), {}
    completed_tip_keys(tips, completed, processed)
    local identity_scores, label_scores = {}, {}
    tip_view_scores(tips, detections, completed, processed, identity_scores, label_scores)
    return pick_scored_view(identity_scores, latched)
        or pick_scored_view(label_scores, latched)
        or (latched and idset[tostring(latched)] and latched or nil)
end

-- The view this picture alone shows: the latched one while any of its tips
-- is on it, whatever else is; else as `settle` reads it.
local function on_picture(objects, detections, latched, completed_list)
    if latched then
        local identity_scores, label_scores = {}, {}
        tip_view_scores(view_tips(objects), detections, {}, {}, identity_scores, label_scores)
        if identity_scores[tostring(latched)] or label_scores[tostring(latched)] then
            return latched
        end
    end
    return settle(objects, detections, latched, completed_list)
end

local function filter_view(objects, vid)
    local out = {}
    for _, o in ipairs(objects or {}) do
        if tostring(o.profile_view_id or NIL_ID) == tostring(vid) then
            out[#out + 1] = o
        end
    end
    return out
end

local function scope(objects, detections, latched, completed_list)
    local list = placement_view_ids(objects)
    if #list == 0 then
        return { objects = objects, awaiting_view = false }
    end
    if #list == 1 then
        return { objects = filter_view(objects, list[1]), view_id = list[1], awaiting_view = false }
    end
    local completed = completed_set(completed_list)
    local id = settle(objects, detections, latched, completed_list)
    if id and not is_nil_id(id) and not completed[tostring(id)] then
        return { objects = filter_view(objects, id), view_id = id, awaiting_view = false }
    end
    return { objects = collect_anchors_excluding(objects, completed_list), awaiting_view = true }
end

local function id_set(list)
    local set, any = {}, false
    for _, id in ipairs(list or {}) do
        if not is_nil_id(id) then
            set[tostring(id)], any = true, true
        end
    end
    return set, any
end

-- YOLO from another model or class is noise once the view has refs. OCR stays.
local function keeper(view_class_ids, view_models)
    local classes, has_classes = id_set(view_class_ids)
    local models, has_models = id_set(view_models)
    return function(kind, class_id, vision_model_id)
        if not has_classes and not has_models then
            return true
        end
        if text.is_ocr(kind) then
            return true
        end
        if not is_nil_id(class_id) and has_classes then
            return classes[tostring(class_id)] == true
        end
        return not is_nil_id(vision_model_id) and models[tostring(vision_model_id)] == true
    end
end

local function walk_model_ids(objects, ids)
    object_tree.walk(objects, function(o)
        for _, r in ipairs(o.yolo_class_refs or {}) do
            if not is_nil_id(r.vision_model_id) then
                ids[#ids + 1] = tostring(r.vision_model_id)
            end
        end
        if not is_nil_id(o.vision_model_id) then
            ids[#ids + 1] = tostring(o.vision_model_id)
        end
    end)
    return ids
end

local function walk_class_ids(objects, ids)
    object_tree.walk(objects, function(o)
        for _, r in ipairs(o.yolo_class_refs or {}) do
            if not is_nil_id(r.class_id) then
                ids[#ids + 1] = tostring(r.class_id)
            end
        end
    end)
    return ids
end

-- A catalog class by `class_match` identity: class id, else model and label,
-- so another model's class of the same name stays out; a bare label matches
-- any model's.
local function in_catalog(catalog, d)
    for _, ref in ipairs(catalog or {}) do
        if class_match.similar(d, ref) then
            return true
        end
    end
    return false
end

-- One verdict per detection, in order. A catalog class stays even when the
-- view does not place it, so the run can fail it as an extra.
local function filter_detections(input)
    local class_ids, model_ids = input.view_class_ids, input.view_models
    if class_ids == nil and model_ids == nil then
        class_ids, model_ids = walk_class_ids(input.objects, {}), walk_model_ids(input.objects, {})
    end
    local keep_fn = keeper(class_ids, model_ids)
    local keep = {}
    for i, d in ipairs(input.detections or {}) do
        keep[i] = keep_fn(d.kind, d.class_id, d.vision_model_id) or in_catalog(input.catalog, d)
    end
    return { keep = keep }
end

local function inspect_view(input)
    input = input or {}
    local op = input.op or "scope"
    local objects = input.objects or {}
    if op == "settle" then
        return { view_id = settle(objects, input.detections, input.latched, input.completed) }
    elseif op == "filter_detections" then
        return filter_detections(input)
    elseif op == "collect_anchors" then
        return { objects = collect_anchors_excluding(objects, input.completed) }
    end
    local out = scope(objects, input.detections, input.latched, input.completed)
    if input.picture then
        out.picture_view_id = on_picture(objects, input.picture, input.latched, input.completed)
    end
    return out
end

return inspect_view
