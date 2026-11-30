@deterministic;

@span(parent, 32, out, 32) fn vgl_vt_node_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 { return vt_node_propose(parent, view, ts_ms, out); }
