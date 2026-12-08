// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! Network service: NetworkManager state and telemetry through nmcli child
//! processes, /sys/class/net link speed, /proc/net/dev RX/TX throughput,
//! active VPN/Tailscale interface detection, and cached public IP lookup.
const std = @import("std");
const config = @import("../core/config.zig");
const i18n = @import("../core/i18n.zig");
const files = @import("../core/files.zig");
const proc = @import("../core/proc.zig");
const loop_mod = @import("../core/loop.zig");

const Text = config.FixedText;
pub const Kind = enum { none, wifi, ethernet };

pub const Ap = struct {
    ssid: Text(64) = .{},
    signal: u8 = 0,
    secure: bool = false,
    active: bool = false,

    pub fn name(a: *const Ap) []const u8 {
        return a.ssid.slice();
    }
};

pub const Net = struct {
    pool: *proc.Pool,
    known: bool = false,
    kind: Kind = .none,
    connection: Text(96) = .{},
    device: Text(32) = .{},
    ip: Text(64) = .{},
    hwaddr: Text(24) = .{},
    mtu: Text(16) = .{},
    gateway: Text(64) = .{},
    dns: Text(64) = .{},
    ipv6: Text(64) = .{},
    vpn_dev: Text(32) = .{},
    vpn_ip: Text(64) = .{},
    link_speed: Text(24) = .{},
    rx_bps: u64 = 0,
    tx_bps: u64 = 0,
    prev_rx: u64 = 0,
    prev_tx: u64 = 0,
    prev_sample_ns: u64 = 0,
    public_ip: Text(64) = .{},
    public_at_s: i64 = 0,
    public_fetching: bool = false,
    public_masked: bool = false,
    wifi_enabled: bool = true,
    signal: u8 = 0,
    aps: [24]Ap = @splat(.{}),
    ap_n: usize = 0,
    scanning: bool = false,
    busy: bool = false,
    again: bool = false,
    changed: bool = false,
    monitor: ?*proc.Job = null,
    status: Text(96) = .{},

    pub fn start(n: *Net) void {
        n.refresh();
        n.monitor = n.pool.watch(&.{ "nmcli", "monitor" }, n, onMonitor);
    }

    pub fn refresh(n: *Net) void {
        if (n.busy) {
            n.again = true;
            return;
        }
        n.busy = true;
        if (!n.pool.run(&.{ "nmcli", "-t", "-f", "DEVICE,TYPE,STATE,CONNECTION", "device" }, n, onDevices)) n.busy = false;
        _ = n.pool.run(&.{ "nmcli", "radio", "wifi" }, n, onRadio);
    }

    pub fn scan(n: *Net) void {
        if (n.scanning) return;
        n.scanning = true;
        if (!n.pool.run(&.{ "nmcli", "-t", "-f", "IN-USE,SSID,SIGNAL,SECURITY", "device", "wifi", "list" }, n, onList)) n.scanning = false;
    }

    pub fn rescan(n: *Net) void {
        if (n.scanning) return;
        n.scanning = true;
        n.changed = true;
        if (!n.pool.run(&.{ "nmcli", "-t", "-f", "IN-USE,SSID,SIGNAL,SECURITY", "device", "wifi", "list", "--rescan", "yes" }, n, onList)) n.scanning = false;
    }

    pub fn setWifi(n: *Net, on: bool) void {
        n.wifi_enabled = on;
        n.changed = true;
        _ = n.pool.run(&.{ "nmcli", "radio", "wifi", if (on) "on" else "off" }, n, onAction);
    }

    pub fn connect(n: *Net, ssid: []const u8) void {
        n.setStatus(i18n.t("services.net.connecting"));
        _ = n.pool.run(&.{ "nmcli", "device", "wifi", "connect", ssid }, n, onConnect);
    }

    pub fn connectPassword(n: *Net, ssid: []const u8, password: []const u8) void {
        n.setStatus(i18n.t("services.net.connecting"));
        _ = n.pool.run(&.{ "nmcli", "device", "wifi", "connect", ssid, "password", password }, n, onConnect);
    }

    pub fn disconnect(n: *Net) void {
        if (n.connection.len == 0) return;
        const argv = [_][]const u8{ "nmcli", "connection", "down", "id", n.connection.slice() };
        _ = n.pool.run(&argv, n, onAction);
    }

    /// Sample live RX/TX byte rates for the active interface from /proc/net/dev (zero alloc).
    pub fn sampleRates(n: *Net, now_ns: u64) void {
        if (n.device.len == 0 or n.kind == .none) {
            n.rx_bps = 0;
            n.tx_bps = 0;
            n.prev_sample_ns = 0;
            return;
        }
        var buf: [4096]u8 = undefined;
        const text = files.readStack("/proc/net/dev", &buf) orelse return;
        const cur = parseProcNetDev(text, n.device.slice()) orelse return;
        if (n.prev_sample_ns > 0 and now_ns > n.prev_sample_ns) {
            const dt_ns = now_ns - n.prev_sample_ns;
            if (dt_ns >= 100 * std.time.ns_per_ms) {
                const drx: u128 = cur.rx -| n.prev_rx;
                const dtx: u128 = cur.tx -| n.prev_tx;
                const lim = std.math.maxInt(u64);
                n.rx_bps = @intCast(@min(lim, (drx * std.time.ns_per_s) / dt_ns));
                n.tx_bps = @intCast(@min(lim, (dtx * std.time.ns_per_s) / dt_ns));
                n.prev_rx = cur.rx;
                n.prev_tx = cur.tx;
                n.prev_sample_ns = now_ns;
            }
        } else {
            n.prev_rx = cur.rx;
            n.prev_tx = cur.tx;
            n.prev_sample_ns = now_ns;
            n.rx_bps = 0;
            n.tx_bps = 0;
        }
    }

    /// Fetch public IPv4 address via api.ipify.org (cached for 300 s unless forced).
    pub fn fetchPublicIp(n: *Net, force: bool) void {
        if (n.public_fetching or n.kind == .none) return;
        const now_s = loop_mod.realtimeS();
        if (!force and n.public_ip.len > 0 and now_s - n.public_at_s < 300) return;
        n.public_fetching = true;
        n.changed = true;
        const argv = [_][]const u8{
            "curl", "-4", "-fsS", "--max-time", "4", "https://api.ipify.org",
        };
        if (!n.pool.run(&argv, n, onPublicIp)) n.public_fetching = false;
    }

    fn readLinkSpeed(n: *Net) void {
        n.link_speed.len = 0;
        if (n.device.len == 0 or n.kind == .none) return;
        var pbuf: [96]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(
            &pbuf,
            "/sys/class/net/{s}/speed",
            .{n.device.slice()},
            0,
        ) catch return;
        var sbuf: [32]u8 = undefined;
        const raw = files.readStack(path, &sbuf) orelse return;
        const spd = std.fmt.parseInt(i64, std.mem.trim(u8, raw, " \r\n\t"), 10) catch return;
        if (spd <= 0) return;
        const formatted = std.fmt.bufPrint(&n.link_speed.bytes, "{d} Mbps", .{spd}) catch return;
        n.link_speed.len = @intCast(formatted.len);
    }

    fn readResolvDnsFallback(n: *Net) void {
        if (n.dns.len > 0) return;
        var buf: [1024]u8 = undefined;
        const text = files.readStack("/etc/resolv.conf", &buf) orelse return;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \r\t");
            if (!std.mem.startsWith(u8, line, "nameserver")) continue;
            var it = std.mem.tokenizeAny(u8, line, " \t");
            _ = it.next();
            const ip = it.next() orelse continue;
            appendCsv(&n.dns, ip);
            if (n.dns.len >= 32) break;
        }
    }

    fn setStatus(n: *Net, text: []const u8) void {
        n.status.set(text);
        n.changed = true;
    }
};

