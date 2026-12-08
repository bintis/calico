# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
{
  lib,
  stdenv,
  cmake,
  ninja,
  pkg-config,
  fcitx5,
}:

stdenv.mkDerivation {
  pname = "fcitx5-calico-grid";
  version = "0.1.0";

  src = lib.cleanSourceWith {
    src = ../addons/fcitx5-calico-grid;
    filter = path: _type: !(builtins.elem (baseNameOf path) [ "build" "result" ]);
  };

  nativeBuildInputs = [
    cmake
    ninja
    pkg-config
  ];

  buildInputs = [
    fcitx5
  ];

  meta = {
    description = "Fcitx5 module routing Tab/grid keys to Calico Kimpanel";
    license = import ./license.nix;
    platforms = [ "x86_64-linux" ];
  };
}
