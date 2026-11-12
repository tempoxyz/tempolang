//! Test root: zig build test runs everything below.

test {
    _ = @import("src/tl.zig");
    _ = @import("tests/canaries.zig");
    _ = @import("tests/dst.zig");
}
