// spf drivers/stub_zone_db.tl: compile-time stand-in for src-tl/spf/zone_db.tl until that lane lands it
// (docs/ARCHITECTURE.md, Zone SPF). NEVER in the core lists: tests/spf/files.sh --stubs appends it only while
// src-tl/spf/zone_db.tl is not listed in src-tl/spf/build.d. Reaching a stub prints err Internal or
// MalformedInput. Owner: driver+assembly lane.

fn zdb_init(root: u64, nodes: u64, nn: u64, codes: u64, nc: u64) -> u64 {
    return 4 + (root & 0) + (nodes & 0) + (nn & 0) + (codes & 0) + (nc & 0);
}
@legacy;
