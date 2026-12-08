// Copyright (c) 2026 Calico contributors
// SPDX-License-Identifier: LicenseRef-Calico
//! The calculator of the launcher search field: a small expression parser
//! (recursive descent on f64) and the result format.
//!
//! Grammar (lowest precedence first):
//!   expr    := term (("+" | "-") term)*
//!   term    := unary (("*" | "/" | "%") unary | implicit unary)*
//!   unary   := ("-" | "+") unary | power
//!   power   := postfix ("^" unary)?          (right associative: 2^3^2 = 2^9)
//!   postfix := primary "%"*                  ("%" with no operand after it: percent)
//!   primary := number | "(" expr ")" | function "(" expr ")" | constant | "√" postfix
//! "×", "÷", "·", "−", "**" and the full-width forms of + - * / ^ % ( ) are
//! read as the ASCII operators. Implicit multiplication: "2pi", "3(4+1)",
//! "(1+1)(2+2)", "2sqrt(9)". Trigonometric functions use radians. log is
//! base 10, ln is base e.
const std = @import("std");

pub const Error = error{
    /// The text ends too early ("2+", "(1", "sqrt("): show no result.
    Incomplete,
    /// The text is not an expression ("abc", "2 3", "1..2").
    Invalid,
    DivisionByZero,
    /// No real result (sqrt(-1), log(0)) or the result is too large.
    Domain,
};

pub const Result = struct {
    value: f64,
    /// Operators, functions and percent signs in the expression. A plain
    /// number or constant ("42", "pi") has none: the launcher shows no
    /// result line for it.
    operations: u32,
};

const Func = enum { sqrt, sin, cos, tan, asin, acos, atan, log, ln, log2, abs, exp, floor, ceil, round };

const Token = union(enum) {
    number: f64,
    op: u8, // + - * / ^ % ( )
    func: Func,
    constant: f64,
    root, // √
    end,
};

const Lexer = struct {
    text: []const u8,
    i: usize = 0,

    fn next(l: *Lexer) Error!Token {
        while (l.i < l.text.len and (l.text[l.i] == ' ' or l.text[l.i] == '\t')) l.i += 1;
        if (l.i >= l.text.len) return .end;
        const t = l.text[l.i..];
        const ch = t[0];
        if (std.ascii.isDigit(ch) or ch == '.') return l.number();
        if (ch == '*' and t.len > 1 and t[1] == '*') {
            l.i += 2;
            return .{ .op = '^' };
        }
        switch (ch) {
            '+', '-', '*', '/', '^', '%', '(', ')' => {
                l.i += 1;
                return .{ .op = ch };
            },
            else => {},
        }
        if (std.ascii.isAlphabetic(ch)) {
            var end: usize = 0;
            while (end < t.len and std.ascii.isAlphabetic(t[end])) end += 1;
            var word: [8]u8 = undefined;
            if (end > word.len) return error.Invalid;
            const w = std.ascii.lowerString(&word, t[0..end]);
            l.i += end;
            if (std.meta.stringToEnum(Func, w)) |f| return .{ .func = f };
            if (std.mem.eql(u8, w, "pi")) return .{ .constant = std.math.pi };
            if (std.mem.eql(u8, w, "tau")) return .{ .constant = std.math.tau };
            if (std.mem.eql(u8, w, "e")) return .{ .constant = std.math.e };
            // A prefix of a function name ("sq", "co"): still typing.
            for (std.enums.values(Func)) |f| if (std.mem.startsWith(u8, @tagName(f), w)) return error.Incomplete;
            if (std.mem.startsWith(u8, "pi", w) or std.mem.startsWith(u8, "tau", w)) return error.Incomplete;
            return error.Invalid;
        }
        // Other characters: UTF-8 operator signs.
        const len = std.unicode.utf8ByteSequenceLength(ch) catch return error.Invalid;
        if (len > t.len) return error.Invalid;
        const cp = std.unicode.utf8Decode(t[0..len]) catch return error.Invalid;
        l.i += len;
        const op: u8 = switch (cp) {
            0x00D7, 0x00B7, 0x2217, 0x22C5, 0xFF0A => '*', // × · ∗ ⋅ ＊
            0x00F7, 0x2215, 0xFF0F => '/', // ÷ ∕ ／
            0x2212, 0xFF0D => '-', // − －
            0xFF0B => '+', // ＋
            0xFF3E => '^', // ＾
            0xFF05 => '%', // ％
            0xFF08 => '(', // （
            0xFF09 => ')', // ）
            0x03C0 => return .{ .constant = std.math.pi }, // π
            0x221A => return .root, // √
            else => return error.Invalid,
        };
        return .{ .op = op };
    }

    fn number(l: *Lexer) Error!Token {
        const t = l.text[l.i..];
        var end: usize = 0;
        var dots: u32 = 0;
        var digits: u32 = 0;
        while (end < t.len and (std.ascii.isDigit(t[end]) or t[end] == '.')) : (end += 1) {
            if (t[end] == '.') dots += 1 else digits += 1;
        }
        if (dots > 1) return error.Invalid;
        if (digits == 0) return error.Incomplete; // "." alone
        // Exponent: 1e3, 2.5E-4 (not "2e" = 2 × e, not "2exp(1)").
        if (end < t.len and (t[end] == 'e' or t[end] == 'E')) {
            var k = end + 1;
            if (k < t.len and (t[k] == '+' or t[k] == '-')) k += 1;
            if (k < t.len and std.ascii.isDigit(t[k])) {
                while (k < t.len and std.ascii.isDigit(t[k])) k += 1;
                end = k;
            }
        }
        const v = std.fmt.parseFloat(f64, t[0..end]) catch return error.Invalid;
        l.i += end;
        return .{ .number = v };
    }
};

