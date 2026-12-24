-- `compare.detections` through the composed session host.

local script_dir = (arg[0]):match("(.*/)")
local t = dofile(script_dir .. "asserts.lua")
local h = dofile(script_dir .. "helpers.lua")
local host = dofile(script_dir .. "compose.lua").load("session")
local compare = h.module_caller(host, "compare")

local function box(label, confidence, x)
    return { label = label, confidence = confidence, x = x, y = 0.1, width = 0.2, height = 0.2 }
end

local function counts(got)
    return string.format("%d/%d/%d", got.matched_pairs, got.ios_detections, got.desktop_detections)
end

local got = compare("detections", {
    frames = {
        {
            ios = { box("cap", 0.5, 0.11), box("CAP", 0.9, 0.1), box("nut", 0.8, 0.5), box("dust", 0.4, 0.8) },
            desktop = { box("Cap", 0.7, 0.1), box("nut", 0.7, 0.9) },
        },
        { ios = {}, desktop = {} },
    },
})
t.eq(counts(got), "1/4/2", "one box per desktop box, label and overlap both needed")
t.eq(string.format("%d %.2f %d", got.frames[1].matched, got.frames[1].mean_iou, got.frames[2].matched),
    "1 1.00 0", "the most confident box takes it, on each frame apart")
t.eq(string.format("%.2f %.2f", got.match_rate, got.mean_matched_iou), "0.25 1.00",
    "the rate is over the side that found more")

got = compare("detections", { frames = { { ios = { box("cap", 1, 0.1) }, desktop = { box("cap", 1, 0.2) } } } })
t.eq(counts(got), "0/1/1", "an overlap under half is no match")

got = compare("detections", { frames = {} })
t.eq(string.format("%d %.2f %.2f", got.matched_pairs, got.match_rate, got.mean_matched_iou), "0 0.00 0.00",
    "nothing to compare")

if not t.summary("log_compare") then
    os.exit(1)
end
