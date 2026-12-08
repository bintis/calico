// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Launcher pages: the ordered tabs of the launcher (the [launcher] pages key
//! of shell.toml). The text form of a page is "NAME|ICON|CATS|ADD|EXCLUDE".
//! CATS is a comma list of category ids (config.categoryId) or custom tags.
//! ADD and EXCLUDE are comma lists of application ids.
//! The built-in pages are "@all" and "@frequent". A "!" prefix hides them.
//! An item that is not valid is ignored. A missing pages key keeps the old
//! [launcher] categories list (fromCsv).
const std = @import("std");
const config = @import("config.zig");

pub const max_pages = 14;
pub const name_cap = 48;
pub const icon_cap = 24;
pub const cats_cap = 192;
pub const apps_cap = 448;
/// The longest text form of one page.
pub const item_cap = name_cap + icon_cap + cats_cap + 2 * apps_cap + 4;
/// A buffer of this size holds the TOML literal of a full list.
pub const literal_cap = max_pages * (item_cap + 4) + 2;

pub const Kind = enum(u8) { page, all, frequent };

const all_id = "@all";
const frequent_id = "@frequent";

pub const Page = struct {
    kind: Kind = .page,
    hidden: bool = false,
    name: config.FixedText(name_cap) = .{},
    icon: config.FixedText(icon_cap) = .{},
    cats: config.FixedText(cats_cap) = .{},
    add: config.FixedText(apps_cap) = .{},
    exclude: config.FixedText(apps_cap) = .{},

    /// A built-in page of kind k.
    pub fn builtin(k: Kind) Page {
        return .{ .kind = k };
    }

    /// A user page with the name and one category or tag (cat can be empty).
    pub fn make(name: []const u8, cat: []const u8) ?Page {
        const n = std.mem.trim(u8, name, " \t");
        if (!validText(n, name_cap) or n[0] == '@' or n[0] == '!') return null;
        if (!validList(cat, cats_cap)) return null;
        var p: Page = .{};
        p.name.set(n);
        p.cats.set(std.mem.trim(u8, cat, " \t"));
        return p;
    }

    /// The page of a text form, or null when the text is not valid.
    pub fn parse(text: []const u8) ?Page {
        const t = std.mem.trim(u8, text, " \t");
        const hidden = t.len > 0 and t[0] == '!';
        const body = if (hidden) t[1..] else t;
        if (std.mem.eql(u8, body, all_id)) return .{ .kind = .all, .hidden = hidden };
        if (std.mem.eql(u8, body, frequent_id)) return .{ .kind = .frequent, .hidden = hidden };
        if (hidden) return null;
        var it = std.mem.splitScalar(u8, t, '|');
        var p = make(it.next() orelse return null, "") orelse return null;
        const icon = std.mem.trim(u8, it.next() orelse "", " \t");
        if (icon.len > 0 and !validText(icon, icon_cap)) return null;
        p.icon.set(icon);
        inline for (.{ "cats", "add", "exclude" }) |f| {
            const v = std.mem.trim(u8, it.next() orelse "", " \t");
            if (!validList(v, @sizeOf(@FieldType(@FieldType(Page, f), "bytes")))) return null;
            @field(p, f).set(v);
        }
        if (it.next() != null) return null;
        return p;
    }

    /// Write the text form.
    pub fn write(p: *const Page, w: *std.Io.Writer) !void {
        if (p.hidden) try w.writeByte('!');
        switch (p.kind) {
            .all => try w.writeAll(all_id),
            .frequent => try w.writeAll(frequent_id),
            .page => try w.print("{s}|{s}|{s}|{s}|{s}", .{
                p.name.slice(), p.icon.slice(), p.cats.slice(),
                p.add.slice(),  p.exclude.slice(),
            }),
        }
    }

    /// True when the page shows the app. tag is the category or custom tag
    /// of the app (launcher_store effectiveTag). Explicit exclusion wins over
    /// explicit addition. The frequent page uses usage data, so it is false here.
    pub fn shows(p: *const Page, app_id: []const u8, tag: []const u8) bool {
        switch (p.kind) {
            .all => return true,
            .frequent => return false,
            .page => {},
        }
        if (config.hasCategory(p.exclude.slice(), app_id)) return false;
        if (config.hasCategory(p.add.slice(), app_id)) return true;
        return tag.len > 0 and config.hasCategory(p.cats.slice(), tag);
    }

    /// Add or remove the app in the explicit lists of the page. With add true,
    /// the app goes to ADD and leaves EXCLUDE. With add false, the app leaves
    /// ADD and, when the categories still show it, goes to EXCLUDE.
    /// False when a list is full.
    pub fn setApp(p: *Page, app_id: []const u8, tag: []const u8, add: bool) bool {
        if (app_id.len == 0 or std.mem.indexOfAny(u8, app_id, ",|\"\\") != null) return false;
        var buf: [apps_cap + 64]u8 = undefined;
        const in_add = config.hasCategory(p.add.slice(), app_id);
        const in_ex = config.hasCategory(p.exclude.slice(), app_id);
        if (add) {
            if (in_ex) p.exclude.set(config.toggleCategoryCsv(&buf, p.exclude.slice(), app_id));
            if (in_add or p.shows(app_id, tag)) return true;
            const next = config.toggleCategoryCsv(&buf, p.add.slice(), app_id);
            if (next.len > apps_cap) return false;
            p.add.set(next);
            return true;
        }
        if (in_add) p.add.set(config.toggleCategoryCsv(&buf, p.add.slice(), app_id));
        if (!p.shows(app_id, tag)) return true;
        const next = config.toggleCategoryCsv(&buf, p.exclude.slice(), app_id);
        if (next.len > apps_cap) return false;
        p.exclude.set(next);
        return true;
    }

    /// Clear an explicit add or exclude entry of the app.
    pub fn clearApp(p: *Page, app_id: []const u8) void {
        var buf: [apps_cap + 64]u8 = undefined;
        if (config.hasCategory(p.add.slice(), app_id))
            p.add.set(config.toggleCategoryCsv(&buf, p.add.slice(), app_id));
        if (config.hasCategory(p.exclude.slice(), app_id))
            p.exclude.set(config.toggleCategoryCsv(&buf, p.exclude.slice(), app_id));
    }

    /// Put the app on the ADD list (exclude false) or the EXCLUDE list
    /// (exclude true). The app leaves the other list. False when the list is full.
    pub fn putApp(p: *Page, app_id: []const u8, exclude: bool) bool {
        if (app_id.len == 0 or std.mem.indexOfAny(u8, app_id, ",|\"\\") != null) return false;
        p.clearApp(app_id);
        var buf: [apps_cap + 64]u8 = undefined;
        const list = if (exclude) &p.exclude else &p.add;
        const next = config.toggleCategoryCsv(&buf, list.slice(), app_id);
        if (next.len > apps_cap) return false;
        list.set(next);
        return true;
    }

    /// Add or remove a category or tag. False when the list is full.
    pub fn toggleCat(p: *Page, cat: []const u8) bool {
        var buf: [cats_cap + 64]u8 = undefined;
        const next = config.toggleCategoryCsv(&buf, p.cats.slice(), cat);
        if (next.len > cats_cap) return false;
        p.cats.set(next);
        return true;
    }
};

