# Desktop Studio (edit mode)

This document gives the design of the Desktop Studio of calico-shell.
The Desktop Studio is the edit mode of the desktop ("桌面工坊").
The text uses a Simplified Technical English style (ASD-STE100-style, no formal check).

## 1. Goals

- The user changes the look and the layout of the shell on the desktop itself.
- Direct manipulation comes first: select, drag, resize, align, snap.
- The Studio shows the same settings as the settings program. It has no second settings system.
- Undo, redo, reset, cancel and done cover each change.
- An AI or a script can do each action through the control socket.

## 2. One source of truth

- The Studio changes a copy of `config.Config` in memory.
- `EditMode.applyMut` puts the copy into `shell.config.current` and calls `applyLive`. The shell shows the change at once.
- Each change is one step in the history (24 steps). Undo and redo move in the history.
- Reset puts back the configuration from the start of the session. Reset is one step, so undo can restore the session. With no change in the session, Reset gives the default widgets.
- Cancel puts back the configuration from the start of the session and closes the Studio. The file does not change.
- Done writes the changed keys of all sections to `shell.toml` (`live_config.persistEditState`). Comments and unknown keys stay in the file.

## 3. Parts

| File | Function |
|---|---|
| `surfaces/editmode.zig` | The overlay surface, the Studio bar, the page popover, the history, the widget drag. |
| `surfaces/edit_objects.zig` | The bar, the Dock and the floating islands as objects. Selection of several items. The inspector. The pages "Dock", "Desktop" and "All". The commands of the control socket. |
| `surfaces/edit_schema.zig` | Generic controls for the keys of `shell.toml`. The list of keys comes from `config.Config` when the code compiles. |
| `surfaces/edit_bar.zig` | The page "Bar": the islands of the bar and their applets. |
| `surfaces/edit_appearance.zig` | The page "Appearance": theme, colors, glass, motion, sizes. |
| `surfaces/edit_snap.zig` | The geometry of the magnetic snap and of "Auto align". |
| `surfaces/island_float.zig` | The surfaces of the floating islands. |
| `tools/edit-check.sh` | The headless check of the Studio. |

## 4. The screen of the Studio

- The Studio bar is at the top. It has six pages, the grid switch, and the buttons Redo, Undo, Reset, Cancel and Done.
- The pages are: Add, Appearance, Bar, Dock, Desktop, All.
- The page "All" has one chip for each section of `shell.toml`. It shows a control for each key of the section. This page is the global layer: a new key of the configuration shows there with no more code.
- A text key (text, path, list, optional number) has a text field. A click starts the edit. Enter applies the text. Esc discards it. The text is the value as in `shell.toml`, for example `["a.desktop", "b.desktop"]` for the pins. A red edge shows that the parser refused the text. Left, Right, Home, End and a click move the cursor. Ctrl+V puts the newest text of the clipboard history at the cursor. The window of the input method opens at the cursor.
- A color key has a palette and a hex field (`#RRGGBB`).
- Each key, each enum value and each section has a text in English and in Chinese (`locales/settings.zig` where a text exists, `key.*`, `val.*` and `sec.*` in `locales/surfaces.zig` for the others).
- The desktop shows a frame on each object: each widget, each plugin widget, each island (in the bar or floating), the bar and the Dock. An island in the bar with no visible applet shows a placeholder frame at its place in its zone. The placeholder is 56 pixels wide.
- A press on an object selects it. A press on the bar or the Dock opens its page.
- A Dock that hides stays in view while the Studio is open.
- The inspector opens for a selected widget or island. It is at the side of the screen that has no selected item.

## 5. Direct manipulation

| Action | Result |
|---|---|
| Drag a widget or a floating island | The item moves. Magnetic guides show the alignment with screen edges, the screen center and other items. |
| Grid switch on (button or key G) | A position with no magnetic guide goes to the grid. The grid step is 8 to 64 pixels (page "Desktop"). |
| Drag a corner of a widget | The widget changes its size. |
| Drag the grip below a floating island | The island changes its height. |
| Press an island in the bar | The island is the selection. The inspector shows its zone and its applets. |
| Drag an island out of the bar | The island becomes a floating island at the pointer. |
| Drag an island onto the bar | A line shows the new place. On release the island goes into the bar, in the zone and at the position of the line. An island in the bar moves to a new position in the same way. |
| Drag the grip at the inner edge of the bar | The bar changes its height. The grip shows when the bar is the selection. Not available when the islands are beside the Dock. |
| Drag the bar or the Dock to a screen edge | The bar or the Dock moves to that edge. The room between the islands of the bar selects the bar. |
| Drag on the empty desktop | A band selects all widgets, plugin widgets and floating islands that it touches. |
| Drag one item of a multiple selection | All selected items move together. |
| Arrow keys | The selection moves 1 pixel. With Shift: 10 pixels. With the grid on: one grid step. |
| Delete or Backspace | The Studio removes the selected widgets and islands. A plugin widget stays. |
| Ctrl+A | Selects all widgets, plugin widgets and floating islands. |
| Ctrl+Z, Ctrl+Shift+Z or Ctrl+Y | Undo, redo. |
| Esc, Enter | Cancel, done. |

