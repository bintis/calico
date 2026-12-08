# qqtui: QQ in a terminal (MPL-2.0, https://github.com/bintis/qqtui).
# Calico opens it as the dropdown window of the qqtui plugin.
#
# NixOS changes:
# - qqtui finds QQ through PATH; the wrapper puts ${qq}/opt/QQ first, so it
#   finds the real QQ program and not a launcher script.
# - The NixOS QQ build changes wrapper.node (patchelf). The build adds the
#   checksum of this wrapper.node to bridge/compatibility.json for its version.
# - The login viewer needs noVNC: the wrapper adds it to XDG_DATA_DIRS.
# - Without a systemd user manager (runit session) "systemctl --user" fails.
#   A small systemctl replacement starts and stops "qqtui host" directly.
{
  lib,
  rustPlatform,
  fetchFromGitHub,
  makeWrapper,
  writeShellScriptBin,
  jq,
  qq,
  xorg-server,
  xauth,
  xkbcomp,
  tigervnc,
  dbus,
  wl-clipboard,
  xclip,
  util-linux,
  sqlite,
  pkg-config,
  novnc,
}:

let
  # qqtui is a separate MPL-2.0 program. Calico does not contain its files;
  # this recipe fetches and builds the upstream source.
  qqtuiSrc = fetchFromGitHub {
    owner = "bintis";
    repo = "qqtui";
    rev = "a81d8f5d24a2cd18cb6beb9fec81e3ca0613e9e0";
    hash = "sha256-r+WOSuMqpi/VNO68nPBRfDLj1mLV+/10mYak38ltkwo=";
  };
  systemctlShim = writeShellScriptBin "systemctl" ''
    # "systemctl --user <verb> <unit>" for qqtui without a systemd user manager.
    [ "$1" = "--user" ] && shift
    verb=$1
    unit=$2
    state=''${XDG_STATE_HOME:-$HOME/.local/state}/qqtui-calico
    mkdir -p "$state"
    account=""
    case "$unit" in
      qqtui-host@*.service) account=''${unit#qqtui-host@}; account=''${account%.service} ;;
    esac
    pidfile="$state/''${account:-default}.pid"
    running() { [ -f "$pidfile" ] && kill -0 "$(cat "$pidfile")" 2>/dev/null; }
    case "$verb" in
      start)
        running && exit 0
        if [ -n "$account" ]; then
          ${util-linux}/bin/setsid -f sh -c 'echo $$ > "$0"; exec qqtui --account "$1" host' \
            "$pidfile" "$account" </dev/null >>"$state/host.log" 2>&1
        else
          ${util-linux}/bin/setsid -f sh -c 'echo $$ > "$0"; exec qqtui host' \
            "$pidfile" </dev/null >>"$state/host.log" 2>&1
        fi
        ;;
      stop)
        running && kill "$(cat "$pidfile")"
        rm -f "$pidfile"
        ;;
      is-active) running ;;
      *) exit 0 ;;
    esac
  '';
in
rustPlatform.buildRustPackage {
  pname = "qqtui";
  version = "0.1.8";
  src = qqtuiSrc;
  cargoLock.lockFile = qqtuiSrc + "/Cargo.lock";
  nativeBuildInputs = [ makeWrapper jq pkg-config ];
  buildInputs = [ sqlite ];
  doCheck = false;

  postPatch = ''
    version=$(jq -r .version ${qq}/opt/QQ/resources/app/package.json)
    sum=$(sha256sum ${qq}/opt/QQ/resources/app/wrapper.node | cut -d' ' -f1)
    jq --arg v "$version" --arg s "$sum" \
      '.linux.x64[$v].wrapper_sha256 = $s' bridge/compatibility.json > compat.json
    mv compat.json bridge/compatibility.json
  '';

  postInstall = ''
    wrapProgram $out/bin/qqtui \
      --prefix PATH : ${qq}/opt/QQ \
      --prefix PATH : ${lib.makeBinPath [
        systemctlShim
        xorg-server
        xauth
        xkbcomp
        tigervnc
        dbus
        wl-clipboard
        xclip
      ]} \
      --prefix PATH : $out/bin \
      --suffix XDG_DATA_DIRS : ${novnc}/share
  '';

  meta = {
    description = "QQ in the terminal, driving the official QQ client";
    homepage = "https://github.com/bintis/qqtui";
    license = lib.licenses.mpl20;
    mainProgram = "qqtui";
    platforms = [ "x86_64-linux" ];
  };
}
