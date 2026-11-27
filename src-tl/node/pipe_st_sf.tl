// The pipelined propose's overlay rename (node/pipe.tl pp_seal) on
// node/state_full.tl's overlay table, for STATE_FILES=full and disk2
// (disk2's overlays are state_full.tl's): linked only into PIPE_PROPOSE=1
// builds of those backends (scripts/node-devnet/build-validator.sh,
// scripts/node-build/build.sh), never into the shipped full validator.
// disk3 renames its own overlay slots (node/state_disk3_pipe.tl).
//   pp_st_rename(old32, new32) -> 1 when the sealed overlay old32's digest
//     became new32 (the digest only, never its records); 0 when old32 is
//     not an overlay or new32 is one already.

@trusted("node/state_full.tl's overlay table (@legacy, not checked yet): overlay old32's digest becomes new32 (sf_ov_dig only, never its records); 1 when renamed") fn pp_st_rename(old32: u64, new32: u64) -> u64 {
    let x = sf_find(old32);
    if x == SF_NONE || sf_find(new32) != SF_NONE {
        return 0;
    }
    st_cp32(sf_ov_dig + 32 * x, new32);
    return 1;
}
