// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The command table of the control socket. The shell, calicoctl and
//! "calico-shell COMMAND" use this one table. Help, completions, suggestions and
//! the dispatch check of the shell (ctl/server.zig) come from it, so they
//! cannot drift. This file has no GPU dependencies.
const std = @import("std");

pub const Command = struct {
    name: []const u8,
    /// The arguments after the command name, for help ("" when none).
    args: []const u8 = "",
    help: []const u8,
    /// The values of the first argument, for completions.
    values: []const []const u8 = &.{},
    /// A calicoctl command that prints the values of the first argument
    /// (completions ask the running shell), or "".
    dynamic: []const u8 = "",
};

pub const Namespace = struct {
    name: []const u8,
    aliases: []const []const u8 = &.{},
    /// The arguments when the first word is not a command of the table.
    args: []const u8 = "",
    summary: []const u8,
    commands: []const Command = &.{},
    /// True: the first word must be a command of the table (or absent).
    /// False: the first word can also be free text (a path, an address).
    strict: bool = true,
};

const on_off = &[_][]const u8{ "on", "off", "toggle" };
pub const settings_pages = [_][]const u8{
    "appearance", "bar",        "dock",          "launcher",     "desktop",   "displays",
    "center",     "compositor", "hyprland",      "workspaces",   "shortcuts", "ime",
    "sound",      "network",    "notifications", "lock",         "resources", "plugins",
    "advanced",   "about",      "rules",         "window_rules",
};
pub const theme_modes = [_][]const u8{ "dark", "light", "auto", "glass", "liquid", "custom" };
pub const accents = [_][]const u8{
    "sand", "blue", "indigo", "purple", "cyan", "emerald", "amber", "rose",
};
const keys_cmd = "config keys";

