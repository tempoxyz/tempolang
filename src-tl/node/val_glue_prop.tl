@deterministic;
@span(parent, 32, out, 32) fn vgl_vt_node_propose(parent: u64, view: View, ts_ms: Millis, out: u64) -> u64 { return vt_node_propose(parent, view, ts_ms, out); }
@span(parent, 32, digest, 32) fn vgl_verify(parent: u64, digest: u64, view: u64) -> u64 { return vt_node_verify(parent, digest); }
