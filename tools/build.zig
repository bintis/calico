// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//
// Shared test tools of Calico (used by applets/center and shell):
//   calico-test-host     parent Wayland compositor for a nested, headless Hyprland
//   calico-test-input    virtual pointer and keyboard for the nested Hyprland
//   fake-mpd          MPD protocol server on 127.0.0.1 (never port 6600)
//   calico-iface-check   read-only interface checks (session lock, dmabuf, window)
// Build: nix develop path:$PWD -c zig build -Doptimize=ReleaseSafe -p OUT
const std = @import("std");

const Protocol = struct { dir: []const u8, file: []const u8, name: []const u8 };

fn xml(b: *std.Build, p: Protocol) std.Build.LazyPath {
    const root = b.graph.environ_map.get(p.dir) orelse @panic("set CALICO_WAYLAND_PROTOCOLS " ++
        "and CALICO_WLR_PROTOCOLS");
    return .{ .cwd_relative = b.pathJoin(&.{ root, p.file }) };
}

fn code(b: *std.Build, p: Protocol) std.Build.LazyPath {
    const run = b.addSystemCommand(&.{ "wayland-scanner", "private-code" });
    run.addFileArg(xml(b, p));
    return run.addOutputFileArg(b.fmt("{s}.c", .{p.name}));
}

fn header(b: *std.Build, p: Protocol) std.Build.LazyPath {
    const run = b.addSystemCommand(&.{ "wayland-scanner", "client-header" });
    run.addFileArg(xml(b, p));
    return run.addOutputFileArg(b.fmt("{s}-client-protocol.h", .{p.name}));
}

fn includeDirs(b: *std.Build, step: *std.Build.Step.TranslateC, libraries: []const []const u8) void {
    var argv: std.ArrayList([]const u8) = .empty;
    argv.appendSlice(b.allocator, &.{ "pkg-config", "--cflags-only-I" }) catch @panic("oom");
    argv.appendSlice(b.allocator, libraries) catch @panic("oom");
    const flags = b.run(argv.items);
    var it = std.mem.tokenizeAny(u8, flags, " \n");
    while (it.next()) |flag| {
        if (std.mem.startsWith(u8, flag, "-I")) step.addIncludePath(.{ .cwd_relative = flag[2..] });
    }
}

const wp = "CALICO_WAYLAND_PROTOCOLS";
const wlr = "CALICO_WLR_PROTOCOLS";
const xdg_shell: Protocol = .{ .dir = wp, .file = "stable/xdg-shell/xdg-shell.xml", .name = "xdg-shell" };
const dmabuf: Protocol = .{ .dir = wp, .file = "stable/linux-dmabuf/linux-dmabuf-v1.xml", .name = "linux-dmabuf-v1" };
const viewporter: Protocol = .{ .dir = wp, .file = "stable/viewporter/viewporter.xml", .name = "viewporter" };
const lock: Protocol = .{ .dir = wp, .file = "staging/ext-session-lock/ext-session-lock-v1.xml", .name = "ext-session-lock-v1" };
const pixel: Protocol = .{ .dir = wp, .file = "staging/single-pixel-buffer/single-pixel-buffer-v1.xml", .name = "single-pixel-buffer-v1" };
const layer: Protocol = .{ .dir = wlr, .file = "unstable/wlr-layer-shell-unstable-v1.xml", .name = "wlr-layer-shell-unstable-v1" };
const pointer: Protocol = .{ .dir = wlr, .file = "unstable/wlr-virtual-pointer-unstable-v1.xml", .name = "wlr-virtual-pointer-unstable-v1" };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const fake_mpd = b.createModule(.{ .root_source_file = b.path("fake_mpd.zig"), .target = target, .optimize = optimize, .link_libc = true });
    b.installArtifact(b.addExecutable(.{ .name = "fake-mpd", .root_module = fake_mpd }));
    const test_step = b.step("test", "Run the unit tests of the tools");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = fake_mpd })).step);

    const host_c = b.addTranslateC(.{ .root_source_file = b.path("test_host.h"), .target = target, .optimize = optimize, .link_libc = true });
    const host = b.addExecutable(.{ .name = "calico-test-host", .root_module = b.createModule(.{
        .root_source_file = b.path("test_host.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "c", .module = host_c.createModule() }},
    }) });
    host.root_module.addCSourceFile(.{ .file = code(b, xdg_shell) });
    host.root_module.addCSourceFile(.{ .file = code(b, dmabuf) });
    host.root_module.linkSystemLibrary("wayland-server", .{});
    b.installArtifact(host);

    const input_c = b.addTranslateC(.{ .root_source_file = b.path("test_input.h"), .target = target, .optimize = optimize, .link_libc = true });
    includeDirs(b, input_c, &.{ "wayland-client", "xkbcommon" });
    input_c.addIncludePath(header(b, pointer).dirname());
    const input = b.addExecutable(.{ .name = "calico-test-input", .root_module = b.createModule(.{
        .root_source_file = b.path("test_input.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "c", .module = input_c.createModule() }},
    }) });
    input.root_module.addCSourceFile(.{ .file = code(b, pointer) });
    input.root_module.linkSystemLibrary("wayland-client", .{});
    input.root_module.linkSystemLibrary("xkbcommon", .{});
    b.installArtifact(input);

    const check_c = b.addTranslateC(.{ .root_source_file = b.path("iface_check.h"), .target = target, .optimize = optimize, .link_libc = true });
    includeDirs(b, check_c, &.{ "wayland-client", "gbm" });
    const check = b.addExecutable(.{ .name = "calico-iface-check", .root_module = b.createModule(.{
        .root_source_file = b.path("iface_check.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "c", .module = check_c.createModule() }},
    }) });
    for ([_]Protocol{ xdg_shell, dmabuf, viewporter, lock, pixel, layer }) |p| {
        check_c.addIncludePath(header(b, p).dirname());
        check.root_module.addCSourceFile(.{ .file = code(b, p) });
    }
    check.root_module.linkSystemLibrary("wayland-client", .{});
    check.root_module.linkSystemLibrary("gbm", .{});
    b.installArtifact(check);

    const accept = b.addExecutable(.{
        .name = "calico-shell-accept",
        .root_module = b.createModule(.{
            .root_source_file = b.path("accept/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    b.installArtifact(accept);
}
