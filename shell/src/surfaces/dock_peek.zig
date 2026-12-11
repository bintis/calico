// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The peek of the islands beside the Dock (island mode). A hidden Dock and
//! its islands come out for a short time when one of these events comes:
//! - a new notification (not in "do not disturb"),
//! - a new song while the player plays.
//! The events are the change flags of the services that the shell already
//! has (Notes, Media). The peek is the temporary reveal of the Genie effect
//! (Dock.revealForGenie): the pointer on the Dock holds it as usual, and the
//! Dock hides again after the peek. A full-screen window on the output stops
//! the peek, so a game or a video stays clean.
const std = @import("std");
const shell_mod = @import("../shell.zig");
const dock_mod = @import("dock.zig");
const bar_dock = @import("bar_dock.zig");

const Shell = shell_mod.Shell;
const Dock = dock_mod.Dock;

/// The time of one peek.
pub const peek_ms: u64 = 3000;

/// The values of the last check. `note`: the next id of the notifications
/// (it starts at 1). `song`: the hash of the song, 0 for no song yet. The
/// song that plays at the start of the shell is not an event.
pub const Seen = struct {
    note: u32 = 1,
    song: u64 = 0,
};

/// True when the new values show an event.
pub fn isEvent(seen: Seen, note: u32, song: u64, dnd: bool, playing: bool) bool {
    if (note != seen.note and !dnd) return true;
    return seen.song != 0 and song != seen.song and playing;
}

/// Read the notifications and the media after a change, and peek each hidden
/// Dock for an event.
pub fn check(sh: *Shell) void {
    if (!bar_dock.active(sh)) return;
    const note = sh.notes.next_id;
    const song = sh.media.songKey();
    for (&sh.outputs) |*o| if (o.used) if (o.dock) |d| {
        const seen = &d.capsule.seen;
        const event = isEvent(seen.*, note, song, sh.notes.dnd, sh.media.playing());
        seen.* = .{ .note = note, .song = song };
        if (event) peek(d);
    };
}

/// Peek each hidden Dock for an event of another service (calicoctl island).
pub fn peekAll(sh: *Shell) void {
    if (!bar_dock.active(sh)) return;
    for (&sh.outputs) |*o| if (o.used) if (o.dock) |d| peek(d);
}

/// Peek a hidden Dock. A full-screen window stops the peek.
fn peek(d: *Dock) void {
    if (d.hidden and !fullscreen(d)) d.revealForGenie(peek_ms);
}

/// True when a full-screen window is on the shown workspace of the output of d.
fn fullscreen(d: *const Dock) bool {
    const snap = d.shell.comp.snapshot;
    const mon = snap.monitor(d.output.nameText()) orelse return false;
    for (snap.clients) |cl| {
        // 1: maximized. 2 and more: full screen (all compositor drivers).
        const shown = cl.workspace.id == mon.activeWorkspace.id;
        if (cl.fullscreen >= 2 and !cl.hidden and shown) return true;
    }
    return false;
}

test "a peek comes for a new notification or a new song only" {
    const seen: Seen = .{ .note = 4, .song = 7 };
    try std.testing.expect(isEvent(.{}, 2, 0, false, false));
    try std.testing.expect(!isEvent(.{}, 1, 8, false, true));
    try std.testing.expect(isEvent(seen, 5, 7, false, false));
    try std.testing.expect(!isEvent(seen, 5, 7, true, false));
    try std.testing.expect(isEvent(seen, 4, 8, false, true));
    try std.testing.expect(!isEvent(seen, 4, 8, false, false));
    try std.testing.expect(!isEvent(seen, 4, 7, false, true));
}
