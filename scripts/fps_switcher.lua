-- fps_switcher.lua (v2) - companion script for MPV-SW-Capture (UNTESTED with real hardware)
-- Changes the dshow capture framerate without closing mpv: it updates the
-- "framerate" key of --demuxer-lavf-o and re-opens the same capture device.
--
-- script-messages:
--   set-fps 30|60|120|auto   direct choice. If the card refuses it, an OSD error is
--                            shown and the previous mode is restored.
--   cycle-fps                auto -> 30 -> 60 -> 120 -> auto. Modes the card refuses
--                            are skipped (and remembered for this session).
--
-- Properties published for the menu / overlay:
--   user-data/capture_fps         requested mode: "auto", "30", "60", "120"
--   user-data/capture_fps_native  fps the driver picked in auto mode ("" = not known yet)
--   user-data/capture_fps_rel     "same" | "lower" | "higher" | "unknown"
--                                 (requested mode compared with the native one)

local mp = require 'mp'
local msg = require 'mp.msg'

local ORDER = { "auto", "30", "60", "120" }

local switching = false
local session = nil            -- { origin=label, target=label, cycle=bool, tried={}, restoring=bool }
local saved_idle = nil
local safety_timer = nil
local switch_path = nil        -- capture URL ('path' is empty after a failed open)
local unsupported = {}         -- [caps_key][label] = true
local native = {}              -- [caps_key] = fps learned in auto mode
local measure_timer = nil

-- ---------------------------------------------------------------- helpers
local function say(text, seconds)
    local ms = mp.get_property_number("osd-duration") or 1000
    if ms == 0 then return end   -- Streamer mode: no OSD
    mp.osd_message(text, seconds or 2)
end

local function get_opts()
    local o = mp.get_property_native("demuxer-lavf-o", {})
    if type(o) ~= "table" then o = {} end
    return o
end

-- Supported fps depends on capture size and pixel format / codec, so cache per combo.
local function caps_key()
    local o = get_opts()
    return (o.video_size or "?") .. "|" .. (o.pixel_format or o.vcodec or "")
end

local function current_label()
    local fr = get_opts().framerate
    if fr == nil or fr == "" then return "auto" end
    return tostring(fr)
end

local function index_of(label)
    for i, l in ipairs(ORDER) do if l == label then return i end end
    return 1
end

local function is_unsupported(label)
    local t = unsupported[caps_key()]
    return t ~= nil and t[label] == true
end

local function mark_unsupported(label)
    local k = caps_key()
    unsupported[k] = unsupported[k] or {}
    unsupported[k][label] = true
end