fn self(context: *anyopaque) *Net {
    return @ptrCast(@alignCast(context));
}

fn appendCsv(dst: *Text(64), part: []const u8) void {
    if (part.len == 0) return;
    if (dst.len == 0) return dst.set(part);
    if (dst.len + 2 + part.len > dst.bytes.len) return;
    const tail = std.fmt.bufPrint(dst.bytes[dst.len..], ", {s}", .{part}) catch return;
    dst.len += @intCast(tail.len);
}

fn onDevices(context: *anyopaque, output: []const u8) void {
    const n = self(context);
    n.busy = false;
    var prev_dev: Text(32) = .{};
    prev_dev.set(n.device.slice());
    const state = parseDevices(output);
    n.known = state.known;
    n.kind = state.kind;
    n.connection.set(state.connection);
    n.device.set(state.device);
    if (!prev_dev.eqlStr(n.device.slice())) {
        n.prev_sample_ns = 0;
        n.rx_bps = 0;
        n.tx_bps = 0;
    }
    if (n.known) {
        n.readLinkSpeed();
        _ = n.pool.run(&.{
            "nmcli", "-t", "-f",
            "GENERAL.DEVICE,GENERAL.HWADDR,GENERAL.MTU,IP4.ADDRESS,IP4.GATEWAY,IP4.DNS,IP6.ADDRESS",
            "device", "show",
        }, n, onDeviceDetails);
    } else {
        n.ip.len = 0;
        n.hwaddr.len = 0;
        n.mtu.len = 0;
        n.gateway.len = 0;
        n.dns.len = 0;
        n.ipv6.len = 0;
        n.vpn_dev.len = 0;
        n.vpn_ip.len = 0;
        n.link_speed.len = 0;
    }
    n.changed = true;
    if (n.kind == .wifi) n.scan();
    if (n.again) {
        n.again = false;
        n.refresh();
    }
}

