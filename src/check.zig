//! The tl-ledger checker. It rejects a program unless, for every operation,
//! every alias case of its address parameters and every path:
//!
//! - every subtraction provably stays >= 0 and every addition provably stays
//!   <= max_u256, given the path's requires and branch conditions, the
//!   declared invariants on the pre-state, and the bounds the conservation
//!   invariants imply (distinct entries of a summed map add up to at most the
//!   scalar, because entries are non-negative);
//! - every invariant holds on the post-state: linear scalar invariants are
//!   proved from the same facts, and for sum(m) == s the symbolic change of
//!   sum(m) over the touched entries must equal the change of s;
//! - no require follows a state write, so a revert never leaves partial
//!   writes (atomic by construction);
//! - every invariant holds in the all-zero genesis state.
//!
//! Alias cases are the set partitions of the operation's address parameters:
//! in each, parameters in one class are the same address and parameters in
//! different classes are different addresses, so map entries are exactly
//! identified. Proofs go through prover.zig, which is sound and gives up
//! (rejects) rather than guess.

const std = @import("std");
const ast = @import("ast.zig");
const parse = @import("parse.zig");
const prover = @import("prover.zig");
const diag_mod = @import("diag.zig");

const Allocator = std.mem.Allocator;
const Diag = diag_mod.Diag;
const Lin = prover.Lin;
const Num = prover.Num;

pub const max_facts = 64;
pub const max_entries = 16;
pub const max_path = 16;

const max_u256: Num = std.math.maxInt(u256);

const AtomKind = union(enum) {
    param: u8,
    scalar: u8,
    map: Key,
};

const Key = struct { state: u8, k0: u8, k1: u8 };

const Entry = struct {
    key: Key,
    atom: u8,
    value: Lin,
};

const PathStep = struct { stmt: *const ast.Stmt, taken: bool };

const Ctx = struct {
    n_atoms: u8 = 0,
    atoms: [prover.max_vars]AtomKind = undefined,
    n_facts: u8 = 0,
    facts: [max_facts]Lin = undefined,
    param_atom: [parse.max_params]?u8 = @splat(null),
    scalar_atom: [parse.max_states]u8 = undefined,
    scalars: [parse.max_states]Lin = undefined,
    n_entries: u8 = 0,
    entries: [max_entries]Entry = undefined,
    locals: [parse.max_locals]Lin = undefined,
    effected: bool = false,
    n_path: u8 = 0,
    path: [max_path]PathStep = undefined,
};

pub const Stats = struct {
    ops: usize = 0,
    alias_cases: usize = 0,
    paths: usize = 0,
    obligations: usize = 0,
};

pub const Result = struct {
    diags: []const Diag,
    stats: Stats,

    pub fn ok(r: Result) bool {
        return r.diags.len == 0;
    }
};

const Error = error{ Rejected, OutOfMemory };

const CmpEval = struct { op: ast.CmpOp, l: Lin, r: Lin };

const CondEval = struct {
    static_false: bool = false,
    n: u8 = 0,
    cmps: [8]CmpEval = undefined,
};

/// Check a parsed program. Diagnostics are allocated in arena: at most one
/// per operation (the first failure found), plus genesis failures.
pub fn check(arena: Allocator, prog: *const ast.Program) Allocator.Error!Result {
    var c: Checker = .{ .arena = arena, .prog = prog };
    try c.checkGenesis();
    for (prog.ops) |*op| {
        c.stats.ops += 1;
        c.checkOp(op) catch |err| switch (err) {
            error.Rejected => {},
            error.OutOfMemory => return error.OutOfMemory,
        };
    }
    return .{ .diags = c.diags.items, .stats = c.stats };
}

