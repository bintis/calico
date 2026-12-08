# NeoLine icon themes (NeoLine, NeoLine-White, NeoLine-Yellow) by Morzilla, MIT.
# Calico uses them as its icon sets (appearance.icon_pack = "neoline*").
{ lib, stdenvNoCC, fetchFromGitHub, gtk3 }:

stdenvNoCC.mkDerivation {
  pname = "neoline-icons";
  version = "0-unstable-2026-12-03";
  src = fetchFromGitHub {
    owner = "Morzilla";
    repo = "neoline-icons";
    rev = "236e8d3945eb87bc6720dbf789a0b4eaa1c52fe2";
    hash = "sha256-MNaTSYo0m8xFp5wE20KIOtij1MUoEoFNCsvXgbGlrrY=";
  };
  nativeBuildInputs = [ gtk3 ];
  dontBuild = true;
  dontDropIconThemeCache = true;
  installPhase = ''
    runHook preInstall
    mkdir -p $out/share/icons
    for t in NeoLine NeoLine-White NeoLine-Yellow; do
      cp -r $t $out/share/icons/$t
      gtk-update-icon-cache -f -t $out/share/icons/$t
    done
    runHook postInstall
  '';
  meta = {
    description = "NeoLine outline icon themes";
    homepage = "https://github.com/Morzilla/neoline-icons";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
