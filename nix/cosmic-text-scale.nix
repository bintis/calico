# Global text size for COSMIC programs.
#
# COSMIC Settings > Appearance > Text size writes the CosmicTk key
# "text_scale" (percent, 100 = normal). libcosmic reads it at start and on
# every change, and iced draws all text at size x scale. The display scale,
# icons and spacing do not change.
#
# All COSMIC 1.11 packages vendor the same libcosmic and iced sources, so one
# patch for the vendor directory serves all of them.
final: prev:
let
  vendorPatch = ../patches/libcosmic/cosmic-text-scale-vendor.patch;

  withTextScale = pkg: pkg.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      textScaleDone=
      for dir in "$cargoDepsCopy"/*/; do
        if [ -d "$dir/libcosmic-1.0.0" ] && [ -d "$dir/iced_graphics-0.14.0" ]; then
          patch -p1 -d "$dir" < ${vendorPatch}
          textScaleDone=1
        fi
      done
      if [ -z "$textScaleDone" ]; then
        echo "cosmic-text-scale: no vendored libcosmic in $cargoDepsCopy" >&2
        exit 1
      fi
    '';
  });

  # Packages with a user interface. cosmic-comp, cosmic-greeter and
  # cosmic-initial-setup are left out: they are rebuilt only for a small gain.
  names = [
    "cosmic-applets"
    "cosmic-app-library"
    "cosmic-edit"
    "cosmic-files"
    "cosmic-launcher"
    "cosmic-notifications"
    "cosmic-osd"
    "cosmic-panel"
    "cosmic-player"
    "cosmic-store"
    "cosmic-term"
    "cosmic-workspaces-epoch"
    "xdg-desktop-portal-cosmic"
  ];

  # libcosmicAppHook links the theme files of the final cosmic-settings, so the
  # patched cosmic-settings changes the hook of every COSMIC package. Build
  # cosmic-comp with the hook of the unpatched cosmic-settings: its derivation
  # then stays the same as the cached one, and it has no app text to scale.
  unpatchedHook = final.libcosmicAppHook.override {
    targetPackages = {
      cosmic-settings = prev.cosmic-settings;
      cosmic-icons = final.cosmic-icons;
    };
  };
in
(prev.lib.genAttrs names (name: withTextScale prev.${name}))
// {
  cosmic-comp = prev.cosmic-comp.override { libcosmicAppHook = unpatchedHook; };

  cosmic-settings = (withTextScale prev.cosmic-settings).overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ../patches/cosmic-settings/cosmic-settings-text-size.patch ];
  });
}
