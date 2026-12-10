-- Calico system configuration:
-- Hyprland 0.57.2 + calico-shell (zui) + ColorSync-grade FP16/P3 color management
-- + square-corner materials, plain-blur shell layers, and left-aligned traffic lights.

hl.plugin.load("@hyprbarsPlugin@/lib/libhyprbars.so")
-- hymission: Mission Control style overview.
hl.plugin.load("@hymissionPlugin@/lib/libhymission.so")

-- Pointer & runtime environment
hl.env("XCURSOR_THEME", "Bibata-Modern-Ice")
hl.env("XCURSOR_SIZE", "32")
hl.env("HYPRCURSOR_SIZE", "32")
hl.env("LANG", "en_US.UTF-8")
hl.env("LC_ALL", "")
hl.env("LOCALE_ARCHIVE", "/run/current-system/sw/lib/locale/locale-archive")
hl.env("MAGPIE_EXECUTABLE", "/run/current-system/sw/bin/magpie")
-- Pure Wayland session (no X11/XWayland) & slimmed headless Fcitx5
hl.env("GDK_BACKEND", "wayland")
hl.env("QT_QPA_PLATFORM", "wayland")
hl.env("SDL_VIDEODRIVER", "wayland")
hl.env("ELECTRON_OZONE_PLATFORM_HINT", "wayland")
hl.env("FCITX_NO_X11", "1")

-- Monitors: default auto-configuration (override per host in ~/.config/calico-shell/hyprland.lua).
hl.monitor({
    output   = "",
    mode     = "preferred",
    position = "auto",
    scale    = "auto",
})

hl.config({
    xwayland = {
        enabled = false,
    },

    general = {
        border_size = 1,
        gaps_in     = 6,
        gaps_out    = 10,
        layout      = "dwindle",

        col = {
            -- 1 px translucent specular glass rim (macOS dark window edge).
            active_border   = "rgba(ffffff24)",
            inactive_border = "rgba(ffffff0d)",
        },

        -- Conventional desktop floating resize behavior without holding SUPER.
        resize_on_border        = true,
        hover_icon_on_border    = true,
        extend_border_grab_area = 15,

        snap = {
            enabled      = true,
            monitor_gap  = 10,
            window_gap   = 10,
            respect_gaps = true,
        },
    },

    dwindle = {
        preserve_split = true,
    },

    master = {
        new_status = "master",
    },

    group = {
        col = {
            border_active          = "rgba(ffffff2e)",
            border_inactive        = "rgba(ffffff12)",
            border_locked_active   = "rgba(ff9f0a66)",
            border_locked_inactive = "rgba(ffffff12)",
        },
        groupbar = {
            col = {
                active          = "rgba(ffffff24)",
                inactive        = "rgba(ffffff0d)",
                locked_active   = "rgba(ff9f0a55)",
                locked_inactive = "rgba(ffffff0d)",
            },
        },
    },

    decoration = {
        -- Square corners on windows by default (configurable in calico-shell settings).
        rounding       = 0,
        rounding_power = 2.0,

        active_opacity   = 1.0,
        inactive_opacity = 1.0,

        -- Soft downward-offset ambient drop shadow.
        shadow = {
            enabled        = true,
            range          = 30,
            render_power   = 3,
            offset         = { 0, 8 },
            scale          = 0.99,
            color          = "rgba(00000047)",
            color_inactive = "rgba(0000002b)",
        },

        -- Linear-light Acrylic vibrancy on windows; plain frosted blur on calico-* shell layers (D27).
        blur = {
            enabled                   = true,
            variant                   = "acrylic",
            size                      = 6,
            passes                    = 3,
            contrast                  = 1.04,
            brightness                = 0.96,
            noise                     = 0.012,
            vibrancy                  = 0.22,
            vibrancy_darkness         = 0.12,
            popups                    = true,
            popups_ignorealpha        = 0.15,
            input_methods             = true,
            input_methods_ignorealpha = 0.15,
            acrylic = {
                refraction  = 2,
                bulb        = 6,
                clarity     = 0.03,
                aberration  = 0.0,
                tint        = "rgba(1c1c1e16)",
            },
        },
    },

    -- Strict ColorSync pipeline: FP16 linear-light blending, piecewise sRGB EOTF for
    -- untagged SDR clients, EDID P3 gamut mapping, async KMS commit, and auto-HDR.
    render = {
        cm_enabled            = true,
        cm_sdr_eotf           = "srgb",
        cm_auto_hdr           = 2,
        use_fp16              = 1,
        fp16_sdr_tf           = 1,
        non_shader_cm         = 2,
        async_commit          = true,
        new_render_scheduling = true,
        -- Scan out fullscreen opaque dmabuf clients (Mime games) on the
        -- primary plane instead of compositing them. Value 1, not 2: not
        -- every game declares content-type game. Clients that do (Mime
        -- does) are also recognized by other compositors. Rejected
        -- arrangements fall back to composition per frame; watch the
        -- DS_BLOCK_* lines in the Hyprland log when it does not engage.
        direct_scanout        = 1,
    },

    animations = {
        enabled = true,
    },

    input = {
        kb_layout      = "us",
        follow_mouse   = 1,
        natural_scroll = false,
        touchpad = {
            natural_scroll = true,
        },
    },

    -- Cursor follows focus: a keyboard focus change moves the pointer to the
    -- center of the focused window. Calico sets this live from
    -- [hyprland] cursor_follows_focus in shell.toml (no_warps = not that value).
    cursor = {
        no_warps = false,
    },

    layers = {
        allow_new_top_layers_over_existing_fullscreen = true,
    },

    misc = {
        force_default_wallpaper    = 0,
        disable_hyprland_logo      = true,
        disable_splash_rendering   = true,
        disable_watchdog_warning   = true,
        allow_session_lock_restore = true,
        background_color           = 0x141416,
        vrr                        = 1,
    },

    debug = {
        enable_stdout_logs = false,
        disable_logs       = true,
    },
})

