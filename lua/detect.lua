-- Detector boxes from several models on one frame: one physical object
-- keeps one box.
--
-- op "collapse":
--   in:  { boxes = [{ x, y, width, height, confidence, kind?, corners? }],
--          iou = 0.45 }
--        One coordinate space for every box; `x`, `y` is the top-left
--        corner. `corners` (four `{ x, y }`) replaces the box by its
--        axis-aligned bounds.
--   out: { keep = [bool] }, aligned with `boxes`.
--
-- Highest confidence first. A box is dropped when its IoU with a box
-- already kept exceeds `iou`, whatever the two classes, unless it is the
-- smaller nested one: under half the kept box's area with its centre
-- inside it (a screw on a plate). Text boxes (`kind` "ocr" or "ocr:…")
-- are always kept and never drop another box.
--
-- op "class_ids":
--   in:  { catalog = [{ label, vision_model_id }],
--          detections = [{ label, vision_model_id }] }
--   out: { index = [n] }, aligned with `detections`: the 1-based position
--        of the first catalog class on the same model with the same
--        label key (`class_match.key`: case, outer space and
--        space-vs-underscore ignored), 0 when none.

-- Needs `text`, `boxes` and `class_match`.

local detect = {}

local function bounds(box)
    return boxes.quad_bounds(box.corners) or {
        x = box.x or 0,
        y = box.y or 0,
        width = math.max(box.width or 0, 0),
        height = math.max(box.height or 0, 0),
    }
end

local function nested_smaller(parent, child)
    local pa, ca = parent.width * parent.height, child.width * child.height
    if pa <= 0 or ca <= 0 or ca >= pa * 0.5 then
        return false
    end
    local cx, cy = child.x + child.width / 2, child.y + child.height / 2
    return cx >= parent.x and cx <= parent.x + parent.width
        and cy >= parent.y and cy <= parent.y + parent.height
end

function detect.collapse(input)
    local threshold = tonumber(input.iou) or 0.45
    local keep, candidates = {}, {}
    for i, box in ipairs(input.boxes or {}) do
        keep[i] = text.is_ocr(box.kind)
        if not keep[i] then
            local b = bounds(box)
            b.i, b.confidence = i, box.confidence
            candidates[#candidates + 1] = b
        end
    end
    local kept = boxes.nms(candidates, function(k, b)
        return boxes.iou(k, b) > threshold and not nested_smaller(k, b)
    end)
    for _, b in ipairs(kept) do
        keep[b.i] = true
    end
    return { keep = keep }
end

local function catalog_ref(c)
    return { label = c.label, vision_model_id = c.vision_model_id }
end

function detect.class_ids(input)
    local by_key = {}
    for j, c in ipairs(input.catalog or {}) do
        local key = class_match.key(catalog_ref(c))
        if by_key[key] == nil then
            by_key[key] = j
        end
    end
    local index = {}
    for i, d in ipairs(input.detections or {}) do
        index[i] = by_key[class_match.key(catalog_ref(d))] or 0
    end
    return { index = index }
end

return detect
