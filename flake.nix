{
  description = "Calico: personal desktop shell on zui and Hyprland";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # zui (MIT): the GPU UI toolkit of calico-shell.
    zui = {
      url = "git+https://github.com/bintis/zui?ref=main&rev=812ef0c0186ccbc2618ea8479868f5a17f435c15";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      zui,
    }:
    let
      inherit (nixpkgs) lib;
      systems = [ "x86_64-linux" ];
      forAllSystems = lib.genAttrs systems;

      # Build the standalone Calico Hyprland session stack with the consumer's pkgs.
      mkCalicoSession =
        {
          pkgs,
        }:
        import ./nix/calico-session.nix {
          inherit pkgs;
          inherit (pkgs) lib;
        };

      pkgsFor =
        system:
        import nixpkgs {
          inherit system;
          overlays = [ self.overlays.default ];
        };
    in
    {
      overlays = rec {
        # COSMIC Settings > Appearance > Text size, for all COSMIC programs.
        cosmic-text-scale = import ./nix/cosmic-text-scale.nix;
        # Desktop icons in any grid cell; Sort and Icon size menus.
        cosmic-files-desktop = import ./nix/cosmic-files-desktop.nix;
        # Cutefish icon theme with COSMIC panel additions (pkgs.cutefish-icons).
        cutefish-icons = final: prev: {
          cutefish-icons = final.callPackage ./nix/cutefish-icons.nix { };
        };
        # QQ in a terminal; the Calico QQ plugin opens it (pkgs.qqtui).
        qqtui = final: prev: {
          qqtui = final.callPackage ./nix/qqtui.nix { };
        };
        # The Calico QQ plugin, separate from calico-shell (pkgs.calico-plugin-qqtui).
        calico-plugin-qqtui = final: prev: {
          calico-plugin-qqtui = final.callPackage ./nix/calico-plugin-qqtui.nix { };
        };
        # NeoLine outline icon themes, the Calico icon sets (pkgs.neoline-icons).
        neoline-icons = final: prev: {
          neoline-icons = final.callPackage ./nix/neoline-icons.nix { };
        };
        # Translucent Materia GTK theme; Calico writes its colors (pkgs.materia-dark-trans-compact-wal).
        materia-dark-trans-compact-wal = final: prev: {
          materia-dark-trans-compact-wal = final.callPackage ./nix/materia-dark-trans-compact-wal.nix { };
        };
        # Desktop shell on zui: bar, dock, desktop, launcher, lock, settings (pkgs.calico-shell).
        calico-shell = final: prev: {
          calico-shell = final.callPackage ./nix/calico-shell.nix { zuiSrc = zui; };
        };
        # Fcitx5 addon routing Tab/grid keys to calico-shell Kimpanel (pkgs.fcitx5-calico-grid).
        fcitx5-calico-grid = final: prev: {
          fcitx5-calico-grid = final.callPackage ./nix/fcitx5-calico-grid.nix { };
        };
        # Pure-Wayland headless Fcitx5 slimmed for Calico Kimpanel (pkgs.fcitx5-calico).
        fcitx5-calico = final: prev: {
          fcitx5-calico = final.callPackage ./nix/fcitx5-calico.nix { };
        };
        # Hyprland plugin exporting native Wayland IME cursor coordinates (pkgs.hypr-ime-cursor).
        hypr-ime-cursor = final: prev: {
          hypr-ime-cursor = final.callPackage ./nix/hypr-ime-cursor.nix { };
        };
        # Wayland compositor umbriel 0.1.0 for the Calico umbriel session (pkgs.umbriel).
        umbriel = final: prev: {
          umbriel = final.callPackage ./nix/umbriel.nix { };
        };
        default = lib.composeManyExtensions [
          cosmic-text-scale
          cosmic-files-desktop
          cutefish-icons
          neoline-icons
          qqtui
          calico-plugin-qqtui
          materia-dark-trans-compact-wal
          calico-shell
          fcitx5-calico-grid
          fcitx5-calico
          hypr-ime-cursor
          umbriel
        ];
      };

      lib = { inherit mkCalicoSession; };

      packages = forAllSystems (
        system:
        let
          pkgs = pkgsFor system;
          calicoStack = mkCalicoSession { inherit pkgs; };
        in
        {
          calico-suite = calicoStack.calicoSuite;
          hyprland-calico = calicoStack.hyprlandCalico;
          hypr-ime-cursor = calicoStack.hyprImeCursor;
          cosmic-comp = calicoStack.calicoSessions.cosmicComp;
          inherit (calicoStack.calicoSessions) niri umbriel;
          inherit (pkgs) cosmic-files cosmic-settings cutefish-icons neoline-icons materia-dark-trans-compact-wal calico-shell calico-plugin-qqtui fcitx5-calico-grid fcitx5-calico;
          default = pkgs.calico-shell;
        }
      );
    };
}
