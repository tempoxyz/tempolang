//! The executable spec: a direct interpreter of tl-ledger programs.
//!
//! State is a map from (variable, key, key) to u256 where absent means 0.
//! Arithmetic is checked: an overflow is a fault, which the checker has
//! proved cannot happen in an accepted program. A failed require reverts the
//! whole operation (writes are journaled and rolled back), so the interpreter
//! is transactional on its own, independent of the checker's
//! checks-before-effects rule that the generated code relies on.

const std = @import("std");
const ast = @import("ast.zig");

const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

pub const Address = u160;

pub const Key = struct {
    state: u8,
    k0: Address = 0,
    k1: Address = 0,
};

pub const Outcome = union(enum) {
    ok,
    /// The require's error name.
    revert: []const u8,
    /// An arithmetic fault: impossible in an accepted program.
    fault: []const u8,
};

pub const State = struct {
    cells: std.AutoHashMapUnmanaged(Key, u256) = .empty,

    pub fn deinit(st: *State, gpa: Allocator) void {
        st.cells.deinit(gpa);
    }

    pub fn get(st: *const State, key: Key) u256 {
        return st.cells.get(key) orelse 0;
    }

    pub fn put(st: *State, gpa: Allocator, key: Key, value: u256) Allocator.Error!void {
        if (value == 0) {
            _ = st.cells.remove(key);
        } else {
            try st.cells.put(gpa, key, value);
        }
    }

    // The view checkInvariants reads.
    pub fn scalar(st: *const State, s: u8) u256 {
        return st.get(.{ .state = s });
    }

    pub fn sum(st: *const State, m: u8) u512 {
        var total: u512 = 0;
        var it = st.cells.iterator();
        while (it.next()) |e| {
            if (e.key_ptr.state == m) total += e.value_ptr.*;
        }
        return total;
    }
};

const Frame = struct {
    op: *const ast.Op,
    args: []const u256,
    locals: [16]u256 = undefined,
    reason: []const u8 = "",
};

const ExecError = error{ Revert, Fault, OutOfMemory };

