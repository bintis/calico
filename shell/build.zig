// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
const std = @import("std");

const Protocol = struct {
    dir: []const u8,
    file: []const u8,
    name: []const u8,
    /// The build scans the file only when this driver is selected.
    only: ?Driver = null,
    /// The build scans the file only when a driver with window handles is
    /// selected (window thumbnails, services/capture.zig).
    ext_capture: bool = false,
};

/// The compositor drivers (docs/compositors.md). The source of a driver is
/// plugins/<id>/driver.zig. The option -Dcompositors selects the drivers of
/// the binary. The module "build_options" has one bool for each driver.
const Driver = enum {
    hyprland,
    niri,
    cosmic,
    umbriel,

    /// The drivers that have source now. A later stage adds the other drivers.
    fn hasSource(d: Driver) bool {
        return d == .hyprland or d == .niri or d == .cosmic or d == .umbriel;
    }
};
const Selected = std.EnumArray(Driver, bool);

fn selectedDrivers(b: *std.Build) Selected {
    const text = b.option([]const u8, "compositors", "Compositor drivers of the binary: a comma " ++
        "list of hyprland, niri, cosmic, umbriel (default: all)") orelse return .initFill(true);
    var selected: Selected = .initFill(false);
    var names = std.mem.tokenizeScalar(u8, text, ',');
    while (names.next()) |name| selected.set(std.meta.stringToEnum(Driver, name) orelse
        std.debug.panic("-Dcompositors: unknown driver '{s}'", .{name}), true);
    return selected;
}

/// The parts that each shell module has.
const Shell = struct {
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    imports: []const std.Build.Module.Import,
    selected: Selected,

    /// Make a shell module with the root `file` and one module for each
    /// selected driver. The shell module imports a driver as
    /// "compositor_<id>". The driver imports the shell module as "shell".
    /// The result is the shell module, or the module of the driver `want`.
    fn module(
        s: Shell,
        file: []const u8,
        optimize: std.builtin.OptimizeMode,
        strip: ?bool,
        want: ?Driver,
    ) *std.Build.Module {
        const shell = s.b.createModule(.{
            .root_source_file = s.b.path(file),
            .target = s.target,
            .optimize = optimize,
            .strip = strip,
            .link_libc = true,
            .imports = s.imports,
        });
        var result = shell;
        for (std.enums.values(Driver)) |d| {
            if (!s.selected.get(d) or !d.hasSource()) continue;
            const id = @tagName(d);
            const driver = s.b.createModule(.{
                .root_source_file = s.b.path(s.b.fmt("../plugins/{s}/driver.zig", .{id})),
                .target = s.target,
                .optimize = optimize,
                .strip = strip,
                .link_libc = true,
                .imports = &.{.{ .name = "shell", .module = shell }},
            });
            shell.addImport(s.b.fmt("compositor_{s}", .{id}), driver);
            if (want == d) result = driver;
        }
        return result;
    }
};

const wp = "CALICO_WAYLAND_PROTOCOLS";
const wlr = "CALICO_WLR_PROTOCOLS";
const hp = "CALICO_HYPRLAND_PROTOCOLS";
const cp = "CALICO_COSMIC_PROTOCOLS";

/// A protocol file that only the cosmic driver (plugins/cosmic) uses.
fn cosmicOnly(dir: []const u8, comptime sub: []const u8, comptime name: []const u8) Protocol {
    return .{ .dir = dir, .file = sub ++ name ++ ".xml", .name = name, .only = .cosmic };
}

/// A protocol file of the window thumbnails through ext-image-copy-capture-v1.
fn extCapture(comptime name: []const u8) Protocol {
    const file = "staging/" ++ name[0 .. name.len - 3] ++ "/" ++ name ++ ".xml";
    return .{ .dir = wp, .file = file, .name = name, .ext_capture = true };
}