/// Text that a TOML string and the text form hold without escapes.
fn validText(s: []const u8, cap: usize) bool {
    if (s.len == 0 or s.len > cap) return false;
    for (s) |ch| if (ch < 0x20 or ch == 0x7f or ch == '"' or ch == '\\' or ch == '|') return false;
    return true;
}

fn validList(s: []const u8, cap: usize) bool {
    return s.len == 0 or validText(s, cap);
}

pub const List = struct {
    items: [max_pages]Page = @splat(.{}),
    n: usize = 0,

    pub fn slice(l: *const List) []const Page {
        return l.items[0..l.n];
    }

    /// The index of the built-in page of kind k.
    pub fn findKind(l: *const List, k: Kind) ?usize {
        for (l.slice(), 0..) |*p, i| if (p.kind == k) return i;
        return null;
    }

    /// The index of the user page with this name.
    pub fn find(l: *const List, name: []const u8) ?usize {
        for (l.slice(), 0..) |*p, i| if (p.kind == .page and p.name.eqlStr(name)) return i;
        return null;
    }

    /// Append a page. A second built-in page of one kind or a second page
    /// with the same name is dropped. False when the page is not added.
    pub fn append(l: *List, p: Page) bool {
        if (l.n >= max_pages) return false;
        if (p.kind != .page and l.findKind(p.kind) != null) return false;
        if (p.kind == .page and l.find(p.name.slice()) != null) return false;
        l.items[l.n] = p;
        l.n += 1;
        return true;
    }

    /// Insert a page at index i (the list must have room).
    fn insert(l: *List, i: usize, p: Page) void {
        if (l.n >= max_pages) l.n = max_pages - 1;
        var k = l.n;
        while (k > i) : (k -= 1) l.items[k] = l.items[k - 1];
        l.items[i] = p;
        l.n += 1;
    }

    /// Add the built-in pages that are missing: All first, Frequent after All.
    pub fn ensureBuiltins(l: *List) void {
        if (l.findKind(.all) == null) l.insert(0, Page.builtin(.all));
        if (l.findKind(.frequent) == null) {
            l.insert(l.findKind(.all).? + 1, Page.builtin(.frequent));
        }
    }

    /// Remove the user page at index. Built-in pages stay.
    pub fn remove(l: *List, index: usize) void {
        if (index >= l.n or l.items[index].kind != .page) return;
        for (index..l.n - 1) |i| l.items[i] = l.items[i + 1];
        l.n -= 1;
    }

    /// Move the page at index one place up or down. False at the ends.
    pub fn move(l: *List, index: usize, up: bool) bool {
        if (index >= l.n) return false;
        const to = if (up) (std.math.sub(usize, index, 1) catch return false) else index + 1;
        if (to >= l.n) return false;
        std.mem.swap(Page, &l.items[index], &l.items[to]);
        return true;
    }

    /// The old [launcher] categories list as pages: All, Frequent, then one
    /// page for each category id or tag.
    pub fn fromCsv(csv: []const u8) List {
        var l: List = .{};
        l.ensureBuiltins();
        var it = std.mem.tokenizeScalar(u8, csv, ',');
        while (it.next()) |raw| {
            const t = std.mem.trim(u8, raw, " \t\r\n");
            // The old list allowed the names of the built-in tabs. They are skipped.
            if (std.mem.eql(u8, t, "全部") or std.mem.eql(u8, t, "常用")) continue; // i18n: data
            if (Page.make(t, t)) |p| _ = l.append(p);
        }
        return l;
    }

    /// The list as a TOML string array in buffer, or null when it is too small.
    pub fn literal(l: *const List, buffer: []u8) ?[]const u8 {
        var w: std.Io.Writer = .fixed(buffer);
        w.writeByte('[') catch return null;
        for (l.slice(), 0..) |*p, i| {
            if (i > 0) w.writeAll(", ") catch return null;
            w.writeByte('"') catch return null;
            p.write(&w) catch return null;
            w.writeByte('"') catch return null;
        }
        w.writeByte(']') catch return null;
        return w.buffered();
    }
};

