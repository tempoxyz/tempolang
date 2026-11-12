//! tl-ledger: a tiny language for ledger state transitions whose invariants
//! are compile-time checks. See README.md.

pub const ast = @import("ast.zig");
pub const diag = @import("diag.zig");
pub const parse = @import("parse.zig");
pub const prover = @import("prover.zig");
pub const check = @import("check.zig");
pub const interp = @import("interp.zig");
pub const codegen = @import("codegen.zig");

test {
    _ = prover;
    _ = check;
    _ = interp;
    _ = codegen;
}
