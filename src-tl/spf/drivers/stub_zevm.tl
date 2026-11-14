// spf drivers/stub_zevm.tl: compile-time stand-in for src-tl/spf/zevm.tl until that lane lands it
// (docs/ARCHITECTURE.md, Zone SPF). NEVER in the core lists: tests/spf/files.sh --stubs appends it only while
// src-tl/spf/zevm.tl is not listed in src-tl/spf/build.d. Reaching a stub prints err Internal or
// MalformedInput. Owner: driver+assembly lane.

fn zevm_init() -> u64 {
    return 0;
}
fn zevm_batch_begin() -> u64 {
    return 0;
}
fn zevm_execute_block(i: u64, parent: u64) -> u64 {
    return 1 + (i & 0) + (parent & 0);
}
fn zst_storage(a: u64, s: u64, out: u64) -> u64 {
    return 1 + (a & 0) + (s & 0) + (out & 0);
}
fn zst_state_root(out: u64) -> u64 {
    return 1 + (out & 0);
}
fn zevm_ntx() -> u64 {
    return 0;
}
fn zevm_tx_addr(k: u64) -> u64 {
    return k & 0;
}
fn zevm_tx_len(k: u64) -> u64 {
    return k & 0;
}
fn zevm_rcpt_type(k: u64) -> u64 {
    return k & 0;
}
fn zevm_rcpt_success(k: u64) -> u64 {
    return k & 0;
}
fn zevm_rcpt_cumgas(k: u64) -> u64 {
    return k & 0;
}
fn zevm_rcpt_logs_addr(k: u64) -> u64 {
    return k & 0;
}
fn zevm_rcpt_logs_len(k: u64) -> u64 {
    return k & 0;
}
fn zevm_gas_used() -> u64 {
    return 0;
}
fn zevm_blob_gas_used() -> u64 {
    return 0;
}
fn zevm_nreq() -> u64 {
    return 0;
}
fn zevm_req_addr(k: u64) -> u64 {
    return k & 0;
}
fn zevm_req_len(k: u64) -> u64 {
    return k & 0;
}
@legacy;
