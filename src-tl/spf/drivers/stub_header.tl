// spf drivers/stub_header.tl: compile-time stand-in for src-tl/spf/header.tl until that lane lands it
// (docs/ARCHITECTURE.md, Zone SPF). NEVER in the core lists: tests/spf/files.sh --stubs appends it only while
// src-tl/spf/header.tl is not listed in src-tl/spf/build.d. Reaching a stub prints err Internal or
// MalformedInput. Owner: driver+assembly lane.

const SH_PARENT_HASH = 0;
const SH_OMMERS_HASH = 32;
const SH_BENEFICIARY = 64;
const SH_STATE_ROOT = 96;
const SH_TX_ROOT = 128;
const SH_RECEIPTS_ROOT = 160;
const SH_BLOOM = 192;
const SH_DIFFICULTY = 448;
const SH_MIX_HASH = 480;
const SH_NONCE = 512;
const SH_WITHDRAWALS_ROOT = 520;
const SH_PARENT_BEACON_ROOT = 552;
const SH_REQUESTS_HASH = 584;
const SH_BAL_HASH = 616;
const SH_NUMBER = 648;
const SH_GAS_LIMIT = 656;
const SH_GAS_USED = 664;
const SH_TIMESTAMP = 672;
const SH_BASE_FEE = 680;
const SH_BLOB_GAS_USED = 688;
const SH_EXCESS_BLOB_GAS = 696;
const SH_SLOT_NUMBER = 704;
const SH_EXTRA = 712;
const SH_EXTRA_LEN = 720;
const SH_MILLIS = 728;
const SH_GENERAL_GAS_LIMIT = 736;
const SH_SHARED_GAS_LIMIT = 744;
const SH_FLAGS = 752;
const SH_SIZE = 1024;
const SH_HAS_BASE_FEE = 1;
const SH_HAS_WITHDRAWALS_ROOT = 2;
const SH_HAS_BLOB_GAS_USED = 4;
const SH_HAS_EXCESS_BLOB_GAS = 8;
const SH_HAS_PARENT_BEACON_ROOT = 16;
const SH_HAS_REQUESTS_HASH = 32;
fn sh_new() -> u64 {
    return arena_alloc(SH_SIZE);
}
fn sh_decode(a: u64, n: u64, rec: u64) -> u64 {
    return 1 + (a & 0) + (n & 0) + (rec & 0);
}
fn sh_hash(rec: u64, out: u64) -> u64 {
    return (rec & 0) + (out & 0);
}
@legacy;