pub const namespaces = [_]Namespace{
    // Shell and diagnostics.
    .{
        .name = "state",
        .aliases = &.{"status"},
        .summary = "Print the surfaces, the item rectangles and the services.",
    },
    .{ .name = "list", .summary = "Print the command names that the shell knows." },
    .{ .name = "quit", .summary = "Stop the shell." },
    .{ .name = "tick", .summary = "Show the next minute now (clock update test)." },
    .{ .name = "trim", .summary = "Return free heap, code and font pages now." },
    .{ .name = "report", .summary = "Print the memory of the shell (RSS, PSS, GPU)." },
    .{
        .name = "perf",
        .summary = "Print the frame times. Without a command: print them.",
        .commands = &.{
            .{ .name = "reset", .help = "Clear the frame time samples." },
        },
    },
    .{ .name = "guide", .summary = "Control the onboarding & shortcuts HUD.", .commands = &.{
        .{ .name = "state", .help = "Print onboarding HUD state." },
        .{ .name = "open", .help = "Open the interactive guide HUD." },
        .{ .name = "close", .help = "Close the guide HUD." },
        .{ .name = "toggle", .help = "Toggle the guide HUD." },
        .{ .name = "keys", .help = "Print COMP.CARD, action and key label." },
        .{ .name = "key", .args = "COMP.CARD [LABEL]", .help = "Set a key label (none: default)." },
    } },
    .{ .name = "log", .summary = "Control runtime file logging ($XDG_STATE_HOME).", .commands = &.{
        .{ .name = "state", .help = "Print logging state and file path." },
        .{ .name = "on", .help = "Enable debug log file output." },
        .{ .name = "off", .help = "Disable debug log file output." },
        .{
            .name = "level",
            .args = "LEVEL",
            .help = "Set log level.",
            .values = &.{ "err", "warn", "info", "debug" },
        },
        .{ .name = "clear", .help = "Truncate the log file." },
        .{ .name = "path", .help = "Print the log file path." },
    } },
    .{
        .name = "anim",
        .summary = "Control the animations. Without a command: start the test animation.",
        .commands = &.{
            .{ .name = "test", .help = "Start the test animation on every bar." },
            .{ .name = "state", .help = "Print the animation settings." },
            .{ .name = "on", .help = "Turn the animations on." },
            .{ .name = "off", .help = "Turn the animations off." },
            .{ .name = "toggle", .help = "Turn the animations on or off." },
        },
    },
    .{
        .name = "config",
        .summary = "Read and change shell.toml. Changes apply live.",
        .commands = &.{
            .{
                .name = "list",
                .args = "[SECTION]",
                .help = "Print every key as section.key=value.",
            },
            .{ .name = "keys", .help = "Print every key name (section.key)." },
            .{
                .name = "describe",
                .args = "[SECTION|SECTION.KEY]",
                .help = "Print the type, the valid values, the range and the default of each key.",
                .dynamic = keys_cmd,
            },
            .{
                .name = "get",
                .args = "KEY",
                .help = "Print the value of one key.",
                .dynamic = keys_cmd,
            },
            .{
                .name = "set",
                .args = "KEY VALUE",
                .help = "Check VALUE, write it and apply it live.",
                .dynamic = keys_cmd,
            },
            .{
                .name = "unset",
                .args = "KEY",
                .help = "Remove the key from the file (use the default).",
                .dynamic = keys_cmd,
            },
            .{ .name = "path", .help = "Print the path of shell.toml." },
            .{ .name = "reload", .help = "Read shell.toml again and print the load state." },
        },
    },
    // Surfaces.
    .{ .name = "bar", .summary = "Control the top bar.", .commands = &.{
        .{ .name = "state", .help = "Print the bar settings." },
        .{ .name = "show", .help = "Show the bar." },
        .{ .name = "hide", .help = "Hide the bar." },
        .{ .name = "toggle", .help = "Show or hide the bar." },
        .{
            .name = "position",
            .args = "POSITION",
            .help = "Move the bar.",
            .values = &.{ "top", "bottom", "left", "right" },
        },
        .{ .name = "height", .args = "PX", .help = "Set the bar height (24..64)." },
    } },
    .{ .name = "dock", .summary = "Control the dock.", .commands = &.{
        .{ .name = "state", .help = "Print the dock settings." },
        .{ .name = "show", .help = "Show the dock." },
        .{ .name = "hide", .help = "Hide the dock." },
        .{ .name = "toggle", .help = "Show or hide the dock." },
        .{
            .name = "autohide",
            .args = "MODE",
            .help = "Set the auto-hide mode.",
            .values = &.{ "overlap", "always", "never" },
        },
        .{ .name = "pin", .args = "DESKTOP_ID", .help = "Pin an application." },
        .{ .name = "unpin", .args = "DESKTOP_ID", .help = "Remove a pinned application." },
    } },
    .{ .name = "widgets", .summary = "Control the desktop widgets.", .commands = &.{
        .{ .name = "state", .help = "Print the widgets and their rectangles." },
        .{ .name = "toggle", .help = "Show or hide the widgets." },
        .{ .name = "on", .help = "Show the widgets." },
        .{ .name = "off", .help = "Hide the widgets." },
        .{
            .name = "add",
            .args = "KIND",
            .help = "Add a widget.",
            .values = &.{ "clock", "calendar" },
        },
        .{ .name = "remove", .args = "INDEX", .help = "Remove a widget." },
        .{ .name = "move", .args = "INDEX X Y", .help = "Move a widget." },
    } },
    .{
        .name = "center",
        .summary = "Control the center popup. Without a command: toggle it.",
        .commands = &.{
            .{ .name = "state", .help = "Print the center state and its actions." },
            .{ .name = "open", .help = "Open the center." },
            .{ .name = "close", .help = "Close the center." },
            .{ .name = "toggle", .help = "Open or close the center." },
            .{ .name = "tab", .args = "TAB", .help = "Select a tab of the center." },
        },
    },
    .{
        .name = "popup",
        .args = "PAGE",
        .strict = false,
        .summary = "Open a popup page or print the popup state.",
        .commands = &.{
            .{ .name = "state", .help = "Print the open page and its size." },
            .{ .name = "close", .help = "Close the popup." },
            .{
                .name = "open",
                .args = "PAGE",
                .help = "Open a page.",
                .values = &.{ "center", "resources", "volume", "network", "notifications" },
            },
            .{
                .name = "toggle",
                .args = "PAGE",
                .help = "Open or close a page.",
                .values = &.{ "center", "resources", "volume", "network", "notifications" },
            },
            .{ .name = "launcher", .help = "Open the launcher." },
        },
    },
    .{ .name = "osd", .summary = "Control the on-screen display.", .commands = &.{
        .{ .name = "state", .help = "Print the OSD state." },
        .{ .name = "hide", .help = "Hide the OSD." },
        .{ .name = "volume", .args = "[VALUE]", .help = "Show the volume OSD." },
        .{ .name = "brightness", .args = "[0..1]", .help = "Show the brightness OSD." },
    } },
    .{
        .name = "launcher",
        .aliases = &.{"library"},
        .summary = "Control the launcher (Win key).",
        .commands = &.{
            .{ .name = "state", .help = "Print the launcher state." },
            .{ .name = "open", .help = "Open the launcher." },
            .{ .name = "close", .help = "Close the launcher." },
            .{ .name = "toggle", .help = "Open or close the launcher." },
            .{
                .name = "query",
                .args = "TEXT",
                .help = "Set the search text of the open launcher.",
            },
            .{
                .name = "view",
                .args = "VIEW",
                .help = "Set the launcher view.",
                .values = &.{ "grid", "list" },
            },
        },
    },
    .{
        .name = "switcher",
        .strict = false,
        .summary = "Control the window switcher.",
        .commands = &.{
            .{ .name = "state", .help = "Print the switcher state." },
            .{ .name = "next", .help = "Open the switcher or select the next window." },
            .{ .name = "prev", .help = "Select the previous window." },
            .{ .name = "commit", .help = "Focus the selected window and close." },
            .{ .name = "cancel", .help = "Close without a change." },
            .{ .name = "filter", .args = "TEXT", .help = "Filter the windows." },
            .{ .name = "close-selected", .help = "Close the selected window." },
        },
    },
    .{ .name = "preview", .summary = "The window preview of the Dock and the bar.", .commands = &.{
        .{ .name = "state", .help = "Print the preview state." },
    } },
    .{
        .name = "clipboard",
        .summary = "Control the clipboard history overlay (Win+V).",
        .commands = &.{
            .{ .name = "state", .help = "Print the overlay state." },
            .{ .name = "open", .help = "Open the overlay." },
            .{ .name = "close", .help = "Close the overlay." },
            .{ .name = "toggle", .help = "Open or close the overlay." },
            .{ .name = "list", .help = "Print the history entries." },
            .{ .name = "pick", .args = "INDEX", .help = "Copy an entry to the clipboard." },
            .{ .name = "pin", .args = "INDEX", .help = "Pin or unpin an entry." },
            .{ .name = "delete", .args = "INDEX", .help = "Delete an entry." },
            .{ .name = "clear", .help = "Delete the entries that are not pinned." },
            .{ .name = "paste", .help = "Paste the clipboard." },
            .{ .name = "copy-files", .args = "PATH...", .help = "Copy files to the clipboard." },
            .{ .name = "cut-files", .args = "PATH...", .help = "Cut files to the clipboard." },
        },
    },
    .{ .name = "edit", .summary = "Control the interactive desktop edit mode.", .commands = &.{
        .{ .name = "state", .help = "Print the edit mode state." },
        .{ .name = "open", .help = "Enter the edit mode." },
        .{ .name = "enter", .help = "Enter the edit mode." },
        .{ .name = "close", .help = "Leave the edit mode and keep the changes." },
        .{ .name = "exit", .help = "Leave the edit mode and keep the changes." },
        .{ .name = "cancel", .help = "Leave the edit mode and discard the changes." },
        .{ .name = "toggle", .help = "Enter or leave the edit mode." },
        .{ .name = "undo", .help = "Undo the last change." },
        .{ .name = "redo", .help = "Do the last undone change again." },
        .{ .name = "reset", .help = "Discard the changes of this edit session." },
        .{
            .name = "popover",
            .args = "NAME",
            .help = "Open a page: none, widgets, appearance, bar, dock, arrange, all, inspect.",
        },
        .{
            .name = "set",
            .args = "SECTION.KEY VALUE",
            .help = "Change a key with undo; no file write.",
        },
        .{ .name = "grid", .args = "on|off|STEP", .help = "Set the snap grid of the edit mode." },
        .{ .name = "section", .args = "NAME", .help = "Open the page of all keys at a section." },
        .{
            .name = "select",
            .args = "none|all|bar|dock|widget N...|island N...|plugin N...",
            .help = "Select items of the desktop.",
        },
        .{
            .name = "island",
            .args = "add ZONE [X Y]|remove N|place N X Y [H]|zone N ZONE|" ++
                "slot N KIND [ARG]|accent N on|off",
            .help = "Edit the islands of the bar. ZONE: float, left, center, right.",
        },
        .{
            .name = "widget",
            .args = "place N X Y [W H]",
            .help = "Move or size a desktop widget.",
        },
        .{
            .name = "align",
            .args = "left|center|right|top|middle|bottom|distribute-h|distribute-v",
            .help = "Align the selection.",
        },
        .{
            .name = "nudge",
            .args = "DX DY",
            .help = "Move the selection by a distance in pixels.",
        },
        .{ .name = "remove", .help = "Remove the selected widgets and islands." },
    } },
    .{
        .name = "desktop",
        .args = "[state|rescan|size S|sort S|...]",
        .strict = false,
        .summary = "Control the desktop icons.",
        .commands = &.{
            .{ .name = "state", .help = "Print the desktop state." },
            .{ .name = "list", .help = "Print the desktop items." },
            .{ .name = "rescan", .help = "Read the desktop folder again." },
            .{ .name = "refresh", .help = "Read the desktop folder again." },
            .{
                .name = "size",
                .args = "SIZE",
                .help = "Set the icon size.",
                .values = &.{ "large", "medium", "small" },
            },
            .{
                .name = "sort",
                .args = "KEY",
                .help = "Sort the icons.",
                .values = &.{ "name", "mtime", "size" },
            },
            .{ .name = "toggle-icons", .help = "Show or hide the desktop icons." },
            .{ .name = "select", .args = "NAME", .help = "Select an item." },
            .{ .name = "clear-selection", .help = "Clear the selection." },
            .{ .name = "new-folder", .args = "NAME", .help = "Make a folder." },
            .{ .name = "new-file", .args = "NAME", .help = "Make a file." },
            .{ .name = "rename", .args = "OLD NEW", .help = "Rename an item." },
            .{ .name = "delete", .args = "NAME", .help = "Delete an item." },
            .{ .name = "trash", .args = "NAME", .help = "Move an item to the trash." },
            .{ .name = "copy", .args = "NAME", .help = "Copy an item." },
            .{ .name = "cut", .args = "NAME", .help = "Cut an item." },
            .{ .name = "paste", .help = "Paste the copied items." },
            .{ .name = "duplicate", .args = "NAME", .help = "Duplicate an item." },
            .{ .name = "clean-up", .help = "Arrange the icons on the grid." },
        },
    },
    .{
        .name = "wallpaper",
        .args = "PATH",
        .strict = false,
        .summary = "Show or change the wallpaper (600 ms cross-fade).",
        .commands = &.{
            .{ .name = "state", .help = "Print the wallpaper path." },
            .{ .name = "next", .help = "Show the next wallpaper of the folder." },
            .{ .name = "clear", .help = "Remove the wallpaper." },
            .{ .name = "set", .args = "PATH", .help = "Show the image at PATH." },
        },
    },
    .{
        .name = "lock",
        .args = "[--wait]",
        .strict = false,
        .summary = "Lock the session. --wait: answer when locked.",
        .commands = &.{
            .{ .name = "status", .help = "Print the lock and idle state." },
            .{ .name = "--wait", .help = "Lock and answer when the lock is on screen." },
        },
    },
    .{
        .name = "minimize",
        .args = "[ADDRESS]",
        .strict = false,
        .summary = "Minimize the active or given window (Genie effect).",
        .commands = &.{
            .{ .name = "state", .help = "Print the Genie state." },
        },
    },
    .{
        .name = "restore",
        .args = "ADDRESS",
        .strict = false,
        .summary = "Restore a minimized window.",
    },
    .{
        .name = "tiling",
        .summary = "Set the layout mode. Without a command: toggle float.",
        .commands = &.{
            .{ .name = "state", .help = "Print the layout mode." },
            .{ .name = "tile", .help = "Use the tile layout." },
            .{ .name = "scroll", .help = "Use the scroll layout." },
            .{ .name = "float", .help = "Use the float layout." },
        },
    },
    // Services.
    .{
        .name = "notify",
        .args = "SUMMARY[|BODY[|APP]]",
        .strict = false,
        .summary = "Send a notification and print its id.",
    },
    .{ .name = "notifications", .summary = "Control the notifications.", .commands = &.{
        .{ .name = "state", .help = "Print the count, the toasts and the DND state." },
        .{ .name = "list", .help = "Print the notifications (id, app, summary)." },
        .{ .name = "send", .args = "SUMMARY[|BODY[|APP]]", .help = "Send a notification." },
        .{ .name = "dismiss", .args = "ID", .help = "Dismiss a notification." },
        .{ .name = "clear", .help = "Dismiss all notifications." },
        .{
            .name = "dnd",
            .args = "[on|off|toggle]",
            .help = "Set do-not-disturb.",
            .values = on_off,
        },
    } },
    .{
        .name = "volume",
        .aliases = &.{"audio"},
        .summary = "Control the audio volume.",
        .commands = &.{
            .{ .name = "state", .help = "Print the volume and the devices." },
            .{ .name = "up", .help = "Increase the volume by 5 %." },
            .{ .name = "down", .help = "Decrease the volume by 5 %." },
            .{ .name = "mute", .help = "Mute or unmute the output." },
            .{ .name = "mic-mute", .help = "Mute or unmute the microphone." },
            .{ .name = "volume", .args = "PERCENT", .help = "Set the volume (0..150)." },
        },
    },
    .{ .name = "media", .summary = "Control the media player (MPRIS).", .commands = &.{
        .{ .name = "state", .help = "Print the player and the title." },
        .{ .name = "play-pause", .help = "Play or pause." },
        .{ .name = "next", .help = "Go to the next track." },
        .{ .name = "prev", .help = "Go to the previous track." },
        .{ .name = "previous", .help = "Go to the previous track." },
    } },
    .{ .name = "net", .summary = "Control the network.", .commands = &.{
        .{ .name = "state", .help = "Print the Wi-Fi and the connection." },
        .{
            .name = "wifi",
            .args = "[on|off|toggle]",
            .help = "Turn Wi-Fi on or off.",
            .values = on_off,
        },
        .{ .name = "rescan", .help = "Scan for access points." },
        .{ .name = "disconnect", .help = "Disconnect the active connection." },
    } },
    .{ .name = "bluetooth", .summary = "Control Bluetooth (rfkill).", .commands = &.{
        .{ .name = "state", .help = "Print the adapter and the block state." },
        .{ .name = "on", .help = "Unblock Bluetooth." },
        .{ .name = "off", .help = "Block Bluetooth." },
        .{ .name = "toggle", .help = "Block or unblock Bluetooth." },
    } },
    .{ .name = "brightness", .summary = "Control the display backlight.", .commands = &.{
        .{ .name = "state", .help = "Print the backlight device and value." },
        .{
            .name = "set",
            .args = "PERCENT",
            .help = "Set the brightness (1..100) and show the OSD.",
        },
        .{ .name = "up", .args = "[STEP]", .help = "Increase the brightness (default 5 %)." },
        .{ .name = "down", .args = "[STEP]", .help = "Decrease the brightness (default 5 %)." },
    } },
    .{
        .name = "focus",
        .strict = false,
        .summary = "Control the focus switches ([hyprland] in shell.toml).",
        .commands = &.{
            .{ .name = "state", .help = "Print the focus switches." },
            .{
                .name = "cursor-follows",
                .args = "[on|off|toggle]",
                .help = "Move the pointer to a newly focused window.",
                .values = on_off,
            },
            .{
                .name = "follows-cursor",
                .args = "[on|off|toggle]",
                .help = "Focus the window under the pointer.",
                .values = on_off,
            },
            .{ .name = "delay", .args = "MS", .help = "Set the focus delay (only 0 is valid)." },
        },
    },
    .{ .name = "tray", .summary = "Print the tray items.", .commands = &.{
        .{ .name = "state", .help = "Print the tray items." },
    } },
    .{ .name = "power", .summary = "Run a session action with the power animation.", .commands = &.{
        .{ .name = "state", .help = "Print the power animation state." },
        .{ .name = "cancel", .help = "Stop the running action." },
        .{ .name = "poweroff", .args = "[--dry-run]", .help = "Turn the computer off." },
        .{ .name = "reboot", .args = "[--dry-run]", .help = "Restart the computer." },
        .{ .name = "logout", .args = "[--dry-run]", .help = "End the session." },
        .{ .name = "sleep", .args = "[--dry-run]", .help = "Suspend the computer." },
    } },
    .{ .name = "idle", .summary = "Control the idle timeouts (lock, screen off).", .commands = &.{
        .{ .name = "state", .help = "Print the timeouts and the inhibit state." },
        .{
            .name = "inhibit",
            .args = "[on|off|toggle]",
            .help = "Stop or start the idle timeouts.",
            .values = on_off,
        },
        .{ .name = "lock-after", .args = "MINUTES", .help = "Lock after MINUTES idle (0: never)." },
        .{
            .name = "screen-off-after",
            .args = "MINUTES",
            .help = "Turn the outputs off after the lock (0: never).",
        },
        .{
            .name = "lock-wallpaper",
            .args = "blur|sharp",
            .help = "Idle lock screen wallpaper: light blur or full resolution.",
        },
    } },
    .{ .name = "ime", .summary = "Control the input method panel (kimpanel).", .commands = &.{
        .{ .name = "state", .help = "Print the input method state." },
        .{ .name = "hide", .help = "Hide the candidate panel." },
        .{ .name = "toggle", .help = "Expand or collapse the candidate grid." },
        .{ .name = "toggle-grid", .help = "Expand or collapse the candidate grid." },
        .{
            .name = "overlay",
            .args = "[state|on|off|auto]",
            .help = "Check prerequisites or enable/disable the candidate overlay.",
        },
        .{
            .name = "indicator",
            .args = "[state|show|hide|apply]",
            .help = "Read, show or hide the switch indicator, or apply the app rule.",
        },
        .{ .name = "slim", .args = "[--restart]", .help = "Write the slim fcitx5 configuration." },
    } },
    .{ .name = "theme", .summary = "Control the theme and the palette.", .commands = &.{
        .{ .name = "state", .help = "Print the theme mode, the accent and the palette." },
        .{ .name = "mode", .args = "MODE", .help = "Set the theme mode.", .values = &theme_modes },
        .{
            .name = "accent",
            .args = "ACCENT",
            .help = "Set the accent preset.",
            .values = &accents,
        },
        .{ .name = "palette", .help = "Print the wallpaper palette." },
    } },
    .{
        .name = "appearance",
        .summary = "Read and change the [appearance] keys of shell.toml.",
        .commands = &.{
            .{ .name = "state", .help = "Print every appearance key." },
            .{ .name = "get", .args = "KEY", .help = "Print one appearance key." },
            .{ .name = "set", .args = "KEY VALUE", .help = "Change one appearance key live." },
        },
    },
    .{ .name = "iconset", .summary = "Manage the desktop icon sets.", .commands = &.{
        .{ .name = "list", .help = "Print the icon sets and the active set." },
        .{ .name = "add", .args = "NAME [SOURCE]", .help = "Add an icon set." },
        .{ .name = "remove", .args = "NAME", .help = "Remove an icon set." },
        .{ .name = "use", .args = "NAME|none", .help = "Use an icon set." },
    } },
    .{ .name = "plugins", .summary = "Manage the plugins.", .commands = &.{
        .{ .name = "list", .help = "Print the plugins." },
        .{ .name = "reload", .help = "Read the plugin folder again." },
        .{ .name = "enable", .args = "ID", .help = "Enable a plugin." },
        .{ .name = "disable", .args = "ID", .help = "Disable a plugin." },
        .{ .name = "scaffold", .args = "ID KIND", .help = "Make a new plugin from a template." },
        .{ .name = "install", .args = "URL", .help = "Install a plugin from a git URL or OWNER/REPO (GitHub)." },
        .{ .name = "remove", .args = "ID", .help = "Delete a plugin from the user plugin folder." },
        .{ .name = "move", .args = "ID X Y", .help = "Move a plugin widget." },
        .{ .name = "resize", .args = "ID W H", .help = "Resize a plugin widget." },
        .{ .name = "zone", .args = "ID ZONE", .help = "Move a bar plugin to a zone." },
        .{ .name = "trigger", .args = "ID ACTION", .help = "Run a plugin action." },
        .{ .name = "options", .args = "ID", .help = "Print the options of a plugin." },
        .{ .name = "option", .args = "ID KEY VALUE", .help = "Set a plugin option." },
    } },
    .{ .name = "screenshot", .summary = "Take a screenshot (file and clipboard).", .commands = &.{
        .{ .name = "full", .help = "Capture the focused output." },
        .{ .name = "region", .help = "Capture a region to a file and the clipboard." },
        .{ .name = "clip", .help = "Capture a region to the clipboard." },
    } },
    .{
        .name = "sysmon",
        .aliases = &.{"resources"},
        .summary = "Print the system monitor values.",
        .commands = &.{
            .{ .name = "state", .help = "Print CPU, memory, GPU, disk and network values." },
        },
    },
    .{ .name = "weather", .summary = "Read the weather of the center popup.", .commands = &.{
        .{ .name = "state", .help = "Print the current weather." },
        .{ .name = "refresh", .help = "Ask for new weather data." },
    } },
    .{ .name = "calendar", .summary = "Print a month of the calendar.", .commands = &.{
        .{ .name = "month", .args = "[YYYY-MM]", .help = "Print a month (default: this month)." },
    } },
    .{ .name = "taskmgr", .summary = "Control the task manager window.", .commands = &.{
        .{ .name = "state", .help = "Print if the task manager is installed." },
        .{ .name = "open", .help = "Open the task manager, or raise its window." },
        .{ .name = "set", .args = "KEY VALUE", .help = "Set a key of taskmgr.toml (open window)." },
    } },
    .{
        .name = "island",
        .summary = "Show the progress of a long task beside the Dock. Without a command: list.",
        .commands = &.{
            .{
                .name = "push",
                .args = "--id ID --label TEXT [--progress 0..1] [--icon NAME]",
                .help = "Add or update an item. The last push is shown.",
            },
            .{
                .name = "done",
                .args = "--id ID [--status N]",
                .help = "Finish an item (N: exit code, 0 is success).",
            },
            .{ .name = "list", .help = "Print the items." },
            .{ .name = "clear", .args = "[--id ID]", .help = "Remove one item or all items." },
        },
    },
    .{ .name = "settings", .summary = "Control the settings program.", .commands = &.{
        .{
            .name = "open",
            .args = "[PAGE]",
            .help = "Start the settings program.",
            .values = &settings_pages,
        },
        .{
            .name = "page",
            .args = "PAGE",
            .help = "Show a page of the open settings window.",
            .values = &settings_pages,
        },
        .{ .name = "state", .help = "Print the state of the settings window." },
        .{ .name = "close", .help = "Close the settings window." },
        .{ .name = "pages", .help = "Print the page names." },
    } },
    .{ .name = "rules", .summary = "Edit the window rules (window-rules.toml).", .commands = &.{
        .{ .name = "list", .help = "Print the rules as TOML (index = order)." },
        .{ .name = "describe", .help = "Print the rule fields, types and choices." },
        .{ .name = "add", .args = "FIELD=VALUE...", .help = "Add a rule and apply it live." },
        .{ .name = "set", .args = "INDEX FIELD=VALUE...", .help = "Change fields of a rule." },
        .{ .name = "remove", .args = "INDEX", .help = "Remove a rule." },
    } },
    .{ .name = "binds", .summary = "Edit the Hyprland key binds (binds.lua).", .commands = &.{
        .{ .name = "list", .help = "Print COMBO, action, source and state of each bind." },
        .{ .name = "describe", .help = "Print the columns and the syntax." },
        .{ .name = "set", .args = "COMBO = ACTION", .help = "Add or change a bind live." },
        .{ .name = "remove", .args = "COMBO", .help = "Remove a bind (a base bind: unbind it)." },
        .{ .name = "toggle", .args = "COMBO", .help = "Disable or enable a bind." },
    } },
    .{ .name = "center-config", .summary = "Edit calico-center/config.toml.", .commands = &.{
        .{ .name = "list", .help = "Print the settings as TOML." },
        .{ .name = "describe", .help = "Print the keys and their types." },
        .{ .name = "set", .args = "SECTION.KEY VALUE", .help = "Change one key." },
    } },
    .{ .name = "apps", .summary = "Edit the launcher apps (launcher.toml).", .commands = &.{
        .{ .name = "list", .help = "Print launcher.toml." },
        .{ .name = "hide", .args = "APP_ID", .help = "Hide an app." },
        .{ .name = "show", .args = "APP_ID", .help = "Show a hidden app." },
        .{ .name = "tag", .args = "APP_ID [TAG]", .help = "Set the category tag." },
        .{ .name = "icon", .args = "APP_ID [PATH]", .help = "Set a custom icon." },
        .{ .name = "folder", .args = "NAME", .help = "Make a folder." },
        .{ .name = "rename-folder", .args = "INDEX NAME", .help = "Rename a folder." },
        .{ .name = "remove-folder", .args = "INDEX", .help = "Remove a folder." },
        .{ .name = "move", .args = "APP_ID [FOLDER_ID]", .help = "Move an app to a folder." },
    } },
    .{ .name = "icons", .summary = "Move desktop icons.", .commands = &.{
        .{ .name = "move", .args = "NAME COL ROW", .help = "Put an icon in a grid cell." },
    } },
};