test "launcher page text form parses and round-trips" {
    const p = Page.parse(" Dev | grid | dev,net | org.a,org.b | org.c ").?;
    try std.testing.expectEqual(Kind.page, p.kind);
    try std.testing.expectEqualStrings("Dev", p.name.slice());
    try std.testing.expectEqualStrings("grid", p.icon.slice());
    try std.testing.expectEqualStrings("dev,net", p.cats.slice());
    try std.testing.expectEqualStrings("org.a,org.b", p.add.slice());
    try std.testing.expectEqualStrings("org.c", p.exclude.slice());
    const only = Page.parse("Mine").?;
    try std.testing.expectEqualStrings("", only.cats.slice());
    try std.testing.expect(Page.parse("!@all").?.hidden);
    try std.testing.expectEqual(Kind.frequent, Page.parse("@frequent").?.kind);
    try std.testing.expect(Page.parse("") == null);
    try std.testing.expect(Page.parse("@other") == null);
    try std.testing.expect(Page.parse("!Mine") == null);
    try std.testing.expect(Page.parse("a|b|c|d|e|f") == null);
    var buf: [item_cap]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try p.write(&w);
    try std.testing.expectEqualStrings("Dev|grid|dev,net|org.a,org.b|org.c", w.buffered());
}

test "launcher page membership: category, explicit add, explicit exclude" {
    var p = Page.parse("Work|grid|dev,office|org.add|org.ex").?;
    try std.testing.expect(p.shows("org.any", "dev"));
    try std.testing.expect(!p.shows("org.any", "game"));
    try std.testing.expect(!p.shows("org.any", ""));
    try std.testing.expect(p.shows("org.add", "game"));
    try std.testing.expect(!p.shows("org.ex", "dev"));
    try std.testing.expect(Page.builtin(.all).shows("x", ""));
    try std.testing.expect(!Page.builtin(.frequent).shows("x", "dev"));
    try std.testing.expect(p.setApp("org.ex", "dev", true));
    try std.testing.expect(p.shows("org.ex", "dev"));
    try std.testing.expectEqualStrings("", p.exclude.slice());
    try std.testing.expect(p.setApp("org.add", "game", false));
    try std.testing.expect(!p.shows("org.add", "game"));
    try std.testing.expectEqualStrings("", p.add.slice());
    try std.testing.expect(p.setApp("org.dev", "dev", false));
    try std.testing.expectEqualStrings("org.dev", p.exclude.slice());
    try std.testing.expect(p.setApp("org.game", "game", true));
    try std.testing.expectEqualStrings("org.game", p.add.slice());
    try std.testing.expect(!p.setApp("bad,id", "", true));
}

