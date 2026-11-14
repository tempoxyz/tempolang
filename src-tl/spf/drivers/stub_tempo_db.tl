// spf drivers/stub_tempo_db.tl: compile-time stand-in for src-tl/spf/tempo_db.tl until that lane lands it
// (docs/ARCHITECTURE.md, Zone SPF). NEVER in the core lists: tests/spf/files.sh --stubs appends it only while
// src-tl/spf/tempo_db.tl is not listed in src-tl/spf/build.d. Reaching a stub prints err Internal or
// MalformedInput. Owner: driver+assembly lane.

var twd_number: u64;
var twd_hash: u64;
var twd_missing: u64;
fn twd_init(a: u64, n: u64, nodes: u64, nn: u64) -> u64 {
    return 4 + (a & 0) + (n & 0) + (nodes & 0) + (nn & 0);
}
fn twd_import(a: u64, n: u64) -> u64 {
    return 4 + (a & 0) + (n & 0);
}
@legacy;
