// xe_x4s_d3_none.tl: store/state.tl's entries for xe_x4.tl's state process
// (TL_XE_S, x4s_*) over disk3 (STATE_FILES=xe XE_COLD=disk3, node/sources.sh),
// which has none of store/state.tl's tables, journals or dirty lists S owns
// and L ships: st_s_able 0, so x4s_env says no and S never starts (x4s_on
// 0: every x4s_* hook stays out of the way), and every other entry returns
// at once. sr3_detach and sr3_repin are store/state_r3_none.tl's (disk3 links
// no in-memory r3); xn_s_ovl_drop is xe_nst.tl's (x4s_rollback's overlay
// drop), which disk3's xe_nst_d3.tl does not have.

@deterministic;

const ST_D_CAP = 4194304 - TL_WASM * (4194304 - 262144);
const ST_DLA = 136;
const ST_DLS = 88;
const ST_SJ_K = 16;
machine StBlock {
    Between, Open;
    Between -> Open;
    * -> Between;
}
var st_in_block: StBlock;
var st_number: BlockNum;
var st_scp_nm: [u8; 16];
var st_sj_shn: u64;

@total fn st_s_able() -> u64 { return 0; }
fn st_begin_any(number: BlockNum) -> u64 { return IfRes.Unavailable; }
fn st_commit_one() -> u64 { return IfRes.Unavailable; }
@span(buf, n) fn st_dl_apply(buf: u64, n: u64) -> u64 { return 0; }
fn st_dl_drop() -> u64 { return 0; }
@span(buf, n, old32, 32, new32, 32) fn st_dl_fixval(buf: u64, n: u64, old32: u64, new32: u64) -> u64 { return 0; }
@total fn st_dl_jn() -> u64 { return 0; }
@span(buf, cap) fn st_dl_ship(buf: u64, cap: u64) -> u64 { return 0; }
@total fn st_dl_stat(k: u64) -> u64 { return 0; }
fn st_jep_mark() -> u64 { return 0; }
fn st_pa_detach() -> u64 { return 0; }
fn st_s_abort() -> u64 { return 0; }
fn st_s_begin() -> u64 { return 0; }
fn st_s_keep(jn: u64) -> u64 { return 0; }
@total fn st_s_kept() -> u64 { return 0; }
@total fn st_s_more() -> u64 { return 0; }
@total fn st_s_next() -> u64 { return 0; }
@total fn st_s_top() -> u64 { return 0; }
@span(buf, cap) fn st_s_save(buf: u64, cap: u64) -> u64 { return 0; }
@span(buf, cap) fn st_s_ship(buf: u64, cap: u64) -> u64 { return 0; }
@span(buf, cap) fn st_s_ship_j(buf: u64, cap: u64, jo: u64, top: u64, k: u64) -> u64 { return 0; }
fn st_s_undo(k: u64) -> u64 { return 0; }
@total fn st_scp_name() -> u64 { return bufaddr(st_scp_nm); }
@span(name, 16) fn st_shm_copy(at: u64, len: Len, used: Len, name: u64) -> u64 { return 0; }
@span(addr20, 20, slot32, 32, out32, 32) fn st_slot_jep(addr20: u64, slot32: u64, out32: u64) -> u64 { return 0; }
@total fn st_wall_on() -> u64 { return 0; }
@total fn st_lag_set(v: u64) -> u64 { return 0; }
@total fn st_s_ntrk() -> u64 { return 0; }
@total @span(k32, 32) fn st_wbit(k32: u64) -> u64 { return 0; }
@total fn st_wbits_clear() -> u64 { return 0; }
@span(d32, 32) fn xn_s_ovl_drop(d32: u64) -> u64 { return 0; }
@total fn sr3_detach() -> u64 { return 0; }
@total fn sr3_repin() -> u64 { return 0; }