test "launcher pages migrate from the old categories list" {
    const l = List.fromCsv("开发, 网络,全部,mytag,,开发");
    try std.testing.expectEqual(@as(usize, 5), l.n);
    try std.testing.expectEqual(Kind.all, l.items[0].kind);
    try std.testing.expectEqual(Kind.frequent, l.items[1].kind);
    try std.testing.expectEqualStrings("开发", l.items[2].name.slice());
    try std.testing.expectEqualStrings("开发", l.items[2].cats.slice());
    try std.testing.expectEqualStrings("mytag", l.items[4].name.slice());
}

test "launcher pages parse from shell.toml and fall back to categories" {
    var err: config.Error = .{};
    const old = try config.parse("[launcher]\ncategories = \"dev, game\"\n", &err);
    const ol = old.launcherPages();
    try std.testing.expectEqual(@as(usize, 4), ol.n);
    try std.testing.expectEqualStrings("game", ol.items[3].cats.slice());
    const text =
        \\[launcher]
        \\categories = "dev"
        \\pages = ["Work|grid|dev,office|org.a|", "bad|||||x", "future-kind",
        \\  "!@frequent"]
    ;
    const cfg = try config.parse(text, &err);
    const l = cfg.launcherPages();
    try std.testing.expectEqual(@as(usize, 4), l.n);
    try std.testing.expectEqual(Kind.all, l.items[0].kind);
    try std.testing.expectEqualStrings("Work", l.items[1].name.slice());
    try std.testing.expectEqualStrings("future-kind", l.items[2].name.slice());
    try std.testing.expect(l.items[3].hidden);
    try std.testing.expectError(error.Invalid, config.parse("[launcher]\npages = \"x\"\n", &err));
}

test "launcher page putApp moves an app between the lists" {
    var p = Page.make("Work", "dev").?;
    try std.testing.expect(p.putApp("org.a", false));
    try std.testing.expectEqualStrings("org.a", p.add.slice());
    try std.testing.expect(p.putApp("org.a", true));
    try std.testing.expectEqualStrings("", p.add.slice());
    try std.testing.expectEqualStrings("org.a", p.exclude.slice());
    try std.testing.expect(!p.shows("org.a", "dev"));
    try std.testing.expect(!p.putApp("bad|id", false));
}

test "launcher pages keep order, move, remove and write a literal" {
    var l: List = .{};
    try std.testing.expect(l.append(Page.parse("A|||x|").?));
    try std.testing.expect(l.append(Page.parse("!@frequent").?));
    try std.testing.expect(!l.append(Page.parse("A").?));
    try std.testing.expect(!l.append(Page.builtin(.frequent)));
    l.ensureBuiltins();
    try std.testing.expectEqual(Kind.all, l.items[0].kind);
    try std.testing.expectEqualStrings("A", l.items[1].name.slice());
    try std.testing.expect(l.move(1, true));
    try std.testing.expect(!l.move(0, true));
    try std.testing.expect(!l.move(2, false));
    var buf: [literal_cap]u8 = undefined;
    try std.testing.expectEqualStrings("[\"A|||x|\", \"@all\", \"!@frequent\"]", l.literal(&buf).?);
    l.remove(2);
    try std.testing.expectEqual(@as(usize, 3), l.n);
    l.remove(0);
    try std.testing.expectEqual(@as(usize, 2), l.n);
    try std.testing.expectEqual(Kind.all, l.items[0].kind);
}
