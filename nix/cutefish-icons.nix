# Cutefish icon theme (CutefishOS, "可爱鱼"): rounded app, folder and file icons.
# Additions for the COSMIC shell:
# - Inherits COSMIC, Pop and Adwaita: icons that Cutefish does not have come
#   from the COSMIC icon theme.
# - icons/symbolic: all panel applet icons, redrawn in one style.
# - icons/tray: tray icon replacements in share/calico-shell/tray-icons.
{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  cmake,
  gtk3,
}:

stdenvNoCC.mkDerivation {
  pname = "cutefish-icons";
  version = "0-unstable-2026-12-01";

  src = fetchFromGitHub {
    owner = "cutefishos";
    repo = "icons";
    rev = "79e92537a2c67d7023db9fd9395b36f09de18218";
    hash = "sha256-O/6D/Ur3UTDn4OM+8Ipt7bLyTd5Pw2JBBuKF1iCGELQ=";
  };

  nativeBuildInputs = [
    cmake
    gtk3 # gtk-update-icon-cache
  ];

  postInstall = ''
    theme="$out/share/icons/Cutefish"
    test -f "$theme/index.theme"

    sed -i 's/^Inherits=.*/Inherits=Cosmic,Pop,Adwaita,hicolor/' "$theme/index.theme"

    # Calico icons (icons/symbolic): one style for all panel icons. Remove
    # the Cutefish icons with the same names first; a fixed-size Cutefish icon
    # would win over a scalable icon at panel sizes.
    sym="$theme/status/symbolic"
    mkdir -p "$sym"
    for f in ${../icons/symbolic}/*.svg; do
      name="$(basename "$f")"
      find "$theme" -name "$name" -delete
      install -m644 "$f" "$sym/$name"
    done

    # Tray icon replacements (icons/tray), for the status-area icon-override patch.
    mkdir -p "$out/share/calico-shell/tray-icons"
    install -m644 ${../icons/tray}/*.svg "$out/share/calico-shell/tray-icons/"

    gtk-update-icon-cache -f -t "$theme"
  '';

  meta = {
    description = "Cutefish icon theme with COSMIC panel additions";
    homepage = "https://github.com/cutefishos/icons";
    license = lib.licenses.gpl3Plus;
    platforms = lib.platforms.linux;
  };
}
