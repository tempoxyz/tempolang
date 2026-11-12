//! Zig backend: straight-line, allocation-free Zig from a checked program.
//!
//! Each operation becomes one function over a store passed as anytype, with
//! get(Var, Address, Address) u256 and set(Var, Address, Address, u256). The
//! function asserts the scalar invariants on entry and exit, snapshots the
//! touched entries of every summed map, and asserts the conservation frame:
//! the change over the distinct touched entries equals the change of the
//! scalar. Distinctness is decided at run time with straight-line key
//! comparisons. The checker proved every + and - in range; Zig's checked
//! arithmetic (Debug, ReleaseSafe) keeps that as a run-time assertion too.
//! Only call generate on a program the checker accepted: the generated code
//! relies on its checks-before-effects rule for atomic reverts.

const std = @import("std");
const ast = @import("ast.zig");

const Allocator = std.mem.Allocator;

const Gen = struct {
    arena: Allocator,
    prog: *const ast.Program,
    op: *const ast.Op = undefined,
    out: std.ArrayList(u8) = .empty,
    indent: usize = 0,

    fn line(g: *Gen, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        for (0..g.indent) |_| try g.out.appendSlice(g.arena, "    ");
        try g.out.print(g.arena, fmt, args);
        try g.out.append(g.arena, '\n');
    }

    fn str(g: *Gen, comptime fmt: []const u8, args: anytype) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(g.arena, fmt, args);
    }

    fn get(g: *Gen, state: u8, k0: []const u8, k1: []const u8) Allocator.Error![]const u8 {
        return g.str("s.get(.{s}, {s}, {s})", .{ g.prog.states[state].name, k0, k1 });
    }

    fn mapGet(g: *Gen, m: ast.MapRef) Allocator.Error![]const u8 {
        const k1 = if (m.k1 == ast.no_key) "0" else g.op.params[m.k1].name;
        return g.get(m.state, g.op.params[m.k0].name, k1);
    }

    fn expr(g: *Gen, id: ast.ExprId) Allocator.Error![]const u8 {
        return switch (g.prog.exprs[id]) {
            .lit => |v| if (v == std.math.maxInt(u256))
                "@as(u256, std.math.maxInt(u256))"
            else if (v == std.math.maxInt(u128))
                "@as(u256, std.math.maxInt(u128))"
            else
                g.str("@as(u256, {d})", .{v}),
            .param => |p| g.op.params[p].name,
            .local => |l| g.op.locals[l],
            .scalar => |s| g.get(s, "0", "0"),
            .map => |m| g.mapGet(m),
            .add => |lr| g.str("({s} + {s})", .{ try g.expr(lr[0]), try g.expr(lr[1]) }),
            .sub => |lr| g.str("({s} - {s})", .{ try g.expr(lr[0]), try g.expr(lr[1]) }),
        };
    }

    /// Invariant expressions are integers: evaluate them in i512.
    fn invExpr(g: *Gen, id: ast.ExprId) Allocator.Error![]const u8 {
        return switch (g.prog.exprs[id]) {
            .lit => |v| g.str("@as(i512, {d})", .{v}),
            .scalar => |s| g.str("@as(i512, {s})", .{try g.get(s, "0", "0")}),
            .add => |lr| g.str("({s} + {s})", .{ try g.invExpr(lr[0]), try g.invExpr(lr[1]) }),
            .sub => |lr| g.str("({s} - {s})", .{ try g.invExpr(lr[0]), try g.invExpr(lr[1]) }),
            .param, .local, .map => unreachable,
        };
    }

    fn cond(g: *Gen, c: ast.Cond) Allocator.Error![]const u8 {
        var parts: std.ArrayList(u8) = .empty;
        for (c, 0..) |a, i| {
            if (i > 0) try parts.appendSlice(g.arena, " and ");
            const open = if (c.len > 1) "(" else "";
            const close = if (c.len > 1) ")" else "";
            switch (a) {
                .addr => |x| try parts.print(g.arena, "{s}{s} {s} {s}{s}", .{ open, g.op.params[x.a].name, if (x.eq) "==" else "!=", g.op.params[x.b].name, close }),
                .cmp => |x| try parts.print(g.arena, "{s}{s} {s} {s}{s}", .{ open, try g.expr(x.l), x.op.symbol(), try g.expr(x.r), close }),
            }
        }
        return parts.items;
    }

    fn stmts(g: *Gen, list: []const ast.Stmt) Allocator.Error!void {
        for (list) |*s| {
            switch (s.kind) {
                .require => |r| {
                    try g.line("// {s}", .{s.text});
                    try g.line("if (!({s})) return error.{s};", .{ try g.cond(r.cond), r.err });
                },
                .let => |l| {
                    try g.line("// {s}", .{s.text});
                    try g.line("const {s}: u256 = {s};", .{ g.op.locals[l.local], try g.expr(l.expr) });
                    if (!usesLocal(g.prog, g.op.body, l.local)) try g.line("_ = {s};", .{g.op.locals[l.local]});
                },
                .assign => |a| {
                    try g.line("// {s}", .{s.text});
                    const cur = switch (a.target) {
                        .scalar => |st| try g.get(st, "0", "0"),
                        .map => |m| try g.mapGet(m),
                    };
                    const rhs = try g.expr(a.expr);
                    const value = switch (a.op) {
                        .set => rhs,
                        .add => try g.str("{s} + {s}", .{ cur, rhs }),
                        .sub => try g.str("{s} - {s}", .{ cur, rhs }),
                    };
                    const keys = switch (a.target) {
                        .scalar => |st| try g.str(".{s}, 0, 0", .{g.prog.states[st].name}),
                        .map => |m| try g.str(".{s}, {s}, {s}", .{
                            g.prog.states[m.state].name,
                            g.op.params[m.k0].name,
                            if (m.k1 == ast.no_key) "0" else g.op.params[m.k1].name,
                        }),
                    };
                    try g.line("s.set({s}, {s});", .{ keys, value });
                },
                .if_ => |b| {
                    try g.line("// {s}", .{s.text});
                    try g.line("if ({s}) {{", .{try g.cond(b.cond)});
                    g.indent += 1;
                    try g.stmts(b.then);
                    g.indent -= 1;
                    if (b.else_.len > 0) {
                        try g.line("}} else {{", .{});
                        g.indent += 1;
                        try g.stmts(b.else_);
                        g.indent -= 1;
                    }
                    try g.line("}}", .{});
                },
            }
        }
    }
};

