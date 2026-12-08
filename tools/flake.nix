# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Shared test tools of Calico (MIT). Only a development shell: the tools
# are not part of any package.
# Build: nix develop path:$PWD -c zig build -Doptimize=ReleaseSafe -p OUT
{
  description = "Calico test tools: nested test host, input, fake MPD, interface checks";

  inputs = {
    # The same nixpkgs as applets/center and shell (Zig 0.17.1).
    nixpkgs.url = "github:NixOS/nixpkgs/2786a2a72088ecf32aea5b3ec52099e6a7cff78f";
  };

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
    in
    {
      devShells.${system}.default = pkgs.mkShell {
        packages = with pkgs; [ zig_0_17 pkg-config wayland-scanner wayland libxkbcommon libgbm ];
        CALICO_WAYLAND_PROTOCOLS = "${pkgs.wayland-protocols}/share/wayland-protocols";
        CALICO_WLR_PROTOCOLS = "${pkgs.wlr-protocols}/share/wlr-protocols";
      };

      # Headless parent display of tools/harness.sh. Sway 1.12 offers xdg_wm_base
      # version 5, but a nested Hyprland 0.57 needs version 6. wlroots 0.20 supports
      # version 6, so this test build only raises the version that sway offers.
      packages.${system}.test-sway = pkgs.sway-unwrapped.overrideAttrs (old: {
        postPatch = (old.postPatch or "") + ''
          substituteInPlace sway/server.c \
            --replace-fail "#define SWAY_XDG_SHELL_VERSION 5" "#define SWAY_XDG_SHELL_VERSION 6"
        '';
      });
    };
}