-- Optional Calico Hyprland patch keys: only set when the running compositor defines them.
if hl.get_config then
    local ok_skip, skip_val = pcall(hl.get_config, "decoration.blur.acrylic.skip_layers")
    if ok_skip and skip_val ~= nil then
        -- D27: calico-* surfaces draw their own glass rims in zui and get plain blur here.
        hl.config({ decoration = { blur = { acrylic = { skip_layers = "^calico-" } } } })
    end
    local ok_ime, ime_val = pcall(hl.get_config, "animations.ime_popup_ms")
    if ok_ime and ime_val ~= nil then
        hl.config({ animations = { ime_popup_ms = 180 } })
    end
end

-- Animations: the curves and leaves of the upstream Hyprland example hyprland.lua.
hl.curve("easeOutQuint",   { type = "bezier", points = { {0.23, 1},    {0.32, 1}    } })
hl.curve("easeInOutCubic", { type = "bezier", points = { {0.65, 0.05}, {0.36, 1}    } })
hl.curve("linear",         { type = "bezier", points = { {0, 0},       {1, 1}       } })
hl.curve("almostLinear",   { type = "bezier", points = { {0.5, 0.5},   {0.75, 1}    } })
hl.curve("quick",          { type = "bezier", points = { {0.15, 0},    {0.1, 1}     } })
hl.curve("easy",           { type = "spring", mass = 1, stiffness = 1800, damping = 85 })

hl.animation({ leaf = "global",        enabled = true,  speed = 2.0,  bezier = "default" })
hl.animation({ leaf = "border",        enabled = true,  speed = 1.8,  bezier = "easeOutQuint" })
hl.animation({ leaf = "windows",       enabled = true,  speed = 1.8,  bezier = "easeOutQuint" })
hl.animation({ leaf = "windowsIn",     enabled = true,  speed = 1.8,  bezier = "easeOutQuint", style = "popin 87%" })
hl.animation({ leaf = "windowsOut",    enabled = true,  speed = 1.4,  bezier = "linear",       style = "popin 87%" })
hl.animation({ leaf = "fadeIn",        enabled = true,  speed = 1.5,  bezier = "almostLinear" })
hl.animation({ leaf = "fadeOut",       enabled = true,  speed = 1.4,  bezier = "almostLinear" })
hl.animation({ leaf = "fade",          enabled = true,  speed = 1.6,  bezier = "quick" })
hl.animation({ leaf = "layers",        enabled = true,  speed = 1.8,  bezier = "easeOutQuint" })
hl.animation({ leaf = "layersIn",      enabled = true,  speed = 1.8,  bezier = "easeOutQuint", style = "fade" })
hl.animation({ leaf = "layersOut",     enabled = true,  speed = 1.4,  bezier = "linear",       style = "fade" })
hl.animation({ leaf = "fadeLayersIn",  enabled = true,  speed = 1.5,  bezier = "almostLinear" })
hl.animation({ leaf = "fadeLayersOut", enabled = true,  speed = 1.3,  bezier = "almostLinear" })
hl.animation({ leaf = "workspaces",    enabled = true,  speed = 1.8,  bezier = "almostLinear", style = "fade" })
hl.animation({ leaf = "workspacesIn",  enabled = true,  speed = 1.2,  bezier = "almostLinear", style = "fade" })
hl.animation({ leaf = "workspacesOut", enabled = true,  speed = 1.8,  bezier = "almostLinear", style = "fade" })
hl.animation({ leaf = "zoomFactor",    enabled = true,  speed = 2.0,  bezier = "quick" })

