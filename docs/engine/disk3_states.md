# disk3's state machines

Status: 2026-11-30, inventory at main 3c2d60a. Every implicit state machine in disk3 and in the xe-over-disk3 seam. An
implicit machine is state kept in flags, small integers, booleans, counters, 0-means-none fields, TL_* modes or
calling-order conventions instead of a tl session (docs/TYPESTATE.md). For each machine this page gives:

- its states and how each is encoded today;
- its transitions, with file:function:line and the owner that runs them;
- its invariants and what checks each one today;
- its typing plan: a session, or a DST, model-checker or canary check where compile time can't reach.

docs/STATE_MACHINES.md inventories the rest of the node and xe (intake, consensus, xe's stages); this page covers disk3 and the seam, and links there where the two meet. The machines are typed in the order of section 9. Fusions come after that (section 10): each fuses adjacent
transitions of a graph drawn here. Lines are at 3c2d60a. When a line moves, update this page in the same commit.

Abbreviations: sd3 = src-tl/node/state_disk3.tl, stx = state_disk3_stx.tl, r3 = state_disk3_r3.tl, xe =
state_disk3_xe.tl, hot = state_disk3_hot.tl, rds = state_disk3_rds.tl, rd = state_disk3_rd.tl, kid =
state_disk3_kid.tl, par = state_disk3_par.tl, pipe = state_disk3_pipe.tl, sh = state_disk3_sh.tl, dix =
state_disk3_dix.tl, pfb = state_disk3_pfb.tl, v3 = src-tl/store/v3_rt.tl, merge = store/v2_merge.tl, delta =
store/v2_delta.tl, d2rd = node/state_disk2_rd.tl, xst = src-tl/xe/xe_st.tl.

Owners:

- **L**: the leader's serial thread.
- **S**: the stager process (d3x_child). It owns the v2 shared regions after v2l_set_owner (stx:2627).
- **R**: the r3 workers.
- **F**: the hot tables' builder child, which becomes their feeder.
- **K**: the forked build child (kid).
- **W**: the verifier workers (par).
- **M**: the split mempool process (TL_SPLITVAL).
- **X**: a forked reader (d3r_*).

## 0. The machines at a glance

"Typed" means a session exists today. The lane that owns each machine's stage is the one to agree its typing with.

| # | machine | owner | encoded today | typed | plan |
|---|---|---|---|---|---|
| 1 | block phase (d3) | L | d3_inblk, d3_ovopen, d3_root_ok, d3_stg, d3_kept/d3_nk | no | session at the bk_state_* seam (API change) or runtime |
| 2 | overlay slot (v3t) | L | v3t_ov_st[x] 0/1/2, v3t_open, v3t_on[x], v3t_tip | no | peek-and-step session, parks v3t_ov_st |
| 3 | version chain | L (W13 under phase 2) | entry word 8 chain, per-slot lists | no | follows 2: writes take OvOpen |
| 4 | open-block journal | L | v3t_jn, checkpoint as plain u64 | no | Jcp session; block epoch in cp |
| 5 | finalize and commit sequence, idle sequence | L | sessions D3Fin (d3_commit1) and D3Idle (d3_idle) | yes | the commit_to0 return stays to check |
| 6 | xe pending block and close | L | d3e_st[x], d3e_r3*; the close is session XeClose (parks d3e_tok) | close: yes | peek-and-step over d3e_st |
| 7 | block write range (phase 2) | L, then S/R | XwBlock (xst:849), xs_set_committed, xw_release | open only | extend XwBlock to Closed, Coalesced, Staged, Released |
| 8 | xe-owned entry mark | L | V3T_XO bit, v3t_n_xo | no | runtime and DST (lives in a slab) |
| 9 | pending-digest index | L | d3e_st with d3d_in | no | peek session, parks d3e_st |
| 10 | stager ring entry | L, S | q against d3x_alloc / d3x_put / D3X_TAKEN | no | D3xEnt with parks d3x_kq; FIFO by mc |
| 11 | stager ring bytes | L, S | d3x_pa, d3x_head, D3X_HMAX, tail, d3x_pz | no | watermarks: runtime asserts and DST |
| 12 | kept-entry copy validity | K, W | D3X_CUTLO, HMAX lap | partly (D3cKid) | arm/kentry take D3cArmed; ring_ok runtime |
| 13 | reader slot (epoch table) | parent, then child | v2e_tab state/epoch, v2l pin (id+1, pid) | V2Pin only | V2Slot parks per consumer; child Held |
| 14 | reader-process mode (sd2r) | X, K, W, M, F | sd2r_on, sd2r_adopt, sd2r_sxt0 | no | RdView token from sd2r_start |
| 15 | reader index generation | readers | v2e_rgen, v2sx_in | no | value state: DST |
| 16 | published view seqlock | S (or L) writes, readers read | v2l ctl word 0 odd/even | no | trusted primitive and DST |
| 17 | L's view under the stager | L | d3x_v, d3x_vadopt, d3x_sxt0 | no | Drained token from d3x_drain; @after on reserve |
| 18 | forked reader's epoch view | X | d3r_on, d3r_ev, d3r_vev | no | Reader token from d3r_start |
| 19 | hot tables lifecycle | L, F | d3h_st 0/1/2/3, d3h_why | no | peek tokens; builder an outlives session |
| 20 | builder and feeder protocol | L, F | shared header words, d3hf_seq | no | FeedReq locally; cross-process by DST |
| 21 | hot sync window | L | d3rs_g odd/even, d3rs_d depth, d3h_p0...; the window is session D3Sync | window: yes | depth and odd/even stay DST |
| 22 | answer prediction cursor | L | d3h_exp/ev/sv/hkv | no | hkv linear; the rest stays as caches |
| 23 | feeder residency window | L | d3hf_cs/cn, rcs/rcn/rmk | no | none (performance only), DST |
| 24 | r3 engine lifecycle | L, R | d3s_up, d3s_top, d3s_ncap, d3s_wpend | no | R3Up outlives, parks v3p_slot |
| 25 | r3 close and root | L, R | d3s_bn/cbn, d3_pre_bn, d3p_bn | unit only | R3Close parks, drained on restart |
| 26 | pipeline root deferral (d3p) | L | d3p_blk/have/stale/x | no | D3pDef parks d3p_tok[1] |
| 27 | build child (both sides) | L, K | d3c_armed, d3c_tok, d3c_taint, d3c_flive; d3c_kid, d3c_sealed | D3cKid | D3cWatch; child Claimed -> Blk -> Sealed |
| 28 | verifier worker and hand | L, W | D3W_C_W 0/1/2, d3w_v[7/10]; hand SEQ/MARK/HSTART | D3wKid, D3wBlk | sealed D3wHeld from d3w_end |
| 29 | shadow measurement | L, child | d3sh_k/t0/kid/after, page word | no | low value; drain at end |
| 30 | prefetch key list | L, M, K | v3k_n, v3k_nres, d3pf_apend | no | KeyList token reset -> consumer |
| 31 | record-cache reset and eviction limit | L | st_tab_reset (no callers); v3t_evlim, v3t_hpass | no | Drained token for evict_lim; d3_nk == 0 pre |
| 32 | stager publisher role | L, then the finalize stage | control word D3X_PUBH | D3XPub (landing) | forward-only; already a token |
| 38 | build worker's feed into r3 | L (W writes D3B_WEND) | D3sFeed session, parks d3sf_tok | yes (60401df) | W's word by DST once it lands |
| 33 | block handoff L -> F -> R, S | L, F, R, S | XSG slot words, D3X_PUT/TAKEN/DBLK, an ack word | no | XsgSlot + commit step on L, F's phases as stack flow, DST for the words |
| 34 | stager bell | L, then L and F | D3X_BELL counter (offset 376) | no | one 16-bit half per writer in one futex word |
| 35 | merge schedule and job | S (or L) | v2m_busy, v2m_job, kfork/gfork; v2m_after's thresholds | V2MJob, Merge | busy as a peek; one job at a time as a machine place |
| 36 | page lifecycle | merge child, S | free list, v2_pset, v2m_rt, v2m_b | no | order via Merge tokens; per-page DST |
| 37 | adoption | S (or L) | v2_gen, adoption counter, v2g_xb | @after chain | Adopt stack session |

Already typed in scope, so outside this list: D3cKid (kid:81), D3wKid and D3wBlk (par:119, :133), BlockPipe and Build
(pipe.tl:396, :172), R3Close (store/r3.tl:4609, as a unit), XwBlock (xst:849, open state only), and V2Pin and V2MJob
(merge:238-253).

## 1. The block on L

These five machines run in one stack of calls on L for each block, which is why most of them can be typed today.

\`\`\`
ovl_open ─> Positioned ─d3_begin─> Open ─ovl_seal / bk_state_commit─> Sealed(x) ─d3_keep─> Kept ─d3_commit_to─> Committed
                │                   │  └─bk_state_abort─> Idle                     └──────────d3_commit_to────────────┘
                │                   └─ writes: d3_slot / bk_state_sstore / bk_state_set_account ─> version chain (machine 3)
                └─ ovl_drop: pop kept layers, d3s_drop ─> Idle
\`\`\`

### 1. Block phase (d3)

- **Encoding**:
  - d3_inblk (sd3:103), d3_ovopen (:106), d3_root_ok (:107) and d3_stg (:151);
  - d3_number and d3_first for stacked blocks;
  - per slot d3_oroot_ok[x], d3_onum and d3_ofirst, and the digest at d3_digp(x);
  - the kept layers d3_kept[] and d3_nk (sd3:146-152).
- **States**:
  - Idle;
  - Positioned (ovopen = 1);
  - Open (inblk = 1; stacked blocks reuse the slot, sd3:1677-1683);
  - Sealed(x);
  - Kept (in d3_kept);
  - Committed.
- **Transitions** (all L):
  - ovl_open (sd3:1992) aborts any open block, then calls v3t_position.
  - bk_state_begin_block (sd3:1620) calls d3_begin (sd3:1636). It checks the parent root (d3_root_is), then runs d3x_pre, d3sh_begin and d3pf_block, in that order.
  - bk_state_abort (sd3:1695) ends an Open block.
  - ovl_seal (sd3:2010) and bk_state_commit (sd3:1954) both reach d3_seal_open (sd3:1716).
  - d3_seal_open calls d3_keep (sd3:1739) when the root is ok. d3_keep keeps x when its parent is the last kept layer, it has no wipes and d3_stg = 1, or else through d3s_keep (r3:1271) when r3 is up.
  - ovl_drop (sd3:2031) runs d3_kpop_to and d3s_drop. ovl_home is at sd3:2076.
- **Invariants**:
  - Every write clears d3_root_ok and d3_stg (d3_wrote, sd3:883). That is a convention, not tied to the slot.
  - The kept layers are a prefix of one path, checked by hand in d3_keep and nowhere else.
  - d3_owner (exit 93) compares pids.
- **Typing**:
  - The session would be Blk: -> BPos by ovl_open; BPos -> BOpen by d3_begin; BOpen -> by bk_state_abort; BOpen -> BSealed by ovl_seal; BSealed -> by d3_commit_to.
  - The callers of the bk_state_* interface (import, propose, pipe) hold no token today, so this needs a token-carrying interface. Until then the flags stay, with runtime checks.
  - "No write since the root" (d3_root_ok, d3_stg) is a flow property that sessions can't express. It stays a runtime check.

### 2. Overlay slot (v3t)

- **Encoding**: v3t_ov_st[x] is 0 free, 1 open or 2 sealed. With it go v3t_open = x, v3t_on[x] (on the path), v3t_tip and v3t_ov_par[x] (V3T_NONE marks a child of the head) (v3:218-228).
- **Transitions** (all L, the table owner):

| transition | function | notes |
|---|---|---|
| Free -> Open | v3t_begin (v3:2353) | halts 95 when a slot is already open; V3T_NONE when the table is full; resets the version lists and v3t_jn |
| Open -> Sealed | v3t_seal (v3:2378) | sets the tip to x and jn to 0 |
| Open -> Free | v3t_abort (v3:2435) | through v3t_free_slot (v3:2423) |
| Sealed subtree -> Free | v3t_drop (v3:2461) | repositions to the parent when the tip is inside the subtree |
| Sealed, child of head, on path -> Free (committed) | v3t_commit1 (v3:2493) | |
| path move | v3t_position (v3:2326) | halts when a slot is open, or when a slot on the path is not sealed |
| veil | v3t_veil (v3:2294) | clears v3t_on[open] |

- **Invariants**:
  - At most one slot is open (a halt).
  - v3t_commit1 needs a sealed slot whose parent is NONE, no open slot, and on[x] = 1. Otherwise it returns 1, and d3s_commit10 turns that into d3_die(95) (sd3:1849).
  - **Unchecked:** v3t_veil's rule that "nothing may write while hidden".
  - v3t_begin, v3t_seal and v3t_position take no V3Own; only a comment justifies that (v3:139).
- **Typing**:
  - A peek-and-step session in the VtSlot and DwPeer style, with parks v3t_ov_st.
    - Peeks: -> OvOpen by v3t_open_of; -> OvSealed by v3t_sealed_of.
    - Steps: OvOpen -> OvSealed by v3t_seal; OvOpen -> by v3t_abort; OvSealed -> by v3t_commit1 and by v3t_drop.
  - The writes become uses of OvOpen (machine 3).
  - "Child of head" and "on path" are walks over par[], so they stay runtime checks plus v3_rt_dst.

### 3. Version chain

- **Encoding**:
  - The entry's word 8 is the head of its chain, newest first.
  - A version holds the next version in the entry (word 0), the entry (8), the owning slot (16), the next version in the slot's list (24), the write position (32), the wipe (40, accounts only) and its values (48 on) (v3:2034-2180).
  - Each slot keeps lists v3t_ov_ah/sh[x] with counts v3t_ov_na/ns/nw[x].
- **States of one (key, block) version**: Absent, Created, Overwritten, Sealed (its slot is sealed), then either Collapsed (into the entry's committed value, then freed) or Freed (by a drop or an undo).
- **Transitions** (all L):
  - v3t_aown (v3:2054) and v3t_sown (v3:2104) make a version when the head's slot is not the open one (journal kinds 3 and 4). Otherwise they journal the old value (kinds 1 and 2).
  - v3t_aput (v3:2137), v3t_sput (v3:2174) and v3t_akill (v3:2153) write fields and bump v3t_wp. A wipe also bumps v3t_nwipe and ov_nw.
  - v3t_collapse_a (v3:2544) and v3t_collapse_s (v3:2578) fold versions into the entry at commit. The slot collapse frees each version as it walks (TL_D3_CFUSE).
  - v3t_avis and v3t_svis (v3:1820) answer with the newest version on the path.
- **Callers**:
  - bk_state_sstore (sd3:1243) runs d3_need_block, then d3_slot_hinted (sd3:819). That calls d3_slot (sd3:836), which fills a miss under v3t_own(Slot).
  - It then skips the write when the value is unchanged and the account exists. Otherwise it calls d3_wrote (sd3:883), d3_touch (sd3:938) and d3s_sput (r3:684).
  - bk_state_set_account (sd3:1228) runs d3_acct, then d3s_aput (r3:675).
  - The d3s_* writers first run d3s_own (r3:668; exit 93), then v3t_own (exit 92 in a forked process), then d3s_live (r3:645), which streams the write to r3 or syncs r3.
- **Invariants**:
  - A write needs an open slot: d3_need_block answers Unavailable (sd3:931), and v3t_aown and v3t_sown halt 95.
  - One writer: V3Own is a unit until a fork (v3:147, tl0c 118), and the MADV_WIPEONFORK handle checks it at run time.
  - A version made in this block is its chain's head. v3t_undo_av and v3t_undo_sv halt otherwise.
  - A slot write after a wipe in the same block survives (write position > wipe position, v3:2601).
  - Canaries 1 and 2 (v3:240, :1925, :2202) and v3_rt_dst cover these.
- **Phase 2**: under phase 2 (state_iface.md 7), L stops making a version per write. Its writes go to xe's arena and write set (machine 7), and finalize makes one version per key per block from the coalesced range.
  - What then stays on L is machine 7's block-level machine.
  - TL_XE_D3P2 and xw_coalesce don't exist at 3c2d60a. The version-chain lane is landing them in src-tl/xe/xe_gw_d3.tl and in the d3_xe_on() branches of d3_slot, bk_state_sstore and bk_state_set_account.
- **Typing**: making v3t_aown and v3t_sown uses of OvOpen turns "a write without an open block" from a halt into a compile error. The chain's order and the wipe position stay under DST. Type this only after machine 7's split is agreed with the version-chain lane, which owns those branches.

### 4. Open-block journal

- **Encoding**: v3t_jn counts 144-byte records v3t_j(i) of kinds 1-4 (v3:2036-2052). V3T_JMAX is 8,388,608, and reaching it halts 95. A checkpoint is a plain u64 from v3t_checkpoint (v3:2183), reached through state_checkpoint (sd3:1347).
- **Transitions**:
  - v3t_jpush (v3:2042) records.
  - v3t_revert (v3:2266) undoes back to a checkpoint, through d3s_revert (r3:751), which first copies the keys out for r3.
  - v3t_begin, v3t_seal and v3t_abort reset jn to 0.
  - state_revert (sd3:1354) needs d3_inblk = 1.
- **Invariants**:
  - Undo is LIFO.
  - **Unchecked:** a checkpoint taken in an earlier block that is ≤ the current jn is accepted silently, because a checkpoint carries no block epoch.
- **Typing**:
  - Jcp: -> Cp by v3t_checkpoint; Cp -> by v3t_revert; Cp -> by a keep, borrowing OvOpen.
  - handler.tl's TxJournal (handler.tl:3281) already types the transaction side. Either its tokens carry the disk3 checkpoint, or the checkpoint gains a block-epoch tag that is checked at run time. The runtime tag is cheap and lands first.

### 5. Finalize and commit sequence, idle sequence

**Finalize.** d3_commit_to0 (sd3:1874) walks the slots up to x, oldest first. It returns 1 when x is not sealed, and **both callers ignore that return**. For each slot it calls d3_commit1 (sd3:1782), which runs these steps on L:

1. d3c_commit and d3w_commit kill the build child and the verifier workers that are off the path (machines 27-28).
2. v3t_position(x).
3. d3p_take(1), when the pipeline deferred x (machine 26).
4. One of two branches:
   - when x is the bottom kept layer: v3t_store_ahead, then d3x_publish(q, epoch+1) when the stager is on, or else d3s_bk_kept and v2_finalize_kept; then the kept layers shift down;
   - otherwise: d3_kpop_to(0), then d3s_fin when r3 is up, or else d3_stage_path and v2_finalize.
5. d3x_sync, when x has wipes.
6. The code cache's committed bits.
7. d3h_commit(x) (hot:1015): wipes of the precompile turn the nonce tables off, and d3h_track follows the advance (machine 21).
8. d3s_commit1 (r3:839), which runs v3t_commit1. That function's own order (v3:2501-2540) is:
   1. nst = epoch+1;
   2. free the forks;
   3. collapse the accounts, then the slots;
   4. free x;
   5. reparent its children;
   6. epoch = nst;
   7. v3t_store_set;
   8. header word 24 (wep) is written **before** header word 0 (epoch).
9. d3p_committed.

After the loop it runs v3t_position(NONE), d3_root_at_tip and d3_idle.

**Idle.** d3_idle (sd3:1904) runs in this order:

1. d3x_tick;
2. v3t_ahead;
3. d3_evict_idle (sd3:1919): d3h_sync, then the eviction, then d3h_after_evict;
4. d3hf_step, the nonce feeder's adopt, which must come after the eviction;
5. d3s_warm_poll;
6. d3c_fold.

- **Invariants**: readers rely on wep being written before epoch, which DST checks. The order of the other steps is a convention, checked only by canaries (tests/d3_canary).
- **Modes**: TL_D3_STX, TL_D3_R3*, TL_PIPE, TL_D3H_FEED, TL_D3HF_KEEP, TL_D3H_WAIT, TL_D3_CFUSE.
- **Typed** (state_disk3.tl, with steps in state_disk3_hot.tl and state_disk3_r3.tl):
  - session D3Fin: -> FinPos by d3_fin_pos (steps 1-3: off-path children killed, v3t_position, the deferred root taken); FinPos -> FinStaged by d3_fin_stage (steps 4-6: the bottom kept layer published or the path staged, the wipes' d3x_sync, the code bits); FinStaged -> FinHot by d3h_commit (step 7); FinHot -> by d3s_commit1 (step 8, v3t_commit1). d3_commit1 runs the four in order and then d3p_committed.
  - session D3Idle: -> IdEvicted by d3_evict_idle; IdEvicted -> by d3hf_step, so the nonce feeder's adopt can't run before the eviction.
  - A step skipped (112), repeated (123) or dropped (124) doesn't compile; checked by skipping d3h_commit (112). The two results are checked non-zero (127), and those branches are never taken.
  - Still open: d3_commit_to0's ignored return (section 8), and v3t_commit1's own internal order (wep before epoch), which stays under DST.
  - Not byte-identical: the stages are now functions of their own. Roots and receipts are unchanged.

## 2. The xe seam

### 6. xe pending block and close

- **Encoding**:
  - d3e_st[x] is 0 free or 1 pending, with d3e_par and the free stack d3e_fs/d3e_fsn.
  - d3e_lok is 1 from d3_xe_close (xe:947) until d3_block_ws (xe:1114) uses it.
  - The stream to r3 is d3e_r3part, d3e_r3hw, d3e_r3x and d3e_r3pos (xe:103-106).
  - The root ring is d3e_rbn[bn % 1024] = bn+1.
- **Transitions** (all L, guarded by d3e_owner):
  - d3_r3_range (xe:649) streams part of the range. It checks that the offset equals r3hw (xe:657).
  - xc_block (xe:691) streams the rest. xc_undo (xe:760) takes it back.
  - d3_xe_close (xe:940) closes. d3_xe_root (xe:978) gives the root.
  - d3_block_ws (xe:1076) moves Free -> Pending. It needs lok = 1, a known parent, and a digest that isn't already pending.
  - d3_xe_drop (xe:1172) drops a pending block.
  - d3_commit (xe:1225) moves Pending (child of head) -> Free. It runs, in order:
    1. d3e_wipes;
    2. v3t_store_ahead;
    3. d3x_build_xe and d3x_publish;
    4. v3t_xe_commit (v3:3593);
    5. drop the blocks that aren't descendants;
    6. reparent;
    7. d3x_sync, when the block had wipes.
- **Invariants**: d3e_bad exits 77 with a site number. DST in tests/refck_d3xe and tests/d3xe_seam.
- **Typing**:
  - **Typed** (session XeClose in state_disk3_xe.tl, replacing d3e_lok): d3_xe_close makes XcClosed and d3_xe_root takes it and parks it in d3e_tok[1]. The parked XcRooted is ended by d3_block_ws (registered), by xc_undo of a range no pending block holds (a rejected block), or by the next d3_xe_root (a newer close supersedes one that only read r3's root, as the refinement checker's forced closes do).
  - A close never rooted, or rooted twice, no longer compiles (124, 123). A store into d3e_tok outside the session is 122. A d3_block_ws with nothing parked still exits 77 (site 9) at run time, since its callers hold no token.
  - Behavior change on one path only: xc_undo of a rejected block now ends its close, so a d3_block_ws after it without a fresh close exits 77. Before, d3e_lok stayed 1 and the block was registered with the rejected block's close. Production code doesn't call these functions yet. The seam tests (tests/node/state_disk3/xe.sh, refck_d3xe and its bugrev cases) give the same results.
  - The pending table becomes a peek-and-step session with parks d3e_st.

### 7. Block write range (xe's write set, phase 2)

- **Today**:
  - session XwBlock (xst:849-855) types only the open range: -> XwOpen by xw_begin; uses xw_put, xw_put_kk and xw_take; XwOpen -> by xw_end. Its token is n+1, and 0 when the ring is full.
  - Closed -> Released runs through xs_set_committed (xst:429) and xw_release(o, i) (xst:953). Both take plain indices.
  - Outside tests, **nothing calls xw_release or xs_set_committed**.
- **States under phase 2**, named as the version-chain lane will use them:
  1. **Open**: entries are put in program order.
  2. **Closed**: the range is closed (xw_end).
  3. **Coalesced**: one entry per key per block (xw_coalesce).
  4. **Staged**: streamed to R and staged by S.
  5. **Released**: S's watermark passed the block.
- **Owners** (state_iface.md 7.1): L for Open and Closed. The finalize stage, off L, coalesces (xw_coalesce, IFACE), streams to R (xc_block) and registers (d3_block_ws, W8). S stages from the range (W1b). Released comes once finalize has acknowledged both r3's close and the stager's done for the block (xs_set_committed, xw_release, xk_reclaim; W8). Until TL_XE_D3P2=1 is the default, phase 1 (bk_state on L, machine 3) stays the live path.
- **Typing**:
  - Extend XwBlock: xw_end returns XwClosed, then XwClosed -> XwCoalesced by xw_coalesce, XwCoalesced -> XwReg by d3_block_ws, XwReg -> XwStaged by d3_commit, and XwStaged -> by xw_release.
  - Blocks that wait across turns are parked in a per-pending-block array next to d3e_st.
  - Release after the watermark is a cross-process fact (the stager's DBLK), so it stays a runtime check.
  - The version-chain lane owns these files. It types them, and this page names the states.

### 8. xe-owned entry mark

- **Encoding**: V3T_XO (bit 16) in an entry's word 0, counted by v3t_n_xo (v3:105).
- **States**: Resident, XeOwned, Released.
- **Transitions** (L):
  - v3t_xo_set (v3:3506), reached through d3e_hold and xc_fill, marks an entry.
  - v3t_xo_rel_a and v3t_xo_rel_s (v3:3541), reached through d3_release* (xe:452, :468), clear the mark. They return 1 when the entry wasn't marked.
- **Invariants**:
  - Eviction never drops a marked entry, and readers treat a marked entry as stale (canaries 11-13).
  - **Comment only (xe:20):** a release comes after the key's last write is finalized.
- **Typing**: the marks live in a slab, and tl parks tokens only in u64 array globals. This stays a runtime mark with DST, plus a runtime check that the release epoch is at least the epoch of the key's last write.

### 9. xe pending-digest index

- **Encoding**: d3e_st[x] and the free stack, with d3d_in[x] placed in a cell or the stash (dix).
- **Transitions** (L):
  - d3d_put (dix:142), from d3_block_ws (xe:1099), returns 1 or 2 when it refuses.
  - d3d_del (dix:211), from d3e_free (xe:1043), exits 77 when x is in neither the table nor the stash.
- **Invariants**: d3e_st and d3d_in agree, checked by d3e_bad (sites 9, 11 and 15) and tests/d3e_dix.
- **Typing**: a peek session: -> XpFree by a free peek; XpFree -> by the put; -> XpPend by a pending peek; XpPend -> by d3e_free; parks d3e_st. It shares the table with machine 6, so both land in one commit.

## 2a. Stage handoffs: L, the finalize stage, the stager and r3

This is the graph the commit split (state_iface.md 7.1) moves through, per block N. Today every step runs on L, so the order is just the order of the code. Once the finalize stage F (xe's XSG stage process, docs/STATE_MACHINES.md "XSG stage slots") takes its share, each arrow that crosses owners becomes a published word. The names below are the ones the lanes use: the finalize phases (COMMIT posted, Closed, Published, Durable, Released) and the write range's states (machine 7). The XSG slot states (POSTED, CLOSED, SEALED, DROPPED) carry the L -> F edges.

\`\`\`
 L                         F (finalize stage)                    R (r3)            S (stager)
 Open (xw_begin)
   │ xw_put ... in program order
 Closed (xw_end, d3_xe_close) ──XSG POSTED/CLOSED(N)──> Coalesced (xw_coalesce)
                                                           │ xc_block / d3_r3_range
                                                         Streamed ─────────────────> close(bn)
                                                           │                            │
 Registered (d3_block_ws) <───────── root ring d3e_xa ──────────────────────┘ RootClosed
 consensus finalizes N
 COMMIT(N) posted ─────────XSG SEALED + commit word───> Published (d3x_build_xe, d3x_publish
   (d3_commit bookkeeping,                                │  under D3XPub; D3X_PUT, bell)
    v3t_xe_commit, wipes)                                 └──────────────────────────────────────> Taken (D3X_TAKEN)
                                                                                                 Durable (D3X_DBLK >= N)
                                                         Acked (r3 close done and DBLK >= N) <────┘
 Released (xs_set_committed, xw_release, xk_reclaim, d3_release up to the watermark) <── Acked
 fork switch before COMMIT(N): xc_undo, d3_xe_drop ──XSG DROPPED(N)──> F never publishes N
\`\`\`

### 33. Block handoff (per block, across L, F, R and S)

| edge | from -> to | owner | published by | rule |
|---|---|---|---|---|
| H1 | Closed -> Coalesced | L -> F | XSG POSTED, then CLOSED, for epoch N (xsg_post, xsg_close) | the range [xw_begin, xw_end) is immutable from CLOSED on: L writes no entry of N after it |
| H2 | Coalesced -> Streamed | F -> R | r3's input ring (d3_r3_range's offset equals d3e_r3hw, xe:657) | one producer per close: R3Prod moves from L to F with the stream, and the expiring-nonce slices that L streams early (xr3_part) go through F or stop at CLOSED |
| H3 | Streamed -> RootClosed | R -> F, L | the roots ring d3e_xa, mapped before the forks | L reads N's root only after R writes it; the seal waits on that (pipe.tl's deferred root) |
| H4 | RootClosed -> Registered | R -> L | d3_block_ws on L: d3e_st[x] and d3d_in | **rule (settled 2026-11-30):** d3e_st keeps one writer, L. L registers N once it sees N's root in the roots ring. d3_commit and d3_xe_drop stay on L too. F only reads the pending table and publishes |
| H5 | COMMIT(N) posted | L -> F | a commit word, N in chain order (XSG has no COMMIT phase on main) | N commits only after N-1 commits, and only when N is Registered and not Dropped |
| H6 | Published | F -> S | D3X_PUT, then the bell (machine 34) | publishing needs D3XPub claimed by F (machine 32); FIFO by q (stx:1237's exit 95) |
| H7 | Taken, Durable | S -> F | D3X_TAKEN; D3X_DBLK >= N (stx:2055) | DBLK only moves forward |
| H8 | Acked -> Released | F -> L | an ack word, "released through N" | release only after r3's close for N and DBLK >= N. d3_release only for keys whose last write is at or below the watermark (machine 8) |
| H9 | Dropped | L -> F | XSG DROPPED (xsg_drop) | only before H5: a COMMITted block is never dropped. F checks the drop range before H6 |

- **Typing**:
  - L's side of H1, H5, H9 is the XsgSlot session proposed in docs/STATE_MACHINES.md, extended with a commit step: XsgSealed -> XsgCommitted by the commit post.
  - F's side is XsgTake, with the phases in order as linear steps on its stack: Coalesced -> Streamed -> Registered -> Published -> Acked. They run in one F function per block, so they type as stack flow.
  - The words between processes (H2, H3, H6, H7, H8) stay DST: tests/mc_d3x for H6 and H7, tests/mc_xstage for H1, H5 and H9, and a new model of the ack word for H8.
- **The finalize stage's contract** (W12, 3ae73a2f): F calls d3x_pub_claim() once. After COMMIT(E) and r3's CLOSED it calls d3_fin_publish(d3x_pub(site)), which is the Published step (H6). It returns the count published, or D3E_NONE on a roots-ring overrun, which must stop the node. F calls d3x_reclaim between epochs. The record counts are the shared d3e_cq words: @0 written, @8 published. Until a stage claims the publisher role, L publishes inline.
- **What ADMIT can name from this**: the finalize stage owns Coalesced, Streamed, Published and Acked. L owns Open, Closed, Registered, COMMIT, Released and the drop.

### 34. Stager bell (D3X_BELL)

- **Encoding**: control-page offset 376 (stx:127, from #900), a counter. S's loop reads it before the words it rings for, then waits on it with a 100 ms futex timeout (d3x_child, stx:2520-2531). The futex compares the word's low 32 bits.
- **Writers today**, each a read, add one and write (d3x_cw(D3X_BELL, wadd(d3x_cr(D3X_BELL), 1))):
  - d3x_publish (stx:1248), the publisher: L today.
  - d3x_r3_request (stx:1726), r3's restart request, from d3s_xrestart (r3:1017): L.
- **After the split**, d3x_publish runs on F while d3x_r3_request stays on L. That makes two writers. A lost bump delays S's wake by up to 100 ms and loses nothing else, because S rereads D3X_PUT and D3X_R3REQ on every pass.
- **Rule (settled 2026-11-30): one writer per 16-bit half, one futex word.** No new trusted primitive. The bell becomes two 16-bit counters inside its low 32 bits: bytes 0-1 for L (r3 requests), bytes 2-3 for the publisher role (the D3XPub holder). Each writer bumps only its own half with pf_w16. S's futex still waits on the one 32-bit word, and either change wakes it. tl has no atomic add (its @atomic covers loads and stores), so this beats a lock-prefixed add, which would need a trusted primitive. A wrap needs 65,536 bumps by one writer between S's read and its wait, which can't happen within one pass.
- **Owner after the split**: F holds the publisher half once it claims D3XPub. L holds the r3-restart half as long as r3 restarts run on L. If the r3 stream (H2) moves to F with its restarts, both halves are F's and the bell has one writer again.
- **Typing**: the publisher half is written only through a function that takes D3XPub (a use), so a bump by a process that doesn't hold the role stops compiling. Who writes the other half is a runtime fact (pid), checked by a DST case: two writers bump while S sleeps, and S must wake within one pass.

## 2b. The merger

Under the stager (TL_D3_STX=1) S owns the merger: it runs v2m_after after each finalization, and d3x_adopt_pre before an entry. Without the stager, L does. The merge path's redesign (separate placement for churny tries, rarer merges for hot owners, page join, batched io_uring merge reads, chunk-only adoption) changes all three machines below. The store lane leads it, and these are typed only after their file split is agreed with it. Lines are at main 581d02a.

### 35. Merge schedule and job

- **Encoding**: v2m_busy (1 while a job is parked), v2m_job[1] (the parked MjLive), v2m_pid, v2m_kfork (layers taken at the fork), v2m_gfork (v2_gen at the fork), v2m_rst, v2g_jx (given finalizations) and v2m_stalls.
- **States**: Idle; Forked (busy = 1, the job running); Exited (v2m_exited saw it end); Adopted, which goes back to Idle; Killed; In-line (no fork possible: v2wd_can_fork() == 0).
- **Transitions** (S under the stager, else L):
  - v2m_after (v2_merge.tl:709), after each finalize, is the schedule. It starts a job when the finalized layers reach K (v2w_kk, default 32), their bytes exceed half the budget (v2w_bud, default 2 GiB), or the WAL's live bytes exceed a quarter of the ring. It stalls, waiting for the job with v2m_poll(1), once the layers reach 4K, their bytes the whole budget, or the live bytes half the ring.
  - v2m_start (:638) waits for root-ahead rounds (v2r_ah_wait), records kfork and gfork, then forks (v2m_fork, :546, @after(v2r_ah_wait)) and parks.
  - v2m_poll (:668) unparks, reaps, adopts (machine 37), or halts with the child's status.
  - v2m_stop (:696) kills the job at close.
  - In-line, v2m_merge (:171) runs the Merge session in the calling process. It merges only when no kept layer sits above the finalized ones (it would undo theirs).
  - The stager adds d3x_adopt_pre (stx:1590) and d3x_mwait (stx:1610). Before an r3 restart, d3x_merge_now and d3x_merge_fork (stx:1806-1811, both @after(d3x_mwait)) merge every remaining layer.
- **Typed today**: the job is session V2MJob (parks v2m_job, drain v2m_abort, outlives). The merge itself is session Merge: Planned -> Written -> Synced -> Flipped -> done, so a flip before the sync doesn't compile.
- **Implicit**: v2m_busy duplicates the parked token, as d3c_armed does for D3cKid. At most one job at a time (two would take the same free pages and flip the same superblock) holds only because of busy and the @after on d3x_mwait.
- **Modes**: TL_D3_MERGE_K (K, tests), the WAL budget and ring sizes.
- **Typing**: busy becomes a peek of the parked token. A "start only while nothing is parked" rule needs the job's parks table to say it is empty, which sessions can't express. That is a tl0 machine place (Idle, Forked) beside the token, or a runtime check.

### 36. Page lifecycle

- **Encoding**: the free list v2_pl(0, i) with v2_nfl; the page count v2_np (the file grows at the end); the pages the open commit stops naming, v2_pl(1, i) with v2_npf; the adopted superblock's page set v2_pset (a bit per page); the retired table v2m_rt (page | generation << 32) with v2m_nrt; and v2m_b, adoption's byte map (1 free, 2 kept retired, 3 released).
- **States**: Free; Allocated (v2_palloc, v2.tl:753: from the free list, else the file grows); Written (copy-on-write by the merge child: pages, TT pages, index chunks, the meta chain); Named (in the durable superblock's set); Unnamed-later (v2_pfree_later: the open commit stops naming it); Retired(g) (no longer named, but a reader may hold generation g); then Free again.
- **Transitions**:
  - Allocated and Written run in the merge child (machine 35), or in-line.
  - Named happens at the flip (Merge's v2m_flip), when the superblock becomes durable.
  - At adoption, v2m_free (v2_merge.tl:791) walks every page. A page neither named nor free goes to Free when its tag is below emin (v2e_min, the oldest generation a pinned reader holds, machine 13). Otherwise it is Retired with the fork's generation.
- **Invariants**:
  - A page a durable superblock names is never allocated. The free list is rebuilt only at adoption, from the adopted set.
  - A page is never freed while a reader pins a generation that names it (tag < emin).
  - The two merges that can't run side by side (machine 35) are what keep the free list single-owner.
  - Checks: v2_halt on table overflow, v2_corrupt on a bad set, canary v2w_canary = 5 (frees retired pages at once: must be caught), and DST in store/drivers/v2_dst.tl.
- **Not on main**: page split and page join. Tries are promoted, deepened or dropped when each block is applied (v2_wal.tl v2b_apply), and the merge writes whole pages copy-on-write. Under the redesign, a join takes two Named pages to one new Written page, and the old pair is Unnamed-later at the flip, so they follow the same Retired(g) -> Free rule. A split is the reverse. Separate placement for churny tries adds a second free list (or region), which needs its own Free state and the same emin rule.
- **Typing**: per-page state is a byte map over millions of pages, so it stays runtime with DST. The typed parts are the order (allocate only inside Merge's Planned/Written; free only in adoption, after the reap) as uses of Merge's tokens and @after(v2m_reap) (already on v2m_adopt).

### 37. Adoption

- **Encoding**: v2_gen (the adopted generation), the epoch table's adoption counter (v2e_tab word 0), v2m_adopts and v2g_xb (the given finalizations' summaries, with magic and generation).
- **States**: Running (the job in flight); Reaped; Parsed (the superblock read, its meta chain loaded and parsed, v2m_parse :857); Freed (v2m_free); Adopted (v2_gen = g; the merged layers dropped, v2l_drop(v2m_kfork); the view published, v2l_publish; the adoption counter bumped); Imported (with given finalizations: v2g_adopt, :1350, @after(v2m_adopt)).
- **Transitions**: v2m_poll -> v2m_reap -> v2m_adopt (:1037, @after(v2m_reap)) -> v2g_adopt. Run by S under the stager, else L.
- **Invariants**:
  - The superblock's generation and WAL id must be the expected ones, otherwise v2_corrupt.
  - The adoption counter is bumped after v2l_publish. Readers see a new adoption only once the view is published (machines 14, 16).
  - Only the kfork layers merged at the fork are dropped. Layers finalized while the job ran stay.
  - Readers' indexes reload on their next advance (machine 15). v2_load_index's full reload is what chunk-only adoption replaces: a reader takes only the chunks the meta chain changed.
- **Typing**: an Adopt session on the stack: -> Reaped by v2m_reap; Reaped -> Parsed by the parse; Parsed -> Freed by v2m_free; Freed -> by the publish. The @after chain already orders it. Making it tokens gives "free only after the parse" too. Chunk-only adoption adds a per-chunk generation, which is a value state (DST).

## 3. The stager

### 10. Stager ring entry

There is no staging-page object. Staging is the stager's shared ring: entries indexed by q (this machine), over byte
pages (machine 11).

| state | encoding |
|---|---|
| Free | q >= d3x_alloc; the slot is reused as q % D3X_RN (stx:338-344) |
| Built | d3x_put <= q < d3x_alloc; er(q, 0..2) hold the start, bytes and block; the epoch (header @8, er(q,3)) is still 0; a kept slot x has d3x_kq[x] = q; xe entries carry D3X_FXE (header @48) |
| Published | q < d3x_put; the control word D3X_PUT; the epoch is written |
| Applying | S's d3x_q = q; D3X_STARTED = ep before v2_finalize_given (stx:2028) |
| Taken | q < D3X_TAKEN; D3X_DONE = ep (stx:2043), D3X_TAKEN = q+1 (stx:2511) |
| Dead | below d3x_tail() (stx:807) |
| Cut | built entries from q on are dropped: d3x_alloc = q, d3x_head = er(q,0) (stx:1250-1267) |

- **Transitions**:
  - Free -> Built:
    - d3x_build and d3x_build0 (stx:1072, :1079), from d3s_keep (r3:1313), for kept layers. Owner: L.
    - d3x_build_xe (stx:1185), from xe:1244. Owner: L.
  - Built -> Published:
    - d3x_publish (stx:1232) at commit, through d3_commit1 (sd3:1806). Owner: L.
    - d3s_fin builds and publishes at once (r3:1393-1394), and so does the xe commit (xe:1245). Owner: L.
  - Built -> Cut: d3x_cut(d3x_kq[kx]), from d3_kpop_to (sd3:892-899). Owner: L.
  - Published -> Applying -> Taken: d3x_child's loop (stx:2477-2515) runs d3x_apply (stx:1961). Owner: S.
  - L waits for Taken in d3x_wait1 (stx:610), d3x_drain (:622) and d3x_sync (:728).
- **Invariants**:
  - Publish order: q == d3x_put and q < d3x_alloc, else exit 95 (stx:1233).
  - Kept slots commit in chain order. That is a convention.
  - At most D3X_RN - 1 entries are outstanding. The build spins, or exits 95 when nothing is publishable (stx:1083-1092, :1189-1196).
  - Byte room: d3x_room (stx:818).
  - A cut touches only unpublished entries. Otherwise it returns 0 silently (stx:1251).
  - The cut point (D3X_CUTLO and d3w_cut) is published before the head moves back (stx:1258-1263).
  - S's parse checks call d3x_fail(95) (stx:1974-2009). d3x_check (stx:597) exits 76 when S dies.
  - tests/mc_d3x models publish, drain, the stager and restart.
- **Modes**: TL_D3_STX (d3x_on is 1 in L and 2 in S), TL_D3X_SLOW, TL_D3X_LOG and TL_D3X_SETTLE.
- **Typing**:
  - D3xEnt: -> Built by d3x_build; Built -> Pub by d3x_publish; Built -> by d3x_cut; parks d3x_kq.
  - Pub -> Taken happens in another process and stays a counter.
  - FIFO publish order and cut-from-the-top stay under mc_d3x. tl gap: a session can't say "the oldest Built publishes first", or "a cut ends every token at or above q".

### 11. Stager ring bytes

- **Encoding**: in byte positions over D3X_PG = 4096:
  - Absent or Punched: below d3x_pz, or beyond d3x_pa;
  - Present: below d3x_pa;
  - Written: below d3x_head. D3X_HMAX is the write end's high-water mark;
  - Live: at or after d3x_tail(d3x_head);
  - Dead: below the tail.
- **Transitions**:
  - d3x_open (stx:2528) populates the ring before any fork. Owner: L.
  - d3x_reclaim0 (stx:457-488) populates ahead, from d3x_tick (stx:739) and d3_idle. Owner: L.
  - d3x_app, d3x_app_op and d3x_rsv (stx:839-884) write. The write end is published first (d3x_pub_end, stx:310). Owner: L.
  - Written -> Dead when D3X_TAKEN advances. Owner: S.
  - d3x_span(lo, hi, 1) (stx:497-498) punches. Owner: L.
- **Invariants**:
  - HMAX never decreases. d3x_cw exits 95 otherwise (stx:289-301).
  - No punch while a build child is armed. This is checked with the boolean d3c_armed (stx:489), not the D3cArmed token, so the two can disagree.
  - Nothing at or above the oldest untaken entry is punched. The canary d3t_x_hi punches up to the head on purpose.
- **Modes**: TL_D3X_RING (resident by default: d3x_res = 1 and reclaim does nothing) and TL_D3X_PUNCH.
- **Typing**:
  - These are watermarks: tail ≤ head, pz ≤ tail, HMAX monotonic. They get runtime asserts and DST. tl gap: it has no monotonic integer type.
  - The one typed change: d3x_reclaim0 observes the parked D3cKid token instead of the boolean.

### 12. Kept-entry copy validity

- **States**:
  - Armed: D3X_CUTLO = u64::MAX, set by d3x_kid_arm (stx:1290), called at kid:455.
  - Cut-since-arm: D3X_CUTLO < the position.
  - Lapped: D3X_HMAX > smin + ringb.
- **Transitions**:
  - K copies the entries that d3x_kentry names (kid:460). W does the same (par:449).
  - d3c_ring_check and d3x_ring_ok (kid:678-694, stx:1317) then exit 81 when the copy may be torn.
- **Invariants**: the arm comes before any d3x_kentry read. That is ordering only. Checked by exit 81, mc_d3w and the canary d3t_c_ring.
- **Typing**: d3x_kid_arm and d3x_kentry take the D3cArmed token. ring_ok is a race check and stays runtime.

## 4. Views and readers

\`\`\`
parent:  v2e_reserve ─> Reserved ──fork──> child: v2e_hold / sd2r_start ─> Held ⇄ Advanced (v2e_advance_lim / sd2r_advance)
parent:  reap ─> v2e_release ─> Free           L under S: d3x_drain ─> d3x_advance (sd2r_advance, v3t_evict_lim = DONE+1)
\`\`\`

### 13. Reader slot (shared epoch table)

- **Encoding**: v2e_tab in shared memory (V2E_TB). Slot i, at 64+16i, holds its epoch (gen+1, 0 for none) and its state (1 = reserved). Its layer pin, at v2l control 1024+16i, is (id+1, pid).
- **States**: Free; Reserved (full); Reserved, generation only; Reserved, unpinned; Held; Advanced.
- **Transitions**:
  - v2e_reserve (merge:319): Free -> Reserved. The parent runs it before the fork. It returns 0 when all 64 slots are taken.
  - v2e_reserve_gen (merge:1665): -> Reserved, generation only. L or S run it, for R.
  - v2e_hold (merge:353), sd2r_start (d2rd:69) and v3p_hold: Reserved -> Held. The child runs them. v2e_take (merge:337) does the same but returns Pinned.
  - v2e_advance_lim (merge:400) and v2e_advance_gen (:453): Held -> Advanced. The reader runs them.
  - d3c_unpin_slot (kid:557): -> Reserved, unpinned. Run by L in d3c_open, d3c_release, d3c_unarm and d3w_reserve, and by W in d3w_unpin (par:819).
  - v2e_release (merge:375): -> Free, run by the parent after the reap.

| slot | reserved | released |
|---|---|---|
| d3_rslot (M) | sd3:2348 | never: it lives as long as the process |
| d3x_slot (L as a reader) | stx:2546 | only when the fork fails (stx:2622) |
| d3c_slot | kid:267 | released and reserved again in d3c_arm (kid:484-485) |
| d3w_slot[k] | par:347 | released and reserved again in d3w_arm1 (par:640-641) |
| v3p_slot[w] | r3:254, stx:1901 under S | d3s_stop (r3:350) when d3x_on != 1; d3x_r3_fork (stx:1876-1884) |
| d3h_slot | hot:401 | hot:404 and :421 on failure; :433 in d3h_adopt |
| d3_xe_reserve (xe:535) | xe:535 | **only tests/d3xe_seam releases it; production code never does** |

- **Invariants**:
  - One writer per word, handed over at the fork (merge:233-236). Unchecked.
  - v2e_hold checks only that the epoch is nonzero. It doesn't check state == 1, the pid, or a second hold.
  - v2e_min (merge:503) skips dead pids. v2l_minpin (delta:252-262) clears their pins.
  - Pages are freed at the adopt, below v2e_min (merge:1052).
  - d3_rd (sd3:967) exits 92 in a forked process without a held slot.
  - DST in store/drivers/v2_dst.tl (:1439-1528). Canaries v2l_canary = 3, v3p_canary = 2 and v2e_canary = 1.
- **Typing**:
  - V2Slot: -> Rsv by v2e_reserve; Rsv -> by v2e_release, with a parks table for each consumer and outlives.
  - On the child's side: -> Held by v2e_hold; uses for the advance.
  - Tying the release to the reaped child's token (V2MJob style) types "release only after the reap".
  - Ownership by pid and the single hold are runtime asserts in v2e_hold: state == 1 and pin pid 0.
  - The unreleased d3_xe_reserve is a leak to fix before typing.

### 14. Reader-process mode (sd2r)

- **Encoding**: sd2r_on, sd2r_slot_id, sd2r_adopt, sd2r_sxt0, v2_bad, v2_soft and v2_rd_idx (d2rd:25-140; store/v2.tl:5337-5357).
- **States**: Owner (off), Current (sd2r_adopt == v2e_adoptions()), Behind, and Behind with a deferral running (sd2r_sxt0 != 0).
- **Transitions** (run by the reader):
  - sd2r_start (d2rd:65), from d3r_start (rd:442), d3h_child (hot:382), d3x_open (stx:2631, on L) and the disk2 paths.
  - sd2r_advance (d2rd:45) exits 98 when the advance fails.
  - sd2r_begin (d2rd:77) advances when sd2r_ready (:96) allows it. The deferral lasts up to SD2R_SXW = 250 ms.
  - sd2r_retry (d2rd:128) retries up to 8 times, then exits 98.
- **Invariants**:
  - "No reads before the start" is checked only by d3_rd.
  - "No roots, exports or merges after v2_rd_index_only" is a comment (v2.tl:5342).
  - sd2r_start has no guard of its own against a second start.
- **Typing**: RdView: -> Cur by sd2r_start, with the advance and the reads as uses. That makes the read-before-start bug a compile error. Behind and Current are a shared counter, so they stay runtime.

### 15. Reader index generation

- **Encoding**: v2e_rgen (V2_NONE when stale), v2_gen, and v2sx_in (the index is in a shared bank). With TL_V2_RDCH (v2.tl v2rc_*): v2rc_own (V2rcOwn: Kept, or Stale when the private index is not v2_gen's), v2rc_bk and v2rc_bkw (the bank installed and its state word then), v2rc_src (what v2rc_save found to keep from: 0 nothing, 1 the private index, 2 the bank).
- **States**: Loaded(g) in a private index; Loaded(g) in a bank; Stale. With TL_V2_RDCH a private Loaded(g) is kept from (its unchanged chunks reused by the next load), or not (v2rc_own Stale).
- **Transitions**:
  - v2_rd_load (v2.tl:6088-6130) saves the directory it leaves (v2rc_save, TL_V2_RDCH only), resets, then installs a bank (v2sx_install), or calls v2rc_index when v2_rd_idx = 1, or else v2rc_index and v2_load_tts. v2rc_index is v2_load_index (v2.tl:5091) with the switch off; on, it keeps the private chunks (or copies the old bank's) whose record is unchanged and reads the rest, and v2rc_after records what the next load may keep from.
  - A failure leaves the index Stale (merge:427).
  - d3r_start forces Stale under TL_D3R_SXOWN (rd:444).
  - d3c_unpin_slot saves and restores v2e_rgen (kid:559-564).
- **Invariants**:
  - The epoch is pinned before the load (merge:422, then :425).
  - The superblock's generation is checked again (v2.tl:6091), and the sequence number after the load (merge:436).
  - TL_V2_RDCH: a chunk is kept only on an exact record match (both keys, page id and checksum) with a clean, written old record; a bank's chunks are copied only while the bank's state word still names the generation installed (checked after the copy, else a full load). Checked by tests/store/v2_rdch.sh, v2_kill.sh and v2g.sh (TL_V2_RDCH=2 compares every kept chunk with its page) and v2_canary 7.
  - A bank is overwritten only below v2e_min or d3x_sx_min.
  - Canaries v2e_canary = 1 and v2sx_canary 1-3.
- **Typing**: these are value states, a load that proves its generation. They stay under DST.

### 16. Published view seqlock

- **Encoding**: v2l control word 0 holds the sequence number, odd while a write is running. After it come gen, n, fin, pend, pendb, oldest and next, with the layer ids from 8192 on (delta:275-297, :371-470).
- **Transitions**:
  - v2l_publish writes, when v2l_mine() holds (S under the stager, else L). v2l_veiled gates it.
  - The readers in v2e_advance_lim nap while the word is odd, copy, then compare the word. They try up to V2E_TRIES = 256 times.
- **Invariants**: one writer (v2l_mine, v2l_set_owner at stx:2627). It relies on x86 TSO, with no fences.
- **Typing**: this is not a session. It stays a trusted primitive with DST.

### 17. L's view under the stager

- **Encoding**: d3x_on, d3x_v, d3x_vadopt and d3x_sxt0 (D3X_SXW = 250 ms, stx:257).
- **States**: Off; Current; Behind an adoption; Behind by 64 or more epochs; Deferring.
- **Transitions** (L):
  - d3x_advance (stx:714) reads D3X_DONE, runs sd2r_advance, then sets v3t_evict_lim to DONE+1.
  - d3x_pre (stx:758) runs at d3_begin (sd3:1650) and before d3c_arm's fork (kid:481). It advances when the view is behind and d3x_sx_ready holds.
  - d3x_tick (stx:739) runs at idle.
  - d3x_sync (stx:728) drains, then advances. Wipes call it, and so do xe reads that hit an xe-owned entry (xe:520, :527).
- **Invariants**:
  - The advance comes before the block's reads and after S finalized. That is ordering only.
  - d3c_arm needs d3x_pre to run before v2e_reserve, so that the child inherits the parsed index (kid:478-485). Nothing checks this.
- **Typing**:
  - d3x_drain returns a Drained token, and d3x_advance takes it: Live -> Drained -> Live.
  - An @after(d3x_pre) on the reserve inside d3c_arm makes that order a compile error.
  - The view-advance lane owns these functions, so they are typed with it.

### 18. Forked reader's epoch view (d3r)

- **Encoding**: d3r_on, d3r_ev (the pinned epoch), d3r_vev (the view's epoch + 1, 0 for none), d3r_lag, and d3r_vd/vad/vu.
- **States**: Unstarted; Viewless; Viewed(ev); Lag-viewed(d).
- **Transitions** (X):
  - d3r_start (rd:424) sets v2e_finonly, runs sd2r_start, then d3r_pin. Its callers are d3_rd (sd3:978), d3c_claim (kid:631), d3w_take (par:766) and d3_xe_reader (xe:545).
  - d3r_pin (rd:261) runs at each block (rd:1441). When the view is old, it calls d3x_pin_wait(ev) (stx:2643, exit 98 when its naps run out) and then sd2r_advance.
  - d3r_lag_view (rd:317).
  - d3w_unpin resets d3r_vev (par:822).
- **Invariant**: S's DONE ≥ ev before the view is taken, enforced by a wait or an exit.
- **Typing**: d3r_start returns a Reader token, which d3r_pin and the reads take. The epoch relation stays a runtime wait.

## 5. The nonce hot tables

### 19. Hot tables lifecycle

- **Encoding**: d3h_st (hot:89) is 0 not built, 1 held, 2 off or 3 building. d3h_why gives the reason it is off (1-13). While building, d3h_cpid is the builder's pid and d3h_slot its reader slot.
- **Transitions**:
  - d3h_init (hot:255) at store open.
  - d3h_open (hot:480) calls d3h_start (hot:399): it forks and sets the state to building (:427).
  - d3h_adopt (hot:431) moves building to held (:445), or to off (10) when the builder failed. It is reached from d3h_poll (hot:455), which is polled from d3h_answer1, d3hf_step0, d3h_sync, d3h_commit, xn_d3h_holds and TL_D3H_WAIT.
  - d3h_sync (hot:821) moves held to not built when the ring may have come round.
  - d3h_after_evict (hot:992) builds synchronously when the tables are not built.
  - d3h_off (hot:271) is reached from any state. Starting xe sets off (13).
- **Invariants**:
  - Only the owner pid answers or moves the state (d3h_me, hot:79).
  - A forked reader never answers (st_fork_rd == 3, hot:683).
  - Off is terminal. That is true by inspection only.
- **Typing**:
  - Peek tokens (-> D3hHeld by a held peek), steps from building to held to stale, and d3h_off ending any state. Answers and the sync take D3hHeld.
  - The builder child becomes an outlives session. Today it ends by its stop word and the parent-death signal, and it is not clear that anything reaps it.
  - tl gap: d3h_st must become [u64; 1] to be parked.
  - The ring-fill lane owns this.

### 20. Builder and feeder protocol

- **Encoding**:
  - The builder's status word at header +0: 0 running, 1 built, 2 failed (d3h_child, hot:377).
  - Once built, the builder becomes the feeder (d3hf_feed, hot:1187).
  - The feeder's header words:
    - +0: request sequence number
    - +8: first index
    - +16: count
    - +24: stop
    - +64: last request done
  - On L, d3hf_seq selects the buffer (seq & 1).
- **Transitions**:
  - d3hf_step0 (hot:1455) asks, writing the sequence number last. It asks only when done == seq. Owner: L, between blocks, after the eviction.
  - d3hf_fill (hot:1154) fills the buffer, then publishes done (:1201). Owner: F.
  - d3hf_adopt (hot:1351) adopts the previous buffer. Owner: L.
  - d3hf_stop (hot:1130) stops the feeder, from d3h_off.
- **Invariants**:
  - One writer per word, and a buffer is read only once done == seq. This is a comment (hot:1076-1080).
  - A torn read is tolerated: the index and the hash are compared again (hot:1395, :1412), and refusals are counted in d3hf_nx.
  - TL_D3H_CHECK=1 recomputes every value (d3hf_check, hot:1238; exit 75).
- **Typing**: a local FeedReq session, from the ask to done to the adopt. The cross-process words stay under DST, over the state_disk3_hot_os world (hot:152).

### 21. Hot sync window

- **Encoding**:
  - d3rs_g is odd while the tables change or aren't held, and even while they are still.
  - d3rs_h is the held flag and d3rs_d the lock depth.
  - The window is d3h_p0, d3h_adv, d3h_wrap0 and d3h_small (hot:101-108).
- **Transitions** (L):
  - d3h_sync opens the window with d3rs_lock (hot:831).
  - d3h_after_evict closes it with d3rs_unlock (hot:1012), after v3t_evict_idle (sd3:1933 -> :1941).
  - d3h_seen_set nests a lock and an unlock (hot:736).
  - d3rs_unheld (rds:151) resets the depth to 0 even inside an open window, so the later unlock does nothing.
  - d3h_track0 runs at build (hot:950) and d3h_track at each commit (hot:1025).
- **Invariants**:
  - A sync and an after_evict come in strict pairs, with only the eviction between them. Early returns (hot:835, :842) leave the window for after_evict to close, and nothing checks the pairing.
  - The commit reaches d3h_track before v3t_commit1. That is ordering only.
  - The readers' argument is prose (rds:41-60), checked by TL_D3H_CHECK and rds's canary mode 3.
- **Typed**: session D3Sync (state_disk3_hot.tl, with a piece in state_disk3.tl): -> SyOpen by d3h_sync (it always opens a window, so it returns the literal 1 after its body, now d3h_sync0); SyOpen: d3_evict_sy (the record table's eviction, a use); SyOpen -> by d3h_after_evict. d3_evict_idle passes the token from the sync through both evictions to after_evict.
  - A window left open (after_evict skipped) is 124, closed twice is 123, and d3_evict_sy without an open window doesn't compile. v3t_evict_idle itself stays callable without a window (store/drivers/v3_rt_dst.tl has no nonce tables), so only disk3's path is held to the rule.
  - Still runtime: the nested lock in d3h_seen_set, d3rs_unheld's depth reset, and the readers' odd/even generation.
  - Not byte-identical: the wrapper and the eviction use add a call or two per eviction pass, between blocks. Roots and receipts are unchanged.

### 22. Answer prediction cursor

- **Encoding**:
  - d3h_exp is the predicted ring index.
  - d3h_ev = 1 when d3h_eraw holds the slot of ring[exp].
  - d3h_sv = 1 when d3h_sraw holds the seen slot.
  - d3h_hkv = 1 when d3h_hk is keccak(d3h_raw2).
  - The handler's hint hd_ringh is index+1, or 0 for none.
- **Transitions** (L):
  - Build, adopt and sync reset them (hot:306, :443, :832).
  - d3h_ring_at (hot:532) and d3h_answer1 (hot:678) set and advance them.
  - d3h_hk_of (hot:1035) uses hkv right after d3h_answer in d3_slot (sd3:851 -> :861).
  - d3_prefetch also calls d3h_answer (pfb:346), without using hkv.
- **Invariants**: a wrong prediction only falls back to the store. The hint is checked under the check mode (d3h_hint_chk, hot:521), and hkv by comparing raw2 (hot:1036).
- **Typing**: hkv becomes a linear token from d3h_answer to v3t_sfill_h. That is also the seam the ring-fill fusion uses (section 10). exp, ev and sv stay as caches.

### 23. Feeder residency window

- **Encoding**: d3hf_cs and d3hf_cn (cn = 0 means no window), d3hf_rcs, d3hf_rcn and d3hf_rmk, and d3hf_rst and d3hf_rshw.
- **Transitions**:
  - d3hf_adopt sets the window.
  - It is invalidated by d3hf_rmark (hot:1277) and d3hf_lap_ok (hot:1286).
  - d3hf_stop clears it.
- **Invariant**: a wrong "resident" only sends the read to the store.
- **Typing**: none, since it only affects performance. DST covers it.

## 6. Roots

### 24. r3 engine lifecycle

- **Encoding**:
  - d3s_up and d3s_inl;
  - the position d3s_top (V3T_NONE at the head) and d3s_p[];
  - the capture count d3s_ncap;
  - the warm-up flag d3s_wpend.
- **Transitions** (L):
  - d3s_start (r3:381) calls d3s_go (r3:318).
  - Restarts run between blocks inside d3s_post: d3s_stop (r3:345) with d3s_regp (r3:330), or d3s_xrestart (r3:999) under S. Both reset the position.
  - The position moves in d3s_sync (r3:602), d3s_abort (r3:799) and d3s_commit10 (r3:846).
  - d3s_revert and d3s_abort fill the capture, and d3s_flush_cap (r3:721) flushes it.
  - d3s_warm (r3:272) and d3s_warm_poll (r3:302) run the warm-up.
- **Invariants**:
  - One producer: d3s_own exits 93 in a fork.
  - A capture overflow exits 95, and a failed worker exits 74.
  - d3s_live syncs before it streams (runtime).
  - d3s_drop positions at the parent before v3t_drop (r3:823). That is ordering only.
- **Typing**:
  - R3Up: -> R3Live by d3s_go; R3Live -> R3Live by the restarts; R3Live -> by d3s_stop; outlives, with parks v3p_slot.
  - The capture becomes a token that must reach d3s_flush_cap.

### 25. r3 close and root

- **Encoding**:
  - d3s_bn is the next close, and d3s_cbn and d3s_ctop the last one.
  - The early close is d3_pre_bn (bn+1), with d3_pre_top, d3_pre_wv and d3_pre_rs.
  - The deferred close is d3p_bn.
- **Transitions**:
  - d3s_post (r3:1097) posts a close (r3_close at :1132).
  - d3s_take (r3:1218), d3s_root (r3:1078) and d3s_take_pre (r3:1086) take one.
  - state_root_pre (sd3:1543) posts early. state_root takes that close only while d3_pre_ok holds (sd3:1576). Otherwise it posts again, and the early root is dropped unread (sd3:1497-1507).
  - d3s_post settles a pending pipe root before a restart, or when the pipe root is 32 or more closes behind (r3:1116-1118). r3 keeps only 64 closes, and a restart forgets them.
  - d3s_keep needs the last close to have been at x (r3:1290).
- **Invariants**:
  - A take must name a close posted since the last restart and within 64 of the newest. tl doesn't check this, and r3 exits 74.
  - A root that disagrees with the sealed one exits 73 (d3s_fin, r3:1382).
- **Typing**: R3Close already exists as a unit. Give it a session with parks over the open closes: -> Posted by d3s_post; Posted -> by d3s_take; Posted -> by an abandon. A restart must then drain every parked close, so forgetting a root across a restart stops compiling. The 64-close window stays a runtime check.

### 26. Pipeline root deferral (d3p)

- **Encoding**: d3p_blk (block+1, 0 for none), d3p_have, d3p_stale, d3p_x and d3p_bn.
- **States**: None; Deferred; Collected; Stale; Finalized (d3p_x = D3_OV).
- **Transitions** (L):
  - pp_st_defer (pipe:222), inside pp_post, defers. It needs no deferral pending, an open block and no root yet.
  - d3p_take (pipe:179) collects, through d3p_settle (pipe:200), d3s_post and d3_commit1 (sd3:1794).
  - d3p_wrote (pipe:89) marks the deferral stale on any write to the open slot.
  - d3p_committed (pipe:107) finalizes.
  - pp_st_attach (pipe:250; returns 9 when stale), pp_st_drop (pipe:316) and d3p_gone (pipe:97) end it.
- **Invariants**:
  - One deferral at a time.
  - The defer comes before ovl_seal (a comment, pipe:16).
  - The keep at the attach needs the next block open with x as its parent. Otherwise it is skipped silently and x is finalized from staging.
  - Canaries d3t_p_root and d3t_p_shown.
- **Typing**: D3pDef with parks d3p_tok[1]. pp_st_defer starts it, the attach and the drop end it, and settle is a use. A stale deferral is triggered from unrelated store paths, so it stays runtime. This is BlockPipe's half on the store side.

### 38. Build worker's write-set feed into r3 (D3sFeed)

On main: L's side since 60401df and 76040cd (off by default behind TL_D3SF), W's side since 56633ad (node/state_disk3_fx.tl's d3b_chunk and ovl_pw_feed, off by default behind TL_D3_PWCH). A build job W publishes its write set's records, with their keys already hashed, at transaction boundaries. L forwards them into r3 while W builds on base b, so the take (ovl_load) adopts them without streaming them again, and r3 hashes only the tail. W's side, the chunker, is the pipelined-node lane's.

- **Typed**: session D3sFeed (node/state_disk3_r3.tl:912): -> SfArmed by d3sf_arm; SfArmed -> SfFeeding by d3sf_start; SfFeeding: d3sf_fwd; SfFeeding -> by d3sf_park and -> SfFeeding by d3sf_unpark (the live feed across L's loop, parks d3sf_tok); SfFeeding -> by d3sf_adopt, d3sf_undo or d3sf_forget. One feed at a time, all on L.
- **Arm**: d3sf_arm (r3:982) needs r3 at the base with no block open (d3s_top == d3_top() == b). It does not need b's close to be posted: a node seals b only after b's root closed, and the test harness seals without roots. Every forward checks that no close has been posted since the arm (d3s_bn).
- **Ends**:
  - adopt: the take replays the same records. Their count and running hash must match, or it resends.
  - undo: the fed keys are sent again at their current values, through d3s_flush_cap's path, with destroyed accounts rebuilt first. Causes:
    - the job abandoned or refused;
    - the table's position moved (d3s_sync calls d3sf_void(D3SF_W_MOVED), r3:651);
    - a close (d3s_post calls d3sf_void(D3SF_W_CLOSE) first, before the restart decisions, d3s_sync and r3_close, r3:1607 and :1644), so a close's root never includes fed records.
  - forget: a restart or eviction (d3s_stop and d3s_xrestart call d3sf_lost, r3:351 and :1503). r3 has forgotten the fed records.
- **The base's own commit keeps the feed**: d3s_commit10 does not undo when it commits b itself (d3sf_committed, r3:877). b becomes the head and r3 doesn't move. Undoing there would end every feed while a lone validator finalizes the block W builds on. A commit that syncs goes through d3s_sync's undo.
- **No undo from SfArmed**: the first forward follows the arm at once, so SfArmed never parks.
- **W's words** (node/state_disk3_fx.tl:650-654): D3B_WEND @3784 (bytes published), D3B_WN @3792 (records), D3B_WH @3800 (running hash from D3SF_H0), D3B_WGEN @3808 (L: the job's generation) and D3B_WCN @3816 (chunks).
  - W publishes at a transaction boundary once TL_D3_PWCH_N records (default 2,048) were written, and at the job's end (ovl_pw_tick, d3b_chunk:1269). It appends the records (kinds 7, 5 and 6, keys hashed in W), then WN and WH, then WEND last, and wakes the futex on WEND.
  - A chunk that would pass the area less D3B_RXRES sets WEND to D3B_WVOID instead (d3b_cx_void:1301). The feed is void, and the whole write set is dumped as without the knob.
  - **One writer, checked at 56633ad**: W writes WEND only while running a job (d3b_chunk and d3b_cx_void, reached from ovl_pw_tick and the job's end). It only moves forward, and WVOID, the largest value, is terminal. L writes it only in d3b_post (:999), zeroing WEND, WN, WH and WCN and setting WGEN before D3B_SEQ. ovl_pw_post (:888) refuses to post while the worker is still on an abandoned job (D3B_DONE != the last generation posted), so L and W never write it at the same time. L reads it in ovl_pw_feed (:764) before the chunk.
  - The chunks' hash canary is TL_D3_PWCH_CAN in tests/d3c_front.tl.
- **Checks**: TL_D3SF_CAN 1-4 are caught, read through the test seam (d3t_sf_can), so testonly_canaries stays 0. TL_D3SF_T=5 feeds on a base with no close since its seal, then roots it twice (the first close ends the feed): the roots must be equal, exit 79 otherwise. CAN=4 undoes after r3_close and must be caught.
- **Fusion**: the take's adopt is one (section 10). Its box A/B is running: lone validator, 150k offered, N=3, TL_D3_PW against TL_D3_PW + TL_D3_PWCH + TL_D3SF.

## 7. Child processes

### 27. Build child (both sides)

- **Validator side** (kid):
  - States: Idle; Armed (d3c_armed = 1); Parked (d3c_tok[0], d3c_cpid); Watch (d3c_flive = 1 after the release); Tainted (d3c_taint).
  - d3c_arm (kid:414) refuses in many states (:416-437) and sets armed (:497-507).
  - d3c_park (kid:518), d3c_unarm (:527), d3c_reaped (:571) and d3c_commit (:590) make the other moves. d3c_commit, from d3_commit1 (sd3:1789), taints the child and SIGKILLs it when its slot is off the path.
  - taint holds back the child's write set (ovl_load answers Invalid, :911; d3c_fold stops, :1068). Both checks run at run time.
  - The D3cKid session covers arm, park and release. Taint and watch are flags.
- **Child side** (all run by K):
  - Forked: d3c_kid = 0.
  - Claimed: d3c_claim (kid:622) exits 83 unless armed. It then runs d3r_start and d3c_preload (exits 81 and 84).
  - In block: state_begin_block.
  - Sealed: d3c_seal (kid:818).
  - Dumped: ovl_dump (kid:832).
  - d3c_kid and d3w_v[7] exclude each other (par:757).
- **Typing**:
  - D3cWatch, started by d3c_arm, with d3c_commit as a use. ovl_load and d3c_fold take a Clean peek.
  - On the child's side: Claimed -> Blk -> Sealed -> by ovl_dump.
  - The block calls go through the bk_state_* interface it shares with L, so this needs a child-only interface (machine 1's gap).

### 28. Verifier worker and hand descriptor

- **Worker** (par):
  - The control word D3W_C_W (par:91) is 0 free, 1 armed or 2 parked, with d3w_tok[k].
  - On the worker's side, d3w_v[7] is the claim and d3w_v[10] the block it is in.
  - d3w_arm1 (par:630), d3w_park (:656), d3w_unarm (:665), d3w_free (:669) and d3w_reaped (:696) run on L.
  - d3w_take (par:756) and d3w_claim (:737) run on W.
  - d3w_begin (par:785) and d3w_end (:808) run on W. d3w_end returns d3w_live, and the caller must drop its records when that is 0. Nothing enforces that.
- **Hand descriptor**:
  - States: Unpublished; Live (SEQ == h, MARK == 0, HSTART < h+64; d3w_live, par:503); Marked; Recycled; Cut.
  - d3w_hand (par:414) and d3w_commit (:530) run on L. d3w_cut (:587) runs on S. d3w_hand_of (:774) runs on W.
  - Publish words come in order: HSTART before the descriptor, and MARK before the commit's writes.
  - **Convention only:** xe commits skip d3_commit1, so workers and the xe seam must never run together (disk3.md section 14).
- **Typing**: d3w_end returns a sealed D3wHeld, and the records are taken only with it. The descriptor's validity varies over time in shared memory, so it stays runtime with mc_d3w. A runtime check that d3w is off whenever xe is on makes the convention an exit.

### 29. Shadow measurement

- **Encoding**: d3sh_k, d3sh_t0, d3sh_kid and d3sh_after, plus a shared page word (1 armed, 2 the child is done).
- **Transitions**:
  - d3sh_begin (sh:117) calls d3sh_run (:146), which arms, forks and claims.
  - d3sh_end (sh:237) is reached from state_root, ovl_seal and pp_st_defer. In the child it writes the page and exits.
- **Invariant**: the child reaches a root, a seal or a defer before any write-set or r3 effect. That is a convention.
- **Typing**: low value. At most, the child's end becomes a drain.

### 30. Prefetch key list

- **Encoding**:
  - v3k_n (0 for empty; it flushes at D3PF_FLUSH);
  - v3k_nres, set to 1 when the nonce keys are skipped because d3h is held (pfb:519-522);
  - d3pf_apend and d3pf_sd.
- **Transitions**:
  - d3pf_txs (pfb:493) resets, adds and calls d3_prefetch (pfb:258). L runs it at begin_block.
  - d3pf_admit, d3pf_aflush and d3pf_admit_list (pfb:697-800) run on M.
  - d3pf_rd_txs (pfb:877) runs on K.
  - d3pf_run (pfb:370) retries over S's view.
- **Invariants**: only the owner fills (d3pf_may, pfb:219). A prefetch never changes an answer: DST against STATE_FILES=full, and the TL_V3_PF canaries 8-11.
- **Typing**: a KeyList token that runs from the reset to a consumer. v3k_nres takes a D3hHeld peek instead of reading d3h_st.

### 31. Record-cache reset and the eviction limit

- st_tab_reset (store/state.tl:3127) belongs to the in-memory store's slab, and **nothing calls it**. Its precondition (the node drained, every sealed block finalized, no layers kept) is checked nowhere.
- disk3's equivalent is v3t's eviction:
  - v3t_evict (v3:3293) runs only between blocks (v3t_open == V3T_NONE).
  - It never evicts an entry stamped at or after v3t_evlim (v3t_evict_lim, v3:3271), which d3x_advance sets to DONE+1 after d3x_drain.
  - v3t_hpass is odd while a pass runs, and handles stamped before a pass are refused.
  - v3t_rd_lag_ok checks this under canaries and DST.
- **Typing**:
  - v3t_evict_lim takes machine 17's Drained token, with an @pre that d3_nk == 0 (no kept layers) wherever a reset needs it.
  - "Every sealed block finalized" (D3X_TAKEN == d3x_put) is a count across processes, so it stays a runtime check.
  - Give st_tab_reset the same @pre before anything calls it.

### 32. Stager publisher role

- **Encoding**: control word D3X_PUBH in stx (offset 384, since the bell holds 376), written as the named constants D3X_PUB_OWNER and D3X_PUB_HANDED (landing from the finalize/commit lane).
- **States**, forward only:
  1. **Owner** (0): the validator publishes, from the store's open.
  2. **Handed** (1): d3x_pub_hand, run before the fork of xe's finalize stage.
  3. **Claimed** (the stage's pid): d3x_pub_claim, run by the finalize stage.
- **Typing**: its token is D3XPub, a unit until the fork. The phases that follow it in finalize take the names this page uses: COMMIT posted, r3 Closed, Published, Durable (D3X_DBLK >= N), then Released (machine 7). The finalize/commit lane owns the file.

## 8. What the inventory found unchecked

Each item is a behavior question or a latent bug, not a typing question. Each lands as its own commit, with a test,
before the machine it belongs to is typed:

- d3_commit_to0 returns 1 when x is not sealed, and both callers ignore it (machine 5). Machine 5's steps are typed (D3Fin, D3Idle, 1f0e6b2); this return is still open.
- v3t_veil's rule that "nothing writes while hidden" has no check (machine 2).
- ~~v2e_hold checks only that the epoch is nonzero~~: fixed in 56b06c9 (it refuses, with a plain 0, a slot whose state word isn't 1 or whose layer pin another process holds) (machine 13).
- No production path releases d3_xe_reserve's reader slot (machine 13).
- d3x_reclaim0 tests the boolean d3c_armed, not D3cKid's token, so the two can disagree (machines 11 and 27).
- A checkpoint from an earlier block is accepted when it is ≤ jn (machine 4).
- d3rs_unheld resets the lock depth inside an open window (machine 21).
- Outside tests, nothing calls xw_release or xs_set_committed (machine 7).
- d3w and the xe seam must not run together, and nothing checks it (machine 28).
- The hot builder child may never be reaped after the feeder exits (machine 19).

## 9. Typing order

Each step is one commit per machine, pushed to main after the full gates on the rebased head. The behavior stays
byte-identical: the same roots and receipts, checked by Rust 1.19.0 replay, the disk3 replayer and TL_D3H_CHECK=1. An
illegal step must fail to compile (TYPESTATE.md errors 120-127). Where compile time can't reach, it trips the DST,
model-checker or canary check this page names.

Machines that are stack flow on L, with nothing to park, come first:

1. Machine 6: XClosed (d3_xe_close -> d3_block_ws). Agree it with the seam lane.
2. Machines 5 and 21: Fin and Idle, with D3Sync. Agree them with the finalize/commit lane and the ring-fill lane.
3. Machine 22's hkv token (ring-fill lane).
4. Machine 4: Jcp, plus the checkpoint's block-epoch runtime check.
5. Machine 17's Drained token, with machine 31's limit (view-advance lane).

Next come the machines that park in an existing u64 array:

6. Machine 10: D3xEnt (store lane).
7. Machines 25 and 26: R3Close parks and D3pDef.
8. Machine 2: the overlay slot (peek-and-step), then machine 3's writes as uses of OvOpen. Agree these with the version-chain lane.
9. Machines 6 and 9: the pending table (seam lane).
10. Machine 13: V2Slot per consumer, after its leak is fixed.
11. Machine 19 (ring-fill lane).

tl0's machine declarations, now being built (tl0c/machine.tl), cover state held in a place: a global, an array slot or a local. Sessions refuse that state (122). Machines 1, 10, 13, 19, 26 and 27's flags are such places, and they move there once the checker is on main:

- Each machine keeps its numeric values, so the ELF stays byte-identical (cmp).
- What a machine still can't check is state in a shared mapping word that another process reads or writes (machines 10, 11, 13, 16, 20 and 28) and invariants over several places (machine 31: reset only when every slot is drained). Those keep a DST or canary check.

The rest go behind compiler work:

- Machine 1 and the child side of machine 27 need a token-carrying bk_state_* interface, or a child-only interface.
- Machine 19 needs a scalar token global, or a [u64; 1] table.
- Machine 10's FIFO order and its cut-from-the-top need an "oldest first" or "drop everything at or above q" form.
- Machines 11, 15 and 16 need monotonic or seqlock primitives.

Until the compiler has these, each of those machines keeps its runtime check and gains a DST check. Each feature is
filed with the compiler coordinator when its machine comes up.

## 10. Fusions on this graph

After the typing, adjacent transitions that touch the same record while it is cache-hot are fused. Each fusion keeps
the states above: two steps are merged only where no other owner can observe the state between them. Each fusion is
kept only when it wins a box A/B (N=3, or N ≥ 6 over K=4 layout pads when the gain is under ~4%).

- **Ring fill with the read that misses**:
  - Machine 22: d3h_answer, then d3h_hk_of, then v3t_sfill_h, inside d3_slot (sd3:851-861). That makes one probe and one hash per key.
  - Machine 30's v3k_nres decision moves onto the same peek.
  - Owner: the ring-fill lane.
- **Version-chain append with the staging write**:
  - Machine 3: v3t_sown/v3t_sput and d3s_sput's r3 stream, together with machine 10's d3x_build at the keep.
  - Under phase 2 this becomes machine 7's Coalesced -> Staged step: the one pass over the coalesced range both makes each key's version and writes its staging record.
  - Owner: the version-chain lane together with the store lane.
- **View advance with commit**:
  - Machine 17's d3x_advance after machine 5's last step: v3t_commit1's epoch publish and d3h_track.
  - When S is already done, the drain, the advance and the eviction limit fold into the commit's own epoch bump instead of the next block's d3x_pre.
  - Owner: the view-advance lane together with the finalize/commit lane.

- **Take-adopt** (machine 38, the build worker's feed): W hashes each record's key once and publishes it in chunks; L streams it into r3 while W builds, and the take adopts the records instead of streaming and hashing them again, so r3 hashes only the tail.
  - Landed off by default: TL_D3_PWCH (W) with TL_D3SF (L).
  - Measured by the pipelined-node lane's box A/B: lone validator, 150k offered, N=3, TL_D3_PW against TL_D3_PW + TL_D3_PWCH + TL_D3SF. It stays off by default unless that A/B wins.

## 11. The implicit_state worklist over disk3 and the store

scripts/meter.d/state.sh at 74aac59 lists 192 places in node's disk3 files (node/state_disk3*.tl, node/state_disk2_rd.tl) and store/. Each one falls into one of four groups, and the group sets its conversion. A place leaves the count when it becomes a machine, a session token or a quantity with a unit. Each conversion lowers the ratchet in docs/ARCHITECTURE.md ("Implicit state") in the same commit.

| group | places | conversion | when |
|---|---|---|---|
| init-once guards: 0 until the first call sets 1, never cleared (*_ready, sr3_cfgd, sr3_prepd, ur_env_done, v2e_envdone, ur_qd_set, ur_mb_set, st_seed_done) | 40 | one shape: machine { Unset, Ready; Unset -> Ready; } with the same values, so the ELF stays byte-identical. One commit per directory | once lane 6's checker is on main |
| machines in this inventory | 46 | the machine's own commit, as section 9 orders them | listed below |
| process modes set at startup from TL_* or a canary (d3_al_on, d3e_on, d3x_norec, v3t_nopop, v3t_popall, v3t_cnofuse, v3t_grole, v3p_nopc, st_pcnt_on, st_qon, st_trk, sd_selon, r3_wsr_on, v2f_canary, v2g_canary, v2k_canary, v2r_alt, v2r_inw, v2sx_nobank, v2l_rscan, d3x_mz, ...) | ~25 | a machine with no transition after startup (Off, On; set once), or a @once config value. Not a protocol, so no session | with the init-once batch |
| store machines outside this inventory | ~80 | to be inventoried here as machines 38 on, then typed with their owners | next |

**Inventory places, by machine.** These leave the count with their machine's commit:

| machine | places |
|---|---|
| 1 block phase | d3_inblk, d3_ovopen, d3_root_ok, d3_stg |
| 2 overlay slot | v3t_ov_st |
| 6 xe pending block | d3e_st, d3e_r3part, d3e_r3x |
| 8 xe-owned mark | v3t_mark, v3t_rd_xo |
| 9 pending-digest index | d3d_in |
| 10 stager entry (role) | d3x_on (values 0, 1, 2: off, L, the stager) |
| 11 ring bytes | d3x_res |
| 14 reader mode | sd2r_on, sd2r_held |
| 15 index generation | v2_rd_idx, v2sx_in |
| 16 view seqlock | v2l_veiled |
| 18 forked reader | d3r_on, d3r_vhold, d3r_inblk, d3r_bon, v2e_finonly |
| 19 hot tables | d3h_st (0-3) |
| 21 sync window | d3h_wrap0, d3h_small, d3rs_h, d3rs_nt |
| 22 answer cursor | d3h_ev, d3h_sv, d3h_hkv |
| 24 r3 engine | d3s_up, d3s_wpend |
| 26 root deferral | d3p_on, d3p_have, d3p_stale |
| 27 build child | d3c_armed, d3c_kid, d3c_sealed, d3c_taint, d3c_flive |
| 29 shadow | d3sh_kid, d3sh_after |
| 30 prefetch list | v3k_nres, d3pf_sd |
| 35 merge job | v2m_busy |

Machine 6's close (d3e_lok) and machine 21's window were typed before the meter landed, so they are not in its count. Machine 21's four remaining places are the window's position and the readers' flags, which the D3Sync session doesn't hold.

**Store machines still to inventory.** The places name them:
- the in-memory store's block and root state (store/state.tl: st_in_block, st_root_ok 0-2, st_fix, st_xon, and the shared dirty and pending words ST_A_DIRTY, ST_A_MPEND, ST_S_DIRTY, ST_S_MPEND);
- datadir v2's WAL and given finalizations (store/v2_wal.tl: v2w_on, v2w_fly, v2w_kept, v2w_mfail, v2g_on, v2g_xk, v2k_xk, v2k_xpend);
- the root-ahead rounds (store/v2_root.tl: v2r_ahforce, v2r_ahepok, v2r_ahm, v2r_ahuse, v2r_regroup, v2f_use, v2f_chk, v2f_sampoff);
- the delta layers' iterators (store/v2_delta.tl: v2l_it_*, v2l_ai_*, v2lu_stale);
- the file and WAL devices (v2d_isopen, v2wd_isopen, v2wd_sfly; store/uring.tl's ur_state 0-2 and ur_why);
- r3's process roles and rounds (store/r3.tl: r3_isw, r3_started, r3_remote, r3_inahead, r3_hlfull, r3_bkfull; store/state_r3.tl: sr3_up, sr3_pst, sr3_pfull);
- v2's open and pending state (v2_isopen, v2_pending, v2_it_on, v2_ai_on), the async trie (ta_*, PV_QUIT) and the simulated disk (sd_*, tests only).

Lane 6's known gap: a shared phase word loaded into a let before it is tested isn't counted. Machines 10, 11, 13, 16, 20 and 28 hold such words (D3X_PUT, D3X_TAKEN, D3X_HMAX, the v2e_tab slot words, the v2l sequence word, the feeder's header, D3W_C_W), so they are converted from this inventory rather than from the meter.


## 12. Store machines outside disk3

Inventory at main c7f6ba1 of the store places in section 11 that disk3 doesn't own. Machine 38 is D3sFeed (section 6), so these start at 39. Owners: L the leader or the process that owns the store, S the stager once it owns v2, R r3's workers, V v2's root workers, C the merge child, Y the WAL syncer, P a forked reader or parallel worker, T tests. All of these are process-local unless marked shared.

| # | machine | places (file) | states | plan |
|---|---|---|---|---|
| 39 | in-memory store block phase | st_in_block, st_ready (store/state.tl) | Uninit, Idle, InBlock | machine place: Idle -> InBlock in st_begin_*, back in commit or abort, plus the forced resets (st_tab_reset refuses InBlock since 56b06c9) |
| 40 | root cache | st_root_ok 0-2 (state.tl, state_r3.tl) | none, tables' root, r3's posted root | machine place: 0 -> 1 (root), 0/1 -> 2 (post), 2 -> 1 (wait), any -> 0 (a write mark, a load). Equality with the true root stays sfrun's check |
| 41 | posted root ticket | sr3_pst 0-2, sr3_seq (state_r3.tl) | None, Posted, Read | session: sr3_post mints a ticket that sr3_take consumes, replacing the sequence compare |
| 42 | r3 under the in-memory store | sr3_up (state_r3.tl); st_r3, sr3_cfgd, sr3_prepd are config | Down, Up | machine place; only sr3_pid starts it (runtime, exit 100/74) |
| 43 | dirty and catch-up marks | ST_A_DIRTY, ST_S_DIRTY, ST_A_MPEND, ST_S_MPEND (**shared**, per record); sr3_pfull | Clean, Dirty; Listed, Full | per-record slab words: runtime and DST. sr3_pfull: machine place, cleared only by sr3_pclear |
| 44 | slot-table overlay | st_xon (state.tl); st_qon is config | Off, On | machine place: On only before long-lived forks, Off only in st_x_flush |
| 45 | account listing | sr_open, sr_ext (store/state_root.tl) | Closed, Open(ext) | session AcctOpen (sr_account -> sr_slot uses -> sr_close), or a machine place on sr_open |
| 46 | v2 datadir open | v2_isopen (36 branches), v2d_isopen, v2wd_isopen (v2.tl, v2_file.tl, v2_wal_file.tl and their sim twins) | Closed, FileOpen, Open | machine place first (Closed -> Open in v2_open/v2_create, back in v2_close and the root-mismatch path); a V2Db session once callers carry it. v2_isopen implying v2d_isopen is unasserted |
| 47 | WAL open and given mode | v2w_on; v2g_on, v2g_jx (v2_wal.tl) | Closed, Open; Plain -> Given (one-way per open) | machine places. v2_finalize_given sets Given before steps that can fail, so a failed given finalization leaves the mode on: intent unrecorded |
| 48 | block's WAL sync in flight | v2w_fly, v2wd_sfly (v2_wal.tl, v2_wal_file.tl) | InPlace, Flying | already inside the Blk session (send -> apply -> land); make the flag the WalSync token's value, and v2wd_sync_send return an InFlight token v2wd_sync_wait consumes |
| 49 | kept-layer encode | v2w_kept (v2_wal.tl) | a calling-order flag between v2b_kept and v2b_log | session: a RootedKept state in Blk deletes the global |
| 50 | given-roots fold bracket | v2f_use, v2f_chk (v2_root.tl); v2f_sampoff is config | Off, Install, InstallCheck | machine place written only by v2g_flat_begin and v2m_merge_g |
| 51 | root-ahead rounds | v2r_regroup, v2r_ahuse, v2r_ahepok, v2r_ahm (v2_root.tl) | Grouped/Dirty; NoReuse/Reuse | test drivers only: no node path plans ahead, so v2r_ah_final returns at once and v2r_ahuse stays 0 in the node. Type after a node caller exists |
| 52 | page and overlay iterators | v2_it_on, v2_ai_on (v2.tl); v2l_it_on/wiped/ph/pend, v2l_ai_on/ph/pend (v2_delta.tl) | Off, On x {Fill, Held} x {pages left, ended} | session SlotIter, making single use linear: today a nested v2_slots_iter silently restarts the outer one, and a view change kills a reader's overlay iterator with no error (v2_next falls back to pages only) |
| 53 | delta union freshness | v2lu_stale (v2_delta.tl) | Fresh, Stale | machine place; or a fresh-peek token that union reads take, replacing the call-v2lu_fresh-first convention |
| 54 | io_uring ring per process | ur_state 0-2, ur_why 0-4 (store/uring.tl) | Unset, Up, Off | machine place keyed by pid (runtime); ur_why is the reason, written with the transition |
| 55 | bulk import | v2e_bulk (v2_eng.tl) | Off, Bulk | session from eng_bulk_begin to eng_bulk_finish |
| 56 | r3 engine (producer side) | r3_started, r3_remote (store/r3.tl) | Stopped, Forked, Inline, Remote | one machine place for both; R3Prod stays the publish token |
| 57 | r3 latches and cursors | r3_hlfull, r3_bkfull (exported, **shared**), r3_wsr_on, r3_inahead, r3_isw | Open/Full; Idle/Applying; scoped flags | machine places for the latches and the WSR cursor; r3_inahead and the inline r3_isw bracket as scope tokens |
| 58 | async root verifier | ta_on, ta_rsp, ta_stale; PV_QUIT (**shared**) (store/trie_async.tl) | Off, On, On+Receipts; Stale latch | session TaOn for start/finish; ta_stale a one-way machine place; PV_QUIT DST |
| 59 | v3t index move | v3t_mvo, published as header word 16 (**shared**) (store/v3_rt.tl) | Even, Odd | session MoveOpen from v3t_ix_chain to v3t_ix_put; the word stays a seqlock under DST |

Not machines: st_fix, st_trk, st_need_hash (a session at most), st_par_ran, st_pcnt_on, v2w_mfail (an out-parameter), v2g_xk, v2k_xk and v2r_ahforce (test modes), v2r_inw (a worker's mode), st_hlazy, v3p_nopc, r3_ahset (config), v2_pending (a cache valid while two versions match), and the memo caches v3p_ok, v3t_am_ok and v3t_sm_ok (valid under a generation). st_hkv is a one-shot hint (a session HkHint), and v3p_held belongs to machine 13 (the r3 worker's held slot). v2k_xpend is test-only.

Dead code: v2r_own, the only writer of v2r_alt, has no caller in src-tl; it served the sealer that retired with disk2. v2r_alt is always 0 in the node, so v2r_own and v2r_alt can go rather than be typed.

