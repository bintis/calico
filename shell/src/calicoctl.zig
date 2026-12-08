// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! calicoctl: the control CLI of the shell. It has no GPU dependencies.
//! Run "calicoctl help" for the namespaces and "calicoctl help NAMESPACE"
//! for the commands of one namespace.
const std = @import("std");
const client = @import("ctl/client.zig");

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const runtime = init.environ_map.get("XDG_RUNTIME_DIR") orelse "/tmp";
    return client.run(arena, "calicoctl", runtime, args[1..]);
}

test {
    _ = client;
}
