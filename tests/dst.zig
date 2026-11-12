//! Deterministic simulation: a seeded PRNG drives long random operation
//! sequences through the interpreter (the executable spec) and the Zig code
//! generated from the same source, side by side. After every operation the
//! outcomes (ok, or the same revert) and every state cell must match, and
//! every invariant must hold on both. The seed alone replays a run exactly:
//!
//!   zig build test -Dseed=0x5eed0007            one seed
//!   zig build test -Dseeds=256 -Dops=50000      more seeds, longer runs

const std = @import("std");
const tl = @import("../src/tl.zig");
const gen = @import("tip20_core_gen");
const build_options = @import("build_options");

const base = @embedFile("../examples/tip20_core.tl");
const Interp = tl.interp.Interp;
const Address = tl.interp.Address;

/// A small address pool so from == to and other aliasing happen often. It
/// includes 0, a TIP-20-prefixed address and the largest address.
const pool = [_]Address{ 0, 1, 2, 3, 0x20c0000000000000000000000000000000000001, std.math.maxInt(Address) };
const n_pool = pool.len;
const n_vars = gen.var_keys.len;

const max_u256: u256 = std.math.maxInt(u256);
const max_u128: u256 = std.math.maxInt(u128);

/// The generated code's store: a fixed array, no allocation.
const PoolStore = struct {
    cells: [n_vars][n_pool][n_pool]u256 = @splat(@splat(@splat(0))),

    fn index(a: Address) usize {
        for (pool, 0..) |p, i| if (p == a) return i;
        unreachable; // Every address comes from the pool.
    }

    pub fn get(st: *const PoolStore, v: gen.Var, k0: Address, k1: Address) u256 {
        return st.cells[@intFromEnum(v)][index(k0)][index(k1)];
    }

    pub fn set(st: *PoolStore, v: gen.Var, k0: Address, k1: Address, value: u256) void {
        st.cells[@intFromEnum(v)][index(k0)][index(k1)] = value;
    }

    pub fn scalar(st: *const PoolStore, s: u8) u256 {
        return st.cells[s][0][0];
    }

    pub fn sum(st: *const PoolStore, m: u8) u512 {
        var total: u512 = 0;
        for (st.cells[m]) |row| {
            for (row) |v| total += v;
        }
        return total;
    }
};

const Stats = struct {
    ops: u64 = 0,
    ok: u64 = 0,
    reverts: u64 = 0,
    /// Successful operations where two address arguments were equal.
    alias_ok: u64 = 0,
    /// Successful transfer_from calls against an infinite allowance.
    infinite_allowance_ok: u64 = 0,
    zero_amount_ok: u64 = 0,
    per_op_ok: [16]u64 = @splat(0),
    per_op_revert: [16]u64 = @splat(0),

    fn add(a: *Stats, b: Stats) void {
        a.ops += b.ops;
        a.ok += b.ok;
        a.reverts += b.reverts;
        a.alias_ok += b.alias_ok;
        a.infinite_allowance_ok += b.infinite_allowance_ok;
        a.zero_amount_ok += b.zero_amount_ok;
        for (0..16) |i| {
            a.per_op_ok[i] += b.per_op_ok[i];
            a.per_op_revert[i] += b.per_op_revert[i];
        }
    }
};

const Run = struct {
    stats: Stats,
    store: PoolStore,
    /// Hash of every outcome, for the replay check.
    trace: u64,
};

fn fail(seed: u64, i: u64, comptime fmt: []const u8, args: anytype) error{DstMismatch} {
    std.debug.print("DST FAILURE seed=0x{x} op#{d}: " ++ fmt ++ "\nreplay: zig build test -Dseed=0x{x}\n", .{ seed, i } ++ args ++ .{seed});
    return error.DstMismatch;
}

