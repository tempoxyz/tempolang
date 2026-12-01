// xe_shfb.tl: the sharded hot segment's deferral hook (TL_XE_SHARD=P,
// src-tl/xe/xe_shard.tl; prefix xsh_). Linked ahead of xe_par.tl, whose
// phase A asks it about every transaction before checking it.
//
//   xsh_fb_need(i, sh)  on shard sh, before position i of the round's
//                       refs (xe_par.tl xy_rec(i) is its record): 1 defers
//                       it, 0 lets phase A check it. A deferred position is
//                       flagged (XY_F_DEFER): its sender stops (none of its
//                       later positions runs in the round, so a sender that
//                       defers once defers every later transaction), and
//                       the leader runs the round's positions before the
//                       first flag in parallel, then the flagged one
//                       serially through x3's kernel path (xe_tx1, exactly
//                       TL_XE=3's), then the rest in a new round
//                       (xe_x3.tl x3_sh_round).
//
// What phase A already defers without the hook (xe_par.tl xy_txa, the
// conservative check of docs/engine/xe_parallel.md): a record outside the
// hot shape (allowance, policy, registry, keychain, 2D or protocol nonce,
// an AMM fee route), a fee or transfer above the committed balance less
// the sender's own earlier debits (credits never counted, so a transaction
// funded only by a credit, earlier or later in the block, is deferred),
// a sender or recipient balance that reaches 0, a replay hash or ring slot
// hash that is live or written earlier in the block. So this stub defers
// nothing on its own; the always-defer canary (xsh_k_all, set by the node
// from its CANARIES=1 seam, never from the environment here) defers every
// position, which must leave the chain byte for byte TL_XE=3's.
//
// Why the leader runs the positions after a deferral again in parallel
// rather than once more after the barrier: position j of the hot segment
// marks ring slot ring_ptr + j only when every earlier hot transaction
// marked, so a deferred transaction that fails moves every later slot;
// the rounds keep each parallel run's positions a prefix of what the
// serial kernel runs from the same state.

@deterministic;

enum XshDefer {
    ByRule, // xsh_fb_need's rules
    All, // defer every position (the canary)
}
var xsh_k_all: XshDefer;
enum XshMerge {
    Every, // every shard's credits merged once
    DropLast, // the last shard's credits left out (the canary, TL_XESH_CANARY=1)
    TwiceFirst, // a shard's first credit applied twice (the canary, TL_XESH_CANARY=2)
}
var xsh_k_mdrop: XshMerge;

// The credit canaries (TL_XESH_CANARY, set by the node from its CANARIES=1
// seam tcx_shcredit before the pool's fork, never from the environment
// here), each a merge bug that changes the chain (tests/xe/run.sh's shard
// canary legs must see both): xsh_mdrop is 1 when phase M on a shard is to
// leave out the credits shard s of p sent it, for the last shard (1);
// xsh_mtwice is 1 when a shard is to apply the first credit it merges twice
// (2).
@total fn xsh_mdrop(s: u64, p: u64) -> u64 {
    if xsh_k_mdrop == XshMerge.DropLast && p >= 2 && s + 1 == p {
        return 1;
    }
    return 0;
}

@total fn xsh_mtwice() -> u64 {
    if xsh_k_mdrop == XshMerge.TwiceFirst {
        return 1;
    }
    return 0;
}

@total fn xsh_fb_need(i: u64, sh: u64) -> u64 {
    if xsh_k_all == XshDefer.All {
        return 1;
    }
    return 0;
}
