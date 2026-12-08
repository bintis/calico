# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
{
  lib,
  hyprlandPlugins,
  cmake,
  pkg-config,
  wayland,
}:

hyprlandPlugins.mkHyprlandPlugin {
  pluginName = "hypr-ime-cursor";
  version = "0.1.0";

  src = lib.cleanSourceWith {
    src = ../addons/hypr-ime-cursor;
    filter = path: _type: !(builtins.elem (baseNameOf path) [ "build" "result" ]);
  };

  nativeBuildInputs = [
    cmake
    pkg-config
  ];

  buildInputs = [
    wayland
  ];

  meta = {
    description = "Hyprland plugin exporting native Wayland IME cursor coordinates over IPC";
    license = import ./license.nix;
    platforms = [ "x86_64-linux" ];
  };
}
