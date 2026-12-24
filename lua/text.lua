-- String cleanup and detection kinds shared by every module.
--
-- trim(s)      — whitespace off both ends; a number is its digits, any
--                other non-string (nil, a JSON null) is ""
-- lower(s)     — trimmed and lower-cased
-- non_empty(s) — a string holding something besides whitespace
-- first(list)  — the first entry that is non-empty once trimmed, or nil
-- is_ocr(kind) — a text read: "ocr" or "ocr:<group>", any case

local text = {}

function text.trim(s)
    if type(s) == "number" then
        return tostring(s)
    end
    if type(s) ~= "string" then
        return ""
    end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

function text.lower(s)
    return text.trim(s):lower()
end

function text.non_empty(s)
    return type(s) == "string" and text.trim(s) ~= ""
end

function text.first(list)
    for _, s in ipairs(list or {}) do
        local t = text.trim(s)
        if t ~= "" then
            return t
        end
    end
    return nil
end

function text.is_ocr(kind)
    if type(kind) ~= "string" then
        return false
    end
    kind = kind:lower()
    return kind == "ocr" or kind:sub(1, 4) == "ocr:"
end

return text
