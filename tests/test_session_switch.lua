-- Exercises `session_switch.lua` through the composed session host.

local script_dir = (arg[0]):match("(.*/)")
local lua_dir = script_dir .. "../lua/"
local t = dofile(script_dir .. "asserts.lua")
local json = dofile(lua_dir .. "json.lua")

local host = dofile(script_dir .. "compose.lua").load("session")

local expected = {
    { id = "board", yolo_class_refs = { { label = "board", class_id = "c-board", vision_model_id = "m" } },
      children = { { id = "pin", yolo_class_refs = { { label = "pin", class_id = "c-pin", vision_model_id = "m" } } } } },
}
local needles = { "26050D" }
local pin = { kind = "yolo", label = "pin", class_id = "c-pin", vision_model_id = "m" }
local cup = { kind = "yolo", label = "cup", class_id = "c-cup", vision_model_id = "m" }
local text = { kind = "ocr", label = "26050D" }
local noise = { kind = "ocr", label = "EXIT" }

local function wait(args)
    args.expected, args.needles = expected, needles
    args.delay = args.delay or 2
    return json.decode(host(json.encode({ module = "session", op = "switch_wait", args = args })))
end

local off = wait({ delay = 0, t = 9, running = true, reads = {} })
t.eq(off.stop, false, "no delay never stops")
t.eq(off.due, false, "no delay never starts")

local before = wait({ t = 1, running = true, reads = {} })
t.eq(before.stop, false, "a run waits for the part before it can go clear")
local later = wait({ t = 9, running = true, reads = { cup, noise }, state = before.state })
t.eq(later.progress, 0, "what the inspection does not look for is no part")
t.eq(later.stop, false, "background never stops a run that saw no part")

local seen = wait({ t = 10, running = true, reads = { pin }, state = later.state })
t.eq(seen.progress, 0, "an expected class holds the run")
local child = wait({ t = 10.5, running = true, reads = { text }, state = seen.state })
t.eq(child.progress, 0, "an expected text holds the run")
local empty = wait({ t = 11, running = true, reads = { cup }, state = child.state })
t.eq(empty.stop, false, "the clear wait starts")
local half = wait({ t = 12, running = true, reads = {}, state = empty.state })
t.eq(half.progress, 0.5, "the clear wait shows how far it got")
local back = wait({ t = 12.5, running = true, reads = { pin }, state = half.state })
t.eq(back.progress, 0, "the part back starts the clear wait over")
local gone = wait({ t = 13, running = true, reads = {}, state = back.state })
local stop = wait({ t = 15, running = true, reads = {}, state = gone.state })
t.eq(stop.stop, true, "clear for the delay stops the run")
t.eq(stop.clear, true, "the camera is clear")
t.eq(stop.due, false, "the next run does not start on the timer")

local idle = wait({ t = 40, running = false, reads = { cup }, state = stop.state })
t.eq(idle.due, false, "background does not start the next run")
t.eq(idle.stop, false, "a stopped run is not stopped again")
local next = wait({ t = 41, running = false, reads = { pin }, state = idle.state })
t.eq(next.due, true, "the next run starts once a part is in view")

local finished = wait({ t = 5, running = false, reads = { pin }, state = { seen = true } })
t.eq(finished.due, false, "a part still in view after the run does not start the next")
local left = wait({ t = 6, running = false, reads = {}, state = finished.state })
local cleared = wait({ t = 8, running = false, reads = {}, state = left.state })
t.eq(cleared.clear, true, "a finished run's part leaving clears the camera")
t.eq(cleared.stop, false, "a finished run is not stopped")
t.eq(wait({ t = 9, running = false, reads = { text }, state = cleared.state }).due, true,
    "then the next part starts the next run")

if not t.summary("session_switch") then
    os.exit(1)
end
