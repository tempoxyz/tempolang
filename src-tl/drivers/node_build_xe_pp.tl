// drivers/node_build_xe.tl's companion with PIPE_PROPOSE=1 in a
// STATE_FILES=xe build (scripts/node-build/build.sh): node/pipe_cand.tl's
// test kill, which node/pipe.tl's pp_attach calls; the builder has no
// journal, so no kill (as drivers/node_build_pipe.tl's).

@deterministic;

@total fn ppc_die(p: u64, num: u64) -> u64 {
    return 0;
}
