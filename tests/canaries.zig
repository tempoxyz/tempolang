//! The checker accepts examples/tip20_core.tl, and rejects each mutation of
//! it with the right error kind, operation, invariant and alias case.

const std = @import("std");
const tl = @import("../src/tl.zig");

const base = @embedFile("../examples/tip20_core.tl");

test "checker accepts examples/tip20_core.tl" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var d: tl.diag.Diag = undefined;
    const prog = try tl.parse.parse(arena, base, &d);
    const res = try tl.check.check(arena, &prog);
    for (res.diags) |x| std.debug.print("tip20_core.tl:{f}\n", .{x});
    try std.testing.expect(res.ok());
    try std.testing.expectEqual(@as(usize, 6), res.stats.ops);
    std.debug.print("checker: tip20_core.tl accepted: {d} ops, {d} alias cases, {d} paths, {d} proof obligations\n", .{
        res.stats.ops, res.stats.alias_cases, res.stats.paths, res.stats.obligations,
    });
}

const Canary = struct {
    name: []const u8,
    find: []const u8,
    replace: []const u8,
    kind: tl.diag.Kind,
    op: []const u8,
    invariant: []const u8 = "",
    /// Substring the diagnostic's alias case must contain.
    aliasing: []const u8 = "",
};

const canaries = [_]Canary{
    .{
        .name = "transfer drops its balance require",
        .find = "amount: u256) {\n    require amount <= balance[from] else InsufficientBalance;\n    balance[from] -= amount;\n    balance[to] += amount;\n}\n\nop mint",
        .replace = "amount: u256) {\n    balance[from] -= amount;\n    balance[to] += amount;\n}\n\nop mint",
        .kind = .underflow,
        .op = "transfer",
        .aliasing = "from != to",
    },
    .{
        .name = "transfer credits the recipient twice",
        .find = "    balance[to] += amount;\n}\n\nop mint",
        .replace = "    balance[to] += amount;\n    balance[to] += amount;\n}\n\nop mint",
        .kind = .conservation,
        .op = "transfer",
        .invariant = "conserve",
    },
    .{
        .name = "transfer caches both balances and forgets from == to",
        .find = "    balance[from] -= amount;\n    balance[to] += amount;\n}\n\nop mint",
        .replace = "    let from_before = balance[from];\n    let to_before = balance[to];\n    balance[from] = from_before - amount;\n    balance[to] = to_before + amount;\n}\n\nop mint",
        .kind = .conservation,
        .op = "transfer",
        .invariant = "conserve",
        .aliasing = "from == to",
    },
    .{
        .name = "mint without the supply cap check",
        .find = "    require amount <= supply_cap - total_supply else SupplyCapExceeded;\n",
        .replace = "",
        .kind = .overflow,
        .op = "mint",
    },
    .{
        .name = "mint bounded by max_u128 instead of supply_cap",
        .find = "amount <= supply_cap - total_supply else",
        .replace = "amount <= max_u128 - total_supply else",
        .kind = .invariant,
        .op = "mint",
        .invariant = "supply_bound",
    },
    .{
        .name = "mint credits without raising total_supply",
        .find = "    total_supply += amount;\n    balance[to] += amount;\n",
        .replace = "    balance[to] += amount;\n",
        .kind = .conservation,
        .op = "mint",
        .invariant = "conserve",
    },
    .{
        .name = "burn leaves total_supply unchanged",
        .find = "    balance[from] -= amount;\n    total_supply -= amount;\n",
        .replace = "    balance[from] -= amount;\n",
        .kind = .conservation,
        .op = "burn",
        .invariant = "conserve",
    },
    .{
        .name = "transfer_from decrements the allowance with swapped keys",
        .find = "allowance[from][spender] -= amount",
        .replace = "allowance[spender][from] -= amount",
        .kind = .underflow,
        .op = "transfer_from",
        .aliasing = "spender != from",
    },
    .{
        .name = "transfer_from decrements an unchecked allowance",
        .find = "    require amount <= allowance[from][spender] else InsufficientAllowance;\n",
        .replace = "",
        .kind = .underflow,
        .op = "transfer_from",
    },
    .{
        .name = "transfer_from checks the balance after writing the allowance",
        .find = "    require amount <= balance[from] else InsufficientBalance;\n    if allowance[from][spender] != max_u256 {\n        allowance[from][spender] -= amount;\n    }\n",
        .replace = "    if allowance[from][spender] != max_u256 {\n        allowance[from][spender] -= amount;\n    }\n    require amount <= balance[from] else InsufficientBalance;\n",
        .kind = .require_after_effect,
        .op = "transfer_from",
    },
    .{
        .name = "set_supply_cap without the max_u128 bound",
        .find = "    require cap <= max_u128 else SupplyCapExceeded;\n",
        .replace = "",
        .kind = .invariant,
        .op = "set_supply_cap",
        .invariant = "cap_bound",
    },
};

test "mutation canaries are rejected with the right error" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (canaries) |c| {
        // The mutation must apply to exactly one place in the real program.
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, base, c.find));
        const src = try std.mem.replaceOwned(u8, arena, base, c.find, c.replace);
        var d: tl.diag.Diag = undefined;
        const prog = try tl.parse.parse(arena, src, &d);
        const res = try tl.check.check(arena, &prog);
        const ok = res.diags.len == 1 and
            res.diags[0].kind == c.kind and
            std.mem.eql(u8, res.diags[0].op, c.op) and
            std.mem.eql(u8, res.diags[0].invariant, c.invariant) and
            std.mem.indexOf(u8, res.diags[0].aliasing, c.aliasing) != null;
        if (!ok) {
            std.debug.print("canary '{s}': expected error[{s}] in op {s} (invariant '{s}', aliasing '{s}'), got {d} diagnostic(s):\n", .{
                c.name, @tagName(c.kind), c.op, c.invariant, c.aliasing, res.diags.len,
            });
            for (res.diags) |x| std.debug.print("  {f}\n", .{x});
            return error.CanaryNotRejected;
        }
        std.debug.print("canary rejected: {s}\n  {f}\n", .{ c.name, res.diags[0] });
    }
    std.debug.print("canaries: {d}/{d} rejected with the expected error\n", .{ canaries.len, canaries.len });
}

test "parser and checker reject ill-formed programs" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const bad = [_]struct { src: []const u8, kind: tl.diag.Kind }{
        .{ .src = "ledger x; state b: map[address] u256; op f(a: u256) { b[a] = 1; }", .kind = .type },
        .{ .src = "ledger x; state t: u256; op f(v: u256) { v = 1; }", .kind = .type },
        .{ .src = "ledger x; state t: u256; invariant i: t != 0;", .kind = .syntax },
        .{ .src = "ledger x; state t: u256; op f() { t = q; }", .kind = .name },
        .{ .src = "ledger x; state const: u256;", .kind = .name },
    };
    for (bad) |b| {
        var d: tl.diag.Diag = undefined;
        if (tl.parse.parse(arena, b.src, &d)) |_| {
            return error.ExpectedParseFailure;
        } else |_| try std.testing.expectEqual(b.kind, d.kind);
    }
    // Genesis: an invariant false in the all-zero state.
    var d: tl.diag.Diag = undefined;
    const prog = try tl.parse.parse(arena, "ledger x; state t: u256; invariant i: t >= 1;", &d);
    const res = try tl.check.check(arena, &prog);
    try std.testing.expectEqual(@as(usize, 1), res.diags.len);
    try std.testing.expectEqual(tl.diag.Kind.genesis, res.diags[0].kind);
}