const protocols = [_]Protocol{
    .{ .dir = wp, .file = "stable/viewporter/viewporter.xml", .name = "viewporter" },
    .{ .dir = wp, .file = "stable/linux-dmabuf/linux-dmabuf-v1.xml", .name = "linux-dmabuf-v1" },
    .{ .dir = wp, .file = "stable/presentation-time/presentation-time.xml", .name = "presentation-time" },
    .{ .dir = wp, .file = "staging/fractional-scale/fractional-scale-v1.xml", .name = "fractional-scale-v1" },
    .{ .dir = wp, .file = "stable/xdg-shell/xdg-shell.xml", .name = "xdg-shell" },
    .{ .dir = wlr, .file = "unstable/wlr-layer-shell-unstable-v1.xml", .name = "wlr-layer-shell-unstable-v1" },
    .{ .dir = wp, .file = "stable/tablet/tablet-v2.xml", .name = "tablet-v2" },
    .{ .dir = wp, .file = "staging/cursor-shape/cursor-shape-v1.xml", .name = "cursor-shape-v1" },
    .{ .dir = wp, .file = "staging/ext-session-lock/ext-session-lock-v1.xml", .name = "ext-session-lock-v1" },
    .{
        .dir = wp,
        .file = "staging/ext-background-effect/ext-background-effect-v1.xml",
        .name = "ext-background-effect-v1",
    },
    .{ .dir = wp, .file = "staging/ext-idle-notify/ext-idle-notify-v1.xml", .name = "ext-idle-notify-v1" },
    .{ .dir = wp, .file = "unstable/text-input/text-input-unstable-v3.xml", .name = "text-input-unstable-v3" },
    .{ .dir = wlr, .file = "unstable/wlr-output-power-management-unstable-v1.xml", .name = "wlr-output-power-management-unstable-v1" },
    .{
        .dir = wlr,
        .file = "unstable/wlr-output-management-unstable-v1.xml",
        .name = "wlr-output-management-unstable-v1",
    },
    .{ .dir = hp, .file = "protocols/hyprland-focus-grab-v1.xml", .name = "hyprland-focus-grab-v1" },
    .{ .dir = hp, .file = "protocols/hyprland-toplevel-export-v1.xml", .name = "hyprland-toplevel-export-v1" },
    // Only for zwlr_foreign_toplevel_handle_v1_interface (referenced by toplevel-export v2).
    .{ .dir = wlr, .file = "unstable/wlr-foreign-toplevel-management-unstable-v1.xml", .name = "wlr-foreign-toplevel-management-unstable-v1" },
    .{ .dir = wlr, .file = "unstable/wlr-data-control-unstable-v1.xml", .name = "wlr-data-control-unstable-v1" },
    // The window thumbnails without Hyprland (services/capture.zig).
    extCapture("ext-foreign-toplevel-list-v1"),
    extCapture("ext-image-capture-source-v1"),
    extCapture("ext-image-copy-capture-v1"),
    // The cosmic driver (plugins/cosmic). The last file is only for
    // zcosmic_workspace_handle_v1_interface (referenced by the two files before it).
    cosmicOnly(wp, "staging/ext-workspace/", "ext-workspace-v1"),
    cosmicOnly(cp, "unstable/", "cosmic-toplevel-info-unstable-v1"),
    cosmicOnly(cp, "unstable/", "cosmic-toplevel-management-unstable-v1"),
    cosmicOnly(cp, "unstable/", "cosmic-workspace-unstable-v1"),
    cosmicOnly(cp, "unstable/", "cosmic-workspace-unstable-v2"),
};

const libraries = [_][]const u8{ "wayland-client", "freetype2", "harfbuzz", "fontconfig", "xkbcommon", "libpng16", "libturbojpeg", "libwebp", "plutosvg", "pam" };

fn includeDirs(b: *std.Build, step: *std.Build.Step.TranslateC) void {
    var argv: std.ArrayList([]const u8) = .empty;
    argv.appendSlice(b.allocator, &.{ "pkg-config", "--cflags-only-I" }) catch @panic("oom");
    argv.appendSlice(b.allocator, &libraries) catch @panic("oom");
    const flags = b.run(argv.items);
    var it = std.mem.tokenizeAny(u8, flags, " \n");
    while (it.next()) |flag| {
        if (std.mem.startsWith(u8, flag, "-I")) step.addIncludePath(.{ .cwd_relative = flag[2..] });
    }
}

fn xml(b: *std.Build, p: Protocol) std.Build.LazyPath {
    const root = b.graph.environ_map.get(p.dir) orelse @panic("set CALICO_WAYLAND_PROTOCOLS, " ++
        "CALICO_WLR_PROTOCOLS, CALICO_HYPRLAND_PROTOCOLS and CALICO_COSMIC_PROTOCOLS");
    return .{ .cwd_relative = b.pathJoin(&.{ root, p.file }) };
}

