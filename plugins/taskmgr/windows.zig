// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The processes that own a window. The section "Apps" holds these
//! processes. The scan thread asks the compositor one time for each process
//! list. A compositor without a request for this gives no list; then the
//! desktop entries decide.
const std = @import("std");
const shell = @import("shell");

const env = shell.proc.env;

pub const List = struct {
    pids: [256]u32 = undefined,
    n: usize = 0,
    /// False until the compositor gave a list.
    known: bool = false,

    pub fn has(l: *const List, pid: u32) bool {
        return std.mem.indexOfScalar(u32, l.pids[0..l.n], pid) != null;
    }

    /// Read the "pid" values of a JSON window list. A quote in a window title
    /// has a backslash in JSON. Thus a title cannot look like the key.
    pub fn parse(l: *List, text: []const u8) void {
        const key = "\"pid\":";
        l.n = 0;
        l.known = true;
        var at: usize = 0;
        while (std.mem.indexOfPos(u8, text, at, key)) |i| {
            at = i + key.len;
            while (at < text.len and text[at] == ' ') at += 1;
            const start = at;
            while (at < text.len and std.ascii.isDigit(text[at])) at += 1;
            const pid = std.fmt.parseInt(u32, text[start..at], 10) catch continue;
            if (pid == 0 or l.has(pid)) continue;
            if (l.n == l.pids.len) return;
            l.pids[l.n] = pid;
            l.n += 1;
        }
    }
};

/// The reply of the compositor. Only the scan thread uses it.
var reply: [256 << 10]u8 = undefined;

/// Read the list again. After a failed request the last list stays.
pub fn update(l: *List) void {
    var fba: std.heap.FixedBufferAllocator = .init(&reply);
    const text = request(fba.allocator()) orelse return;
    l.parse(text);
}

fn request(a: std.mem.Allocator) ?[]const u8 {
    const signature = env("HYPRLAND_INSTANCE_SIGNATURE", "");
    if (signature.len > 0) {
        var buf: [256]u8 = undefined;
        const run = env("XDG_RUNTIME_DIR", "/tmp");
        const path = std.fmt.bufPrint(&buf, "{s}/hypr/{s}/.socket.sock", .{
            run, signature,
        }) catch return null;
        const text = shell.sock.request(a, path, .{ "j/clients", "" }) catch return null;
        return if (text.len > 0 and text[0] == '[') text else null;
    }
    const niri = env("NIRI_SOCKET", "");
    if (niri.len == 0) return null;
    const text = shell.jsonl.request(a, niri, "\"Windows\"") catch return null;
    return if (std.mem.startsWith(u8, text, "{\"Ok\"")) text else null;
}

test "the window list gives each process one time" {
    var l: List = .{};
    try std.testing.expect(!l.known);
    l.parse(
        \\[{"title": "a \"pid\": 7", "pid": 120, "x": 1}, {"pid":95},{"pid": 120},{"pid": -1},
        \\{"pid":null}]
    );
    try std.testing.expect(l.known and l.n == 2);
    try std.testing.expect(l.has(120) and l.has(95) and !l.has(7));
    l.parse("[]");
    try std.testing.expect(l.known and l.n == 0);
}
