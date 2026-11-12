//! Differential test against zempo's TIP-20 precompile (stretch, optional):
//! the tl interpreter of examples/tip20_core.tl and zempo's own
//! src/tempo/precompiles/tip20.zig, driven through zempo's TestEnv, run the
//! same seeded random operations. After every operation both must agree on
//! success or the revert reason, and on every balance, allowance, the total
//! supply and the supply cap.
//!
//!   zig build test -Dzempo=/path/to/zempo [-Dseed=0x... | -Dseeds=N] [-Dops=N]
//!
//! zempo runs the full call path (roles, pause, TIP-403 policy, recipient
//! validation, receive policies, spending limits) with a setup where those
//! all pass: every pool address is an issuer, the admin sets the cap, the
//! policy is allow-all, no access key, and pool addresses are valid
//! recipients. One known difference is counted, not failed: a mint whose
//! total_supply + amount exceeds max_u256 panics with Panic(0x11) in zempo
//! (mint_internal's checked add) but reverts SupplyCapExceeded in tl, whose
//! cap check is written amount <= supply_cap - total_supply.

const std = @import("std");
const tl = @import("../src/tl.zig");
const zempo = @import("zempo");
const build_options = @import("build_options");

const tip20 = zempo.tip20;
const Slot = zempo.storage.Slot;
const ZAddress = zempo.primitives.Address;
const TestEnv = zempo.context.TestEnv;

const base = @embedFile("../examples/tip20_core.tl");
const max_u256: u256 = std.math.maxInt(u256);
const max_u128: u256 = std.math.maxInt(u128);

/// Pool addresses: tl ids 1..4, zempo addresses 0x1111..11 and so on.
const pool_bytes = [_]u8{ 0x11, 0x22, 0x33, 0x44 };
const n_pool = pool_bytes.len;

fn zaddr(id: u256) ZAddress {
    std.debug.assert(id >= 1 and id <= n_pool);
    return @splat(pool_bytes[@intCast(id - 1)]);
}

const admin: ZAddress = @splat(0x55);
const token: ZAddress = blk: {
    var a: ZAddress = @splat(0);
    a[0] = 0x20;
    a[1] = 0xc0;
    a[19] = 0x7e;
    break :blk a;
};

fn revertName(bytes: []const u8) []const u8 {
    if (bytes.len < 4) return "RevertEmpty";
    const s = bytes[0..4];
    const names = .{
        .{ "InsufficientBalance(uint256,uint256,address)", "InsufficientBalance" },
        .{ "SupplyCapExceeded()", "SupplyCapExceeded" },
        .{ "InsufficientAllowance()", "InsufficientAllowance" },
        .{ "InvalidSupplyCap()", "InvalidSupplyCap" },
        .{ "Panic(uint256)", "Panic" },
    };
    inline for (names) |n| {
        if (std.mem.eql(u8, s, &zempo.abi.selector(n[0]))) return n[1];
    }
    return "Unknown";
}

const Outcome = union(enum) { ok, revert: []const u8 };

fn callZempo(env: *TestEnv, op: []const u8, args: []const u256) !Outcome {
    var ctx = env.context(.t13, 30_000_000);
    const cp = try ctx.checkpoint();
    const result = blk: {
        if (std.mem.eql(u8, op, "transfer")) break :blk tip20.transfer(&ctx, token, zaddr(args[0]), zaddr(args[1]), args[2]);
        if (std.mem.eql(u8, op, "mint")) break :blk tip20.mint(&ctx, token, admin, zaddr(args[0]), args[1]);
        if (std.mem.eql(u8, op, "burn")) break :blk tip20.burn(&ctx, token, zaddr(args[0]), args[1]);
        if (std.mem.eql(u8, op, "approve")) break :blk tip20.approve(&ctx, token, zaddr(args[0]), zaddr(args[1]), args[2]);
        if (std.mem.eql(u8, op, "transfer_from")) break :blk tip20.transfer_from(&ctx, token, zaddr(args[0]), zaddr(args[1]), zaddr(args[2]), args[3]);
        if (std.mem.eql(u8, op, "set_supply_cap")) break :blk tip20.set_supply_cap(&ctx, token, admin, args[0]);
        unreachable;
    };
    var out: Outcome = .ok;
    if (result) |_| {
        ctx.commit(cp);
    } else |err| switch (err) {
        error.Revert => {
            out = .{ .revert = revertName(ctx.revert_bytes()) };
            ctx.revert_to(cp);
        },
        else => return err,
    }
    env.state.end_transaction();
    // Events are not compared; drop them so the test state's log buffer
    // does not fill up across transactions.
    env.state.log_count = 0;
    env.state.log_data_used = 0;
    return out;
}

