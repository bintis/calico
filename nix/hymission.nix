{
  lib,
  hyprlandPlugins,
  fetchFromGitHub,
  cmake,
  pkg-config,
  python3,
  lua,
  glib,
  gtk4,
  libadwaita,
  gtk4-layer-shell,
  wayland,
  wrapGAppsHook4,
}:

# Mission Control style overview for Hyprland.
# The master branch follows the latest Hyprland release (v0.57.2). The
# plugin loads only into the Hyprland that it was built against, so it
# uses the hyprland of this nixpkgs.
hyprlandPlugins.mkHyprlandPlugin {
  pluginName = "hymission";
  version = "0.12.1-unstable-2026-11-23";

  src = fetchFromGitHub {
    owner = "gfhdhytghd";
    repo = "hymission";
    rev = "03ba0cf9b8742b91300ef5935f067289a21eb2a4";
    hash = "sha256-Vyi1TUHVyCS6zigA0knC45d8e6OcNchUr0r81Iakh9E=";
  };

  patches = [
    # The search helper draws an inert "N results" label inside the search bar.
    # Calico hides it: the count is visible from the previews themselves.
    ../patches/hymission/hymission-hide-result-count.patch
    # A window that a maximized window covered stayed transparent after the
    # overview exit. The plugin restored a stale occlusion alpha.
    ../patches/hymission/hymission-stale-fullscreen-alpha.patch
    # Calico does not use window search. Overview no longer opens the
    # "Search windows" box, and keeps hover selection visual-only instead of
    # syncing live focus mid-frame. This patch applies after the alpha patch.
    ../patches/hymission/hymission-remove-search-bar.patch
    # Suppress O(surfaces) per-window live blur on scaled overview previews and
    # strip snapshots, use monitor-level damage tracking instead of full idle
    # redraws, and skip non-wl_output (e.g. audio-only) monitors in forceall.
    ../patches/hymission/hymission-overview-render-perf.patch
  ];

  nativeBuildInputs = [
    cmake
    pkg-config
    python3
    wrapGAppsHook4
  ];
  buildInputs = [
    lua
    glib
    gtk4
    libadwaita
    gtk4-layer-shell
    wayland
  ];

  # The tests need a Hyprland executable that the plugin can preload into.
  cmakeFlags = [ "-DBUILD_TESTING=OFF" ];

  # The plugin looks for hymission-search-input next to libhymission.so
  # first. CMake installs the helper to libexec.
  postInstall = ''
    ln -s ../libexec/hymission-search-input "$out/lib/hymission-search-input"
  '';

  meta = {
    description = "Mission Control style workspace and window overview for Hyprland";
    homepage = "https://github.com/gfhdhytghd/hymission";
    license = lib.licenses.gpl3Only;
    platforms = [ "x86_64-linux" ];
  };
}
