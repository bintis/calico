# Control IPC and calicoctl

This document describes the control socket of the shell and its CLI.
The project name will change to "Calico" later.
The socket path and the binary names stay "calico" until then.

## Parts

- Socket: `$XDG_RUNTIME_DIR/calico-shell.sock` (`core/control.zig`). One request per connection.
- Command table: `shell/src/ctl/table.zig`. Help, completions, "did you mean" and the dispatch check come from this one table.
- Server: `shell/src/ctl/server.zig`. `Shell.command` in `shell.zig` calls `ctl.before`, then the older verbs, then `ctl.after`, then `ctl.send`.
- Reply rules: `shell/src/ctl/reply.zig` (request flags, exit codes, JSON, error text).
- Client: `shell/src/ctl/client.zig`. `calicoctl` (`shell/src/calicoctl.zig`) and `calico-shell COMMAND` use it.
- `calicoctl` links only libc. It has no Vulkan and no zui.

## Usage

```
calicoctl [--json] [--socket PATH] NAMESPACE [COMMAND [ARGS...]]
calicoctl help [NAMESPACE]
calicoctl completions bash|zsh|fish
calico-shell NAMESPACE [COMMAND ...]      # alias, same client code
```

Load the completions:

- bash: `source <(calicoctl completions bash)`
- zsh: `source <(calicoctl completions zsh)`
- fish: `calicoctl completions fish | source`

The completions of config keys ask the running shell (`calicoctl config keys`).

## Protocol

1. The client sends one line. Optional flags come first: `-j` or `--json`.
2. The shell sends a plain text reply and closes the connection.
3. A successful reply is `ok`, a value, or `key=value` lines.
4. An error reply starts with `error:`. It names the valid words.
5. A usage error also has a line that starts with `usage:`.

Exit codes of the client:

| Code | Meaning |
|---|---|
| 0 | ok |
| 1 | error (for example: no running shell, invalid value, the lock failed) |
| 2 | usage error (unknown namespace, unknown command, bad option) |

The client checks the namespace and the first command word before it connects.
Thus help and usage errors work when no shell runs.
Namespaces with free text (paths, addresses, page names) accept any first word.

### JSON mode

The shell converts the text reply to JSON. Error replies stay plain text.

- `ok` becomes `{"ok":true}`.
- Lines that start with `key=value` merge into one object.
- A line with a head word becomes an object with `"head"` (`"ok":true` for the head `ok`).
- Tab-separated lines become arrays. Other lines become strings.
- `true`, `false`, `null` and numbers become JSON values. Other values are strings.
- One item alone is the value. More items are an array (or `"items"` next to merged pairs).

Limit: a value that contains ` word=` splits into two pairs.

## Generic config keys

`config` covers every key of `shell.toml` (`core/config.zig`).
The server reads the keys from the `Config` struct at compile time.
New sections and keys (for example the focus keys) work with no change.

| Command | Result |
|---|---|
| `config list [SECTION]` | `section.key=value` lines |
| `config keys` | `section.key` lines |
| `config describe [SECTION\|SECTION.KEY]` | one schema line for each key (see below) |
| `config get SECTION.KEY` | the value (enums: the tag name; colors: `#RRGGBB`; arrays: the TOML literal) |
| `config set SECTION.KEY VALUE` | `ok`. The value is checked first. Then it is written and applied live. |
| `config unset SECTION.KEY` | `ok`. The key is removed; the default applies. |
| `config path`, `config reload`, `config` | unchanged older replies |

Validation: the server makes the new file text with `config.setValue` and parses it with `config.parse`.
When the parse fails, the file stays unchanged and the reply is an error with the parser message.
Enum and bool errors list the valid values. An unknown key gets a "did you mean" key.
The server quotes enum, text and color values. Write arrays as TOML literals (`[...]`).

`config describe` lets an agent find the keys and their valid values without the source.
Each line has the key and then `word=value` fields:

- `type`: `bool`, `int`, `float`, `enum`, `color` (`#RRGGBB`), `text`, `order`
  (a comma list of enum words), `strings`, `widgets`, `monitors`, `workspace_modes`
  or `layout`.
- `optional=true`: the key can be absent. `config unset` removes it.
- `choices`: the valid enum words, separated by commas.
- `min` and `max`: the range of a number key. A number key with no range accepts any value of its type.
- `default`: the value when the key is absent.

Example: `calicoctl config describe dock.position` prints
`dock.position type=enum choices=bottom,left,right,top default=bottom`.

`bar.layout` is the island layout of the bar, for example `"L:workspaces | R:clock"`.
Islands are separated by `|`. Each island has a zone letter, `:` and a comma list of applets.
An empty value means the default layout.

