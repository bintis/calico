# cosmic-files: desktop icons in any grid cell, and the Sort and Icon size
# submenus of the desktop context menu. See the header of the patch.
final: prev: {
  cosmic-files = prev.cosmic-files.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      ../patches/cosmic-files/cosmic-files-desktop-free-placement.patch
    ];
  });
}
