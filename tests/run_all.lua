-- Runs every `test_*.lua` file in this directory and exits non-zero if
-- any of them failed — the one command this repo's CI (and anyone
-- checking out just this repo, with no Rust/Swift toolchain at all)
-- needs: `lua5.4 tests/run_all.lua`.

local script_dir = (arg[0]):match("(.*/)") or "./"
local suites = {
    "test_normalisator.lua",
    "test_matcher.lua",
    "test_registration.lua",
    "test_validation.lua",
    "test_ruller.lua",
    "test_layout.lua",
    "test_scene_turns.lua",
    "test_accumulator.lua",
    "test_presence_validator.lua",
    "test_presence_fields.lua",
    "test_presence_stamps.lua",
    "test_presence_catalog.lua",
    "test_presence_loose.lua",
    "test_presence_anywhere.lua",
    "test_presence_joint_read.lua",
    "test_presence_latch.lua",
    "test_presence_absence.lua",
    "test_zone.lua",
    "test_live.lua",
    "test_live_zones.lua",
    "test_complex_anchor.lua",
    "test_complex.lua",
    "test_wrapper.lua",
    "test_inspect_view.lua",
    "test_prepare.lua",
    "test_kit.lua",
    "test_verdict.lua",
    "test_session.lua",
    "test_ocr_window.lua",
    "test_session_host.lua",
    "test_session_rescan.lua",
    "test_session_run.lua",
    "test_session_reopen.lua",
    "test_session_switch.lua",
    "test_row_latch.lua",
    "test_session_view.lua",
    "test_test_verdict.lua",
    "test_frame_rules.lua",
    "test_log_compare.lua",
    "test_report.lua",
    "test_report_catalog.lua",
    "test_report_runs.lua",
    "test_verdict_lines.lua",
    "test_verdict_units.lua",
    "test_populate.lua",
    "test_detect.lua",
}

local any_failed = false
for _, suite in ipairs(suites) do
    print("=== " .. suite .. " ===")
    local ok, err = pcall(function()
        -- Run each suite in its own process so one suite's `os.exit`
        -- (on failure, from its own `t.summary` check) doesn't abort the
        -- rest — `dofile` alone would call it straight into this
        -- process. `popen` keeps this file dependency-free (no busted's
        -- process isolation needed) while still getting a full summary
        -- across every suite in one run.
        local handle = io.popen("lua5.4 " .. script_dir .. suite .. " 2>&1")
        local output = handle:read("*a")
        local success = handle:close()
        io.write(output)
        if not success then
            any_failed = true
        end
    end)
    if not ok then
        print("ERROR running " .. suite .. ": " .. tostring(err))
        any_failed = true
    end
end

if any_failed then
    print("\nSOME SUITES FAILED")
    os.exit(1)
else
    print("\nALL SUITES PASSED")
end
