//! Test root for the optional differential test against zempo
//! (zig build test -Dzempo=/path/to/zempo).

test {
    _ = @import("tests/zempo_diff.zig");
}
