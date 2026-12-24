-- Board-space zone membership for multi-anchor inspect: point and box in
-- polygon, the smallest zone each placement belongs to, the parts a tip's
-- zone keeps. `zone_hits(objects, zones)` lists, per placement, every usable
-- zone whose polygon holds its whole box.
--
-- Needs `tables` and `object_tree`.

local FRAME_SLACK = 0.02
local MIN_ZONE_POINTS = 3

local function hypot(dx, dy)
    return math.sqrt(dx * dx + dy * dy)
end

local function object_id(o)
    if type(o) ~= "table" then
        return tostring(o or "")
    end
    return tostring(o.id or o.object_id or "")
end

local function orient(ax, ay, bx, by, cx, cy)
    return (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
end

local function point_on_segment(ax, ay, bx, by, x, y)
    local abx, aby = bx - ax, by - ay
    local len2 = abx * abx + aby * aby
    if len2 < 1e-18 then
        return false
    end
    local dist = math.abs((x - ax) * aby - (y - ay) * abx) / math.sqrt(len2)
    if dist > 1e-6 then
        return false
    end
    local dot = (x - ax) * abx + (y - ay) * aby
    return dot >= -1e-6 and dot <= len2 + 1e-6
end

local function point_on_boundary(pts, x, y)
    local n = #pts
    for i = 1, n do
        local a, b = pts[i], pts[i % n + 1]
        local ax, ay = a.x or a[1], a.y or a[2]
        local bx, by = b.x or b[1], b.y or b[2]
        if hypot(bx - ax, by - ay) >= 1e-9 then
            if point_on_segment(ax, ay, bx, by, x, y) then
                return true
            end
        end
    end
    return false
end

local function point_in_zone(pts, x, y)
    if type(pts) ~= "table" or #pts < MIN_ZONE_POINTS then
        return false
    end
    if point_on_boundary(pts, x, y) then
        return true
    end
    local wn = 0
    local n = #pts
    local j = n
    for i = 1, n do
        local pi, pj = pts[i], pts[j]
        local xi, yi = pi.x or pi[1], pi.y or pi[2]
        local xj, yj = pj.x or pj[1], pj.y or pj[2]
        if hypot(xj - xi, yj - yi) < 1e-9 then
            j = i
        else
            if yj <= y then
                if yi > y and orient(xj, yj, xi, yi, x, y) > 0 then
                    wn = wn + 1
                end
            elseif yi <= y and orient(xj, yj, xi, yi, x, y) < 0 then
                wn = wn - 1
            end
            j = i
        end
    end
    return wn ~= 0
end

local function polygon_in_frame(pts)
    if type(pts) ~= "table" or #pts < 3 then
        return false
    end
    local function inside(x, y)
        return x >= -FRAME_SLACK and x <= 1.0 + FRAME_SLACK
            and y >= -FRAME_SLACK and y <= 1.0 + FRAME_SLACK
    end
    for _, p in ipairs(pts) do
        if not inside(p.x or p[1], p.y or p[2]) then
            return false
        end
    end
    local n = #pts
    for i = 1, n do
        local a, b = pts[i], pts[i % n + 1]
        local ax, ay = a.x or a[1], a.y or a[2]
        local bx, by = b.x or b[1], b.y or b[2]
        if not inside((ax + bx) * 0.5, (ay + by) * 0.5) then
            return false
        end
    end
    return true
end

local function polygon_area(pts)
    if type(pts) ~= "table" or #pts < 3 then
        return 0.0
    end
    local acc = 0.0
    local n = #pts
    for i = 1, n do
        local a, b = pts[i], pts[i % n + 1]
        acc = acc + (a.x or a[1]) * (b.y or b[2]) - (b.x or b[1]) * (a.y or a[2])
    end
    return math.abs(acc) * 0.5
end

local function oriented_corners(x, y, w, h, deg)
    local cx, cy = x + w * 0.5, y + h * 0.5
    local rad = math.rad(deg or 0)
    local s, c = math.sin(rad), math.cos(rad)
    local pts = { { x, y }, { x + w, y }, { x + w, y + h }, { x, y + h } }
    local out = {}
    for i, p in ipairs(pts) do
        local dx, dy = p[1] - cx, p[2] - cy
        out[i] = { x = cx + dx * c - dy * s, y = cy + dx * s + dy * c }
    end
    return out
end

local function box_inside_zone(zone_pts, b)
    if type(zone_pts) ~= "table" or #zone_pts < MIN_ZONE_POINTS then
        return false
    end
    local w, h = b.width or 0, b.height or 0
    if w <= 0 or h <= 0 then
        return false
    end
    local x, y, rot = b.x or 0, b.y or 0, b.rotation or 0
    local corners = oriented_corners(x, y, w, h, rot)
    if not point_in_zone(zone_pts, x + w * 0.5, y + h * 0.5) then
        return false
    end
    for _, p in ipairs(corners) do
        if not point_in_zone(zone_pts, p.x, p.y) then
            return false
        end
    end
    for i = 1, 4 do
        local a, bpt = corners[i], corners[i % 4 + 1]
        if not point_in_zone(zone_pts, (a.x + bpt.x) * 0.5, (a.y + bpt.y) * 0.5) then
            return false
        end
    end
    return true
end

local function flatten_abs(objects)
    local out = {}
    object_tree.walk(objects, function(o, x, y)
        local b = o.boundary or {}
        out[#out + 1] = {
            id = object_id(o),
            x = x,
            y = y,
            width = b.width or 0,
            height = b.height or 0,
            rotation = o.rotation or 0,
        }
    end)
    return out
end

local function usable_zones(zones)
    local out = {}
    for _, z in ipairs(zones or {}) do
        local pts = z.points or {}
        local id = tostring(z.object_id or "")
        if #pts >= MIN_ZONE_POINTS and id:match("%S") then
            out[#out + 1] = z
        end
    end
    return out
end

-- The usable zones whose tip is one of `tree`'s placements: a zone of
-- another view's tip has nothing to filter here.
local function zones_on(zones, tree)
    local ids = {}
    for _, b in ipairs(flatten_abs(tree)) do
        ids[tostring(b.id or "")] = true
    end
    local out = {}
    for _, z in ipairs(usable_zones(zones)) do
        if ids[tostring(z.object_id)] then
            out[#out + 1] = z
        end
    end
    return out
end

-- Detections whose centre lies in one of `regions` (frame polygons).
local function inside_regions(regions, dets)
    local out = {}
    for _, d in ipairs(dets or {}) do
        local x = (d.x or 0) + (d.width or 0) * 0.5
        local y = (d.y or 0) + (d.height or 0) * 0.5
        for _, region in ipairs(regions or {}) do
            if point_in_zone(region, x, y) then
                out[#out + 1] = d
                break
            end
        end
    end
    return out
end

-- Per zone, its tip then the other placements it holds, each in the
-- smallest zone holding its whole box, in placement order.
local function zone_member_ids(boxes, zones)
    local lists, tips = {}, {}
    for i, z in ipairs(zones or {}) do
        lists[i] = { tostring(z.object_id or "") }
        tips[lists[i][1]] = true
    end
    for _, b in ipairs(boxes or {}) do
        local id = tostring(b.id or "")
        if not tips[id] then
            local best_i, best_a = nil, nil
            for i, z in ipairs(zones or {}) do
                if box_inside_zone(z.points, b) then
                    local area = polygon_area(z.points)
                    if best_i == nil or area < best_a then
                        best_i, best_a = i, area
                    end
                end
            end
            if best_i then
                lists[best_i][#lists[best_i] + 1] = id
            end
        end
    end
    return lists
end

-- Per placement, every usable zone whose polygon holds its whole box (a
-- box may sit in several). Placements in no zone are left out.
local function zone_hits(objects, zones)
    local usable = usable_zones(zones)
    local out = {}
    for _, b in ipairs(flatten_abs(objects)) do
        local ids = {}
        for _, z in ipairs(usable) do
            if box_inside_zone(z.points, b) then
                ids[#ids + 1] = tostring(z.object_id)
            end
        end
        if #ids > 0 then
            out[#out + 1] = { id = b.id, zones = ids }
        end
    end
    return out
end

local function keep_has(keep, id)
    if type(keep) ~= "table" then
        return false
    end
    if keep[id] == true then
        return true
    end
    for _, v in ipairs(keep) do
        if tostring(v) == id then
            return true
        end
    end
    return false
end

-- The placements `keep` lists (a list or a set of ids); a kept part of a
-- dropped one keeps its place on the board.
local function filter_keep(objects, keep)
    return object_tree.keep(objects, function(o)
        return keep_has(keep, object_id(o))
    end)
end

return {
    point_in_zone = point_in_zone,
    polygon_in_frame = polygon_in_frame,
    polygon_area = polygon_area,
    box_inside_zone = box_inside_zone,
    flatten_abs = flatten_abs,
    usable_zones = usable_zones,
    zones_on = zones_on,
    inside_regions = inside_regions,
    zone_member_ids = zone_member_ids,
    zone_hits = zone_hits,
    filter_keep = filter_keep,
}
