# Manual Calico Hyprland Setup & User NixOS Flake Guide (Default Off)

**English** | [简体中文](hyprland-manual-setup.zh-CN.md) · [Arch / Ubuntu Clean-System Guide](distros-arch-ubuntu.md) · [← Back to README](../README.md)

This guide documents how to manually assemble the full **Calico + Hyprland** desktop combination—matching the reference Calico session layout (`config/`, `patches/`, `addons/`, `nix/calico-session.nix`)—and includes a standalone **User NixOS `flake.nix` template where Calico is opt-in and disabled (`false`) by default**.

> **Note**: Stock unpatched Hyprland already runs `calico-shell` out of the box (see [Installation Guide](install.md)). Follow this guide when you want to reproduce the complete Calico compositor stack (Acrylic layer-skipping blur, floating traffic-light `hyprbars`, `hymission` overview, headless Fcitx5 Kimpanel + `Tab` grid, FP16/P3 ColorSync pipeline, and `calico-shell` hot-reload hooks).

---

## 1. Components in the Calico Hyprland Combination

| Layer | Component / Source | Role | Required |
|---|---|---|---|
| **1. Compositor** | Hyprland 0.57+ (`hyprland.lua`, optional `xwayland.enabled = false`) | Main Wayland compositor communicating with `calico-shell` | Yes |
| **2. Optional Hyprland Patches** | `patches/hyprland/*.patch` | ① `hyprland-ime-popup-motion.patch` (`ime_popup_ms`)<br>② `hyprland-acrylic-skip-layers.patch` (`skip_layers = "^calico-"` prevents double blur/rim artifacts on shell surfaces)<br>③ `hyprland-ime-cursor-rect.patch` (pushes `imecursor>>` caret coordinates over Socket2) | Recommended (stock Hyprland 0.57 works without them; if unpatched, delete the `skip_layers` and `ime_popup_ms` lines) |
| **3. Floating Titlebars** | `hyprbars` + `patches/hyprbars/hyprbars-direct-actions.patch` | Left-aligned macOS traffic-light buttons (`calico:close` / `calico-shell minimize` / `calico:maximize`), automatically enabled in Floating mode and hidden in Tiling mode | Optional |
| **4. Overview** | [`hymission`](https://github.com/gfhdhytghd/hymission) + `patches/hymission/*.patch` | Mission Control workspace/window overview (`Super+A` / `Super+Tab` / 3-finger swipe up) | Optional |
| **5. IME Stack** | Headless Fcitx5 + Kimpanel + [`addons/fcitx5-calico-grid`](../addons/fcitx5-calico-grid) + [`addons/hypr-ime-cursor`](../addons/hypr-ime-cursor) | Disables `classicui`; routes candidates via `org.kde.impanel` with `Tab` 3×3 / 5×9 grid expansion & color Emoji support | Recommended for CJK |
| **6. Assets** | `neoline-icons` / `Cutefish` + `Materia-dark-trans-compact-wal` + `Bibata-Modern-Ice` | Matching icons, translucent GTK theme, and cursor theme | Optional |
| **7. Shell & Helpers** | `calico-shell` + `grim` / `slurp` / `hyprpicker` + `xdg-desktop-portal-{hyprland,gtk}` | Live UI + Settings hot-reload (`calico-shell/{hyprland,binds,window-rules}.lua`) | Yes |

---

## 2. Manual `~/.config/hypr/hyprland.lua` Walkthrough

### Step 1: Pure-Wayland Environment & Plugins

```lua
-- Cursor & Pure-Wayland environment
hl.env("XCURSOR_THEME", "Bibata-Modern-Ice")
hl.env("XCURSOR_SIZE", "32")
hl.env("HYPRCURSOR_SIZE", "32")
hl.env("GDK_BACKEND", "wayland")
hl.env("QT_QPA_PLATFORM", "wayland")
hl.env("SDL_VIDEODRIVER", "wayland")
hl.env("ELECTRON_OZONE_PLATFORM_HINT", "wayland")
hl.env("FCITX_NO_X11", "1")

-- Load compositor plugins if built/installed (adjust paths to your distro)
pcall(hl.plugin.load, "/usr/lib/hyprland/libhyprbars.so")
pcall(hl.plugin.load, "/usr/lib/hyprland/libhymission.so")
-- addons/hypr-ime-cursor (unpatched Hyprland only): the Calico-generated hyprland.lua
-- included in Step 4 loads /usr/lib/libhypr-ime-cursor.so (Arch release package path),
-- /usr/lib/hyprland/libhypr-ime-cursor.so, or /usr/local/lib/libhypr-ime-cursor.so.
-- Load it here only if you installed it to another path:
-- pcall(hl.plugin.load, "/path/to/libhypr-ime-cursor.so")
```

### Step 2: Layout, Borders, Acrylic Blur & ColorSync Render Pipeline

```lua
hl.config({
    -- Set xwayland.enabled = true if you run X11/Wine/Steam apps
    xwayland = { enabled = false },

    general = {
        border_size = 1,
        gaps_in     = 6,
        gaps_out    = 10,
        layout      = "scrolling", -- Matches calico-shell [tiling] mode = "scroll"
        col = {
            active_border   = "rgba(ffffff24)",
            inactive_border = "rgba(ffffff0d)",
        },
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

    dwindle   = { preserve_split = true },
    master    = { new_status = "master" },
    scrolling = {
        column_width             = 0.55,
        follow_focus             = 1,
        fullscreen_on_one_column = true,
    },

    decoration = {
        rounding         = 18,
        rounding_power   = 2.0,
        active_opacity   = 1.0,
        inactive_opacity = 1.0,
        shadow = {
            enabled        = true,
            range          = 30,
            render_power   = 3,
            offset         = { 0, 8 },
            scale          = 0.99,
            color          = "rgba(00000047)",
            color_inactive = "rgba(0000002b)",
        },
        blur = {
            enabled                   = true,
            -- Stock Hyprland 0.57 supports `variant = "acrylic"` and acrylic{}.
            -- Only `skip_layers` needs patches/hyprland/hyprland-acrylic-skip-layers.patch.
            -- On stock Hyprland, delete the `skip_layers` line.
            variant                   = "acrylic",
            size                      = 6,
            passes                    = 3,
            contrast                  = 1.04,
            brightness                = 0.96,
            noise                     = 0.025,
            vibrancy                  = 0.17,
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
                skip_layers = "^calico-",
            },
        },
    },

    render = {
        cm_enabled            = true,
        cm_sdr_eotf           = "srgb",
        cm_auto_hdr           = 2,
        use_fp16              = 1,
        fp16_sdr_tf           = 1,
        non_shader_cm         = 2,
        async_commit          = true,
        new_render_scheduling = true,
    },

    animations = {
        enabled      = true,
        ime_popup_ms = 180, -- Requires hyprland-ime-popup-motion.patch; omit on stock Hyprland
    },

    input = {
        kb_layout      = "us",
        follow_mouse   = 1,
        natural_scroll = false,
        touchpad       = { natural_scroll = true },
    },

    cursor = { no_warps = false },
    layers = { allow_new_top_layers_over_existing_fullscreen = true },

    misc = {
        force_default_wallpaper    = 0,
        disable_hyprland_logo      = true,
        disable_splash_rendering   = true,
        disable_watchdog_warning   = true,
        allow_session_lock_restore = true,
        background_color           = 0x141416,
        vrr                        = 1,
    },
})
```

### Step 3: Layer Rules, Window Rules & Floating Traffic-Light Titlebars

```lua
for _, ns in ipairs({ "calico-bar", "calico-dock" }) do
    hl.layer_rule({
        name = ns, match = { namespace = "^" .. ns .. "$" },
        blur = true, ignore_alpha = 0.12, no_anim = true,
    })
end

for _, ns in ipairs({
    "calico-popup", "calico-menu", "calico-notifications",
    "calico-osd", "calico-launcher", "calico-clipboard",
    "calico-ime", "calico-guide",
}) do
    hl.layer_rule({
        name = ns, match = { namespace = "^" .. ns .. "$" },
        blur = true, ignore_alpha = 0.25, no_anim = true,
    })
end

hl.layer_rule({
    name = "calico-switcher", match = { namespace = "^calico-switcher$" },
    blur = true, ignore_alpha = 0.50, no_anim = true,
})

for _, ns in ipairs({ "calico-genie", "calico-edit", "calico-power" }) do
    hl.layer_rule({
        name = ns, match = { namespace = "^" .. ns .. "$" }, no_anim = true,
    })
end

hl.layer_rule({
    name = "screenshot-helpers", match = { namespace = "^(hyprpicker|selection)$" },
    no_anim = true,
})

hl.window_rule({
    name = "calico-settings", match = { class = "^com\\.calico\\.Settings$" },
    float = true, center = true,
})

calicoFloatingRule = hl.window_rule({
    name = "calico-floating-desktop", match = { class = ".*" }, float = true,
})
calicoFloatingRule:set_enabled(false)

if hl.plugin and hl.plugin.hyprbars then
    hl.window_rule({
        name = "calico-native-csd",
        match = {
            class = "^(com\\.calico\\.Settings|org\\.gnome\\..*|google-chrome|xdg-desktop-portal-.*)$",
        },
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
    hl.plugin.hyprbars.add_button({ bg_color = "rgba(ff5f57ff)", fg_color = "rgba(4c0002d9)", size = 13, icon = "×", action = "calico:close" })
    hl.plugin.hyprbars.add_button({ bg_color = "rgba(febc2eff)", fg_color = "rgba(5c3c00d9)", size = 13, icon = "−", action = "calico-shell minimize" })
    hl.plugin.hyprbars.add_button({ bg_color = "rgba(28c840ff)", fg_color = "rgba(004d0dd9)", size = 13, icon = "+", action = "calico:maximize" })
end
```

### Step 4: Keybindings, Autostart & Calico Managed Includes

```lua
hl.bind("SUPER + Return",    hl.dsp.exec_cmd("ghostty"))
hl.bind("SUPER + R",         hl.dsp.exec_cmd("calico-shell launcher toggle"))
hl.bind("SUPER + slash",     hl.dsp.exec_cmd("calico-shell launcher toggle"))
hl.bind("SUPER + Super_L",   hl.dsp.exec_cmd("calico-shell launcher toggle"), { release = true })
hl.bind("SUPER + V",         hl.dsp.exec_cmd("calico-shell clipboard toggle"))
hl.bind("SUPER + comma",     hl.dsp.exec_cmd("calico-shell settings"))
hl.bind("SUPER + L",         hl.dsp.exec_cmd("calico-shell lock"))
hl.bind("SUPER + M",         hl.dsp.exec_cmd("calico-shell minimize"))
hl.bind("SUPER + Q",         hl.dsp.window.close())
hl.bind("SUPER + K",         hl.dsp.window.close())
hl.bind("SUPER + G",         hl.dsp.window.float({ action = "toggle" }))
hl.bind("SUPER + F",         hl.dsp.window.fullscreen({ mode = "fullscreen" }))
hl.bind("SUPER + W",         hl.dsp.window.fullscreen({ mode = "maximized", action = "toggle" }))
hl.bind("ALT + Tab",         hl.dsp.exec_cmd("calico-shell switcher next"))
hl.bind("ALT + SHIFT + Tab", hl.dsp.exec_cmd("calico-shell switcher prev"))
hl.bind("SUPER + Space",     hl.dsp.exec_cmd("fcitx5-remote -t"))

for _, d in ipairs({ "left", "right", "up", "down" }) do
    hl.bind("SUPER + " .. d,         hl.dsp.focus({ direction = d }))
    hl.bind("SUPER + SHIFT + " .. d, hl.dsp.window.swap({ direction = d }))
end
for i = 1, 9 do
    hl.bind("SUPER + " .. i,         hl.dsp.focus({ workspace = i, on_current_monitor = true }))
    hl.bind("SUPER + SHIFT + " .. i, hl.dsp.window.move({ workspace = i }))
end

if hl.plugin and hl.plugin.hymission then
    hl.config({
        plugin = {
            hymission = {
                selected_expand_scale = 1.04,
                hover_expand_scale    = 1.04,
                hover_relayout_animation = "windowsMove",
                show_focus_indicator  = 0,
            },
        },
    })
    hl.bind("SUPER + A",   function() hl.plugin.hymission.toggle("forceall") end)
    hl.bind("SUPER + Tab", function() hl.plugin.hymission.toggle() end)
    hl.gesture({ fingers = 3, direction = "up", action = function() hl.plugin.hymission.toggle("forceall") end })
end
hl.gesture({ fingers = 3, direction = "down", action = function() hl.exec_cmd("calico-shell launcher toggle") end })
hl.gesture({ fingers = 3, direction = "horizontal", action = "workspace" })

hl.bind("XF86AudioRaiseVolume",  hl.dsp.exec_cmd("calico-shell volume up"),   { locked = true, repeating = true })
hl.bind("XF86AudioLowerVolume",  hl.dsp.exec_cmd("calico-shell volume down"), { locked = true, repeating = true })
hl.bind("XF86AudioMute",         hl.dsp.exec_cmd("calico-shell volume mute"), { locked = true })
hl.bind("XF86MonBrightnessUp",   hl.dsp.exec_cmd("brightnessctl set +5%"),     { locked = true, repeating = true })
hl.bind("XF86MonBrightnessDown", hl.dsp.exec_cmd("brightnessctl set 5%-"),     { locked = true, repeating = true })

-- Autostart (Lua has no exec-once; use the hyprland.start event)
hl.on("hyprland.start", function ()
    hl.exec_cmd("calico-shell")
    hl.exec_cmd("fcitx5 -d")
end)

-- Always include calico-shell Settings outputs last
local cfgDir = (os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")) .. "/calico-shell"
pcall(dofile, cfgDir .. "/hyprland.lua")
pcall(dofile, cfgDir .. "/binds.lua")
pcall(dofile, cfgDir .. "/window-rules.lua")
```

### Step 5: Matching `~/.config/calico-shell/shell.toml`

```toml
version = 1

[appearance]
language = "en"
theme = "dark"
accent = "purple"
wallpaper_colors = true
icon_pack = "system"
icon_theme = "Cutefish"
gtk_theme = "Materia-dark-trans-compact-wal"
gtk_scheme = "follow"
cursor_theme = "Bibata-Modern-Ice"
shape = "pill"
ime_skin = "rect"
animations = true
reduce_motion = false
font_scale = 1
glass_opacity = 21
glass_tint = 83
glass_rim = 0
custom_bg = "#348EBB"
custom_card = "#2C2540"
custom_text = "#F5F2FF"
custom_accent = "#BD93F9"
custom_auto_shade = false

[bar]
position = "top"
style = "pill"
islands = true
island_look = "separate"
capsule_mode = "smart"
height = 31
beside_dock = false
show_desktop = "off"
item_media = "off"

[dock]
enabled = true
style = "glass"
autohide = "always"

[tiling]
mode = "scroll"
workspace_modes = "1:scroll,2:tile,5:scroll"

[widgets]
enabled = true
clock_seconds = false
items = ["calendar:-24,212,316,268", "clock:-24,56,316,142"]

[hyprland]
blur_variant = "acrylic"
blur_size = 6
blur_passes = 3
blur_vibrancy = 0.17
blur_noise = 0.025
monitor_vrr = 1

[switcher]
style = "flip"
reflections = false
```

---

## 3. Standalone User NixOS `flake.nix` Template (Disabled by Default)

Save both files to `/etc/nixos/`. With `programs.calicoDesktop.enable = false;`, **nothing is installed or altered by default** until you explicitly flip `enable = true;` (or `installShellOnly = true;`).

### `/etc/nixos/flake.nix`

```nix
{
  description = "My NixOS Configuration (Calico Desktop opt-in, disabled by default)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    calico = {
      url = "github:bintis/calico";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      calico,
      ...
    }:
    {
      nixosConfigurations.my-pc = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = { inherit calico; };
        modules = [
          ./configuration.nix
          ./calico-option.nix

          ({ ... }: {
            programs.calicoDesktop = {
              enable = false;          # Full Calico Hyprland/niri/umbriel session stack (OFF by default)
              installShellOnly = false; # Set true instead if you only want `calico-shell` on an existing WM
            };
          })
        ];
      };
    };
}
```

### `/etc/nixos/calico-option.nix`

```nix
{
  config,
  lib,
  pkgs,
  calico,
  ...
}:
let
  cfg = config.programs.calicoDesktop;
  calicoPkgs = import pkgs.path {
    inherit (pkgs.stdenv.hostPlatform) system;
    overlays = [ calico.overlays.default ];
  };
  session = calico.lib.mkCalicoSession { pkgs = calicoPkgs; };
in
{
  options.programs.calicoDesktop = {
    enable = lib.mkEnableOption "the full Calico Wayland session stack (Hyprland/niri/umbriel + Fcitx5 Kimpanel + Portals)";
    installShellOnly = lib.mkEnableOption "only calico-shell and calicoctl without replacing compositor/session setup";
  };

  config = lib.mkMerge [
    (lib.mkIf (cfg.installShellOnly && !cfg.enable) {
      environment.systemPackages = [ calicoPkgs.calico-shell ];
    })

    (lib.mkIf cfg.enable {
      nixpkgs.overlays = [ calico.overlays.default ];

      environment.systemPackages = with pkgs; [
        calico-shell
        session.calicoSuite
        bibata-cursors
        wl-clipboard
        brightnessctl
        playerctl
        networkmanager
      ];

      i18n.inputMethod = {
        enable = true;
        type = "fcitx5";
        fcitx5 = {
          waylandFrontend = true;
          addons = with pkgs; [
            fcitx5-rime
            qt6Packages.fcitx5-chinese-addons
            fcitx5-calico-grid
          ];
        };
      };

      services.displayManager.sessionPackages = [ session.calicoSuite ];
      xdg.portal = {
        enable = true;
        config.common.default = [ "gtk" ];
        extraPortals = [
          pkgs.xdg-desktop-portal-hyprland
          pkgs.xdg-desktop-portal-gtk
        ];
      };

      security.pam.services.calico-lock = { };
    })
  ];
}
```

Rebuild when ready:

```bash
sudo nixos-rebuild switch --flake /etc/nixos#my-pc
```
