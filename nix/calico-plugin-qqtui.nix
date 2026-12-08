# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# calico-plugin-qqtui: the QQ plugin of calico-shell (source: plugins/qqtui).
# The applet opens qqtui (pkgs.qqtui) in a dropdown terminal window.
# This package is separate from calico-shell. calico-shell does not contain it.
# Install it with calico-shell (environment.systemPackages). The shell finds
# the plugin in $XDG_DATA_DIRS/calico-shell/plugins/qqtui.
{ lib, stdenvNoCC, qqtui }:

stdenvNoCC.mkDerivation {
  pname = "calico-plugin-qqtui";
  version = "0.1.0";
  src = ../plugins/qqtui;

  dontBuild = true;

  installPhase = ''
    runHook preInstall
    mkdir -p $out/share/calico-shell/plugins
    cp -r . $out/share/calico-shell/plugins/qqtui
    runHook postInstall
  '';

  # run.sh finds qqtui through PATH: installing the plugin also installs qqtui.
  propagatedUserEnvPkgs = [ qqtui ];

  meta = {
    description = "Calico shell plugin: QQ in a dropdown terminal (qqtui)";
    license = import ./license.nix;
    platforms = [ "x86_64-linux" ];
  };
}
