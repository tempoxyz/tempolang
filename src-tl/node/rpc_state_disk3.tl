// rpc_state_disk3.tl: node/rpc.tl's state seam over STATE_FILES=disk3
// (node/rpc_files.sh links it in place of node/rpc_state_full.tl): every
// account and slot of the head is known, as over the full state. One call
// more: node/rpc_pool.tl's pl_admit asks rpc_acct_known of the sender it
// just recovered (pl_from20) for the transaction it decoded (pl_t), right
// before it validates it, and that is where disk3 reads the transaction's
// cold keys ahead into the validator's side table (node/state_disk3_pfb.tl
// d3pf_admit: only in the split mempool process with TL_V3_PF on, else
// nothing). node/rpc.tl's own calls name rpc_a20 and read nothing ahead.

fn rpc_acct_known(a20: u64) -> u64 {
    if a20 == bufaddr(pl_from20) {
        d3pf_admit(pl_t, mpt_sl(bufaddr(pl_from20), 32, 0, 20));
    }
    return 1;
}

// node/spv.tl's mempool loop after each intake slice: the slice's
// admitted transactions read ahead (node/state_disk3_pfb.tl d3pf_aflush).
fn rpc_admit_flush() -> u64 {
    return d3pf_aflush();
}

@total fn rpc_sim_missed() -> u64 {
    return 0;
}

fn rpc_slot_known(a20: u64, k32: u64) -> u64 {
    return 1;
}

// M lines (upstream proof nodes for the witness build) add nothing here.
fn witness_more(p: u64, n: u64) -> u64 {
    return 0;
}

// Admission sharded by sender (TL_SPV_SHARDS, node/spv.tl): the consensus
// process reserves one more v2 reader slot per shard past the first, as the
// store reserved the mempool process's at open (node/state_disk3.tl
// d3_rslot): its id + 1, 0 none (then no more shards).
fn rpc_shard_slot() -> u64 {
    if d3_rslot == 0 {
        return 0;
    }
    return v2e_reserve();
}

// In shard j's process, forked before the mempool process's first state
// read: it reads through its own slot, and its reads ahead feed only its
// own epoch cache (TL_V3_PF_ADM=2's: the side table has one writer, the
// mempool process).
fn rpc_shard_child(slot: u64) -> u64 {
    d3_rslot = slot;
    d3pf_init();
    if d3pf_adm != 2 {
        d3pf_adm = 2;
    }
    return 0;
}