fn usesLocalExpr(prog: *const ast.Program, id: ast.ExprId, local: u8) bool {
    return switch (prog.exprs[id]) {
        .local => |l| l == local,
        .add, .sub => |lr| usesLocalExpr(prog, lr[0], local) or usesLocalExpr(prog, lr[1], local),
        else => false,
    };
}

fn usesParamExpr(prog: *const ast.Program, id: ast.ExprId, p: u8) bool {
    return switch (prog.exprs[id]) {
        .param => |x| x == p,
        .map => |m| m.k0 == p or m.k1 == p,
        .add, .sub => |lr| usesParamExpr(prog, lr[0], p) or usesParamExpr(prog, lr[1], p),
        else => false,
    };
}

fn condUses(prog: *const ast.Program, c: ast.Cond, comptime f: anytype, x: u8, is_param: bool) bool {
    for (c) |a| switch (a) {
        .addr => |y| if (is_param and (y.a == x or y.b == x)) return true,
        .cmp => |y| if (f(prog, y.l, x) or f(prog, y.r, x)) return true,
    };
    return false;
}

fn usesLocal(prog: *const ast.Program, body: []const ast.Stmt, local: u8) bool {
    for (body) |s| switch (s.kind) {
        .require => |r| if (condUses(prog, r.cond, usesLocalExpr, local, false)) return true,
        .let => |l| if (usesLocalExpr(prog, l.expr, local)) return true,
        .assign => |a| if (usesLocalExpr(prog, a.expr, local)) return true,
        .if_ => |b| if (condUses(prog, b.cond, usesLocalExpr, local, false) or usesLocal(prog, b.then, local) or usesLocal(prog, b.else_, local)) return true,
    };
    return false;
}

fn usesParam(prog: *const ast.Program, body: []const ast.Stmt, p: u8) bool {
    for (body) |s| switch (s.kind) {
        .require => |r| if (condUses(prog, r.cond, usesParamExpr, p, true)) return true,
        .let => |l| if (usesParamExpr(prog, l.expr, p)) return true,
        .assign => |a| {
            if (usesParamExpr(prog, a.expr, p)) return true;
            switch (a.target) {
                .map => |m| if (m.k0 == p or m.k1 == p) return true,
                .scalar => {},
            }
        },
        .if_ => |b| if (condUses(prog, b.cond, usesParamExpr, p, true) or usesParam(prog, b.then, p) or usesParam(prog, b.else_, p)) return true,
    };
    return false;
}

const KeyPair = struct { k0: u8, k1: u8 };

