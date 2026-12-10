# Calico Shell Installation Guide

**English** | [简体中文](install.zh-CN.md) | [日本語](install.ja.md) · [← Back to README](../README.md)

`calico-shell` is a lightweight, frosted-glass Wayland desktop shell. Installing a single package gives you a complete, ready-to-use desktop interface:

- **Desktop UI**: Top / bottom bar, dock, desktop wallpapers & desktop icons, desktop widgets, app launcher (with search and calculator), control center (media, calendar, weather, system monitor), 3D window switcher (`Alt+Tab`), lock screen, notifications, volume/brightness OSD, clipboard history (`Super+V`), and an IME candidate window.
- **Included Tools**: Standalone graphical Settings app (`calico-shell settings`) and lightweight CLI controller (`calicoctl`).
- **Minimal Default Plugins**: Only **`liuguang`** (low-overhead live/dynamic desktop background) and the built-in compositor drivers (such as **`hyprland`**) ship bundled by default; other plugins can be installed on demand in Settings.

---

## 1. Two Things to Check Before Installing

1. **You are running a Wayland desktop / compositor** (legacy X11 / Xorg sessions are not supported)
   - **Full native support (built-in drivers, auto-detected)**: **Hyprland** (0.57+), **niri**, **COSMIC** (`cosmic-comp`), and **umbriel**.
   - Other Wayland compositors supporting `wlr-layer-shell` (such as Sway, River, or Labwc) can also run the bar, launcher, notifications, and lock screen, though without workspace/window-list integration.
   - **Beginner tip**: On your login screen before entering your password, check the session selector in the corner to make sure a Wayland session (such as Hyprland, niri, or COSMIC) is chosen.
2. **64-bit Linux (`x86_64`) with a Vulkan-capable GPU driver**
   - `calico-shell` renders via Vulkan hardware acceleration. Nearly all Intel, AMD, and NVIDIA GPUs from the past ~10 years support Vulkan.

---

## 2. Choose Your Installation Method

Choose one of the installation methods below:

