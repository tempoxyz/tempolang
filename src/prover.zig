//! A small, sound linear-arithmetic prover for the checker.
//!
//! Facts are linear forms read as "form >= 0" over integer variables. To prove
//! goal >= 0, add its integer negation (-goal - 1 >= 0) and show the system has
//! no rational solution by Fourier-Motzkin elimination. No rational solution
//! means no integer solution, so a "proved" answer is sound. Each row is
//! tightened for integers (divide by the gcd of its coefficients, floor the
//! constant), which stays sound. Any arithmetic overflow, or more rows than
//! max_rows, answers "not proved": the checker then rejects, never accepts.

const std = @import("std");
const assert = std.debug.assert;

pub const max_vars = 24;
pub const max_rows = 4096;
pub const Num = i512;

pub const Lin = struct {
    c: Num = 0,
    a: [max_vars]Num = @splat(0),

    pub fn constant(v: Num) Lin {
        return .{ .c = v };
    }

    pub fn variable(i: usize) Lin {
        var l: Lin = .{};
        l.a[i] = 1;
        return l;
    }

    pub fn add(x: Lin, y: Lin) error{Overflow}!Lin {
        var r: Lin = .{ .c = try std.math.add(Num, x.c, y.c) };
        for (0..max_vars) |i| r.a[i] = try std.math.add(Num, x.a[i], y.a[i]);
        return r;
    }

    pub fn sub(x: Lin, y: Lin) error{Overflow}!Lin {
        var r: Lin = .{ .c = try std.math.sub(Num, x.c, y.c) };
        for (0..max_vars) |i| r.a[i] = try std.math.sub(Num, x.a[i], y.a[i]);
        return r;
    }

    pub fn scale(x: Lin, k: Num) error{Overflow}!Lin {
        var r: Lin = .{ .c = try std.math.mul(Num, x.c, k) };
        for (0..max_vars) |i| r.a[i] = try std.math.mul(Num, x.a[i], k);
        return r;
    }

    pub fn addConst(x: Lin, k: Num) error{Overflow}!Lin {
        var r = x;
        r.c = try std.math.add(Num, x.c, k);
        return r;
    }

    pub fn isConstant(x: Lin) bool {
        for (x.a) |v| if (v != 0) return false;
        return true;
    }

    pub fn eql(x: Lin, y: Lin) bool {
        if (x.c != y.c) return false;
        for (0..max_vars) |i| if (x.a[i] != y.a[i]) return false;
        return true;
    }
};

/// Divide by the gcd of the coefficients and floor the constant. Sound over
/// the integers: sum(a_i x_i) + c >= 0 with g | a_i implies
/// sum(a_i/g x_i) + floor(c/g) >= 0.
fn tighten(row: *Lin) void {
    var g: u512 = 0;
    for (row.a) |v| {
        if (v != 0) g = if (g == 0) @abs(v) else std.math.gcd(g, @abs(v));
    }
    if (g <= 1) return;
    const gs: Num = @intCast(g);
    for (&row.a) |*v| v.* = @divExact(v.*, gs);
    row.c = @divFloor(row.c, gs);
}

fn rowHash(row: *const Lin) u64 {
    return std.hash.Wyhash.hash(0, std.mem.asBytes(row));
}

/// True only if the rows (each "row >= 0") have no integer solution.
pub fn infeasible(gpa: std.mem.Allocator, rows_in: []const Lin) bool {
    return infeasibleInner(gpa, rows_in) catch false;
}

