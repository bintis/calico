// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
const std = @import("std");

pub const Gpu = struct {
    card: [16]u8 = undefined,
    card_len: usize = 0,
    slot: [16]u8 = undefined,
    slot_len: usize = 0,
    id: [16]u8 = undefined,
    id_len: usize = 0,
    driver: [16]u8 = undefined,
    driver_len: usize = 0,

    pub fn name(g: *const Gpu) []const u8 {
        return g.card[0..g.card_len];
    }

    pub fn label(g: *const Gpu, buffer: []u8) []const u8 {
        return std.fmt.bufPrint(buffer, "{s} · {s} · {s}", .{
            g.card[0..g.card_len], g.slot[0..g.slot_len], g.id[0..g.id_len],
        }) catch g.name();
    }
};

fn copy(dst: []u8, len: *usize, src: []const u8) void {
    len.* = @min(dst.len, src.len);
    @memcpy(dst[0..len.*], src[0..len.*]);
}

pub fn parseUevent(card: []const u8, uevent: []const u8) ?Gpu {
    var g: Gpu = .{};
    copy(&g.card, &g.card_len, card);
    var lines = std.mem.splitScalar(u8, uevent, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "DRIVER=")) copy(&g.driver, &g.driver_len, line[7..]);
        if (std.mem.startsWith(u8, line, "PCI_ID=")) copy(&g.id, &g.id_len, line[7..]);
        if (std.mem.startsWith(u8, line, "PCI_SLOT_NAME=")) {
            const slot = line[14..];
            copy(&g.slot, &g.slot_len, if (std.mem.indexOfScalar(u8, slot, ':')) |i| slot[i + 1 ..] else slot);
        }
    }
    if (g.driver_len == 0) return null;
    return g;
}

pub fn isCardName(name: []const u8) bool {
    if (!std.mem.startsWith(u8, name, "card") or name.len == 4) return false;
    for (name[4..]) |ch| if (!std.ascii.isDigit(ch)) return false;
    return true;
}

pub fn parseHostname(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " \n");
}

test "uevent of a DRM card" {
    const g = parseUevent("card1", "DRIVER=amdgpu\nPCI_CLASS=30000\nPCI_ID=1002:7550\nPCI_SLOT_NAME=0000:03:00.0\n").?;
    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("card1 · 03:00.0 · 1002:7550", g.label(&buffer));
    try std.testing.expect(isCardName("card12"));
    try std.testing.expect(!isCardName("card1-DP-1"));
}
