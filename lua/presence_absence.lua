-- Presence absence: a part the view must not hold, a placement whose
-- routines carry `absence_validate` (a Presence count of 0).
--
--   presence_absence.is_absent(o) -> bool
--   presence_absence.judge(parts, detections, ocr_detections, claimed, claimed_ocr)
--     -> rows, extras, yolo
--
-- Judged after every expected part has claimed its detections, on what is
-- left, so a box another part counts is not held against it. A part with no
-- box of any of its classes (with a YOLO model) and no read of any of its
-- texts is one `matched` row. Otherwise it has no row: each such box stays
-- unclaimed for the caller to list as an extra, and each such read comes
-- back in `extras` (`absent = true`, so no strip drops it), which fails the
-- view. `yolo` is true once a part was judged by its classes, so the caller
-- lists unclaimed boxes as extras.
--
-- Needs `class_match`, `expected` and `presence_ocr`.

local presence_absence = {}

local ABSENCE = "absence_validate"

function presence_absence.is_absent(o)
    for _, r in ipairs(o.routines or {}) do
        if r == ABSENCE then
            return true
        end
    end
    return false
end

local function judged_by_classes(o)
    local model = o.vision_model_id
    if type(model) == "string" then
        model = expected.trim(model) ~= "" and model or nil
    end
    return model ~= nil and #(o.yolo_classes or {}) > 0
end

local function seen_box(o, detections, claimed)
    for _, class in ipairs(class_match.expected_list(o)) do
        for _, d in ipairs(detections) do
            if not claimed[d._idx] and not expected.is_ocr_kind(d.kind) and class_match.match(d, class) then
                return true
            end
        end
    end
    return false
end

local function seen_reads(o, ocr_detections, claimed_ocr)
    local reads = {}
    for _, needle in ipairs(o.ocr_values or {}) do
        if expected.normalize(needle) ~= "" then
            local hit = presence_ocr.find(ocr_detections, needle, nil, claimed_ocr)
            if hit then
                reads[#reads + 1] = {
                    label = hit.read or hit.label,
                    matched_label = needle,
                    confidence = hit.confidence,
                    x = hit.x,
                    y = hit.y,
                    width = hit.width,
                    height = hit.height,
                    kind = "ocr",
                    absent = true,
                }
            end
        end
    end
    return reads
end

local function clean_row(o, by_classes)
    return {
        id = o.id,
        yolo_classes = by_classes and o.yolo_classes or nil,
        ocr_values = (not by_classes) and o.ocr_values or nil,
        is_anchor = o.is_anchor,
        presence = false,
        status = "matched",
        match_kind = by_classes and "yolo" or "ocr",
    }
end

function presence_absence.judge(parts, detections, ocr_detections, claimed, claimed_ocr)
    local rows, extras, yolo = {}, {}, false
    for _, o in ipairs(parts) do
        local by_classes = judged_by_classes(o)
        local has_text = #(o.ocr_values or {}) > 0
        if by_classes or has_text then
            yolo = yolo or by_classes
            local boxed = by_classes and seen_box(o, detections, claimed)
            local reads = seen_reads(o, ocr_detections, claimed_ocr)
            if boxed or #reads > 0 then
                for _, read in ipairs(reads) do
                    extras[#extras + 1] = read
                end
            else
                rows[#rows + 1] = clean_row(o, by_classes)
            end
        end
    end
    return rows, extras, yolo
end

return presence_absence
