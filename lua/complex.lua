-- Complex components: a group's wrapper passes only while every member
-- placement this tick scored matches. `member_ids` on the expected wrapper
-- come from `kit.lua`. Whether a complex tip anchors is `wrapper.lua`'s:
-- it binds only a box holding each of its parts.

local function status_of(objects, id)
    for _, o in ipairs(objects or {}) do
        if tostring(o.id or "") == tostring(id) then
            return o.status
        end
    end
end

local function is_matched(status)
    return status == "matched"
end

local function members_matched(o, presence, spatial)
    for _, id in ipairs(type(o.member_ids) == "table" and o.member_ids or {}) do
        local p, s = status_of(presence, id), status_of(spatial, id)
        if p ~= nil and not is_matched(p) then
            return false
        end
        if s ~= nil and not is_matched(s) then
            return false
        end
    end
    return true
end

local function demote_list(list, id)
    if type(list) ~= "table" then
        return list
    end
    local copy = {}
    for i, row in ipairs(list) do
        if tostring(row.id or "") == tostring(id) and is_matched(row.status) then
            local r = {}
            for k, v in pairs(row) do
                r[k] = v
            end
            r.status = "missing"
            r.matched_label, r.matched_confidence = nil, nil
            copy[i] = r
        else
            copy[i] = row
        end
    end
    return copy
end

local function recount(result)
    if type(result) ~= "table" or type(result.objects) ~= "table" then
        return result
    end
    local matched = 0
    for _, o in ipairs(result.objects) do
        if is_matched(o.status) then
            matched = matched + 1
        end
    end
    result.matched, result.total = matched, #result.objects
    return result
end

local function walk_demote(objects, presence, spatial)
    for _, o in ipairs(objects or {}) do
        local members = type(o.member_ids) == "table" and o.member_ids or {}
        if #members > 0 and not members_matched(o, presence and presence.objects, spatial and spatial.objects) then
            if presence then
                presence.objects = demote_list(presence.objects, o.id)
            end
            if spatial then
                spatial.objects = demote_list(spatial.objects, o.id)
            end
        end
        walk_demote(o.children, presence, spatial)
    end
end

local complex = {}

function complex.demote(expected, presence, spatial)
    walk_demote(expected, presence, spatial)
    return recount(presence), recount(spatial)
end

return complex
