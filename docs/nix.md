# Nix Flake & Full Session Stack

Beyond installing `calico-shell` standalone, the repository's Nix Flake provides an optional full Wayland session stack **`calico-suite`** (`nix/calico-session.nix` and `nix/calico-sessions.nix`) packaging four ready-to-use `wayland-sessions` entries (`Calico (Hyprland)`, `Calico (niri)`, `Calico (COSMIC)`, `Calico (umbriel)`), along with optional pure-Wayland patched Hyprland, `hyprbars`, `hymission`, `fcitx5-calico`, `fcitx5-calico-grid`, `neoline-icons`, translucent Materia GTK theme, screenshot helpers, and `calico-login1-shim`.

## Flake Outputs

| Output | Contents |
|---|---|
| `packages.x86_64-linux.default` | `calico-shell` (includes `calicoctl` and bundled plugins). |
| `packages.x86_64-linux.calico-suite` | Full session stack (Hyprland / niri / COSMIC / umbriel session entries and companions). |
| `packages.x86_64-linux.*` | Also exposes `hyprland-calico`, `niri`, `cosmic-comp`, `umbriel`, `hypr-ime-cursor`, `fcitx5-calico`, `fcitx5-calico-grid`, `neoline-icons`, `materia-dark-trans-compact-wal`, `cutefish-icons`, `calico-plugin-qqtui`, `cosmic-files`, `cosmic-settings`. |
| `overlays.default` | Combined overlay adding all packages above plus COSMIC patch overlays (`cosmic-text-scale`, `cosmic-files-desktop`). |
| `lib.mkCalicoSession { pkgs; }` | Builds the session stack using your own `pkgs`, returning `calicoSuite`, `hyprlandCalico`, `hyprbarsCalico`, `hymissionCalico`, `calicoSessions`, `calicoLogin1Shim`, etc. |

## Using the Full Session Stack in a NixOS Flake

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    calico = {
      url = "github:bintis/calico";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, calico, ... }:
    let
      pkgs = import nixpkgs {
        system = "x86_64-linux";
        overlays = [ calico.overlays.default ];
      };
      session = calico.lib.mkCalicoSession { inherit pkgs; };
    in {
      # Shell only: add pkgs.calico-shell to environment.systemPackages
      # Full session stack: also add session.calicoSuite
    };
}
```

## Standalone Nix on Other Distributions

On Arch, Ubuntu, and other distributions, the Nix build of `calico-shell` needs [nixGL](https://github.com/nix-community/nixGL) to use the GPU driver. It also cannot lock the screen outside NixOS. See [Installation Guide, Method 1](install.md#method-1-nixos-and-nix-flake).

## Local Builds

```bash
nix build .#calico-shell
nix build .#calico-suite
```

> **Opt-In User Flake Template (Default Off)**: See [Manual Hyprland Setup & User NixOS Flake Guide](hyprland-manual-setup.md#3-standalone-user-nixos-flakenix-template-disabled-by-default) ([中文版](hyprland-manual-setup.zh-CN.md#三nixos-user-flakenix-完整模板默认关闭开关即用)) for a ready-to-copy `/etc/nixos/flake.nix` + `calico-option.nix` module where `programs.calicoDesktop.enable` defaults to `false`.