fn interesting(r: std.Random, in: *const Interp) u256 {
    const existing = blk: {
        const v: u8 = @intCast(r.uintLessThan(usize, n_vars));
        break :blk in.state.get(.{ .state = v, .k0 = pool[r.uintLessThan(usize, n_pool)], .k1 = pool[r.uintLessThan(usize, n_pool)] });
    };
    return switch (r.uintLessThan(u8, 16)) {
        0, 1 => 0,
        2 => 1,
        3 => r.int(u16),
        4 => max_u256,
        5 => max_u128,
        6 => max_u128 + 1,
        7 => max_u256 - 1,
        8, 9, 10 => existing,
        11 => existing +% 1,
        12 => existing -% 1,
        13 => r.int(u256),
        14 => r.int(u128),
        else => r.int(u64),
    };
}

fn address(r: std.Random) u256 {
    // Favour the first three addresses so aliasing is common.
    if (r.boolean()) return pool[r.uintLessThan(usize, 3)];
    return pool[r.uintLessThan(usize, n_pool)];
}

fn runSeed(gpa: std.mem.Allocator, prog: *const tl.ast.Program, seed: u64, n_ops: u64) !Run {
    var prng = std.Random.DefaultPrng.init(seed);
    const r = prng.random();
    var in: Interp = .{ .prog = prog, .gpa = gpa };
    defer in.deinit();
    var store: PoolStore = .{};
    var stats: Stats = .{};
    var trace = std.hash.Wyhash.init(seed);

    const transfer_from = in.findOp("transfer_from");
    var allowance_var: u8 = 0;
    for (prog.states, 0..) |st, i| {
        if (std.mem.eql(u8, st.name, "allowance")) allowance_var = @intCast(i);
    }

    var args_buf: [8]u256 = undefined;
    var i: u64 = 0;
    while (i < n_ops) : (i += 1) {
        const op_index = r.uintLessThan(usize, prog.ops.len);
        const op = &prog.ops[op_index];
        const args = args_buf[0..op.params.len];
        for (op.params, args) |p, *a| a.* = if (p.ty == .address) address(r) else interesting(r, &in);

        const pre_allowance: u256 = if (transfer_from == op_index)
            in.state.get(.{ .state = allowance_var, .k0 = @intCast(args[1]), .k1 = @intCast(args[0]) })
        else
            0;

        const want = try in.call(op_index, args);
        const got: ?anyerror = if (gen.dispatch(&store, @enumFromInt(op_index), args)) |_| null else |err| err;

        switch (want) {
            .fault => |why| return fail(seed, i, "interpreter fault '{s}' in op {s} (the checker should have rejected this)", .{ why, op.name }),
            .ok => if (got) |err| return fail(seed, i, "op {s} {any}: interpreter ok, generated code returned {s}", .{ op.name, args, @errorName(err) }),
            .revert => |name| {
                const g = got orelse return fail(seed, i, "op {s} {any}: interpreter reverted {s}, generated code succeeded", .{ op.name, args, name });
                if (!std.mem.eql(u8, name, @errorName(g))) return fail(seed, i, "op {s} {any}: interpreter reverted {s}, generated code {s}", .{ op.name, args, name, @errorName(g) });
            },
        }

        // Every cell, on both sides.
        for (0..n_vars) |v| {
            const keys = gen.var_keys[v];
            for (0..if (keys >= 1) n_pool else 1) |a| {
                for (0..if (keys == 2) n_pool else 1) |b| {
                    const k0: Address = if (keys >= 1) pool[a] else 0;
                    const k1: Address = if (keys == 2) pool[b] else 0;
                    const x = in.state.get(.{ .state = @intCast(v), .k0 = k0, .k1 = k1 });
                    const y = store.cells[v][a][b];
                    if (x != y) return fail(seed, i, "after op {s} {any}: {s}[{x}][{x}] is {d} in the interpreter, {d} in generated code", .{ op.name, args, prog.states[v].name, k0, k1, x, y });
                }
            }
        }
        if (tl.interp.checkInvariants(prog, &in.state)) |name| return fail(seed, i, "after op {s}: invariant {s} fails in the interpreter", .{ op.name, name });
        if (tl.interp.checkInvariants(prog, &store)) |name| return fail(seed, i, "after op {s}: invariant {s} fails in generated code", .{ op.name, name });

        // Coverage and trace.
        stats.ops += 1;
        trace.update(std.mem.asBytes(&op_index));
        switch (want) {
            .ok => {
                stats.ok += 1;
                stats.per_op_ok[op_index] += 1;
                trace.update("ok");
                var alias = false;
                for (op.params, 0..) |p, x| {
                    for (op.params[x + 1 ..], x + 1..) |q, y| {
                        if (p.ty == .address and q.ty == .address and args[x] == args[y]) alias = true;
                    }
                }
                if (alias) stats.alias_ok += 1;
                if (op.params[op.params.len - 1].ty == .u256 and args[args.len - 1] == 0) stats.zero_amount_ok += 1;
                if (transfer_from == op_index and pre_allowance == max_u256) stats.infinite_allowance_ok += 1;
            },
            .revert => |name| {
                stats.reverts += 1;
                stats.per_op_revert[op_index] += 1;
                trace.update(name);
            },
            .fault => unreachable,
        }
    }
    return .{ .stats = stats, .store = store, .trace = trace.final() };
}

