// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
const std = @import("std");
const zlinter = @import("zlinter");
const Ast = std.zig.Ast;

pub const Config = struct {
    severity: zlinter.rules.LintProblemSeverity = .@"error",
};

const Ban = struct { name: []const u8, receiver: ?[]const u8 = null };

const bans = [_]Ban{
    .{ .name = "@memcpy" },
    .{ .name = "@memmove" },
    .{ .name = "dupe" },
    .{ .name = "dupeZ" },
    .{ .name = "dupeSentinel" },
    .{ .name = "clone" },
    .{ .name = "copyForwards" },
    .{ .name = "copyBackwards" },
    .{ .name = "appendSlice" },
    .{ .name = "appendSliceAssumeCapacity" },
    .{ .name = "insertSlice" },
    .{ .name = "allocPrint" },
    .{ .name = "allocPrintSentinel" },
    .{ .name = "replaceOwned" },
    .{ .name = "concat", .receiver = "mem" },
    .{ .name = "concatWithSentinel", .receiver = "mem" },
    .{ .name = "join", .receiver = "mem" },
    .{ .name = "join", .receiver = "path" },
    .{ .name = "joinZ", .receiver = "mem" },
    .{ .name = "joinZ", .receiver = "path" },
};

pub fn buildRule(options: zlinter.rules.RuleOptions) zlinter.rules.LintRule {
    _ = options;
    return .{ .rule_id = "zero_copy", .run = &run };
}

fn banned(tree: Ast, node: Ast.Node.Index) ?[]const u8 {
    var buffer: [1]Ast.Node.Index = undefined;
    var receiver: ?[]const u8 = null;
    const name = switch (tree.nodeTag(node)) {
        .builtin_call, .builtin_call_comma, .builtin_call_two, .builtin_call_two_comma => {
            return pick(tree.tokenSlice(tree.nodeMainToken(node)), null);
        },
        .assign => return deref(tree, tree.nodeData(node).node_and_node[1]),
        .simple_var_decl, .local_var_decl, .aligned_var_decl, .global_var_decl => {
            return deref(tree, tree.fullVarDecl(node).?.ast.init_node.unwrap() orelse return null);
        },
        else => blk: {
            const call = tree.fullCall(&buffer, node) orelse return null;
            const callee = call.ast.fn_expr;
            const last = tree.lastToken(callee);
            if (tree.nodeTag(callee) == .field_access) receiver = tree.tokenSlice(last - 2);
            break :blk tree.tokenSlice(last);
        },
    };
    return pick(name, receiver);
}

fn pick(name: []const u8, receiver: ?[]const u8) ?[]const u8 {
    for (bans) |ban| {
        if (!std.mem.eql(u8, ban.name, name)) continue;
        const want = ban.receiver orelse return name;
        if (std.mem.eql(u8, want, receiver orelse continue)) return name;
    }
    return null;
}

fn deref(tree: Ast, value: Ast.Node.Index) ?[]const u8 {
    return if (tree.nodeTag(value) == .deref) "a by-value .* read" else null;
}

fn run(
    rule: zlinter.rules.LintRule,
    session: *zlinter.session.LintSession,
    doc: *const zlinter.session.LintDocument,
    options: zlinter.rules.RunOptions,
) zlinter.rules.RunError!?zlinter.results.LintResult {
    const config = options.getConfig(Config);
    if (config.severity == .off) return null;
    const arena = session.runtime.sessionArena();
    const tree = doc.tree(session);
    var problems: std.ArrayList(zlinter.results.LintProblem) = .empty;
    for (0..tree.nodes.len) |index| {
        const node: Ast.Node.Index = @fromBackingInt(@intCast(index));
        const name = banned(tree, node) orelse continue;
        if (doc.isEnclosedInTestBlock(session, node)) continue;
        try problems.append(arena, .{
            .rule_id = rule.rule_id,
            .severity = config.severity,
            .start = .startOfNode(tree, node),
            .end = .endOfNode(tree, node),
            .message = try std.fmt.allocPrint(arena, "{s} copies data; borrow it instead", .{name}),
        });
    }
    if (problems.items.len == 0) return null;
    return try zlinter.results.LintResult.init(doc.file_id, try problems.toOwnedSlice(arena));
}
