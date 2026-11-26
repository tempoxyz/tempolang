@trusted("node/propose.tl's node_propose (@legacy, not checked yet)") fn vgl_vt_node_propose(parent: u64, view: u64, ts_ms: u64, out: u64) -> u64 { return vt_node_propose(parent, view, ts_ms, out); }
