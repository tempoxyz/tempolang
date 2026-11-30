// sb_store_load for builds without node/store_load.tl: the node input's F
// line of a file that is no state-bloat dump (node/state_full.tl
// prestate_load_file) fails with SB_E_FORMAT.
@deterministic;

fn sb_store_load(path: u64) -> u64 {
    if path == 0 {
        return SB_E_FORMAT;
    }
    return SB_E_FORMAT;
}
