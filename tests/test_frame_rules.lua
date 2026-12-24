-- `frames.limits` and `frames.resolve` through the composed session host.

local script_dir = (arg[0]):match("(.*/)")
local t = dofile(script_dir .. "asserts.lua")
local h = dofile(script_dir .. "helpers.lua")
local host = dofile(script_dir .. "compose.lua").load("session")
local frames = h.module_caller(host, "frames")

local COUNTS = { "window", "miss_hold", "view_dwell", "next_view", "anchor_timeout" }

local function listed(counts)
    local out = {}
    for i, name in ipairs(COUNTS) do
        out[i] = string.format("%d", counts[name])
    end
    return table.concat(out, ",")
end

local function resolve(platform, chosen)
    local got = frames("resolve", { platform = platform, chosen = chosen })
    return listed(got.platform), listed(got.used)
end

local own, used = resolve({}, {})
t.eq(own, "12,12,12,12,12", "a platform that says nothing counts twelve")
t.eq(used, own, "and a run uses them")

own, used = resolve({ window = 40, miss_hold = 90 }, {})
t.eq(own, "30,60,30,30,60", "the platform's counts are held to their limits")

own = resolve({ window = 3 }, {})
t.eq(own, "3,12,8,8,12", "a dwell or a vote never runs under eight frames")

own, used = resolve({ window = 20, miss_hold = 6 }, { window = 9, miss_hold = 24, view_dwell = 16 })
t.eq(own, "20,6,9,9,24", "the other counts follow the window and miss hold in use")
t.eq(used, "9,24,16,9,24", "a chosen count wins")

own, used = resolve({}, { window = 99, next_view = 2 })
t.eq(used, "30,12,30,8,12", "a chosen count is held to its limits too")

t.eq(resolve({ miss_hold = 6, miss_seconds = 2.0 }, {}):match("^%d+,(%d+)"), "6", "frames win over old seconds")
t.eq(resolve({ miss_seconds = 2.0 }, {}):match("^%d+,(%d+)"), "24", "old seconds are phone frames")
t.eq(resolve({ miss_seconds = 0.625 }, {}):match("^%d+,(%d+)"), "8", "half a frame rounds up")
t.eq(resolve({ miss_seconds = -3 }, {}):match("^%d+,(%d+)"), "1", "and are held to the limits")
t.eq(resolve({ miss_seconds = 90 }, {}):match("^%d+,(%d+)"), "60", "at both ends")

local limits = frames("limits", {})
local ranges = {}
for i, name in ipairs(COUNTS) do
    ranges[i] = string.format("%d-%d", limits[name].min, limits[name].max)
end
t.eq(table.concat(ranges, ","), "3-30,1-60,8-60,8-60,1-60", "what each count accepts")

if not t.summary("frame_rules") then
    os.exit(1)
end