pub fn find(name: []const u8) ?*const Namespace {
    for (&namespaces) |*ns| {
        if (std.mem.eql(u8, ns.name, name)) return ns;
        for (ns.aliases) |alias| if (std.mem.eql(u8, alias, name)) return ns;
    }
    return null;
}

pub fn findCommand(ns: *const Namespace, name: []const u8) ?*const Command {
    for (ns.commands) |*c| if (std.mem.eql(u8, c.name, name)) return c;
    return null;
}

/// The first word of rest when a strict namespace does not accept it.
pub fn badWord(ns: *const Namespace, rest: []const u8) ?[]const u8 {
    if (!ns.strict) return null;
    var it = std.mem.tokenizeScalar(u8, rest, ' ');
    const first = it.next() orelse return null;
    // A number is an argument (for example "notifications 5" dismisses item 5).
    if (std.fmt.parseInt(i64, first, 10)) |_| return null else |_| {}
    return if (findCommand(ns, first) == null) first else null;
}

/// The edit distance of two short words (insert, delete, change).
pub fn distance(a: []const u8, b: []const u8) usize {
    if (a.len > 63 or b.len > 63) return 64;
    var row: [64]usize = undefined;
    for (0..b.len + 1) |j| row[j] = j;
    for (a, 0..) |ca, i| {
        var diag = row[0];
        row[0] = i + 1;
        for (b, 0..) |cb, j| {
            const up = row[j + 1];
            const change = diag + @intFromBool(ca != cb);
            row[j + 1] = @min(@min(up + 1, row[j] + 1), change);
            diag = up;
        }
    }
    return row[b.len];
}