fn read(env: *TestEnv, slot: Slot) u256 {
    return env.state.get(slot.address, slot.slot);
}

fn setup(env: *TestEnv) !void {
    var ctx = env.context(.t13, 30_000_000);
    try tip20.initialize(&ctx, token, admin, "Test", "TST", "USD", @splat(0), admin);
    try tip20.grant_role(&ctx, token, admin, tip20.issuer_role, admin);
    for (1..n_pool + 1) |id| try tip20.grant_role(&ctx, token, admin, tip20.issuer_role, zaddr(id));
    env.state.end_transaction();
}

fn amount(r: std.Random, in: *const tl.interp.Interp) u256 {
    const v: u8 = @intCast(r.uintLessThan(usize, in.prog.states.len));
    const existing = in.state.get(.{ .state = v, .k0 = @intCast(1 + r.uintLessThan(usize, n_pool)), .k1 = @intCast(1 + r.uintLessThan(usize, n_pool)) });
    return switch (r.uintLessThan(u8, 12)) {
        0, 1 => 0,
        2 => 1,
        3 => r.int(u16),
        4 => max_u256,
        5 => max_u128,
        6 => max_u128 + 1,
        7, 8 => existing,
        9 => existing +% 1,
        10 => r.int(u128),
        else => r.int(u64),
    };
}

fn fail(seed: u64, i: u64, comptime fmt: []const u8, args: anytype) error{ZempoMismatch} {
    std.debug.print("ZEMPO DIFF FAILURE seed=0x{x} op#{d}: " ++ fmt ++ "\nreplay: zig build test -Dzempo=... -Dseed=0x{x}\n", .{ seed, i } ++ args ++ .{seed});
    return error.ZempoMismatch;
}

const Counts = struct { ops: u64 = 0, ok: u64 = 0, reverts: u64 = 0, known_mint_panic: u64 = 0, alias_ok: u64 = 0 };

