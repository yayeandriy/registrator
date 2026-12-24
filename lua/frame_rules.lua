-- How many frames a run counts: the platform's settings, the operator's
-- chosen counts, and the limits each is held to.
--
--   frames.limits {} -> { <count> = { min, max } }
--   frames.resolve { platform = { window?, miss_hold?, miss_seconds? },
--                    chosen = { <count>? } }
--     -> { platform = { <count> = n }, used = { <count> = n } }
--
-- Counts: window, miss_hold, view_dwell, next_view, anchor_timeout.
-- The platform sends a window and a miss hold; `miss_seconds` is a miss hold
-- saved in seconds, at 12 phone frames a second, read while `miss_hold` is
-- unsaved. view_dwell and next_view follow the window in use, anchor_timeout
-- the miss hold in use. A chosen count wins over the platform's, and every
-- count is held to its limits.
--
-- Needs `session`.

local frame_rules = {}

local PHONE_FPS = 12
local DEFAULT_WINDOW = 12
local DEFAULT_MISS_HOLD = 12

local LIMITS = {
    window = { min = 3, max = 30 },
    miss_hold = { min = 1, max = 60 },
    view_dwell = { min = session.MIN_WINDOW_FRAMES, max = 60 },
    next_view = { min = session.MIN_WINDOW_FRAMES, max = 60 },
    anchor_timeout = { min = 1, max = 60 },
}

local function held(count, frames)
    local limit = LIMITS[count]
    return math.floor(math.max(limit.min, math.min(limit.max, frames)))
end

local function saved_miss_hold(platform)
    if platform.miss_hold ~= nil then
        return platform.miss_hold
    end
    if platform.miss_seconds ~= nil then
        return math.floor(platform.miss_seconds * PHONE_FPS + 0.5)
    end
    return DEFAULT_MISS_HOLD
end

function frame_rules.limits()
    return LIMITS
end

function frame_rules.resolve(input)
    local platform, chosen = input.platform or {}, input.chosen or {}
    local own, used = {}, {}
    local function use(count, frames)
        own[count] = held(count, frames)
        used[count] = chosen[count] and held(count, chosen[count]) or own[count]
    end
    use("window", platform.window or DEFAULT_WINDOW)
    use("miss_hold", saved_miss_hold(platform))
    use("view_dwell", used.window)
    use("next_view", used.window)
    use("anchor_timeout", used.miss_hold)
    return { platform = own, used = used }
end

return frame_rules