const Checker = struct {
    arena: Allocator,
    prog: *const ast.Program,
    op: *const ast.Op = undefined,
    rep: [parse.max_params]u8 = undefined,
    aliasing: []const u8 = "",
    line: u32 = 0,
    diags: std.ArrayList(Diag) = .empty,
    stats: Stats = .{},

    fn fail(c: *Checker, ctx: ?*const Ctx, kind: diag_mod.Kind, invariant: []const u8, comptime fmt: []const u8, args: anytype) Error {
        try c.diags.append(c.arena, .{
            .kind = kind,
            .line = c.line,
            .op = c.op.name,
            .invariant = invariant,
            .aliasing = c.aliasing,
            .path = if (ctx) |x| try c.pathText(x) else "",
            .message = try std.fmt.allocPrint(c.arena, fmt, args),
        });
        return error.Rejected;
    }

    fn limit(c: *Checker, ctx: ?*const Ctx, what: []const u8) Error {
        return c.fail(ctx, .limit, "", "op `{s}`: {s} exceeds the v0 checker's bounds", .{ c.op.name, what });
    }

    fn lin(c: *Checker, ctx: *const Ctx, r: error{Overflow}!Lin) Error!Lin {
        return r catch c.limit(ctx, "a coefficient");
    }

    // --- genesis ---------------------------------------------------------------------

    fn checkGenesis(c: *Checker) Allocator.Error!void {
        var ctx: Ctx = .{};
        for (0..c.prog.states.len) |i| ctx.scalars[i] = Lin.constant(0);
        for (c.prog.invariants) |inv| {
            switch (inv.kind) {
                .conserve => {}, // An empty map sums to 0, as does a zero scalar.
                .scalar => |cond| for (cond) |a| {
                    const cmp = a.cmp;
                    const l = evalConst(c.prog, &ctx, cmp.l);
                    const r = evalConst(c.prog, &ctx, cmp.r);
                    const holds = switch (cmp.op) {
                        .le => l <= r,
                        .lt => l < r,
                        .ge => l >= r,
                        .gt => l > r,
                        .eq => l == r,
                        .ne => l != r,
                    };
                    if (!holds) {
                        try c.diags.append(c.arena, .{
                            .kind = .genesis,
                            .line = inv.line,
                            .invariant = inv.name,
                            .message = try std.fmt.allocPrint(c.arena, "invariant `{s}` ({s}) does not hold in the all-zero genesis state", .{ inv.name, inv.text }),
                        });
                    }
                },
            }
        }
    }

    // --- operations ------------------------------------------------------------------

    fn checkOp(c: *Checker, op: *const ast.Op) Error!void {
        c.op = op;
        c.line = op.line;
        var addr: [parse.max_params]u8 = undefined;
        var n: usize = 0;
        for (op.params, 0..) |p, i| {
            c.rep[i] = @intCast(i);
            if (p.ty == .address) {
                addr[n] = @intCast(i);
                n += 1;
            }
        }
        var classes: [parse.max_params]u8 = undefined;
        try c.partitions(addr[0..n], &classes, 0, 0);
    }

    /// Enumerate set partitions as restricted growth strings.
    fn partitions(c: *Checker, addr: []const u8, classes: []u8, i: usize, used: u8) Error!void {
        if (i == addr.len) {
            for (addr, 0..) |a, j| {
                var first = j;
                for (0..j) |k| {
                    if (classes[k] == classes[j]) {
                        first = k;
                        break;
                    }
                }
                c.rep[a] = addr[first];
            }
            c.aliasing = try c.aliasText(addr, classes[0..addr.len]);
            c.stats.alias_cases += 1;
            return c.runCase();
        }
        // Newest class first, so the all-distinct case is checked first.
        var g: u8 = used + 1;
        while (g > 0) {
            g -= 1;
            classes[i] = g;
            try c.partitions(addr, classes, i + 1, if (g == used) used + 1 else used);
        }
    }

    /// "from != to", "from == to", "spender == to != from" (classes joined
    /// by !=, pairwise when there are more than two).
    fn aliasText(c: *Checker, addr: []const u8, classes: []const u8) Allocator.Error![]const u8 {
        if (addr.len < 2) return "";
        var out: std.ArrayList(u8) = .empty;
        var n_classes: u8 = 0;
        for (classes) |g| n_classes = @max(n_classes, g + 1);
        var g: u8 = 0;
        while (g < n_classes) : (g += 1) {
            if (g > 0) try out.appendSlice(c.arena, " != ");
            var count: usize = 0;
            for (addr, 0..) |a, j| {
                if (classes[j] != g) continue;
                if (count > 0) try out.appendSlice(c.arena, " == ");
                try out.appendSlice(c.arena, c.op.params[a].name);
                count += 1;
            }
        }
        if (n_classes > 2) try out.appendSlice(c.arena, " (pairwise)");
        return out.items;
    }

    fn runCase(c: *Checker) Error!void {
        const ctx = try c.arena.create(Ctx);
        ctx.* = .{};
        // Pre-state scalars and the scalar invariants over them.
        for (c.prog.states, 0..) |st, i| {
            if (st.kind != .scalar) continue;
            const a = try c.newAtom(ctx, .{ .scalar = @intCast(i) });
            ctx.scalar_atom[i] = a;
            ctx.scalars[i] = Lin.variable(a);
        }
        for (c.prog.invariants) |inv| {
            switch (inv.kind) {
                .conserve => {},
                .scalar => |cond| for (cond) |a| {
                    const l = try c.evalPure(ctx, a.cmp.l);
                    const r = try c.evalPure(ctx, a.cmp.r);
                    try c.assumeCmp(ctx, .{ .op = a.cmp.op, .l = l, .r = r });
                },
            }
        }
        const conts = [_][]const ast.Stmt{c.op.body};
        try c.execSeq(ctx, &conts);
    }

    fn newAtom(c: *Checker, ctx: *Ctx, kind: AtomKind) Error!u8 {
        if (ctx.n_atoms >= prover.max_vars) return c.limit(ctx, "the number of symbolic values");
        const a = ctx.n_atoms;
        ctx.atoms[a] = kind;
        ctx.n_atoms += 1;
        // Every value is a u256.
        try c.addFact(ctx, Lin.variable(a));
        try c.addFact(ctx, try c.lin(ctx, Lin.constant(max_u256).sub(Lin.variable(a))));
        return a;
    }

    fn addFact(c: *Checker, ctx: *Ctx, f: Lin) Error!void {
        if (ctx.n_facts >= max_facts) return c.limit(ctx, "the number of facts on a path");
        ctx.facts[ctx.n_facts] = f;
        ctx.n_facts += 1;
    }

    fn assumeCmp(c: *Checker, ctx: *Ctx, e: CmpEval) Error!void {
        const d_rl = try c.lin(ctx, e.r.sub(e.l));
        const d_lr = try c.lin(ctx, e.l.sub(e.r));
        switch (e.op) {
            .le => try c.addFact(ctx, d_rl),
            .lt => try c.addFact(ctx, try c.lin(ctx, d_rl.addConst(-1))),
            .ge => try c.addFact(ctx, d_lr),
            .gt => try c.addFact(ctx, try c.lin(ctx, d_lr.addConst(-1))),
            .eq => {
                try c.addFact(ctx, d_rl);
                try c.addFact(ctx, d_lr);
            },
            .ne => {}, // Not linear: assume nothing (sound).
        }
    }

    /// Prove goal >= 0 on this path.
    fn prove(c: *Checker, ctx: *const Ctx, goal: Lin) Error!bool {
        c.stats.obligations += 1;
        if (goal.isConstant()) return goal.c >= 0;
        var rows: std.ArrayList(Lin) = .empty;
        try rows.appendSlice(c.arena, ctx.facts[0..ctx.n_facts]);
        // Conservation bounds: distinct entries of a summed map add up to at
        // most the scalar's pre-state value (entries are non-negative).
        for (c.prog.invariants) |inv| {
            const cons = switch (inv.kind) {
                .conserve => |x| x,
                .scalar => continue,
            };
            var row = Lin.variable(ctx.scalar_atom[cons.scalar]);
            for (ctx.entries[0..ctx.n_entries]) |e| {
                if (e.key.state == cons.map) row.a[e.atom] -= 1;
            }
            try rows.append(c.arena, row);
        }
        return prover.proveNonneg(c.arena, rows.items, goal);
    }

    fn entry(c: *Checker, ctx: *Ctx, m: ast.MapRef) Error!*Entry {
        const key: Key = .{
            .state = m.state,
            .k0 = c.rep[m.k0],
            .k1 = if (m.k1 == ast.no_key) ast.no_key else c.rep[m.k1],
        };
        for (ctx.entries[0..ctx.n_entries]) |*e| {
            if (std.meta.eql(e.key, key)) return e;
        }
        if (ctx.n_entries >= max_entries) return c.limit(ctx, "the number of map entries");
        const a = try c.newAtom(ctx, .{ .map = key });
        ctx.entries[ctx.n_entries] = .{ .key = key, .atom = a, .value = Lin.variable(a) };
        ctx.n_entries += 1;
        return &ctx.entries[ctx.n_entries - 1];
    }

    // --- execution -------------------------------------------------------------------

    fn execSeq(c: *Checker, ctx: *Ctx, conts: []const []const ast.Stmt) Error!void {
        for (conts, 0..) |seq, k| {
            for (seq, 0..) |*stmt, i| {
                c.line = stmt.line;
                switch (stmt.kind) {
                    .require => |req| {
                        if (ctx.effected) {
                            return c.fail(ctx, .require_after_effect, "", "op `{s}`: `{s}` follows a state write; every check must come before the first write so a revert leaves no partial writes", .{ c.op.name, stmt.text });
                        }
                        const ev = try c.evalCond(ctx, req.cond, stmt);
                        if (ev.static_false) return; // This path always reverts.
                        for (ev.cmps[0..ev.n]) |e| try c.assumeCmp(ctx, e);
                    },
                    .let => |l| ctx.locals[l.local] = try c.eval(ctx, l.expr, stmt),
                    .assign => |as| try c.execAssign(ctx, stmt, as.target, as.op, as.expr),
                    .if_ => |br| {
                        const ev = try c.evalCond(ctx, br.cond, stmt);
                        const rest = seq[i + 1 ..];
                        const later = conts[k + 1 ..];
                        // Then branch.
                        if (!ev.static_false) {
                            const t = try c.fork(ctx, stmt, true);
                            for (ev.cmps[0..ev.n]) |e| try c.assumeCmp(t, e);
                            try c.execSeq(t, try c.join(br.then, rest, later));
                        }
                        // Else branch: assume the negation when it is linear.
                        const statically_true = !ev.static_false and ev.n == 0;
                        if (!statically_true) {
                            const f = try c.fork(ctx, stmt, false);
                            if (!ev.static_false and ev.n == 1) {
                                var neg = ev.cmps[0];
                                neg.op = neg.op.negate();
                                try c.assumeCmp(f, neg);
                            }
                            try c.execSeq(f, try c.join(br.else_, rest, later));
                        }
                        return;
                    },
                }
            }
        }
        c.stats.paths += 1;
        try c.checkInvariants(ctx);
    }

    fn fork(c: *Checker, ctx: *const Ctx, stmt: *const ast.Stmt, taken: bool) Error!*Ctx {
        const n = try c.arena.create(Ctx);
        n.* = ctx.*;
        if (n.n_path >= max_path) return c.limit(ctx, "the number of branches on a path");
        n.path[n.n_path] = .{ .stmt = stmt, .taken = taken };
        n.n_path += 1;
        return n;
    }

    fn join(c: *Checker, a: []const ast.Stmt, b: []const ast.Stmt, later: []const []const ast.Stmt) Error![]const []const ast.Stmt {
        const out = try c.arena.alloc([]const ast.Stmt, 2 + later.len);
        out[0] = a;
        out[1] = b;
        @memcpy(out[2..], later);
        return out;
    }

    fn execAssign(c: *Checker, ctx: *Ctx, stmt: *const ast.Stmt, target: ast.LValue, aop: ast.AssignOp, expr: ast.ExprId) Error!void {
        const rhs = try c.eval(ctx, expr, stmt);
        const cur: Lin = switch (target) {
            .scalar => |s| ctx.scalars[s],
            .map => |m| (try c.entry(ctx, m)).value,
        };
        const value: Lin = switch (aop) {
            .set => rhs,
            .add => blk: {
                const v = try c.lin(ctx, cur.add(rhs));
                if (!try c.prove(ctx, try c.lin(ctx, Lin.constant(max_u256).sub(v)))) {
                    return c.fail(ctx, .overflow, "", "op `{s}`: cannot prove `{s}` does not overflow u256", .{ c.op.name, stmt.text });
                }
                break :blk v;
            },
            .sub => blk: {
                const v = try c.lin(ctx, cur.sub(rhs));
                if (!try c.prove(ctx, v)) {
                    return c.fail(ctx, .underflow, "", "op `{s}`: cannot prove `{s}` does not underflow (no require implies the amount is at most the current value)", .{ c.op.name, stmt.text });
                }
                break :blk v;
            },
        };
        switch (target) {
            .scalar => |s| ctx.scalars[s] = value,
            .map => |m| (try c.entry(ctx, m)).value = value,
        }
        ctx.effected = true;
    }

    fn evalCond(c: *Checker, ctx: *Ctx, cond: ast.Cond, stmt: *const ast.Stmt) Error!CondEval {
        var ev: CondEval = .{};
        for (cond) |a| {
            switch (a) {
                .addr => |x| {
                    const same = c.rep[x.a] == c.rep[x.b];
                    if (same != x.eq) ev.static_false = true;
                },
                .cmp => |x| {
                    if (ev.n >= ev.cmps.len) return c.limit(ctx, "a condition");
                    ev.cmps[ev.n] = .{ .op = x.op, .l = try c.eval(ctx, x.l, stmt), .r = try c.eval(ctx, x.r, stmt) };
                    ev.n += 1;
                },
            }
        }
        return ev;
    }

    /// Evaluate a u256 expression symbolically, discharging an obligation for
    /// each + and -.
    fn eval(c: *Checker, ctx: *Ctx, id: ast.ExprId, stmt: *const ast.Stmt) Error!Lin {
        return switch (c.prog.exprs[id]) {
            .lit => |v| Lin.constant(v),
            .param => |p| blk: {
                if (ctx.param_atom[p] == null) ctx.param_atom[p] = try c.newAtom(ctx, .{ .param = p });
                break :blk Lin.variable(ctx.param_atom[p].?);
            },
            .local => |l| ctx.locals[l],
            .scalar => |s| ctx.scalars[s],
            .map => |m| (try c.entry(ctx, m)).value,
            .add => |lr| blk: {
                const l = try c.eval(ctx, lr[0], stmt);
                const r = try c.eval(ctx, lr[1], stmt);
                const v = try c.lin(ctx, l.add(r));
                if (!try c.prove(ctx, try c.lin(ctx, Lin.constant(max_u256).sub(v)))) {
                    return c.fail(ctx, .overflow, "", "op `{s}`: cannot prove `{s}` does not overflow u256 in `{s}`", .{ c.op.name, try c.renderExpr(id), stmt.text });
                }
                break :blk v;
            },
            .sub => |lr| blk: {
                const l = try c.eval(ctx, lr[0], stmt);
                const r = try c.eval(ctx, lr[1], stmt);
                const v = try c.lin(ctx, l.sub(r));
                if (!try c.prove(ctx, v)) {
                    return c.fail(ctx, .underflow, "", "op `{s}`: cannot prove `{s}` does not underflow in `{s}`", .{ c.op.name, try c.renderExpr(id), stmt.text });
                }
                break :blk v;
            },
        };
    }

    /// Evaluate an invariant expression (scalars and literals) as integers.
    fn evalPure(c: *Checker, ctx: *const Ctx, id: ast.ExprId) Error!Lin {
        return switch (c.prog.exprs[id]) {
            .lit => |v| Lin.constant(v),
            .scalar => |s| ctx.scalars[s],
            .add => |lr| c.lin(ctx, (try c.evalPure(ctx, lr[0])).add(try c.evalPure(ctx, lr[1]))),
            .sub => |lr| c.lin(ctx, (try c.evalPure(ctx, lr[0])).sub(try c.evalPure(ctx, lr[1]))),
            .param, .local, .map => unreachable, // The parser allows none in invariants.
        };
    }

    fn checkInvariants(c: *Checker, ctx: *Ctx) Error!void {
        c.line = c.op.line;
        for (c.prog.invariants) |inv| {
            switch (inv.kind) {
                .scalar => |cond| for (cond) |a| {
                    const l = try c.evalPure(ctx, a.cmp.l);
                    const r = try c.evalPure(ctx, a.cmp.r);
                    var post: Ctx = .{};
                    try c.assumeCmp(&post, .{ .op = a.cmp.op, .l = l, .r = r });
                    for (post.facts[0..post.n_facts]) |goal| {
                        if (!try c.prove(ctx, goal)) {
                            return c.fail(ctx, .invariant, inv.name, "op `{s}` may break invariant `{s}` ({s})", .{ c.op.name, inv.name, inv.text });
                        }
                    }
                },
                .conserve => |cons| {
                    var dmap: Lin = .{};
                    for (ctx.entries[0..ctx.n_entries]) |e| {
                        if (e.key.state != cons.map) continue;
                        dmap = try c.lin(ctx, dmap.add(try c.lin(ctx, e.value.sub(Lin.variable(e.atom)))));
                    }
                    const dscalar = try c.lin(ctx, ctx.scalars[cons.scalar].sub(Lin.variable(ctx.scalar_atom[cons.scalar])));
                    const diff = try c.lin(ctx, dmap.sub(dscalar));
                    const zero = diff.isConstant() and diff.c == 0;
                    if (!zero) {
                        const up = try c.prove(ctx, diff);
                        const down = try c.prove(ctx, try c.lin(ctx, diff.scale(-1)));
                        if (!(up and down)) {
                            return c.fail(ctx, .conservation, inv.name, "op `{s}` breaks invariant `{s}` ({s}): sum({s}) changes by {s} but {s} changes by {s}", .{
                                c.op.name,
                                inv.name,
                                inv.text,
                                c.prog.states[cons.map].name,
                                try c.renderLin(ctx, dmap),
                                c.prog.states[cons.scalar].name,
                                try c.renderLin(ctx, dscalar),
                            });
                        }
                    }
                },
            }
        }
    }

    // --- rendering for messages ------------------------------------------------------

    fn pathText(c: *Checker, ctx: *const Ctx) Allocator.Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (ctx.path[0..ctx.n_path], 0..) |step, i| {
            if (i > 0) try out.appendSlice(c.arena, "; ");
            try out.print(c.arena, "{s} -> {s}", .{ step.stmt.text, if (step.taken) "then" else "else" });
        }
        return out.items;
    }

    fn atomName(c: *Checker, kind: AtomKind) Allocator.Error![]const u8 {
        return switch (kind) {
            .param => |p| c.op.params[p].name,
            .scalar => |s| c.prog.states[s].name,
            .map => |k| if (k.k1 == ast.no_key)
                std.fmt.allocPrint(c.arena, "{s}[{s}]", .{ c.prog.states[k.state].name, c.op.params[k.k0].name })
            else
                std.fmt.allocPrint(c.arena, "{s}[{s}][{s}]", .{ c.prog.states[k.state].name, c.op.params[k.k0].name, c.op.params[k.k1].name }),
        };
    }

    fn renderLin(c: *Checker, ctx: *const Ctx, l: Lin) Allocator.Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (0..ctx.n_atoms) |i| {
            const k = l.a[i];
            if (k == 0) continue;
            const name = try c.atomName(ctx.atoms[i]);
            if (out.items.len == 0) {
                if (k < 0) try out.appendSlice(c.arena, "-");
            } else {
                try out.appendSlice(c.arena, if (k < 0) " - " else " + ");
            }
            if (@abs(k) != 1) try out.print(c.arena, "{d}*", .{@abs(k)});
            try out.appendSlice(c.arena, name);
        }
        if (out.items.len == 0) {
            try out.print(c.arena, "{d}", .{l.c});
        } else if (l.c != 0) {
            try out.print(c.arena, " {s} {d}", .{ if (l.c < 0) "-" else "+", @abs(l.c) });
        }
        return out.items;
    }

    fn renderExpr(c: *Checker, id: ast.ExprId) Allocator.Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        try renderTl(c.arena, &out, c.prog, c.op, id);
        return out.items;
    }
};