fn onDeviceDetails(context: *anyopaque, output: []const u8) void {
    const n = self(context);
    const details = parseDeviceDetails(output, n.device.slice());
    n.ip.set(details.ip);
    n.hwaddr.len = @intCast(unescapeVal(details.hwaddr, &n.hwaddr.bytes).len);
    n.mtu.set(details.mtu);
    n.gateway.set(details.gateway);
    n.dns.set(details.dns.slice());
    n.ipv6.set(details.ipv6);
    n.vpn_dev.set(details.vpn_dev);
    n.vpn_ip.set(details.vpn_ip);
    if (n.kind != .none) n.readResolvDnsFallback();
    n.changed = true;
}

fn onPublicIp(context: *anyopaque, output: []const u8) void {
    const n = self(context);
    n.public_fetching = false;
    const trimmed = std.mem.trim(u8, output, " \r\n\t");
    if (isValidIpLiteral(trimmed)) {
        n.public_ip.set(trimmed);
        n.public_at_s = loop_mod.realtimeS();
    }
    n.changed = true;
}

fn isHexDigit(ch: u8) bool {
    return (ch >= '0' and ch <= '9') or (ch >= 'a' and ch <= 'f') or (ch >= 'A' and ch <= 'F');
}

fn isValidIpLiteral(s: []const u8) bool {
    if (s.len < 7 or s.len > 45) return false;
    var has_sep = false;
    for (s) |ch| {
        if (ch == '.' or ch == ':') {
            has_sep = true;
        } else if (!isHexDigit(ch)) {
            return false;
        }
    }
    return has_sep;
}

fn onRadio(context: *anyopaque, output: []const u8) void {
    const n = self(context);
    n.wifi_enabled = std.mem.startsWith(u8, std.mem.trim(u8, output, " \n"), "enabled");
    n.changed = true;
}

fn onList(context: *anyopaque, output: []const u8) void {
    const n = self(context);
    n.scanning = false;
    n.ap_n = parseAps(output, &n.aps);
    for (n.aps[0..n.ap_n]) |a| if (a.active) {
        n.signal = a.signal;
    };
    n.changed = true;
}

fn onAction(context: *anyopaque, _: []const u8) void {
    self(context).refresh();
}

fn onConnect(context: *anyopaque, output: []const u8) void {
    const n = self(context);
    if (std.mem.indexOf(
        u8,
        output,
        "successfully",
    ) != null) n.setStatus("") else n.setStatus(i18n.t("services.net.connect_failed"));
    n.refresh();
}