const Best = struct {
    name: ?[]const u8 = null,
    score: usize = 3,

    fn offer(best: *Best, word: []const u8, name: []const u8) void {
        const prefix = word.len >= 2 and std.mem.startsWith(u8, name, word);
        const score = if (prefix) 1 else distance(word, name);
        if (score < best.score and score < word.len) {
            best.score = score;
            best.name = name;
        }
    }
};

/// The namespace name nearest to word ("did you mean"), or null.
pub fn suggestNamespace(word: []const u8) ?[]const u8 {
    var best: Best = .{};
    for (&namespaces) |*ns| {
        best.offer(word, ns.name);
        for (ns.aliases) |alias| best.offer(word, alias);
    }
    return best.name;
}

/// The command name of ns nearest to word, or null.
pub fn suggestCommand(ns: *const Namespace, word: []const u8) ?[]const u8 {
    var best: Best = .{};
    for (ns.commands) |c| best.offer(word, c.name);
    return best.name;
}

/// "state, show, hide" for the error messages.
pub fn writeValid(w: *std.Io.Writer, ns: *const Namespace) !void {
    for (ns.commands, 0..) |c, i| try w.print("{s}{s}", .{ if (i > 0) ", " else "", c.name });
    if (ns.args.len > 0) try w.print("{s}{s}", .{ if (ns.commands.len > 0) ", " else "", ns.args });
}