fn parseBase(arena: std.mem.Allocator) !tl.ast.Program {
    var d: tl.diag.Diag = undefined;
    const prog = try tl.parse.parse(arena, base, &d);
    // The generated module must come from this same source.
    try std.testing.expectEqual(prog.ops.len, @typeInfo(gen.Op).@"enum".fields.len);
    for (prog.ops, 0..) |op, i| try std.testing.expectEqualStrings(op.name, @tagName(@as(gen.Op, @enumFromInt(i))));
    for (prog.states, 0..) |st, i| {
        try std.testing.expectEqualStrings(st.name, @tagName(@as(gen.Var, @enumFromInt(i))));
        try std.testing.expectEqual(st.kind.keys(), gen.var_keys[i]);
    }
    return prog;
}

test "dst: interpreter and generated code agree on random operation sequences" {
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const prog = try parseBase(arena_state.allocator());

    var total: Stats = .{};
    const first: u64 = build_options.seed orelse 0x5eed0001;
    const n_seeds: u64 = if (build_options.seed != null) 1 else build_options.seeds;
    std.debug.print("dst: {d} seed(s) from 0x{x}, {d} ops each\n", .{ n_seeds, first, build_options.ops });
    var s: u64 = 0;
    while (s < n_seeds) : (s += 1) {
        const seed = first + s;
        // Printed first so even a crash inside generated asserts names its seed.
        std.debug.print("dst: seed=0x{x}\n", .{seed});
        const run = try runSeed(gpa, &prog, seed, build_options.ops);
        total.add(run.stats);
    }
    std.debug.print("dst: {d} ops: {d} ok, {d} reverted; ok with aliased addresses {d}, with zero amount {d}, transfer_from on infinite allowance {d}\n", .{
        total.ops, total.ok, total.reverts, total.alias_ok, total.zero_amount_ok, total.infinite_allowance_ok,
    });
    for (prog.ops, 0..) |op, i| std.debug.print("dst:   {s}: {d} ok, {d} reverted\n", .{ op.name, total.per_op_ok[i], total.per_op_revert[i] });

    // The run must not be vacuous: every operation succeeded and reverted
    // somewhere, aliasing and the infinite allowance were exercised.
    if (build_options.seed == null and n_seeds * build_options.ops >= 10_000) {
        for (prog.ops, 0..) |_, i| {
            try std.testing.expect(total.per_op_ok[i] > 0);
            if (prog.ops[i].body.len > 0 and prog.ops[i].body[0].kind == .require) try std.testing.expect(total.per_op_revert[i] > 0);
        }
        try std.testing.expect(total.alias_ok > 0);
        try std.testing.expect(total.zero_amount_ok > 0);
        try std.testing.expect(total.infinite_allowance_ok > 0);
    }
}

test "dst: a seed replays exactly" {
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const prog = try parseBase(arena_state.allocator());
    const a = try runSeed(gpa, &prog, 0xdecaf, 5_000);
    const b = try runSeed(gpa, &prog, 0xdecaf, 5_000);
    try std.testing.expectEqual(a.trace, b.trace);
    try std.testing.expect(std.mem.eql(u8, std.mem.asBytes(&a.store), std.mem.asBytes(&b.store)));
    const c = try runSeed(gpa, &prog, 0xdecaf + 1, 5_000);
    try std.testing.expect(a.trace != c.trace);
}
