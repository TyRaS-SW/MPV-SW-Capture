-- rpmsc5x_loader.lua
-- Applies RPMSC5x.glsl (RPMSC 5x = Retro Pixel MSC 5x) configured for a given
-- console. Aware of nso_retro.lua's crop state (user-data/crop-active,
-- crop_fit and crop_rect).
--
-- Menu usage:  script-message apply-rpmsc5x <NES|SNES|GB|GBA|N64>
-- Active ID :  user-data/active_shader = "RPMSC5X_<system>"
local mp  = require 'mp'
local msg = require 'mp.msg'

-- ---------------------------------------------------------------------------
-- Names and constants
-- ---------------------------------------------------------------------------
local SHADER_PATH   = "~~/shaders/pixel/RPMSC5x.glsl"
local TMP_PREFIX    = "msc_RPMSC5x_"    -- prefix of the generated shader files
local ID_PREFIX     = "RPMSC5X_"        -- prefix of user-data/active_shader
local MESSAGE_NAME  = "apply-rpmsc5x"
local MAX_TMP_FILES = 6                 -- generated files kept on disk

-- Game area of each console inside the capture frame (fractions of the frame).
local systems = {
    NES  = { w = 256, h = 240, x = 0.157291, y = 0.025000, aw = 0.685416, ah = 0.950000 },
    SNES = { w = 256, h = 224, x = 0.157291, y = 0.033333, aw = 0.685416, ah = 0.933333 },
    GB   = { w = 160, h = 144, x = 0.208333, y = 0.033333, aw = 0.583333, ah = 0.933333 },
    GBA  = { w = 240, h = 160, x = 0.125000, y = 0.055555, aw = 0.750000, ah = 0.888888 },
    N64  = { w = 320, h = 240, x = 0.126041, y = 0.033333, aw = 0.747916, ah = 0.933333 },
}

-- Shader parameters this loader overwrites in the template.
local PARAM_SET = {
    GAME_W = true, GAME_H = true,
    ACTIVE_X = true, ACTIVE_Y = true, ACTIVE_W = true, ACTIVE_H = true,
}

local TMP_DIR = (os.getenv("TEMP") or os.getenv("TMP") or "/tmp"):gsub("\\", "/")
local RUN_ID  = tostring(os.time() % 1000000)  -- avoids clashes with files of older sessions

-- ---------------------------------------------------------------------------
-- State
-- ---------------------------------------------------------------------------
local current_sys   = nil   -- system currently enabled (nil = RPMSC 5x off)
local current_file  = nil   -- generated shader file expected in glsl-shaders
local last_params   = nil   -- key of the parameters last applied
local slot          = 0     -- counter: every apply writes a brand new file
local recent_files  = {}    -- generated files still on disk (oldest first)
local reapply_timer = nil   -- debounce timer for re-applying
local pending_force = false -- a queued re-apply must rewrite the shader
local template      = nil   -- parsed RPMSC5x.glsl, loaded once

-- ---------------------------------------------------------------------------
-- Small helpers
-- ---------------------------------------------------------------------------
local function f6(n)
    -- Fixed 6 decimals with a dot, whatever the locale is.
    return (string.format("%.6f", n):gsub(",", "."))
end

local function clamp(v, lo, hi)
    return math.max(lo, math.min(hi, v))
end

local function params_key(sys_name, x, y, w, h)
    return string.format("%s|%.6f|%.6f|%.6f|%.6f", sys_name, x, y, w, h)
end

local function clean_str(v)
    if v == nil then return "" end
    v = tostring(v)
    return v:match('^"(.*)"$') or v
end

local function get_user_str(name)
    return clean_str(mp.get_property_native(name))
end

