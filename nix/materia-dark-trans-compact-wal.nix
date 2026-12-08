# Copyright (c) 2026 Calico contributors
# SPDX-License-Identifier: LicenseRef-Calico
#
# Materia-dark-trans-compact-wal: a translucent GTK 3/4 theme based on Materia.
# - Installs two themes: Materia-dark-trans-compact-wal and
#   Materia-dark-trans-compact-wal-alt (reload helper: a temporary theme switch
#   makes running GTK applications reload the color file).
# - The theme imports its dynamic colors from
#   /tmp/wallpaper.sh.d/Materia-dark-trans-compact-wal-color.css.
#   Calico writes this file from its palette (shell/src/services/gtk_themes.zig).
#   Without the file, the theme uses colors-fallback.css.
{
  lib,
  stdenvNoCC,
  fetchFromGitea,
}:

stdenvNoCC.mkDerivation {
  pname = "materia-dark-trans-compact-wal";
  version = "0-unstable-2026-11-27";

  src = fetchFromGitea {
    domain = "codeberg.org";
    owner = "Yulliil";
    repo = "Materia-dark-trans-compact-wal";
    rev = "e11fc8bdb7077b3b9d5e657c98f49d3b72070bc5";
    hash = "sha256-eGMEa5e1ls6K20kCYwxsiHBlT9HZnTr9z/5X3EaOz8I=";
  };

  dontBuild = true;

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/share/themes" "$out/share/doc/materia-dark-trans-compact-wal"
    for t in Materia-dark-trans-compact-wal Materia-dark-trans-compact-wal-alt; do
      cp -r "$t" "$out/share/themes/$t"
    done
    find "$out/share/themes" -name '*.bak' -delete
    # Optional libadwaita override (copy to ~/.config/gtk-4.0/gtk.css by hand).
    install -m644 libadwaita.css README.md COPYING "$out/share/doc/materia-dark-trans-compact-wal/"
    runHook postInstall
  '';

  meta = {
    description = "Translucent Materia GTK theme with dynamic colors (synced by Calico)";
    homepage = "https://codeberg.org/Yulliil/Materia-dark-trans-compact-wal";
    license = lib.licenses.gpl2Plus;
    platforms = lib.platforms.linux;
  };
}