fn scanner(b: *std.Build, p: Protocol, kind: []const u8, suffix: []const u8) std.Build.LazyPath {
    const run = b.addSystemCommand(&.{ "wayland-scanner", kind });
    run.addFileArg(xml(b, p));
    return run.addOutputFileArg(b.fmt("{s}{s}", .{ p.name, suffix }));
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const zui = b.dependency("zui", .{ .target = target, .optimize = optimize }).module("zui");
    // A release build optimizes the shell code for size and zui (the render path)
    // for speed. Smaller code keeps fewer code pages in memory (docs/memory.md).
    const shell_optimize = if (optimize == .fast) .small else optimize;
    const c = b.addTranslateC(.{
        .root_source_file = b.path("src/c.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    includeDirs(b, c);
    const selected = selectedDrivers(b);
    const options = b.addOptions();
    for (std.enums.values(Driver)) |d|
        options.addOption(bool, @tagName(d), selected.get(d) and d.hasSource());
    // The Hyprland protocols are only for the Hyprland driver. A build without
    // that driver does not scan them and does not read CALICO_HYPRLAND_PROTOCOLS.
    if (selected.get(.hyprland)) c.defineCMacro("CALICO_HYPRLAND", "1");
    // The same rule for the cosmic driver and CALICO_COSMIC_PROTOCOLS.
    if (selected.get(.cosmic)) c.defineCMacro("CALICO_COSMIC", "1");
    // The drivers that give window handles to the window thumbnails.
    const ext_capture = selected.get(.cosmic) or selected.get(.umbriel);
    if (ext_capture) c.defineCMacro("CALICO_EXT_CAPTURE", "1");
    var source_buf: [protocols.len]std.Build.LazyPath = undefined;
    var source_n: usize = 0;
    for (protocols) |p| {
        if (std.mem.eql(u8, p.dir, hp) and !selected.get(.hyprland)) continue;
        if (p.only) |d| if (!selected.get(d)) continue;
        if (p.ext_capture and !ext_capture) continue;
        c.addIncludePath(scanner(b, p, "client-header", "-client-protocol.h").dirname());
        source_buf[source_n] = scanner(b, p, "private-code", ".c");
        source_n += 1;
    }
    const sources = source_buf[0..source_n];
    const shell: Shell = .{ .b = b, .target = target, .selected = selected, .imports = &.{
        .{ .name = "zui", .module = zui },
        .{ .name = "c", .module = c.createModule() },
        .{ .name = "build_options", .module = options.createModule() },
    } };

    const exe = b.addExecutable(.{
        .name = "calico-shell",
        .root_module = shell.module("src/main.zig", shell_optimize, false, null),
    });
    // The task manager plugin binary (plugins/taskmgr): a window of the shell
    // toolkit in its own process, like the settings program.
    // The shell internals of the plugin come through the umbrella module
    // src/lib.zig, imported as "shell" (types stay identical in both).
    const taskmgr_lib = shell.module("src/lib.zig", shell_optimize, false, null);
    const taskmgr = b.addExecutable(.{
        .name = "calico-taskmgr",
        .root_module = shell.module("../plugins/taskmgr/main.zig", shell_optimize, false, null),
    });
    taskmgr.root_module.addImport("shell", taskmgr_lib);
    const tests = b.addTest(.{
        .root_module = shell.module("src/tests.zig", optimize, null, null),
    });
    const taskmgr_tests = b.addTest(.{
        .name = "taskmgr-test",
        .root_module = shell.module("../plugins/taskmgr/main.zig", optimize, null, null),
    });
    taskmgr_tests.root_module.addImport("shell", shell.module("src/lib.zig", optimize, null, null));
    // compiles[1..]: the test programs. The tests of a driver run from a test
    // program that has the driver module as its root.
    var compile_buf: [4 + std.enums.values(Driver).len]*std.Build.Step.Compile = undefined;
    compile_buf[0] = exe;
    compile_buf[1] = taskmgr;
    compile_buf[2] = tests;
    compile_buf[3] = taskmgr_tests;
    var compile_n: usize = 4;
    for (std.enums.values(Driver)) |d| {
        if (!selected.get(d) or !d.hasSource()) continue;
        const id = @tagName(d);
        compile_buf[compile_n] = b.addTest(.{
            .name = b.fmt("{s}-test", .{id}),
            .root_module = shell.module("src/main.zig", optimize, null, d),
        });
        compile_n += 1;
        // The switch of the driver. The shell scans <prefix>/share/calico-shell/plugins.
        b.installFile(
            b.fmt("../plugins/{s}/plugin.toml", .{id}),
            b.fmt("share/calico-shell/plugins/{s}/plugin.toml", .{id}),
        );
    }
    const compiles = compile_buf[0..compile_n];
    for (compiles) |step| {
        for (sources) |s| step.root_module.addCSourceFile(.{ .file = s });
        for (libraries) |lib| step.root_module.linkSystemLibrary(lib, .{});
        if (b.graph.environ_map.get("CALICO_VULKAN_LOADER_LIB")) |vl|
            step.root_module.addRPath(.{ .cwd_relative = vl });
    }
    b.installArtifact(exe);
    b.installArtifact(taskmgr);
    // The StatusNotifierItem test program of tools/dbus.sh (not installed by default).
    const sni = b.addExecutable(.{ .name = "calico-sni-test", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/sni_item.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dbus", .module = b.createModule(.{ .root_source_file = b.path("src/core/dbus.zig"), .target = target, .optimize = optimize }) }},
    }) });
    b.step(
        "sni-test",
        "Build the tray test item (zig-out/bin/calico-sni-test)",
    ).dependOn(&b.addInstallArtifact(sni, .{}).step);
    // calicoctl: the control CLI. It links only libc (no Vulkan, no zui).
    const ctl_module = b.createModule(.{
        .root_source_file = b.path("src/calicoctl.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    b.installArtifact(b.addExecutable(.{ .name = "calicoctl", .root_module = ctl_module }));
    const ctl_tests = b.addTest(.{ .root_module = ctl_module });
    const test_step = b.step("test", "Run the unit tests (no GPU, no compositor)");
    // compiles[0] is the shell binary and compiles[1] the taskmgr binary; the
    // test programs are compiles[2..].
    for (compiles[2..]) |t| test_step.dependOn(&b.addRunArtifact(t).step);
    test_step.dependOn(&b.addRunArtifact(ctl_tests).step);

    const check_step = b.step(
        "check",
        "Run unit tests, line-limit, zero-copy lint, and diff check",
    );
    check_step.dependOn(test_step);
    const line_limit = b.createModule(.{
        .root_source_file = b.path("build-support/line-limit.zig"),
        .target = b.graph.host,
    });
    const line_tests = b.addRunArtifact(b.addTest(.{ .root_module = line_limit }));
    const listing = b.addSystemCommand(&.{
        "git", "ls-files", "-z", "--cached", "--others", "--exclude-standard",
    });
    listing.setCwd(b.path(".."));
    listing.has_side_effects = true;
    const scan = b.addRunArtifact(b.addExecutable(.{
        .name = "lines",
        .root_module = line_limit,
    }));
    scan.addFileArg(listing.captureStdOut(.{}));
    scan.setCwd(b.path(".."));
    scan.has_side_effects = true;
    scan.step.dependOn(&line_tests.step);
    // i18n lint: no Chinese or Japanese literal outside src/locales/.
    const no_cjk = b.createModule(.{
        .root_source_file = b.path("build-support/no-cjk.zig"),
        .target = b.graph.host,
    });
    const cjk_tests = b.addRunArtifact(b.addTest(.{ .root_module = no_cjk }));
    const cjk = b.addRunArtifact(b.addExecutable(.{ .name = "no-cjk", .root_module = no_cjk }));
    cjk.addFileArg(listing.captureStdOut(.{}));
    cjk.setCwd(b.path(".."));
    cjk.has_side_effects = true;
    cjk.step.dependOn(&cjk_tests.step);
    check_step.dependOn(&cjk.step);
    const i18n_step = b.step("i18n", "List Chinese and Japanese literals outside src/locales/");
    i18n_step.dependOn(&cjk.step);
    // The linter is fetched from the network. Offline builds (the Nix
    // package) pass -Dlint=false.
    const lint_on = b.option(bool, "lint", "Run zlinter in the check step") orelse true;
    if (lint_on) {
        if (b.lazyImport(@This(), "zlinter")) |zlinter| addLint(b, zlinter, scan);
    }
    const diff_check = b.addSystemCommand(&.{ "git", "diff", "--check" });
    diff_check.setCwd(b.path(".."));
    diff_check.step.dependOn(&scan.step);
    check_step.dependOn(&diff_check.step);
}

/// zlinter with the zero_copy rule. Its zon report goes to the scan step.
fn addLint(b: *std.Build, comptime zlinter: type, scan: *std.Build.Step.Run) void {
    var lint = zlinter.builder(b, .{});
    lint.addRule(.{ .custom = .{
        .name = "zero_copy",
        .path = "build-support/zero-copy.zig",
    } }, .{});
    lint.addPaths(.{ .exclude_dirs = &.{
        b.path("deps"),
        b.path("tools"),
        b.path("zig-pkg"),
    } });
    const run: *std.Build.Step.Run = @fieldParentPtr("step", lint.build());
    run.addArgs(&.{ "--format", "zon", "--exit-zero" });
    scan.addFileArg(run.captureStdOut(.{}));
}
