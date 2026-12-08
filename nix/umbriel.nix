# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# umbriel: a Wayland compositor built on wlroots (MIT,
# https://github.com/noctalia-dev/umbriel).
#
# This recipe follows the upstream nix/package.nix. It fetches the
# source from GitHub at a fixed commit. Upstream uses a local
# checkout (src = ../.) instead.
{
  lib,
  stdenv,
  fetchFromGitHub,
  meson,
  ninja,
  pkg-config,
  wayland-scanner,
  wayland,
  wayland-protocols,
  wlroots_0_20,
  libxkbcommon,
  libinput,
  libei,
  systemd,
  pixman,
  cairo,
  pango,
  libGL,
  libdrm,
  libdisplay-info,
  libgbm,
  libxcb,
  libxcb-wm,
  lcms2,
  jemalloc,
  tomlplusplus,
  nlohmann_json,
  xwayland,
  makeBinaryWrapper,
}:
let
  rev = "a69b8024d4930ad0710e7b06390d91bd10bc285c";
in
stdenv.mkDerivation {
  pname = "umbriel";
  version = "0.1.0";

  src = fetchFromGitHub {
    owner = "noctalia-dev";
    repo = "umbriel";
    inherit rev;
    hash = "sha256-4MMzEz54khpflbHmC6LM755wx9W5tNp4fLd25HvlCp8=";
  };

  nativeBuildInputs = [
    makeBinaryWrapper
    meson
    ninja
    pkg-config
    wayland-scanner
  ];

  buildInputs = [
    wayland
    wayland-protocols
    wlroots_0_20
    libxkbcommon
    libinput
    libei
    # systemd supplies libudev for the native DRM policy support.
    # It also supplies sd-bus for the systemd-localed keymap.
    systemd
    pixman
    tomlplusplus
    libGL
    nlohmann_json
    libdrm
    libdisplay-info
    libgbm
    # libxcb includes xcb-randr.
    libxcb
    libxcb-wm
    lcms2
    jemalloc
    cairo
    pango
  ];

  mesonBuildType = "release";

  patches = [ ../patches/umbriel/umbriel-ime-cursor-rect.patch ];

  mesonFlags = [ (lib.mesonEnable "tests" false) ];

  # The source has no .git directory. Meson cannot find the revision.
  # Put the commit into the version string.
  postPatch = ''
    substituteInPlace meson.build \
      --replace-fail "umbriel_git_revision_config.set('VCS_TAG', 'unknown')" "umbriel_git_revision_config.set('VCS_TAG', '${rev}')"
  '';

  # The session file must start the compositor from the store path.
  # Generate the shell completions. Put Xwayland on PATH.
  postInstall = ''
    if [ -f "$out/share/wayland-sessions/umbriel.desktop" ]; then
      substituteInPlace "$out/share/wayland-sessions/umbriel.desktop" \
        --replace-fail 'Exec=start-umbriel' "Exec=$out/bin/start-umbriel"
    fi
    $out/bin/umbriel completions bash | install -D /dev/stdin $out/share/bash-completion/completions/umbriel
    $out/bin/umbriel completions zsh  | install -D /dev/stdin $out/share/zsh/site-functions/_umbriel
    $out/bin/umbriel completions fish | install -D /dev/stdin $out/share/fish/vendor_completions.d/umbriel.fish
    wrapProgram $out/bin/umbriel \
      --prefix PATH : ${lib.makeBinPath [ xwayland ]}
  '';

  passthru.providedSessions = [ "umbriel" ];

  meta = {
    description = "Wayland compositor built on wlroots";
    homepage = "https://github.com/noctalia-dev/umbriel";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "umbriel";
  };
}
