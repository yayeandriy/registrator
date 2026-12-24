-- How a recording device's detections agree with the desktop model's, frame
-- by frame, over one detection log.
--
--   compare.detections { frames = { { ios = { Box }, desktop = { Box } } } }
--     -> { frames = { { matched, mean_iou } }, ios_detections,
--          desktop_detections, matched_pairs, match_rate, mean_matched_iou }
--   Box = { label, confidence, x, y, width, height }
--
-- The most confident device box goes first (ties by input order) and takes
-- the unused desktop box of its label (ASCII case ignored) it overlaps most,
-- at an IoU of `MATCH_IOU` or more. `match_rate` is the pairs over whichever
-- side found more; means are 0 without a pair.
--
-- Needs `tables` and `boxes`.

local log_compare = {}

local MATCH_IOU = 0.5

local function matched_ious(ios, desktop)
    local ranked = tables.sorted(ios, function(a, b)
        return (a.confidence or 0) > (b.confidence or 0)
    end)
    local used, count, sum = {}, 0, 0
    for _, box in ipairs(ranked) do
        local label = tostring(box.label or ""):lower()
        local best, best_iou = nil, 0
        for i, other in ipairs(desktop) do
            if not used[i] and tostring(other.label or ""):lower() == label then
                local iou = boxes.iou(box, other)
                if iou >= MATCH_IOU and iou > best_iou then
                    best, best_iou = i, iou
                end
            end
        end
        if best then
            used[best] = true
            count, sum = count + 1, sum + best_iou
        end
    end
    return count, sum
end

function log_compare.detections(input)
    local frames, ios, desktop, pairs_found, iou_sum = {}, 0, 0, 0, 0
    for i, frame in ipairs(input.frames or {}) do
        local own, other = frame.ios or {}, frame.desktop or {}
        local matched, sum = matched_ious(own, other)
        frames[i] = { matched = matched, mean_iou = matched > 0 and sum / matched or 0 }
        ios, desktop = ios + #own, desktop + #other
        pairs_found, iou_sum = pairs_found + matched, iou_sum + sum
    end
    return {
        frames = frames,
        ios_detections = ios,
        desktop_detections = desktop,
        matched_pairs = pairs_found,
        match_rate = pairs_found / math.max(ios, desktop, 1),
        mean_matched_iou = pairs_found > 0 and iou_sum / pairs_found or 0,
    }
end

return log_compare