fn onMonitor(context: *anyopaque, _: []const u8) void {
    self(context).refresh();
}

pub const DeviceState = struct { known: bool = false, kind: Kind = .none, device: []const u8 = "", connection: []const u8 = "" };

pub fn parseDevices(text: []const u8) DeviceState {
    var out: DeviceState = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        var f = std.mem.splitScalar(u8, line, ':');
        const c0 = f.next() orelse continue;
        const c1 = f.next() orelse continue;
        const c2 = f.next() orelse continue;
        // Support both "DEVICE:TYPE:STATE:CONNECTION" and legacy "TYPE:STATE:CONNECTION".
        var dev: []const u8 = "";
        var kind: []const u8 = c0;
        var state: []const u8 = c1;
        var connection: []const u8 = c2;
        if (std.mem.eql(u8, c1, "ethernet") or std.mem.eql(u8, c1, "wifi") or std.mem.eql(u8, c1, "loopback") or std.mem.eql(u8, c1, "bridge") or std.mem.eql(u8, c1, "tun") or std.mem.eql(u8, c1, "wireguard")) {
            dev = c0;
            kind = c1;
            state = c2;
            connection = f.rest();
        }
        out.known = true;
        if (!std.mem.eql(u8, state, "connected")) continue;
        const k: Kind = if (std.mem.eql(u8, kind, "ethernet")) .ethernet else if (std.mem.eql(u8, kind, "wifi")) .wifi else continue;
        if (out.kind == .ethernet) continue;
        out.kind = k;
        out.device = dev;
        out.connection = connection;
    }
    return out;
}

pub const DeviceDetails = struct {
    ip: []const u8 = "",
    hwaddr: []const u8 = "",
    mtu: []const u8 = "",
    gateway: []const u8 = "",
    dns: Text(64) = .{},
    ipv6: []const u8 = "",
    vpn_dev: []const u8 = "",
    vpn_ip: []const u8 = "",
};

fn isVpnDevice(dev: []const u8) bool {
    return std.mem.startsWith(u8, dev, "tailscale") or
        std.mem.startsWith(u8, dev, "wg") or
        std.mem.startsWith(u8, dev, "tun") or
        std.mem.startsWith(u8, dev, "tap");
}

fn isLinkLocalV6(addr: []const u8) bool {
    return (addr.len >= 5 and std.ascii.eqlIgnoreCase(addr[0..5], "fe80:")) or std.mem.startsWith(u8, addr, "::1");
}

fn unescapeVal(val: []const u8, buf: []u8) []const u8 {
    var w: usize = 0;
    var i: usize = 0;
    while (i < val.len and w < buf.len) : (i += 1) {
        if (val[i] == '\\' and i + 1 < val.len) i += 1;
        buf[w] = val[i];
        w += 1;
    }
    return buf[0..w];
}