The inspector has these controls:

- One widget: X, Y, width, height, align to the work area, reset size, remove.
- One island: zone (floating, left, center, right), X, Y, height, align, accent, the list of its applets (order, remove), chips that add an applet or a plugin, remove.
- Several items: align left, center, right, top, middle, bottom; equal gaps on the horizontal and the vertical axis; remove.

## 6. Floating islands

A floating island is an island of the bar layout that is not in the bar. The user puts it at any position of the output.

- Schema: `config.BarIsland` has the new fields `x`, `y` (top left corner on the output, logical pixels) and `h` (height; 0 gives the default height). An island with zone `off` floats.
- File: the layout text of `[bar] layout` has the new zone letter `F` with the position: `F@x,y,h`. Example: `layout = "L:launcher | R:tray,clock | F!@120,300,48(Pad):media,volume"`.
- Preset: a bar with no layout of the user shows the preset layout. Floating islands do not change this. The Config then holds only the floating islands (`custom_layout` is false), and the layout text starts with `*`: `layout = "* | F@520,300,0:weather,workspaces"`. The bar reads its applets from the preset keys as before.
- A layout of the user starts when the user edits an island in the bar: add an island to a zone, drop a floating island on the bar, or change an island of the preset. The floating islands keep their index: `Bar.resolvedLayout` puts them before the islands of the preset. The button "Preset zones" of the page "Bar" removes the islands in the bar and keeps the floating islands.
- Compatibility: a layout with no `F` island reads and writes as before. An old shell version refuses a layout that has an `F` island or a `*`, and uses its default layout.
- Rendering: each floating island has a small layer surface (namespace `calico-island`, layer top). The bar measures the islands in its build. The applets, their state and their click code are those of the bar (`bar_pill.drawFloat`, `bar.event`). There is no second applet code.
- Position: the Studio moves the surface when it draws the frame of the island (`island_float.Store.moveTo`, called from `edit_objects.drawOverlay`). The surface and the frame change in the same frame. The build of the bar changes only the size of the surface.
- A popup of an applet opens at the edge of the bar, at the x position of the island.
- Limits: at most 8 floating island surfaces. An island with no applet shows an empty capsule. Floating islands need the bar to be on.

## 7. Control socket

All commands are `calico-shell edit ...` (or `calicoctl edit ...`). The table in `docs/ipc.md` has the full list.

| Command | Function |
|---|---|
| `state` | Prints the state: open, page, undo and redo, `layout` (`preset` or `user`), grid, selection, and one line for each island with zone, x, y, h, w, accent and number of applets. The selection has the fields `selected` (number of items), `main` (`none`, `island`, `bar` or `dock`) and one bit mask for each kind: `plugins_mask`, `widgets_mask`, `islands_mask`. For an island in the bar the rectangle is the bounds of its applets, or the placeholder. |
| `open`, `close`, `cancel`, `toggle` | Enter, done, cancel. |
| `undo`, `redo`, `reset` | History. |
| `popover NAME` | Opens a page: `none`, `widgets`, `appearance`, `bar`, `dock`, `arrange`, `all`, `inspect`. |
| `set SECTION.KEY VALUE` | Changes a key of `shell.toml` in the session, with undo. The parser is that of the file (`config.apply`). The file changes only on done. |
| `grid on\|off\|STEP` | The snap grid. |
| `section NAME` | Opens the page "All" at a section of `shell.toml`. |
| `select none\|all\|bar\|dock\|widget N...\|island N...\|plugin N...` | The selection. An island in the bar can be in the selection. |
| `island add ZONE [X Y]` | Adds an island. ZONE: `float`, `left`, `center`, `right`. The reply is `island N`. |
| `island place N X Y [H]`, `island zone N ZONE` | Position, height and zone of an island. |
| `island slot N KIND [ARG]`, `island accent N on\|off`, `island remove N` | Applets, accent, removal. |
| `widget place N X Y [W H]` | Position and size of a desktop widget. |
| `align MODE`, `nudge DX DY`, `remove` | Actions on the selection. |

## 8. Capability table

