// state_kv_stub.tl: link with state.tl when the state is memory-only (no
// state_kv.tl): the persistence hooks do nothing (st_pmode stays 0, so
// state.tl never asks for st_persist_root).

fn st_persist_block() -> u64 {
    return 0;
}

fn st_persist_root(out32: u64) -> u64 {
    exit(88);
    return 0;
}

fn st_persist_abort() -> u64 {
    return 0;
}
@legacy;