/// The error text for a word that the namespace does not accept.
pub fn writeBadWord(
    w: *std.Io.Writer,
    prog: []const u8,
    ns: *const Namespace,
    word: []const u8,
) !void {
    try w.print("error: unknown {s} command \"{s}\".", .{ ns.name, word });
    if (suggestCommand(ns, word)) |s| try w.print(" Did you mean \"{s}\"?", .{s});
    try w.writeAll(" Valid: ");
    try writeValid(w, ns);
    try w.print(".\nusage: {s} help {s}\n", .{ prog, ns.name });
}

/// The error text for an unknown namespace.
pub fn writeBadNamespace(w: *std.Io.Writer, prog: []const u8, word: []const u8) !void {
    try w.print("error: unknown command \"{s}\".", .{word});
    if (suggestNamespace(word)) |s| try w.print(" Did you mean \"{s}\"?", .{s});
    try w.print("\nusage: {s} help\n", .{prog});
}

// --- Help -----------------------------------------------------------------

pub fn writeHelp(w: *std.Io.Writer, prog: []const u8) !void {
    try w.print(
        \\usage: {0s} [--json] [--socket PATH] NAMESPACE [COMMAND [ARGS...]]
        \\       {0s} help [NAMESPACE]
        \\       {0s} completions bash|zsh|fish
        \\
        \\options:
        \\  -j, --json      Print the reply as JSON (errors stay plain text).
        \\  --socket PATH   Use this control socket
        \\                  (default: $XDG_RUNTIME_DIR/calico-shell.sock).
        \\  -h, --help      Print this help and exit.
        \\  -V, --version   Print version information and exit.
        \\
        \\exit codes: 0 ok, 1 error, 2 usage error.
        \\
        \\namespaces:
        \\
    , .{prog});
    for (&namespaces) |*ns| try w.print("  {s:<15} {s}\n", .{ ns.name, ns.summary });
    try w.print("\nRun \"{s} help NAMESPACE\" to see the commands of a namespace.\n", .{prog});
}