fn evalConst(prog: *const ast.Program, ctx: *const Ctx, id: ast.ExprId) Num {
    return switch (prog.exprs[id]) {
        .lit => |v| v,
        .scalar => |s| ctx.scalars[s].c,
        .add => |lr| evalConst(prog, ctx, lr[0]) + evalConst(prog, ctx, lr[1]),
        .sub => |lr| evalConst(prog, ctx, lr[0]) - evalConst(prog, ctx, lr[1]),
        .param, .local, .map => unreachable,
    };
}

/// Render an expression in tl syntax.
pub fn renderTl(arena: Allocator, out: *std.ArrayList(u8), prog: *const ast.Program, op: ?*const ast.Op, id: ast.ExprId) Allocator.Error!void {
    switch (prog.exprs[id]) {
        .lit => |v| {
            if (v == std.math.maxInt(u256)) {
                try out.appendSlice(arena, "max_u256");
            } else if (v == std.math.maxInt(u128)) {
                try out.appendSlice(arena, "max_u128");
            } else try out.print(arena, "{d}", .{v});
        },
        .param => |p| try out.appendSlice(arena, op.?.params[p].name),
        .local => |l| try out.appendSlice(arena, op.?.locals[l]),
        .scalar => |s| try out.appendSlice(arena, prog.states[s].name),
        .map => |m| {
            try out.print(arena, "{s}[{s}]", .{ prog.states[m.state].name, op.?.params[m.k0].name });
            if (m.k1 != ast.no_key) try out.print(arena, "[{s}]", .{op.?.params[m.k1].name});
        },
        .add, .sub => |lr| {
            try renderTl(arena, out, prog, op, lr[0]);
            try out.appendSlice(arena, if (prog.exprs[id] == .add) " + " else " - ");
            const right_compound = switch (prog.exprs[lr[1]]) {
                .add, .sub => true,
                else => false,
            };
            if (right_compound) try out.appendSlice(arena, "(");
            try renderTl(arena, out, prog, op, lr[1]);
            if (right_compound) try out.appendSlice(arena, ")");
        },
    }
}
