// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Textual merge edits for INI config files (fcitx5 uses this format).
//!
//! The edits are merges, not rewrites: every line outside the touched keys
//! stays byte-identical, so user comments, key order and unknown sections
//! survive. An empty `section` names the top-level keys before the first
//! section header.
const std = @import("std");

/// The value of one key in one section, or null.
pub fn get(text: []const u8, section: []const u8, key: []const u8) ?[]const u8 {
    var in_section = section.len == 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len > 0 and line[0] == '[') {
            const close = std.mem.indexOfScalar(u8, line, ']') orelse line.len;
            in_section = std.mem.eql(u8, line[1..close], section);
            continue;
        }
        if (!in_section) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        if (!std.mem.eql(u8, std.mem.trim(u8, line[0..eq], " \t"), key)) continue;
        return std.mem.trim(u8, line[eq + 1 ..], " \t");
    }
    return null;
}

fn splitLines(lines: *std.ArrayList([]const u8), a: std.mem.Allocator, text: []const u8) !void {
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (it.peek() == null and line.len == 0) break; // artifact of the trailing newline
        try lines.append(a, line);
    }
}

fn emitLines(out: *std.ArrayList(u8), a: std.mem.Allocator, lines: []const []const u8) !void {
    for (lines) |line| {
        try out.appendSlice(a, line);
        try out.append(a, '\n');
    }
}

fn isHeader(line: []const u8) bool {
    const trimmed = std.mem.trim(u8, line, " \t");
    return trimmed.len > 0 and trimmed[0] == '[';
}

fn headerName(line: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, line, " \t");
    const close = std.mem.indexOfScalar(u8, trimmed, ']') orelse trimmed.len;
    return trimmed[1..@max(close, 1)];
}

fn keyOf(line: []const u8) ?[]const u8 {
    const trimmed = std.mem.trim(u8, line, " \t");
    const eq = std.mem.indexOfScalar(u8, trimmed, '=') orelse return null;
    return std.mem.trim(u8, trimmed[0..eq], " \t");
}

fn valueOf(line: []const u8) ?[]const u8 {
    const trimmed = std.mem.trim(u8, line, " \t");
    const eq = std.mem.indexOfScalar(u8, trimmed, '=') orelse return null;
    return std.mem.trim(u8, trimmed[eq + 1 ..], " \t");
}

/// Insert or replace "key=value" inside [section]. A missing key goes right
/// after the section header; a missing section goes at the end of the file.
/// Every other line stays byte-identical (comments, order, values).
/// `out` must start empty and must not share memory with `text`.
pub fn upsert(out: *std.ArrayList(u8), a: std.mem.Allocator, text: []const u8, section: []const u8, key: []const u8, value: []const u8) !void {
    var kv: [512]u8 = undefined;
    const kv_line = std.fmt.bufPrint(&kv, "{s}={s}", .{ key, value }) catch return error.OutOfMemory;
    var lines: std.ArrayList([]const u8) = .empty;
    defer lines.deinit(a);
    try splitLines(&lines, a, text);

    // Locate the target section content range [sec_start, sec_end).
    var found_section = section.len == 0;
    var sec_start: usize = 0;
    var sec_end: usize = lines.items.len;
    for (lines.items, 0..) |line, i| {
        if (!isHeader(line)) continue;
        if (found_section) {
            sec_end = i; // first header ends the top-level range
            break;
        }
        if (std.mem.eql(u8, headerName(line), section)) {
            found_section = true;
            sec_start = i + 1;
            sec_end = lines.items.len;
            var j = sec_start;
            while (j < lines.items.len) : (j += 1) {
                if (isHeader(lines.items[j])) {
                    sec_end = j;
                    break;
                }
            }
            break;
        }
    }

    if (found_section) {
        var j = sec_start;
        while (j < sec_end) : (j += 1) {
            const line_key = keyOf(lines.items[j]) orelse continue;
            if (!std.mem.eql(u8, line_key, key)) continue;
            lines.items[j] = kv_line;
            try emitLines(out, a, lines.items);
            return;
        }
        // The key is missing: insert it at the start of the section content.
        try lines.insert(a, sec_start, kv_line);
        try emitLines(out, a, lines.items);
        return;
    }

    // No such section yet: append one at the end.
    if (lines.items.len > 0) try lines.append(a, "");
    var hdr: [256]u8 = undefined;
    const header = std.fmt.bufPrint(&hdr, "[{s}]", .{section}) catch return error.OutOfMemory;
    try lines.append(a, header);
    try lines.append(a, kv_line);
    try emitLines(out, a, lines.items);
}

fn allDigits(s: []const u8) bool {
    for (s) |ch| {
        if (ch < '0' or ch > '9') return false;
    }
    return true;
}

