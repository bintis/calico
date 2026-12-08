# Calico icons

All icons come from the NeoLine icon set (MIT, Morzilla,
https://github.com/Morzilla/neoline-icons, license in `LICENSE-NeoLine`).

- NeoLine draws on a 24 × 24 grid with round 1.7 px outlines. The files are
  filled outlines, so they stay sharp at every size and scale.
- Color #363636. COSMIC draws symbolic icons in the panel text color, so the
  color is only a default.
- `comm-qq.svg` is the outline logo from the QQ client.
- Calico draws its own in-shell icons from the same NeoLine files
  (`shell/src/ui/neoline/`). Settings > Appearance > Icon style selects
  NeoLine, NeoLine White, NeoLine Yellow or an installed system theme.

| Directory | Use |
|---|---|
| `symbolic/` | Icons of the COSMIC panel applets (volume, network, Wi-Fi, VPN, Bluetooth, tiling, notifications, power, keyboard). `nix/cutefish-icons.nix` installs them into the Cutefish theme and removes the Cutefish icons with the same names. |
| `tray/` | Replacements for tray (StatusNotifierItem) icons. The `calico-shell` package installs them to `share/calico-shell/tray-icons/`. The shell bar uses them. |

Tray file names:

- `<icon name>.svg`: replaces the icon with this name. Example: `fcitx_rime_im.svg` (Rime Chinese mode).
- `id-<Id>.svg`: replaces the icon of the item with this StatusNotifierItem Id.
- `comm-<process>.svg`: replaces the icon of the item that this process owns. Example: `comm-qq.svg`.

- `<Id>.svg`: replaces the icon of the item with this Id. The shell uses this name last.

The shell tries the names of an item in the order of the list above. The first name that has a file is used.

Tray icon settings:

- The `[bar]` section of `shell.toml` controls the override.
- `icon_override = true` turns the override on. This is the default. `false` shows the icons of the items.
- `icon_override_dir = "<folder>"` sets a custom folder. `~` at the start is the home folder. An empty value (the default) uses only the default folders.
- Settings > Bar > Tray icons has the switch and a folder picker.
- A change of either key reloads the tray icons. A restart is not necessary.

The shell searches these folders in this order:

1. The custom folder (`icon_override_dir`), if it is set.
2. `$XDG_DATA_HOME/calico-shell/tray-icons/`, or `~/.local/share/calico-shell/tray-icons/` when `XDG_DATA_HOME` is not set.
3. The folder of the package: `<executable>/../../share/calico-shell/tray-icons/`.
4. `calico-shell/tray-icons/` in each folder of `XDG_DATA_DIRS`.

A file in an earlier folder has priority. The shell reads the file list of each folder once. It reads the folders again when the configuration changes. Thus, after you add a file to a folder, change a key or restart the shell.