"All" means the page "All". It shows each key with one of these types: bool, optional bool, enum, optional enum, number, color, text, path, list of texts, list of monitors, list of widgets, order of applets.

| Feature group (keys) | Interaction in the Studio |
|---|---|
| Theme and presets (`appearance.theme`, `shape`, `accent`, `wallpaper_colors`, theme presets) | Page "Appearance", tab "Theme & Colors". Also "All". |
| Custom colors (`appearance.custom_bg`, `custom_card`, `custom_text`, `custom_accent`, `custom_auto_shade`) | Theme presets on the page "Appearance". On "All": a palette and a hex field for each color. |
| Glass, blur, transparency (`appearance.glass_opacity`, `glass_rim`, `glass_tint`, `hyprland.blur*`) | Page "Appearance", tab "Glass" (sliders). Also "All". |
| Motion (`appearance.animations`, `reduce_motion`, `switcher.*`, `hyprland.animations`, `anim_speed`) | Page "Appearance", tab "Look & Motion". Also "All". |
| Fonts and sizes (`appearance.font_scale`, font presets, `cursor_size`, `ime.scale`) | Page "Appearance", tab "Sizes & OSD". Also "All" (the font family is a text field). |
| Bar on or off, position | Page "Bar". Drag the bar to a screen edge. |
| Bar height (`bar.height`) | Page "Bar" (stepper). Drag the grip of the selected bar. |
| Bar style: plain bar or islands (`bar.islands`), island look (`island_look`), islands beside the Dock (`beside_dock`), outline (`style`) | Page "Bar". |
| Bar margins and radius | No key in the configuration. The outline style and the shape of the theme give the radius. |
| Applets: zone, order, visibility in each island | Page "Bar" (all islands), inspector (one island). Add, move up or down, remove. |
| Several islands | Page "Add" (cards), page "Bar" (add to a zone or floating), inspector (zone, accent). |
| Floating islands: position, height, grid | Drag, grip, arrow keys, inspector steppers, align, grid. |
| Dynamic island of the Dock (`bar.capsule_mode`, `capsule_music`, `capsule_window`, `capsule_weather`, `capsule_clock`) | Page "Bar" (mode). "All", section `bar` (items, and the order as text). |
| Clock, tray, hover options of the bar | Page "Bar". |
| Dock: on or off, position, style, icon size, radius, margin, opacity, autohide, magnification, library, previews, minimize effect | Page "Dock". Drag the Dock to a screen edge. |
| Dock pins | "All", section `dock`: a text field with the list. The Dock menu also edits the pins. |
| Dock workspace indicator | No key. It follows the workspaces applet of the bar layout. |
| Desktop widgets | Page "Add" (add, options). Drag, resize, inspector, align, "Auto align", remove. |
| Plugin widgets | Drag, resize. The plugin keeps its position in its manifest: no undo. |
| Desktop icons (`desktop.icons`, `icon_size`, `sort`) | Page "Desktop". |
| Wallpaper (`desktop.dynamic_wallpaper`, `appearance.wallpaper_colors`) | Page "Desktop" and page "Appearance". The path of the live wallpaper is a text field on "All", section `desktop`. The settings program has the file picker. |
| OSD position (`osd.anchor`, margins) | Page "Desktop" (anchor grid). "All", section `osd`. |
| Window look of Hyprland (gaps, border, rounding, shadow, opacity) | "All", section `hyprland`. |
| Notifications, lock, launcher, tiling, sound, power, resources, IME, advanced | "All", one section each. |
| Text values, paths, lists (pins, monitors, widgets, workspace names and modes, applet order) | "All": a text field with the value as in `shell.toml`. |
| Lists of tables (`desktop.commands`, `ime.app_rules`, `launcher.pages`) | Not in the Studio. Each item has several fields. The settings program edits them. |
| Monitor layout | "All", section `hyprland`: the list `monitors` as text. The settings program has the monitor board. |

## 9. Checks

- Unit tests: `cd shell && nix develop .. -c zig build test --summary all`. New tests: the layout text of a floating island (`core/config_bar.zig`), the generic controls (`surfaces/edit_schema.zig`).
- Headless check: `cd shell && tools/edit-check.sh <pkg>/bin/calico-shell <outdir>`. The check opens each page, adds two floating islands, moves one with the control socket and one with the pointer on the grid, aligns them, does undo, redo, reset, cancel and done, and reads `shell.toml` again. `EDIT_CONFIG=<file>` uses a copy of a configuration file. The check also reads the layout kind (a floating island keeps the preset), the position of the island surface during a drag, and the `*` in the file after Done.

## 10. Open items

- Align and the arrow keys move widgets, plugin widgets and floating islands. They do not move an island in the bar. A drag moves an island in the bar.
