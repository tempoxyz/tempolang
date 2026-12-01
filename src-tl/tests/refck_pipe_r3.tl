// refck_pipe_r3.tl: what node/pipe_st_r3.tl needs in
// src-tl/tests/refck_pipe_r3.files that refck_pipe_full.tl does not give:
// xe's canary seam (xe/xe_canary_none.tl's tcx_pp: no canary).

fn tcx_pp() -> u64 {
    return 0;
}