## Stores outside shell.toml

These namespaces edit the other settings files. Each command calls the module that owns the file (`shell/src/ctl/stores.zig`).
A bad value gets exit code 2 and an error. `describe` prints the fields and their valid values.

| Namespace | Commands | File | Live apply |
|---|---|---|---|
| `rules` | `list`, `describe`, `add FIELD=VALUE...`, `set INDEX FIELD=VALUE...`, `remove INDEX` | `window-rules.toml` | The active driver renders the rules. Hyprland evaluates them. The reply has `live=B`. |
| `binds` | `list`, `describe`, `set COMBO = ACTION`, `remove COMBO`, `toggle COMBO` | `binds.lua` (Hyprland) | Hyprland evaluates the change. The reply has `live=B`. |
| `center-config` | `list`, `describe`, `set SECTION.KEY VALUE` | `calico-center/config.toml` | calico-center reads the file when it changes. |
| `apps` | `list`, `hide`, `show`, `tag`, `icon`, `folder`, `rename-folder`, `remove-folder`, `move` | `launcher.toml` | Yes |
| `icons` | `move NAME COL ROW` | `desktop-<output>.tsv` | Yes. `desktop state` prints the cells. |
| `plugins` | `options ID`, `option ID KEY VALUE` | `plugin.toml` of the plugin | The plugin hook `on_settings` runs. |
| `guide` | `keys`, `key COMP.CARD [LABEL]` | `guide.toml` | Yes |
| `taskmgr` | `set KEY VALUE` | `taskmgr.toml` | The task manager window must be open. |

The bar shape SVG (`bar-shape.svg`) needs no command: `config set bar.custom_shape "SVG path data"` sets the same shape.
Examples:

- `calicoctl rules add class=foot place=float opacity=90`
- `calicoctl binds set SUPER + F9 = exec foot`
- `calicoctl center-config set weather.city Paris`

## Inventory

`*new*`: a namespace that this change adds. Replies use `B` bool, `N` integer, `F` number.