const Parser = struct {
    lexer: Lexer,
    look: Token = .end,
    operations: u32 = 0,
    depth: u32 = 0,

    fn advance(p: *Parser) Error!void {
        p.look = try p.lexer.next();
    }

    fn isOp(p: *const Parser, op: u8) bool {
        return switch (p.look) {
            .op => |o| o == op,
            else => false,
        };
    }

    /// True when the look-ahead token can start an operand (implicit
    /// multiplication, binary "%").
    fn operandStart(p: *const Parser) bool {
        return switch (p.look) {
            .number, .func, .constant, .root => true,
            .op => |o| o == '(',
            .end => false,
        };
    }

    fn expr(p: *Parser) Error!f64 {
        p.depth += 1;
        defer p.depth -= 1;
        if (p.depth > 64) return error.Invalid;
        var v = try p.term();
        while (p.isOp('+') or p.isOp('-')) {
            const op = p.look.op;
            try p.advance();
            const r = try p.term();
            p.operations += 1;
            v = if (op == '+') v + r else v - r;
        }
        return v;
    }

    fn term(p: *Parser) Error!f64 {
        var v = try p.unary();
        while (true) {
            if (p.isOp('*') or p.isOp('/') or p.isOp('%')) {
                const op = p.look.op;
                try p.advance();
                const r = try p.unary();
                p.operations += 1;
                switch (op) {
                    '*' => v *= r,
                    '/' => {
                        if (r == 0) return error.DivisionByZero;
                        v /= r;
                    },
                    else => {
                        if (r == 0) return error.DivisionByZero;
                        v = @rem(v, r);
                    },
                }
            } else if (p.operandStart()) {
                const r = try p.unary();
                p.operations += 1;
                v *= r;
            } else break;
        }
        return v;
    }

    fn unary(p: *Parser) Error!f64 {
        if (p.isOp('-') or p.isOp('+')) {
            const neg = p.isOp('-');
            try p.advance();
            const v = try p.unary();
            if (neg) p.operations += 1;
            return if (neg) -v else v;
        }
        return p.power();
    }

    fn power(p: *Parser) Error!f64 {
        const base = try p.postfix();
        if (!p.isOp('^')) return base;
        try p.advance();
        const exponent = try p.unary();
        p.operations += 1;
        return std.math.pow(f64, base, exponent);
    }

    fn postfix(p: *Parser) Error!f64 {
        var v = try p.primary();
        while (p.isOp('%')) {
            // "a % b" is the remainder (term); "a%" alone is a percent.
            const save = p.lexer.i;
            const look = p.look;
            try p.advance();
            if (p.operandStart()) {
                p.lexer.i = save;
                p.look = look;
                break;
            }
            v /= 100;
            p.operations += 1;
        }
        return v;
    }

    fn primary(p: *Parser) Error!f64 {
        switch (p.look) {
            .end => return error.Incomplete,
            .number => |n| {
                try p.advance();
                return n;
            },
            .constant => |n| {
                try p.advance();
                return n;
            },
            .root => {
                try p.advance();
                const v = try p.postfix();
                p.operations += 1;
                if (v < 0) return error.Domain;
                return @sqrt(v);
            },
            .func => |f| {
                try p.advance();
                if (!p.isOp('(')) return if (p.look == .end) error.Incomplete else error.Invalid;
                const v = try p.group();
                p.operations += 1;
                return apply(f, v);
            },
            .op => |o| {
                if (o == '(') return p.group();
                return error.Invalid;
            },
        }
    }

    /// "(" expr ")"; the look-ahead is "(".
    fn group(p: *Parser) Error!f64 {
        try p.advance();
        const v = try p.expr();
        if (p.look == .end) return error.Incomplete;
        if (!p.isOp(')')) return error.Invalid;
        try p.advance();
        return v;
    }
};

