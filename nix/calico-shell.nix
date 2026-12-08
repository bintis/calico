# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# calico-shell: the Calico desktop shell on zui (MIT, Vulkan).
# zuiSrc is the zui source tree (the flake input "zui").
{
  lib,
  stdenv,
  zig_0_17,
  pkg-config,
  wayland-scanner,
  makeWrapper,
  freetype,
  harfbuzz,
  fontconfig,
  libxkbcommon,
  libjpeg_turbo,
  libpng,
  libwebp,
  plutosvg,
  plutovg,
  linux-pam,
  wayland,
  vulkan-headers,
  vulkan-loader,
  wayland-protocols,
  wlr-protocols,
  hyprland-protocols,
  cosmic-protocols,
  zuiSrc,
}:

stdenv.mkDerivation {
  pname = "calico-shell";
  version = "0.1.0";

  # The source has shell/ and plugins/. The compositor drivers are Zig modules
  # in plugins/<id>/ (shell/build.zig reads ../plugins/<id>/driver.zig).
  src = lib.cleanSourceWith {
    src = ../.;
    filter =
      path: _type:
      builtins.elem (builtins.head (lib.splitString "/" (lib.removePrefix "${toString ../.}/" (toString path)))) [
        "shell"
        "plugins"
      ]
      && !(builtins.elem (baseNameOf path) [
        "deps"
        "zig-out"
        ".zig-cache"
        "zig-pkg"
        "result"
        "tools"
      ]);
  };
  sourceRoot = "source/shell";

  nativeBuildInputs = [
    zig_0_17
    pkg-config
    wayland-scanner
    makeWrapper
  ];
  buildInputs = [
    freetype
    harfbuzz
    fontconfig
    wayland
    vulkan-headers
    vulkan-loader
    libxkbcommon
    libpng
    libjpeg_turbo
    libwebp
    plutosvg
    plutovg
    linux-pam
  ];

  CALICO_VULKAN_INCLUDE = "${vulkan-headers}/include";
  CALICO_VULKAN_LOADER_LIB = "${vulkan-loader}/lib";
  CALICO_WAYLAND_PROTOCOLS = "${wayland-protocols}/share/wayland-protocols";
  CALICO_WLR_PROTOCOLS = "${wlr-protocols}/share/wlr-protocols";
  CALICO_HYPRLAND_PROTOCOLS = "${hyprland-protocols}/share/hyprland-protocols";
  CALICO_COSMIC_PROTOCOLS = "${cosmic-protocols}/share/cosmic-protocols";

  dontConfigure = true;
  buildPhase = ''
    runHook preBuild
    export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-global
    mkdir -p deps
    cp -r ${zuiSrc} deps/zui
    chmod -R u+w deps/zui
    zig build test -Dlint=false
    zig build -Dlint=false -Doptimize=ReleaseFast --prefix $out
    runHook postBuild
  '';
  dontInstall = true;
  postFixup = ''
    install -Dm644 $src/shell/data/com.calico.Settings.desktop $out/share/applications/com.calico.Settings.desktop
    install -Dm644 $src/shell/data/calico-shell.svg $out/share/icons/hicolor/scalable/apps/calico-shell.svg
    install -Dm644 $src/shell/data/calico-shell.svg $out/share/pixmaps/calico-shell.svg
    # Bundled plugin (liuguang). Its state is kept in
    # ~/.config/calico-shell/plugin-state/ because this directory is read-only.
    # Other optional plugins are not bundled by default (for example calico-plugin-qqtui).
    # "zig build" installed the plugin.toml of each compositor driver already
    # (plugins/hyprland/plugin.toml). The code of a driver is in the binary.
    mkdir -p $out/share/calico-shell/plugins
    cp -r ${../plugins/liuguang} $out/share/calico-shell/plugins/liuguang
    chmod -R u+w $out/share/calico-shell/plugins
    # Default tray icon overrides. The shell finds them relative to its
    # executable: <exe>/../../share/calico-shell/tray-icons.
    install -Dm644 -t $out/share/calico-shell/tray-icons ${../icons/tray}/*.svg
    substituteInPlace $out/share/applications/com.calico.Settings.desktop \
      --replace-fail "Exec=calico-shell settings" "Exec=$out/bin/calico-shell settings"
    wrapProgram $out/bin/calico-shell \
      --prefix LD_LIBRARY_PATH : ${lib.makeLibraryPath [ vulkan-loader ]}
  '';

  meta = {
    description = "Calico desktop shell on zui";
    license = import ./license.nix;
    mainProgram = "calico-shell";
    platforms = [ "x86_64-linux" ];
  };
}