pub fn writeNamespaceHelp(w: *std.Io.Writer, prog: []const u8, ns: *const Namespace) !void {
    const cmd_word = if (ns.commands.len > 0) " [COMMAND]" else "";
    try w.print("usage: {s} {s}{s}", .{ prog, ns.name, cmd_word });
    if (ns.args.len > 0) try w.print("\n       {s} {s} {s}", .{ prog, ns.name, ns.args });
    try w.print("\n{s}\n", .{ns.summary});
    if (ns.aliases.len > 0) {
        try w.writeAll("aliases:");
        for (ns.aliases) |alias| try w.print(" {s}", .{alias});
        try w.writeAll("\n");
    }
    if (ns.commands.len == 0) return;
    try w.writeAll("\ncommands:\n");
    for (ns.commands) |c| {
        var head_buf: [64]u8 = undefined;
        const sep = if (c.args.len > 0) " " else "";
        const head = std.fmt.bufPrint(&head_buf, "{s}{s}{s}", .{ c.name, sep, c.args }) catch
            c.name;
        try w.print("  {s:<26} {s}", .{ head, c.help });
        if (c.values.len > 0) {
            try w.writeAll(" Values:");
            for (c.values) |v| try w.print(" {s}", .{v});
            try w.writeAll(".");
        }
        try w.writeAll("\n");
    }
}