-- Next candidate after `from`: skips unsupported and already tried modes. "auto" always qualifies.
local function next_label(from, tried)
    local idx = index_of(from)
    for step = 1, #ORDER do
        local cand = ORDER[((idx - 1 + step) % #ORDER) + 1]
        if cand == "auto" or (not is_unsupported(cand) and not (tried and tried[cand])) then
            return cand
        end
    end
    return "auto"
end

-- ------------------------------------------------------- state for the UI
local function publish()
    local label = current_label()
    local nat = native[caps_key()]
    local rel = "unknown"
    if label == "auto" then
        rel = "same"
    elseif nat then
        local f = tonumber(label)
        if f < nat then rel = "lower" elseif f > nat then rel = "higher" else rel = "same" end
    end
    mp.set_property("user-data/capture_fps", label)
    mp.set_property("user-data/capture_fps_native", nat and tostring(nat) or "")
    mp.set_property("user-data/capture_fps_rel", rel)
end

-- In auto mode, remember what the driver chose. container-fps is available right after the
-- open (provisional, only trusted inside a sane range); estimated-vf-fps is measured after
-- a short wait and overrides it.
local function learn_native()
    if current_label() ~= "auto" then return end
    if measure_timer then measure_timer:kill(); measure_timer = nil end
    local function store(v, lo)
        if v and v >= lo and v <= 240 then
            native[caps_key()] = math.floor(v + 0.5)   -- 59.94 -> 60, 29.97 -> 30
            publish()
            return true
        end
        return false
    end
    store(mp.get_property_number("container-fps"), 5)
    measure_timer = mp.add_timeout(2.0, function()
        measure_timer = nil
        if current_label() == "auto" then store(mp.get_property_number("estimated-vf-fps"), 5) end
    end)
end

-- --------------------------------------------------------------- switching
local function finish_switch()
    switching = false
    session = nil
    if safety_timer then safety_timer:kill(); safety_timer = nil end
    if saved_idle ~= nil then
        mp.set_property("idle", saved_idle)
        saved_idle = nil
    end
end

local function attempt(label)
    local o = get_opts()
    if label == "auto" then o.framerate = nil else o.framerate = label end
    mp.set_property_native("demuxer-lavf-o", o)
    session.target = label
    mp.commandv("loadfile", switch_path, "replace")
end

local function start(label, is_cycle)
    if switching then return end
    local path = mp.get_property("path")
    if not path or not path:find("^av://dshow") then
        say("FPS: not a dshow capture")
        return
    end
    local origin = current_label()
    if label == origin then
        say("FPS: already " .. label)
        return
    end
    if label ~= "auto" and is_unsupported(label) then
        say("FPS: " .. label .. " not supported by this capture card", 3)
        return
    end

    switch_path = path
    switching = true
    session = { origin = origin, first = label, target = label, cycle = is_cycle, tried = {}, restoring = false }
    -- Without idle, mpv quits if the new open fails and the playlist becomes empty.
    saved_idle = mp.get_property("idle") or "no"
    mp.set_property("idle", "yes")
    say("FPS: switching to " .. label .. "...", 4)
    safety_timer = mp.add_timeout(20, finish_switch)
    attempt(label)
end

local function set_fps(arg)
    arg = arg and tostring(arg):lower() or ""
    if arg ~= "auto" and not tonumber(arg) then
        msg.warn("set-fps: invalid value '" .. arg .. "' (use 30, 60, 120 or auto)")
        return
    end
    start(arg, false)
end

local function cycle_fps()
    start(next_label(current_label(), nil), true)
end

mp.register_event("file-loaded", function()
    if switching then
        local s = session
        if s and s.restoring then
            say("FPS: restored " .. current_label(), 2)
        elseif s and s.cycle and s.target ~= s.first then
            say("FPS: " .. current_label() .. " (skipped unsupported)", 2)
        else
            say("FPS: " .. current_label(), 2)
        end
        finish_switch()
    end
    publish()
    learn_native()
end)

mp.register_event("end-file", function(e)
    if not switching or not session or not e or e.reason ~= "error" then return end
    local s = session

    if s.restoring then
        -- Even the previous mode fails: last resort is auto.
        if s.target ~= "auto" then
            s.tried[s.target] = true
            attempt("auto")
        else
            say("FPS: capture could not be re-opened", 5)
            finish_switch()
        end
        return
    end

    if s.target == "auto" then
        -- Auto itself failed (device busy or unplugged): do not loop, go back once.
        if s.origin == "auto" then
            say("FPS: capture could not be re-opened", 5)
            finish_switch()
        else
            s.restoring = true
            attempt(s.origin)
        end
        return
    end

    mark_unsupported(s.target)
    s.tried[s.target] = true

    if s.cycle then
        -- Cycle: silently jump to the next compatible mode (auto always qualifies).
        local nxt = next_label(s.target, s.tried)
        if nxt == s.origin then
            s.restoring = true
        end
        attempt(nxt)
    else
        -- Direct choice: report and go back to where we were.
        say("FPS: " .. s.target .. " not supported by this capture card", 4)
        s.restoring = true
        attempt(s.origin)
    end
end)

mp.register_script_message("set-fps", set_fps)
mp.register_script_message("cycle-fps", cycle_fps)
mp.add_key_binding(nil, "cycle-fps", cycle_fps)
publish()
