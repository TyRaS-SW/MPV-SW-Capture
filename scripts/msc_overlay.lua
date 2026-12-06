-- msc_overlay.lua - For MPV-SW-Capture - By TyRaS-SW
-- Dynamic overlay. menu.conf is read as-is; labels translated in memory.
-- Sections loaded from data/sections.dat (fallback to defaults).
-- Menu Options: opened from the MENU OPTIONS button (sidebar, above CLEAN ALL).
--   Tab THEMES   -> color themes, loaded from data/themes/ (Default is built in).
--   Tab SETTINGS -> options that only affect the menu itself.
-- The chosen theme name is stored in theme.txt (same folder as the other settings).

local mp = require "mp"
local msg = require "mp.msg"
local assdraw = require "mp.assdraw"

-- Palette (ASS BGR order): CSS #D9A441 -> "41A4D9".
local C = {
    panel     = "221A14", edge = "44362B",
    active    = "33271D", card = "2C221A", cardedge = "4F4033",
    track     = "382C22", hi = "F8F5F2", text = "D4C5B7",
    dim       = "AB9682", faint = "86705D", accent = "524BFF",
    blue      = "FF9E4A", green = "7FD035",
    amber     = "41A4D9",
    btn_yellow = "41A4D9",
    btn_hover  = "008CFF",
    btn_black  = "000000",
    dark_red   = "2222B2", -- #B22222 (Firebrick) for downscaling
    close_hover = "00008B", -- hover color of the close (X) button
    mute_hover  = "0B86B8", -- hover color of the mute icon
}

-- Design-space dimensions (scaled by sx/sy at render time).
local RW, RH = 1280, 720
local P = { x = 140, y = 64, w = 1000, h = 592 }
local SW, HH, RHROW, BOOST = 232, 64, 32, 400

-- Overlay state.
local visible, section, cursor, scroll = false, 1, 1, 0
local last_menu_rect = nil
local tabs = {}
local subtabs = {}
local bound, drag, timer = false, nil, nil
local root, device = nil, ""
local app_version = "vUnknown"
local THEMES_IDX, themes_return = nil, 1 -- hidden Themes section + where to go back to

-- Hover states. Keys match the hitbox names stored in `hit`.
local HOVER_KEYS = { "close", "quit", "clean", "reload", "screenshot", "record",
                     "lang", "mute", "audio_icon", "pin", "res_icon", "fps_icon", "themes" }
local hover = {}
for _, k in ipairs(HOVER_KEYS) do hover[k] = false end

-- Audio cache. Filled from mpv props (WASAPI) or PowerShell (ffplay).
local audio = { volume = nil, boost = 100, muted = false, pending = false, version = 0 }

-- Hitbox registry, rebuilt every render.
local hit = {}

-- Main overlay + edge slider overlay.
local ov = mp.create_osd_overlay("ass-events")
local edge_ov = mp.create_osd_overlay("ass-events")

local sx, sy = 1, 1
local last_ow, last_oh = nil, nil
local hide_timer = nil
local render_gate_open = true
local pending_render = false

-- Edge slider state (left-side hover rail).
local edge_visible, edge_drag, edge_bound = false, false, false
local edge_hide_timer, edge_hit = nil, nil
local edge_window_dragging = nil

-- Forward declarations.
local edge_render, edge_set_from_y, inside, pos, request_render

local audio_refreshed = false
local boost_debounce = nil
local volume_debounce = nil
local audio_last_ffplay_refresh = 0
local AUDIO_REFRESH_CACHE = 2.0

-- Resolution cycle state.
local resolutions = {
    { cmd = "script-message set-res-480",  val = "854x480",   label = "480p (854x480)" },
    { cmd = "script-message set-res-720",  val = "1280x720",  label = "720p (1280x720)" },
    { cmd = "script-message set-res-1080", val = "1920x1080", label = "FHD (1080p)" },
    { cmd = "script-message set-res-2048", val = "2048x1152", label = "QWXGA (1152p)" },
    { cmd = "script-message set-res-1440", val = "2560x1440", label = "QHD (1440p)" },
    { cmd = "script-message set-res-1620", val = "2880x1620", label = "3K (1620p)" },
    { cmd = "script-message set-res-1800", val = "3200x1800", label = "QHD+ (1800p)" },
    { cmd = "script-message set-res-4k",   val = "3840x2160", label = "4K (2160p)" },
}

-- Cached values. Invalidated at their respective change points.
local cached_lang_code = nil
local cached_native_audio = nil
local _emoji_cache = {}

-- ------------------------------------------------------------
-- Helpers
-- ------------------------------------------------------------
local function reset_hit()
    hit = { panel = nil, side = {}, rows = {}, tabs = {}, cards = {},
            close = nil, quit = nil, clean = nil, reload = nil,
            screenshot = nil, record = nil, lang = nil, mute = nil,
            audio_icon = nil, pin = nil, res_icon = nil, fps_icon = nil, themes = nil }
end
reset_hit()

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function getroot()
    if root then return root end
    root = (mp.get_property("config-path") or "."):gsub("\\", "/")
    return root
end

-- Saved resolution file, read at most once per second (render() asks for it
-- on every redraw while the capture resolution is "auto"). Also invalidated
-- as soon as save_resolution.lua reports a change.
local saved_res_cache, saved_res_stamp = nil, nil

local function read_saved_resolution()
    local now = mp.get_time()
    if saved_res_stamp and now - saved_res_stamp < 1.0 then
        return saved_res_cache
    end
    saved_res_stamp = now
    saved_res_cache = nil
    local f = io.open(getroot() .. "/data/menu/saved_resolution.txt", "r")
    if f then
        local s = trim(f:read("*a") or "")
        f:close()
        s = s:gsub('"', ''):gsub("'", '')
        if s ~= "" then saved_res_cache = s end
    end
    return saved_res_cache
end

mp.observe_property("user-data/saved_resolution_active", "string",
    function() saved_res_stamp = nil end)
mp.observe_property("user-data/saved_resolution_exists", "string",
    function() saved_res_stamp = nil end)

-- Index in `resolutions` for a value like "2560x1440" (exact match), or for a bare
-- height such as "1440" (match by height). nil when nothing matches.
local function find_res_index(val)
    for i, r in ipairs(resolutions) do
        if r.val == val then return i end
    end
    local _, h = val:match("(%d+)x(%d+)")
    h = h or val
    for i, r in ipairs(resolutions) do
        local _, rh = r.val:match("(%d+)x(%d+)")
        if rh == h then return i end
    end
end

-- Resolution shown as active: explicit user-data value, else the saved resolution
-- file, else the native video height, else the first entry.
local function get_effective_res_idx()
    local current = tostring(mp.get_property("user-data/capture_resolution") or "auto"):gsub("%s+", "")
    local idx
    if current ~= "auto" then idx = find_res_index(current) end
    if idx then return idx end

    local saved_res = read_saved_resolution()
    if saved_res then idx = find_res_index(saved_res) end
    if idx then return idx end

    local actual_h = mp.get_property_number("video-params/h") or mp.get_property_number("height")
    if actual_h then
        for i, r in ipairs(resolutions) do
            local _, rh = r.val:match("(%d+)x(%d+)")
            if tonumber(rh) == actual_h then return i end
        end
    end
    return 1
end

local settings = dofile(getroot() .. "/data/modules/msc_settings.lua")

-- ------------------------------------------------------------
-- Themes (menu color sets)
-- ------------------------------------------------------------
-- Only the Default theme lives in this script: it is the fallback for everything and
-- can never be replaced by a file (a "default.dat" is ignored). Every other theme is
-- a data file, data/themes/<id>.dat, and the menu order comes from data/themes/order.dat
-- (the file format is documented in data/themes/README.txt). A missing or broken
-- theme file is skipped. Colors are web hex (RRGGBB), converted to the ASS order
-- (BBGGRR) when applied. A theme may leave keys out: missing ones fall back to "default".
local THEME_ORDER = { "default" }

local THEMES = {
    default = {
        label = "Default Theme", icon = "\u{1F3A8}", desc = "Slate blue, coral accent",
        colors = {
            panel = "141A22", edge = "2B3644", active = "1D2733", card = "1A222C",
            cardedge = "33404F", track = "222C38", hi = "F2F5F8", text = "B7C5D4",
            dim = "8296AB", faint = "5D7086", accent = "FF4B52", blue = "4A9EFF",
            green = "35D07F", amber = "D9A441", btn_yellow = "D9A441", btn_hover = "FF8C00",
            btn_black = "000000", dark_red = "B22222", close_hover = "8B0000", mute_hover = "B8860B",
        },
        art = {}, seasons = {},
        swatch = { "panel", "accent", "blue", "amber" },
    },
}