/// The distinct key tuples op writes in map m, on any path.
fn writtenKeys(arena: Allocator, body: []const ast.Stmt, m: u8, out: *std.ArrayList(KeyPair)) Allocator.Error!void {
    for (body) |s| switch (s.kind) {
        .assign => |a| switch (a.target) {
            .map => |r| if (r.state == m) {
                const kp: KeyPair = .{ .k0 = r.k0, .k1 = r.k1 };
                for (out.items) |x| {
                    if (std.meta.eql(x, kp)) break;
                } else try out.append(arena, kp);
            },
            .scalar => {},
        },
        .if_ => |b| {
            try writtenKeys(arena, b.then, m, out);
            try writtenKeys(arena, b.else_, m, out);
        },
        else => {},
    };
}

fn writesScalar(body: []const ast.Stmt, st: u8) bool {
    for (body) |s| switch (s.kind) {
        .assign => |a| switch (a.target) {
            .scalar => |x| if (x == st) return true,
            .map => {},
        },
        .if_ => |b| if (writesScalar(b.then, st) or writesScalar(b.else_, st)) return true,
        else => {},
    };
    return false;
}

pub fn generate(arena: Allocator, prog: *const ast.Program, source_name: []const u8) Allocator.Error![]const u8 {
    var g: Gen = .{ .arena = arena, .prog = prog };
    try g.line("//! Generated by tlc (tl-ledger v0) from {s}. Do not edit.", .{source_name});
    try g.line("//!", .{});
    try g.line("//! Straight-line, allocation-free operations over a store with", .{});
    try g.line("//! get(Var, Address, Address) u256 and set(Var, Address, Address, u256).", .{});
    try g.line("//! The checker proved every + and - in range and every invariant preserved;", .{});
    try g.line("//! the assertions below check the same at run time.", .{});
    try g.line("", .{});
    try g.line("const std = @import(\"std\");", .{});
    try g.line("const assert = std.debug.assert;", .{});
    try g.line("", .{});
    try g.line("pub const Address = u160;", .{});
    try g.line("", .{});
    try g.line("pub const Var = enum(u8) {{", .{});
    for (prog.states) |st| try g.line("    {s},", .{st.name});
    try g.line("}};", .{});
    try g.line("", .{});
    try g.line("/// Keys per variable: 0 scalar, 1 map[address], 2 map[address][address].", .{});
    {
        var ks: std.ArrayList(u8) = .empty;
        for (prog.states, 0..) |st, i| {
            if (i > 0) try ks.appendSlice(arena, ", ");
            try ks.print(arena, "{d}", .{st.kind.keys()});
        }
        try g.line("pub const var_keys = [_]u8{{ {s} }};", .{ks.items});
    }
    try g.line("", .{});
    {
        var names: std.ArrayList([]const u8) = .empty;
        for (prog.ops) |op| try collectErrors(arena, op.body, &names);
        var es: std.ArrayList(u8) = .empty;
        for (names.items, 0..) |n, i| {
            if (i > 0) try es.appendSlice(arena, ", ");
            try es.appendSlice(arena, n);
        }
        try g.line("pub const Error = error{{ {s} }};", .{es.items});
    }
    try g.line("", .{});
    try g.line("pub const Op = enum(u8) {{", .{});
    for (prog.ops) |op| try g.line("    {s},", .{op.name});
    try g.line("}};", .{});
    try g.line("", .{});

    // Scalar invariants.
    try g.line("/// Scalar invariants, read as integers.", .{});
    try g.line("pub fn assert_invariants(s: anytype) void {{", .{});
    g.indent += 1;
    var any_scalar = false;
    for (prog.invariants) |inv| {
        const c = switch (inv.kind) {
            .scalar => |c| c,
            .conserve => continue,
        };
        any_scalar = true;
        try g.line("// {s}: {s}", .{ inv.name, inv.text });
        for (c) |a| try g.line("assert({s} {s} {s});", .{ try g.invExpr(a.cmp.l), a.cmp.op.symbol(), try g.invExpr(a.cmp.r) });
    }
    if (!any_scalar) try g.line("_ = s;", .{});
    g.indent -= 1;
    try g.line("}}", .{});

    for (prog.ops) |*op| {
        g.op = op;
        try g.line("", .{});
        var sig: std.ArrayList(u8) = .empty;
        var doc: std.ArrayList(u8) = .empty;
        for (op.params, 0..) |p, i| {
            try sig.print(arena, ", {s}: {s}", .{ p.name, if (p.ty == .address) "Address" else "u256" });
            if (i > 0) try doc.appendSlice(arena, ", ");
            try doc.print(arena, "{s}: {s}", .{ p.name, @tagName(p.ty) });
        }
        try g.line("/// {s}({s})", .{ op.name, doc.items });
        try g.line("pub fn {s}(s: anytype{s}) Error!void {{", .{ op.name, sig.items });
        g.indent += 1;
        for (op.params, 0..) |p, i| {
            if (!usesParam(prog, op.body, @intCast(i))) try g.line("_ = {s};", .{p.name});
        }
        try g.line("assert_invariants(s);", .{});

        // Conservation frames: snapshot what the op may write.
        const Frame = struct { inv: *const ast.Invariant, map: u8, scalar: u8, keys: []const KeyPair };
        var frames: std.ArrayList(Frame) = .empty;
        for (prog.invariants) |*inv| {
            const cons = switch (inv.kind) {
                .conserve => |c| c,
                .scalar => continue,
            };
            var keys: std.ArrayList(KeyPair) = .empty;
            try writtenKeys(arena, op.body, cons.map, &keys);
            if (keys.items.len == 0 and !writesScalar(op.body, cons.scalar)) continue;
            try frames.append(arena, .{ .inv = inv, .map = cons.map, .scalar = cons.scalar, .keys = keys.items });
            try g.line("// Frame for {s}: {s}.", .{ inv.name, inv.text });
            for (keys.items, 0..) |k, i| {
                try g.line("const pre_{s}_{d}: u256 = {s};", .{ inv.name, i, try g.mapGet(.{ .state = cons.map, .k0 = k.k0, .k1 = k.k1 }) });
            }
            try g.line("const pre_{s}_total: u256 = {s};", .{ inv.name, try g.get(cons.scalar, "0", "0") });
        }

        try g.stmts(op.body);

        for (frames.items) |fr| {
            try g.line("// {s}: the change over distinct touched entries equals the change of {s}.", .{ fr.inv.name, prog.states[fr.scalar].name });
            var sum: std.ArrayList(u8) = .empty;
            try sum.appendSlice(arena, "0");
            for (fr.keys, 0..) |k, i| {
                const term = try g.str("(@as(i512, {s}) - pre_{s}_{d})", .{ try g.mapGet(.{ .state = fr.map, .k0 = k.k0, .k1 = k.k1 }), fr.inv.name, i });
                // Count each distinct key tuple once.
                var dup: std.ArrayList(u8) = .empty;
                for (fr.keys[0..i], 0..) |e, j| {
                    if (j > 0) try dup.appendSlice(arena, " or ");
                    if (k.k1 == ast.no_key) {
                        try dup.print(arena, "{s} == {s}", .{ op.params[k.k0].name, op.params[e.k0].name });
                    } else {
                        try dup.print(arena, "({s} == {s} and {s} == {s})", .{ op.params[k.k0].name, op.params[e.k0].name, op.params[k.k1].name, op.params[e.k1].name });
                    }
                }
                if (i == 0) {
                    try sum.print(arena, " + {s}", .{term});
                } else {
                    try sum.print(arena, " + (if ({s}) 0 else {s})", .{ dup.items, term });
                }
            }
            try g.line("{{", .{});
            g.indent += 1;
            try g.line("const delta: i512 = {s};", .{sum.items});
            try g.line("assert(delta == @as(i512, {s}) - pre_{s}_total);", .{ try g.get(fr.scalar, "0", "0"), fr.inv.name });
            g.indent -= 1;
            try g.line("}}", .{});
        }
        try g.line("assert_invariants(s);", .{});
        g.indent -= 1;
        try g.line("}}", .{});
    }

    // Dispatch by operation, for harnesses.
    try g.line("", .{});
    try g.line("/// Run op with its arguments as u256 words (addresses must fit in 160 bits).", .{});
    try g.line("pub fn dispatch(s: anytype, op: Op, args: []const u256) Error!void {{", .{});
    g.indent += 1;
    try g.line("switch (op) {{", .{});
    g.indent += 1;
    for (prog.ops) |op| {
        var call: std.ArrayList(u8) = .empty;
        for (op.params, 0..) |p, i| {
            if (p.ty == .address) try call.print(arena, ", @intCast(args[{d}])", .{i}) else try call.print(arena, ", args[{d}]", .{i});
        }
        try g.line(".{s} => {{", .{op.name});
        try g.line("    assert(args.len == {d});", .{op.params.len});
        try g.line("    return {s}(s{s});", .{ op.name, call.items });
        try g.line("}},", .{});
    }
    g.indent -= 1;
    try g.line("}}", .{});
    g.indent -= 1;
    try g.line("}}", .{});
    return g.out.items;
}

fn collectErrors(arena: Allocator, body: []const ast.Stmt, names: *std.ArrayList([]const u8)) Allocator.Error!void {
    for (body) |s| switch (s.kind) {
        .require => |r| {
            for (names.items) |n| {
                if (std.mem.eql(u8, n, r.err)) break;
            } else try names.append(arena, r.err);
        },
        .if_ => |b| {
            try collectErrors(arena, b.then, names);
            try collectErrors(arena, b.else_, names);
        },
        else => {},
    };
}