fn apply(f: Func, v: f64) Error!f64 {
    return switch (f) {
        .sqrt => if (v < 0) error.Domain else @sqrt(v),
        .sin => @sin(v),
        .cos => @cos(v),
        .tan => @tan(v),
        .asin => if (v < -1 or v > 1) error.Domain else std.math.asin(v),
        .acos => if (v < -1 or v > 1) error.Domain else std.math.acos(v),
        .atan => std.math.atan(v),
        .log => if (v <= 0) error.Domain else std.math.log10(v),
        .ln => if (v <= 0) error.Domain else @log(v),
        .log2 => if (v <= 0) error.Domain else std.math.log2(v),
        .abs => @abs(v),
        .exp => @exp(v),
        .floor => @floor(v),
        .ceil => @ceil(v),
        .round => @round(v),
    };
}

/// Evaluate the text. Errors: see Error.
pub fn evaluate(text: []const u8) Error!Result {
    const trimmed = std.mem.trim(u8, text, " \t=");
    if (trimmed.len == 0) return error.Incomplete;
    var p: Parser = .{ .lexer = .{ .text = trimmed } };
    try p.advance();
    const v = try p.expr();
    if (p.look != .end) return error.Invalid;
    if (std.math.isNan(v) or std.math.isInf(v)) return error.Domain;
    return .{ .value = v, .operations = p.operations };
}

/// The value of an expression for the launcher: null when the text is not
/// a complete expression with at least one operation.
pub fn quick(text: []const u8) ?f64 {
    const r = evaluate(text) catch return null;
    if (r.operations == 0) return null;
    return r.value;
}

/// The result text: at most 12 significant digits, no trailing zeros;
/// scientific notation ("1.5e+20") for very large and very small values.
pub fn format(buffer: []u8, value: f64) []const u8 {
    if (std.math.isNan(value)) return "NaN";
    if (std.math.isInf(value)) return if (value > 0) "∞" else "-∞";
    var v = value;
    if (v == 0) return "0";
    const mag = @abs(v);
    if (mag >= 1e15 or mag < 1e-9) {
        // d.ddddddddde±x
        var exp10: i32 = @intFromFloat(@floor(std.math.log10(mag)));
        var mant = v / std.math.pow(f64, 10, @floatFromInt(exp10));
        mant = @round(mant * 1e9) / 1e9;
        if (@abs(mant) >= 10) {
            mant /= 10;
            exp10 += 1;
        }
        var mb: [48]u8 = undefined;
        const m = trimZeros(std.fmt.bufPrint(&mb, "{d:.9}", .{mant}) catch return "?");
        const sign: []const u8 = if (exp10 < 0) "-" else "+";
        return std.fmt.bufPrint(buffer, "{s}e{s}{d}", .{ m, sign, @abs(exp10) }) catch "?";
    }
    const digits: i32 = 12;
    const lead: i32 = @intFromFloat(@floor(std.math.log10(mag)));
    const decimals: usize = @intCast(std.math.clamp(digits - 1 - lead, 0, 15));
    // Round first so that 0.1 + 0.2 prints 0.3.
    const k = std.math.pow(f64, 10, @floatFromInt(decimals));
    v = @round(v * k) / k;
    if (v == 0) return "0";
    const text = std.fmt.bufPrint(buffer, "{d:.[1]}", .{ v, decimals }) catch return "?";
    return trimZeros(text);
}

fn trimZeros(text: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, text, '.') == null) return text;
    var end = text.len;
    while (end > 0 and text[end - 1] == '0') end -= 1;
    if (end > 0 and text[end - 1] == '.') end -= 1;
    return text[0..end];
}

// --- tests --------------------------------------------------------------------

fn expectValue(text: []const u8, want: f64) !void {
    const r = try evaluate(text);
    try std.testing.expectApproxEqRel(want, r.value, 1e-12);
}

test "precedence and associativity" {
    try expectValue("2+3*4^2", 50);
    try expectValue("2*3+4", 10);
    try expectValue("(2+3)*4", 20);
    try expectValue("10-4-3", 3);
    try expectValue("100/10/5", 2);
    try expectValue("2^3^2", 512);
    try expectValue("2**3", 8);
    try expectValue("7%3", 1);
    try expectValue("2^-1", 0.5);
}