| Your System | Recommended Method |
|---|---|
| NixOS, or any Linux with Nix installed | [Method 1: NixOS and Nix (Flake)](#method-1-nixos-and-nix-flake) |
| Arch Linux / EndeavourOS / Manjaro | [Method 2: Arch Linux (GitHub Actions Prebuilt Package)](#method-2-arch-linux-github-actions-prebuilt-package) |
| Ubuntu 26.04 LTS+ / Pop!_OS and other Ubuntu 26.04-based | [Method 3: Ubuntu and Debian (.deb Package)](#method-3-ubuntu-and-debian-deb-package) |
| Fedora / openSUSE / Gentoo / No `sudo` access | [Method 4: Generic Linux Binary Archive (Extract and Run)](#method-4-generic-linux-binary-archive-extract-and-run) |

---

## 3. Installation Steps

### Method 1: NixOS and Nix (Flake)

If you already use NixOS or the Nix package manager, you can install directly from the repository Flake without dealing with system libraries manually.

#### Prerequisite: Enable Flakes (skip if already enabled)

- **Standalone Nix users** (Nix installed on Ubuntu / Arch / Fedora, etc.):

  ```bash
  mkdir -p ~/.config/nix
  echo "experimental-features = nix-command flakes" >> ~/.config/nix/nix.conf
  ```

- **NixOS users**: Make sure `/etc/nixos/configuration.nix` includes:

  ```nix
  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  ```

#### Option A: Try It Instantly Without Installing

Run this inside a terminal in your current Wayland desktop:

```bash
nix run github:bintis/calico#calico-shell
```

#### Option B: Install to Your User Profile (Standalone Nix)

```bash
nix profile add github:bintis/calico#calico-shell
```

> **Tip**: If an older version of Nix reports that `add` is unknown, use:
> `nix profile install github:bintis/calico#calico-shell`

- **Upgrade**: `nix profile upgrade calico-shell`
- **Uninstall**: `nix profile remove calico-shell`

> **Standalone Nix on Arch, Ubuntu, Fedora, and other distributions**: The Nix build of `calico-shell` cannot use the GPU driver of the distribution. Without a driver, the shell prints `zui canvas is not available for calico-bar` and shows no bar, dock, or desktop. Start the shell through [nixGL](https://github.com/nix-community/nixGL). Use the same prefix in the autostart command of your compositor:
>
> ```bash
> nix run --impure github:nix-community/nixGL#nixGLIntel -- calico-shell   # Mesa drivers (Intel, AMD)
> ```
>
> The Nix build also cannot lock the screen outside NixOS (see [FAQ 4](#4-how-does-lock-screen-password-authentication-work)). If you need the lock screen, use the distribution package or the tarball.

#### Option C: Add to Your NixOS System `flake.nix` (Recommended on NixOS)

Open your NixOS `flake.nix`, add `calico` as an input, and include `calico-shell` in `environment.systemPackages`:

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    calico = {
      url = "github:bintis/calico";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, calico, ... }: {
    nixosConfigurations.my-pc = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        ./configuration.nix
        ({ pkgs, ... }: {
          environment.systemPackages = [
            calico.packages.${pkgs.stdenv.hostPlatform.system}.calico-shell
            # Optional: uncomment the next line to also install the terminal QQ plugin + qqtui binary
            # calico.packages.${pkgs.stdenv.hostPlatform.system}.calico-plugin-qqtui
          ];
        })
      ];
    };
  };
}
```

Save and rebuild your system:

```bash
sudo nixos-rebuild switch
```

---

### Method 2: Arch Linux (GitHub Actions Prebuilt Package)

Native Arch Linux packages (`.pkg.tar.zst`) are built automatically via GitHub Actions and include `calico-shell`, `calicoctl`, desktop entries, icons, the four compositor drivers, and the `liuguang` plugin (see [§4](#4-bundled-plugins--plugin-management)).

#### Step 1: Download the Package

Go to the [GitHub Releases](https://github.com/bintis/calico/releases) page (or the GitHub Actions artifacts for the version you want) and download the latest Arch package, named like:

```text
calico-shell-*-x86_64.pkg.tar.zst
```

#### Step 2: Install with `pacman`

Open a terminal, go to your downloads folder (usually `~/Downloads`), and run:

```bash
cd ~/Downloads
sudo pacman -U ./calico-shell-*-x86_64.pkg.tar.zst
```

`pacman` automatically pulls all required runtime dependencies (Wayland, Vulkan loader, font/image libraries, etc.) from the official Arch repositories. Press `Y` when prompted.

> **Minimal Arch Install Tip (Vulkan GPU Driver)**
>
> On a freshly installed minimal Arch system, make sure you have installed the Vulkan driver matching your GPU (pick the one for your hardware):
> - Intel integrated / discrete GPU: `sudo pacman -S vulkan-intel`
> - AMD GPU: `sudo pacman -S vulkan-radeon`
> - NVIDIA proprietary driver: `sudo pacman -S nvidia-utils`

#### Upgrade & Uninstall

- **Upgrade**: Download the newer `.pkg.tar.zst` and run `sudo pacman -U ./calico-shell-*-x86_64.pkg.tar.zst` again.
- **Uninstall**: `sudo pacman -R calico-shell`

---

### Method 3: Ubuntu and Debian (.deb Package)

Works on **Ubuntu 26.04 LTS** or newer and distributions based on it. The package is built on Ubuntu 26.04: calico-shell needs libwayland 1.23+ and current Vulkan headers, so Ubuntu 24.04 / 25.x and Debian 13 cannot run it (use the Nix Flake there). The `.deb` package bundles `calico-shell`, `calicoctl`, icons, desktop entry, the four compositor drivers, and the `liuguang` plugin.

#### Step 1: Download the `.deb` Package

Go to the [GitHub Releases](https://github.com/bintis/calico/releases) page and download the `.deb` file, named like:

```text
calico-shell_*_amd64.deb
```

#### Step 2: Install with `apt` (Auto-Resolves Dependencies)

Open a terminal in your downloads directory and run:

```bash
cd ~/Downloads
sudo apt update
sudo apt install ./calico-shell_*_amd64.deb
```

> **Important**: Keep the leading `./` in `./calico-shell_*_amd64.deb`! Running `sudo apt install ./file.deb` automatically downloads and installs all missing runtime dependencies — much easier than running `dpkg -i`.
> You can also right-click the `.deb` file in your file manager and choose **Open With Software Install**.

#### Upgrade & Uninstall

- **Upgrade**: Download the new `.deb` and run `sudo apt install ./calico-shell_*_amd64.deb` again.
- **Uninstall**: `sudo apt remove calico-shell`

---

### Method 4: Generic Linux Binary Archive (Extract and Run)

Ideal for **Fedora, openSUSE, Gentoo, Void Linux**, other Linux distributions, or machines without `sudo` root access.

#### What Is Inside the Archive?

Extracting the archive provides two directories:

- `bin/`: `calico-shell` and the CLI tool `calicoctl`.
- `share/`: The bundled plugins (the four compositor drivers and `liuguang`, in `share/calico-shell/plugins/`), tray icon overrides (`share/calico-shell/tray-icons/`), Settings `.desktop` launcher, app icons, and license files.

> **Important**: `calico-shell` automatically finds its bundled plugins relative to its executable at `../share/calico-shell/plugins`. Always place **`bin` and `share` under the same prefix directory** (e.g., both inside `~/.local` or both inside `/usr/local`), and plugins/icons will work automatically without setting any extra environment variables.

#### Step 1: Download the Binary Archive

Go to [GitHub Releases](https://github.com/bintis/calico/releases) and download the generic Linux tarball (named like `calico-shell-*-x86_64-linux.tar.gz` or `.tar.zst`).

#### Step 2: Extract and Install

**Option A: Install to `~/.local` (Recommended — No `sudo` Required)**

```bash
cd ~/Downloads
mkdir -p calico-unpack ~/.local
tar -xf calico-shell-*linux*.tar.* -C calico-unpack

if [ -d calico-unpack/bin ]; then
  cp -r calico-unpack/bin calico-unpack/share ~/.local/
else
  cp -r calico-unpack/*/bin calico-unpack/*/share ~/.local/
fi
rm -rf calico-unpack
```

Make sure `~/.local/bin` is in your `PATH` (adds it to `~/.bashrc` if missing):

```bash
echo "$PATH" | grep -q "$HOME/.local/bin" || echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc
export PATH="$HOME/.local/bin:$PATH"
```

*(If you use `zsh` or `fish`, add `$HOME/.local/bin` to `~/.zshrc` or run `fish_add_path ~/.local/bin`.)*

**Option B: Install System-Wide to `/usr/local` (Available to All Users & Display Managers)**

```bash
cd ~/Downloads
mkdir -p calico-unpack
tar -xf calico-shell-*linux*.tar.* -C calico-unpack

if [ -d calico-unpack/bin ]; then
  sudo cp -r calico-unpack/bin calico-unpack/share /usr/local/
else
  sudo cp -r calico-unpack/*/bin calico-unpack/*/share /usr/local/
fi
rm -rf calico-unpack
```

#### Runtime Library Check (Only Needed If Launch Complains About a Missing `.so`)

The generic archive links against standard Linux desktop libraries (Wayland, Vulkan Loader, FreeType, HarfBuzz, Fontconfig, `libxkbcommon`, `libpng`, `libjpeg-turbo`, `libwebp`, PAM; plutosvg is linked in statically), most of which are already preinstalled on desktop distros.

If launching reports a missing shared library, run the command below to see exactly which library to install with your distro's package manager:

```bash
ldd "$(command -v calico-shell)" | grep "not found"
```

#### Uninstall

For `~/.local`:

```bash
rm -f ~/.local/bin/calico-shell ~/.local/bin/calicoctl \
      ~/.local/share/applications/com.calico.Settings.desktop \
      ~/.local/share/icons/hicolor/scalable/apps/calico-shell.svg \
      ~/.local/share/pixmaps/calico-shell.svg
rm -rf ~/.local/share/calico-shell ~/.local/share/licenses/calico-shell
```

For `/usr/local`, replace `~/.local` with `/usr/local` and prefix the commands with `sudo`.

---

## 4. Bundled Plugins & Plugin Management

**By default, `calico-shell` bundles only `liuguang` (live/dynamic desktop background, very low resource usage) and the built-in compositor drivers (`hyprland`, `niri`, `cosmic`, `umbriel`)** in `<prefix>/share/calico-shell/plugins/`. Compositor drivers for other sessions stay dormant (zero memory/slot cost), and other optional plugins (`ghostty`, `looking-glass`, `qqtui`) are **not** bundled by default so your setup stays clean until you install what you want.

The Nix package also bundles `taskmgr`. The v0.1.0 Arch, `.deb`, and tarball packages do not include it.

### Official Plugins Overview

| Plugin | Default Packaging | What It Does |
|---|---|---|
| **Hyprland Support** (`hyprland`) | **Bundled & Enabled** | Native Hyprland compositor driver for workspaces, window lists, layouts, live thumbnails, and Settings sync. |
| **Liuguang Live Wallpaper** (`liuguang`) | **Bundled & Enabled** | Low-overhead dynamic video/image desktop background provider with bar menu (requires [liuguang](https://github.com/suluoMISS/liuguang)). |
| **Other Compositor Drivers** (`niri`, `cosmic`, `umbriel`) | Bundled (auto-on per WM) | Dormant outside their session (zero memory/slot cost); automatically activate when running niri, COSMIC, or umbriel. |
| **Ghostty Theme Sync** (`ghostty`) | Optional (not bundled) | Automatically syncs Ghostty terminal background, text color, and glass opacity with the shell. |
| **Looking Glass** (`looking-glass`) | Optional (not bundled) | Reserves a dedicated `LG` workspace exclusively for `looking-glass-client`. |
| **Terminal QQ** (`qqtui`) | Optional (not bundled) | Adds a bar button that toggles a dropdown terminal QQ window (requires `qqtui` plus `ghostty`, `kitty`, or `foot`; separate package `calico-plugin-qqtui` on Nix). |
| **Task Manager** (`taskmgr`) | Bundled & enabled in the Nix package only | Right-click an empty part of the bar, the Dock or the desktop and select **Task Manager**. The window shows: processes, performance, app history, startup apps, users, details, and services. |

### Managing Plugins & Installing Third-Party Plugins

#### Graphical Way (Recommended)

1. Open Settings: run `calico-shell settings` in a terminal, or search for **Calico Settings** in the app launcher.
2. Click **Plugins** in the left sidebar.
3. **Toggle & configure built-in plugins**: Flip switches and adjust options right in the UI (your toggles and settings are saved safely in `~/.config/calico-shell/plugin-state/` and survive upgrades).
4. **Install third-party plugins**: Type a GitHub `OWNER/REPO` (or full Git URL) into **Install plugin** and press Enter — the shell clones it automatically via `git` into `~/.config/calico-shell/plugins/`.
5. **Remove third-party plugins**: Click **Remove** twice to confirm deletion (bundled system plugins cannot be deleted — simply toggle them off if unused).

#### CLI Way (Optional)

```bash
calicoctl plugins list              # List all plugins and their states
calicoctl plugins disable liuguang  # Disable a plugin
calicoctl plugins enable liuguang   # Enable a plugin
```

---

## 5. First Run: Starting the Shell & Setting Up Shortcuts

### 1. Test Run from a Terminal

Open a terminal inside your Wayland session and run:

```bash
calico-shell
```

Within a fraction of a second, the frosted-glass top bar and bottom dock will appear.

> **Tips**:
> - If you already have another bar or notification daemon running (`waybar`, `dunst`, `mako`, `swaync`), close them first so they don't overlap.
> - If another notification daemon currently owns the bus, start with `calico-shell --replace-notifications` to take over cleanly.
> - Open a second terminal and run `calico-shell settings` to customize appearance, bar shape, widgets, and plugins.

### 2. Autostart & Useful Keybindings

Once the test run looks good, add autostart and shortcuts to your compositor's configuration file.

#### Hyprland

Hyprland 0.57 reads Lua only (`~/.config/hypr/hyprland.lua`). It ignores the old `hyprland.conf` format. There are three cases:

- **Fresh install**: On its first start, Hyprland writes a stock `hyprland.lua`. On the first start of `calico-shell`, the shell finds this stock file. It copies the file to `hyprland.lua.calico-backup` and adds the Calico keys to the end of the file. Your other binds stay. If no file exists, the shell writes a new file with the Calico keys. No manual edit is necessary.
- **Existing configuration**: `calico-shell` reads your file and does not change it. The onboarding guide shows the real binds and the conflicts. To add the keys, click **Write recommended keys** in the guide (the shell makes the same backup first), or add the snippet that follows. Remove an old waybar autostart first.
- **Hyprland started with `-c <file>`**: The guide reads that file and writes nothing. Add the snippet to that file.

```lua
-- Autostart calico-shell on login (Lua has no exec-once; use the hyprland.start event)
hl.on("hyprland.start", function ()
    hl.exec_cmd("calico-shell")
end)

-- Common shortcuts (the canonical key table of the onboarding guide).
-- Hyprland runs every bind of a key. pcall(hl.unbind, ...) removes the old bind first.
pcall(hl.unbind, "SUPER + R")
hl.bind("SUPER + R",      hl.dsp.exec_cmd("calico-shell launcher toggle"))
pcall(hl.unbind, "SUPER + Return")
hl.bind("SUPER + Return", hl.dsp.exec_cmd("ghostty || kitty || foot || alacritty"))
pcall(hl.unbind, "SUPER + V")
hl.bind("SUPER + V",      hl.dsp.exec_cmd("calico-shell clipboard toggle"))
pcall(hl.unbind, "SUPER + I")
hl.bind("SUPER + I",      hl.dsp.exec_cmd("calico-shell settings"))
pcall(hl.unbind, "SUPER + E")
hl.bind("SUPER + E",      hl.dsp.exec_cmd("calico-shell edit toggle"))
pcall(hl.unbind, "SUPER + Q")
hl.bind("SUPER + Q",      hl.dsp.window.close())
pcall(hl.unbind, "ALT + Tab")
hl.bind("ALT + Tab",      hl.dsp.exec_cmd("calico-shell switcher next"))
pcall(hl.unbind, "ALT + SHIFT + Tab")
hl.bind("ALT + SHIFT + Tab", hl.dsp.exec_cmd("calico-shell switcher prev"))

-- Overview: Hyprland has no native overview. This key needs the hymission plugin.
if hl.plugin and hl.plugin.hymission then
    pcall(hl.unbind, "SUPER + S")
    hl.bind("SUPER + S", function () hl.plugin.hymission.toggle("forceall") end)
end

-- Volume keys (with on-screen OSD)
pcall(hl.unbind, "XF86AudioRaiseVolume")
hl.bind("XF86AudioRaiseVolume", hl.dsp.exec_cmd("calico-shell volume up"),   { locked = true, repeating = true })
pcall(hl.unbind, "XF86AudioLowerVolume")
hl.bind("XF86AudioLowerVolume", hl.dsp.exec_cmd("calico-shell volume down"), { locked = true, repeating = true })
pcall(hl.unbind, "XF86AudioMute")
hl.bind("XF86AudioMute",        hl.dsp.exec_cmd("calico-shell volume mute"), { locked = true })
```

- If your file has the line `hl.config({ autogenerated = true })`, delete it. Hyprland shows a warning while this line is in the file.
- Without hymission, the guide shows the **Layout / Overview** card as "Not bound".
- Run `Hyprland --verify-config` to check the file.

> **Keep settings-center edits persistent**: append these lines at the end of `~/.config/hypr/hyprland.lua`:
>
> ```lua
> local cfgDir = (os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")) .. "/calico-shell"
> pcall(dofile, cfgDir .. "/hyprland.lua")
> pcall(dofile, cfgDir .. "/binds.lua")
> pcall(dofile, cfgDir .. "/window-rules.lua")
> ```
>
> A full visual/IME/permission example is in section 5 of the [Arch & Ubuntu guide](distros-arch-ubuntu.md).

#### niri

The configuration file is `~/.config/niri/config.kdl`. There are two cases:

- **Fresh install**: On its first start, niri writes a stock `config.kdl`. On the first start of `calico-shell`, the shell finds this stock file. It copies the file to `config.kdl.calico-backup`, adds the Calico keys, and comments out the stock waybar autostart. Your other binds stay. If no file exists, the shell writes a new file with the Calico keys.
- **Existing configuration**: `calico-shell` reads your file and does not change it. Click **Write recommended keys** in the onboarding guide (the shell makes the same backup first), or do the manual steps that follow.

niri accepts only one `binds` block in a file, and only one bind for each key in a file. The stock file already binds `Mod+Q`, `Mod+R`, `Mod+V`, and `Mod+I` to other actions. A bind in an included file replaces the bind of the same key in `config.kdl`. For this reason, put the Calico keys in a separate file:

1. Create the file `~/.config/niri/calico-binds.kdl`:

   ```kdl
   binds {
       Mod+R { spawn "calico-shell" "launcher" "toggle"; }
       Mod+Return { spawn "sh" "-c" "ghostty || kitty || foot || alacritty"; }
       Mod+V { spawn "calico-shell" "clipboard" "toggle"; }
       Mod+I { spawn "calico-shell" "settings"; }
       Mod+E { spawn "calico-shell" "edit" "toggle"; }
       Mod+Q { close-window; }
       Mod+S { toggle-overview; }
       Alt+Tab { spawn "calico-shell" "switcher" "next"; }
       Alt+Shift+Tab { spawn "calico-shell" "switcher" "prev"; }
   }
   ```

2. In `~/.config/niri/config.kdl`, comment out `spawn-at-startup "waybar"` if it is there. Then add these lines at the end of the file:

   ```kdl
   // Autostart calico-shell on login
   spawn-at-startup "calico-shell"
   // The Calico keys (they replace the binds of the same keys above)
   include "calico-binds.kdl"
   // Keep appearance tweaks from Settings persisted (put this line last)
   include optional=true "~/.config/calico-shell/appearance.kdl"
   ```

3. Run `niri validate` to check the configuration.

Note: `include` needs niri 25.11 or newer, and `optional=true` needs niri 26.04 or newer. With an older niri, remove `optional=true` and create an empty file `~/.config/calico-shell/appearance.kdl` instead.

#### COSMIC

- Select the COSMIC session on the login screen. The command `cosmic-comp calico-shell` starts cosmic-comp in kiosk mode: it runs only that program, without the COSMIC shortcuts and without `XDG_CURRENT_DESKTOP`. Calico then cannot find the compositor.
- To start the shell with the session, create the file `~/.config/autostart/calico-shell.desktop`:

  ```ini
  [Desktop Entry]
  Type=Application
  Name=Calico Shell
  Exec=calico-shell
  ```

- To connect the COSMIC system shortcuts to the shell, create the file `~/.config/cosmic/com.system76.CosmicSettings.Shortcuts/v1/system_actions` (the file name has no extension). With this file, Super opens the launcher and Alt+Tab opens the window switcher:

  ```ron
  {
      Launcher: "calico-shell launcher toggle",
      AppLibrary: "calico-shell launcher toggle",
      WindowSwitcher: "calico-shell switcher next",
      WindowSwitcherPrevious: "calico-shell switcher prev",
      LockScreen: "calico-shell lock",
      LogOut: "calico-shell power logout",
  }
  ```

- For a short test in a window of another session, run `XDG_CURRENT_DESKTOP=COSMIC cosmic-comp`, and then start `calico-shell` in it.

#### umbriel

umbriel reads only the first configuration file that it finds. When `~/.config/umbriel/config.toml` exists, umbriel ignores the packaged configuration. In umbriel 0.1.0, a file without a `[keybinds]` table has no keybinds: you cannot start a program or stop umbriel with the keyboard. For this reason, include the packaged configuration first. umbriel applies the including file last. Tables merge by key, so a key in your file replaces the same key of the packaged file.

Write `~/.config/umbriel/config.toml`:

```toml
# Keep the packaged settings and keybinds. This file applies last.
[include]
files = ["/usr/share/umbriel/config.toml"]

[general]
autostart = ["calico-shell"]

[keybinds]
"Mod+R" = { action = "spawn calico-shell launcher toggle", repeat = false }
"Mod+Return" = { action = "spawn ghostty || kitty || foot || alacritty", repeat = false }
"Mod+V" = { action = "spawn calico-shell clipboard toggle", repeat = false }
"Mod+I" = { action = "spawn calico-shell settings", repeat = false }
"Mod+E" = { action = "spawn calico-shell edit toggle", repeat = false }
"Mod+S" = { action = "overview-toggle", repeat = false }
"Mod+Q" = { action = "window-close", repeat = false }
"Alt+Tab" = { action = "spawn calico-shell switcher next", repeat = false }
"Alt+Shift+Tab" = { action = "spawn calico-shell switcher prev", repeat = false }
"XF86AudioRaiseVolume" = { action = "spawn calico-shell volume up", allow_when_locked = true }
"XF86AudioLowerVolume" = { action = "spawn calico-shell volume down", allow_when_locked = true }
"XF86AudioMute" = { action = "spawn calico-shell volume mute", allow_when_locked = true, repeat = false }
```

- The path `/usr/share/umbriel/config.toml` is correct for the Arch (AUR `umbriel-git`) and Debian/Ubuntu packages.
- On Nix, write the file from Nix and use `${pkgs.umbriel}/share/umbriel/config.toml` (the Calico overlay provides `pkgs.umbriel`). A literal `/nix/store/...` path stops working after an update.
- In the packaged file, `Mod+R` changes the column width. This file replaces it with the launcher. The packaged file also binds `Mod` alone and the media and brightness keys to Noctalia commands. Without Noctalia, these keys do nothing.
- Run `umbriel config validate` to check the file. umbriel loads the file again when you save it. `umbriel msg config-reload` also loads it again.

---

## 6. Troubleshooting FAQ

### 1. `calico-shell` prints `cannot start` — what should I check?

Check two things in order:

1. **Confirm you are inside a Wayland graphical session**: Run `echo "$XDG_SESSION_TYPE"` — it must print `wayland`. You cannot launch `calico-shell` inside an X11 session, an SSH shell, or a plain text TTY without a running Wayland compositor.
2. **Confirm your Vulkan driver works**: Run `vulkaninfo --summary` (from the `vulkan-tools` package). It should list your GPU; if not, install the Vulkan driver package for your GPU vendor.

### 2. How do I get the frosted-glass Fcitx5 IME candidate box?

`calico-shell` implements the Kimpanel D-Bus protocol out of the box:

1. Make sure standard `fcitx5` is installed and running in your session.
2. Open `fcitx5-configtool` → **Addons** → ensure **Kimpanel** is enabled.
3. *(Optional)* For the `Tab`-expanded candidate grid, install the `calico-fcitx5-grid` addon. Use `calico-fcitx5-grid-*-x86_64.pkg.tar.zst` on Arch or `calico-fcitx5-grid_*_amd64.deb` on Ubuntu/Debian (both from [GitHub Releases](https://github.com/bintis/calico/releases)), or `pkgs.fcitx5-calico-grid` on Nix ([IME docs](ime-kimpanel.md)). Restart Fcitx5 after you install it.

Next time you type, Fcitx5 candidates will automatically render in Calico's frosted-glass popup.

### 3. Notifications aren't showing or conflict with another daemon?

Only one daemon can own `org.freedesktop.Notifications` at a time. Stop `dunst`, `mako`, or `swaync`, or start the shell with:

```bash
calico-shell --replace-notifications
```

### 4. How does lock screen password authentication work?

`calico-shell` checks your login password through Linux PAM. It uses `/etc/pam.d/calico-lock` or `/etc/pam.d/calico-shell` if one of them exists. Otherwise, it uses `/etc/pam.d/login`.

The `pam_unix` module needs the helper program `unix_chkpwd` to read the password hash. The shell locks the screen only when a usable helper exists. Without a helper, you could not unlock again, so `calico-shell lock` refuses to lock. The helper is:

- Arch: `/usr/bin/unix_chkpwd` (setuid root).
- Ubuntu and Debian: `/usr/sbin/unix_chkpwd` (setgid group `shadow`).
- NixOS: the wrapper `/run/wrappers/bin/unix_chkpwd`.

A Nix build of `calico-shell` on a system other than NixOS uses the PAM library of Nix. That library needs the NixOS wrapper, so the lock screen is not available. On such a system, use the Arch or Ubuntu package or the generic archive.

Note: Release v0.1.0 checks only the NixOS wrapper. On Arch and Ubuntu, v0.1.0 refuses to lock. Builds after v0.1.0 also find the Arch and Ubuntu helpers.

### 5. Where are my settings stored, and how do I reset them?

All user configuration lives under `~/.config/calico-shell/`:

- `~/.config/calico-shell/shell.toml`: Main settings file (appearance, bar, dock, wallpaper, widgets, etc.).
- `~/.config/calico-shell/plugin-state/`: Toggles and options for bundled plugins.
- `~/.config/calico-shell/plugins/`: User-written and GitHub-installed plugins.

To reset to default settings, delete `~/.config/calico-shell/shell.toml` and restart `calico-shell`.