fn infeasibleInner(gpa: std.mem.Allocator, rows_in: []const Lin) !bool {
    var rows: std.ArrayList(Lin) = .empty;
    defer rows.deinit(gpa);
    for (rows_in) |r| {
        var t = r;
        tighten(&t);
        if (t.isConstant()) {
            if (t.c < 0) return true;
            continue;
        }
        try rows.append(gpa, t);
    }
    var next: std.ArrayList(Lin) = .empty;
    defer next.deinit(gpa);
    var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
    defer seen.deinit(gpa);

    // Each round removes one variable, so this loop is bounded by max_vars.
    for (0..max_vars) |_| {
        if (rows.items.len == 0) return false;
        // Pick the variable whose elimination makes the fewest new rows.
        var best: ?usize = null;
        var best_cost: usize = std.math.maxInt(usize);
        for (0..max_vars) |v| {
            var pos: usize = 0;
            var neg: usize = 0;
            for (rows.items) |r| {
                if (r.a[v] > 0) pos += 1;
                if (r.a[v] < 0) neg += 1;
            }
            if (pos + neg == 0) continue;
            const cost = pos * neg;
            if (cost < best_cost) {
                best_cost = cost;
                best = v;
            }
        }
        const v = best orelse return false;
        next.clearRetainingCapacity();
        seen.clearRetainingCapacity();
        for (rows.items) |r| {
            if (r.a[v] == 0) try next.append(gpa, r);
        }
        // Rows where v appears with one sign only are dropped by
        // elimination: they can always be satisfied by moving v.
        for (rows.items) |p| {
            if (p.a[v] <= 0) continue;
            for (rows.items) |n| {
                if (n.a[v] >= 0) continue;
                var r = try (try p.scale(-n.a[v])).add(try n.scale(p.a[v]));
                assert(r.a[v] == 0);
                tighten(&r);
                if (r.isConstant()) {
                    if (r.c < 0) return true;
                    continue;
                }
                const h = rowHash(&r);
                if (seen.contains(h)) continue; // Dropping a row is sound.
                try seen.put(gpa, h, {});
                if (next.items.len >= max_rows) return false;
                try next.append(gpa, r);
            }
        }
        std.mem.swap(std.ArrayList(Lin), &rows, &next);
    }
    return false;
}

/// True only if the facts imply goal >= 0 over the integers.
pub fn proveNonneg(gpa: std.mem.Allocator, facts: []const Lin, goal: Lin) bool {
    const negated = (goal.scale(-1) catch return false).addConst(-1) catch return false;
    var rows: std.ArrayList(Lin) = .empty;
    defer rows.deinit(gpa);
    rows.appendSlice(gpa, facts) catch return false;
    rows.append(gpa, negated) catch return false;
    return infeasible(gpa, rows.items);
}

test "prover: chained bounds prove no overflow" {
    const gpa = std.testing.allocator;
    const max_u256: Num = std.math.maxInt(u256);
    const max_u128: Num = std.math.maxInt(u128);
    // Variables: 0 amount, 1 bal_from, 2 bal_to, 3 total, 4 cap.
    const x = Lin.variable;
    var facts: [6]Lin = undefined;
    facts[0] = try x(1).sub(x(0)); // amount <= bal_from
    facts[1] = try (try x(3).sub(x(1))).sub(x(2)); // bal_from + bal_to <= total
    facts[2] = try x(4).sub(x(3)); // total <= cap
    facts[3] = try Lin.constant(max_u128).sub(x(4)); // cap <= max_u128
    facts[4] = x(0);
    facts[5] = x(2);
    const sum = try x(2).add(x(0));
    const goal = try Lin.constant(max_u256).sub(sum);
    try std.testing.expect(proveNonneg(gpa, &facts, goal));
    // Without amount <= bal_from it does not follow.
    try std.testing.expect(!proveNonneg(gpa, facts[1..], goal));
}

test "prover: strict inequalities use integer tightening" {
    const gpa = std.testing.allocator;
    const x = Lin.variable;
    // x0 < x1 and x1 < x0 + 1 is infeasible over integers only.
    const f = [_]Lin{
        try (try x(1).sub(x(0))).addConst(-1),
        try (try x(0).sub(x(1))).addConst(0),
    };
    try std.testing.expect(infeasible(gpa, &f));
    // 2*x0 == 1 has no integer solution.
    const g = [_]Lin{
        try (try x(0).scale(2)).addConst(-1),
        try (try x(0).scale(-2)).addConst(1),
    };
    try std.testing.expect(infeasible(gpa, &g));
}

test "prover: does not prove false goals" {
    const gpa = std.testing.allocator;
    const x = Lin.variable;
    const facts = [_]Lin{ x(0), x(1) };
    try std.testing.expect(!proveNonneg(gpa, &facts, try x(0).sub(x(1))));
}