local function is_own_id(id)
    return id:sub(1, #ID_PREFIX) == ID_PREFIX
end

-- ---------------------------------------------------------------------------
-- Shader classification inside glsl-shaders
--   ours     = the generated RPMSC 5x file of this loader
--   managed  = files other scripts own and that must coexist with RPMSC 5x:
--              nso_retro.lua (bezel shield "protect_" and CRT shapes) and
--              resolution_switcher.lua (GPU scaler "msc_scale_v2_...", used
--              for any upscaled resolution in GPU mode)
--   foreign  = anything else, i.e. another main shader (4K, VHS, ...)
-- RPMSC 5x is a main shader like the others: it replaces foreign shaders when
-- it is selected, and it is removed when a foreign shader is selected.
-- The GPU scaler is NOT a main shader: it only sets the resolution of the
-- frame, so RPMSC 5x must run after it, on the already enlarged frame.
-- resolution_switcher.lua always puts it first.
-- ---------------------------------------------------------------------------
local function is_ours(path)
    return tostring(path):find(TMP_PREFIX, 1, true) ~= nil
end

local function is_managed(path)
    local p = (tostring(path):gsub("\\", "/"))
    return p:find("protect_", 1, true) ~= nil
        or p:find("/shapes/", 1, true) ~= nil
        or p:find("msc_scale_v%d+_") ~= nil
end

local function is_foreign(path)
    return not is_ours(path) and not is_managed(path)
end

-- Last entry of glsl-shaders (our file must stay last, after managed ones).
local function last_shader()
    local list = mp.get_property_native("glsl-shaders", {})
    if type(list) ~= "table" then return nil end
    return list[#list]
end

-- ---------------------------------------------------------------------------
-- Periodic reconciliation (only runs while RPMSC 5x is enabled)
-- ---------------------------------------------------------------------------
local reconcile_timer   -- created below, needs compute_region/apply
local function stop_reconcile()
    if reconcile_timer then reconcile_timer:stop() end
end

-- Stop tracking RPMSC 5x and optionally take our file out of glsl-shaders.
local function stop_tracking(remove_from_list)
    local was_tracking = current_sys ~= nil or current_file ~= nil
    current_sys   = nil
    current_file  = nil
    last_params   = nil
    pending_force = false
    stop_reconcile()
    if reapply_timer then
        reapply_timer:kill()
        reapply_timer = nil
    end
    if remove_from_list and was_tracking then
        local list = mp.get_property_native("glsl-shaders", {})
        if type(list) == "table" then
            local kept, changed = {}, false
            for _, sh in ipairs(list) do
                if is_ours(sh) then changed = true else kept[#kept + 1] = sh end
            end
            if changed then mp.set_property_native("glsl-shaders", kept) end
        end
    end
end

-- ---------------------------------------------------------------------------
-- OSD (translations come from osd_messages.lua; English fallback below)
-- ---------------------------------------------------------------------------
local osd = { get = function(key) return key end }
do
    local info = debug.getinfo(1, "S")
    local dir = (info and info.source and info.source:match("^@?(.*[/\\])") or ""):gsub("\\", "/")
    local ok, loaded = pcall(dofile, dir .. "osd_messages.lua")
    if ok and type(loaded) == "table" and type(loaded.get) == "function" then
        osd = loaded
    else
        msg.warn("Using fallback messages (osd_messages.lua not loaded)")
    end
end

-- The message keys keep their historical names so existing translations in
-- osd_messages.lua keep working.
local OSD_FALLBACK = {
    xbrz_on           = "RPMSC 5x: %s (%s)",
    xbrz_mode_full    = "Full Screen",
    xbrz_mode_cropped = "Cropped",
    xbrz_mode_fit     = "Crop: Fit 16:9",
    xbrz_err_notfound = "Error: RPMSC5x.glsl not found",
    xbrz_err_write    = "Error: could not write %s",
}

-- Respects Streamer mode (hidden OSD).
local function show_osd(text, duration)
    local osd_duration = mp.get_property_number("osd-duration") or 1000
    if osd_duration > 0 then
        mp.osd_message(text, duration or 2)
    end
end

-- Translated text for a key (English fallback if missing). A literal "\n" in
-- a translation becomes a line break.
local function osd_text(key)
    local text = osd.get(key)
    if text == nil or text == key then text = OSD_FALLBACK[key] or key end
    return (text:gsub("\\n", "\n"))
end

local function osd_fmt(key, duration, ...)
    local text = osd_text(key)
    if select('#', ...) > 0 then
        local ok, res = pcall(string.format, text, ...)
        if ok then text = res end
    end
    show_osd(text, duration)
end

-- ---------------------------------------------------------------------------
-- Game area
-- ---------------------------------------------------------------------------
local function has_croptag()
    local vf = mp.get_property_native("vf", {})
    if type(vf) ~= "table" then return false end
    for _, f in ipairs(vf) do
        if type(f) == "table" and f.label == "croptag" then return true end
    end
    return false
end

-- Returns x, y, w, h (fractions of the frame that reaches the shader) of the
-- game area, plus the mode key ("full", "cropped" or "fit") for the OSD text.
local function compute_region(sys)
    local crop_id = get_user_str("user-data/crop-active")
    local fit     = get_user_str("user-data/crop_fit")
    local rect    = get_user_str("user-data/crop_rect")

    -- Trust the video filter over the published state if they disagree.
    local croptag = has_croptag()
    if crop_id ~= "" and not croptag then
        crop_id = ""
    elseif crop_id == "" and croptag then
        return 0.0, 0.0, 1.0, 1.0, "cropped"
    end

    if crop_id == "" then
        return sys.x, sys.y, sys.aw, sys.ah, "full"
    end

    if fit == "fill" then
        return sys.x, sys.y, sys.aw, sys.ah, "fit"
    end

    local cx, cy, cw, ch = rect:match("^([%d%.%-]+)|([%d%.%-]+)|([%d%.%-]+)|([%d%.%-]+)$")
    cx, cy, cw, ch = tonumber(cx), tonumber(cy), tonumber(cw), tonumber(ch)
    if not (cx and cy and cw and ch) or cw <= 0 or ch <= 0 then
        return 0.0, 0.0, 1.0, 1.0, "cropped"
    end

    -- The crop must contain the whole game area, otherwise the shader runs on
    -- the cropped frame as a whole.
    local eps = 0.002
    local contains = cx <= sys.x + eps
        and cy <= sys.y + eps
        and cx + cw >= sys.x + sys.aw - eps
        and cy + ch >= sys.y + sys.ah - eps
    if not contains then
        return 0.0, 0.0, 1.0, 1.0, "cropped"
    end

    -- Game area relative to the cropped frame.
    local rx = clamp((sys.x - cx) / cw, 0.0, 1.0)
    local ry = clamp((sys.y - cy) / ch, 0.0, 1.0)
    local rw = clamp(sys.aw / cw, 0.01, 1.0 - rx)
    local rh = clamp(sys.ah / ch, 0.01, 1.0 - ry)

    -- Practically the whole frame: use the exact full-frame values.
    local tol = 0.015
    if rx < tol and ry < tol and (1.0 - rx - rw) < tol and (1.0 - ry - rh) < tol then
        return 0.0, 0.0, 1.0, 1.0, "cropped"
    end

    return rx, ry, rw, rh, "cropped"
end

-- ---------------------------------------------------------------------------
-- Shader template: parsed once, only the parameter values change per apply
-- ---------------------------------------------------------------------------
-- Each "//!PARAM NAME" is followed by comment lines and then its value line;
-- we remember where those value lines are.
local function load_template()
    if template then return template end

    local path = mp.command_native({"expand-path", SHADER_PATH})
    local f = io.open(path, "r")
    if not f then return nil end
    local content = f:read("*a")
    f:close()

    local lines, slots, pending = {}, {}, nil
    for line in content:gmatch("[^\r\n]+") do
        lines[#lines + 1] = line
        if pending then
            if not line:match("^%s*//") and not line:match("^%s*$") then
                slots[#slots + 1] = { name = pending, idx = #lines }
                pending = nil
            end
        else
            local param = line:match("^//!PARAM%s+(%S+)")
            if param and PARAM_SET[param] then pending = param end
        end
    end

    if #slots ~= 6 then
        msg.warn("Expected 6 parameters in the shader, found " .. #slots)
    end
    template = { lines = lines, slots = slots }
    return template
end

local function render_shader(sys, x, y, w, h)
    local tpl = load_template()
    if not tpl then return nil end

    local values = {
        GAME_W   = tostring(sys.w),
        GAME_H   = tostring(sys.h),
        ACTIVE_X = f6(x),
        ACTIVE_Y = f6(y),
        ACTIVE_W = f6(w),
        ACTIVE_H = f6(h),
    }

    local lines = {}
    for i = 1, #tpl.lines do lines[i] = tpl.lines[i] end
    for _, s in ipairs(tpl.slots) do lines[s.idx] = values[s.name] end
    return table.concat(lines, "\n")
end

-- ---------------------------------------------------------------------------
-- Apply
-- ---------------------------------------------------------------------------
local function apply(sys_name, silent)
    local sys = systems[sys_name]
    if not sys then
        msg.warn("Unknown system: " .. tostring(sys_name))
        return
    end

    local x, y, w, h, mode_key = compute_region(sys)
    local key = params_key(sys_name, x, y, w, h)
    -- If we are already tracking, do not retry the same parameters every
    -- second when something below fails.
    if current_sys then last_params = key end

    local content = render_shader(sys, x, y, w, h)
    if not content then
        osd_fmt("xbrz_err_notfound", 3)
        return
    end

    slot = slot + 1
    local file = string.format("%s/%s%s_%s_%d.glsl", TMP_DIR, TMP_PREFIX, sys_name, RUN_ID, slot)
    local out = io.open(file, "w")
    if not out then
        osd_fmt("xbrz_err_write", 3, file)
        return
    end
    out:write(content)
    out:close()

    -- Keep only what other scripts manage (nso_retro shield and CRT shapes,
    -- resolution_switcher GPU scaler); our old file and any other main shader
    -- are dropped, so RPMSC 5x never stacks on them. Our file goes last.
    local shaders = {}
    for _, s in ipairs(mp.get_property_native("glsl-shaders", {})) do
        if not is_ours(s) and is_managed(s) then shaders[#shaders + 1] = s end
    end
    shaders[#shaders + 1] = file

    -- Tracking state must be set before glsl-shaders changes: the watchdog
    -- observer reads it.
    current_sys  = sys_name
    current_file = file
    last_params  = key
    mp.set_property_native("glsl-shaders", shaders)

    -- Keep only the last few generated files on disk.
    recent_files[#recent_files + 1] = file
    while #recent_files > MAX_TMP_FILES do
        os.remove(table.remove(recent_files, 1))
    end

    mp.set_property("deband", "no")
    mp.set_property("user-data/active_shader", ID_PREFIX .. sys_name)
    if reconcile_timer then reconcile_timer:resume() end

    if not silent then
        osd_fmt("xbrz_on", 2, sys_name, osd_text("xbrz_mode_" .. mode_key))
    end
end

mp.register_script_message(MESSAGE_NAME, function(sys)
    apply(sys, false)
end)

-- Re-read the shader file from disk on the next apply (handy while editing it).
mp.register_script_message("rpmsc5x-reload", function()
    template = nil
    if current_sys then apply(current_sys, true) end
end)

-- ---------------------------------------------------------------------------
-- Re-apply automatically when something that affects the shader changes
-- ---------------------------------------------------------------------------
local function reapply_now(force)
    if not current_sys then return end

    local active = get_user_str("user-data/active_shader")
    if active ~= "" and not is_own_id(active) then
        stop_tracking(true)   -- another shader took over meanwhile
        return
    end

    -- Many properties change together; skip the rewrite (and the shader
    -- recompile) when nothing relevant changed and our file is still in place.
    if not force then
        local x, y, w, h = compute_region(systems[current_sys])
        if params_key(current_sys, x, y, w, h) == last_params
            and last_shader() == current_file then
            return
        end
    end
    apply(current_sys, true)
end

-- Debounced: bursts of events collapse into a single re-apply.
local function schedule_reapply(delay, force)
    if not current_sys then return end
    pending_force = pending_force or force == true
    if reapply_timer then reapply_timer:kill() end
    reapply_timer = mp.add_timeout(delay or 0.15, function()
        reapply_timer = nil
        local f = pending_force
        pending_force = false
        reapply_now(f)
    end)
end

local function on_change(property, delay, force)
    mp.observe_property(property, "native", function()
        schedule_reapply(delay, force)
    end)
end

-- Crop state (published by nso_retro.lua).
on_change("user-data/crop-active")
on_change("user-data/crop_fit")
on_change("user-data/crop_rect")
on_change("vf", 0.4)

-- Resolution changes always rewrite the shader.
on_change("user-data/capture_resolution", 0.8, true)
on_change("video-out-params/w", 0.4, true)
on_change("video-out-params/h", 0.4, true)

-- Watchdog on glsl-shaders.
--   * A foreign (main) shader showed up: the user picked another shader, so
--     RPMSC 5x is switched off and removed. It must never stack with it.
--   * Our file vanished without a foreign shader (a script rewrote the list):
--     put it back.
mp.observe_property("glsl-shaders", "native", function(_, value)
    if not current_sys or not current_file or type(value) ~= "table" then return end
    local found = false
    for _, s in ipairs(value) do
        if is_foreign(s) then
            stop_tracking(true)
            return
        end
        if tostring(s) == current_file then found = true end
    end
    if not found then schedule_reapply(0.3, true) end
end)

-- If another menu entry disables/replaces RPMSC 5x, stop tracking it and make
-- sure its file is not left in glsl-shaders.
mp.observe_property("user-data/active_shader", "native", function(_, value)
    value = clean_str(value)
    if value ~= "" and not is_own_id(value) then
        stop_tracking(true)
    end
end)

-- Reconciliation: once a second, while enabled, recompute what the shader
-- should be using and re-apply if it differs.
reconcile_timer = mp.add_periodic_timer(1.0, function()
    if not current_sys or reapply_timer then return end
    local x, y, w, h = compute_region(systems[current_sys])
    if params_key(current_sys, x, y, w, h) ~= last_params then
        apply(current_sys, true)
    end
end)
reconcile_timer:stop()

-- Do not leave generated shader files behind.
mp.register_event("shutdown", function()
    for _, f in ipairs(recent_files) do os.remove(f) end
end)
