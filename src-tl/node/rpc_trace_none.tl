// node/rpc.tl's tracing entry where tracing is not linked (the validator
// builds, whose state backend keeps its own names): debug_trace* and
// trace_* fall through to "method not found".
fn rpc_trace_dispatch(m: u64, mn: u64) -> u64 {
    return 0;
}