/// Inside [section], remove every numeric-index entry whose value is in
/// `values`, then renumber the surviving numeric entries in scan order from 0.
/// Comments, non-numeric keys and all other sections pass through unchanged.
/// `out` must start empty and must not share memory with `text`.
pub fn removeIndexedValues(out: *std.ArrayList(u8), a: std.mem.Allocator, text: []const u8, section: []const u8, values: []const []const u8) !void {
    const Line = union(enum) {
        keep: []const u8,
        drop,
        renumber: []const u8,
    };
    var lines: std.ArrayList(Line) = .empty;
    defer lines.deinit(a);
    var in_section = false;
    var raw_lines: std.ArrayList([]const u8) = .empty;
    defer raw_lines.deinit(a);
    try splitLines(&raw_lines, a, text);
    for (raw_lines.items) |line| {
        if (isHeader(line)) {
            in_section = std.mem.eql(u8, headerName(line), section);
            try lines.append(a, .{ .keep = line });
            continue;
        }
        const trimmed = std.mem.trim(u8, line, " \t");
        const line_key = if (!in_section or trimmed.len == 0) null else keyOf(line);
        if (line_key == null) {
            try lines.append(a, .{ .keep = line });
            continue;
        }
        const line_value = valueOf(line).?;
        var hit = false;
        for (values) |v| {
            if (std.mem.eql(u8, line_value, v)) hit = true;
        }
        if (hit) {
            try lines.append(a, .drop);
            continue;
        }
        if (line_key.?.len > 0 and allDigits(line_key.?)) {
            try lines.append(a, .{ .renumber = line });
            continue;
        }
        try lines.append(a, .{ .keep = line });
    }
    var next_idx: usize = 0;
    for (lines.items) |entry| {
        switch (entry) {
            .keep => |line| {
                try out.appendSlice(a, line);
                try out.append(a, '\n');
            },
            .drop => {},
            .renumber => |line| {
                const line_value = valueOf(line).?;
                var nb: [384]u8 = undefined;
                const numbered = std.fmt.bufPrint(&nb, "{d}={s}", .{ next_idx, line_value }) catch continue;
                next_idx += 1;
                try out.appendSlice(a, numbered);
                try out.append(a, '\n');
            },
        }
    }
}

test "get reads top-level and section keys" {
    const text = "Top=1\n[Behavior]\nShareInputState=All\n";
    try std.testing.expectEqualStrings("1", get(text, "", "Top").?);
    try std.testing.expectEqualStrings("All", get(text, "Behavior", "ShareInputState").?);
    try std.testing.expect(get(text, "Behavior", "Top") == null);
    try std.testing.expect(get(text, "", "ShareInputState") == null);
}

test "upsert replaces an existing key in place" {
    const text = "# comment\n[Behavior]\nShareInputState=None\nOther=keep\n\n[Next]\nx=1\n";
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try upsert(&out, std.testing.allocator, text, "Behavior", "ShareInputState", "All");
    try std.testing.expectEqualStrings("# comment\n[Behavior]\nShareInputState=All\nOther=keep\n\n[Next]\nx=1\n", out.items);
}

test "upsert inserts a missing key after the section header" {
    const text = "[Behavior]\nOther=keep\n[Next]\nx=1\n";
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try upsert(&out, std.testing.allocator, text, "Behavior", "ActiveByDefault", "True");
    try std.testing.expectEqualStrings("[Behavior]\nActiveByDefault=True\nOther=keep\n[Next]\nx=1\n", out.items);
}

test "upsert appends a missing section at the end" {
    const text = "[Behavior]\nOther=keep\n";
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try upsert(&out, std.testing.allocator, text, "Behavior/DisabledAddons", "0", "xcb");
    try std.testing.expectEqualStrings("[Behavior]\nOther=keep\n\n[Behavior/DisabledAddons]\n0=xcb\n", out.items);
}

test "upsert on an empty file and on a file without trailing newline" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try upsert(&out, std.testing.allocator, "", "Behavior", "A", "1");
    try std.testing.expectEqualStrings("[Behavior]\nA=1\n", out.items);

    var out2: std.ArrayList(u8) = .empty;
    defer out2.deinit(std.testing.allocator);
    try upsert(&out2, std.testing.allocator, "[Behavior]\nA=1", "Behavior", "B", "2");
    try std.testing.expectEqualStrings("[Behavior]\nB=2\nA=1\n", out2.items);
}

test "upsert writes top-level keys before the first section" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try upsert(&out, std.testing.allocator, "", "", "PreferTextIcon", "True");
    try std.testing.expectEqualStrings("PreferTextIcon=True\n", out.items);

    var out2: std.ArrayList(u8) = .empty;
    defer out2.deinit(std.testing.allocator);
    try upsert(&out2, std.testing.allocator, "PreferTextIcon=False\n", "", "PreferTextIcon", "True");
    try std.testing.expectEqualStrings("PreferTextIcon=True\n", out2.items);
}

test "removeIndexedValues drops listed values and renumbers survivors" {
    const values = [_][]const u8{ "xcb", "classicui" };
    const text = "[Behavior/DisabledAddons]\n0=xcb\n1=notificationitem\n2=classicui\n3=waylandim\n" ++
        "\n[Behavior]\nShareInputState=All\n";
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try removeIndexedValues(&out, std.testing.allocator, text, "Behavior/DisabledAddons", &values);
    try std.testing.expectEqualStrings("[Behavior/DisabledAddons]\n0=notificationitem\n1=waylandim\n" ++
        "\n[Behavior]\nShareInputState=All\n", out.items);
}

test "removeIndexedValues keeps comments and other sections" {
    const values = [_][]const u8{"xcb"};
    const text = "# user note\n[Behavior/DisabledAddons]\n# keep me\n0=xcb\n1=waylandim\nname=value\n\n[Other]\n0=xcb\n";
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try removeIndexedValues(&out, std.testing.allocator, text, "Behavior/DisabledAddons", &values);
    // "0=xcb" in [Other] survives: only the target section is edited.
    try std.testing.expectEqualStrings("# user note\n[Behavior/DisabledAddons]\n# keep me\n0=waylandim\nname=value\n\n[Other]\n0=xcb\n", out.items);
}
