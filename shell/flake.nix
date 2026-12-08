# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# calico-shell: the Calico desktop shell on zui (M0 skeleton: one bar per
# output with a clock).
# Build:  nix build "path:$(dirname $PWD)?dir=shell"   (from this directory)
#         The package source has shell/ and ../plugins (the compositor drivers).
#         The reference path:$PWD holds shell/ only: the package stops with a message.
# Shell:  nix develop path:$PWD -c zig build test
{
  description = "calico-shell: Calico desktop shell on zui (M0 skeleton)";

  inputs = {
    # The same nixpkgs as the Calico flake.lock and applets/center (Zig 0.17.1).
    nixpkgs.url = "github:NixOS/nixpkgs/2786a2a72088ecf32aea5b3ec52099e6a7cff78f";
    # zui (MIT) at origin/main.
    zui = {
      url = "git+https://github.com/bintis/zui?ref=main&rev=812ef0c0186ccbc2618ea8479868f5a17f435c15";
      flake = false;
    };
  };

  outputs = { self, nixpkgs, zui }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      lib = pkgs.lib;
      nativeBuildInputs = with pkgs; [ zig_0_17 pkg-config wayland-scanner makeWrapper ];
      buildInputs = with pkgs; [ freetype harfbuzz fontconfig wayland vulkan-headers vulkan-loader libxkbcommon libpng libjpeg_turbo libwebp plutosvg plutovg linux-pam ];
      env = {
        CALICO_VULKAN_INCLUDE = "${pkgs.vulkan-headers}/include";
        CALICO_VULKAN_LOADER_LIB = "${pkgs.vulkan-loader}/lib";
        CALICO_WAYLAND_PROTOCOLS = "${pkgs.wayland-protocols}/share/wayland-protocols";
        CALICO_WLR_PROTOCOLS = "${pkgs.wlr-protocols}/share/wlr-protocols";
        CALICO_HYPRLAND_PROTOCOLS = "${pkgs.hyprland-protocols}/share/hyprland-protocols";
        CALICO_COSMIC_PROTOCOLS = "${pkgs.cosmic-protocols}/share/cosmic-protocols";
      };
      # The source has shell/ and plugins/. shell/build.zig reads the compositor
      # drivers in ../plugins/<id>/driver.zig.
      repo = ./..;
      src = lib.cleanSourceWith {
        src = repo;
        filter = path: _type:
          builtins.elem (builtins.head (lib.splitString "/" (lib.removePrefix "${toString repo}/" (toString path)))) [
            "shell" "plugins"
          ] && !(builtins.elem (baseNameOf path) [
            "deps" "zig-out" ".zig-cache" "zig-pkg" "result" "tools"
          ]);
      };
      hasPlugins = builtins.pathExists (repo + "/plugins/hyprland/driver.zig");
      needsRepo = "calico-shell: this package needs ../plugins (the compositor drivers). "
        + "Use the flake reference 'path:<repository>?dir=shell'. "
        + "The reference 'path:<repository>/shell' holds shell/ only. It is sufficient for 'nix develop'.";
    in
    {
      packages.${system}.default = assert lib.assertMsg hasPlugins needsRepo; pkgs.stdenv.mkDerivation (env // {
        pname = "calico-shell";
        version = "0.1.0";
        inherit src nativeBuildInputs buildInputs;
        sourceRoot = "source/shell";
        dontConfigure = true;
        buildPhase = ''
          runHook preBuild
          export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-global
          mkdir -p deps
          cp -r ${zui} deps/zui
          chmod -R u+w deps/zui
          zig build test -Dlint=false
          zig build -Dlint=false -Doptimize=ReleaseSafe --prefix $out
          runHook postBuild
        '';
        dontInstall = true;
        postFixup = ''
          install -Dm644 $src/shell/data/com.calico.Settings.desktop $out/share/applications/com.calico.Settings.desktop
          substituteInPlace $out/share/applications/com.calico.Settings.desktop \
            --replace-fail "Exec=calico-shell settings" "Exec=$out/bin/calico-shell settings"
          wrapProgram $out/bin/calico-shell \
            --prefix LD_LIBRARY_PATH : ${lib.makeLibraryPath [ pkgs.vulkan-loader ]}
        '';
        meta = {
          description = "Calico desktop shell on zui (M0 skeleton)";
          license = lib.licenses.mit;
          mainProgram = "calico-shell";
          platforms = [ system ];
        };
      });

      devShells.${system}.default = pkgs.mkShell (env // {
        packages = nativeBuildInputs ++ buildInputs;
        shellHook = ''
          mkdir -p deps
          ln -sfn ${zui} deps/zui
        '';
      });
    };
}