-- Trackpad gestures (Mission Control & Launcher)
hl.gesture({ fingers = 3, direction = "up",         action = function() if hl.plugin and hl.plugin.hymission then hl.plugin.hymission.toggle("forceall") end end })
hl.gesture({ fingers = 3, direction = "down",       action = function() hl.exec_cmd("@calicoShellBin@ launcher toggle") end })
hl.gesture({ fingers = 3, direction = "horizontal", action = "workspace" })
hl.gesture({ fingers = 4, direction = "horizontal", action = "workspace" })

-- Global Floating/Tiling desktop rule (toggled live by calico-shell)
calicoFloatingRule = hl.window_rule({
    name  = "calico-floating-desktop",
    match = { class = ".*" },
    float = true,
})
calicoFloatingRule:set_enabled(false)

-- Keep Tern isolated in special:tern
hl.window_rule({
    name      = "tern-special-only",
    match     = { class = "^so\\.stencil\\.tern$" },
    workspace = "special:tern",
})

-- Chrome draws its own frame (CSD) with a semi-transparent border. Blur makes
-- that border a light frosted band around the window. Chrome content is opaque,
-- so no blur changes only the frame.
hl.window_rule({
    name    = "chrome-no-blur",
    match   = { class = "^(google-chrome|chromium-browser|chromium)$" },
    no_blur = true,
})

-- Picture-in-Picture floating rule
hl.window_rule({
    name  = "pip-floating",
    match = { title = "^(Picture-in-Picture|Picture in picture)$" },
    float = true,
    pin   = true,
})

-- calico-shell surfaces: plain blur (skip_layers excludes them from acrylic).
for _, ns in ipairs({ "calico-bar", "calico-dock" }) do
    hl.layer_rule({
        name         = ns,
        match        = { namespace = "^" .. ns .. "$" },
        blur         = true,
        ignore_alpha = 0.12,
        no_anim      = true,
    })
end
for _, ns in ipairs({ "calico-popup", "calico-menu", "calico-notifications", "calico-osd", "calico-launcher", "calico-clipboard", "calico-ime" }) do
    hl.layer_rule({
        name         = ns,
        match        = { namespace = "^" .. ns .. "$" },
        blur         = true,
        ignore_alpha = 0.25,
        no_anim      = true,
    })
end
hl.layer_rule({
    name         = "calico-switcher",
    match        = { namespace = "^calico-switcher$" },
    blur         = true,
    ignore_alpha = 0.50,
    no_anim      = true,
})
hl.layer_rule({
    name    = "calico-genie",
    match   = { namespace = "^calico-genie$" },
    no_anim = true,
})
hl.layer_rule({
    name    = "calico-edit",
    match   = { namespace = "^calico-edit$" },
    no_anim = true,
})
hl.window_rule({
    name   = "calico-settings",
    match  = { class = "^com\\.calico\\.Settings$" },
    float  = true,
    center = true,
})
-- Screenshot helpers: no fade. The frozen hyprpicker image appears at once,
-- and the slurp selection layer is gone before grim captures the region.
hl.layer_rule({
    name    = "screenshot-helpers",
    match   = { namespace = "^(hyprpicker|selection)$" },
    no_anim = true,
})

