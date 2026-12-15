// xe_none.tl: the xe hooks of every build that does not link xe's files
// (node/sources.sh links it unless STATE_FILES=xe): node/import.tl's plain
// build branch asks xe_run_tx first and runs exec_tx on XE_PASS
// (node/iface.tl), which this stub always answers, so execution is exactly
// the generic path's. A STATE_FILES=xe build links src-tl/xe/xe.files,
// whose src-tl/xe/xe_nb.tl defines them (docs/engine/xe_m1.md).

@deterministic;

@total fn xe_init() -> u64 { return 0; }
@total fn xe_mode_bad() -> u64 { return 0; }
@total @span(a20, 20) fn xe_seed(a20: u64) -> u64 { return 0; }
@total fn xe_block_begin(t0: u64, n: u64, env: u64, ok: u64) -> u64 { return 0; }
@total fn xe_run_tx(k: u64, t: u64, env: u64) -> u64 { return XE_PASS; }
@total fn xe_after(k: u64, s: u64) -> u64 { return 0; }
@total fn xe_owns(k: u64) -> u64 { return 0; }
@total fn xe_leave() -> u64 { return 0; }
@total fn xe_summary() -> u64 { return 0; }
@total fn xe_hot_base() -> u64 { return 0; }
@total fn xe_hot_skip() -> u64 { return 0; }
// node/voter.tl vt_apply, around a block's imp_execute: xe/xe_x3v.tl's
// verify path (TL_XE=3's default)
@total fn xe_vfy_begin(hdr: u64) -> u64 { return 0; }
@total fn xe_vfy_end(e: u64) -> u64 { return 0; }
// node/voter.tl vt_node_block: 1 when a peer block's transactions are kept
// as their bytes at its arrival (xe_x3v.tl); never here
@total fn xe_vfy_lazy() -> u64 { return 0; }
@total fn xe_vfy_pf_skip() -> u64 { return 0; }
// node/import.tl's build: the receipts root by xe's ordered trie (xe_pipe.tl); 0 here: trie_root
@total @span(out, 32) fn xe_rroot(out: u64) -> u64 { return 0; }
// node/voter.tl's sender workers: the keys cache (xe/xe_idx.tl xic_*);
// nothing kept here, so every entry stays invalid and xi_fill hashes
const XIC_E = 128;
@total @span(a20, 20, e, XIC_E) fn xic_make(a20: u64, e: u64) -> u64 { return 0; }
@total @span(e, XIC_E) fn xic_put(e: u64) -> u64 { return 0; }
@total @span(e, XIC_E) fn xic_pf(e: u64) -> u64 { return 0; }
// and the replay cache (xrc_*): nothing kept, pass 4 hashes
const XRC_E = 160;
@total @span(e, XRC_E, p, n) fn xrc_make(e: u64, p: u64, n: u64) -> u64 { return 0; }
@total @span(e, XRC_E) fn xrc_put(e: u64) -> u64 { return 0; }
@total @span(e, XRC_E) fn xrc_pf(e: u64) -> u64 { return 0; }
// node/voter.tl: a block finalized (its digest); xe_pipe.tl's frees the refs of
// xe's sealed block with that digest
@total @span(d32, 32) fn xe_fin_note(d32: u64) -> u64 { return 0; }
// node/val_glue.tl vg_pace_net: transactions in xe's pool (xe_glue.tl); none here
@total fn xe_pace_pool() -> u64 { return 0; }
// node/voter.tl: a finalized block's kept hashes from xe's records (xe_pipe.tl); none here
@total @span(d32, 32) fn xe_fin_hx(d32: u64) -> u64 { return 0; }
// drivers/sx_validator.tl main's startup call: xe's buffers mapped before the
// forks (src-tl/xe/xe_glue.tl xe_warm); nothing without xe.
@init @total fn xe_warm() -> u64 { return 0; }
// drivers/sx_validator.tl main's startup call: TL_XE=4's sealer started
// (src-tl/xe/xe_x4.tl x4_warm); nothing without xe.
@init @total fn x4_warm() -> u64 { return 0; }
@total fn pw_live() -> u64 { return 0; }
@total fn x4s_on() -> u64 { return 0; }
@total @span(out32, 32) fn x4s_bh(n: u64, out32: u64) -> u64 { return 0; }
@total fn x4s_post() -> u64 { return 0; }
@total fn x4s_hold(struck: u64) -> u64 { return 0; }
@total fn x4s_at(fresh: u64) -> u64 { return 0; }
@total fn x4s_predrop() -> u64 { return 0; }
@total @span(out32, 32) fn x4s_vroot(out32: u64) -> u64 { return 0; }
@total @span(a20, 20, k32, 32, out32, 32) fn x4s_rd(a20: u64, k32: u64, out32: u64) -> u64 { return 0; }
// node/voter.tl and node/val_glue.tl's streamed verify (TL_SVER): the
// chunks run on xe's kernel (xe_x3v.tl xe_sv_*); without xe no stream runs
@total @span(par, 32, cb, 20) fn xe_sv_begin(par: u64, ts_ms: Millis, bf: u64, gl: u64, cb: u64) -> u64 { return 0; }
@total @span(recs, n) fn xe_sv_chunk(recs: u64, n: u64, k: u64) -> u64 { return 0; }
@total fn xe_sv_end() -> u64 { return 18446744073709551615; }
@total fn xe_sv_abort() -> u64 { return 0; }
@total fn xe_sv_close(e: u64) -> u64 { return 0; }
@total fn xe_sv_rpost() -> u64 { return 0; }
@total fn xe_sv_total(n: u64) -> u64 { return 0; }
@total fn xe_sv_rposted() -> u64 { return 0; }
@total @span(out, 32) fn xe_sv_rroot(out: u64) -> u64 { return 0; }
