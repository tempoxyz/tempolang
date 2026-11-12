//! Compiler diagnostics.

const std = @import("std");

pub const Kind = enum {
    syntax,
    name,
    type,
    /// A subtraction the checker cannot prove stays >= 0.
    underflow,
    /// An addition the checker cannot prove stays <= max_u256.
    overflow,
    /// An operation may break a linear invariant over scalars.
    invariant,
    /// An operation may break a sum(map) == scalar invariant.
    conservation,
    /// A require after a state write: reverts must not leave partial writes.
    require_after_effect,
    /// An invariant does not hold in the all-zero genesis state.
    genesis,
    /// The program exceeds a v0 checker bound.
    limit,
};

pub const Diag = struct {
    kind: Kind,
    line: u32,
    op: []const u8 = "",
    invariant: []const u8 = "",
    /// Alias case, such as "from == to".
    aliasing: []const u8 = "",
    /// Branches taken, such as "if allowance[from][spender] != max_u256 -> then".
    path: []const u8 = "",
    message: []const u8,

    pub fn format(d: Diag, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{d}: error[{s}]: {s}", .{ d.line, @tagName(d.kind), d.message });
        if (d.aliasing.len > 0) try w.print("\n    aliasing: {s}", .{d.aliasing});
        if (d.path.len > 0) try w.print("\n    path: {s}", .{d.path});
    }
};
