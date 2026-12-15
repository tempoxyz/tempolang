// xnj_full.tl: what xe/xe_nst.tl reads of xe's other files in the full-mode
// build of drivers/xe_nst_j.tl (tests/node/state_disk3/xe_nst.sh), which
// links xe_nst.tl alone: xe/xe_x4.tl's x4s_rd (TL_XE_S's hot keys from xe's
// cells), never on here, so xn_rdh reads the tables (xe/xe_none.tl's).

@total @span(a20, 20, k32, 32, out32, 32) fn x4s_rd(a20: u64, k32: u64, out32: u64) -> u64 {
    return 0;
}