pub const Interp = struct {
    prog: *const ast.Program,
    gpa: Allocator,
    state: State = .{},
    journal: std.ArrayList(struct { key: Key, old: u256 }) = .empty,

    pub fn deinit(in: *Interp) void {
        in.state.deinit(in.gpa);
        in.journal.deinit(in.gpa);
    }

    pub fn findOp(in: *const Interp, name: []const u8) ?usize {
        for (in.prog.ops, 0..) |op, i| if (std.mem.eql(u8, op.name, name)) return i;
        return null;
    }

    /// Run one operation. Address arguments must fit in 160 bits.
    pub fn call(in: *Interp, op_index: usize, args: []const u256) Allocator.Error!Outcome {
        const op = &in.prog.ops[op_index];
        assert(args.len == op.params.len);
        for (op.params, args) |p, a| {
            if (p.ty == .address) assert(a <= std.math.maxInt(Address));
        }
        in.journal.clearRetainingCapacity();
        var frame: Frame = .{ .op = op, .args = args };
        in.execBlock(&frame, op.body) catch |err| {
            // Roll back in reverse order.
            var i = in.journal.items.len;
            while (i > 0) {
                i -= 1;
                const j = in.journal.items[i];
                try in.state.put(in.gpa, j.key, j.old);
            }
            return switch (err) {
                error.Revert => .{ .revert = frame.reason },
                error.Fault => .{ .fault = frame.reason },
                error.OutOfMemory => error.OutOfMemory,
            };
        };
        return .ok;
    }

    fn execBlock(in: *Interp, f: *Frame, stmts: []const ast.Stmt) ExecError!void {
        for (stmts) |*stmt| {
            switch (stmt.kind) {
                .require => |r| {
                    if (!try in.evalCond(f, r.cond)) {
                        f.reason = r.err;
                        return error.Revert;
                    }
                },
                .let => |l| f.locals[l.local] = try in.eval(f, l.expr),
                .assign => |a| {
                    const rhs = try in.eval(f, a.expr);
                    const key = in.lkey(f, a.target);
                    const cur = in.state.get(key);
                    const value = switch (a.op) {
                        .set => rhs,
                        .add => std.math.add(u256, cur, rhs) catch return in.fault(f, "overflow"),
                        .sub => std.math.sub(u256, cur, rhs) catch return in.fault(f, "underflow"),
                    };
                    try in.journal.append(in.gpa, .{ .key = key, .old = cur });
                    try in.state.put(in.gpa, key, value);
                },
                .if_ => |b| {
                    if (try in.evalCond(f, b.cond)) {
                        try in.execBlock(f, b.then);
                    } else {
                        try in.execBlock(f, b.else_);
                    }
                },
            }
        }
    }

    fn fault(in: *Interp, f: *Frame, reason: []const u8) ExecError {
        _ = in;
        f.reason = reason;
        return error.Fault;
    }

    fn addr(f: *const Frame, p: u8) Address {
        return @intCast(f.args[p]);
    }

    fn mapKey(f: *const Frame, m: ast.MapRef) Key {
        return .{ .state = m.state, .k0 = addr(f, m.k0), .k1 = if (m.k1 == ast.no_key) 0 else addr(f, m.k1) };
    }

    fn lkey(in: *Interp, f: *const Frame, target: ast.LValue) Key {
        _ = in;
        return switch (target) {
            .scalar => |s| .{ .state = s },
            .map => |m| mapKey(f, m),
        };
    }

    /// Conjunctions short-circuit, as the generated Zig does.
    fn evalCond(in: *Interp, f: *Frame, cond: ast.Cond) ExecError!bool {
        for (cond) |a| {
            const holds = switch (a) {
                .addr => |x| (addr(f, x.a) == addr(f, x.b)) == x.eq,
                .cmp => |x| blk: {
                    const l = try in.eval(f, x.l);
                    const r = try in.eval(f, x.r);
                    break :blk switch (x.op) {
                        .le => l <= r,
                        .lt => l < r,
                        .ge => l >= r,
                        .gt => l > r,
                        .eq => l == r,
                        .ne => l != r,
                    };
                },
            };
            if (!holds) return false;
        }
        return true;
    }

    fn eval(in: *Interp, f: *Frame, id: ast.ExprId) ExecError!u256 {
        return switch (in.prog.exprs[id]) {
            .lit => |v| v,
            .param => |p| f.args[p],
            .local => |l| f.locals[l],
            .scalar => |s| in.state.get(.{ .state = s }),
            .map => |m| in.state.get(mapKey(f, m)),
            .add => |lr| std.math.add(u256, try in.eval(f, lr[0]), try in.eval(f, lr[1])) catch in.fault(f, "overflow"),
            .sub => |lr| std.math.sub(u256, try in.eval(f, lr[0]), try in.eval(f, lr[1])) catch in.fault(f, "underflow"),
        };
    }
};

/// The name of the first invariant that fails on view, or null. view has
/// scalar(state) u256 and sum(map) u512. Invariants are read over integers.
pub fn checkInvariants(prog: *const ast.Program, view: anytype) ?[]const u8 {
    for (prog.invariants) |inv| {
        const holds = switch (inv.kind) {
            .conserve => |c| view.sum(c.map) == view.scalar(c.scalar),
            .scalar => |cond| blk: {
                for (cond) |a| {
                    const l = evalInv(prog, view, a.cmp.l);
                    const r = evalInv(prog, view, a.cmp.r);
                    const ok = switch (a.cmp.op) {
                        .le => l <= r,
                        .lt => l < r,
                        .ge => l >= r,
                        .gt => l > r,
                        .eq => l == r,
                        .ne => l != r,
                    };
                    if (!ok) break :blk false;
                }
                break :blk true;
            },
        };
        if (!holds) return inv.name;
    }
    return null;
}

fn evalInv(prog: *const ast.Program, view: anytype, id: ast.ExprId) i1024 {
    return switch (prog.exprs[id]) {
        .lit => |v| v,
        .scalar => |s| view.scalar(s),
        .add => |lr| evalInv(prog, view, lr[0]) + evalInv(prog, view, lr[1]),
        .sub => |lr| evalInv(prog, view, lr[0]) - evalInv(prog, view, lr[1]),
        .param, .local, .map => unreachable,
    };
}