| Namespace | Commands | Reply | Source |
|---|---|---|---|
| `state` (`status`) | (none) | Lines: `bar N output=.. size=WxH ...`, `item N x,y,w,h`, `dock ...`, `monitor ...`, `popup ...`, `surfaces=..` | shell.zig |
| `list` | (none) | One line of names and aliases | ctl/table.zig |
| `quit` | (none) | `ok` | shell.zig |
| `tick` | (none) | `ok` | shell.zig |
| `trim` | (none) | `trim mappings=N released_kib=N rss_kib=N` | core/memory.zig |
| `report` | (none) | `report rss_kib=N ...` | core/report.zig |
| `perf` | `reset` | `perf frames=N last_us=N p50_us=N ... budget_us=4120 anim=on` / `ok` | shell.zig |
| `anim` | `test`, `state`, `on`, `off`, `toggle` | `anim enabled=B reduce_motion=B active=B` / `ok` | shell.zig |
| `config` | `list [SECTION]`, `keys`, `get KEY`, `set KEY VALUE`, `unset KEY`, `path`, `reload` | get: the value; list: `section.key=value` lines; keys: `section.key` lines; set/unset: `ok`; path: the path; reload/no word: `config generation=N ...` | ctl/server.zig, core/config.zig, core/live_config.zig |
| `bar` | `state`, `show`, `hide`, `toggle`, `position POSITION`, `height PX` | `bar enabled=B position=P height=N` / `ok` | surfaces/bar.zig |
| `dock` | `state`, `show`, `hide`, `toggle`, `autohide MODE`, `pin DESKTOP_ID`, `unpin DESKTOP_ID` | `dock enabled=B position=P autohide=M style=S icon_size=N pins=N` / `ok` | surfaces/dock.zig |
| `widgets` | `state`, `toggle`, `on`, `off`, `add KIND`, `remove INDEX`, `move INDEX X Y` | `widgets enabled=B count=N` + `N kind x y w h` lines / `ok` | surfaces/widgets_desk.zig |
| `center` | `state`, `open`, `close`, `toggle`, `tab TAB` | `center open=B` + actions / `ok` | center/* |
| `popup` | `state`, `close`, `open PAGE`, `toggle PAGE`, `launcher`, `PAGE` | `popup page=P size=WxH` / `ok` | surfaces/popup.zig |
| `osd` | `state`, `hide`, `volume [VALUE]`, `brightness [0..1]` | `osd visible=B kind=K value=F` / `ok` | surfaces/osd.zig |
| `launcher` (`library`) | `state`, `open`, `close`, `toggle`, `query TEXT`, `view VIEW` | `launcher open=B ...` + `item` lines / `ok` | surfaces/launcher.zig |
| `switcher` | `state`, `next`, `prev`, `commit`, `cancel`, `filter TEXT`, `close-selected` | `switcher ...` state lines / `ok` | surfaces/switcher.zig |
| `clipboard` | `state`, `open`, `close`, `toggle`, `list`, `pick INDEX`, `pin INDEX`, `delete INDEX`, `clear`, `paste`, `copy-files PATH...`, `cut-files PATH...` | `clipboard open=B ...` / entry lines / `ok` | surfaces/clipboard.zig, services/clipboard.zig |
| `edit` | `state`, `open`, `enter`, `close`, `exit`, `cancel`, `toggle`, `undo`, `redo`, `reset`, `popover NAME`, `set SECTION.KEY VALUE`, `grid on\|off\|STEP`, `section NAME`, `select none\|all\|bar\|dock\|widget N...\|island N...\|plugin N...`, `island add ZONE [X Y]\|remove N\|place N X Y [H]\|zone N ZONE\|slot N KIND [ARG]\|accent N on\|off`, `widget place N X Y [W H]`, `align MODE`, `nudge DX DY`, `remove` | `edit open=B ...`, `edit redo=B layout=preset\|user grid=... selected=N ...`, one `island N zone=... x= y= h= w= ...` line for each island / `ok` / `island N` / `error: ...` | surfaces/editmode.zig, surfaces/edit_objects.zig (design: docs/edit-mode.md) |
| `desktop` | `state`, `list`, `rescan`, `refresh`, `size SIZE`, `sort KEY`, `toggle-icons`, `select NAME`, `clear-selection`, `new-folder NAME`, `new-file NAME`, `rename OLD NEW`, `delete NAME`, `trash NAME`, `copy NAME`, `cut NAME`, `paste`, `duplicate NAME`, `clean-up`, `[state|rescan|size S|sort S|...]` | `desktop dir=..` state / item lines / `ok` | surfaces/desktop.zig |
| `wallpaper` | `state`, `next`, `clear`, `set PATH`, `PATH` | the path / `ok` | surfaces/desktop.zig, services/wallpaper.zig |
| `lock` | `status`, `--wait`, `[--wait]` | `ok locked` / `ok state=.. screens=N ...` (status) | surfaces/lock.zig, services/auth.zig |
| `preview` *new* | `state` | `preview enabled=B open=B kind=K cards=N shown=N thumbs=N pages=N ...` | surfaces/preview.zig |
| `minimize` | `state`, `[ADDRESS]` | Genie state / `ok` | surfaces/genie.zig |
| `restore` | `ADDRESS` | `ok` | surfaces/genie.zig |
| `tiling` | `state`, `tile`, `scroll`, `float` | `tiling mode=M gaps_in=N` / `ok` | shell.zig, core/hypr_lua.zig |
| `notify` | `SUMMARY[|BODY[|APP]]` | The new id | services/notes.zig |
| `notifications` | `state`, `list`, `send SUMMARY[|BODY[|APP]]`, `dismiss ID`, `clear`, `dnd [on|off|toggle]` | `notifications count=N toasts=N dnd=B`; list: `id<TAB>app<TAB>summary` lines / `ok` | services/notes.zig, services/notify_bus.zig, surfaces/notices.zig |
| `volume` (`audio`) | `state`, `up`, `down`, `mute`, `mic-mute`, `volume PERCENT` | `audio known=B volume=F muted=B mic=F mic_muted=B sinks=N sources=N` / `ok` | services/audio.zig |
| `media` | `state`, `play-pause`, `next`, `prev`, `previous` | `media present=B playing=B player=.. title=..` / `ok` | services/media.zig |
| `net` | `state`, `wifi [on|off|toggle]`, `rescan`, `disconnect` | `net wifi=B kind=K connected=B connection=.. aps=N` / `ok` | services/net.zig |
| `bluetooth` *new* | `state`, `on`, `off`, `toggle` | `bluetooth available=B blocked=B hard_blocked=B` / `ok` | ctl/server.zig (rfkill sysfs + rfkill) |
| `brightness` *new* | `state`, `set PERCENT`, `up [STEP]`, `down [STEP]` | `brightness available=B percent=N` / `ok percent=N` | ctl/server.zig (brightnessctl) |
| `focus` | `state`, `cursor-follows [on|off|toggle] Move`, `follows-cursor [on|off|toggle] Focus`, `delay MS` | `focus cursor_follows=B follows_cursor=B follow_mouse=N delay_ms=0` / `ok` (focus feature) | shell.zig (focus feature, other agent) |
| `tray` | `state` | Tray item lines | services/tray.zig, surfaces/traybar.zig |
| `power` | `state`, `cancel`, `poweroff [--dry-run]`, `reboot [--dry-run]`, `logout [--dry-run]`, `sleep [--dry-run]` | `power state=S action=A dry_run=B completed=N last=A` / `ok` | surfaces/power_anim.zig |
| `idle` *new* | `state`, `inhibit [on|off|toggle]`, `lock-after MINUTES`, `screen-off-after MINUTES`, `lock-wallpaper blur|sharp` | `idle inhibited=B lock_after_ms=N screen_off_after_ms=N` / `ok` | services/idle.zig, surfaces/lock.zig |
| `ime` | `state`, `hide`, `toggle`, `toggle-grid`, `slim [--restart]` | IME state lines / `ok` / `ok slimmed=B` | surfaces/ime.zig, services/kimpanel.zig |
| `theme` *new* | `state`, `mode MODE`, `accent ACCENT`, `palette` | `theme mode=M light=B accent=A accent_hex=#RRGGBB`; palette: `palette valid=B ...` / `ok` | theme.zig, core/palette.zig |
| `appearance` *new* | `state`, `get KEY`, `set KEY VALUE` | Same as `config list appearance` / `config get` / `config set` | core/config.zig |
| `iconset` | `list`, `add NAME [SOURCE]`, `remove NAME`, `use NAME|none` | `active=NAME` + set names / `ok` | surfaces/desktop_icons.zig |
| `plugins` | `list`, `reload`, `enable ID`, `disable ID`, `scaffold ID KIND`, `move ID X Y`, `resize ID W H`, `zone ID ZONE`, `trigger ID ACTION` | Plugin lines (`enabled=B ...`) / `ok ...` | services/plugins.zig |
| `screenshot` *new* | `full`, `region`, `clip` | `ok` | calico-screenshot-* (nix/calico-session.nix) |
| `sysmon` (`resources`) *new* | `state` | `sysmon cpu_pct=F mem_pct=F ... net_rx_bps=N net_tx_bps=N shell_pss_kib=N` | services/sysmon.zig |
| `weather` *new* | `state`, `refresh` | `weather available=B pending=B unit=U code=N sky=S temperature=F ...` / `ok` | center/app.zig, center/weather.zig |
| `calendar` *new* | `month [YYYY-MM]` | `calendar year=Y month=M days=N today=D` + a Monday-first month grid | core/calendar.zig |
| `taskmgr` *new* | `state`, `open` | `taskmgr installed=B` / `ok` | services/taskmgr.zig |
| `island` *new* | `list`, `push --id ID --label TEXT [--progress 0..1] [--icon NAME]`, `done --id ID [--status N]`, `clear [--id ID]` | `count=N` + `item id=.. state=S progress=F age_ms=N icon=.. label=..` lines / `ok` | services/island_items.zig, surfaces/dock_capsule.zig |
| `settings` *new* | `open [PAGE]`, `page PAGE`, `state`, `close`, `pages` | `settings open=B page=P` (from the settings program) / page names / `ok` | settings/app.zig |

### Notes

- `notify TEXT` always sends a notification. Use `notifications` for the other commands.
- `focus` belongs to the focus feature. The table entry gives help and completions only.
- `brightness` uses `brightnessctl` on the backlight class. `bluetooth` reads rfkill in sysfs and runs `rfkill`.
- `idle inhibit` stops the idle timeouts of the shell until `idle inhibit off` or a restart.
- `weather` needs the center data. Open the center one time first.
- `settings state|close|page` talk to the settings program socket directly. `settings open` starts it through the shell.
- Settings pages: `appearance bar dock launcher desktop displays center hyprland ime sound network notifications lock resources plugins about`.
- `island` shows the progress of a long task in the main capsule of the Dock. The last push is shown. `--status` is an exit code: 0 is success, other values are failure. A finished item shows a full ring for 1.5 s, then it fades out. A push or a `done` peeks a hidden Dock. A full-screen window stops the peek. The store keeps 8 items. Example: `calicoctl island push --id build --label rebuild --progress 0.3; make; calicoctl island done --id build --status $?`.

## Add a namespace

1. Add a `Namespace` entry to `ctl/table.zig` (summary, commands, values).
2. Serve it in `ctl/server.zig` (`after`) or in the verb chain of `shell.zig`.
3. Run `zig build test`. The table tests check names, help and completions.
