# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Pure-Wayland slimmed Fcitx5 build for Calico:
# - Drops X11/XCB/XIM, classicui (Cairo/Pango/GdkPixbuf/RSVG/Yoga),
#   virtualkeyboard, enchant spell-check, and emoji modules at build time.
# - Strips unused runtime addons (quickphrase, spell, unicode, clipboard,
#   waylandegl, fcitx4frontend) while preserving Wayland IM, D-Bus frontend,
#   Kimpanel UI backend, keyboard engine, and imselector.
{
  lib,
  fcitx5,
  glib,
}:

let
  droppedInputs = [
    "cairo"
    "enchant"
    "pango"
    "libthai"
    "libdatrie"
    "fribidi"
    "gdk-pixbuf"
    "librsvg"
    "libglvnd"
    "libxdmcp"
    "libxcb-util"
    "libxcb-wm"
    "libxcb-keysyms"
    "xcb-imdkit"
    "libxkbfile"
  ];
  strippedAddons = [
    "xcb"
    "xim"
    "classicui"
    "virtualkeyboard"
    "quickphrase"
    "spell"
    "unicode"
    "clipboard"
    "waylandegl"
    "fcitx4frontend"
  ];
in
fcitx5.overrideAttrs (old: {
  pname = "fcitx5-calico";

  buildInputs =
    (builtins.filter (p: !(builtins.elem (p.pname or "") droppedInputs)) (
      old.buildInputs or [ ]
    ))
    ++ [ glib ];

  postPatch = (old.postPatch or "") + ''
    substituteInPlace CMakeLists.txt \
      --replace-fail 'if (ENABLE_X11 OR ENABLE_WAYLAND)' 'if (FALSE)'
    substituteInPlace src/ui/CMakeLists.txt \
      --replace-fail 'add_subdirectory(classic)' "" \
      --replace-fail 'add_subdirectory(virtualkeyboard)' ""
    substituteInPlace src/modules/CMakeLists.txt \
      --replace-fail 'add_subdirectory(notificationitem)' ""
  '';

  cmakeFlags = (old.cmakeFlags or [ ]) ++ [
    "-DENABLE_X11=OFF"
    "-DENABLE_WAYLAND=ON"
    "-DENABLE_DBUS=ON"
    "-DENABLE_ENCHANT=OFF"
    "-DENABLE_EMOJI=OFF"
    "-DBUILD_SPELL_DICT=OFF"
    "-DENABLE_TESTING_ADDONS=OFF"
    "-DENABLE_TEST=OFF"
    "-DENABLE_COVERAGE=OFF"
    "-DENABLE_DOC=OFF"
  ];

  postInstall = (old.postInstall or "") + ''
    for m in ${lib.concatStringsSep " " strippedAddons}; do
      rm -f "$out/lib/fcitx5/lib''${m}.so" "$out/share/fcitx5/addon/''${m}.conf"
    done
    for keep in waylandim kimpanel dbusfrontend; do
      test -e "$out/lib/fcitx5/lib''${keep}.so"
    done
    for gone in xcb xim classicui; do
      test ! -e "$out/lib/fcitx5/lib''${gone}.so"
    done
  '';

  meta = (old.meta or { }) // {
    description = "Pure-Wayland headless Fcitx5 slimmed for Calico Kimpanel";
  };
})