/// Parse terse `nmcli -t -f GENERAL.DEVICE,... device show` output for both
/// the primary device and any active VPN/Tailscale tunnel interface.
pub fn parseDeviceDetails(text: []const u8, primary_dev: []const u8) DeviceDetails {
    var out: DeviceDetails = .{};
    var cur_dev: []const u8 = "";
    var cur_is_primary = false;
    var cur_is_vpn = false;
    var primary_v6_global = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len == 0) {
            cur_dev = "";
            cur_is_primary = false;
            cur_is_vpn = false;
            continue;
        }
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const key = line[0..colon];
        const val = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (std.mem.eql(u8, key, "GENERAL.DEVICE")) {
            cur_dev = val;
            cur_is_primary = primary_dev.len > 0 and std.mem.eql(u8, cur_dev, primary_dev);
            cur_is_vpn = !cur_is_primary and isVpnDevice(cur_dev);
            continue;
        }
        if (val.len == 0 or std.mem.eql(u8, val, "--")) continue;

        if (cur_is_primary) {
            if (std.mem.eql(u8, key, "GENERAL.HWADDR") and out.hwaddr.len == 0) {
                out.hwaddr = val;
            } else if (std.mem.eql(u8, key, "GENERAL.MTU") and out.mtu.len == 0) {
                out.mtu = val;
            } else if (std.mem.startsWith(u8, key, "IP4.ADDRESS") and out.ip.len == 0) {
                out.ip = val;
            } else if (std.mem.eql(u8, key, "IP4.GATEWAY") and out.gateway.len == 0) {
                out.gateway = val;
            } else if (std.mem.startsWith(u8, key, "IP4.DNS")) {
                appendCsv(&out.dns, val);
            } else if (std.mem.startsWith(u8, key, "IP6.ADDRESS")) {
                const ll = isLinkLocalV6(val);
                if (!ll and !primary_v6_global) {
                    out.ipv6 = val;
                    primary_v6_global = true;
                } else if (out.ipv6.len == 0) {
                    out.ipv6 = val;
                }
            }
        } else if (cur_is_vpn and out.vpn_ip.len == 0) {
            if (std.mem.startsWith(u8, key, "IP4.ADDRESS")) {
                out.vpn_dev = cur_dev;
                out.vpn_ip = val;
            } else if (std.mem.startsWith(u8, key, "IP6.ADDRESS") and !isLinkLocalV6(val)) {
                out.vpn_dev = cur_dev;
                out.vpn_ip = val;
            }
        }
    }
    return out;
}

pub const NetCounters = struct { rx: u64, tx: u64 };

/// Parse RX and TX byte counters for `dev` from /proc/net/dev.
pub fn parseProcNetDev(text: []const u8, dev: []const u8) ?NetCounters {
    if (dev.len == 0) return null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const colon = std.mem.indexOfScalar(u8, raw, ':') orelse continue;
        const name = std.mem.trim(u8, raw[0..colon], " \t");
        if (!std.mem.eql(u8, name, dev)) continue;
        var it = std.mem.tokenizeAny(u8, raw[colon + 1 ..], " \t\r");
        const rx_s = it.next() orelse return null;
        const rx = std.fmt.parseInt(u64, rx_s, 10) catch return null;
        // Skip the other 7 RX columns (packets, errs, drop, fifo, frame, compressed, multicast).
        var skip: usize = 0;
        while (skip < 7) : (skip += 1) _ = it.next() orelse return null;
        const tx_s = it.next() orelse return null;
        const tx = std.fmt.parseInt(u64, tx_s, 10) catch return null;
        return .{ .rx = rx, .tx = tx };
    }
    return null;
}

/// Split one nmcli terse line at unescaped colons.
fn fields(line: []const u8, out: [][]const u8, scratch: []u8) usize {
    var n: usize = 0;
    var start: usize = 0;
    var w: usize = 0;
    var i: usize = 0;
    while (i < line.len and n < out.len) : (i += 1) {
        if (line[i] == '\\' and i + 1 < line.len) {
            i += 1;
            if (w < scratch.len) scratch[w] = line[i];
            w += 1;
            continue;
        }
        if (line[i] == ':') {
            out[n] = scratch[start..@min(w, scratch.len)];
            n += 1;
            start = @min(w, scratch.len);
            continue;
        }
        if (w < scratch.len) scratch[w] = line[i];
        w += 1;
    }
    if (n < out.len) {
        out[n] = scratch[start..@min(w, scratch.len)];
        n += 1;
    }
    return n;
}

pub fn parseAps(text: []const u8, out: []Ap) usize {
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var scratch: [256]u8 = undefined;
        var f: [4][]const u8 = undefined;
        if (fields(line, &f, &scratch) < 4) continue;
        const ssid = f[1];
        if (ssid.len == 0) continue;
        var dup = false;
        for (out[0..n]) |*a| if (std.mem.eql(u8, a.name(), ssid)) {
            dup = true;
            if (std.mem.eql(u8, f[0], "*")) a.active = true;
        };
        if (dup or n == out.len) continue;
        out[n] = .{
            .signal = std.fmt.parseInt(u8, f[2], 10) catch 0,
            .secure = f[3].len > 0 and !std.mem.eql(u8, f[3], "--"),
            .active = std.mem.eql(u8, f[0], "*"),
        };
        out[n].ssid.set(ssid);
        n += 1;
    }
    return n;
}