// --- Completions ----------------------------------------------------------

pub const Shell = enum { bash, zsh, fish };

fn writeWords(w: *std.Io.Writer, words: []const []const u8) !void {
    for (words, 0..) |word, i| try w.print("{s}{s}", .{ if (i > 0) " " else "", word });
}

fn writeNames(w: *std.Io.Writer, ns: *const Namespace) !void {
    for (ns.commands, 0..) |c, i| try w.print("{s}{s}", .{ if (i > 0) " " else "", c.name });
}

fn writeAllNamespaces(w: *std.Io.Writer, aliases: bool) !void {
    for (&namespaces, 0..) |*ns, i| {
        try w.print("{s}{s}", .{ if (i > 0) " " else "", ns.name });
        if (aliases) for (ns.aliases) |alias| try w.print(" {s}", .{alias});
    }
}

/// The reply of the "list" command: every name and alias on one line.
pub fn writeNamespaceList(w: *std.Io.Writer) !void {
    try writeAllNamespaces(w, true);
    try w.writeAll("\n");
}

/// A case pattern with the name and the aliases: "volume"|"audio".
fn writePattern(w: *std.Io.Writer, ns: *const Namespace, suffix: []const u8) !void {
    try w.print("\"{s}{s}\"", .{ ns.name, suffix });
    for (ns.aliases) |alias| try w.print("|\"{s}{s}\"", .{ alias, suffix });
}

/// The bash and zsh scripts share the case tree; only the list syntax differs.
fn writeCases(w: *std.Io.Writer, sh: Shell, prog: []const u8) !void {
    const open = if (sh == .bash) "list=\"" else "list=(";
    const close = if (sh == .bash) "\"" else ")";
    try w.print("    case $n in\n    0) {s}help completions -j --json --socket ", .{open});
    try writeAllNamespaces(w, true);
    try w.print("{s} ;;\n    1) case $w1 in\n        help) {s}", .{ close, open });
    try writeAllNamespaces(w, false);
    try w.print("{s} ;;\n        completions) {s}bash zsh fish{s} ;;\n", .{ close, open, close });
    for (&namespaces) |*ns| {
        if (ns.commands.len == 0) continue;
        try w.writeAll("        ");
        try writePattern(w, ns, "");
        try w.print(") {s}", .{open});
        try writeNames(w, ns);
        try w.print("{s} ;;\n", .{close});
    }
    try w.writeAll("        esac ;;\n    2) case \"$w1 $w2\" in\n");
    for (&namespaces) |*ns| for (ns.commands) |c| {
        if (c.values.len == 0 and c.dynamic.len == 0) continue;
        var sfx_buf: [64]u8 = undefined;
        const sfx = std.fmt.bufPrint(&sfx_buf, " {s}", .{c.name}) catch continue;
        try w.writeAll("        ");
        try writePattern(w, ns, sfx);
        if (c.dynamic.len > 0 and sh == .bash) {
            try w.print(") list=$({s} {s} 2>/dev/null) ;;\n", .{ prog, c.dynamic });
        } else if (c.dynamic.len > 0) {
            try w.print(") list=(${{(f)\"$({s} {s} 2>/dev/null)\"}}) ;;\n", .{ prog, c.dynamic });
        } else {
            try w.print(") {s}", .{open});
            try writeWords(w, c.values);
            try w.print("{s} ;;\n", .{close});
        }
    };
    try w.writeAll("        esac ;;\n    esac\n");
}

fn writeFuncName(w: *std.Io.Writer, prog: []const u8) !void {
    try w.writeAll("_");
    for (prog) |ch| try w.writeByte(if (std.ascii.isAlphanumeric(ch)) ch else '_');
}

pub fn writeCompletions(w: *std.Io.Writer, sh: Shell, prog: []const u8) !void {
    switch (sh) {
        .bash => {
            try w.print("# bash completion for {0s}. ", .{prog});
            try w.print("Load it: source <({0s} completions bash)\n", .{prog});
            try writeFuncName(w, prog);
            try w.writeAll(
                \\() {
                \\    local cur=${COMP_WORDS[COMP_CWORD]} prev=${COMP_WORDS[COMP_CWORD-1]}
                \\    local -a words=()
                \\    local i list=""
                \\    if [[ $prev == --socket ]]; then
                \\        COMPREPLY=($(compgen -f -- "$cur")); return
                \\    fi
                \\    for ((i = 1; i < COMP_CWORD; i++)); do
                \\        case ${COMP_WORDS[i]} in
                \\        -j|--json) ;;
                \\        --socket) ((i++)) ;;
                \\        *) words+=("${COMP_WORDS[i]}") ;;
                \\        esac
                \\    done
                \\    local n=${#words[@]} w1=${words[0]} w2=${words[1]}
                \\
            );
            try writeCases(w, .bash, prog);
            try w.writeAll("    COMPREPLY=($(compgen -W \"$list\" -- \"$cur\"))\n}\ncomplete -F ");
            try writeFuncName(w, prog);
            try w.print(" {s}\n", .{prog});
        },
        .zsh => {
            try w.print("#compdef {0s}\n", .{prog});
            try w.print("# zsh completion for {0s}. ", .{prog});
            try w.print("Load it: source <({0s} completions zsh)\n", .{prog});
            try writeFuncName(w, prog);
            try w.writeAll(
                \\() {
                \\    local -a rest list
                \\    local i
                \\    if [[ ${words[CURRENT-1]} == --socket ]]; then _files; return; fi
                \\    for ((i = 2; i < CURRENT; i++)); do
                \\        case ${words[i]} in
                \\        -j|--json) ;;
                \\        --socket) ((i++)) ;;
                \\        *) rest+=("${words[i]}") ;;
                \\        esac
                \\    done
                \\    local n=${#rest} w1=${rest[1]} w2=${rest[2]}
                \\
            );
            try writeCases(w, .zsh, prog);
            try w.writeAll("    compadd -a list\n}\ncompdef ");
            try writeFuncName(w, prog);
            try w.print(" {s}\n", .{prog});
        },
        .fish => try writeFish(w, prog),
    }
}

