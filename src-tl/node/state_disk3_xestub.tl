// state_disk3_xestub.tl: what node/state_disk3_stx.tl's stager calls of
// node/state_disk3_xe.tl (the seam for the execution engine xe), in a
// disk3 build without xe (node/sources.sh without D3_XE=1): no xe block
// is ever handed to the stager, so staging one is a failure (95).

fn d3e_stx_stage(off: u64, n: u64) -> u64 {
    return 95;
}
