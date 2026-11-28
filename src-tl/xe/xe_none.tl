// xe_none.tl: the xe hooks every build that does not link the xe engine
// links (node/sources.sh XE_FILES' default): node/import.tl's plain build
// branch asks xe_run_tx first and runs exec_tx on XE_PASS, which this stub
// always answers, so execution is exactly the generic path's. The offline
// builder (scripts/node-build/build.sh) links src-tl/xe/xe_nb.tl and its
// files instead (docs/engine/xe_m1.md).

const XE_PASS = 1000;     // not an IF_* code: the caller runs exec_tx

@total fn xe_init() -> u64 { return 0; }
@total @span(a20, 20) fn xe_seed(a20: u64) -> u64 { return 0; }
@total fn xe_block_begin(t0: u64, n: u64, env: u64, ok: u64) -> u64 { return 0; }
@total fn xe_run_tx(k: u64, t: u64, env: u64) -> u64 { return XE_PASS; }
@total fn xe_after(k: u64, s: u64) -> u64 { return 0; }
@total fn xe_leave() -> u64 { return 0; }
@total fn xe_summary() -> u64 { return 0; }