do
    local dir = getroot() .. "/data/themes/"

    local function read_file(path)
        local f = io.open(path, "rb")
        if not f then return nil end
        local text = f:read("*a")
        f:close()
        return ((text or ""):gsub("^\239\187\191", ""))   -- drop a UTF-8 BOM
    end

    -- "MM-DD..MM-DD" -> { month1, day1, month2, day2 }
    local function parse_season(v)
        local m1, d1, m2, d2 = v:match("^(%d+)%-(%d+)%s*%.%.%s*(%d+)%-(%d+)$")
        if not m1 then return nil end
        m1, d1, m2, d2 = tonumber(m1), tonumber(d1), tonumber(m2), tonumber(d2)
        if m1 < 1 or m1 > 12 or m2 < 1 or m2 > 12 or d1 < 1 or d1 > 31 or d2 < 1 or d2 > 31 then
            return nil
        end
        return { m1, d1, m2, d2 }
    end

    local function parse_theme(text)
        local th = { colors = {}, art = {}, seasons = {} }
        for line in text:gmatch("[^\r\n]+") do
            line = line:match("^%s*(.-)%s*$")
            local k, v = line:match("^([%w_]+)%s*=%s*(.-)$")
            if k and line:sub(1, 1) ~= "#" then
                k = k:lower()
                if k == "label" or k == "desc" or k == "icon" then
                    if v ~= "" then th[k] = v end
                elseif k == "swatch" then
                    -- The 4 theme colors shown as little squares (theme card + MENU OPTIONS icon).
                    local keys = {}
                    for tok in v:gmatch("%S+") do
                        tok = tok:lower()
                        if THEMES.default.colors[tok] then keys[#keys + 1] = tok end
                    end
                    if #keys == 4 then th.swatch = keys end
                elseif k == "season" then
                    th.seasons[#th.seasons + 1] = parse_season(v)
                elseif k == "art" then
                    local name, rest = v:match("^(%S+)%s*(.*)$")
                    if name then
                        local p = {}
                        for tok in rest:gmatch("%S+") do
                            local key, val = tok:match("^([%w_]+)=(.+)$")
                            if key then p[key:lower()] = val else p[tok:lower()] = "1" end
                        end
                        th.art[#th.art + 1] = { name = name:lower(), p = p }
                    end
                elseif THEMES.default.colors[k] and v:match("^#?%x%x%x%x%x%x$") then
                    th.colors[k] = (v:gsub("^#", ""))
                end
            end
        end
        return th
    end

    local seen, loaded = { default = true }, 0   -- "default" is reserved: files named that are skipped

    -- base = file name without ".dat"; the theme id is that name in lowercase.
    local function add(base)
        local id = base:lower()
        if seen[id] or not id:match("^[%w_%-]+$") then return end
        local text = read_file(dir .. base .. ".dat")
        if not text then return end   -- missing file: the theme is simply not offered
        local th = parse_theme(text)
        if not (th.label or th.desc or th.icon or next(th.colors) or th.art[1]) then
            return   -- empty or unreadable file: nothing usable in it
        end
        seen[id] = true
        th.label = th.label or id
        th.icon = th.icon or "\u{1F3A8}"
        th.desc = th.desc or ""
        THEMES[id] = th
        THEME_ORDER[#THEME_ORDER + 1] = id
        loaded = loaded + 1
    end

    local order = read_file(dir .. "order.dat")
    for line in (order or ""):gmatch("[^\r\n]+") do
        line = line:match("^%s*(.-)%s*$")
        if line ~= "" and line:sub(1, 1) ~= "#" then
            local ok, err = pcall(add, line)
            if not ok then msg.warn("MSC overlay: theme '" .. line .. "' skipped: " .. tostring(err)) end
        end
    end

    -- Theme files that order.dat does not list are appended in alphabetical order.
    local ok, files = pcall(function() return require("mp.utils").readdir(dir, "files") end)
    if ok and files then
        local extra = {}
        for _, fname in ipairs(files) do
            local id = fname:match("^(.+)%.[Dd][Aa][Tt]$")
            if id and id:lower() ~= "order" then extra[#extra + 1] = id end
        end
        table.sort(extra, function(x, y) return x:lower() < y:lower() end)
        for _, id in ipairs(extra) do
            local added, err = pcall(add, id)
            if not added then msg.warn("MSC overlay: theme '" .. id .. "' skipped: " .. tostring(err)) end
        end
    end
    msg.info("MSC overlay: loaded " .. loaded .. " themes from data/themes/")
end

local function hex_to_ass(hex)
    local r, g, b = tostring(hex or ""):match("^#?(%x%x)(%x%x)(%x%x)$")
    if not r then return nil end
    return (b .. g .. r):upper()
end

-- The 4 color keys a theme shows as its palette (same list for the theme card and
-- the MENU OPTIONS icon, so both always match).
local function swatch_keys(th)
    return (th and th.swatch) or THEMES.default.swatch
end

local current_theme = "default" -- theme CHOSEN by the user (what theme.txt holds)

-- ------------------------------------------------------------
-- Seasonal (date-forced) themes
-- ------------------------------------------------------------
-- Any theme file with "season = MM-DD..MM-DD" lines. Only applied while the user's
-- chosen theme is "default". Ranges are inclusive; a range that starts after it
-- ends crosses the new year. When ranges overlap, the first theme in the menu order wins.
local function seasonal_theme_for_today()
    local d = os.date("*t")
    local today = d.month * 100 + d.day
    for _, name in ipairs(THEME_ORDER) do
        for _, r in ipairs(THEMES[name].seasons) do
            local a, b = r[1] * 100 + r[2], r[3] * 100 + r[4]
            if (a <= b and today >= a and today <= b) or (a > b and (today >= a or today <= b)) then
                return name
            end
        end
    end
    return nil
end

-- Enabled by default. Stored in data/menu/seasonal_themes_disabled.txt
-- ("yes" = forced seasonal themes are disabled).
local function load_seasonal_disabled()
    local value = settings.read("seasonal_themes_disabled.txt")
    if value == nil then return false end
    return value:match("^%s*(.-)%s*$"):lower() == "yes"
end
local seasonal_disabled = load_seasonal_disabled()
mp.set_property_bool("user-data/seasonal_themes_disabled", seasonal_disabled)

-- Theme whose colors are actually drawn for the chosen one.
local function effective_theme(chosen)
    if chosen == "default" and not seasonal_disabled then
        local forced = seasonal_theme_for_today()
        if forced and THEMES[forced] then return forced end
    end
    return chosen
end

-- Copies the theme colors into C (in place, so every C.xxx reference keeps
-- working) and optionally saves the choice to theme.txt. The saved/checked
-- theme is always the one the user picked; the seasonal override only
-- changes the colors that are drawn.
local function apply_theme(name, persist)
    local th = THEMES[name]
    if not th then return false end
    local eff = THEMES[effective_theme(name)] or th
    for k, fallback in pairs(THEMES.default.colors) do
        C[k] = hex_to_ass(eff.colors[k]) or hex_to_ass(fallback) or C[k]
    end
    current_theme = name
    mp.set_property("user-data/msc_theme", name)
    if persist then
        local ok, err = settings.write("theme.txt", name .. "\n")
        if not ok then
            msg.error("Cannot save theme setting: " .. tostring(err))
        end
    end
    return true
end

do
    local saved = settings.read("theme.txt")
    local name = saved and saved:match("^%s*(.-)%s*$") or "default"
    name = name:lower()
    if not THEMES[name] then name = "default" end
    apply_theme(name, false)
end

-- Toggle the date-forced themes; persist to seasonal_themes_disabled.txt.
local function toggle_seasonal_disabled()
    local new_value = not seasonal_disabled
    local ok, err = settings.write("seasonal_themes_disabled.txt",
        new_value and "yes\n" or "no\n")
    if not ok then
        msg.error("Cannot save seasonal_themes_disabled setting: " .. tostring(err))
        return
    end
    seasonal_disabled = new_value
    mp.set_property_bool("user-data/seasonal_themes_disabled", seasonal_disabled)
    apply_theme(current_theme, false) -- recolor right away
end

local function load_edge_enabled()
    local value = settings.read("hover_volume.txt")
    if value == nil then return false end
    return value:match("^%s*(.-)%s*$") ~= "no"
end
local edge_enabled = load_edge_enabled()
mp.set_property_bool("user-data/hover-volume", edge_enabled)
mp.set_property_bool("user-data/menu_locked", false)

local function load_auto_hide_disabled()
    local value = settings.read("auto_hide_disabled.txt")
    if value == nil then return false end
    return value:match("^%s*(.-)%s*$") == "yes"
end
local auto_hide_disabled = load_auto_hide_disabled()
mp.set_property_bool("user-data/auto_hide_disabled", auto_hide_disabled)

-- Toggle auto-hide; persist to auto_hide_disabled.txt.
local function toggle_auto_hide_disabled()
    auto_hide_disabled = not auto_hide_disabled
    local ok, err = settings.write(
        "auto_hide_disabled.txt",
        auto_hide_disabled and "yes\n" or "no\n")
    if not ok then
        msg.error("Cannot save auto_hide_disabled setting: " .. tostring(err))
        return
    end
    mp.set_property_bool("user-data/auto_hide_disabled", auto_hide_disabled)
end

-- ------------------------------------------------------------
-- Auto ICC Profile persistence
-- ------------------------------------------------------------
local function restore_icc_profile()
    local saved = settings.read("icc_profile.txt")
    if saved == nil then return end
    local want = saved:match("^%s*(.-)%s*$") == "yes"
    mp.set_property_bool("icc-profile-auto", want)
end

restore_icc_profile()

-- Delay observer so the initial snapshot reflects the restored value.
mp.add_timeout(0.1, function()
    mp.observe_property("icc-profile-auto", "bool", function(_, value)
        if value == nil then return end
        -- HDR forces ICC off internally; that is NOT a user preference.
        if mp.get_property("user-data/sdr_to_hdr", "no") == "yes" then
            if visible then request_render() end
            return
        end
        settings.write("icc_profile.txt", value and "yes\n" or "no\n")
        if visible then request_render() end
    end)
end)

local function osd(s)
    if (mp.get_property_number("osd-duration") or 1000) > 0 then
        mp.osd_message(s, 1.2)
    end
end

-- "screenshot window" captures everything drawn in the window, including this menu.
-- So for any menu command that contains "screenshot window" we close the menu first and
-- run the command after a short pause, giving mpv time to redraw the window without the
-- menu (stats stay visible).
-- The command may be a chain separated by ";" (for example: change contrast, screenshot
-- window, restore contrast). Each part runs WINDOW_SHOT_STEP seconds after the previous
-- one, so mpv can redraw between them (a property change needs a frame to show up).
local WINDOW_SHOT_DELAY = 0.7   -- seconds before the first part; raise it if the menu still shows up
local WINDOW_SHOT_STEP  = 0.2   -- seconds between parts of a chain

local function cmd(s)
    local lower = (s or ""):lower()
    if lower:find("screenshot%s+window") then
        return function()
            hide()
            local t = WINDOW_SHOT_DELAY
            for part in (s .. ";"):gmatch("%s*([^;]-)%s*;") do
                if part ~= "" then
                    mp.add_timeout(t, function() mp.command(part) end)
                    t = t + WINDOW_SHOT_STEP
                end
            end
        end
    end
    return function() mp.command(s) end
end

-- Window screenshot that matches the colors of msc-screenshot.
-- When the window is shown in HDR (Windows HDR on), "screenshot window" comes out about
-- 1.34x brighter than msc-screenshot. Lowering the video contrast a little while the
-- screenshot is taken cancels that out (and keeps the highlights). When the output is
-- SDR nothing is changed. The previous contrast is always restored afterwards.
-- Menu / input.conf:  script-message msc-window-screenshot
local WINDOW_SHOT_HDR_CONTRAST = -25    -- contrast change used while the output is HDR
local WINDOW_SHOT_ASSUME_HDR   = true   -- used if mpv does not report the output transfer

-- Returns true if the window output is HDR, plus the transfer name mpv reported (or nil).
local function output_is_hdr()
    local ok, t = pcall(mp.get_property_native, "video-target-params")
    if ok and type(t) == "table" and type(t.gamma) == "string" then
        return (t.gamma == "pq" or t.gamma == "hlg"), t.gamma
    end
    return WINDOW_SHOT_ASSUME_HDR, nil
end

local window_shot_busy = false

local function window_screenshot()
    if window_shot_busy then return end
    window_shot_busy = true
    hide()
    mp.add_timeout(WINDOW_SHOT_DELAY, function()
        local hdr, gamma = output_is_hdr()
        local old = mp.get_property_number("contrast")
        local changed = false
        if hdr and old then
            local new = math.max(-100, math.min(100, old + WINDOW_SHOT_HDR_CONTRAST))
            if new ~= old then
                mp.set_property_number("contrast", new)
                changed = true
            end
        end
        msg.info(string.format("[msc_overlay] window screenshot: output transfer=%s hdr=%s contrast %s -> %s",
            tostring(gamma), tostring(hdr), tostring(old), changed and tostring(mp.get_property_number("contrast")) or "unchanged"))
        -- Give mpv a frame to redraw with the new contrast before capturing.
        mp.add_timeout(changed and WINDOW_SHOT_STEP or 0, function()
            mp.command("screenshot window")
            mp.add_timeout(WINDOW_SHOT_STEP, function()
                if changed then mp.set_property_number("contrast", old) end
                window_shot_busy = false
            end)
        end)
    end)
end

mp.register_script_message("msc-window-screenshot", window_screenshot)

-- ------------------------------------------------------------
-- Localization (T)
-- ------------------------------------------------------------
local function keyof(s)
    return trim((s or ""):gsub("[^%w ]", "")):lower()
end

local AS, MM, MM_SORTED = {}, {}, {}
local T_cache = {}

-- Cached: reads the file only once, or after an explicit invalidation.
local function current_lang_code()
    if cached_lang_code then return cached_lang_code end
    local f = io.open(getroot() .. "/data/lang/OSDLang.dat", "r")
    if not f then
        cached_lang_code = "en"
        return "en"
    end
    local s = (f:read("*a") or "")
    s = trim(s:gsub("^\239\187\191", ""))
    f:close()
    if s == "" then
        cached_lang_code = "en"
        return "en"
    end
    cached_lang_code = s
    return s
end

local function load_kv(path)
    local d = {}
    local f = io.open(path, "r")
    if not f then return d end
    for line in f:lines() do
        local clean = line:gsub("^\239\187\191", "")
        if not clean:match("^%s*#") and not clean:match("^%s*$") then
            local k, v = clean:match("^%s*(.-)%s*=%s*(.-)%s*$")
            if k and v and k ~= "" then d[k] = v end
        end
    end
    f:close()
    return d
end

local function esc_pat(s)
    return (s:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0"))
end

local function rebuild_dicts()
    local lang = current_lang_code()
    local base = getroot() .. "/data/lang/"

    AS = load_kv(base .. "ASMENU_" .. lang .. ".dat")
    local as_en = load_kv(base .. "ASMENU_en.dat")
    for k, v in pairs(as_en) do if AS[k] == nil then AS[k] = v end end

    MM = load_kv(base .. "MENUMSG_" .. lang .. ".dat")
    local mm_en = load_kv(base .. "MENUMSG_en.dat")
    for k, v in pairs(mm_en) do if MM[k] == nil then MM[k] = v end end

    MM_SORTED = {}
    for k, v in pairs(MM) do MM_SORTED[#MM_SORTED + 1] = { k, v } end
    table.sort(MM_SORTED, function(a, b) return #a[1] > #b[1] end)

    T_cache = {}
end

local function T(s)
    if not s or s == "" then return s end
    local cached = T_cache[s]
    if cached then return cached end

    local as = AS[s] or AS[keyof(s)]
    if as then T_cache[s] = as; return as end

    local r = s
    for _, p in ipairs(MM_SORTED) do
        if r:find(p[1], 1, true) then
            r = r:gsub(esc_pat(p[1]), p[2])
        end
    end
    T_cache[s] = r
    return r
end

-- Localized ON / OFF label for a boolean state.
local function on_off(state)
    return state and T("ON") or T("OFF")
end

-- Translate only quoted strings, keeps command syntax intact.
local function T_command(s)
    if not s or s == "" then return s end
    return (s:gsub('"([^"]*)"', function(inner)
        if inner == "" then return '""' end
        return '"' .. T(inner) .. '"'
    end))
end

rebuild_dicts()

-- ------------------------------------------------------------
-- Available languages
-- ------------------------------------------------------------
local AVAILABLE_LANGS = {}

local function load_languages()
    local defaults = { "en", "es" }
    local f = io.open(getroot() .. "/data/lang/language_list.dat", "r")
    if not f then
        msg.warn("MSC overlay: language_list.dat not found, using defaults")
        return defaults
    end
    local langs = {}
    for line in f:lines() do
        local clean = trim(line:gsub("^\239\187\191", ""))
        if clean ~= "" and not clean:match("^#") then
            langs[#langs + 1] = clean
        end
    end
    f:close()
    if #langs == 0 then
        msg.warn("MSC overlay: language_list.dat empty, using defaults")
        return defaults
    end
    msg.info("MSC overlay: loaded " .. #langs .. " languages from language_list.dat")
    return langs
end

AVAILABLE_LANGS = load_languages()

local function next_language(current)
    if #AVAILABLE_LANGS == 0 then return "en" end
    for i, l in ipairs(AVAILABLE_LANGS) do
        if l == current then
            local next_i = (i % #AVAILABLE_LANGS) + 1
            return AVAILABLE_LANGS[next_i]
        end
    end
    return AVAILABLE_LANGS[1]
end

-- ------------------------------------------------------------
-- Audio / external
-- ------------------------------------------------------------
local function device_refresh()
    local ok, d = pcall(dofile, getroot() .. "/scripts/usb3.lua")
    device = (ok and type(d) == "table" and tostring(d.video_device or "")) or ""
    if not ok then
        msg.warn("MSC overlay: cannot load scripts/usb3.lua: " .. tostring(d))
    end
end

local function refresh_app_version()
    app_version = "vUnknown"
    local f = io.open(getroot() .. "/mpv.conf", "rb")
    if not f then return end
    for _ = 1, 40 do
        local line = f:read("*l")
        if not line then break end
        local version = line:match("^%s*#%s*[vV]([%d]+[%d%.%-_A-Za-z]*)%s*$")
        if version then
            app_version = "v" .. version
            break
        end
    end
    f:close()
end

local function num(s)
    if not s or s:match("EXCEPTION") or s:match("ERROR") then return nil end
    local out
    for line in s:gmatch("[^\r\n]+") do
        local n = line:match("^%s*(%d+)%s*$")
        if n then out = tonumber(n) end
    end
    return out
end

local function ps(rel, args, cb)
    local a = { "powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass",
                "-File", getroot() .. "/" .. rel }
    for _, v in ipairs(args or {}) do a[#a + 1] = v end
    mp.command_native_async({
        name = "subprocess",
        args = a,
        playback_only = false,
        capture_stdout = true,
        capture_stderr = true,
    }, function(ok, r)
        if cb then cb(ok, r) end
    end)
end

-- Cached: the backend does not change during a session.
local function using_native_audio()
    if cached_native_audio ~= nil then return cached_native_audio end
    local mode = mp.get_property_native("user-data/audio-active-mode")
              or mp.get_property_native("user-data/audio-mode")
    if mode == nil then return false end -- not published yet: do not cache
    cached_native_audio = (mode == "mpv" or mode == "plugin")
    return cached_native_audio
end

-- Refresh audio state. attempt > 1 = retry loop (ffplay not ready yet).
local function audio_refresh(attempt, force)
    audio_refreshed = true
    attempt = attempt or 1
    audio.version = audio.version + 1
    local current_version = audio.version
    audio.pending = true

    if using_native_audio() then
        mp.commandv("script-message-to", "msc_audio", "msc-audio-refresh")
        audio.muted = mp.get_property_bool("mute", false)
        audio.boost = tonumber(mp.get_property_native("user-data/audio-boost")) or 100
        if audio.volume == nil then
            audio.volume = math.floor((mp.get_property_number("volume") or 100) + 0.5)
        end
        audio.pending = false
        if visible then render() end
        if edge_visible then edge_render() end
        return
    end

    if not force and attempt == 1 then
        local now = mp.get_time()
        if now - audio_last_ffplay_refresh < AUDIO_REFRESH_CACHE then
            audio.pending = false
            if visible then render() end
            if edge_visible then edge_render() end
            return
        end
        audio_last_ffplay_refresh = now
    end

    ps("data/ffplayvol.ps1", { "get", "ffplay" }, function(ok, r)
        if current_version ~= audio.version then return end
        local n = ok and r and num(r.stdout)
        if not n and attempt < 8 and (visible or edge_visible) then
            mp.add_timeout(0.5, function()
                if visible or edge_visible then audio_refresh(attempt + 1, force) end
            end)
            return
        end
        if n then audio.volume = n end
        ps("data/ffplayboost.ps1", { "get" }, function(ok2, r2)
            if current_version ~= audio.version then return end
            local b = ok2 and r2 and num(r2.stdout)
            if b then audio.boost = b end
            audio.pending = false
            if visible then render() end
            if edge_visible then edge_render() end
        end)
    end)
end

-- Debounced senders: collapse rapid drags into a single PowerShell call.
local function schedule_volume_send(value)
    if volume_debounce then volume_debounce:kill(); volume_debounce = nil end
    if using_native_audio() then
        mp.set_property_number("volume", value)
        mp.set_property("user-data/audio-volume", tostring(value))
        return
    end
    volume_debounce = mp.add_timeout(0.4, function()
        volume_debounce = nil
        ps("data/ffplayvol.ps1", { "set", "ffplay", tostring(value) })
    end)
end

local function schedule_boost_send(value)
    if boost_debounce then boost_debounce:kill(); boost_debounce = nil end
    boost_debounce = mp.add_timeout(0.5, function()
        boost_debounce = nil
        if using_native_audio() then
            mp.commandv("script-message-to", "audio_mode", "audio-boost-set", tostring(value))
        else
            ps("data/ffplayboost.ps1", { "set", tostring(value) })
        end
    end)
end

local function volset(v)
    if type(v) ~= "number" then return end
    v = math.floor(math.max(0, math.min(100, v)) + 0.5)
    audio.volume = v
    if visible then request_render() end
    schedule_volume_send(v)
end

local function boostset(v)
    if type(v) ~= "number" then return end
    v = math.max(100, math.min(BOOST, v))
    if v == audio.boost then return end
    audio.boost = v
    if visible then request_render() end
    schedule_boost_send(v)
end

local function mute()
    if using_native_audio() then
        mp.commandv("script-message-to", "audio_mode", "audio-mute")
        return
    end
    ps("data/ffplayvol.ps1", { "togglemute", "ffplay" }, function(ok, r)
        if ok and r then
            audio.muted = not (r.stdout or ""):match("unmuted")
        end
        if visible then render() end
    end)
end

-- ------------------------------------------------------------
-- Clean All
-- ------------------------------------------------------------
local function cleanall()
    -- Ask the helper scripts to clean their own state.
    mp.commandv("script-message", "clear-bezel", "silent")
    mp.commandv("script-message", "clear-crop", "silent")
    mp.commandv("script-message", "clear-addon-shaders", "silent")

    -- Deliberately NOT touched: the input resolution, and the filter chain
    -- ("vf set ''" would destroy the @msc_fullrgb label and break Full RGB / HDR).
    mp.commandv("change-list", "glsl-shaders", "clr", "")
    mp.set_property("deband", "no")
    mp.set_property("user-data/active_shader", "none")
    mp.set_property("user-data/active_shape", "none")
    mp.set_property("window-scale", 1.0)
    mp.set_property("video-rotate", 0)
    mp.set_property("geometry", "50%:50%")
    mp.set_property("border", "no")
    mp.set_property("title-bar", "no")
    mp.set_property("ontop", "no")
    mp.set_property("video-aspect-override", "16:9")

    -- Reset colors (HDR-aware, handled by sdrtohdr_convert.lua).
    mp.commandv("script-message", "clean-all-colors")

    osd(T("CLEAN ALL"))
end

-- ------------------------------------------------------------
-- menu.conf parsing
-- ------------------------------------------------------------
-- Split raw label into (icon, label). Icon = leading non-alphanumerics.
local function split_icon_label(s)
    s = trim(s or "")
    local first = s:find("[%a%d]")
    if not first or first == 1 then return "", s end
    local icon  = s:sub(1, first - 1):gsub("%s+$", "")
    local label = s:sub(first):gsub("^%s+", "")
    return icon, label
end

local function checked(s)
    if not s then return nil end
    local p, v = s:match('get%(%s*"([^"]+)"%s*%)%s*==%s*(.-)%s*$')
    if not p then return nil end
    return p, (v:match('^"(.*)"$') or v)
end

-- Guard against nil AND boolean false (tostring(v or "") broke ==false).
local function canon(v)
    if v == nil then return "" end
    if type(v) == "boolean" then
        return v and "yes" or "no"
    end
    v = tostring(v)
    if v == "true" or v == "yes" or v == "1" then return "yes" end
    if v == "false" or v == "no" or v == "0" then return "no" end
    local a, b = v:match("^(%d+%.?%d*):(%d+%.?%d*)$")
    if a then return string.format("%.6g", tonumber(a) / tonumber(b)) end
    local n = tonumber(v)
    return n and string.format("%.6g", n) or v
end

local function check_matches(entry)
    if not entry or not entry.check_property then return false end
    if entry.is_clear then return false end
    local actual = mp.get_property_native(entry.check_property)
    if actual == nil then actual = mp.get_property(entry.check_property) end
    return canon(actual) == canon(entry.check_expected)
end

local function item(body, indent)
    local f = {}
    for q in body:gmatch("[^\t]+") do
        f[#f + 1] = trim(q)
    end
    local raw = f[1] or ""
    local icon, lbl = split_icon_label(raw)
    local lbl_lower = lbl:lower()
    local is_clear = lbl_lower:find("clear", 1, true) ~= nil
                  or lbl_lower:find("clean", 1, true) ~= nil
                  or lbl_lower:find("remove all", 1, true) ~= nil
    local x = {
        raw = raw,
        icon = icon,
        label = T(lbl),
        label_en = lbl,
        is_clear = is_clear,
        key = keyof(raw),
        indent = indent,
        command = nil,
        disabled = false,
        children = {},
    }
    for i = 2, #f do
        if f[i]:sub(1, 8) == "checked=" then
            x.check = f[i]:sub(9)
        elseif f[i]:sub(1, 9) == "disabled=" then
            x.disabled = f[i]:sub(10) == "true"
        elseif not x.command then
            x.command = T_command(f[i])
        end
    end
    return x
end

-- ------------------------------------------------------------
-- Root sections (data/sections.dat)
-- ------------------------------------------------------------
local ROOTS = {}

local function load_roots()
    local defaults = {
        shaders = "grid", shapes = "grid", crops = "grid", bezels = "grid",
        window = "grid", capture = "grid", ["video options"] = "grid",
        audio = "grid", others = "grid",
    }
    local f = io.open(getroot() .. "/data/sections.dat", "r")
    if not f then
        msg.warn("MSC overlay: sections.dat not found, using defaults")
        return defaults
    end
    local roots, count = {}, 0
    for line in f:lines() do
        local clean = trim(line:gsub("^\239\187\191", ""))
        if clean ~= "" and not clean:match("^#") then
            local key, layout = clean:match("^(.-)%s*=%s*([%a%-]+)$")
            if not key then
                key = clean
                layout = "grid"
            end
            layout = layout:lower()
            if layout ~= "grid" and layout ~= "list" and layout ~= "toggle-grid" then
                layout = "grid"
            end
            roots[keyof(key)] = layout
            count = count + 1
        end
    end
    f:close()
    if count == 0 then
        msg.warn("MSC overlay: sections.dat empty, using defaults")
        return defaults
    end
    msg.info("MSC overlay: loaded " .. count .. " sections from sections.dat")
    return roots
end

ROOTS = load_roots()

local function loadconf()
    local tries = {}
    local opt = mp.get_opt and mp.get_opt("menu-conf")
    if opt and opt ~= "" then tries[#tries + 1] = opt end
    if mp.find_config_file then
        local p = mp.find_config_file("menu.conf")
        if p then tries[#tries + 1] = p end
    end
    tries[#tries + 1] = getroot() .. "/menu.conf"
    for _, p in ipairs(tries) do
        if not p:match("^%a:[/\\]") then p = getroot() .. "/" .. p end
        local f = io.open(p, "rb")
        if f then
            local s = f:read("*a")
            f:close()
            if s and #s > 0 then
                msg.info("MSC overlay: menu.conf loaded: " .. p)
                return s
            end
        end
    end
    msg.error("MSC overlay: menu.conf not found")
    return nil
end

local function parseconf()
    local s = loadconf()
    if not s then return {} end
    local out, cur = {}, nil
    for line in s:gmatch("[^\r\n]+") do
        if not line:match("^%s*$") then
            local body = line:gsub("^[ \t]+", "")
            local lead = line:sub(1, #line - #body)
            local ind = 0
            for i = 1, #lead do
                ind = ind + (lead:sub(i, i) == "\t" and 4 or 1)
            end
            local x = item(body, ind)
            if ind == 0 and not x.command and ROOTS[x.key] then
                cur = { name = x.raw, key = x.key, items = {} }
                out[#out + 1] = cur
            elseif cur then
                cur.items[#cur.items + 1] = x
            end
        end
    end
    return out
end

local function hierarchy(items)
    local rootnode = { indent = -1, children = {} }
    local st = { rootnode }
    for _, x in ipairs(items) do
        while #st > 1 and x.indent <= st[#st].indent do
            table.remove(st)
        end
        st[#st].children[#st[#st].children + 1] = x
        if not x.command then
            st[#st + 1] = x
        end
    end
    return rootnode.children
end

-- Commands that close the overlay immediately after running.
local function is_close_after_command(c)
    if not c then return false end
    local lower = c:lower()
    if lower == "screenshot" or lower:match("^screenshot%s") then
        return true
    end
    if lower:match("^script%-message%s+msc%-screenshot") then
        return true
    end
    if lower:find("screenshot%s+window") or lower:match("^script%-message%s+msc%-window%-screenshot") then
        return true
    end
    if lower:find("autocompress", 1, true) and lower:find("toggle%-record") then
        return true
    end
    if lower:find("toggle%-stats") then
        return true
    end
    return false
end

local function card(x, state)
    if x.disabled or not x.command then return nil end
    local property, expected = checked(x.check)
    if property and not state.prop then state.prop = property end
    local display_value = nil
    if property then
        local normalized = canon(expected)
        if tostring(expected):find("&&", 1, true) then
            display_value = T("OFF")
        elseif normalized == "yes" then
            display_value = T("ON")
        elseif normalized == "no" then
            display_value = T("OFF")
        else
            display_value = normalized
        end
    end
    return {
        label = x.label,
        label_en = x.label_en or x.label,
        icon = x.icon,
        is_clear = x.is_clear or false,
        sub = display_value,
        id = property and canon(expected) or nil,
        check_property = property,
        check_expected = expected,
        run = cmd(x.command),
        close_after = is_close_after_command(x.command),
    }
end

local function collect(xs, into, state)
    for _, x in ipairs(xs or {}) do
        if x.command then
            local c = card(x, state)
            if c then into[#into + 1] = c end
        end
        if #x.children > 0 then collect(x.children, into, state) end
    end
end

-- BEZELS tabs: level 1 = tabs, level 2 = subtabs (from disabled nodes).
local function bezel_tabs(xs)
    local groups, all, state = {}, {}, { prop = nil }

    local function make_group(x)
        local g = { name = x.label, key = x.key }
        local direct_cards = {}
        local subtabs_list = {}

        for _, child in ipairs(x.children or {}) do
            if child.disabled and not child.command then
                local sub = { name = child.label, key = child.key, cards = {} }
                collect(child.children, sub.cards, state)
                if #sub.cards > 0 then
                    subtabs_list[#subtabs_list + 1] = sub
                end
            elseif child.command then
                local p, v = checked(child.check)
                local clear = p and (canon(v) == "none" or v == "")
                if not clear then
                    local c = card(child, state)
                    if c then direct_cards[#direct_cards + 1] = c end
                end
            end
        end

        if #subtabs_list > 0 then
            g.subtabs = subtabs_list
        else
            g.cards = direct_cards
        end
        return g
    end

    for _, x in ipairs(xs) do
        if x.disabled and not x.command then
            local g = make_group(x)
            if (g.cards and #g.cards > 0) or (g.subtabs and #g.subtabs > 0) then
                groups[#groups + 1] = g
            end
        elseif x.command then
            -- Loose cards at section root only appear in the "All" tab.
            local c = card(x, state)
            if c then all[#all + 1] = c end
        end
    end

    local out = {}
    if #all > 0 then out[#out + 1] = { name = T("All"), key = "all", cards = all } end
    for _, g in ipairs(groups) do
        out[#out + 1] = g
    end
    return out, state.prop
end

local function window_tabs(xs)
    local WG = {
        { "size", T("SIZE") },
        { "position", T("POSITION") },
        { "rotation", T("ROTATION") },
        { "other options", T("OTHER OPTIONS") },
        { "window extras", T("WINDOW EXTRAS") },
    }
    local g, order = {}, {}
    for _, z in ipairs(WG) do
        g[z[1]] = { name = z[2], key = z[1], cards = {} }
        order[#order + 1] = z[1]
    end
    local cur, state = nil, { prop = nil }
    local function walk(x)
        local k = x.key
        if g[k] then
            cur = g[k]
        elseif k == "always on top" or k == "stretch window" or k == "mini mode" then
            cur = g["window extras"]
            local c = card(x, state)
            if c then cur.cards[#cur.cards + 1] = c end
        elseif x.command and cur then
            local c = card(x, state)
            if c then cur.cards[#cur.cards + 1] = c end
        end
        for _, q in ipairs(x.children) do walk(q) end
    end
    for _, x in ipairs(xs) do walk(x) end
    local out = {}
    for _, k in ipairs(order) do
        if #g[k].cards > 0 then out[#out + 1] = g[k] end
    end
    return out, state.prop
end

local function generic_tabs(xs)
    local out, flat, state = {}, {}, { prop = nil }
    for _, x in ipairs(xs) do
        if not x.command and #x.children > 0 then
            local g = { name = x.label, key = x.key }
            local direct_cards = {}
            local subtabs_list = {}

            for _, child in ipairs(x.children) do
                if child.disabled and not child.command then
                    local sub = { name = child.label, key = child.key, cards = {} }
                    collect(child.children, sub.cards, state)
                    if #sub.cards > 0 then
                        subtabs_list[#subtabs_list + 1] = sub
                    end
                elseif child.command then
                    local c = card(child, state)
                    if c then direct_cards[#direct_cards + 1] = c end
                elseif not child.disabled and #child.children > 0 then
                    collect(child.children, direct_cards, state)
                end
            end

            if #subtabs_list > 0 then
                g.subtabs = subtabs_list
                if #direct_cards > 0 then
                     table.insert(subtabs_list, 1, { name = T("All"), key = "all", cards = direct_cards })
                end
            else
                g.cards = direct_cards
            end

            if (g.cards and #g.cards > 0) or (g.subtabs and #g.subtabs > 0) then
                out[#out + 1] = g
            end
        elseif x.command then
            flat[#flat + 1] = x
        end
    end
    if #flat > 0 then
        local cs = {}
        collect(flat, cs, state)
        if #cs > 0 then table.insert(out, 1, { name = T("All"), key = "all", cards = cs }) end
    end
    return out, state.prop
end

local function list_rows(xs, state)
    local out = {}
    state = state or { prop = nil }
    for _, x in ipairs(xs) do
        if x.command and not x.disabled then
            local c = card(x, state)
            if c then
                out[#out + 1] = {
                    label = c.label,
                    label_en = c.label_en,
                    icon = c.icon,
                    is_clear = c.is_clear,
                    kind = "action",
                    run = c.run,
                    id = c.id,
                    check_property = c.check_property,
                    check_expected = c.check_expected,
                }
            end
        elseif x.label ~= "" then
            out[#out + 1] = { label = x.label, kind = "head" }
        end
        if #x.children > 0 then
            local sub = list_rows(x.children, state)
            for _, r in ipairs(sub) do out[#out + 1] = r end
        end
    end
    return out
end

-- ------------------------------------------------------------
-- Section model
-- ------------------------------------------------------------
local SECTIONS = {}

-- Forward declaration (build_quick_section captures this).
local toggle_language

-- sub_en may be a static string or a function (evaluated at render time).
local function quickcard(en_label, run, sub_en, close_after, icon, check_prop, check_exp)
    return {
        label = T(en_label),
        sub = type(sub_en) == "function" and sub_en or T(sub_en or "Quick"),
        id = en_label,
        run = run,
        close_after = close_after or false,
        icon = icon,
        check_property = check_prop,
        check_expected = check_exp,
    }
end

local function build_quick_section()
    local m = {
        name = "\u{26A1}\u{FE0F} " .. T("Quick"),
        key_en = "quick",
        layout = "quick",
        flat = true,
        tabs = {
            {
                name = T("HELP"),
                cards = {
                    quickcard("Check Latest MSC Version",
                              cmd("script-message check-version"), "Help", false,
                              "\u{1F504}"),
                    quickcard("Open MPV-SW-Capture Website",
                        cmd('run cmd /c start "" "https://tyras-sw.github.io/MPV-SW-Capture/"'),
                              "Help", false,
                              "\u{1F3E0}"),
                    quickcard("MPV-SW-Capture Discord",
                        cmd("run explorer https://discord.gg/PaVutUUK9U"),
                              "Help", false,
                              "\u{1F4AC}"),
                },
            },
            {
                name = T("SETTINGS"),
                cards = {
                    quickcard("Hide OSD Messages",
                              cmd("script-message toggle-osd"), "Help", false,
                              "\u{1F648}", "osd-duration", 0),
                    (function()
                        local cur = current_lang_code()
                        local target = next_language(cur)
                        return quickcard("Switch Language", toggle_language,
                                         "-> " .. target:upper(), false,
                                         "\u{1F310}")
                    end)(),
                    quickcard("Keep Menu Open",
                              toggle_auto_hide_disabled,
                              function()
                                  return on_off(mp.get_property_bool("user-data/auto_hide_disabled", false))
                              end,
                              false,
                              "\u{1F4CC}", "user-data/auto_hide_disabled", true),
                },
            },
            {
                name = T("VIDEO OPTIONS"),
                cards = {
                    quickcard("Convert SDR to HDR", cmd("script-message toggle-sdr-to-hdr"),
                              function()
                                  return on_off(mp.get_property("user-data/sdr_to_hdr", "no") == "yes")
                              end,
                              false,
                              "\u{1F7E1}", "user-data/sdr_to_hdr", "yes"),
                    quickcard("Change to Auto ICC Profile",
                              cmd("cycle icc-profile-auto"),
                              function()
                                  return on_off(mp.get_property_bool("icc-profile-auto", false))
                              end,
                              false,
                              "\u{1F3A8}", "icc-profile-auto", true),

                    quickcard("Toggle Full RGB (0-255)",
                              cmd("script-message toggle-full-rgb"),
                              function()
                                  local v = mp.get_property_native("user-data/full_rgb")
                                  return on_off(canon(v) == "yes")
                              end,
                              false,
                              "\u{1F5A5}", "user-data/full_rgb", "yes"),
                },
            },
            {
                name = T("OTHER OPTIONS"),
                cards = {
                    quickcard("Toggle Input Resolution",
                              function()
                                  local idx = get_effective_res_idx()
                                  local next_idx = (idx % #resolutions) + 1
                                  mp.set_property("user-data/capture_resolution", resolutions[next_idx].val)
                                  mp.command(resolutions[next_idx].cmd)
                              end,
                              function()
                                  return resolutions[get_effective_res_idx()].label
                              end,
                              false,
                              "\u{1F5A5}"),

                    quickcard("Info Stream",
                              cmd("script-message toggle-stats"), "Help", true,
                              "\u{2139}\u{FE0F}"),
                    quickcard("Stretch Window",
                              cmd("cycle-values video-aspect-override 2.35:1 16:9"), "Other", false,
                              "\u{2194}", "video-aspect-override", 2.35),
                },
            },
        },
    }
    m.flat_cards = {}
    for _, t in ipairs(m.tabs) do
        for _, q in ipairs(t.cards) do
            m.flat_cards[#m.flat_cards + 1] = q
        end
    end
    return m
end

-- Hidden section (no sidebar row). Opened with the MENU OPTIONS button.
-- Tabs: THEMES (color themes) and SETTINGS (menu settings).
local function build_themes_section()
    local cards = {}
    for _, name in ipairs(THEME_ORDER) do
        local th = THEMES[name]
        local colours = {}
        for _, k in ipairs(swatch_keys(th)) do
            colours[#colours + 1] = hex_to_ass(th.colors[k] or THEMES.default.colors[k])
        end
        cards[#cards + 1] = {
            label = T(th.label),
            sub = T(th.desc),
            id = "theme:" .. name,
            icon = th.icon,
            swatch = colours,
            check_property = "user-data/msc_theme",
            check_expected = name,
            close_after = false,
            run = function() apply_theme(name, true) end,
        }
    end
    local setting_cards = {
        quickcard("Keep Menu Open",
                  toggle_auto_hide_disabled,
                  function()
                      return on_off(mp.get_property_bool("user-data/auto_hide_disabled", false))
                  end,
                  false,
                  "\u{1F4CC}", "user-data/auto_hide_disabled", true),
        quickcard("Disable Date Themes",
                  toggle_seasonal_disabled,
                  function()
                      return on_off(mp.get_property_bool("user-data/seasonal_themes_disabled", false))
                  end,
                  false,
                  "\u{1F4C5}", "user-data/seasonal_themes_disabled", true),
    }
    return {
        name = T("MENU OPTIONS"),
        key_en = "themes",
        layout = "grid",
        hidden = true,
        tabs = {
            {
                name = T("THEMES"),
                key = "themes",
                cards = cards,
                description = AS["DESC_MENU_OPTIONS_THEMES"]
                    or T("THEMES|Pick a theme for this menu. It is remembered between sessions."),
            },
            {
                name = T("SETTINGS"),
                key = "settings",
                cards = setting_cards,
                description = AS["DESC_MENU_OPTIONS_SETTINGS"]
                    or T("SETTINGS|Menu settings. Change options that only affect this menu."),
            },
        },
    }
end

local function rebuild_sections()
    local new = {}
    new[1] = build_quick_section()

    for _, d in ipairs(parseconf()) do
        d.items = hierarchy(d.items)
        local tabs2, prop
        if d.key == "bezels" then
            tabs2, prop = bezel_tabs(d.items)
        elseif d.key == "window" then
            tabs2, prop = window_tabs(d.items)
        else
            tabs2, prop = generic_tabs(d.items)
        end
        local m
        local root_layout = ROOTS[d.key] or "grid"
        local use_grid = (root_layout ~= "list")
        if #tabs2 > 0 and use_grid then
            m = { name = T(d.name), key_en = d.key, layout = "grid", tabs = tabs2 }
            local n = 0
            for _, g in ipairs(tabs2) do
                if g.cards then n = n + #g.cards end
                if g.subtabs then
                    for _, sub in ipairs(g.subtabs) do n = n + #sub.cards end
                end
            end
            m.badge = function() return tostring(n) end
        else
            local st = { prop = nil }
            local r = list_rows(d.items, st)
            prop = prop or st.prop
            m = { name = T(d.name), key_en = d.key, rows = function() return r end }
            local n = 0
            for _, q in ipairs(r) do if q.kind ~= "head" then n = n + 1 end end
            m.badge = function() return tostring(n) end
        end
        if d.key == "audio" then
            local audio_tabs, audio_prop = generic_tabs(d.items)
            m = {
                name = T(d.name),
                key_en = d.key,
                layout = "grid",
                tabs = audio_tabs,
                badge = function()
                    local n = 0
                    for _, g in ipairs(audio_tabs) do n = n + #g.cards end
                    return tostring(n)
                end,
            }
            if audio_prop then
                local p = audio_prop
                m.active = function() return canon(mp.get_property(p)) end
            end
        end
        if prop and d.key ~= "audio" then
            local p = prop
            m.active = function() return canon(mp.get_property(p)) end
        end

        -- Footer description from DESC_<SECTION>; per-tab from DESC_<SECTION>_<TAB>.
        do
            local section_key = "DESC_" .. d.key:upper():gsub(" ", "_")
            local section_desc = AS[section_key]
            if section_desc and section_desc ~= "" then
                m.description = section_desc
            end
            if m.tabs then
                for _, tab in ipairs(m.tabs) do
                    local tab_key = (tab.key or ""):upper():gsub(" ", "_")
                    if tab_key ~= "" then
                        local tab_desc = AS[section_key .. "_" .. tab_key]
                        if tab_desc and tab_desc ~= "" then
                            tab.description = tab_desc
                        elseif section_desc and section_desc ~= "" then
                            tab.description = section_desc
                        end
                    elseif section_desc and section_desc ~= "" then
                        tab.description = section_desc
                    end
                end
            end
        end
        new[#new + 1] = m
    end

    new[#new + 1] = build_themes_section()
    THEMES_IDX = #new

    SECTIONS = new
end

-- ------------------------------------------------------------
-- Language switcher (used by a Quick card).
-- ------------------------------------------------------------
local function reload_and_keep_state()
    cached_lang_code = nil

    -- Save current UI state to restore it after reload
    local saved_tabs = {}
    local saved_subtabs = {}
    for sec, ti in pairs(tabs) do saved_tabs[sec] = ti end
    for sec, sti in pairs(subtabs) do saved_subtabs[sec] = sti end
    local saved_cursor = cursor

    rebuild_dicts()
    AVAILABLE_LANGS = load_languages()
    ROOTS = load_roots()
    rebuild_sections()

    -- Restore UI state
    tabs = saved_tabs
    subtabs = saved_subtabs

    if section > #SECTIONS then section = 1 end

    -- Bounds check tabs/subtabs to prevent errors if translations change the layout
    local s = SECTIONS[section]
    if s and s.tabs then
        tabs[section] = tabs[section] or 1
        if tabs[section] > #s.tabs then tabs[section] = 1 end

        local g = s.tabs[tabs[section]]
        if g and g.subtabs then
            subtabs[section] = subtabs[section] or 1
            if subtabs[section] > #g.subtabs then subtabs[section] = 1 end
        end
    end

    -- Bounds check cursor to prevent errors
    cursor = saved_cursor
    if s then
        if s.flat then
            if cursor > #s.flat_cards then cursor = 1 end
        elseif s.tabs then
            local ti = tabs[section] or 1
            local g = s.tabs[ti]
            local cards = nil
            if g.subtabs then
                local sti = subtabs[section] or 1
                cards = g.subtabs[sti].cards
            else
                cards = g.cards
            end
            if cards and cursor > #cards then cursor = 1 end
        elseif s.rows then
            local r = s.rows()
            if cursor > #r then cursor = 1 end
        else
            cursor = 1
        end
    else
        cursor = 1
    end
end

local function set_language_and_reload(new_lang)
    local path = getroot() .. "/data/lang/OSDLang.dat"
    local f = io.open(path, "w")
    if not f then
        msg.warn("MSC overlay: cannot write " .. path)
        return
    end
    f:write(new_lang)
    f:close()

    reload_and_keep_state()
    mp.command("script-message reload-osd-messages")
    render()
end

function toggle_language()
    local cur = current_lang_code()
    local target = next_language(cur)
    set_language_and_reload(target)
end

rebuild_sections()

-- ------------------------------------------------------------
-- Auto-hide (SHADERS / SHAPES / CROPS / BEZELS only)
-- ------------------------------------------------------------
local function is_auto_hide_section(s)
    local k = s and s.key_en or ""
    return k == "shaders" or k == "shapes" or k == "crops" or k == "bezels"
end

local function cancel_hide_timer()
    if hide_timer then
        hide_timer:kill()
        hide_timer = nil
    end
end

local function schedule_show(delay)
    cancel_hide_timer()
    hide_timer = mp.add_timeout(delay, function()
        hide_timer = nil
        if not visible then show() end
    end)
end

local function trigger_auto_hide()
    if auto_hide_disabled then return end
    local s = SECTIONS[section]
    if is_auto_hide_section(s) then
        cancel_hide_timer()
        if visible then
            hide()
            schedule_show(3.0)
        end
    end
end

-- ------------------------------------------------------------
-- Drawing helpers
-- ------------------------------------------------------------
local function rect(a, x, y, w, h, colour, alpha)
    a:new_event()
    a:append(string.format("{\\pos(0,0)\\bord0\\shad0\\1c&H%s&\\1a&H%02X&}", colour, alpha or 0))
    a:draw_start()
    a:rect_cw(x, y, x + w, y + h)
    a:draw_stop()
end

local function text(a, x, y, s, colour, size, bold, align)
    a:new_event()
    a:append(string.format(
        "{\\pos(%.1f,%.1f)\\an%d\\bord0\\shad0\\1c&H%s&\\fs%.1f\\b%d\\fnSegoe UI}",
        x, y, align or 4, colour, size, bold and 1 or 0))
    local str = tostring(s)
    if str:find("[\\{}]") then
        str = str:gsub("\\", "\\\\"):gsub("{", "\\{"):gsub("}", "\\}")
    end
    a:append(str)
end

-- No brace escaping: only for fully script-controlled strings (inline tags).
local function text_raw(a, x, y, s, size, bold, align)
    a:new_event()
    a:append(string.format(
        "{\\pos(%.1f,%.1f)\\an%d\\bord0\\shad0\\fs%.1f\\b%d\\fnSegoe UI}",
        x, y, align or 4, size, bold and 1 or 0))
    a:append(tostring(s))
end

local function cross(a, x, y, r, t, colour)
    local st = string.format("{\\pos(0,0)\\bord0\\shad0\\1c&H%s&}", colour)
    a:new_event()
    a:append(st)
    a:draw_start()
    a:move_to(x - r, y - r + t)
    a:line_to(x - r + t, y - r)
    a:line_to(x + r, y + r - t)
    a:line_to(x + r - t, y + r)
    a:draw_stop()
    a:new_event()
    a:append(st)
    a:draw_start()
    a:move_to(x - r, y + r - t)
    a:line_to(x - r + t, y + r)
    a:line_to(x + r, y - r + t)
    a:line_to(x + r - t, y - r)
    a:draw_stop()
end

local function check_icon(a, x, y, size, colour)
    local t = math.max(1.4 * sx, size * 0.12)
    local x1 = x - size * 0.48
    local y1 = y + size * 0.02
    local x2 = x - size * 0.12
    local y2 = y + size * 0.34
    local x3 = x + size * 0.52
    local y3 = y - size * 0.42
    local style = string.format("{\\pos(0,0)\\bord0\\shad0\\c&H%s&}", colour)
    a:new_event()
    a:append(style)
    a:draw_start()
    a:move_to(x1, y1)
    a:line_to(x1 + t, y1 - t)
    a:line_to(x2, y2 - t)
    a:line_to(x3, y3 + t)
    a:line_to(x3 + t, y3 + t * 2)
    a:line_to(x2, y2 + t)
    a:line_to(x1 - t, y1 + t)
    a:draw_stop()
end

local function lcd_icon(a, x, y, on)
    local c = on and C.accent or C.faint
    local w = 24 * sx
    local h = 16 * sy
    rect(a, x - w / 2, y - h / 2, w, h, c, 0x70)
    rect(a, x - w / 2 + 2 * sx, y - h / 2 + 2 * sy, w - 4 * sx, h - 4 * sy, C.track, 0x18)
    rect(a, x - 5 * sx, y + h / 2 + 2 * sy, 10 * sx, 2 * sy, c, 0x40)
end

-- Force color emoji variant on arrows/shapes (Windows picks text by default).
local function force_emoji_presentation(icon)
    if not icon or icon == "" then return icon end

    local cached = _emoji_cache[icon]
    if cached then return cached end

    local function has_emoji_variant(cp)
        return (cp >= 0x2190 and cp <= 0x21FF)
            or (cp >= 0x25A0 and cp <= 0x25FF)
            or (cp >= 0x2600 and cp <= 0x26FF)
            or (cp >= 0x2B00 and cp <= 0x2BFF)
    end

    local out = {}
    local i, n = 1, #icon
    while i <= n do
        local b1 = icon:byte(i)
        local len, cp
        if b1 < 0x80 then len, cp = 1, b1
        elseif b1 < 0xE0 then len, cp = 2, b1 - 0xC0
        elseif b1 < 0xF0 then len, cp = 3, b1 - 0xE0
        else len, cp = 4, b1 - 0xF0 end
        for k = 1, len - 1 do
            local bk = icon:byte(i + k)
            cp = cp * 0x40 + (bk - 0x80)
        end
        out[#out + 1] = icon:sub(i, i + len - 1)

        -- Skip if U+FE0F already present.
        local next_i = i + len
        local has_vs16 =
            (next_i + 2 <= n)
            and icon:byte(next_i)     == 0xEF
            and icon:byte(next_i + 1) == 0xB8
            and icon:byte(next_i + 2) == 0x8F

        if has_emoji_variant(cp) and not has_vs16 then
            out[#out + 1] = "\u{FE0F}"
        end
        i = next_i
    end
    _emoji_cache[icon] = table.concat(out)
    return _emoji_cache[icon]
end

-- Window-position glyphs -> direction codes (multiple map to same dir).
local POSITION_DIR = {
    ["\u{2196}"]         = "nw",
    ["\u{2191}"]         = "n",
    ["\u{2197}"]         = "ne",
    ["\u{2190}"]         = "w",
    ["\u{2190}\u{25A0}"] = "w",
    ["\u{25A0}"]         = "center",
    ["\u{2192}"]         = "e",
    ["\u{25A0}\u{2192}"] = "e",
    ["\u{2199}"]         = "sw",
    ["\u{2193}"]         = "s",
    ["\u{2198}"]         = "se",
}

local DIR_UNIT = {
    n  = { 0, -1 }, s  = { 0,  1 },
    e  = { 1,  0 }, w  = {-1,  0 },
    ne = { 0.7071, -0.7071 }, nw = {-0.7071, -0.7071 },
    se = { 0.7071,  0.7071 }, sw = {-0.7071,  0.7071 },
}

-- Rounded square + bold arrow, unified look for all 9 positions.
local function draw_position_icon(a, x, y, dir, square_colour)
    local size = 24 * sx
    local r = size * 0.5
    local k = size * 0.1

    a:new_event()
    a:append(string.format("{\\pos(0,0)\\bord0\\shad0\\1c&H%s&}", square_colour))
    a:draw_start()
    a:move_to(x - r + k, y - r)
    a:line_to(x + r - k, y - r)
    a:line_to(x + r,     y - r + k)
    a:line_to(x + r,     y + r - k)
    a:line_to(x + r - k, y + r)
    a:line_to(x - r + k, y + r)
    a:line_to(x - r,     y + r - k)
    a:line_to(x - r,     y - r + k)
    a:draw_stop()

    if dir == "center" then
        local d = size * 0.15
        a:new_event()
        a:append(string.format("{\\pos(0,0)\\bord0\\shad0\\1c&H%s&}", C.hi))
        a:draw_start()
        a:move_to(x - d, y - d)
        a:line_to(x + d, y - d)
        a:line_to(x + d, y + d)
        a:line_to(x - d, y + d)
        a:draw_stop()
        return
    end

    local v = DIR_UNIT[dir]
    local dx, dy = v[1], v[2]
    local px, py = -dy, dx

    local shaft_len = size * 0.44
    local half_w    = size * 0.08
    local head_len  = size * 0.3
    local head_w    = size * 0.2

    local tx, ty = x + dx * shaft_len, y + dy * shaft_len
    local bx, by = x - dx * shaft_len * 0.55, y - dy * shaft_len * 0.55
    local hx, hy = tx - dx * head_len, ty - dy * head_len

    a:new_event()
    a:append(string.format("{\\pos(0,0)\\bord0\\shad0\\1c&H%s&}", C.hi))
    a:draw_start()
    a:move_to(bx + px * half_w, by + py * half_w)
    a:line_to(hx + px * half_w, hy + py * half_w)
    a:line_to(hx - px * half_w, hy - py * half_w)
    a:line_to(bx - px * half_w, by - py * half_w)
    a:draw_stop()

    a:new_event()
    a:append(string.format("{\\pos(0,0)\\bord0\\shad0\\1c&H%s&}", C.hi))
    a:draw_start()
    a:move_to(tx, ty)
    a:line_to(hx + px * head_w, hy + py * head_w)
    a:line_to(hx - px * head_w, hy - py * head_w)
    a:draw_stop()
end

local function draw_card_icon(a, x, y, q, on, sel)
    if q and q.icon and q.icon ~= "" then
        local dir = POSITION_DIR[q.icon]
        if dir then
            local square = (on or sel) and C.accent or C.faint
            draw_position_icon(a, x, y, dir, square)
            return
        end
        local c = (on or sel) and C.hi or C.text
        text(a, x, y, force_emoji_presentation(q.icon), c, 28 * sx, false, 5)
    else
        lcd_icon(a, x, y, on)
    end
end

local function trash_icon(a, x, y, colour)
    local st = string.format("{\\pos(0,0)\\bord0\\shad0\\1c&H%s&}", colour)
    a:new_event()
    a:append(st)
    a:draw_start()
    local w = 12 * sx
    local h = 14 * sy
    a:move_to(x - w / 2, y + h / 2)
    a:line_to(x + w / 2, y + h / 2)
    a:line_to(x + w / 2 - 2 * sx, y - h / 2 + 2 * sy)
    a:line_to(x - w / 2 + 2 * sx, y - h / 2 + 2 * sy)
    a:draw_stop()
    a:new_event()
    a:append(st)
    a:draw_start()
    a:move_to(x - w / 2 - 2 * sx, y - h / 2)
    a:line_to(x + w / 2 + 2 * sx, y - h / 2)
    a:draw_stop()
    a:new_event()
    a:append(st)
    a:draw_start()
    a:move_to(x - 4 * sx, y - h / 2)
    a:line_to(x - 4 * sx, y - h / 2 - 3 * sy)
    a:line_to(x + 4 * sx, y - h / 2 - 3 * sy)
    a:line_to(x + 4 * sx, y - h / 2)
    a:draw_stop()
end

-- Small 2x2 color grid (MENU OPTIONS button). Shows the same 4 colors, in the same
-- order, as the swatch of the theme card; follows the theme that is actually drawn.
local function themes_icon(a, x, y)
    local s, g = 6 * sx, 2 * sx
    local x0, y0 = x - s - g / 2, y - s - g / 2
    local keys = swatch_keys(THEMES[effective_theme(current_theme)])
    local cols = {}
    for i, k in ipairs(keys) do cols[i] = C[k] end
    -- thin outline (same as the card swatch) so the panel color stays visible
    a:new_event()
    a:append(string.format("{\\pos(0,0)\\bord0\\shad0\\1c&H%s&\\1a&H90&}", C.hi))
    a:draw_start()
    for i = 1, #cols do
        local cx0 = x0 + ((i - 1) % 2) * (s + g)
        local cy0 = y0 + math.floor((i - 1) / 2) * (s + g)
        a:rect_cw(cx0 - 1, cy0 - 1, cx0 + s + 1, cy0 + s + 1)
    end
    a:draw_stop()
    for i, col in ipairs(cols) do
        local cx0 = x0 + ((i - 1) % 2) * (s + g)
        local cy0 = y0 + math.floor((i - 1) / 2) * (s + g)
        rect(a, cx0, cy0, s, s, col, 0)
    end
end

-- Built inside its own function: the art code declares many locals, and keeping
-- them out of the main chunk avoids Lua's limit of 200 locals per function.
local draw_season_art, has_season_art
do
local function build_season_art()
-- ------------------------------------------------------------
-- Theme decorations (vector art drawn with ASS shapes)
-- ------------------------------------------------------------
-- Christmas / Halloween / New Year / Midnight / Retro / Cyberpunk get a small
-- illustrated banner (tab row and footer). Everything is plain ASS vector shapes, so
-- it scales sharply with the resolution and needs no external files.
-- Each scene is a list of { dx, ext, fn }: dx = distance (design units) from the
-- right edge to the item's center, ext = half width (used to skip items that do
-- not fit in the free space). fn(a, x, y0, u, avail): x = item center in px,
-- y0 = top of the banner in px, u = pixels per design unit (banner is 48 units tall).
local ART_H = 48      -- banner height in design units
local ART_MAX = 340   -- max banner width in design units
local ART_MIN = 90    -- below this free width nothing is drawn

local function art_style(col, alpha)
    return string.format("{\\pos(0,0)\\bord0\\shad0\\1c&H%s&\\1a&H%02X&}", col, alpha or 0)
end

-- One ASS event with a custom path. fn() appends the sub-paths.
local function art_shape(a, col, alpha, fn)
    a:new_event()
    a:append(art_style(col, alpha))
    a:draw_start()
    fn()
    a:draw_stop()
end

local function path_poly(a, pts)
    a:move_to(pts[1], pts[2])
    for i = 3, #pts, 2 do a:line_to(pts[i], pts[i + 1]) end
end

local function path_ellipse(a, cx, cy, rx, ry)
    local k = 0.5523
    a:move_to(cx + rx, cy)
    a:bezier_curve(cx + rx, cy + ry * k, cx + rx * k, cy + ry, cx, cy + ry)
    a:bezier_curve(cx - rx * k, cy + ry, cx - rx, cy + ry * k, cx - rx, cy)
    a:bezier_curve(cx - rx, cy - ry * k, cx - rx * k, cy - ry, cx, cy - ry)
    a:bezier_curve(cx + rx * k, cy - ry, cx + rx, cy - ry * k, cx + rx, cy)
end

local function path_line(a, x1, y1, x2, y2, t)
    local dx, dy = x2 - x1, y2 - y1
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 0.01 then return end
    local nx, ny = -dy / len * t / 2, dx / len * t / 2
    path_poly(a, { x1 + nx, y1 + ny, x2 + nx, y2 + ny, x2 - nx, y2 - ny, x1 - nx, y1 - ny })
end

-- "Local space" helpers: o = { x, y, s }; coordinates are in design units
-- relative to o.x / o.y and scaled by o.s.
local function lpts(o, pts)
    local t = {}
    for i = 1, #pts, 2 do
        t[i] = o.x + pts[i] * o.s
        t[i + 1] = o.y + pts[i + 1] * o.s
    end
    return t
end
local function lpoly(a, o, pts, col, alpha)
    art_shape(a, col, alpha, function() path_poly(a, lpts(o, pts)) end)
end
local function lellipse(a, o, cx, cy, rx, ry, col, alpha)
    art_shape(a, col, alpha, function()
        path_ellipse(a, o.x + cx * o.s, o.y + cy * o.s, rx * o.s, ry * o.s)
    end)
end
local function star_pts(cx, cy, ro, ri, n, rot)
    local pts = {}
    for i = 0, n * 2 - 1 do
        local r = (i % 2 == 0) and ro or ri
        local ang = rot + i * math.pi / n
        pts[#pts + 1] = cx + r * math.cos(ang)
        pts[#pts + 1] = cy + r * math.sin(ang)
    end
    return pts
end

local function sparkle4(a, o, cx, cy, r, col)
    local q = r * 0.2
    lpoly(a, o, { cx, cy - r, cx + q, cy - q, cx + r, cy, cx + q, cy + q,
                  cx, cy + r, cx - q, cy + q, cx - r, cy, cx - q, cy - q }, col)
end

-- ---------------- Christmas ----------------
local function xmas_tree(a, o)      -- o = base center, ~46 units tall
    lellipse(a, o, 0, 0, 20, 2.6, hex_to_ass("FFFFFF"), 0x58)
    lpoly(a, o, { -2.6, -7, 2.6, -7, 2.6, 0, -2.6, 0 }, hex_to_ass("7A4A24"))
    lpoly(a, o, { -16, -6, 16, -6, 0, -21 }, hex_to_ass("1B7F3C"))
    lpoly(a, o, { -13, -15, 13, -15, 0, -30 }, hex_to_ass("24A04E"))
    lpoly(a, o, { -10, -25, 10, -25, 0, -39 }, hex_to_ass("34C760"))
    -- snow on the tips of the tiers
    lpoly(a, o, { -3.2, -34, 3.2, -34, 0, -39 }, hex_to_ass("F4FBFF"), 0x30)
    lpoly(a, o, { -5.2, -25.8, 5.2, -25.8, 2.8, -30, -2.8, -30 }, hex_to_ass("F4FBFF"), 0x50)
    lpoly(a, o, star_pts(0, -40.5, 5.2, 2.3, 5, -math.pi / 2), hex_to_ass("FFD24A"))
    local orn = {
        { -8, -9, "E63946" }, { 8, -10, "FFD24A" }, { -4, -19, "5AC8FA" },
        { 5, -20, "E63946" }, { -1.5, -31, "FFD24A" }, { 3, -29, "5AC8FA" },
    }
    for _, d in ipairs(orn) do
        lellipse(a, o, d[1], d[2], 1.9, 1.9, hex_to_ass(d[3]))
    end
end

local function xmas_gift(a, o)      -- o = base center
    lellipse(a, o, 0, 0, 12, 2.2, hex_to_ass("FFFFFF"), 0x58)
    lpoly(a, o, { -8, -11, 8, -11, 8, 0, -8, 0 }, hex_to_ass("D62839"))
    lpoly(a, o, { -9, -15, 9, -15, 9, -10.5, -9, -10.5 }, hex_to_ass("A81C2C"))
    lpoly(a, o, { -1.6, -15, 1.6, -15, 1.6, 0, -1.6, 0 }, hex_to_ass("FFD24A"))
    lellipse(a, o, -3.4, -17.4, 3.4, 2.3, hex_to_ass("FFD24A"))
    lellipse(a, o, 3.4, -17.4, 3.4, 2.3, hex_to_ass("FFD24A"))
    lellipse(a, o, 0, -16.2, 1.7, 1.7, hex_to_ass("E8B923"))
end

local function snowflake(a, o, cx, cy, r)
    art_shape(a, hex_to_ass("E6F6FF"), 0x20, function()
        for k = 0, 2 do
            local ang = k * math.pi / 3
            local dx, dy = math.cos(ang) * r, math.sin(ang) * r
            path_line(a, o.x + (cx - dx) * o.s, o.y + (cy - dy) * o.s,
                o.x + (cx + dx) * o.s, o.y + (cy + dy) * o.s, math.max(1.1 * o.s, 1))
        end
        path_ellipse(a, o.x + cx * o.s, o.y + cy * o.s, 1.2 * o.s, 1.2 * o.s)
    end)
end

-- ---------------- Halloween ----------------
local function hw_pumpkin(a, o)     -- o = base center, ~34 units tall
    lellipse(a, o, 0, 0, 20, 2.2, hex_to_ass("000000"), 0x70)
    lellipse(a, o, -9.5, -13, 10.5, 12.5, hex_to_ass("E85D04"))
    lellipse(a, o, 9.5, -13, 10.5, 12.5, hex_to_ass("E85D04"))
    lellipse(a, o, 0, -13.5, 10, 13.5, hex_to_ass("FF8A1F"))
    lpoly(a, o, { -2.2, -26, 2.2, -26, 3.6, -33, -0.6, -32 }, hex_to_ass("5C9A1E"))
    local face = hex_to_ass("1A0C03")
    lpoly(a, o, { -9, -15, -3.2, -15, -6.2, -21 }, face)
    lpoly(a, o, { 3.2, -15, 9, -15, 6.2, -21 }, face)
    lpoly(a, o, { -1.3, -12.5, 1.3, -12.5, 0, -14.8 }, face)
    lpoly(a, o, { -10, -10, -7, -7.4, -3.5, -10, 0, -7.4, 3.5, -10, 7, -7.4, 10, -10,
                  7.5, -4.6, 3.8, -3.2, 0, -3, -3.8, -3.2, -7.5, -4.6 }, face)
end

local function hw_bat(a, o)         -- o = center
    local c1, c2 = hex_to_ass("7B49C0"), hex_to_ass("9A6BDC")
    local wing = { 1, -1.5, 4.5, -5.5, 10, -7.5, 14, -5.5, 11.8, -3.6, 10.2, -1.2,
                   8, -3, 6, 0.4, 4, -1.2, 1.5, 1 }
    local mir = {}
    for i = 1, #wing, 2 do mir[i] = -wing[i]; mir[i + 1] = wing[i + 1] end
    lpoly(a, o, wing, c1)
    lpoly(a, o, mir, c1)
    lellipse(a, o, 0, 0.5, 2.3, 3.3, c2)
    lellipse(a, o, 0, -3, 2, 2, c2)
    lpoly(a, o, { -1.9, -4.2, -0.9, -6.8, -0.2, -4.6 }, c2)
    lpoly(a, o, { 1.9, -4.2, 0.9, -6.8, 0.2, -4.6 }, c2)
    lellipse(a, o, -0.8, -3.2, 0.55, 0.55, hex_to_ass("FFE066"))
    lellipse(a, o, 0.8, -3.2, 0.55, 0.55, hex_to_ass("FFE066"))
end

local function hw_moon(a, o, r)     -- o = center
    lellipse(a, o, 0, 0, r, r, hex_to_ass("FFE9A8"))
    lellipse(a, o, r * 0.5, -r * 0.15, r * 0.84, r * 0.84, C.panel)
end

local function hw_web(a, o)         -- o = top-right corner of the banner
    local R = 40
    local col, alpha = hex_to_ass("D8D2E6"), 0x48
    local angs = { 0, 22.5, 45, 67.5, 90 }
    local dirs = {}
    for i, d in ipairs(angs) do
        local r = math.rad(d)
        dirs[i] = { -math.cos(r), math.sin(r) }
    end
    art_shape(a, col, alpha, function()
        for _, d in ipairs(dirs) do
            path_line(a, o.x, o.y, o.x + d[1] * R * o.s, o.y + d[2] * R * o.s, math.max(0.9 * o.s, 1))
        end
        for _, f in ipairs({ 0.3, 0.55, 0.8, 1.0 }) do
            for i = 1, #dirs - 1 do
                local x1, y1 = dirs[i][1] * R * f, dirs[i][2] * R * f
                local x2, y2 = dirs[i + 1][1] * R * f, dirs[i + 1][2] * R * f
                -- slight sag toward the corner makes it read as a web
                local mx, my = (x1 + x2) / 2 * 0.94, (y1 + y2) / 2 * 0.94
                path_line(a, o.x + x1 * o.s, o.y + y1 * o.s, o.x + mx * o.s, o.y + my * o.s,
                    math.max(0.9 * o.s, 1))
                path_line(a, o.x + mx * o.s, o.y + my * o.s, o.x + x2 * o.s, o.y + y2 * o.s,
                    math.max(0.9 * o.s, 1))
            end
        end
    end)
    -- little spider hanging from the web
    local hx = dirs[4][1] * R * 0.8
    local hy = dirs[4][2] * R * 0.8
    local sy_ = 41
    local sp = hex_to_ass("B9A6DA")
    art_shape(a, sp, 0x20, function()
        path_line(a, o.x + hx * o.s, o.y + hy * o.s, o.x + hx * o.s, o.y + (sy_ - 2) * o.s,
            math.max(0.7 * o.s, 1))
        path_ellipse(a, o.x + hx * o.s, o.y + sy_ * o.s, 2.6 * o.s, 2.8 * o.s)
        for k = -1, 1, 2 do
            for j = 0, 3 do
                local yy = sy_ - 2 + j * 1.6
                path_line(a, o.x + hx * o.s, o.y + yy * o.s,
                    o.x + (hx + k * 5.2) * o.s, o.y + (yy + (j - 1.5) * 1.5) * o.s,
                    math.max(0.8 * o.s, 1))
            end
        end
    end)
end

-- ---------------- New Year ----------------
local function ny_burst(a, o, r, c1, c2)   -- o = center
    local rays = { {}, {} }
    for i = 0, 11 do
        local ang = i * math.pi / 6
        local cs, sn = math.cos(ang), math.sin(ang)
        local long = (i % 2 == 0)
        local r0, r1 = r * 0.3, r * (long and 0.78 or 0.6)
        local list = rays[long and 1 or 2]
        list[#list + 1] = { cs * r0, sn * r0, cs * r1, sn * r1, cs * r * 0.97, sn * r * 0.97,
                            long and 1.7 or 1.3 }
    end
    for idx, col in ipairs({ c1, c2 }) do
        art_shape(a, col, 0, function()
            for _, d in ipairs(rays[idx]) do
                path_line(a, o.x + d[1] * o.s, o.y + d[2] * o.s, o.x + d[3] * o.s, o.y + d[4] * o.s,
                    math.max(1.3 * o.s, 1))
                path_ellipse(a, o.x + d[5] * o.s, o.y + d[6] * o.s, d[7] * o.s, d[7] * o.s)
            end
            if idx == 1 then path_ellipse(a, o.x, o.y, 2.2 * o.s, 2.2 * o.s) end
        end)
    end
end

local function ny_confetti(a, o, list)  -- list of { cx, cy, angle_deg, colour }
    local seen = {}
    for _, d in ipairs(list) do
        if not seen[d[4]] then
            seen[d[4]] = true
            art_shape(a, d[4], 0, function()
                for _, e in ipairs(list) do
                    if e[4] == d[4] then
                        local ang = math.rad(e[3])
                        local cs, sn = math.cos(ang), math.sin(ang)
                        local w, h = 2.6, 1.3
                        local pts = {}
                        for _, p in ipairs({ { -w, -h }, { w, -h }, { w, h }, { -w, h } }) do
                            pts[#pts + 1] = o.x + (e[1] + p[1] * cs - p[2] * sn) * o.s
                            pts[#pts + 1] = o.y + (e[2] + p[1] * sn + p[2] * cs) * o.s
                        end
                        path_poly(a, pts)
                    end
                end
            end)
        end
    end
end

-- ---------------- Part library ----------------
-- A theme file (data/themes/<id>.dat) describes its banner with lines such as
--   art = tree  dx=24  ext=22
-- Every name registered below is a part a theme can place. The keys each part
-- understands are documented in data/themes/README.txt.
local PARTS = {}

local function num(p, key, default)
    local v = tonumber(p[key])
    if v == nil then return default end
    return v
end

-- Color given as RRGGBB or as the name of a theme color. Returns a function, so
-- theme colors are read when the art is drawn.
local function color(p, key, default)
    local v = p[key] or default
    local hex = hex_to_ass(v)
    if hex then return function() return hex end end
    return function() return C[v] or C.accent end
end

-- kind: "base" stands on the ground line, "top" is anchored to the top edge,
-- "at" is centered at height y. ext = default half width (number or function(p)).
-- make(p) returns draw(a, o) with o = { x, y, s } (see "local space" above).
local function part(name, kind, y, ext, make)
    PARTS[name] = { kind = kind, y = y, ext = ext, make = make }
end

part("tree", "base", nil, 22, function() return xmas_tree end)
part("gift", "base", nil, 13, function() return xmas_gift end)
part("snowflake", "at", 12, 4, function(p)
    local r = num(p, "r", 3)
    return function(a, o) snowflake(a, o, 0, 0, r) end
end)

part("pumpkin", "base", nil, 21, function() return hw_pumpkin end)
part("bat", "at", 17, 14, function() return hw_bat end)
part("moon", "at", 17, 10, function(p)
    local r = num(p, "r", 9.5)
    return function(a, o) hw_moon(a, o, r) end
end)
part("web", "top", nil, 40, function() return hw_web end)

part("burst", "at", 24, function(p) return num(p, "r", 14) end, function(p)
    local r, c1, c2 = num(p, "r", 14), color(p, "c1", "FFD54A"), color(p, "c2", "FFFFFF")
    return function(a, o) ny_burst(a, o, r, c1(), c2()) end
end)
part("confetti", "top", nil, 4, function(p)
    local y, angle, col = num(p, "y", 20), num(p, "angle", 0), color(p, "c", "FFD54A")
    return function(a, o) ny_confetti(a, o, { { 0, y, angle, col() } }) end
end)

part("star", "at", 12, function(p) return num(p, "r", 4.5) end, function(p)
    local r, col = num(p, "r", 4.5), color(p, "c", "FFFFFF")
    return function(a, o) sparkle4(a, o, 0, 0, r, col()) end
end)
part("dot", "at", 20, function(p) return num(p, "r", 1.2) end, function(p)
    local r, col = num(p, "r", 1.2), color(p, "c", "FFFFFF")
    local alpha = math.max(0, math.min(255, math.floor(num(p, "alpha", 0))))
    return function(a, o) lellipse(a, o, 0, 0, r, r, col(), alpha) end
end)

-- ---------------- Midnight (moon, ringed planet, comet) ----------------
do
    local violet, sky = hex_to_ass("8B7CFF"), hex_to_ass("38BDF8")
    local ice, white, lilac = hex_to_ass("E6ECFF"), hex_to_ass("FFFFFF"), hex_to_ass("B7ACFF")

    local function planet(a, o)
        lellipse(a, o, 0, 0, 15.5, 3.8, sky, 0x50)          -- ring (back)
        lellipse(a, o, 0, 0, 7.6, 7.6, violet)
        lellipse(a, o, -2.4, -2.6, 3.2, 3.2, lilac, 0x60)
        local pts = {}                                      -- ring (front band)
        for i = 0, 12 do
            local t = math.pi * i / 12
            pts[#pts + 1] = math.cos(t) * 15.5
            pts[#pts + 1] = math.sin(t) * 3.8
        end
        for i = 12, 0, -1 do
            local t = math.pi * i / 12
            pts[#pts + 1] = math.cos(t) * 15.5
            pts[#pts + 1] = math.sin(t) * 1.9
        end
        lpoly(a, o, pts, sky)
    end
    local function comet(a, o)   -- o = head; the tail trails up and to the right
        lpoly(a, o, { 0, -1.1, 22, -9, 22, -7.4, 0, 1.1 }, sky, 0x60)
        lpoly(a, o, { 0, -0.8, 12, -5.3, 12, -4.3, 0, 0.8 }, ice, 0x30)
        lellipse(a, o, 0, 0, 1.9, 1.9, white)
    end

    part("crescent", "at", 24, 13, function(p)
        local col = color(p, "c", "E6ECFF")
        return function(a, o)
            lellipse(a, o, 0, 0, 12, 12, col())
            lellipse(a, o, 5.4, -2.4, 10.2, 10.2, C.panel)   -- bite that makes the crescent
        end
    end)
    part("planet", "at", 27, 16, function() return planet end)
    part("comet", "at", 30, 4, function() return comet end)
end

-- ---------------- Retro (pixel sprites, game controller, arcade joystick) ----------------
do
    local amber, green, teal = hex_to_ass("D4A94A"), hex_to_ass("9CCB7A"), hex_to_ass("7FB6A4")
    local red, cream = hex_to_ass("C45C4A"), hex_to_ass("DDE8CF")

    local SHAPES = {
        invader = {
            "..X.....X..", "...X...X...", "..XXXXXXX..", ".XX.XXX.XX.",
            "XXXXXXXXXXX", "X.XXXXXXX.X", "X.X.....X.X", "...XX.XX...",
        },
        squid = {
            "...XX...", "..XXXX..", ".XXXXXX.", "XX.XX.XX",
            "XXXXXXXX", "..X..X..", ".X.XX.X.", "X.X..X.X",
        },
        heart = { ".XX.XX.", "XXXXXXX", "XXXXXXX", ".XXXXX.", "..XXX..", "...X..." },
        diamond = { "..X..", ".XXX.", "XXXXX", ".XXX.", "..X.." },
    }

    -- Pixel sprite: one ASS event for the whole sprite, one square per "X".
    local function draw_sprite(a, o, rows, px, col)
        local h, w = #rows, #rows[1]
        art_shape(a, col, 0, function()
            for r = 1, h do
                local line = rows[r]
                for c = 1, w do
                    if line:sub(c, c) == "X" then
                        local x0, y0 = (c - 1 - w / 2) * px, (r - 1 - h / 2) * px
                        path_poly(a, lpts(o, { x0, y0, x0 + px, y0, x0 + px, y0 + px, x0, y0 + px }))
                    end
                end
            end
        end)
    end
    -- Generic game controller: body, d-pad, 4 face buttons, shoulders.
    local function gamepad(a, o)
        lpoly(a, o, { -14, -9, 14, -9, 19, -8, 23, -4, 26, 5, 26, 10, 23, 11.5, 19, 9, 15, 5,
                      -15, 5, -19, 9, -23, 11.5, -26, 10, -26, 5, -23, -4, -19, -8 }, green)
        lpoly(a, o, { -20, -11.5, -11, -11.5, -11, -8.5, -20, -8.5 }, teal)    -- left shoulder
        lpoly(a, o, { 11, -11.5, 20, -11.5, 20, -8.5, 11, -8.5 }, teal)        -- right shoulder
        lpoly(a, o, { -15.6, -5.5, -12.4, -5.5, -12.4, -2.6, -9.5, -2.6, -9.5, 0.6, -12.4, 0.6,
                      -12.4, 3.5, -15.6, 3.5, -15.6, 0.6, -18.5, 0.6, -18.5, -2.6, -15.6, -2.6 }, C.panel)  -- d-pad
        for _, b in ipairs({ { 14, -4.6 }, { 17.6, -1 }, { 14, 2.6 }, { 10.4, -1 } }) do
            lellipse(a, o, b[1], b[2], 2, 2, C.panel)                    -- face buttons
        end
        lpoly(a, o, { -6, -1, -2, -1, -2, 0.6, -6, 0.6 }, C.panel)       -- select / start
        lpoly(a, o, { 2, -1, 6, -1, 6, 0.6, 2, 0.6 }, C.panel)
    end
    -- Generic arcade joystick: base plate, shaft and red ball.
    local function joystick(a, o)
        lpoly(a, o, { -10, 6, 10, 6, 12.5, 11, -12.5, 11 }, amber)
        lpoly(a, o, { -1.3, -6, 1.3, -6, 1.3, 6, -1.3, 6 }, cream)
        lellipse(a, o, 0, -9, 5, 5, red)
        lellipse(a, o, -1.6, -10.6, 1.6, 1.3, cream, 0x60)
    end

    local function rows_of(p) return SHAPES[p.shape or "invader"] or SHAPES.invader end
    part("sprite", "at", 20, function(p) return #rows_of(p)[1] * num(p, "px", 2) / 2 end, function(p)
        local rows, px, col = rows_of(p), num(p, "px", 2), color(p, "c", "D4A94A")
        return function(a, o) draw_sprite(a, o, rows, px, col()) end
    end)
    part("gamepad", "at", 26, 26, function() return gamepad end)
    part("joystick", "at", 26, 12, function() return joystick end)
end

-- ---------------- Cyberpunk (neon skyline, synthwave sun, flying cars) ----------------
do
    local cyan, mag = hex_to_ass("00E5FF"), hex_to_ass("FF2BD6")
    local body, white = hex_to_ass("1F1442"), hex_to_ass("F5F0FF")
    local wins = { cyan, mag, hex_to_ass("FFE600") }

    -- Tower with a neon roof line and a deterministic pattern of lit windows.
    local function building(a, o, w, h, seed, edge, antenna)
        local hw = w / 2
        lpoly(a, o, { -hw, -h, hw, -h, hw, 0, -hw, 0 }, body)
        lpoly(a, o, { -hw, -h, hw, -h, hw, -h + 1.1, -hw, -h + 1.1 }, edge)
        if antenna then
            lpoly(a, o, { -0.4, -h - 7, 0.4, -h - 7, 0.4, -h, -0.4, -h }, edge)
            lellipse(a, o, 0, -h - 7.5, 1.3, 1.3, mag)
        end
        local nx, ny = math.floor((w - 2) / 4), math.floor((h - 5) / 5)
        local x0 = -(nx * 4 - 1.6) / 2
        local groups = { {}, {}, {} }
        for j = 0, ny - 1 do
            for i = 0, nx - 1 do
                local v = (i * 7 + j * 5 + seed * 3) % 7
                if v < 3 then
                    local wx, wy = x0 + i * 4, -h + 4 + j * 5
                    local g = groups[v + 1]
                    g[#g + 1] = { wx, wy, wx + 2.4, wy, wx + 2.4, wy + 2.4, wx, wy + 2.4 }
                end
            end
        end
        for k = 1, 3 do
            local g = groups[k]
            if #g > 0 then
                art_shape(a, wins[k], 0x18, function()
                    for _, p in ipairs(g) do path_poly(a, lpts(o, p)) end
                end)
            end
        end
    end
    -- Synthwave sun: horizontal bands with growing gaps toward the bottom.
    local SUN_BANDS = {
        { -17, -10, "FFE600" }, { -10, -4, "FFB000" }, { -4, 1.5, "FF6A3D" },
        { 3.5, 6.5, "FF3D8B" }, { 8.5, 10.8, "FF2BD6" }, { 12.5, 14.2, "D81BE0" },
        { 15.5, 16.6, "A312D6" },
    }
    local function sun(a, o)
        local r = 17
        lellipse(a, o, 0, 0, r * 1.22, r * 1.22, mag, 0xE6)   -- soft glow
        for _, b in ipairs(SUN_BANDS) do
            local pts, n = {}, 8
            for i = 0, n do
                local y = b[1] + (b[2] - b[1]) * i / n
                pts[#pts + 1] = math.sqrt(math.max(r * r - y * y, 0))
                pts[#pts + 1] = y
            end
            for i = n, 0, -1 do
                local y = b[1] + (b[2] - b[1]) * i / n
                pts[#pts + 1] = -math.sqrt(math.max(r * r - y * y, 0))
                pts[#pts + 1] = y
            end
            lpoly(a, o, pts, hex_to_ass(b[3]))
        end
    end
    local function car(a, o)   -- flies to the left, light trail behind
        lpoly(a, o, { 5, -1.2, 30, -0.3, 30, 0.7, 5, 1.6 }, mag, 0x60)
        lpoly(a, o, { 5, -0.5, 18, -0.1, 18, 0.4, 5, 0.9 }, white, 0x50)
        lellipse(a, o, 0, 0, 8, 2.6, cyan)
        lellipse(a, o, -1.2, -2, 3.8, 2.4, white)
        lellipse(a, o, 6.6, 0.2, 1.2, 1, mag)
    end

    part("building", "base", nil, function(p) return num(p, "w", 16) / 2 end, function(p)
        local w, h, seed = num(p, "w", 16), num(p, "h", 30), num(p, "seed", 1)
        local edge, antenna = color(p, "c", "00E5FF"), (p.antenna ~= nil and p.antenna ~= "0")
        return function(a, o) building(a, o, w, h, seed, edge(), antenna) end
    end)
    part("sun", "at", 25, 21, function() return sun end)
    part("car", "at", 15, 9, function() return car end)
end

-- ---------------- Scenes ----------------
-- A scene is built once per theme from its "art" lines (see data/themes/).
local function make_item(def, p)
    local s = num(p, "s", 1)
    local ext = def.ext
    if type(ext) == "function" then ext = ext(p) end
    local y, kind, draw = num(p, "y", def.y or 0), def.kind, def.make(p)
    return {
        dx = num(p, "dx", 0),
        ext = num(p, "ext", ext * s),
        fn = function(a, x, y0, u)
            local oy = y0 + y * u
            if kind == "base" then oy = y0 + 47 * u elseif kind == "top" then oy = y0 end
            draw(a, { x = x, y = oy, s = u * s })
        end,
    }
end

local scenes = {}   -- theme id -> list of items, or false when the theme has no art

local function scene_for(name)
    local scene = scenes[name]
    if scene == nil then
        scene = false
        local th = THEMES[name]
        if th and th.art and #th.art > 0 then
            local list = {}
            for _, e in ipairs(th.art) do
                local def = PARTS[e.name]
                local ok, item
                if def then ok, item = pcall(make_item, def, e.p) end
                if ok then
                    list[#list + 1] = item
                else
                    msg.warn("MSC overlay: skipped art '" .. e.name .. "' in theme " .. name)
                end
            end
            if #list > 0 then scene = list end
        end
        scenes[name] = scene
    end
    return scene
end

-- The art is static, so its ASS text is built once per theme/geometry and then
-- replayed. This avoids regenerating ~100 shapes on every hover re-render.
local art_cache, art_cache_n = {}, 0

function draw_season_art(a, name, rx, y0, h, maxw)
    local scene = scene_for(name)
    if not scene or h <= 0 then return end
    local u = h / ART_H
    local avail = math.min(maxw / u, ART_MAX)
    if avail < ART_MIN then return end

    local key = string.format("%s|%.1f|%.1f|%.1f|%.1f", name, rx, y0, h, avail)
    local cached = art_cache[key]
    if cached then
        a:new_event()
        a:append(cached)
        return
    end

    local start = #a.text
    for _, it in ipairs(scene) do
        if it.dx + it.ext <= avail then it.fn(a, rx - it.dx * u, y0, u) end
    end
    -- keep the generated text (without its leading event separator) for next time
    if art_cache_n >= 8 then art_cache, art_cache_n = {}, 0 end  -- e.g. after many resizes
    art_cache[key] = (a.text:sub(start + 1):gsub("^\n", ""))
    art_cache_n = art_cache_n + 1
end

function has_season_art(name) return scene_for(name) and true or false end
end
build_season_art()
end

-- ------------------------------------------------------------
-- Text truncation
-- ------------------------------------------------------------
local function truncate_text(str, max_width, font_size)
    local approx_char_width = font_size * 0.35
    local max_chars = math.max(1, math.floor(max_width / approx_char_width))
    if #str <= max_chars then return str end
    local cut = math.max(0, max_chars - 3)
    -- Never cut in the middle of a multi-byte UTF-8 character.
    while cut > 0 do
        local b = str:byte(cut + 1)
        if b and b >= 0x80 and b < 0xC0 then cut = cut - 1 else break end
    end
    return str:sub(1, cut) .. "..."
end

-- ------------------------------------------------------------
-- Effective gain helper
-- ------------------------------------------------------------
local function compute_effective_gain()
    local boost_factor  = (audio.boost or 100) / 100.0
    local volume_factor = (audio.muted and 0) or ((audio.volume or 100) / 100.0)
    local effective     = boost_factor * volume_factor

    local str
    if audio.muted then
        str = T("MUTED")
    elseif effective > 0.001 then
        local db = 20 * math.log(effective, 10)
        str = string.format("%.2fx (%+.1f dB)", effective, db)
    else
        str = "0.00x"
    end

    local colour = C.dim
    if effective >= 3.0 then
        colour = C.amber
    elseif effective >= 2.0 then
        colour = C.green
    end

    return str, colour
end

-- ------------------------------------------------------------
-- Render
-- ------------------------------------------------------------
local function gridcards()
    local s = SECTIONS[section]
    if not s or (s.layout ~= "grid" and s.layout ~= "quick") then return nil end
    if s.flat then return s.flat_cards end
    local ti = tabs[section] or 1
    if ti > #s.tabs then ti = 1 end
    local g = s.tabs[ti]
    if g.subtabs then
        local sti = subtabs[section] or 1
        if sti > #g.subtabs then sti = 1 end
        return g.subtabs[sti].cards
    end
    return g.cards
end

local function first()
    local s = SECTIONS[section]
    if not s then return 1 end
    if gridcards() then return 1 end
    local r = s.rows()
    for i, q in ipairs(r) do
        if q.kind ~= "head" then return i end
    end
    return 1
end

-- Draws one option card (shared by the flat and grid layouts).
local function draw_card(a, q, px, py, cardw, cardh, sel)
    rect(a, px, py, cardw, cardh, sel and C.active or C.card, sel and 0x08 or 0x18)

    if check_matches(q) then
        check_icon(a, px + cardw - 30 * sx, py + 42 * sy, 11 * sx, C.accent)
    end

    -- 1px border: four strips drawn as a single ASS event.
    a:new_event()
    a:append(string.format("{\\pos(0,0)\\bord0\\shad0\\1c&H%s&\\1a&H10&}", sel and C.accent or C.cardedge))
    a:draw_start()
    a:rect_cw(px, py, px + cardw, py + 1)
    a:rect_cw(px, py + cardh - 1, px + cardw, py + cardh)
    a:rect_cw(px, py + 1, px + 1, py + cardh - 1)
    a:rect_cw(px + cardw - 1, py + 1, px + cardw, py + cardh - 1)
    a:draw_stop()

    local icon_x = px + 22 * sx
    local icon_y = py + cardh / 2
    draw_card_icon(a, icon_x, icon_y, q, sel, sel)

    local text_start_x = icon_x + 20 * sx
    local max_text_width = (px + cardw - 12 * sx) - text_start_x
    local label_max_width = q.swatch and (max_text_width - 58 * sx) or max_text_width
    local label_font_size = 16.5 * sx
    local sub_font_size = 12.6 * sx
    local truncated_label = truncate_text(q.label, label_max_width, label_font_size)
    local sub_val = type(q.sub) == "function" and q.sub() or q.sub
    local truncated_sub = sub_val and truncate_text(sub_val, max_text_width, sub_font_size) or nil

    text(a, text_start_x, py + 18 * sy, truncated_label,
        sel and C.hi or C.text, label_font_size, sel, 4)
    if truncated_sub then
        text(a, text_start_x, py + 18 * sy + 20 * sy, truncated_sub,
            C.faint, sub_font_size, false, 4)
    end

    -- Optional color preview (theme cards): small squares, top-right.
    if q.swatch then
        local ss, sg = 10 * sx, 3 * sx
        local total = #q.swatch * ss + (#q.swatch - 1) * sg
        local bx0 = px + cardw - 12 * sx - total
        local by0 = py + 11 * sy
        a:new_event()
        a:append(string.format("{\\pos(0,0)\\bord0\\shad0\\1c&H%s&\\1a&H90&}", C.hi))
        a:draw_start()
        for i = 1, #q.swatch do
            local x0 = bx0 + (i - 1) * (ss + sg)
            a:rect_cw(x0 - 1, by0 - 1, x0 + ss + 1, by0 + ss + 1)
        end
        a:draw_stop()
        for i, col in ipairs(q.swatch) do
            rect(a, bx0 + (i - 1) * (ss + sg), by0, ss, ss, col, 0)
        end
    end
end

function render()
    if not visible then
        if ov.data ~= "" then
            ov.data = ""
            ov:update()
        end
        return
    end

    if section >= 1 and section <= #SECTIONS then
        local s0 = SECTIONS[section]
        if (s0.key_en == "quick" or s0.key_en == "audio") and not audio_refreshed then
            audio_refresh()
        end
    end

    local ow = mp.get_property_number("osd-width") or RW
    local oh = mp.get_property_number("osd-height") or RH
    last_ow, last_oh = ow, oh
    sx = math.min(ow / RW, oh / RH)
    sy = sx
    local ox = (ow - RW * sx) / 2
    local oy = (oh - RH * sy) / 2

    local X = function(v) return ox + v * sx end
    local Y = function(v) return oy + v * sy end

    local a = assdraw.ass_new()
    reset_hit()
    hit.panel = { X(P.x), Y(P.y), X(P.x + P.w), Y(P.y + P.h) }

    -- Tell nso_retro where the panel is so the bezel can leave that
    -- rectangle open (the menu stays on top of the bezel).
    do
        local r = string.format("%d,%d,%d,%d", math.floor(X(P.x) - 1), math.floor(Y(P.y) - 1),
            math.ceil(X(P.x + P.w) + 1), math.ceil(Y(P.y + P.h) + 1))
        if r ~= last_menu_rect then
            last_menu_rect = r
            mp.set_property("user-data/menu_rect", r)
        end
    end

    rect(a, X(P.x) - 1, Y(P.y) - 1, P.w * sx + 2, P.h * sy + 2, C.edge, 0x10)
    rect(a, X(P.x), Y(P.y), P.w * sx, P.h * sy, C.panel, 0x0A)

    -- Header
    -- Order: [Title] | [🎮 Device + 🔊 Audio] | [📺 Status + 🖥 GPU] | [SS][REC] | [EN] 📌 ✕
    local hy  = Y(P.y)
    local hcy = hy + 32 * sy

    rect(a, X(P.x), hy + HH * sy, P.w * sx, 1, C.edge, 0x10)

    -- Bars span full header height.
    local bar_y = hy
    local bar_h = HH * sy

    -- Layout anchors (design space). Tune to slide each block.
    -- Title bar aligns with sidebar separator (both at P.x + SW).
    local A_title_bar  = P.x + SW
    local A_dev_bar    = P.x + 400
    local A_status_bar = P.x + 552
    local A_btn_bar    = P.x + 830
    local A_lang_x     = P.x + 840
    local A_x_cx       = P.x + 975

    -- 1. Title block (single right bar).
    rect(a, X(A_title_bar), bar_y, 1, bar_h, C.edge, 0x00)

    local tb_center_x = (P.x + A_title_bar) / 2
    local title_str = string.format(
        "{\\1c&H%s&}MPV-SW-CAPTURE{\\1c&H%s&\\fs%d\\b0} %s",
        C.hi, C.text, math.floor(16 * sx), app_version)
    text_raw(a, X(tb_center_x), hcy, title_str, 25 * sx, true, 5)

    -- 2. Device block (Left Column)
    local left_icon_cx = X(A_title_bar) + 35 * sx
    local left_text_x = left_icon_cx + 24 * sx
    local max_text_width = X(A_dev_bar) - 10 * sx - left_text_x

    -- Row 1: Gamepad
    local row1_y = hy + 16 * sy
    text(a, left_icon_cx, row1_y, "\u{1F3AE}", C.btn_yellow, 26 * sx, false, 5)
    if device ~= "" then
        local char_w = 5.6 * sx
        local max_chars = math.floor(max_text_width / char_w)
        local dev_text = device
        if #device > max_chars then
            local cutoff = math.max(6, max_chars - 3)
            dev_text = device:sub(1, cutoff) .. "..."
        end
        text(a, left_text_x, row1_y + 2 * sy, dev_text, C.dim, 16 * sx, false, 4)
    end

    -- Row 2: Audio
    local row2_y = hy + 44 * sy
    local audio_mode = mp.get_property_native("user-data/audio-active-mode")
                    or mp.get_property_native("user-data/audio-mode")
    local audio_label = (audio_mode == "ffplay" and "FFplay " or "WASAPI ") .. T("AUDIO")
    local audio_icon = audio.muted and "\u{1F507}" or "\u{1F50A}"
    local audio_color = hover.audio_icon and C.hi
                     or (audio.muted and C.amber or C.green)
    local audio_size  = hover.audio_icon and 26 * sx * 1.15 or 26 * sx

    hit.audio_icon = {
        left_icon_cx - 15 * sx,
        row2_y - 15 * sy,
        left_icon_cx + 15 * sx,
        row2_y + 15 * sy
    }

    text(a, left_icon_cx, row2_y, audio_icon, audio_color, audio_size, false, 5)
    text(a, left_text_x, row2_y + 2 * sy, audio_label, C.dim, 16 * sx, false, 4)


    -- 3. Status block (Right Column)
    local w, h = mp.get_property_number("width"), mp.get_property_number("height")
    local fps  = mp.get_property_number("estimated-vf-fps")
    local st
    if w and h then
        local label
        if h == 2160 then label = "4K"
        elseif h == 4320 then label = "8K"
        else label = string.format("%dp", h) end
        local fps_str = (fps and fps > 0) and string.format(" %d FPS", math.floor(fps + 0.5)) or ""
        st = label .. fps_str
    else
        st = T("no signal")
    end

    local info_icon_cx = X(A_dev_bar) + 22 * sx
    local info_text_x  = info_icon_cx + 24 * sx
    local icon_hit_size = 30 * sx
    local icon_base_size  = 26 * sx
    local icon_hover_size = icon_base_size * 1.15

    -- Row 1: Native Resolution (Top)
    -- The TV icon is also the FPS toggle (click = auto -> 30 -> 60 -> 120 -> auto, handled
    -- by fps_switcher.lua). Color: green = auto / native fps, yellow = above native,
    -- dark red = below native, dim = native fps not known yet (forced at start).
    local fps_rel = mp.get_property("user-data/capture_fps_rel")
    local tv_color
    if not w then tv_color = C.amber
    elseif fps_rel == "lower" then tv_color = C.dark_red
    elseif fps_rel == "higher" then tv_color = C.btn_yellow
    elseif fps_rel == "unknown" then tv_color = C.dim
    else tv_color = C.green end

    hit.fps_icon = {
        info_icon_cx - icon_hit_size / 2,
        row1_y - icon_hit_size / 2,
        info_icon_cx + icon_hit_size / 2,
        row1_y + icon_hit_size / 2,
    }
    local tv_draw_color = hover.fps_icon and C.hi or tv_color
    local tv_draw_size = hover.fps_icon and icon_hover_size or icon_base_size
    text(a, info_icon_cx, row1_y, "\u{1F4FA}", tv_draw_color, tv_draw_size, false, 5)
    text(a, info_text_x, row1_y + 2 * sy, st, C.text, 16 * sx, false, 4)

    -- Row 2: GPU Resolution (Bottom)
    local cur_res_val = tostring(mp.get_property("user-data/capture_resolution") or "auto"):gsub("%s+", "")
    local native_h = mp.get_property_number("video-params/h") or mp.get_property_number("height") or 0
    local gpu_res_h = 0

    if cur_res_val ~= "auto" then
        local _, ph = cur_res_val:match("(%d+)x(%d+)")
        if ph then gpu_res_h = tonumber(ph) end
    else
        gpu_res_h = native_h
    end

    local gpu_label = T("Native Resolution")
    local gpu_icon_type = "native"
    local gpu_color = C.dim

    -- Auto or equal to the native height shows "Native Resolution"; otherwise
    -- the chosen resolution, marked as upscaled (up) or downscaled (down).
    if gpu_res_h > 0 and native_h > 0 and gpu_res_h ~= native_h then
        local ri = find_res_index(cur_res_val)
        local up = gpu_res_h > native_h
        gpu_label = ri and resolutions[ri].label or (gpu_res_h .. "p")
        gpu_icon_type = up and "up" or "down"
        gpu_color = up and C.btn_yellow or C.dark_red
    end

    hit.res_icon = {
        info_icon_cx - icon_hit_size / 2,
        row2_y - icon_hit_size / 2,
        info_icon_cx + icon_hit_size / 2,
        row2_y + icon_hit_size / 2,
    }

    local res_icon_color = hover.res_icon and C.hi or gpu_color
    local res_icon_size = hover.res_icon and icon_hover_size or icon_base_size

    local gpu_icons = { native = "\u{1F5A5}\u{FE0F}", up = "\u{23EB}\u{FE0F}", down = "\u{23EC}\u{FE0F}" }
    text(a, info_icon_cx, row2_y, gpu_icons[gpu_icon_type], res_icon_color, res_icon_size, false, 5)

    text(a, info_text_x, row2_y + 2 * sy, gpu_label, gpu_color, 16 * sx, (gpu_color ~= C.dim), 4)

    -- Separator: end of the info block, start of the action buttons.
    rect(a, X(A_status_bar), bar_y, 1, bar_h, C.edge, 0x00)

    -- 4. Buttons [SCREENSHOT] [RECORD], balanced inside their slot.
    local btn_h   = 30 * sy
    local btn_gap = 8 * sx
    local btn_y   = hcy - btn_h / 2

    local sht_w = 138 * sx
    local rec_w = 108 * sx

    local slot_left  = X(A_status_bar)
    local slot_right = X(A_btn_bar)
    local pair_w     = sht_w + btn_gap + rec_w
    local free_s     = (slot_right - slot_left) - pair_w
    local margin_s   = free_s / 2

    local sht_x = slot_left + margin_s
    local rec_x = sht_x + sht_w + btn_gap

    hit.screenshot = { sht_x, btn_y, sht_x + sht_w, btn_y + btn_h }
    local sht_bg = hover.screenshot and C.btn_hover or C.btn_yellow
    rect(a, sht_x, btn_y, sht_w, btn_h, sht_bg, 0)
    text(a, sht_x + 11 * sx, hcy - 2 * sy,
         "\u{1F4F8}", C.btn_black, 26 * sx, true, 5)
    text(a, sht_x + 32 * sx + (sht_w - 48 * sx) / 2, hcy,
         T("SCREENSHOT_HEADER"), C.btn_black, 14 * sx, true, 5)

    hit.record = { rec_x, btn_y, rec_x + rec_w, btn_y + btn_h }
    local rec_bg = hover.record and C.btn_hover or C.btn_yellow
    rect(a, rec_x, btn_y, rec_w, btn_h, rec_bg, 0)
    text(a, rec_x + 11 * sx, hcy - 2 * sy,
         "\u{1F3A5}", C.btn_black, 26 * sx, true, 5)
    text(a, rec_x + 32 * sx + (rec_w - 48 * sx) / 2, hcy,
         T("RECORD_HEADER"), C.btn_black, 14 * sx, true, 5)

    -- 5. Language button [EN].
    local lang_code = current_lang_code():upper()
    local lang_w    = math.max(44, #lang_code * 14 + 10) * sx
    local lang_x    = X(A_lang_x)

    hit.lang = { lang_x, btn_y, lang_x + lang_w, btn_y + btn_h }
    if hover.lang then
        rect(a, lang_x - 2 * sx, btn_y - 2 * sy, lang_w + 4 * sx, btn_h + 4 * sy, C.blue, 0x30)
    end
    rect(a, lang_x, btn_y, lang_w, btn_h, C.panel, 0x30)
    local lang_border = hover.lang and C.hi or C.blue
    rect(a, lang_x,              btn_y,              lang_w, 1,      lang_border, 0x30)
    rect(a, lang_x,              btn_y + btn_h - 1,  lang_w, 1,      lang_border, 0x30)
    rect(a, lang_x,              btn_y,              1,      btn_h,  lang_border, 0x30)
    rect(a, lang_x + lang_w - 1, btn_y,              1,      btn_h,  lang_border, 0x30)
    text(a, lang_x + lang_w / 2, hcy, lang_code,
         hover.lang and C.hi or C.blue, 22 * sx, true, 5)

    -- 6. Pin (Always On Top): 4 visual states.
    local pin_cx    = X(P.x + 925)
    local pin_cy    = hcy
    local pin_hit_r = 26 * sx
    hit.pin = {
        pin_cx - pin_hit_r, pin_cy - pin_hit_r,
        pin_cx + pin_hit_r, pin_cy + pin_hit_r,
    }
    local pin_base_size   = 26 * sx
    local pin_hover_size  = pin_base_size * 1.15
    local pin_active_size = pin_hover_size * 1.25
    local ontop_on = mp.get_property_bool("ontop", false)

    local pin_color
    if ontop_on then
        pin_color = C.btn_yellow
    elseif hover.pin then
        pin_color = C.hi
    else
        pin_color = C.faint
    end

    local pin_size
    if hover.pin then
        pin_size = pin_hover_size
    elseif ontop_on then
        pin_size = pin_active_size
    else
        pin_size = pin_base_size
    end
    text(a, pin_cx, pin_cy, "\u{1F4CC}", pin_color, pin_size, false, 5)

    -- 7. Close (X): grows 50% + shifts to dark red on hover.
    local ix, iy = X(A_x_cx), hcy
    hit.close = { ix - 18 * sx, iy - 18 * sy, ix + 18 * sx, iy + 18 * sy }

    local close_arm   = hover.close and (8 * sx * 1.5) or (8 * sx)
    local close_thick = hover.close and (2.5 * sx * 1.5) or (2.5 * sx)
    local close_col   = hover.close and C.close_hover or C.accent
    cross(a, ix, iy, close_arm, close_thick, close_col)

    -- Left sidebar
    local bx, by = X(P.x), hy + HH * sy
    rect(a, bx + SW * sx, by, 1, (P.h - HH) * sy, C.edge, 0x10)
    for i, s in ipairs(SECTIONS) do
        if not s.hidden then
            local ry = by + (14 + (i - 1) * RHROW) * sy
            hit.side[i] = { bx, ry, bx + SW * sx, ry + RHROW * sy }
            if i == section then
                rect(a, bx, ry, SW * sx, RHROW * sy, C.active, 0x18)
                rect(a, bx, ry, 3 * sx, RHROW * sy, C.accent, 0)
            end
            text(a, bx + 24 * sx, ry + 16 * sy, s.name, C.hi, 20 * sx, i == section)
            local bd = s.badge and s.badge()
            if bd then
                text(a, bx + (SW - 20) * sx, ry + 16 * sy, bd,
                    s.key_en == "audio" and C.accent or C.faint, 11 * sx, true, 6)
            end
        end
    end

    local fy = Y(P.y + P.h) - 34 * sy
    local clean_y = fy - 42 * sy

    -- MENU OPTIONS button (above CLEAN ALL). Highlighted while the themes view is open.
    local themes_y = clean_y - 42 * sy
    local on_themes = THEMES_IDX ~= nil and section == THEMES_IDX
    rect(a, bx + 20 * sx, themes_y - 12 * sy, (SW - 40) * sx, 1, C.edge, 0x10)
    hit.themes = { bx + 12 * sx, themes_y - 10 * sy, bx + (SW - 12) * sx, themes_y + 22 * sy }
    if on_themes then
        rect(a, bx, themes_y - 10 * sy, SW * sx, 32 * sy, C.active, 0x18)
        rect(a, bx, themes_y - 10 * sy, 3 * sx, 32 * sy, C.accent, 0)
    elseif hover.themes then
        rect(a, bx + 12 * sx, themes_y - 10 * sy, (SW - 24) * sx, 30 * sy, C.active, 0x10)
    end
    themes_icon(a, bx + 25 * sx, themes_y + 6 * sy)
    text(a, bx + 41 * sx, themes_y + 6 * sy, T("MENU OPTIONS"),
        (on_themes or hover.themes) and C.hi or C.faint, 19 * sx, on_themes or hover.themes)
    -- Active theme icon on the right (hidden for Default). Uses the theme that is
    -- actually drawn, so a date-forced seasonal theme shows its icon too.
    do
        local eff = THEMES[effective_theme(current_theme)]
        if eff and effective_theme(current_theme) ~= "default" and eff.icon then
            text(a, bx + (SW - 18) * sx, themes_y + 6 * sy,
                force_emoji_presentation(eff.icon), C.hi, 17 * sx, false, 6)
        end
    end

    rect(a, bx + 20 * sx, clean_y - 12 * sy, (SW - 40) * sx, 1, C.edge, 0x10)
    hit.clean = { bx + 12 * sx, clean_y - 10 * sy, bx + (SW - 12) * sx, clean_y + 22 * sy }
    if hover.clean then
        rect(a, bx + 12 * sx, clean_y - 10 * sy, (SW - 24) * sx, 30 * sy, C.active, 0x10)
    end
    trash_icon(a, bx + 25 * sx, clean_y + 6 * sy, hover.clean and C.accent or C.hi)
    text(a, bx + 41 * sx, clean_y + 6 * sy, T("CLEAN ALL"),
        hover.clean and C.hi or C.faint, 19 * sx, hover.clean)

    rect(a, bx + 20 * sx, fy - 12 * sy, (SW - 40) * sx, 1, C.edge, 0x10)
    hit.quit = { bx + 12 * sx, fy - 12 * sy, bx + (SW - 12) * sx, fy + 22 * sy }
    if hover.quit then
        rect(a, bx + 12 * sx, fy - 10 * sy, (SW - 24) * sx, 30 * sy, C.active, 0x10)
    end
    cross(a, bx + 25 * sx, fy + 6 * sy, 7 * sx, 2.2 * sx, hover.quit and C.accent or C.hi)
    text(a, bx + 41 * sx, fy + 6 * sy, T("Close MPV-SW-Capture"),
        hover.quit and C.hi or C.faint, 19 * sx, hover.quit)

    -- Content area
    local s = SECTIONS[section]
    local cx, cw, cy = bx + (SW + 24) * sx, P.w - SW - 48, by + 22 * sy
    local active = s.active and s.active() or nil
    local top = cy

    -- Shared slider row renderer (Quick section and Audio section).
    local function draw_meter(label, val, pct, colour, row)
        local yy = top + row * 34 * sy

        local btn_size = 36 * sx
        local btn_gap  = 8 * sx
        local value_w  = 62 * sx

        local value_right = cx + cw * sx - btn_size - btn_gap
        local value_left  = value_right - value_w
        local bar_right   = value_left - 6 * sx

        text(a, cx, yy + 17 * sy, label, C.text, 17 * sx, row == 0)
        local barx = cx + 96 * sx
        local bw = bar_right - barx
        rect(a, barx, yy + 15 * sy, bw, 4 * sy, C.track, 0x10)
        rect(a, barx, yy + 15 * sy, bw * pct, 4 * sy, colour, 0)
        text(a, value_right, yy + 17 * sy, val, colour, 19 * sx, true, 6)

        hit.rows[#hit.rows + 1] = {
            x1 = cx - 10 * sx, y1 = yy,
            x2 = cx + (cw + 20) * sx, y2 = yy + 34 * sy,
            index = -row - 1,
            kind = "meter",
            meter = row == 0 and "volume" or "boost",
            bar_x1 = barx,
            bar_x2 = barx + bw,
        }

        -- Reload + mute only on the volume row.
        if row == 0 then
            local rx = cx + 72 * sx
            local ry = yy + 12 * sy
            local rsize = 28 * sx
            local hover_size = 12 * sx
            hit.reload = { rx - hover_size, ry - hover_size, rx + hover_size, ry + hover_size }

            -- Reload: grows 25% + accent color on hover.
            local reload_base_size  = rsize * 1.2
            local reload_hover_size = reload_base_size * 1.25
            local reload_size = hover.reload and reload_hover_size or reload_base_size

            a:new_event()
            a:append(string.format(
                "{\\pos(%.1f,%.1f)\\an5\\bord0\\shad0\\1c&H%s&\\fs%.1f\\fnSegoe UI}",
                rx, ry, hover.reload and C.accent or C.faint, reload_size))
            a:append("\u{1F504}")

            -- Mute: grows 25% + dark goldenrod on hover.
            local mx = cx + cw * sx - btn_size / 2 + 4 * sx
            local my = yy + 17 * sy
            hit.mute = { mx - btn_size / 2, my - btn_size / 2,
                         mx + btn_size / 2, my + btn_size / 2 }
            local mute_icon = audio.muted and "\u{1F507}" or "\u{1F50A}"
            local mute_base_size  = 33 * sx
            local mute_hover_size = mute_base_size * 1.25
            local mute_color = hover.mute and C.mute_hover
                            or (audio.muted and C.amber or C.hi)
            local mute_size  = hover.mute and mute_hover_size or mute_base_size
            text(a, mx, my, mute_icon, mute_color, mute_size, false, 5)
        end
    end

    if s.layout == "quick" or s.key_en == "audio" then
        -- Meters sit 10px higher than the content below them.
        top = top - 10 * sy

        draw_meter(T("Volume"),
            audio.muted and T("MUTED") or (audio.volume and audio.volume .. "%" or "--"),
            (audio.volume or 0) / 100, C.blue, 0)
        draw_meter(T("Audio Boost"),
            audio.boost .. "%",
            (audio.boost - 100) / (BOOST - 100), C.accent, 1)

        local eff_str, eff_colour = compute_effective_gain()
        local yy_eff = top + 2 * 34 * sy
        text(a, cx + cw * sx, yy_eff + 2 * sy, eff_str, eff_colour, 13 * sx, false, 6)

        -- Content below the meters (e.g. HELP) starts right after them.
        top = top + 80 * sy
    end

    -- Card grids
    if s.flat then
        -- Flat layout: headers + all cards visible at once.
        hit.tabs = {}
        hit.cards = {}
        local cols, gap = 3, 12 * sx
        local cardw = (cw * sx - gap * (cols - 1)) / cols
        local cardh = 55 * sy
        local gy = top
        local card_global = 0
        local bottom_limit = Y(P.y + P.h) - 30 * sy

        for _, t in ipairs(s.tabs) do
            text(a, cx, gy + 12 * sy, t.name, C.accent, 12 * sx, true)
            gy = gy + 26 * sy

            local col = 0
            for _, q in ipairs(t.cards) do
                card_global = card_global + 1
                local px = cx + col * (cardw + gap)
                local py = gy
                if py + cardh <= bottom_limit then
                    draw_card(a, q, px, py, cardw, cardh, card_global == cursor)
                    hit.cards[card_global] = { px, py, px + cardw, py + cardh, index = card_global }
                end

                col = col + 1
                if col >= cols then
                    col = 0
                    gy = gy + cardh + gap
                end
            end
            if col > 0 then
                gy = gy + cardh + gap
            end
            gy = gy + 4 * sy
        end
    elseif s.layout == "grid" or s.layout == "quick" then
        local ti = tabs[section] or 1
        if ti > #s.tabs then ti = 1 end
        tabs[section] = ti
        local g = s.tabs[ti]
        local tx, ty = cx, top
        hit.tabs = {}
        local maxright = cx + cw * sx
        local lasty = ty
        local row1_right = cx -- right edge of the tabs on the first row (for the seasonal art)

-- Estimated text width in "units": bytes are not characters in UTF-8.
-- 1-byte and 2-byte chars (latin, accents) = latin; 3/4-byte chars (CJK, kana) = wide.
local function text_units(name, latin, wide)
    local n = 0
    for i = 1, #name do
        local b = name:byte(i)
        if b < 0x80 or (b >= 0xC0 and b < 0xE0) then n = n + latin
        elseif b >= 0xE0 then n = n + wide end
        -- 0x80..0xBF are continuation bytes: already counted by their lead byte
    end
    return n
end

        for i, t in ipairs(s.tabs) do
            local tw  = (text_units(t.name,  6.0, 14) + 40) * sx
            if tx + tw > maxright and tx > cx then
                tx = cx
                ty = ty + 38 * sy
            end
            local on = i == ti
            rect(a, tx, ty, tw, 30 * sy, on and C.accent or C.card, on and 0 or 0x18)
            if not on then
                rect(a, tx, ty, tw, 1, C.cardedge, 0x30)
                rect(a, tx, ty + 29 * sy, tw, 1, C.cardedge, 0x30)
            end
            text(a, tx + tw / 2, ty + 15 * sy, t.name, on and C.panel or C.text, 17 * sx, on, 5)
            hit.tabs[#hit.tabs + 1] = { tx, ty, tx + tw, ty + 30 * sy, index = i, sub = false }
            tx = tx + tw + 8 * sx
            lasty = ty
            if ty == top then row1_right = tx end
        end

        -- Theme illustration in the free space to the right of the tab row
        -- (only themes that have art; includes date-forced seasonal themes).
        do
            local eff_name = effective_theme(current_theme)
            if has_season_art(eff_name) then
                local meters = (s.layout == "quick" or s.key_en == "audio")
                local art_y0 = meters and top or (by + 6 * sy)
                local art_h  = (top + 30 * sy) - art_y0
                local art_rx = cx + cw * sx
                draw_season_art(a, eff_name, art_rx, art_y0, art_h,
                    art_rx - (row1_right + 14 * sx))
            end
        end

        -- Second-level subtabs (e.g. BEZELS -> NSO).
        local active_cards
        if g.subtabs then
            local sti = subtabs[section] or 1
            if sti > #g.subtabs then sti = 1 end
            subtabs[section] = sti

            tx = cx
            ty = lasty + 38 * sy

            for i, st in ipairs(g.subtabs) do
                local stw = (text_units(st.name, 5.0, 14) + 40) * sx
                if tx + stw > maxright and tx > cx then
                    tx = cx
                    ty = ty + 38 * sy
                end
                local on = i == sti
                rect(a, tx, ty, stw, 30 * sy, on and C.accent or C.card, on and 0 or 0x18)
                if not on then
                    rect(a, tx, ty, stw, 1, C.cardedge, 0x30)
                    rect(a, tx, ty + 29 * sy, stw, 1, C.cardedge, 0x30)
                end
                text(a, tx + stw / 2, ty + 15 * sy, st.name, on and C.panel or C.text, 17 * sx, on, 5)
                hit.tabs[#hit.tabs + 1] = { tx, ty, tx + stw, ty + 30 * sy, index = i, sub = true }
                tx = tx + stw + 8 * sx
                lasty = ty
            end

            active_cards = g.subtabs[sti].cards
        else
            active_cards = g.cards
        end

        local gy = lasty + 46 * sy
        hit.cards = {}
        local cols, gap = 3, 12 * sx
        local cardw = (cw * sx - gap * (cols - 1)) / cols
        local cardh = 55 * sy

        for i, q in ipairs(active_cards) do
            local px = cx + ((i - 1) % cols) * (cardw + gap)
            local py = gy + math.floor((i - 1) / cols) * (cardh + gap)
            if py + cardh > Y(P.y + P.h) - 30 * sy then break end

            draw_card(a, q, px, py, cardw, cardh, i == cursor)
            hit.cards[i] = { px, py, px + cardw, py + cardh, index = i }
        end
    else
        -- List layout: rows of actions with optional headings.
        local r = s.rows()
        local max = math.floor((P.h - HH - 44) / 34)
        if cursor < scroll + 1 then scroll = cursor - 1 end
        if cursor > scroll + max then scroll = cursor - max end
        if scroll < 0 then scroll = 0 end

        local d = 0
        for i = scroll + 1, #r do
            if d >= max then break end
            local q = r[i]
            local yy = cy + d * 36 * sy
            if q.kind ~= "head" then
                hit.rows[#hit.rows + 1] = {
                    x1 = cx - 10 * sx, y1 = yy,
                    x2 = cx + (cw + 20) * sx, y2 = yy + 36 * sy,
                    index = i,
                    kind = q.kind,
                    meter = q.meter,
                }
            end
            if q.kind == "head" then
                text(a, cx, yy + 17 * sy, q.label, C.dim, 11 * sx, true)
            elseif q.kind == "meter" then
                local isv = q.meter == "volume"
                local v = isv and audio.volume or audio.boost
                local pc = isv and ((v or 0) / 100) or ((v - 100) / (BOOST - 100))
                local suf = isv and (v and v .. "%" or "--") or v .. "%"
                if isv and audio.muted then suf = T("MUTED") end
                text(a, cx, yy + 17 * sy, q.label, C.text, 13 * sx, i == cursor)
                local barx, bw = cx + 96 * sx, (cw - 162) * sx
                rect(a, barx, yy + 15 * sy, bw, 4 * sy, C.track, 0x10)
                rect(a, barx, yy + 15 * sy, bw * pc, 4 * sy, isv and C.blue or C.accent, 0)
                text(a, cx + cw * sx, yy + 17 * sy, suf, isv and C.hi or C.accent, 15 * sx, true, 6)
                local hr = hit.rows[#hit.rows]
                hr.bar_x1 = barx
                hr.bar_x2 = barx + bw
            else
                local sel = i == cursor
                if sel then
                    rect(a, cx - 10 * sx, yy, (cw + 20) * sx, 36 * sy, C.active, 0x20)
                    rect(a, cx - 10 * sx, yy, 3 * sx, 36 * sy, C.accent, 0)
                end
                local is_on = false
                if active and q.id and active == q.id then is_on = true end
                local offset = 0
                if is_on then
                    text(a, cx + 20 * sx, yy + 17 * sy, "\u{2713}", C.accent, 14 * sx, true, 4)
                    offset = 24
                end
                text(a, cx + offset * sx, yy + 17 * sy, q.label, sel and C.hi or C.text, 13 * sx, sel)
                local v = q.value and q.value() or nil
                if v then
                    text(a, cx + cw * sx, yy + 17 * sy, v,
                        v == "REC" and C.accent or C.faint, 12 * sx, true, 6)
                end
            end
            d = d + 1
        end
    end

    -- Footer
    local current_desc = s.description
    if s.tabs and not s.flat and (s.layout == "grid" or s.layout == "quick") then
        local ti = tabs[section] or 1
        if ti > #s.tabs then ti = 1 end
        local active_tab = s.tabs[ti]
        if active_tab and active_tab.description and active_tab.description ~= "" then
            current_desc = active_tab.description
        end
    end

    if current_desc and current_desc ~= "" then
        local sep_y  = Y(P.y + P.h) - 42 * sy
        local desc_y = Y(P.y + P.h) - 55 * sy
        rect(a, cx, sep_y, cw * sx, 1, C.edge, 0x10)
        rect(a, cx - 10 * sx, desc_y - 12 * sy,
             cw * sx + 20 * sx, 24 * sy, C.active, 0x18)

        -- Split on "|" into colored prefix + body (or single-color if no prefix).
        local prefix, body = current_desc:match("^(.-)|(.*)$")
        if prefix and prefix ~= "" then
            local prefix_w = #prefix * 18 * 0.35 * sx + 12 * sx
            local body_max = cw * sx - prefix_w
            local body_trunc = truncate_text(body, body_max, 18 * sx)
            local line = string.format("{\\1c&H%s&}%s:{\\1c&H%s&} %s",
                C.text, prefix, C.amber, body_trunc)
            text_raw(a, cx, desc_y, line, 18 * sx, true, 4)
        else
            local desc_trunc = truncate_text(current_desc, cw * sx, 18 * sx)
            text(a, cx, desc_y, desc_trunc, C.amber, 18 * sx, true, 4)
        end
    end

    do  -- scoped so render() keeps few active locals
        local help_kb = T("KEYBOARD: [ARROW KEYS] Move. [ENTER] Apply. [TAB] Change next section. [ESC] Close menu.")
        local help_ms = T("MOUSE: Click any section to choose an option.")
        text(a, cx, Y(P.y + P.h) - 29 * sy, help_kb, C.hi, 14.7 * sx, false)
        text(a, cx, Y(P.y + P.h) - 13 * sy, help_ms, C.hi, 14.7 * sx, false)

        -- Theme illustration at the bottom right, beside the KEYBOARD / MOUSE
        -- help text. Visible in every section, unlike the tab row.
        do
            local eff_name = effective_theme(current_theme)
            if has_season_art(eff_name) then
                -- UTF-8 character count of the widest help line
                local _, n1 = help_kb:gsub("[^\128-\191]", "")
                local _, n2 = help_ms:gsub("[^\128-\191]", "")
                -- estimated text width (avg glyph ~0.37 em, measured)
                local text_w = math.max(n1, n2) * 14.7 * sx * 0.37
                local art_rx = cx + cw * sx
                draw_season_art(a, eff_name, art_rx, Y(P.y + P.h) - 42 * sy, 40 * sy,
                    art_rx - (cx + text_w + 16 * sx))
            end
        end
    end

    -- Skip the update when nothing changed (redundant observer triggers).
    local changed = ov.data ~= a.text or ov.res_x ~= ow or ov.res_y ~= oh
    ov.res_x, ov.res_y, ov.data = ow, oh, a.text
    if changed then ov:update() end
end

-- Throttled entry point: fires immediately, then defers additional calls
-- within ~33ms. Deferred calls are queued (not dropped) so a hover change
-- that arrives during the cooldown still gets rendered right after.
function request_render()
    if render_gate_open then
        render_gate_open = false
        render()
        mp.add_timeout(0.033, function()
            render_gate_open = true
            if pending_render then
                pending_render = false
                request_render()
            end
        end)
    else
        pending_render = true
    end
end

-- ------------------------------------------------------------
-- Edge audio sliders (left-side hover rail)
-- ------------------------------------------------------------
edge_render = function()
    if not edge_visible then
        edge_ov.data = ""
        edge_ov:update()
        return
    end

    local ow = mp.get_property_number("osd-width") or RW
    local oh = mp.get_property_number("osd-height") or RH
    local rail_h = math.min(260, math.max(160, oh - 120))
    local rail_y = math.floor((oh - rail_h) / 2)
    local rail_x, rail_w = 0, 104
    local track_x, boost_x, track_w = 28, 72, 10
    local track_y, track_h = rail_y + 34, rail_h - 68
    local volume = math.max(0, math.min(100, tonumber(audio.volume) or 100))
    local boost = math.max(100, math.min(BOOST, tonumber(audio.boost) or 100))
    local volume_h = math.floor(track_h * volume / 100 + 0.5)
    local boost_h = math.floor(track_h * (boost - 100) / (BOOST - 100) + 0.5)
    local volume_y = track_y + track_h - volume_h
    local boost_y = track_y + track_h - boost_h

    edge_hit = {
        panel = { rail_x, rail_y, rail_x + rail_w, rail_y + rail_h },
        bars = {
            { x1 = 10, x2 = 50, y1 = track_y, y2 = track_y + track_h, meter = "volume" },
            { x1 = 54, x2 = 96, y1 = track_y, y2 = track_y + track_h, meter = "boost" },
        },
    }

    local a = assdraw.ass_new()
    rect(a, rail_x, rail_y, rail_w, rail_h, C.panel, 0x12)
    rect(a, rail_w - 1, rail_y, 1, rail_h, C.edge, 0x00)
    rect(a, track_x, track_y, track_w, track_h, C.track, 0x00)
    rect(a, track_x, volume_y, track_w, volume_h, C.accent, 0x00)
    rect(a, 23, volume_y - 2, 20, 4, C.hi, 0x00)
    rect(a, boost_x, track_y, track_w, track_h, C.track, 0x00)
    rect(a, boost_x, boost_y, track_w, boost_h, C.amber, 0x00)
    rect(a, 67, boost_y - 2, 20, 4, C.hi, 0x00)
    text(a, 29, rail_y + 17, T("VOL"), C.dim, 11, true, 5)
    text(a, 77, rail_y + 17, T("BST"), C.dim, 11, true, 5)
    text(a, 29, rail_y + rail_h - 15, string.format("%d", volume), C.hi, 12, true, 5)
    text(a, 77, rail_y + rail_h - 15, string.format("%d", boost), C.hi, 12, true, 5)

    edge_ov.res_x, edge_ov.res_y = ow, oh
    edge_ov.data = a.text
    edge_ov:update()
end

local function edge_unbind()
    if not edge_bound then return end
    mp.remove_key_binding("msc_edge_lmb")
    edge_bound = false
end

local function edge_hide()
    if edge_hide_timer then edge_hide_timer:kill(); edge_hide_timer = nil end
    edge_drag = false
    edge_visible = false
    edge_hit = nil
    edge_unbind()
    if edge_window_dragging ~= nil then
        mp.set_property("window-dragging", edge_window_dragging and "yes" or "no")
        edge_window_dragging = nil
    end
    edge_render()
end

local function toggle_edge_enabled()
    local enabled = not edge_enabled
    local ok, err = settings.write("hover_volume.txt", enabled and "yes\n" or "no\n")
    if not ok then
        msg.error("Cannot save hover volume setting: " .. tostring(err))
        osd(T("Could not save hover volume setting"))
        return
    end
    edge_enabled = enabled
    mp.set_property_bool("user-data/hover-volume", edge_enabled)
    if not edge_enabled then edge_hide() end
    if visible then request_render() end
end

local function edge_show()
    if not edge_enabled then return end
    if edge_hide_timer then edge_hide_timer:kill(); edge_hide_timer = nil end
    if edge_visible then return end
    edge_visible = true
    -- Disable window-dragging while the rail is available (else slider
    -- drags would move the capture window).
    edge_window_dragging = mp.get_property_bool("window-dragging", true)
    mp.set_property("window-dragging", "no")
    audio_refresh()
    edge_render()
    mp.add_forced_key_binding("MBTN_LEFT", "msc_edge_lmb", function(e)
        local x, y = pos()
        if e.event == "down" and edge_hit and x and y then
            for _, bar in ipairs(edge_hit.bars or {}) do
                if inside(bar, x, y) then
                    edge_drag = bar
                    edge_set_from_y(y, bar)
                    break
                end
            end
        elseif e.event == "up" and edge_drag then
            local meter = edge_drag.meter
            edge_drag = false
            if meter == "boost" then
                schedule_boost_send(audio.boost or 100)
            else
                schedule_volume_send(audio.volume or 100)
            end
        end
    end, { complex = true })
    edge_bound = true
end

edge_set_from_y = function(y, bar)
    local b = bar or edge_drag
    if not b or not y then return end
    local f = (b.y2 - y) / (b.y2 - b.y1)
    f = math.max(0, math.min(1, f))
    if b.meter == "boost" then
        audio.boost = math.floor((100 + f * (BOOST - 100)) / 25 + 0.5) * 25
    else
        audio.volume = math.floor(f * 100 + 0.5)
        if using_native_audio() then volset(audio.volume) end
    end
    edge_render()
end

local edge_mouse_initialized = false
local edge_mouse_x, edge_mouse_y
local function edge_mousemove()
    local mouse = mp.get_property_native("mouse-pos")
    if not mouse then return end
    local x, y = mouse.x, mouse.y
    local moved = x ~= edge_mouse_x or y ~= edge_mouse_y
    edge_mouse_x, edge_mouse_y = x, y
    -- First snapshot is often (0,0): use it as baseline without triggering.
    if not edge_mouse_initialized then
        edge_mouse_initialized = true
        return
    end
    if visible or not edge_enabled then return end
    if not x or not y then return end

    if edge_drag then
        edge_set_from_y(y, edge_drag)
        return
    end

    if not mouse.hover then
        if edge_visible and not edge_hide_timer then
            edge_hide_timer = mp.add_timeout(1.0, edge_hide)
        end
        return
    end
    if not moved and not edge_visible then return end

    -- First 10px = reveal zone; once shown, whole rail stays interactive.
    if (x >= 0 and x <= 10) or (edge_hit and inside(edge_hit.panel, x, y)) then
        edge_show()
        return
    end

    if edge_visible and not edge_hide_timer then
        edge_hide_timer = mp.add_timeout(1.0, edge_hide)
    end
end

-- ------------------------------------------------------------
-- Input handling
-- ------------------------------------------------------------
inside = function(box, x, y)
    if not box then return false end
    local x1, y1, x2, y2 = box[1] or box.x1, box[2] or box.y1, box[3] or box.x2, box[4] or box.y2
    return x >= x1 and x <= x2 and y >= y1 and y <= y2
end

pos = function()
    local m = mp.get_property_native("mouse-pos")
    return m and m.x, m and m.y
end

-- Slider drag. Guards against NaN, division by zero, stale hitboxes.
local function fromx(h, x)
    if not h or not h.bar_x1 or not h.bar_x2 then return end
    if h.bar_x2 == h.bar_x1 then return end
    local f = (x - h.bar_x1) / (h.bar_x2 - h.bar_x1)
    if f ~= f then return end
    f = math.max(0, math.min(1, f))
    if h.meter == "volume" then
        local v = math.floor(f * 100 + 0.5)
        if v == audio.volume then return end
        if using_native_audio() then
            volset(v) -- sets audio.volume, redraws and sends
        else
            audio.volume = v
            request_render()
        end
    else
        local b = math.floor((100 + f * (BOOST - 100)) / 25 + 0.5) * 25
        if b == audio.boost then return end
        audio.boost = b
        request_render()
    end
end

local function stopdrag()
    if timer then
        timer:kill()
        timer = nil
    end
    if drag then
        local which = drag.meter
        drag = nil
        if which == "volume" then
            local v = audio.volume
            if type(v) == "number" then
                schedule_volume_send(v)
            end
        elseif which == "boost" then
            local b = audio.boost
            if type(b) == "number" then
                schedule_boost_send(b)
            end
        end
    end
end

local function switch_section_and_refresh(new_section)
    if #SECTIONS == 0 then return end
    if new_section < 1 or new_section > #SECTIONS then return end
    if section == new_section then return end
    section = new_section
    cursor = first()
    scroll = 0
    audio_refreshed = false
    local s = SECTIONS[section]
    if s.key_en == "quick" or s.key_en == "audio" then
        audio_refresh()
        audio_refreshed = true
    end
    render()
end

-- MENU OPTIONS button: open the menu options view, or go back to the section we came from.
local function toggle_themes_section()
    if not THEMES_IDX then return end
    if section == THEMES_IDX then
        local back = themes_return
        if not back or back < 1 or back >= THEMES_IDX then back = 1 end
        switch_section_and_refresh(back)
    else
        themes_return = section
        switch_section_and_refresh(THEMES_IDX)
    end
end

local function run_card(q)
    if not q or not q.run then return end
    q.run()
    if q.close_after then
        hide()
    else
        render()
        trigger_auto_hide()
    end
end

local function activate()
    local cs = gridcards()
    if cs then
        run_card(cs[cursor])
        return
    end
    run_card(SECTIONS[section].rows()[cursor])
end

local function move(d)
    local cs = gridcards()
    if cs then
        cursor = math.max(1, math.min(#cs, cursor + d * 3))
        render()
        return
    end
    local r = SECTIONS[section].rows()
    local i = cursor
    for _ = 1, #r do
        i = i + d
        if i < 1 then i = #r elseif i > #r then i = 1 end
        if r[i].kind ~= "head" then
            cursor = i
            render()
            return
        end
    end
end

local function sw(d)
    local n = #SECTIONS
    -- The hidden Themes section is only reachable through its sidebar button.
    while n > 0 and SECTIONS[n].hidden do n = n - 1 end
    if n == 0 then return end
    local s = section + d
    if section > n then
        s = d > 0 and 1 or n
    elseif s < 1 then s = n elseif s > n then s = 1 end
    switch_section_and_refresh(s)
end

local function horiz(d)
    local cs = gridcards()
    if cs then
        local s = SECTIONS[section]
        if s.flat then
            cursor = math.max(1, math.min(#cs, cursor + d))
            render()
            return
        end
        local i = cursor + d
        if i < 1 or i > #cs then
            -- Step to the next subtab (if any) or level-1 tab.
            local ti = tabs[section] or 1
            local g = s.tabs[ti]
            if g.subtabs then
                local sti = subtabs[section] or 1
                local new_sti = sti + d
                if new_sti < 1 or new_sti > #g.subtabs then
                    local t = ti + d
                    if t < 1 then t = #s.tabs elseif t > #s.tabs then t = 1 end
                    tabs[section] = t
                    subtabs[section] = 1
                else
                    subtabs[section] = new_sti
                end
            else
                local t = ti + d
                if t < 1 then t = #s.tabs elseif t > #s.tabs then t = 1 end
                tabs[section] = t
            end
            cursor = 1
        else
            cursor = i
        end
        render()
        return
    end

    local q = SECTIONS[section].rows()[cursor]
    if q and q.kind == "meter" then
        if q.meter == "volume" then
            volset((audio.volume or 100) + d * 5)
        else
            boostset(audio.boost + d * 25)
        end
    else
        local target = section + d
        if THEMES_IDX and target >= THEMES_IDX then return end
        switch_section_and_refresh(target)
    end
end

local function mouseup()
    stopdrag()
end

local function unbind()
    if not bound then return end
    for i = 1, 11 do mp.remove_key_binding("msc_key" .. i) end
    mp.remove_key_binding("msc_esc")
    mp.remove_key_binding("msc_rmb")
    mp.remove_key_binding("msc_lmb")
    mp.remove_key_binding("msc_lmb_dbl")
    mp.unobserve_property(mousemove)
    bound = false
end

function hide()
    if not visible then return end
    visible = false
    cancel_hide_timer()
    for _, k in ipairs(HOVER_KEYS) do hover[k] = false end
    stopdrag()
    unbind()
    reset_hit()
    ov.data = ""
    ov:update()
    mp.set_property("user-data/menu_visible", "no")
    mp.commandv("script-message-to", "nso_retro", "msc-menu-visible", "no")
end

function mousemove(_, m)
    if not visible then return end
    local x, y = m and m.x, m and m.y
    if not x then return end

    if drag then
        fromx(drag, x)
        return
    end

    local changed, any = false, false
    for _, k in ipairs(HOVER_KEYS) do
        local now = hit[k] and inside(hit[k], x, y) or false
        if now ~= hover[k] then
            hover[k] = now
            changed = true
        end
        if now then any = true end
    end
    if changed then
        request_render()
        return
    end
    if any then return end

    for _, h in ipairs(hit.rows) do
        if inside(h, x, y) and h.index > 0 and cursor ~= h.index then
            cursor = h.index
            request_render()
            return
        end
    end
end

local card_locks = {}
local CARD_DEBOUNCE = 1.2

local function card_lock_key(h)
    if not h then return nil end
    return string.format("%.0f:%.0f:%.0f:%.0f",
        h[1] or 0, h[2] or 0, h[3] or 0, h[4] or 0)
end

local function should_run_card(h)
    local k = card_lock_key(h)
    if not k then return false end
    if card_locks[k] then return false end
    card_locks[k] = true
    mp.add_timeout(CARD_DEBOUNCE, function() card_locks[k] = nil end)
    return true
end

local function mousedown()
    if not visible then return end

    -- If the window size changed since the last draw, redraw first so the
    -- hitboxes match the real mouse coordinates.
    local cur_ow = mp.get_property_number("osd-width") or RW
    local cur_oh = mp.get_property_number("osd-height") or RH
    if cur_ow ~= last_ow or cur_oh ~= last_oh then render() end

    local x, y = pos()
    if not x then return end
    if not inside(hit.panel, x, y) then hide(); return end
    if hit.close and inside(hit.close, x, y) then hide(); return end
    if hit.quit and inside(hit.quit, x, y) then mp.command("quit"); return end
    if hit.clean and inside(hit.clean, x, y) then cleanall(); return end
    if hit.themes and inside(hit.themes, x, y) then toggle_themes_section(); return end
    if hit.reload and inside(hit.reload, x, y) then audio_refresh(nil, true); return end
    if hit.mute and inside(hit.mute, x, y) then
        -- Optimistic flip; observers overwrite if the backend disagrees.
        audio.muted = not audio.muted
        render()
        mute()
        return
    end
    if hit.audio_icon and inside(hit.audio_icon, x, y) then
        audio.muted = not audio.muted
        render()
        mute()
        return
    end
    if hit.fps_icon and inside(hit.fps_icon, x, y) then
        mp.commandv("script-message", "cycle-fps")
        return
    end
    if hit.res_icon and inside(hit.res_icon, x, y) then
        local idx = get_effective_res_idx()
        local next_idx = (idx % #resolutions) + 1
        mp.set_property("user-data/capture_resolution", resolutions[next_idx].val)
        mp.command(resolutions[next_idx].cmd)
        render()
        return
    end

    if hit.pin and inside(hit.pin, x, y) then
        mp.command("cycle ontop")
        render()
        return
    end

    if hit.screenshot and inside(hit.screenshot, x, y) then
        mp.commandv("script-message", "msc-screenshot")
        hide()
        return
    end
    if hit.record and inside(hit.record, x, y) then
        mp.commandv("script-message-to", "autocompress", "toggle-record")
        hide()
        return
    end
    if hit.lang and inside(hit.lang, x, y) then
        toggle_language()
        return
    end

    for i, h in ipairs(hit.side) do
        if inside(h, x, y) then
            switch_section_and_refresh(i)
            return
        end
    end

    for _, h in ipairs(hit.tabs or {}) do
        if inside(h, x, y) then
            if h.sub then
                subtabs[section] = h.index
            else
                tabs[section] = h.index
                subtabs[section] = 1
            end
            cursor = 1
            render()
            return
        end
    end

    for i, h in ipairs(hit.cards or {}) do
        if inside(h, x, y) then
            if not should_run_card(h) then return end
            cursor = i
            local cs = gridcards()
            run_card(cs and cs[cursor])
            return
        end
    end

    for _, h in ipairs(hit.rows) do
        if inside(h, x, y) then
            if h.index > 0 then cursor = h.index end
            if h.kind == "meter" then
                if timer then timer:kill(); timer = nil end
                drag = h
                fromx(h, x)
                timer = mp.add_periodic_timer(0.03, function()
                    if drag then
                        local px = pos()
                        if px then fromx(drag, px) end
                    end
                end)
            else
                run_card(SECTIONS[section].rows()[cursor])
            end
            return
        end
    end
    render()
end

local K = {
    { "UP", function() move(-1) end },
    { "DOWN", function() move(1) end },
    { "LEFT", function() horiz(-1) end },
    { "RIGHT", function() horiz(1) end },
    { "ENTER", activate },
    { "KP_ENTER", activate },
    { "TAB", function() sw(1) end },
    { "PGUP", function() sw(-1) end },
    { "PGDWN", function() sw(1) end },
    { "WHEEL_UP", function() move(-1) end },
    { "WHEEL_DOWN", function() move(1) end },
}

local function bind()
    if bound then return end
    for i, k in ipairs(K) do
        mp.add_forced_key_binding(k[1], "msc_key" .. i, k[2], { repeatable = true })
    end
    mp.add_forced_key_binding("ESC", "msc_esc", hide)
    mp.add_forced_key_binding("MBTN_RIGHT", "msc_rmb", hide)
    -- Swallow double-click so card actions don't trigger fullscreen.
    mp.add_forced_key_binding("MBTN_LEFT_DBL", "msc_lmb_dbl", function() end)

    mp.add_forced_key_binding("MBTN_LEFT", "msc_lmb", function(e)
        if e.event == "down" then mousedown() elseif e.event == "up" then mouseup() end
    end, { complex = true })
    mp.observe_property("mouse-pos", "native", mousemove)
    bound = true
end

-- ------------------------------------------------------------
-- Show / Toggle
-- ------------------------------------------------------------
function show()
    if visible then return end
    if mp.get_property_native("user-data/menu_locked") then return end
    edge_hide()
    visible = true
    mp.set_property("user-data/menu_visible", "yes")
    mp.commandv("script-message-to", "nso_retro", "msc-menu-visible", "yes")
    cancel_hide_timer()
    apply_theme(current_theme, false) -- re-evaluate date-forced themes
    if section > #SECTIONS then section = 1 end
    -- Never reopen straight into the hidden Menu Options view.
    if SECTIONS[section] and SECTIONS[section].hidden then
        local back = themes_return
        section = (back and SECTIONS[back] and not SECTIONS[back].hidden) and back or 1
    end
    cursor = first()
    scroll = 0

    refresh_app_version()
    device_refresh()
    bind()
    audio_refresh(nil, true)
    audio_refreshed = true
    render()
end

local function toggle()
    if visible then hide() else show() end
end

mp.add_key_binding(nil, "toggle-overlay", toggle)
mp.register_script_message("toggle-overlay", toggle)
mp.register_script_message("close-overlay", hide)
mp.register_script_message("toggle-hover-volume", toggle_edge_enabled)

mp.register_script_message("toggle-menu-lock", function()
    local locked = mp.get_property_native("user-data/menu_locked") or false
    local new_locked = not locked
    mp.set_property_bool("user-data/menu_locked", new_locked)
    if new_locked and visible then hide() end
end)

mp.register_script_message("reload-lang", function()
    reload_and_keep_state()
    if visible then
        render()
    end
end)

mp.register_script_message("reload-language", function()
    set_language_and_reload(current_lang_code())
end)

-- Prime the audio cache shortly after startup (if the menu is still closed).
mp.add_timeout(1.0, function()
    if not visible then
        audio_refresh(1, true)
    end
end)

-- Watch for resolution changes to update the UI immediately.
mp.observe_property("user-data/capture_resolution", "string", function(_, val)
    if not val then return end
    if visible then request_render() end
end)

-- FPS mode / native-fps comparison changed (fps_switcher.lua): refresh the TV icon color.
mp.observe_property("user-data/capture_fps", "string", function()
    if visible then request_render() end
end)
mp.observe_property("user-data/capture_fps_rel", "string", function()
    if visible then request_render() end
end)

-- Monitor native resolution changes (e.g. swapping input source)
-- to refresh the status text.
mp.observe_property("video-params/h", "number", function()
    if visible then request_render() end
end)

-- Re-render when the OSD size changes (stretch, window size, fullscreen,
-- rotation...). Otherwise the overlay and its hitboxes stay at the old size.
local function on_osd_size_changed()
    if visible then request_render() end
    if edge_visible then edge_render() end
end
mp.observe_property("osd-width", "number", on_osd_size_changed)
mp.observe_property("osd-height", "number", on_osd_size_changed)

-- Audio observers use request_render() (throttled) to collapse rapid
-- bursts from WASAPI during a drag into at most ~30 renders/sec.
-- They also carry the Windows-mixer volume to the menu when the
-- reload button asks msc_audio to re-read the session volume.
mp.observe_property("volume", "number", function(_, value)
    if using_native_audio() and value then
        audio.volume = math.floor(value + 0.5)
        if visible then request_render() end
        if edge_visible then edge_render() end
    end
end)
mp.observe_property("mute", "bool", function(_, value)
    if using_native_audio() then
        audio.muted = value and true or false
        if visible then request_render() end
        if edge_visible then edge_render() end
    end
end)
mp.observe_property("user-data/audio-boost", "native", function(_, value)
    if using_native_audio() and value then
        audio.boost = tonumber(value) or 100
        if visible then request_render() end
        if edge_visible then edge_render() end
    end
end)
mp.observe_property("user-data/audio-mode", "native", function()
    cached_native_audio = nil   -- invalidate: backend may have switched
    audio_refreshed = false
    if visible or edge_visible then audio_refresh() end
end)
mp.observe_property("user-data/audio-active-mode", "native", function()
    cached_native_audio = nil   -- invalidate: backend may have switched
    audio_refreshed = false
    if visible or edge_visible then audio_refresh() end
end)

-- Repaint when "ontop" changes from anywhere, so the pin reflects state.
mp.observe_property("ontop", "bool", function()
    if visible then render() end
end)

-- Hover-volume side panel (left screen edge).
mp.observe_property("mouse-pos", "native", edge_mousemove)

mp.register_event("shutdown", function()
    hide()
    edge_hide()
end)

msg.info("MSC overlay loaded (build-D, notifies nso_retro). Use script-message toggle-overlay.")