test "unary minus" {
    try expectValue("-3+5", 2);
    try expectValue("-2^2", -4);
    try expectValue("(-2)^2", 4);
    try expectValue("3--2", 5);
    try expectValue("-(-(4))", 4);
    try expectValue("2*-3", -6);
    try expectValue("+5", 5);
}

test "functions, constants and other signs" {
    try expectValue("sqrt(2)*10", 14.142135623730951);
    try expectValue("sin(pi/2)", 1);
    try expectValue("cos(0)+tan(0)", 1);
    try expectValue("log(1000)", 3);
    try expectValue("ln(e)", 1);
    try expectValue("abs(-7.5)", 7.5);
    try expectValue("2pi", 2 * std.math.pi);
    try expectValue("3(4+1)", 15);
    try expectValue("(1+1)(2+2)", 8);
    try expectValue("6×7", 42);
    try expectValue("84÷2", 42);
    try expectValue("（1＋2）×3", 9);
    try expectValue("√16+1", 5);
    try expectValue("π", std.math.pi);
    try expectValue("1.5e3+1", 1501);
    try expectValue(".5+.25", 0.75);
    try expectValue("200*15%", 30);
    try expectValue("50%", 0.5);
    try expectValue("SQRT(9)", 3);
    try expectValue(" 1 + 2 = ", 3);
}

test "operation count" {
    try std.testing.expectEqual(@as(u32, 0), (try evaluate("42")).operations);
    try std.testing.expectEqual(@as(u32, 0), (try evaluate("pi")).operations);
    try std.testing.expect(quick("42") == null);
    try std.testing.expect(quick("e") == null);
    try std.testing.expectEqual(@as(?f64, -5), quick("-5"));
    try std.testing.expectEqual(@as(?f64, 3), quick("sqrt(9)"));
}

test "errors" {
    try std.testing.expectError(error.DivisionByZero, evaluate("1/0"));
    try std.testing.expectError(error.DivisionByZero, evaluate("5%0"));
    try std.testing.expectError(error.DivisionByZero, evaluate("1/(2-2)"));
    try std.testing.expectError(error.Incomplete, evaluate("2+"));
    try std.testing.expectError(error.Incomplete, evaluate("(1+2"));
    try std.testing.expectError(error.Incomplete, evaluate("sqrt("));
    try std.testing.expectError(error.Incomplete, evaluate("sq"));
    try std.testing.expectError(error.Incomplete, evaluate("2*"));
    try std.testing.expectError(error.Incomplete, evaluate(""));
    try std.testing.expectError(error.Invalid, evaluate("1..2"));
    try std.testing.expectError(error.Invalid, evaluate("firefox"));
    try std.testing.expectError(error.Invalid, evaluate("2+3)"));
    try std.testing.expectError(error.Invalid, evaluate("*3"));
    try std.testing.expectError(error.Invalid, evaluate("1 # 2"));
    try std.testing.expectError(error.Invalid, evaluate("sqrt 4"));
    try std.testing.expectError(error.Domain, evaluate("sqrt(-1)"));
    try std.testing.expectError(error.Domain, evaluate("ln(0)"));
    try std.testing.expectError(error.Domain, evaluate("10^400"));
    try std.testing.expect(quick("term") == null);
    try std.testing.expect(quick("1/0") == null);
    var deep: [300]u8 = @splat('(');
    try std.testing.expectError(error.Invalid, evaluate(&deep));
}

test "format" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("50", format(&b, 50));
    try std.testing.expectEqualStrings("0.3", format(&b, 0.1 + 0.2));
    try std.testing.expectEqualStrings("14.1421356237", format(&b, 14.142135623730951));
    try std.testing.expectEqualStrings("-2.5", format(&b, -2.5));
    try std.testing.expectEqualStrings("0", format(&b, 0));
    try std.testing.expectEqualStrings("0", format(&b, -0.0));
    try std.testing.expectEqualStrings("1099511627776", format(&b, 1099511627776));
    try std.testing.expectEqualStrings("0.333333333333", format(&b, 1.0 / 3.0));
    try std.testing.expectEqualStrings("1e+20", format(&b, 1e20));
    try std.testing.expectEqualStrings("1.5e+20", format(&b, 1.5e20));
    try std.testing.expectEqualStrings("-1.23456789e+30", format(&b, -1.23456789e30));
    try std.testing.expectEqualStrings("2.5e-10", format(&b, 2.5e-10));
    try std.testing.expectEqualStrings("0.000001", format(&b, 1e-6));
    try std.testing.expectEqualStrings("1", format(&b, 0.9999999999999999));
}