fn writeFish(w: *std.Io.Writer, prog: []const u8) !void {
    try w.print(
        \\# fish completion for {0s}. Load it: {0s} completions fish | source
        \\complete -c {0s} -f
        \\complete -c {0s} -s j -l json -d 'Print the reply as JSON'
        \\complete -c {0s} -l socket -r -F -d 'Use this control socket'
        \\complete -c {0s} -n __fish_use_subcommand -a help -d 'Print the help'
        \\complete -c {0s} -n __fish_use_subcommand -a completions -d 'Print a completion script'
        \\complete -c {0s} -n '__fish_seen_subcommand_from completions' -a 'bash zsh fish'
        \\complete -c {0s} -n '__fish_seen_subcommand_from help' -a '
    , .{prog});
    try writeAllNamespaces(w, false);
    try w.writeAll("'\n");
    for (&namespaces) |*ns| {
        try w.print("complete -c {s} -n __fish_use_subcommand -a {s} -d '{s}'\n", .{
            prog, ns.name, ns.summary,
        });
        for (ns.commands) |c| {
            try w.print("complete -c {s} -n '__fish_seen_subcommand_from {s}", .{ prog, ns.name });
            for (ns.aliases) |alias| try w.print(" {s}", .{alias});
            try w.writeAll("; and not __fish_seen_subcommand_from");
            for (ns.commands) |other| try w.print(" {s}", .{other.name});
            try w.print("' -a {s} -d '{s}'\n", .{ c.name, c.help });
            if (c.values.len == 0 and c.dynamic.len == 0) continue;
            try w.print("complete -c {s} -n '__fish_seen_subcommand_from {s}; and ", .{
                prog, ns.name,
            });
            try w.print("__fish_seen_subcommand_from {s}' -a ", .{c.name});
            if (c.dynamic.len > 0) {
                try w.print("'({s} {s} 2>/dev/null)'\n", .{ prog, c.dynamic });
            } else {
                try w.writeAll("'");
                try writeWords(w, c.values);
                try w.writeAll("'\n");
            }
        }
    }
}

test "every name is unique and the help texts fit the scripts" {
    for (&namespaces, 0..) |*a, i| {
        for (namespaces[i + 1 ..]) |*b| try std.testing.expect(!std.mem.eql(u8, a.name, b.name));
        try std.testing.expect(std.mem.indexOfScalar(u8, a.summary, '\'') == null);
        for (a.commands, 0..) |c, j| {
            for (a.commands[j + 1 ..]) |d| try std.testing.expect(!std.mem.eql(u8, c.name, d.name));
            try std.testing.expect(std.mem.indexOfScalar(u8, c.help, '\'') == null);
        }
        for (a.aliases) |alias| try std.testing.expect(find(alias) == a);
    }
}

test "find, badWord and suggestions" {
    try std.testing.expectEqualStrings("volume", find("audio").?.name);
    try std.testing.expect(find("nope") == null);
    const bar = find("bar").?;
    try std.testing.expect(badWord(bar, "") == null);
    try std.testing.expect(badWord(bar, "position top") == null);
    try std.testing.expectEqualStrings("shw", badWord(bar, "shw").?);
    try std.testing.expect(badWord(find("wallpaper").?, "/tmp/a.png") == null);
    try std.testing.expectEqualStrings("show", suggestCommand(bar, "shw").?);
    try std.testing.expectEqualStrings("brightness", suggestNamespace("brightnes").?);
    try std.testing.expectEqualStrings("launcher", suggestNamespace("launch").?);
    try std.testing.expect(suggestNamespace("xyzzyq") == null);
    try std.testing.expectEqual(@as(usize, 3), distance("kitten", "sitting"));
}

test "error texts name the valid commands" {
    var buf: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try writeBadWord(&w, "calicoctl", find("net").?, "wfi");
    try std.testing.expectEqualStrings(
        "error: unknown net command \"wfi\". Did you mean \"wifi\"? " ++
            "Valid: state, wifi, rescan, disconnect.\nusage: calicoctl help net\n",
        w.buffered(),
    );
}

test "completion scripts contain every namespace" {
    var buf: [96 * 1024]u8 = undefined;
    inline for (.{ Shell.bash, Shell.zsh, Shell.fish }) |sh| {
        var w: std.Io.Writer = .fixed(&buf);
        try writeCompletions(&w, sh, "calicoctl");
        const out = w.buffered();
        for (&namespaces) |*ns| try std.testing.expect(std.mem.indexOf(u8, out, ns.name) != null);
        try std.testing.expect(std.mem.indexOf(u8, out, "config keys") != null);
        try std.testing.expect(std.mem.indexOf(u8, out, "top bottom left right") != null);
    }
    var w: std.Io.Writer = .fixed(&buf);
    try writeCompletions(&w, .bash, "calico-shell");
    const out = w.buffered();
    try std.testing.expect(std.mem.indexOf(
        u8,
        out,
        "complete -F _calico_shell calico-shell",
    ) != null);
}

test "help lists the commands of a namespace" {
    var buf: [8192]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try writeNamespaceHelp(&w, "calicoctl", find("bar").?);
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), "position POSITION") != null);
    w = .fixed(&buf);
    try writeHelp(&w, "calicoctl");
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), "brightness") != null);
}