-- Left-aligned Traffic Light server-side titlebar (hyprbars, enabled in floating mode)
if hl.plugin and hl.plugin.hyprbars then
    -- Suppress compositor titlebar on native CSD apps
    hl.window_rule({
        name  = "calico-native-csd",
        match = { class = "^(com\\.calico\\.Settings|org\\.gnome\\..*|google-chrome|so\\.stencil\\.tern|xdg-desktop-portal-.*)$" },
        ["hyprbars:no_bar"] = true,
    })

    hl.config({
        plugin = {
            hyprbars = {
                enabled                    = false,
                bar_height                 = 30,
                bar_color                  = "rgba(1e1e20bf)",
                bar_blur                   = true,
                ["col.text"]               = "rgba(f5f5f7e6)",
                inactive_button_color      = "rgba(8e8e9359)",
                bar_text_size              = 12,
                bar_text_weight            = 500,
                bar_text_font              = "Inter",
                bar_text_align             = "center",
                bar_buttons_alignment      = "left",
                bar_padding                = 12,
                bar_button_padding         = 8,
                bar_part_of_window         = true,
                bar_precedence_over_border = true,
                icon_on_hover              = true,
                on_double_click            = "calico:maximize",
            },
        },
    })

    -- With bar_buttons_alignment = "left", buttons[0..2] render left-to-right:
    -- Red Close (#ff5f57), Yellow Minimize (#febc2e), Green Zoom (#28c840).
    hl.plugin.hyprbars.add_button({
        bg_color = "rgba(ff5f57ff)",
        fg_color = "rgba(4c0002d9)",
        size     = 13,
        icon     = "×",
        action   = "calico:close",
    })
    hl.plugin.hyprbars.add_button({
        bg_color = "rgba(febc2eff)",
        fg_color = "rgba(5c3c00d9)",
        size     = 13,
        icon     = "−",
        action   = "@calicoShellBin@ minimize",
    })
    hl.plugin.hyprbars.add_button({
        bg_color = "rgba(28c840ff)",
        fg_color = "rgba(004d0dd9)",
        size     = 13,
        icon     = "+",
        action   = "calico:maximize",
    })
end

-- Keybindings: Calico integration
hl.bind("SUPER + SHIFT + Escape",   hl.dsp.exit())
hl.bind("CTRL + ALT + BackSpace",   hl.dsp.exit())
hl.bind("SUPER + L",                hl.dsp.exec_cmd("@calicoShellBin@ lock"))
hl.bind("SUPER + CTRL + R",         hl.dsp.exec_cmd("/run/current-system/sw/bin/sv restart \"$XDG_RUNTIME_DIR/calico/sv/calico-shell\""))
hl.bind("SUPER + Escape",           hl.dsp.release_input_capture())
hl.bind("SUPER + ALT + Escape",     hl.dsp.window.kill())
hl.bind("SUPER + Q",                hl.dsp.window.close())
hl.bind("SUPER + K",                hl.dsp.window.close())
hl.bind("ALT + F4",                 hl.dsp.window.close())

-- Launchers, Overviews & Applications
hl.bind("SUPER + Return",           hl.dsp.exec_cmd("/run/current-system/sw/bin/ghostty"))
hl.bind("SUPER + SHIFT + Return",   hl.dsp.exec_cmd("/run/current-system/sw/bin/ghostty"))
hl.bind("SUPER + slash",            hl.dsp.exec_cmd("@calicoShellBin@ launcher toggle"))
hl.bind("SUPER + R",                hl.dsp.exec_cmd("@calicoShellBin@ launcher toggle"))
-- A tap on the Super key (press and release without other keys) toggles the Launcher.
hl.bind("SUPER + Super_L",          hl.dsp.exec_cmd("@calicoShellBin@ launcher toggle"), { release = true, description = "Launcher" })
hl.bind("SUPER + Super_R",          hl.dsp.exec_cmd("@calicoShellBin@ launcher toggle"), { release = true, description = "Launcher" })
-- hymission: quiet focus feedback. The selected preview grows by 4 % on the
-- window spring; no focus ring.
if hl.plugin and hl.plugin.hymission then
    hl.config({
        plugin = {
            hymission = {
                selected_expand_scale    = 1.04,
                hover_expand_scale       = 1.04,
                hover_relayout_animation = "windowsMove",
                show_focus_indicator     = 0,
            },
        },
    })
    pcall(hl.unbind, "SUPER + A")
    pcall(hl.unbind, "SUPER + Tab")
    hl.bind("SUPER + A", function ()
        hl.plugin.hymission.toggle("forceall")
    end, { description = "Mission Control (all workspaces)" })
    hl.bind("SUPER + Tab", function ()
        hl.plugin.hymission.toggle()
    end, { description = "Mission Control (current workspace)" })
end
-- Super+W maximizes the focused window and restores it.
hl.bind("SUPER + W",                hl.dsp.window.fullscreen({ mode = "maximized", action = "toggle" }))
hl.bind("SUPER + comma",            hl.dsp.exec_cmd("@calicoShellBin@ settings"))
hl.bind("SUPER + E",                hl.dsp.exec_cmd("/run/current-system/sw/bin/luciole"))
hl.bind("SUPER + B",                hl.dsp.exec_cmd("/run/current-system/sw/bin/xdg-open about:blank"))
hl.bind("SUPER + O",                hl.dsp.exec_cmd("/run/current-system/sw/bin/obsidian"))
hl.bind("SUPER + S",                hl.dsp.workspace.toggle_special("tern"))
hl.bind("SUPER + grave",            hl.dsp.workspace.toggle_special("magic"))
hl.bind("SUPER + Space",            hl.dsp.exec_cmd("/run/current-system/sw/bin/fcitx5-remote -t"))
hl.bind("SUPER + SHIFT + Space",    hl.dsp.exec_cmd("hyprctl switchxkblayout all next"))

-- Window states: Float, Fullscreen, Maximize, Dock Minimize, Clipboard History, Flip 3D Switcher
hl.bind("SUPER + V",                hl.dsp.exec_cmd("@calicoShellBin@ clipboard toggle"))
hl.bind("SUPER + G",                hl.dsp.window.float({ action = "toggle" }))
hl.bind("SUPER + F",                hl.dsp.window.fullscreen({ mode = "fullscreen" }))
hl.bind("SUPER + F11",              hl.dsp.window.fullscreen({ mode = "fullscreen" }))
hl.bind("SUPER + Z",                hl.dsp.window.fullscreen({ mode = "maximized", action = "toggle" }))
hl.bind("SUPER + M",                hl.dsp.exec_cmd("@calicoShellBin@ minimize"))
hl.bind("ALT + Tab",                hl.dsp.exec_cmd("@calicoShellBin@ switcher next"))
hl.bind("ALT + SHIFT + Tab",        hl.dsp.exec_cmd("@calicoShellBin@ switcher prev"))

-- Directional focus & swap
for _, dir in ipairs({
    { key = "left",  dir = "left"  },
    { key = "right", dir = "right" },
    { key = "up",    dir = "up"    },
    { key = "down",  dir = "down"  },
}) do
    hl.bind("SUPER + " .. dir.key,         hl.dsp.focus({ direction = dir.dir }))
    hl.bind("SUPER + SHIFT + " .. dir.key, hl.dsp.window.swap({ direction = dir.dir }))
end

-- Workspace navigation & window movement
-- on_current_monitor: SUPER + N brings workspace N to the focused monitor.
-- Without it, a workspace that lives on another output (for example an
-- HDMI audio splitter that shows up as a screen) takes the focus there,
-- and nothing changes on the screen you look at.
for i = 1, 9 do
    hl.bind("SUPER + " .. i,         hl.dsp.focus({ workspace = i, on_current_monitor = true }))
    hl.bind("SUPER + SHIFT + " .. i, hl.dsp.window.move({ workspace = i }))
end
hl.bind("SUPER + 0",                hl.dsp.focus({ workspace = "previous" }))
hl.bind("SUPER + SHIFT + 0",        hl.dsp.window.move({ workspace = "previous" }))
hl.bind("SUPER + Page_Up",          hl.dsp.exec_cmd("@workspacePrevCmd@"))
hl.bind("SUPER + Page_Down",        hl.dsp.exec_cmd("@workspaceNextCmd@"))
hl.bind("SUPER + CTRL + left",      hl.dsp.focus({ workspace = "r-1" }))
hl.bind("SUPER + CTRL + right",     hl.dsp.focus({ workspace = "r+1" }))
hl.bind("SUPER + ALT + left",       hl.dsp.focus({ workspace = "r-1" }))
hl.bind("SUPER + ALT + right",      hl.dsp.focus({ workspace = "r+1" }))
hl.bind("SUPER + CTRL + SHIFT + left",  hl.dsp.window.move({ workspace = "r-1" }))
hl.bind("SUPER + CTRL + SHIFT + right", hl.dsp.window.move({ workspace = "r+1" }))
hl.bind("SUPER + ALT + SHIFT + left",   hl.dsp.window.move({ workspace = "r-1" }))
hl.bind("SUPER + ALT + SHIFT + right",  hl.dsp.window.move({ workspace = "r+1" }))
hl.bind("SUPER + mouse_down",       hl.dsp.focus({ workspace = "r+1" }))
hl.bind("SUPER + mouse_up",         hl.dsp.focus({ workspace = "r-1" }))

-- 2% keyboard window resize
local function resizeStep(axis)
    local mon = hl.get_active_monitor()
    if not mon then return 24 end
    return math.max(1, math.floor((axis == "x" and mon.width or mon.height) * 0.02))
end
local function resizeBy(dx, dy)
    return function()
        hl.dispatch(hl.dsp.window.resize({
            x = dx ~= 0 and dx * resizeStep("x") or 0,
            y = dy ~= 0 and dy * resizeStep("y") or 0,
            relative = true,
        }))
    end
end
hl.bind("SUPER + minus",         resizeBy(-1, 0), { repeating = true })
hl.bind("SUPER + equal",         resizeBy(1, 0),  { repeating = true })
hl.bind("SUPER + SHIFT + minus", resizeBy(0, -1), { repeating = true })
hl.bind("SUPER + SHIFT + equal", resizeBy(0, 1),  { repeating = true })

-- Mouse drag / resize
hl.bind("SUPER + mouse:272", hl.dsp.window.drag(),   { mouse = true })
hl.bind("SUPER + mouse:273", hl.dsp.window.resize(), { mouse = true })

-- Screenshots, Audio, Brightness & Media
-- Print: instant full screenshot (file + clipboard).
-- SUPER + Print: frozen region screenshot to file + clipboard (D7).
-- SUPER + SHIFT + S: frozen region screenshot to clipboard.
hl.bind("Print",                    hl.dsp.exec_cmd("@screenshotFullCmd@"))
hl.bind("SUPER + Print",            hl.dsp.exec_cmd("@screenshotRegionCmd@"))
hl.bind("SUPER + SHIFT + S",        hl.dsp.exec_cmd("@screenshotClipCmd@"))
hl.bind("XF86AudioRaiseVolume",     hl.dsp.exec_cmd("@calicoShellBin@ volume up || /run/current-system/sw/bin/wpctl set-volume -l 1.5 @DEFAULT_AUDIO_SINK@ 5%+"), { locked = true, repeating = true })
hl.bind("XF86AudioLowerVolume",     hl.dsp.exec_cmd("@calicoShellBin@ volume down || /run/current-system/sw/bin/wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-"),      { locked = true, repeating = true })
hl.bind("XF86AudioMute",            hl.dsp.exec_cmd("@calicoShellBin@ volume mute || /run/current-system/sw/bin/wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"),     { locked = true })
hl.bind("XF86AudioMicMute",         hl.dsp.exec_cmd("/run/current-system/sw/bin/wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle"),   { locked = true })
hl.bind("XF86MonBrightnessUp",      hl.dsp.exec_cmd("/run/current-system/sw/bin/brightnessctl set +5%"),                          { locked = true, repeating = true })
hl.bind("XF86MonBrightnessDown",    hl.dsp.exec_cmd("/run/current-system/sw/bin/brightnessctl set 5%-"),                          { locked = true, repeating = true })
hl.bind("SUPER + XF86AudioRaiseVolume", hl.dsp.exec_cmd("/run/current-system/sw/bin/brightnessctl set +5%"),                      { locked = true, repeating = true })
hl.bind("SUPER + XF86AudioLowerVolume", hl.dsp.exec_cmd("/run/current-system/sw/bin/brightnessctl set 5%-"),                      { locked = true, repeating = true })
hl.bind("XF86AudioPlay",            hl.dsp.exec_cmd("/run/current-system/sw/bin/playerctl play-pause"),                           { locked = true })
hl.bind("XF86AudioPause",           hl.dsp.exec_cmd("/run/current-system/sw/bin/playerctl play-pause"),                           { locked = true })
hl.bind("XF86AudioPrev",            hl.dsp.exec_cmd("/run/current-system/sw/bin/playerctl previous"),                             { locked = true })
hl.bind("XF86AudioNext",            hl.dsp.exec_cmd("/run/current-system/sw/bin/playerctl next"),                                 { locked = true })

-- Load Calico auto-generated Hyprland settings (managed by calico-shell settings)
pcall(dofile, (os.getenv("XDG_CONFIG_HOME") or ((os.getenv("HOME") or "") .. "/.config")) .. "/calico-shell/hyprland.lua")

-- Load the user shortcuts (managed by the Shortcuts page of calico-shell settings).
-- pcall: a missing or bad file does not stop the configuration.
pcall(dofile, (os.getenv("XDG_CONFIG_HOME") or ((os.getenv("HOME") or "") .. "/.config")) .. "/calico-shell/binds.lua")
