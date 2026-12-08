// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The picture of a notification in toasts and in the notification list:
//! the image-data pixels of the note, else its icon (app_icon or
//! image-path: icon name, file path), else the icon of its desktop entry.
const std = @import("std");
const theme = @import("../theme.zig");
const ui_mod = @import("../ui/ui.zig");
const notes_mod = @import("../services/notes.zig");
const Shell = @import("../shell.zig").Shell;
const Ui = ui_mod.Ui;
const Rect = ui_mod.Rect;

/// True when the note has something to show.
pub fn has(sh: *Shell, note: *const notes_mod.Note) bool {
    return note.image != null or note.icon.len > 0 or (note.desktop_entry.len > 0 and sh.apps.forClass(note.desktop_entry) != null);
}

pub fn draw(sh: *Shell, ui: *Ui, note: *const notes_mod.Note, r: Rect) void {
    if (note.image) |img| {
        const key = ui.fmt("note-image:{d}", .{note.image_gen});
        if (ui.canvas.atlas.pictureSize(key) == null) {
            ui.canvas.atlas.picture(key, .{
                .format = .rgba8,
                .width = img.width,
                .height = img.height,
                .bytes = img.pixels,
            }) catch {};
        }
        if (ui.canvas.atlas.pictureSize(key) != null) {
            if (ui.canvas.pictureUse(key) != null) ui.picture(key, r, theme.r_s, 1) else ui.retry = true;
            return;
        }
    }
    if (note.icon.len > 0) return sh.icons.draw(ui, note.icon, r, note.app);
    if (note.desktop_entry.len > 0) if (sh.apps.forClass(note.desktop_entry)) |app| {
        return sh.icons.draw(ui, app.icon, r, app.name);
    };
}