fn runSeed(gpa: std.mem.Allocator, prog: *const tl.ast.Program, seed: u64, n_ops: u64, counts: *Counts) !void {
    const env = try gpa.create(TestEnv);
    defer gpa.destroy(env);
    env.* = .{};
    try setup(env);
    var in: tl.interp.Interp = .{ .prog = prog, .gpa = gpa };
    defer in.deinit();
    // zempo's initialize sets the cap to max_u128; tl's genesis cap is 0.
    const set_cap = in.findOp("set_supply_cap").?;
    try std.testing.expect(try in.call(set_cap, &.{max_u128}) == .ok);

    var st: [4]u8 = undefined; // balance, allowance, total_supply, supply_cap
    const names = [_][]const u8{ "balance", "allowance", "total_supply", "supply_cap" };
    for (names, 0..) |name, k| {
        for (prog.states, 0..) |s, i| {
            if (std.mem.eql(u8, s.name, name)) st[k] = @intCast(i);
        }
    }

    var prng = std.Random.DefaultPrng.init(seed);
    const r = prng.random();
    var args_buf: [8]u256 = undefined;
    var i: u64 = 0;
    while (i < n_ops) : (i += 1) {
        const op_index = r.uintLessThan(usize, prog.ops.len);
        const op = &prog.ops[op_index];
        const args = args_buf[0..op.params.len];
        for (op.params, args) |p, *a| a.* = if (p.ty == .address) 1 + r.uintLessThan(usize, n_pool) else amount(r, &in);
        const supply_before = in.state.get(.{ .state = st[2] });

        const want = try in.call(op_index, args);
        const got = try callZempo(env, op.name, args);
        counts.ops += 1;
        switch (want) {
            .fault => unreachable,
            .ok => {
                if (got != .ok) return fail(seed, i, "{s} {any}: tl ok, zempo reverted {s}", .{ op.name, args, got.revert });
                counts.ok += 1;
                if (op.params.len >= 2 and op.params[0].ty == .address and op.params[1].ty == .address and args[0] == args[1]) counts.alias_ok += 1;
            },
            .revert => |name| {
                if (got == .ok) return fail(seed, i, "{s} {any}: tl reverted {s}, zempo succeeded", .{ op.name, args, name });
                counts.reverts += 1;
                if (!std.mem.eql(u8, name, got.revert)) {
                    const known = std.mem.eql(u8, op.name, "mint") and std.mem.eql(u8, name, "SupplyCapExceeded") and
                        std.mem.eql(u8, got.revert, "Panic") and @as(u512, supply_before) + args[1] > max_u256;
                    if (!known) return fail(seed, i, "{s} {any}: tl reverted {s}, zempo reverted {s}", .{ op.name, args, name, got.revert });
                    counts.known_mint_panic += 1;
                }
            },
        }
        // Compare every cell tl models.
        for (1..n_pool + 1) |a| {
            const x = in.state.get(.{ .state = st[0], .k0 = @intCast(a) });
            const y = read(env, tip20.balance_slot(token, zaddr(a)));
            if (x != y) return fail(seed, i, "after {s} {any}: balance[{d}] tl {d}, zempo {d}", .{ op.name, args, a, x, y });
            for (1..n_pool + 1) |b| {
                const ax = in.state.get(.{ .state = st[1], .k0 = @intCast(a), .k1 = @intCast(b) });
                const ay = read(env, Slot.at(token, 10).map_address(zaddr(a)).map_address(zaddr(b)));
                if (ax != ay) return fail(seed, i, "after {s} {any}: allowance[{d}][{d}] tl {d}, zempo {d}", .{ op.name, args, a, b, ax, ay });
            }
        }
        const ts = read(env, Slot.at(token, 8));
        const cap = read(env, Slot.at(token, 13));
        if (ts != in.state.get(.{ .state = st[2] })) return fail(seed, i, "after {s}: total_supply differs", .{op.name});
        if (cap != in.state.get(.{ .state = st[3] })) return fail(seed, i, "after {s}: supply_cap differs", .{op.name});
    }
}

test "zempo diff: tl tip20_core and zempo's tip20.zig agree" {
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    var d: tl.diag.Diag = undefined;
    const prog = try tl.parse.parse(arena_state.allocator(), base, &d);
    var counts: Counts = .{};
    const first: u64 = build_options.seed orelse 0x2e3b0001;
    const n_seeds: u64 = if (build_options.seed != null) 1 else @max(1, build_options.seeds / 8);
    const n_ops: u64 = @max(1, build_options.ops / 4);
    var s: u64 = 0;
    while (s < n_seeds) : (s += 1) {
        std.debug.print("zempo diff: seed=0x{x}\n", .{first + s});
        try runSeed(gpa, &prog, first + s, n_ops, &counts);
    }
    std.debug.print("zempo diff: {d} seeds x {d} ops = {d} ops: {d} ok, {d} reverted (same reason), {d} ok with from == to; known difference (mint overflow Panic vs SupplyCapExceeded): {d}\n", .{
        n_seeds, n_ops, counts.ops, counts.ok, counts.reverts, counts.alias_ok, counts.known_mint_panic,
    });
}