test "parse nmcli devices" {
    const s = parseDevices("wifi:connected:Home\\:5G\nethernet:unavailable:\nloopback:connected (externally):lo\n");
    try std.testing.expect(s.known);
    try std.testing.expectEqual(Kind.wifi, s.kind);
    const s2 = parseDevices("enp8s0:ethernet:connected:Wired connection 1\nwlan0:wifi:disconnected:\n");
    try std.testing.expectEqual(Kind.ethernet, s2.kind);
    try std.testing.expectEqualStrings("enp8s0", s2.device);
    try std.testing.expectEqualStrings("Wired connection 1", s2.connection);
}

test "parse nmcli access points" {
    var aps: [4]Ap = @splat(.{});
    const n = parseAps("*:Home\\:5G:82:WPA2\n :Cafe:40:\n :Home\\:5G:30:WPA2\n", &aps);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqualStrings("Home:5G", aps[0].name());
    try std.testing.expect(aps[0].active and aps[0].secure);
    try std.testing.expect(!aps[1].secure);
}

test "parse nmcli device details" {
    const text =
        \\GENERAL.DEVICE:eno1
        \\GENERAL.HWADDR:58:11:22:B6:1E:FA
        \\GENERAL.MTU:1500
        \\IP4.ADDRESS[1]:10.1.1.77/24
        \\IP4.GATEWAY:10.1.1.1
        \\IP4.DNS[1]:1.1.1.1
        \\IP4.DNS[2]:8.8.8.8
        \\IP6.ADDRESS[1]:fe80::5a11:22ff:feb6:1efa/64
        \\IP6.ADDRESS[2]:2406:2d40:3016:5900:5a11:22ff:feb6:1efa/64
        \\
        \\GENERAL.DEVICE:tailscale0
        \\GENERAL.HWADDR:
        \\GENERAL.MTU:1280
        \\IP4.ADDRESS[1]:100.121.101.50/32
        \\IP4.GATEWAY:
        \\IP6.ADDRESS[1]:fd7a:115c:a1e0::7a2d:6533/128
        \\
        \\GENERAL.DEVICE:lo
        \\GENERAL.MTU:65536
        \\IP4.ADDRESS[1]:127.0.0.1/8
    ;
    const d = parseDeviceDetails(text, "eno1");
    try std.testing.expectEqualStrings("58:11:22:B6:1E:FA", d.hwaddr);
    try std.testing.expectEqualStrings("1500", d.mtu);
    try std.testing.expectEqualStrings("10.1.1.77/24", d.ip);
    try std.testing.expectEqualStrings("10.1.1.1", d.gateway);
    try std.testing.expectEqualStrings("1.1.1.1, 8.8.8.8", d.dns.slice());
    try std.testing.expectEqualStrings("2406:2d40:3016:5900:5a11:22ff:feb6:1efa/64", d.ipv6);
    try std.testing.expectEqualStrings("tailscale0", d.vpn_dev);
    try std.testing.expectEqualStrings("100.121.101.50/32", d.vpn_ip);
}

test "parse /proc/net/dev" {
    const text =
        \\Inter-|   Receive                                                |  Transmit
        \\ face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
        \\    lo: 1568827805  225947    0    0    0     0          0         0 1568827805  225947    0    0    0     0       0          0
        \\  eno1: 16827580021 15201421    0    0    0     0          0      3206 7212334453 5239455    0    0    0     0       0          0
        \\tailscale0: 2176605   17643    0    0    0     0          0         0   904051   14313    0    0    0     0       0          0
    ;
    const c = parseProcNetDev(text, "eno1").?;
    try std.testing.expectEqual(@as(u64, 16827580021), c.rx);
    try std.testing.expectEqual(@as(u64, 7212334453), c.tx);
    try std.testing.expect(parseProcNetDev(text, "wlan9") == null);
}
