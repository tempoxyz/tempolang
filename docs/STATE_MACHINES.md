# State machines in the node and xe

Every protocol in the transaction and block path that moves through states, with its states, transitions, owners and invariants. A lot of that state is implicit: flags, phase words in shared memory, nullable fields, enums kept as plain u64, env-var modes and ordering conventions. This doc is the list to work from when making each machine explicit in tl0 (docs/TYPESTATE.md: sessions, sealed and minted units, `parks`, `@after`, `@effect`), so that an illegal transition fails to compile, or trips a DST or canary check where compile time can't see it. Fusing adjacent stages comes after that: once the transition graph is explicit, a fusion only joins edges that touch the same record.

Read at main 3c2d60a0; the finalize path under xe stage handoffs was read again at a8b25016 (between the two, only net/bstore.tl's writer wake changed among the files it names). Paths are under src-tl/, and `file:line` is at that commit. Something described as landing that is not on main says "not on main at 3c2d60a0".

Owners (the process or role that takes a transition):

| name | what it is |
|---|---|
| F | a front worker (RPC intake: decode, hash, recover) |
| A | admission (its own process with TL_XE_ADM_PROC=1, else inside the consensus process) |
| L | the leader: the consensus process's main thread (selection, kernel, seal, finalization, voter) |
| Z | TL_XE=4's sealer process (receipts, receipts root, bloom) |
| W, W0 | an r3 worker; W0 combines the root |
| S | a shard process (xe_topo's pool, xe_par's Track B) |
| H | xe_seal's tx-root helper (tests only) |
| stg | the disk3 stager |
| writer | the block store's forked writer (TL_BS_W=1) |

"Byte-identical" means the change adds types only: the validator and follower ELFs are unchanged (cmp), so it needs no bench A/B. Everything else changes code and needs one.

## Summary

| machine | where | typed today | next step | byte-identical |
|---|---|---|---|---|
| **xe stage handoffs** | | | | |
| XSG stage slots (POSTED, CLOSED, SEALED, DROPPED) | xe_stage | session XsgTake (stage side) | session XsgSlot (L), once the drop and COMMIT edges land | yes (tests are the only callers) |
| Finalization on L and the stages it would move to | simplex, val_fin, voter, val_rpc | @after(bs_durable), @after(vt_node_finalized) | each stage edge as a typed handoff | n/a (no stage runs it yet) |
| XQ ring batches, arena spans, barriers, roles | xe_ring | XqBatch, XqP/XqC/XqB | session XqSpan | likely |
| XN topology (forked to reaped) | xe_topo | XnChild, XnMe | `@after(xn_child)` on a role's first use | yes |
| XN shard pool command and done words | xe_topo | XnEpoch, XnBlock | `parks xn_blk1`; xn_pool_stop takes a joined block | yes |
| XH pool rounds and steps | xe_pool | XhRound, XhTurn, XhOwn | session XhWorker (pids) | not linked |
| XY parallel kernel phases (Track B) | xe_par | the XhRound steps | `@after` chain route, A, M, B1, B2 | yes |
| X4: L and Z, request and answer | xe_x4, xe_x3 | X4Fin | x4_take `@after(x4_fin)`; session X4Child; an mc_x4 harness | partly |
| **Transactions** | | | | |
| XrVerdict: a record's admission verdict in its XR flags | xe_rec, xe_adm, xe_in | every rewrite and the keep mask through @expand helpers, held by lint | ghost session XrDecide in A; an @effect grant list once tl0c allows it on @expand | yes (cmp) |
| XadSlot / XlRef: an admission pool slot | xe_adm, xe_src_adm, xe_in | rings only (XqBatch) | sessions XlRef (L) and XaSlot (A) with `parks`; a counted fault in xad_free | near (peeks) |
| XinPos: a front worker's ring position, and the held list | xe_in, rpc_fw | FrontReq (today's path) | FrontReq's xe arm, `parks xin_ab`; DST for close and park | yes |
| XinLoop: admission's loop, seqlock cells, the request ring | xe_in, xe_seam_node | GasReady, XqBatch | writer session Sq per seqlock; xsn_unk becomes a result code | Sq yes; result no |
| AixEntry: a sender's account index entry | xe_aix, xe_idx | @keyed | `unit XaiW = xai_writer until fork`; `sealed AdmPays` | yes |
| RfrEntry: today's front-worker ring entry | rpc_fw, val_rpc | FrontReq, SenderOk | reserve/post session | yes |
| MpEntry: the mempool entry | mempool | MpIn, @effect(strike, final) | peeks, `parks mp_st` | near |
| RcwJob: a sender recovery job | propose, admok | RcWorker, AdmOk | `unit RcPos` | yes |
| MpHx: the kept tx hashes (one block's) | mempool, pr_hx, xe_pipe | @effect(final) on readers | one writer, `@effect(hxkeep)` | yes |
| VtRx: the receipts ring | voter | nothing | `sealed RxFor` into rpc_after_block | yes |
| RpcSlot: the RPC store's block slot | rpc | nothing | publish session and `@after` when the filer lands | n/a yet |
| **Blocks and consensus** | | | | |
| BkSt: sealed to committed (journal, certificate, block store, commit) | simplex, sx_validator, val_fin, bstore | `@after(bs_durable)`, VtLink, Sv* | `@after(sx_journal)` on new votes, `sealed JrOk`, `sealed BsDur` | yes |
| Proposal cadence (held, due, proposing, full-cut) | val_glue, xe_glue, xe_pipe | nothing | enums XeFull, XeStop; `sealed Cadence` | yes |
| Speculative build (classic) | propose, val_glue | FxChild | `sealed SpOk` | check cmp |
| XeBlock: selected, executed, sealed, kept | xe_pipe | session XeBlock | `@after(xe_fin_poll)` on xe_sel_take | yes |
| XeRef: a ref with several validators (TL_XE_MULTI) | xe_pipe, xe_src | nothing | enum XeGone; session XeRef `parks xpp_own` | check cmp |
| XfnEntry: the sealed-block finalization table | xe_pipe | nothing | session XfnEntry `parks xfn_on` | no |
| x3 cache tag (X3Prop) | xe_x3 | nothing | ghost session X3Prop; x3_keep `@after(x3_after1)` | yes |
| Follower verify through xe | xe_x3v, voter, import | VtLink | `@after(xe_vfy_begin)`, `sealed ImpOk` | yes |
| Block slot and per-view verdicts | voter, simplex | VtSlot, VtSt match, SxParentOk | enum SxAsk | yes |
| Own proposal kept before our vote (JOURNAL.cand) | pipe_cand, pipe_glue, xe_glue | `@after` (PIPE_PROPOSE=1 and STATE_FILES=xe) | done | no (an fsync) |
| Block store writer (TL_BS_W) | bstore | world seams | `unit BsP`, reserve/publish session | check cmp |
| Classic pipeline (TL_PIPE=1) and propose.tl | propose, pipe | Build, BlockPipe, @effect(build) | enum PpWhy | yes |
| **Roots, seal and the state seam** | | | | |
| R3Close: an r3 worker's close | store/r3 | session R3Close, unit R3Cl8 | unit R3Epoch for r3_cur (types only) | yes |
| r3 root hand-off (close numbers) | r3, state_r3, state_disk3_r3 | R3Prod, unit R3Close | a minted unit per producer | partly |
| sr3 ticket and st_root_ok | state_r3, state | nothing | `unit Sr3Ticket` (test-only path; needs a test-driver change) | no (driver change) |
| disk3 early close (d3_pre_*) | state_disk3 | R3Close, holding close + 1 | its own flag, then a minted unit | no |
| disk3 pipeline deferral (d3p_*) | state_disk3_pipe | nothing | session D3pDefer | no |
| XwBlock: a block's write-set range | xe_st | XwBlock, XsOwn | `unit XwLen = xw_end` | yes |
| Write-set stream into r3 | xe_r3, state_disk3_xe | R3Prod | session XrStream | no (tests only) |
| Key table kid lifecycle | xe_st, xe_fp | XsOwn | `unit XkSealed` ghost on the emitters | yes |
| Owner handles across a fork | xe_st, r3, xe_nst_d3 | XsOwn, R3Prod, V3Own | a V3Own ghost on xn_jn, xn_jmark, xn_jent | yes |
| Shard entries on xq rings | xe_ring, xe_st | XqBatch, XwBlock | `RgFree: xw_se_set` | yes |
| disk3 xe seam pending blocks (D3_XE=1) | state_disk3_xe | R3Close | session D3eBlk with its first caller | no (no caller yet) |
| Ordered-trie roots and receipts | xe_seal | nothing | `unit XslPost` (needs xsl_block restructured) | no (check cmp) |
| Lazy head after a seal | state_full, voter | nothing | `@effect(headread)` | yes |
| Journal mark and the cache's tag | xe_nst, xe_nst_d3, xe_x3 | nothing | `unit XnMark` | yes |
| xe_mem startup regions | xe_mem | nothing | `sealed XmOpened` | yes |
| Forked workers' listening sockets | hex, import | PdArmed | `unit PdLfd`, `@effect(lfddrop)` | yes |
| **Modes** | | | | |
| Build: classic, xe over full, xe over disk3 | sources.sh, build-validator.sh | link time | a const XE_BUILD | yes |
| TL_XE (0 to 4) | xe_nb, xe_src, val_glue, xe_glue | nothing | enum XeMode resolved once at startup by one sealed maker | no (moves resolution to startup) |
| TL_XE_FULL | xe_glue | nothing | enum XeCadence in the resolved mode | yes if left lazy |
| TL_XE_MULTI | xe_pipe | nothing | `sealed XeMulti` on the stale, held and fnote branches | yes |
| TL_XE_VERIFY | xe_x3v | nothing | resolved with XeMode; rejected under X4 | no (an exit) |
| TL_XE_GOSSIP, TL_XE_SRC, TL_XE_ADM_PROC | xe_src_adm, xe_in | XqP/XqC, FrontReq | `unit XinRole until fork`; one resolution | partly |

## The block path

How the machines meet on one of L's own blocks under TL_XE=3 or 4. Each box is a transition, and its label names the machine whose state it moves.

```mermaid
flowchart TB
    F["F: decode, hash, recover<br/>(XR record: Staged)"] -->|"XqBatch"| A["A: verdict<br/>(XrVerdict, XinPos, AixEntry)"]
    A -->|"ready ring"| Q["L: leader ready<br/>(XadSlot / XlRef)"]
    Q --> SEL["xe_sel_take<br/>(XeBlock Selected, XeRef)"]
    SEL --> K["x3_hot: fill, kernel, emit, keys<br/>(X3Prop, key table, XwBlock)"]
    K -->|"TL_XE=4: HOT, FIN"| Z["Z: receipts, root, bloom<br/>(X4, X4Fin)"]
    K --> R["roots: r3 close, receipts root<br/>(R3Close, sr3 ticket, xe_seal)"]
    Z --> SEAL
    R --> SEAL["xe_seal_block, xe_fin_keep<br/>(XeBlock Sealed, MpHx, VtRx, XfnEntry)"]
    SEAL --> V["votes: journal, send, certificate<br/>(BkSt, VtSlot, Sv*)"]
    V --> FIN["finalize: block store, durable, commit<br/>(BkSt, lazy head)"]
    FIN --> POOL["xe_fin_poll: free refs, mempool removal<br/>(XfnEntry, XadSlot, MpEntry)"]
    FIN --> RPC["RPC store<br/>(RpcSlot)"]
    POOL -->|"fin ring"| A
```

## Gaps found while reading

Each of these is a missing edge or an accepted state that no check rejects today. They are listed here so their owners can decide on a fix before their machine is typed. None has been changed.

- TL_XE>=5 is accepted: xe_block_begin takes mode 1's path while the other readers treat it as x3-class (TL_XE, below).
- x3_hot tests xe_mode before it calls xe_init, so on a node whose first import is its own first proposal, that block skips the hot segment (TL_XE, below). A fix is in flight.
- TL_XE_VERIFY under TL_XE=4 or TL_XE!=3 and TL_XE_FULL=2 under TL_XE<3 are silently accepted (Modes, below).
- xsg_wait_done has no dead-process check, so L waiting there on a dead stage waits forever, the class e266a83 fixed in xe_pool. xsg_drop keeps only the last abandoned range (XSG stage slots, below). Fixes for both are in flight.
- xn_pool_stop bumps the generation with no XnBlock token, so a stop while a block is posted and not joined compiles (XN shard pool, below). A fix is in flight.
- xad_free silently skips a ref that is not pooled, so a double give is invisible (XadSlot, below). A counted canary is in flight: a give of an in-range ref that is not pooled, and of an out-of-range ref, each counted, shown on admission's stats line, and tests/xe/in.sh failing on a nonzero count. The path to watch is xe_pipe.tl xfn_back, where a dead block's refs return and are finalized later.
- X4_STOP is never posted, and Z's pid is not parked in a session drained by px_exit (X4, below).
- exec/par_ahead.tl's TL_PAR workers fork and arm with plain imp_pdeath (par_ahead.tl:966, :984, :993, :1320), not imp_pdeath_lfd, so they keep the validator's consensus and RPC listening sockets (Forked workers' listening sockets, below).
- xw_coalesce makes an index list (xw_co_at, xw_co_first), not a compacted range, while xr3_block, xc_block and d3_block_ws stream or register the raw range: closed -> streamed skips the coalesce, which is right only with one emitter per key, as in the tests (XwBlock, below).
- The verifier roots receipts with trie_root while the build uses xsl_mpt_root. Both give the same bytes (tests/xe_seal mode 1), but nothing compares them on the verify path (Verifier side of the seam, below).

## xe stage handoffs

All paths are under src-tl/ at main 3c2d60a. Memory model everywhere: x86 TSO, no atomics. A publish is the payload, then one plain store of a sequence or epoch word. A sleeper raises a flag, runs xo_fence, rereads the word, then makes a futex wait with a timeout.

What actually runs at HEAD matters for the cost of typing each machine:

| file | linked into the STATE_FILES=xe validator (xe/xe.files) | live callers at HEAD |
|---|---|---|
| xe/xe_stage.tl | yes | only tests/mc_xstage.tl |
| xe/xe_ring.tl | yes | xe/xe_in.tl, xe/xe_seam_node.tl (intake rings) |
| xe/xe_topo.tl | yes | xn_start, xn_supervise, xn_blk_post: only tests/mc_xtopo.tl, tests/xe_topo.tl |
| xe/xe_x3.tl, xe/xe_x4.tl, xe/xe_pipe.tl | yes | xg_propose (validator glue, offline builder) |
| xe/xe_pool.tl, xe/xe_par.tl | no | tests (xe_par, xe_pprop, refck_xekern, mc_xh, mc_xy) and drivers xe_parbench |

The stage protocol below has no production caller yet, so any typing of it is free for the node.

### XSG stage slots (TL_XE=4 stage framework)
- **Where:** xe/xe_stage.tl:
  - L's side: xsg_open:150 (@once), xsg_add:205, xsg_wait_free:253, xsg_post:280, xsg_ws:291, xsg_close:297, xsg_sealed:308, xsg_drop:319, xsg_alive:233.
  - Stage side: xsg_next:370, xsg_done:393, xsg_wait_done:346, xsg_done_all:331, xsg_lagw:408.
  - Harness: tests/mc_xstage.tl.
- **Stages:** XSG_S_EMIT 0 (emit and keys), XSG_S_ROOTS 1 (r3's stream, the deferred state root), XSG_S_SEAL 2 (seal and finalize: receipts, header, RPC store), XSG_S_STORE 3 (the block store's writes), XSG_S_CONS 4 (consensus bookkeeping) (xe_stage.tl:77-81). XSG_NS = 8 stage ids, at most XSG_NP = 16 processes each, split by key hash ((kid & 15) * np) >> 4, the partition r3's workers use.
- **Owner:** L writes the control words (XSG_C_*), each slot's header, refs and cells. Stage process (k, p) writes only its own 128-byte line, and for p = 0 also stage k's output area (xsg_out).
- **States (per epoch E, in slot E % XSG_NB = 8):**

| state | encoding |
|---|---|
| Free | every registered (k, p) has line.DONE >= E - 8, or E - 8 in (C_DROPTO, C_DROP] |
| Filling | L writing header, refs and cells (no word says so) |
| Posted | slot.EPOCH = E, slot.PHASE = 1, C_POST = E |
| Streaming | slot.WSFIN = watermark (a counter, not a phase bit) |
| Closed | WSN = WSFIN = n, PHASE \|= 2, C_CLOSE = E |
| Sealed | slot.DIG, PHASE \|= 4, C_SEAL = E |
| Dropped | PHASE \|= 8, C_DROPTO = to, then C_DROP = E |
| Done(k,p) | line(k,p).DONE >= E |
| COMMIT | not on main at 3c2d60a (no XSG_C_COMMIT or phase bit) |

- **Transitions:**

| from -> to | function | owner | guard |
|---|---|---|---|
| Done(all) or abandoned -> Free | xsg_wait_free:253 | L | xsg_all_done(E-8) or (C_DROP >= E-8 && C_DROPTO < E-8); sleeps on xsg_lagw(XSG_NS, E-8); xsg_alive every 256 polls |
| Free -> Posted | xsg_post:280 | L | payload written first (convention only) |
| Posted -> Posted (watermark) | xsg_ws:291 | L | none |
| Posted -> Closed | xsg_close:297 | L | none |
| Closed -> Sealed | xsg_sealed:308 | L | none (also callable before close) |
| any -> Dropped | xsg_drop:319 | L | none |
| (stage) last -> E = last+1 | xsg_next:370 | (k,p) | C_POST > last |
| E -> Done(k,p) | xsg_done:393 | (k,p) | outputs written first |
| wait other stage | xsg_wait_done:346 | (k,p) or L | 1 when done, 0 when E is in the dropped range |

- **Invariants:**
  - Single writer per word (xe_stage.tl:23-28).
  - Epochs are taken in order and finished in order per process (xsg_next returns last+1).
  - A slot is reused only when every process finished E-8, or the last drop abandoned that epoch (9efa6c8 #890: the guard was C_DROP >= old alone, which freed epoch 1's slot after "drop 2 to 1").
  - A wait sleeps on the done word of the first laggard, comparing the value it read (333f104 #889: xsg_wait_free slept on L's own C_POST, which nobody wakes; d357b97 #888: xsg_wait_done slept on process 0's word without a compare).
  - Writers always call xo_wake: xsg_post, xsg_close, xsg_sealed and xsg_drop wake C_POST, xsg_done wakes its DONE word. The XSG_L_SLP flag is written only by xsg_next (lines 379, 384) and read by no writer, so it is informational.
  - The PHASE bits are written and never read at HEAD.
  - A stage death is noticed only by xsg_alive inside xsg_wait_free. xsg_wait_done has no alive check, so an L that waits there on a dead stage spins and naps forever: the class e266a83 fixed in xe_pool.
- **Typed today:** the stage side, session XsgTake (xsg_next -> xsg_done, the token a ghost of xsg_done; bugrev/xsg_take_undone 124, bugrev/xsg_done_twice 123); xsg_open is @once. The DST is tests/conc/cases xsg_*: backstop, wait_free, wait_done, drop, pb1, np2, drop_pb1, plus the planted !deadlock xsg_done_nowake.
- **Still implicit:**
  - The payload-before-post order.
  - wait_free before post.
  - The post -> close -> seal order.
  - That every taken epoch is marked done exactly once.
- **Proposed explicit form:** two sessions.
  - L's side, which needs xsg_wait_free to return E (today it returns the poll count) and header writes through accessors that take the token:

        session XsgSlot { -> XsgFree by xsg_wait_free; XsgFree: xsg_ref; XsgFree: xsg_cell;
          XsgFree -> XsgPosted by xsg_post; XsgPosted: xsg_ws; XsgPosted -> XsgClosed by xsg_close;
          XsgClosed -> XsgSealed by xsg_sealed; XsgPosted -> by xsg_drop; XsgClosed -> by xsg_drop;
          XsgSealed -> by xsg_drop; parks xsg_ep; }

    Parking is needed because L holds up to 7 posted epochs across blocks. A new parks table xsg_ep[XSG_NB], and XsgSealed's end (COMMIT), wait for the phase that is still landing.
  - Each stage process: `session XsgTake { -> XsgGot by xsg_next; XsgGot: xsg_wait_done; XsgGot -> by xsg_done; }`. A taken epoch left unmarked is then 124, a second done is 123.
  - Cost: zero for the node, because the only caller is the mc harness; check cmp of the xe validator anyway, since the file is linked.
  - Still needs DST: per-epoch equality (post E only after wait_free(E)), in-order takes and the drop-range rule.

### Finalization on L today, and the stages it would move to

The path a finalized block takes on L at main a8b25016, in order, and the XSG stage (xe_stage.tl:77-81) each step belongs to once the pipeline moves it off L. Today every step runs on L in one call tree, so its order is code order; once a step runs in a stage process, each arrow between two stages becomes an epoch handoff (POSTED, CLOSED, SEALED, then the stage's done word) and has to be one of the edges listed under Invariants.

| step | where (a8b25016) | what it does | stage once moved |
|---|---|---|---|
| report | consensus/simplex.tl:1475 sx_report, the call at :1522 | walks the parent views back (sx_stack) and reports each finalized view once, oldest first (sv_rep[ps] = 1, sx_reported[inst] = v) | stays on L (XSG_S_CONS's bookkeeping later) |
| enter | node/val_fin.tl:45 node_finalized | vt_settle(VtSite.Final), vg_dl_run, mp_poll, the "mine" count | L |
| chain | val_fin.tl:136 vg_commit, vt_path | the finalized chain from the tip (vt_chain), exit 70 on a bad slot | L |
| store | vg_commit's bs_put loop (val_fin.tl:173) | each block above the old tip into the block store (with TL_BS_W=1 the forked writer writes the ring entry) | XSG_S_STORE |
| durable | bs_durable (val_fin.tl:180), vd_die(66) on failure | drain the writer, then one fdatasync on L for the whole chain | XSG_S_STORE |
| state commit | vg_fin_state @after(bs_durable) (val_fin.tl:200) -> node/voter.tl:2329 vt_node_finalized or :2254 vt_fin_ovl | per block: vt_rx_load or vt_apply (receipts), ovl_commit / state_commit | L (the state's owner) |
| mempool removal | voter.tl vt_fin_ovl's mp_hx_for, mp_seen_kept, xe_fin_hx (#783), else mp_seen(0) | finalized txs leave the pool (@effect(final)) | XSG_S_SEAL (finalize) |
| xe refs | xe_fin_note (voter.tl, after the mempool removal) | marks xe's sealed block final; xe_fin_poll frees its refs at the next proposal | L (it owns the refs) |
| tip | vt_set_tip, vt_mark_ok | the committed tip moves | L |
| RPC store | vt_committed (node/val_rpc.tl:432) -> node/rpc.tl rpc_after_block | the block, receipts and logs into the RPC store (rs_num[s] = num + 1 last) | XSG_S_SEAL (the filer) |
| free | vt_free_below | slots below the tip | L |
| keep | vg_keep_block loop (val_fin.tl:186) | the raw block for peers | XSG_S_STORE |
| certificate, line | vgc_cert, vg_fline @after(vt_node_finalized) (val_fin.tl:26) | the certificate for devp2p peers, the F line (#159) | XSG_S_CONS |

- Invariants a stage split must keep:
  - Store, then durable, then the state commit (typed: @after(bs_durable), #848). Across processes this needs a published "durable through height H" word that L reads before vg_fin_state (BkSt, below).
  - Finalized blocks commit in chain order, oldest first, each once (sx_report's stack and sv_rep; VtLink types ancestor before descendant).
  - The mempool removal of block N reads N's kept hashes or N's records (xe_fin_hx), so N's refs stay OUT until after it (xe_fin_note before the next xe_fin_poll). A finalize stage that removes hashes must finish N before L's xe_fin_poll frees N's refs, or carry the hashes itself.
  - The RPC store of N reads N's receipts (vt_rx_load or vt_apply) after the state commit, and rs_num[s] is stored after the record. With a filer process this order becomes a publication rule (RpcSlot, below).
  - The F line comes after the commit (@after(vt_node_finalized), #159).
- Typed today: @after(bs_durable) on vg_fin_state, @after(vt_node_finalized) on vg_fline, @effect(final) on the removal and vt_committed, VtLink on vt_apply. The stage assignment above is not in code yet: no stage process runs any of these steps at a8b25016.

### XR record flags across stages
- **Where:**
  - xe/xe_rec.tl: layout at lines 11-27, flags at :73-79, xr_set_colf:115, xr_flags:110.
  - Writers: xe/xe_fe.tl xfe_t76:613 (HOT, kind and calldata offset at :839), xfe_flag:1444 (SENDER at :1513, :1524 in xe_fe_batch_recover:1486), xe/xe_adm.tl xad_refuse:737, xe_adm_one:840 (ADMIT at :989), xe/xe_in.tl xin_park:1512 (Wait at :1548), xin_wretry:1558 (final flags copied into the ring entry at :1609), xe/xe_src.tl xsv_v0_take:441, xe/xe_x3.tl x3_prep:645 (:714, :725, :788) and x3_walk:807 (:853).
  - Readers: xe/xe_kern.tl XE_XF_MASK and XE_XF_WANT at :156-157 (the gate at :652, :776), xe/xe_x4.tl x4_hot:319 (kind), x4_zhot:775, xe/xe_seal.tl:1679.
- **Owner:**
  - Front worker F until its ring publish.
  - Admission A while the record sits in the ring run, and for the verdict word after release while it is parked.
  - A again for the pool copy (xad_copyr).
  - L on the pool copy once a selection holds the ref: x3_prep completes v0-feed records, and L writes XR_SEEN_KID (line 3) before the kernel.
- **States (flags word, bits 32-63 of XR_COLF):**

| state | encoding |
|---|---|
| Staged | HOT (1) and kind (bits 4-7) and cd offset (16-27) for the hot shape; SENDER (2) once recovery succeeded |
| Undecided | refusal byte (8-15) = 0 and ADMIT = 0 |
| Parked | refusal byte = XadRej.Wait (xin_parked:1073) |
| Refused | refusal byte = XadRej code, ADMIT clear |
| Admitted | ADMIT (4) set, refusal byte 0; general tier: HOT and kind cleared (xe_adm.tl:999) |
| Kernel-eligible | (flags & 0xf000ff0f) == 7 and kind in {TRANSFER, MEMO} |
| Seen-kid / FP slot | word @252: seen kid when HOT, footprint slot or XR_FP_NONE otherwise |

- **Transitions:**

| from -> to | function | owner |
|---|---|---|
| raw -> Staged | xfe_t76:613, xe_fe_batch_recover:1486 | F |
| Staged -> Refused | xad_refuse:737 | A (into the producer's ring entry) |
| Staged -> Admitted | xe_adm_one:840 | A (entry and pool copy) |
| Staged -> Parked | xin_park:1512 | A |
| Parked -> Admitted or Refused | xin_wretry:1558 (xq_ent on a raw position, after the run's release) | A |
| pool copy -> completed | x3_prep:645, x3_walk:807 (only when x3_adm says not admission-complete) | L |

- **Invariants:**
  - One writer at a time (xe_rec.tl:8-9).
  - A verdict keeps every bit except ADMIT and the refusal byte (XAD_FLKEEP = 0xffff00fb, xe_adm.tl:183). 6abe707 fixed the old mask 0xfffefffb, which cleared the calldata offset's low bit, so a memo was read one byte early and the receipts root was wrong.
  - The producer reuses an entry only once it is decided and not parked (xe_in.tl:1134, xin_free).
  - The kernel runs only XE_XF_WANT records.
  - XR_SEEN_KID is written by L before the kernel runs.
- **Typed today:**
  - Every rewrite of the flags word stores a value of xe_rec.tl's @expand xr_colf_set, xr_colf_or or xr_colf_of, and a verdict's keep mask is read only by xe_adm.tl's @expand xad_vkeep (xad_refuse, xe_adm_one, xin_park; xin_wretry and xfe_flag rewrite too); scripts/lint-tree.sh refuses anything else outside the test and bench drivers (bugrev/xr_flags_raw_6abe707). Whole-word constructions keep xr_set_colf (front end, admission's pool copies, the v0 feed, x3's prep and walk). A compile-time grant list waits on tl0c: an @effect before @expand is error 60.
  - The ring run is XqBatch; the verdict code is not typed.
  - xin_wretry writes a released entry through xq_ent, outside XqBatch's RgFull: an ownership extension that no token shows.
  - SenderOk and AfOk type the node path's verdicts, not the XR flags word.
- **Proposed explicit form:**
  - Done for rewrites, by lint (above). Left: a compile-time grant list (@effect on an @expand function), and whole-word constructions (xr_set_colf) under it, which needs grants in the front end, the v0 feed, x3 and the shard code once Track B's writers land.
  - A parked-entry session `-> XrParked by xin_park; XrParked -> by xin_wretry_one; parks xin_wsv;` would make "parked and never decided" 124.
  - Keeping each verdict to one ring entry stays a run-time rule (refck_xein checks the verdicts).

### XQ rings, arenas, barriers and roles (xe_ring.tl)
- **Where:** xe/xe_ring.tl:
  - Ring: session XqBatch:570; xq_reserve:615, xq_slot:626, xq_put:699, xq_wbase:735, xq_putn:747, xq_pub:757, xq_peek:835, xq_at, xq_rbase:870, xq_rel:882, xq_wait:899, xq_room_wait.
  - Arena: xq_aput:958, xq_aw:994, xq_acopy:1007, xq_ar, xq_arel:1057.
  - Barrier: xq_barrive:1100, xq_bspin, xq_bawait:1149, xq_bstep:1197.
  - Role: xq_set_role:305; units XqP, XqC and XqB at :460-462 (xq_prod:466, xq_cons:480, xq_btok:494).
  - Wake: xq_kick:531, xq_sleep:551.
- **Owner:** the producer role writes HEAD (@0), its waiting flag (@192) and its counters. The consumer role writes TAIL (@64) and its sleep flag (@128). For a barrier, participant i writes its generation word (XQ_BP + 128 i), and participant 0 writes XQ_BREL (central kind).
- **States:**

| machine | states | encoding |
|---|---|---|
| ring batch | RgFree(n) -> published; RgFull(n) -> released | private xq_ph and xq_ct; shared HEAD and TAIL, monotonic u64 |
| arena span | reserved and head-published at once by xq_aput; bytes visible once the ring record carrying the offset is published; freed by xq_arel(e) | HEAD = reservation end (padding included) |
| barrier | participant at generation g | word i = g; central: BREL = g |
| process role | none (0), role r | MADV_WIPEONFORK page (xq_rp0); every fork's child starts at 0 |

- **Transitions:**
  - Reservation: xq_reserve, then xq_pub, which runs xo_sfence when NT stores are pending, stores HEAD, then xq_kick (fence unless XQ_O_NOFENCE, then reads the consumer flag and wakes).
  - Run: xq_peek, then xq_rel (stores TAIL, then xq_kick).
  - Arena: xq_arel(e) needs xq_ct <= e <= HEAD, else halts XQ_HALT.
  - Barrier: xq_barrive stores g, fences, then scans flags for g*32+i+1.
  - Role: xq_set_role halts when r = 0 or the role is already set.
- **Invariants:**
  - The payload is written before HEAD.
  - The sleep handshake is flag, fence, then reread of the low 32 bits.
  - The 200 us backstop bounds a lost wake. tests/conc has !deadlock xq_nofence_lost and the xq_mut_kick, xq_mut_arrive and xq_mut_release mutants.
  - A token never crosses a fork (118).
  - A barrier generation is < 2^59.
- **Typed today:** XqBatch, and XqP, XqC and XqB "until fork".
- **Still implicit:**
  - The arena span: xq_aput's offset is a plain u64, so publishing the ring record before writing the bytes compiles.
  - Arrive/await pairing on a barrier generation: xe_topo keeps g in a global, xn_bg (xe_topo.tl:1289).
- **Proposed explicit form:**
  - Arena span: `session XqSpan { -> AsRes by xq_aput; AsRes: xq_aw; AsRes: xq_acopy; AsRes -> by xq_aoff; }`, where xq_aoff is an inlined identity that yields the plain offset for the record. Probably byte-identical (cmp). A span never filled or handed on becomes 124.
  - Barrier generation: `-> BgArr by xq_barrive; BgArr -> by xq_bawait;`. It does not fit xq_bstep's poll loop (the token would be consumed only on a 1), so xn_phase_wait keeps xn_bg plus the mc_xtopo DST.

### XN topology lifecycle (xe_topo.tl)
- **Where:** xe/xe_topo.tl: session XnChild:660 (xn_live..xn_not_ours :673-678), xn_exit:682, xn_child:703, xn_start:756, xn_died:793, xn_supervise:842, xn_stop:902, xn_leave:928, unit XnMe:601 (xn_me:632, xn_need:643).
- **Owner:**
  - The supervisor (the parent, no role) writes XN_C_GO and XN_C_DEAD.
  - L writes XN_C_STOP.
  - Role r writes its counter block (XN_W_PID, XN_W_READY, XN_W_STATE, and so on).
- **States:**

| state | encoding |
|---|---|
| Forked | xn_pid[r] (parked), counter block empty |
| Up | XN_W_STATE = 1, XN_W_READY = 1 |
| Go | XN_C_GO = 1 |
| Stopping | XN_C_STOP = 1 |
| Left | XN_W_STATE = 2 |
| Reaped | xn_pid[r] = 0 |
| Dead | XN_C_DEAD = r, every other role killed |

- **Transitions:**

| from -> to | function | owner | guard |
|---|---|---|---|
| Forked -> Up | xn_child:703 | r | after pdeath, pin, xq_set_role, xm_attach |
| Up -> Go | xn_supervise:842 | supervisor | every READY = 1 |
| Go -> Stopping | xn_stop:902 | L | stores, fences, wakes; also runs xn_pool_stop |
| -> Left | xn_leave:928 | r | code 0 waits for STOP first |
| Left -> Reaped | xn_supervise (wait4) | supervisor | status 0 after STOP |
| any -> Dead | xn_died:793 | supervisor | exit before STOP, nonzero status, or deadline |

- **Invariants:**
  - Each role is forked once (xn_started).
  - A child forgets its siblings' pids (xn_not_ours).
  - Every exit of code that reaches xn_pid goes through xn_exit.
- **Typed today:** XnChild (parks, drain, callers, outlives) and XnMe. Not typed: the GO, STOP and DEAD latches and XN_W_STATE.
- **Proposed explicit form:** the latches are monotone 0 -> 1 words. A token buys little there; keep the mc_xtopo DST (!assert xn_go_nowake, !deadlock xn_died_nokill, xn_topo_die_*, xn_full_die_*). Cheapest static guard: mark the role entry `@after(xn_child)` (path property 132) on the first ring or pool use in the role's main.

### XN shard pool: command and done words (XnEpoch, XnBlock)
- **Where:** xe/xe_topo.tl: pool layout :124-129, xn_wait1:1126, xn_post:1159, session XnEpoch:1209, session XnBlock:1221, xn_tok:1228, xn_epoch_wait:1241, xn_epoch_begin:1254, xn_phase_a:1295, xn_phase_wait:1307, xn_epoch_end:1317, xn_blk_post:1326, xn_blk_wait:1343, xn_blk_join:1363, xn_pool_stop:1381.
- **Owner:**
  - L writes the command line: @0 gen, @8 block, @16 base, @24 n, @32 kind (0 run, 1 stop).
  - Shard k writes its done generation @XN_PL + 128k and its sleep flag @+64.
  - L's sleep flag lives @XN_PLL.
- **States:**

| side | state | encoding |
|---|---|---|
| L | Posted(g) | XnPosted token = (role << 56) \| g; xn_pgen = g |
| shard | Own | XnShOwn = (role << 56) \| g; xn_lgen = g |
| shard | Merge | XnShMerge; phase-A generation in the xn_bg global |
| shard | Done | done word = g |
| pool | Stopped | kind = 1; xn_epoch_begin returns 0 |

- **Transitions:**
  - xn_blk_post: L writes block, base, n and kind = 0, then xn_post(gen) (store, xo_fence, scan sleep flags == off+1, wake).
  - xn_epoch_wait and xn_epoch_begin: the shard checks gen == lgen+1, else xn_wrong halts XN_HALT.
  - xn_phase_a (xq_barrive), then xn_phase_wait (xq_bstep), then xn_epoch_end (xn_post of the shard's done word).
  - xn_blk_wait, then xn_blk_join, which halts when any done < g.
- **Invariants:**
  - At most one block in flight. This is checked at run time only: a second post before the join gives the shard gen = lgen+2, and the shard halts.
  - Payload before gen.
  - xn_wait1's flag = off+1, fence, reread, then a futex with XN_TMO 200 us.
  - A token's high byte names the role that minted it (xn_tok).
  - DST: tests/conc xn_pool*, plus the planted !deadlock xn_post_nofence and xn_post_flag.
- **Typed today:** XnEpoch and XnBlock.
- **Still implicit:**
  - xn_pool_stop bumps gen with no XnBlock token, so a stop while a block is posted and not joined compiles.
  - xn_bg is out-of-token state.
  - "Join before the next post".
- **Proposed explicit form:**
  - `XnPosted -> by xn_pool_stop_posted`, or have xn_pool_stop take a joined proof (`sealed XnJoined = xn_blk_join`).
  - The single-flight rule as `parks xn_blk1` (a 1-slot table): a second post while it is parked is a store outside the transitions (122).
  - Zero-cost for the node, because only tests call the pool.

### XH pool rounds and steps (xe_pool.tl, under xe_par)
- **Where:** xe/xe_pool.tl:
  - Words at :33-48.
  - Setup and waits: xh_open:97, xh_child:119, xh_own:144 (unit XhOwn:138), xh_until:163, xh_wake_sh:193.
  - L's side: session XhRound:216 (xh_post:226, xh_gather:243, xh_release:256, xh_finish:264, xh_stopped:269).
  - Shard side: session XhTurn:275 (xh_take:282, xh_mark:302, xh_arrive:315, xh_rest:324).
  - Stop and death: xh_stop:340, xh_alive:362.
- **Owner:**
  - L writes EPOCH, OP, ARG, GO, DEC, LSLP and LWAIT.
  - Shard s writes its line: DONE, SLP, PID and WAIT.
- **States:**
  - Step k of epoch e is the value 16e + k, with k = 1..4 in xe_par and 15 = rest. Words are never reset; readers compare with >=.
  - The round token is the epoch; the stop is OP = XH_OP_STOP, and xh_take returns 0 for it.
- **Transitions:**

| step | function | owner | what it does |
|---|---|---|---|
| post | xh_post | L | args, OP, EPOCH, wake |
| take | xh_take | shard | waits EPOCH >= last+1 |
| arrive | xh_arrive | shard | xh_mark(DONE = step: store, fence, wake when LSLP == s+1), then waits GO >= step and reads DEC |
| gather | xh_gather | L | waits every DONE >= step |
| release | xh_release | L | DEC, then GO |
| finish | xh_finish | L | gathers step 15 |
| rest | xh_rest | shard | marks 15 |

- **Invariants:**
  - DEC is written before GO.
  - L posts no new epoch before every shard rests (xh_rest's comment).
  - A dead worker halts L: e266a83 #891 added xh_alive, a wait4(WNOHANG) after each nap in L's gather. tests/conc has !crash xh_worker_death, _naps and _w2.
  - The no-fence mutants: !deadlock xh_wake_nofence, xh_mark_nofence.
- **Typed today:** XhRound, XhTurn and XhOwn. Not in docs/TYPESTATE.md's table.
- **Still implicit:**
  - The step order (gather k before release k, k increasing; xh_gather and xh_release are uses, so any order compiles).
  - xh_pids is a plain table with no parked session.
- **Proposed explicit form:**
  - `session XhWorker { -> XhwLive by xh_forked; XhwLive -> by xh_reap; parks xh_pids; drain xh_exit; outlives; }` (#518 class). Small text growth; no validator effect, since xe_pool is not linked there.
  - Step order: per-step states `XhLive -> XhG1 by xh_gather1; XhG1 -> XhR1 by xh_release1 ...` would fix xe_par's 4 steps statically, but costs a function per step. Cheaper: keep the mc_xh and mc_xy DST.

### XY parallel kernel phases (xe_par.tl, Track B)
- **Where:**
  - xe/xe_par.tl: phase description at :13-83.
  - Shard loop: xy_worker:1515. Leader: xy_par:1833.
  - Phases: xy_begin:877, xy_ph_route:947, xy_ph_a:976, xy_ph_m:1084, xy_lead_decide:1653, xy_ph_b1:1402, xy_lead_deferred:1704, xy_ph_b2:1454, xy_ph_end:1470, xy_lead_close:1736.
  - Pool: xy_open:1589, xy_close:1646.
- **Owner:** shards 1..P-1 and L (shard 0) each run route, A, M, B1 and B2 on their own stripe. Only L decides, runs the deferred seen operations and the close.
- **States:** steps of the XhRound (1 after route, 2 after A, 3 after M with DEC = flag, 4 after B1, 15 rest). A flagged round (DEC != 0) skips B1 and B2 and leaves the committed state untouched.
- **Invariants:**
  - Route, A and M write no state: only private maps, lists, result cells and the debit/credit cells, which are zeroed before the round ends.
  - Only the owner shard writes an account's debit and credit cells.
  - A shard's lists are published in its arena header before its barrier.
  - Every eviction is done before any insert (B1 before B2).
  - L's deferred ops run between the barriers: !race xy_def1_early.
  - The xy_mut1-3 mutants are caught by the DST.
- **Typed today:** only through XhRound and XhTurn (the steps). The phase order is code order in xy_worker and xy_par.
- **Proposed explicit form:** @after path properties, which need no new code: xy_ph_a `@after(xy_ph_route)`, xy_ph_m `@after(xy_ph_a)`, xy_ph_b1 `@after(xy_ph_m)`, xy_ph_b2 `@after(xy_ph_b1)`. Byte-identical; uses 4 of AF_T = 32. The barrier between phases and "B only when DEC == 0" stay DST (mc_xy).

### X3 proposal and cache flags (TL_XE=3)
- **Where:** xe/xe_x3.tl:
  - Variables :219-241.
  - x3_hot:2143 (x3_valid cleared at :2188, x3_live = 1 at ~:2268, kernel xe_tx1 at :2420, x4_hot at :2503), x3_drop:1403, x3_ring_need:1602, x3_order:2516, x3_keys:2066.
  - x3_arm_on:2623, x3_arm_off:2634, xe_hot_put:2913 (x3_jset = 1 at :2963).
  - x3_after:3126, x3_after1:3172, x3_sealed:3232.
  - Callers in xe/xe_pipe.tl: :730, :733, :830, :858, :865, :1344, :1348.
- **Owner:** L only (a private copy per process). The arenas it guards are xe_mm.
- **States:**

| flag | meaning |
|---|---|
| x3_valid, x3_tag | the arenas are block tag's post-state |
| x3_live | this proposal keeps the cache |
| x3_arm | the next xe_hot_put writes the segment |
| x3_jset | xe_hot_put ran in this execution |
| x3_ep | fill epoch; a bump stales every cell |
| x3_vm | verifying a peer's block |

- **Transitions:**

| step | function | effect |
|---|---|---|
| entry | x3_hot | valid -> 0; parent != tag -> x3_drop (ep+1); live = 1 after the fills; a failed revert undo -> live = 0 |
| each round | x3_arm_on | arm = live, jset = 0 |
| emit | xe_hot_put | arm 1 -> 0, jset = 1 |
| round end | x3_arm_off | arm = 0 |
| after | x3_after(ok) | runs x3_senders, x4_fin, x3_after1 (failure -> live = 0) and x4_take |
| seal | x3_sealed(ok) | live && ok -> tag = digest, valid = 1; live = 0 always |

- **Invariants:**
  - The cache is valid only for a sealed parent.
  - The segment is written once per execution round (xpp_exec_once runs up to XPP_ROUNDS times).
  - x3_after runs once, after the last round.
  - xpp_busy keeps TL_XE_VERIFY off during a proposal.
  - Run-time canaries: TL_XE3_CANARY=1 and =2.
- **Typed today:** none. XeBlock types the surrounding pipeline only.
- **Proposed explicit form:**
  - Ghost tokens, which are erased and so byte-identical, as with TxJournal: `session X3Prop { -> X3Live by x3_hot; X3Live -> X3Aft by x3_after; X3Aft -> by x3_sealed; }`. The tokens ride as ghost parameters of xe_exec_run's XeExecuted and xe_seal_block, so x3_sealed without x3_after is a compile error.
  - x3_arm and x3_jset cross node/import.tl's imp_execute, so they stay run-time (canaries).

### X4 L <-> Z sealer request/answer (TL_XE=4)
- **Where:**
  - xe/xe_x4.tl: words at :61-99, x4_start:221, x4_wait:269, x4_post:291, x4_hot:319, x4_put:396, x4_leave:425, unit X4Fin:468, x4_fin:469, x4_take:524, x4_sealed:553, x4_zserve:932, x4_zmain:1070.
  - Callers: xe_x3.tl:2503, :2967, :3131, :3133, :3233; xe_nb.tl:1659.
- **Owner:** L writes REQ (@0), OP, BLK, H, N, BF, FEE, TXR, USED, LAG, FM, TOK and the refs (@4096). Z writes DONE (@64), ERR, ZNS, ZN, RR, TR and BL.
- **States:**

| side | state | encoding |
|---|---|---|
| L | Idle | x4_on = 0 |
| L | HotPosted | x4_on = 1; x4_fin = 1 when n == h |
| L | FinEarly | x4_early = n |
| L | FinPosted | x4_fin returned t0 != 0 |
| L | Taken | x4_tk = 1, cleared by x4_sealed |
| Z | per request | DONE = q |
| Z | block built | x4_zblk |

- **Transitions:**

| step | function | guard or effect |
|---|---|---|
| hot | x4_hot | first waits for the previous answer when DONE != seq; payload, OP, then REQ (x4_post); wake |
| leave | x4_leave | only when x4_on, !x4_fin, x3_jset and no skipped tx; posts FIN without waiting for the HOT answer |
| fin | x4_fin | x4_on -> 0; posts FIN unless early or the HOT post was also FIN; halts X4_HALT on a mismatch |
| take | x4_take(X4Fin) | waits DONE == seq; ERR != 0 halts |
| Z serve | x4_zmain | reads REQ (futex on the value), rereads REQ, x4_zserve (a FIN for an unbuilt block builds HOT too), answer words, then DONE, wake |

- **Invariants:**
  - FIN's payload (refs >= h, N, USED) is disjoint from HOT's, so a FIN may overwrite while Z serves the HOT.
  - OP is stored after the payload, so Z reading OP = FIN sees N final.
  - x4_wait polls wait4(x4_pid) every 64 naps; a dead Z means exit 91.
  - X4_STOP is never posted (no caller): Z ends only with L (xo_pdeath).
  - x4_pid is not parked in a session.
  - 3ef8170: Z must not use L's bloom cache (imp_bm_skip).
  - DST: none in tests/conc. The run-time checks are TL_XE4_CANARY=1/2 and TL_XE4_LAG.
- **Typed today:** X4Fin (a minted unit; x4_take only takes x4_fin's answer).
- **Proposed explicit form:**
  - `session X4Child { -> X4Live by x4_live; X4Live -> by x4_park; parks x4_pid1; drain ...; outlives; }` to fold Z into the px_exit drain (#518 class). Not byte-identical: the drain adds calls.
  - HOT -> FIN ordering: x4_fin `@after(x4_hot)` is meaningful only if after.tl follows xe_exec_run -> x3_hot and x3_after; otherwise DST.
  - Recommend an mc_x4 harness: a FIN posted mid-HOT, Z dying, the previous answer unread.

### XeBlock pipeline v0 and the finalization table (xe_pipe.tl)
- **Where:** xe/xe_pipe.tl: session XeBlock:501, xe_sel_take:546, xpp_exec_once:696, xe_exec_run:825, xe_seal_block:987, xe_fin_keep:1217, xe_fin_poll:1143, xe_fin_note:531, xfn_find:1072, xfn_take:1084, xfn_fin:1112, xfn_back:1124, xg_propose1:1302.
- **Owner:** L only.
- **States:**
  - Block: XeSelected, XeExecuted and XeSealed (tokens).
  - Table entry i: Free (xfn_on = 0), Kept (xfn_on = 1, xfn_fz = 0), Noted final (xfz = 1, TL_XE_MULTI), then Freed (xfn_fin -> xe_src_fin) or Back (xfn_back -> requeue).
  - Ref ownership: xpp_own[r] = the entry's id.
- **Transitions:**
  - xe_fin_keep: Free -> Kept. It first sends back the same digest's old entry, the lowest entry when the table is full, and entries whose refs the ring is about to overwrite.
  - xe_fin_poll: the tip's chain -> Freed; not an ancestor of the parent -> Back.
  - xe_fin_note: Kept -> Noted final.
  - Failure: xe_exec_run 0 or xe_seal_block 0 -> xpp_back_all.
- **Invariants:**
  - A ref is held by at most one entry (xpp_own).
  - An entry is freed or sent back exactly once (xfn_take clears xfn_on).
- **Typed today:** XeBlock (listed in docs/lifecycle.list, absent from TYPESTATE.md's table); xpp_header and xe_exec_run are @after(pr_fee_own).
- **Still implicit:** the xfn table and the x3_sealed placement between seal and keep.
- **Proposed explicit form:** `session XfnEntry { -> XfKept by xfn_put; XfKept -> by xfn_fin; XfKept -> by xfn_back; parks xfn_on; }`, with peeks like VtSlot's. It adds a branch at the peek sites, so it is not byte-identical and needs a bench A/B.

### Per-transaction work by stage (for fusion)
| stage | function | proc | record lines and fields touched |
|---|---|---|---|
| decode | xe/xe_fe.tl xfe_t76:613 | F | writes lines 0-3, flags HOT, kind, cd |
| hash | xe_fe_batch_hash:1464 | F | XR_HASH (line 1) |
| recover | xe_fe_batch_recover:1486 | F | XR_SENDER (line 3), flags SENDER |
| replay and seen key | xe_fe_batch_seen:1535 | F | XR_REPLAY, XR_SEEN (line 2) |
| admit | xe/xe_adm.tl xe_adm_one:840 | A | reads lines 0-3; flags, idx and cols (line 0); pool copy |
| select | xe_pipe.tl xe_sel_take:546 | L | XR_GAS, XR_LEN |
| prep (v0 feed) | xe_x3.tl x3_prep:645, x3_walk:807 | L | the same fields as F and A, on the pool copy |
| fill | x3_pf_block:1101, x3_acc:934, x3_bal:999 | L | reads idx and cols (line 0); writes the cache record x3_ar |
| ring need | x3_ring_need:1602 | L | reads XR_SEEN; writes the x3_tsp row |
| kernel | xe/xe_kern.tl xe_tx1:1117 | L | line 0, XR_VA, XR_SEEN_KID; result cell and write set |
| order | x3_order:2516 | L | refs only |
| keys | x3_keys:2066 | L | x3_tsp row (ring slot and evicted seen keys) |
| emit | xe_hot_put:2913 (x3_put_bal:2665, x3_put_nonce:2747; receipts x3_tail:2825 unless TL_XE=4) | L | cells, x3_tsp row, line 3 and raw memo for receipts |
| Z receipt | xe_x4.tl x4_zhot:775 | Z | flags kind and cd, line 3, raw bytes |
| root leaf | xe/xe_seal.tl xsl_val:1658 (Z receipts and txroot; L xpp_txroot:874) | Z, L | raw bytes |

Fusion candidates:
- Kernel, keys and emit share the x3_tsp row.
- Fill, ring need and kernel share line 0 and the seen cells.
- Z's receipt and its root leaf share the raw bytes that x3_walk already read.

### Open questions
- A second xsg_drop should keep both abandoned ranges (a fix is in flight): C_DROP and C_DROPTO hold only the last drop. After "drop 5 to 3", then "drop 7 to 6", epoch 4 counts as abandoned in xsg_wait_free only if every stage marked it done.
- SEALED then DROPPED is legal: a sealed block is still abandoned when consensus never finalizes it. COMMIT has no word yet and lands with the finalize stage; XsgSlot's XsgSealed ends are then drop and commit.
- xsg_wait_done gets xsg_alive's dead-process check, as xe_pool got in e266a83 (in flight); x4_wait already has one.
- Z's pid is to be parked in a session drained by px_exit (X4Child), rather than posting X4_STOP.
- Does after.tl follow a path property across caller chains (x3_hot -> x4_hot vs x3_after -> x4_fin)? If not, X4's order needs an mc harness.
- Is xin_wretry's write into a released ring entry (through xq_ent) meant to stay outside XqBatch? A typed "verdict lease" would make it explicit.

## Transaction lifecycle: implicit state machines (intake to RPC store), at main 3c2d60a0

Scope: one transaction from the RPC (xe front workers and today's path) through admission, the leader's pool and queue, execution, seal, finalization, the kept hashes and receipts, the RPC store, and its removal. Paths are under src-tl/. "Ghost" below means a tl0c ghost parameter (erased; TxJournal's form), "peek" a DwPeer/VtSlot-style start that returns slot + 1 or 0.

Not on main at 3c2d60a0: `xe/xe_fin.tl` and `TL_XE_FIN_W` (the RPC filer), so the POSTED/FILED states are described only as the order the current single-process store already follows (`RpcSlot` below). `XIN_R_FWD` does not exist: forwarding is the refusal code `XadRej.Fwd`. `xe/xe_pool.tl` is the parallel kernel's shard pool (sessions `XhRound`/`XhTurn`), not the admission pool: the pool slots live in `xe/xe_adm.tl`, `xe/xe_in.tl` and `xe/xe_src_adm.tl`. The "kept tx hashes ring" `mp_hx` is a one-block cache, not a ring of FREE/FILLED/TAKEN cells, and the receipts ring has no USED state and evicts round-robin, not by age (both below).

### Decodes and hashes per transaction

Own block, one transaction, from `eth_sendRawTransaction` to the RPC store. D = an RLP decode of the transaction, H = keccak256 of its EIP-2718 bytes (the tx hash).

xe hot path (STATE_FILES=xe, TL_XE_SRC=1, admission in its own process, TL_XE=3):

| stage | D | H | other | where |
|---|---|---|---|---|
| front worker stage | 1 (hex, one RLP walk, hot shape) | 0 | | `xe/xe_fe.tl:1355 xe_fe_stage` |
| front worker batch | 0 | 1 | signing hash (keccak), 1 ecrecover (batched), replay hash and seen key (2 keccak) | `xe/xe_fe.tl:1456 xe_fe_batch` |
| admission | 0 | 0 | record and raw bytes copied into the slab | `xe/xe_adm.tl:840 xe_adm_one` |
| leader, hot segment | 0 | 0 | the kernel reads the XR record | `xe/xe_pipe.tl:825 xe_exec_run` (`x3_hot`) |
| leader, general segment (refs not hot only) | 1 per round, up to XPP_ROUNDS | 0 | sender hints from the records (`xpp_hints`) | `xe/xe_pipe.tl:696 xpp_exec_once` (`vt_decode` at :704) |
| seal, fast path | 0 | 0 | tx trie over the raw bytes (`xpp_txroot`), header keccak; `xe_seal_keep` copies `XR_HASH` | `xe/xe_pipe.tl:987 xe_seal_block`, :925 |
| seal, slow path (dirty or vt_self_check) | +1 whole block | | verified as a peer's | `xe/xe_pipe.tl:1045` |
| finalize | 0 (fallback 1) | 0 (fallback 1) | `mp_seen_kept`, else `xe_fin_hx` from the records, else `vt_decode` + `mp_txh` | `node/voter.tl:2296-2307` |
| RPC store | 1 lazy (header and tx list; `dec_txl` per tx only without kept receipts) | 0 if `rs_hx_has`, else 1 | senders from `imp_senders` when receipts are kept; fee payer hash and recover for a 0x76 with a fee payer | `node/rpc.tl:422 rpc_after_block`, `rs_txh` :375 |

Minimum on the hot path: 2 decodes (stage, RPC store) and 1 tx hash. A general record (a 0x76 the hot shape does not take, or gossip) adds the leader's `vt_decode` per execution round.

Today's path (split validator, TL_SPLITVAL=1):

| stage | D | H | other | where |
|---|---|---|---|---|
| front worker | 1 (`pl_decode`) | 1 | `recover_sender` (sighash, ecrecover), `af_wpre` | `node/rpc_pool.tl:3598-3601 rfr_dispatch`, `node/rpc_fw.tl:470 fw_sender` |
| mempool process admission | 1 (`pl_decode`) | 0 (`pl_hash_in` copies the entry's) | sender from the entry (`pl_rec_take`); validation executes it (`af_admit` or `pl_exec`) | `node/rpc_pool.tl:2777 pl_admit`, `node/val_rpc.tl:585,595` |
| consensus process intake | 0 | 0 (`mp_hh_pre`) | | `node/spv.tl:161 spv_take` -> `mp_add` |
| recovery worker | 1 (`vt_decode_tx`) | 0 | recovery unless the job carries the sender (+58), `rcw_cls` (replay hash) | `node/propose.tl:2183 rcw_one` |
| classify | 0 with an AdmOk, else 1 | | | `node/propose.tl:962 pr_classify`, `node/admok.tl:160 ak_admit` |
| build | 1 (block) | | | `node/propose.tl:2772 pr_build` |
| seal | 1 (lazy unless the body is checked) | 0 (`pr_hx_seal` copies `mp_h`) | | `node/propose.tl:2964`, `node/pr_hx.tl:32` |
| finalize | 0 | 0 | `mp_seen_kept` | `node/voter.tl:2300` |
| RPC store | 1 lazy | 0 or 1 | in the split validator `vt_committed` posts the block to the mempool process (`spv_post_block`, `node/val_rpc.tl:978`), whose `mp_hx` is not the consensus process's | `node/rpc.tl:422` |

Today's path decodes a transaction 6-7 times and hashes it once or twice. The decoded record a fusion would carry exists today only on the xe path (the 256-byte XR plus raw bytes in the slab), and only until `xe_fin_poll` frees its ref; the RPC store decodes again from the block's bytes.

### XrVerdict: a record's verdict in its flags word
- Where: `xe/xe_rec.tl:73-77` (XR_F_HOT 1, XR_F_SENDER 2, XR_F_ADMIT 4, kind bits 4-7, calldata offset bits 16-27), `xe/xe_adm.tl:183 XAD_FLKEEP`, :185 `enum XadRej`, :737 `xad_refuse`, :840 `xe_adm_one`, :1564 `xe_adm_unref`; `xe/xe_in.tl:1359 xin_drain1`, :1512 `xin_park`, :1558 `xin_wretry`, :1659 `xin_dup`, :2104/2120 `xin_fwd_has`/`xin_fwd_note`, :935 `xin_fw_ready`, :1017 `xin_fw_answer`.
- Owner: front worker F writes the record (hot, sender bits); admission A (its own process, or the consensus process with TL_XE_ADM_PROC=0) writes the verdict; F reads it.

| state | encoding (flags = XR_COLF bits 32-63) |
|---|---|
| staged | in F's ring, bits 2 and 8-15 zero |
| waiting (parked) | code 16 (`XadRej.Wait`), the record copied to A's parked table |
| admitted | XR_F_ADMIT set, code 0 (general tier: XR_F_HOT and kind cleared, :991) |
| refused, answered here | code Dup, Full or Incl |
| refused, to today's path | any other code (Fwd, Seen, Bal, Gas, ...) |

| from -> to | function | owner | guard |
|---|---|---|---|
| staged -> refused | `xad_refuse` (from `xe_adm_one`'s checks, `xin_drain1` Fwd/Dup, `xin_dup`'s Seen/Incl rewrite) | A | first failing check |
| staged -> admitted | `xe_adm_one` tail (:989) | A | every check, a free slot and probe cells |
| staged -> waiting | `xin_park` (:1548) | A (own process) | `xsn_unk == 1` after `xe_adm_one` (balance cell not published), or an earlier record of its sender bucket parked |
| waiting -> admitted/refused | `xin_wretry` store of the whole COLF word into the ring entry (:1609) | A | cell now known; `xe_adm_one` again |
| refused -> refused (code changed) | `xin_dup` (Dup -> Seen or Incl; Seen -> Incl) | A | expiry window, seen value known (`xsn_sunk == 0`); with the key's seen cell lost (`xsn_sunk == 1`, 577300f) the code stays Seen, so the record goes today's path rather than becoming Incl |

- Invariants:
  - A verdict rewrite keeps every flag but bit 2 and bits 8-15 (`XAD_FLKEEP` = 0xffff00fb). 6abe707 fixed a mask that cleared bit 16 (the calldata offset's low bit), so a transferWithMemo at an odd offset read its memo one byte early and the receipts root was wrong.
  - A waiting record's code is changed only by `xin_wretry`, after `xq_rel` already released the run, so A writes a released ring entry. This is safe only because F never reuses a position whose code is Wait (`xin_fw_answers`'s free loop, :1137). `xo_fence` comes before `rfr_wake` (:1634).
  - `XadRej.Wait` is never passed to `xad_refuse`. Its counter index would alias `xad_n_ref[0]` (16 & 15). A refusal decided again takes its count back (`xe_adm_unref(XadRej.Acct)`).
  - A sender's records are decided in arrival order: a record whose bucket has a parked record parks behind it (`xin_drain1` :1402).
  - A repeat of a transaction today's path took goes there again (`xin_fwd_note` remembers every code except 0, Dup, Full and Incl), so its answer stays `pl_admit`'s.
- Typed today: nothing on the word itself. `GasReady` covers the facts F stages with. `XqBatch` covers the ring's reserve, publish, peek and release, not what is written into a released entry. `@refines(rfxi_ref_admit, rfxi_abs_intake)` ties `xe_adm_one` and `xin_drain1` to the run-time reference model (tests/refck_xein.tl).
- Proposed explicit form: inside A, a ghost session per record, erased and so byte-identical (watch the register-choice caveat: ghosts count toward rc_np):
  ```
  session XrDecide {
      -> XrStaged by xin_rec_at;        // the peeked run's record
      XrStaged -> by xad_refuse;
      XrStaged -> by xad_pooled;        // xe_adm_one's admit tail
      XrStaged -> XrWait by xin_park;
      XrWait -> by xin_verdict;         // xin_wretry's store into the entry
  }
  ```
  `xe_adm_one` takes the XrStaged, so a path that returns without a verdict is 124 and two verdicts are 123. Ending the token at `xin_park` by hand (not parking) is 124. On F's side the rule "never free a Wait position" crosses processes, so it needs a run-time check: an assert in `xin_fw_try` that the position it reserves is not Wait (one load and a branch, not byte-identical), plus a DST case that parks and closes the connection.

### XadSlot: an admission pool slot (free -> pooled -> ready ring -> leader -> fin ring -> free)
- Where: `xe/xe_adm.tl`: `xad_fs`/`xad_nf` free stack, `xad_live[ref]` (0 free, else the debit key, `XAD_DKG` for `xe_adm_put`'s), `xad_rdq`/`xad_lq` ready and requeue FIFOs; :840 `xe_adm_one`, :1021 `xe_adm_put`, :1069 `xad_free`, :1102 `xe_adm_drop`, :1109 `xe_adm_fin`, :1123 `xad_pop1`, :1155 `xe_adm_requeue`, :1526 `xe_adm_part`. `xe/xe_in.tl:1334 xin_ready`, :1304 `xin_fins`, :1706 `xin_mfeed`, :2261 `xin_lready`, :2276 `xin_lown`, :2284 `xin_lfree`, :2295 `xin_lref`. `xe/xe_src_adm.tl`: `xsa_st[ref]` (0 admission's, 1 READY, 2 OUT), `xsa_try`, :144 `xsa_pump`, :229 `xsa_pop`, :246 `xsa_requeue`, :286 `xsa_retry` (XSV_TRIES 3, `xe/xe_src.tl:52`), :256 `xsa_drop`, :112 `xsa_give`, :73 `xsa_flush`, :300 `xsa_fin`. `xe/xe_pipe.tl:546 xe_sel_take` (pop, gone, held), :1112 `xfn_fin`, :1124 `xfn_back`.
- Owner: A owns slots 0..xin_alo (`xe_adm_part(0, xin_alo, 0, XIN_FPA)`, `xe/xe_in.tl:546`); the consensus process L owns the top XIN_GEN (16,384; fewer with TL_XE_GEN) for general records. L alone writes `xsa_*`. `xpp_own` has a cell for every ref up to XAD_PMAX: a ref without one is never freed or requeued from a sealed-block entry.

| state | encoding |
|---|---|
| free | on A's (or L's) `xad_fs`; `xad_live[ref] == 0` |
| pooled, ready | `xad_live != 0`, ref on `xad_rdq` (or `xad_lq`) |
| on the ready ring | a u32 word between the ring's head and tail (`xin_rq`) |
| leader ready | `xsa_st[ref] == 1`, on `xsa_q` |
| out (in a block being built or sealed) | `xsa_st == 2`; in `xpp_refs`, or in a sealed block's entry (`xpp_own[ref] = id`) |
| given back | `xsa_st == 0`, word on `xsa_pr` (bit 31 XIN_FINC finalized, else dropped) |
| on the fin ring | a u32 word on `xin_fq` |

| from -> to | function | owner | guard |
|---|---|---|---|
| free -> pooled | `xe_adm_one` :986 / `xe_adm_put` :1029 | A / L | `xad_nf > 0` |
| pooled -> ready ring | `xin_ready` (`xe_adm_pop` into `xq_slot`) | A | ring room |
| ready ring -> leader ready | `xsa_pump` -> `xsa_push` | L | `xsa_st == 0` |
| L's own general -> leader ready | `xin_lready` -> `xsa_lpush` | L | ref ≥ xin_alo |
| ready -> out | `xsa_pop` | L | `xsa_st == 1` (stale queue cells skipped) |
| out -> ready (head) | `xsa_requeue` (deferred, deadline cut :755, held :626, `xpp_back_all`, `xfn_back`) | L | `xsa_st == 2` |
| out -> ready (tail) / dropped | `xsa_retry` | L | `xsa_try < XSV_TRIES` |
| out -> given back | `xsa_give` via `xsa_fin` (finalized, gone :607) or `xsa_drop` (+`xsa_unpool`) | L | `xsa_st == 2` |
| given back -> fin ring / free | `xsa_flush`: L's own refs freed (`xin_lfree`), A's sent (counted per shard, `xsa_sent`) | L | ring room |
| fin ring -> free | `xin_fins` -> `xe_adm_fin` -> `xad_free`; with XIN_FINC the seen value is put first (`xsn_kv_put`, :1324) and the debit held against the sender's cell (`xsn_fin`) | A | `xad_live != 0` |

- Invariants:
  - A ref < xin_alo is pooled and freed only by A, and one ≥ xin_alo only by L (`xin_lown`). This holds only through `xe_adm_part`'s disjoint stacks; `xad_free` does not check the range.
  - Each pooled ref is given back exactly once. `xad_free` silently skips a ref that is not pooled (returns 1), so a double give is invisible.
  - A ref in a live sealed-block entry stays OUT with its record unchanged until `xfn_fin` or `xfn_back`. `xe_fin_hx` reads those records' XR_HASH (#783), and `vt_fin_ovl` calls it before `xe_fin_note` (`node/voter.tl:2301, 2310`).
  - When A frees a finalized ref whose block its sender's cell may not show (the cell's fill stamp, L's count of fin words sent to that shard when it read the state, is at most the word's index), A holds the debit against the cell (`xsn_fin`, `xsn_fin_off`) until a fill stamped past the word; so A never drops a pending debit the cell does not show yet. L no longer reads senders again at the flush.
  - A finalized ref's seen value is in A's seen table before its pending cell goes (`xin_fins`: A writes both, nothing in between).
- Typed today: `XeBlock` (`xe/xe_pipe.tl:501`) types the block (selected, executed, sealed, kept), not the refs in it. The rings are `XqBatch` with `XqP`/`XqC` units.
- Proposed explicit form: per process, peeks over the existing state tables. The existing guards (`xsa_st[r] != XSA_OUT`, `xad_live[ref] == 0`) become the peeks, so the code stays near-identical (DwPeer cost one page):
  ```
  session XlRef {                  // L, xe_src_adm.tl
      -> XlReady by xsa_ready_of; -> XlOut by xsa_out_of;
      XlReady -> by xsa_pop1;
      XlOut -> by xsa_requeue; XlOut -> by xsa_retry; XlOut -> by xsa_give;
      parks xsa_st;
  }
  session XaSlot {                 // A, xe_adm.tl
      -> XaLive by xad_live_of;
      XaLive -> by xad_free;
      parks xad_live;
  }
  ```
  A store into `xsa_st` or `xad_live` outside the steps is then 122. "Exactly once across the rings" and the part split cross processes: check them at run time with a counted assert in `xad_free` (a ref outside this process's part, or not live, counts as a fault, which DST fails on) and the audit `xsa_live() == pooled - L's`.

### XinPos: a front worker's ring position (staged -> published -> decided -> answered -> free), and the held list
- Where: `xe/xe_in.tl`: `xin_next`, `xin_free`, `xin_ab[p]` (answered or gone today's path), `xin_bk[p]` (held), `xin_hc`/`xin_hp` (staged order, `xin_hn`), `xin_bc`/`xin_bp` (held list, `xin_nheld`); :795 `xin_fw_try`, :868 `xin_fw_flush`, :922 `xin_decided`, :1073 `xin_parked`, :1082 `xin_held`, :935 `xin_fw_ready`, :1017 `xin_fw_answer`, :1102 `xin_fw_answers`, :1147 `xin_fw_held`, :1176 `xin_fw_closed`. `node/rpc_fw.tl:1258 fw_answer_conn`, :1207 `fw_answer_head`.
- Owner: F (one front worker), except "decided", which A sets by advancing the ring's tail.

| state | encoding |
|---|---|
| staged | `xin_next > p`, record in xe_fe's batch (`xe_fe_count`), queued on the connection with flag 8 |
| published | `xq_pub` head passed p |
| decided | tail passed p (`xin_decided`) and code != Wait |
| parked | tail passed p and code == Wait (`xin_parked`) |
| held | decided-not-answered behind a parked record: `xin_bk[p] = 1`, on the held list |
| answered | `xin_ab[p] = 1` (answered, sent today's path, or its connection closed) |
| free | `xin_free > p` |

| from -> to | function | guard |
|---|---|---|
| -> staged | `xin_fw_try` | `xin_next - xin_free < XIN_N`, hot shape, pool not nearly full (else answered "txpool is full" at once) |
| staged -> published | `xin_fw_flush` (`xe_fe_batch`, `xq_reserve`/`xq_pub`) | ring room |
| published -> decided/parked | A's `xin_drain1` `xq_rel` | |
| parked -> decided | A's `xin_wretry` | |
| decided -> answered | `xin_fw_answer` (admitted or Dup/Full/Incl) or `xin_fw_ready`'s hand-over to today's path (`xin_ab = 1`, then `pl_admit` answers) | first pending request of its connection |
| decided -> held -> answered | `xin_fw_answers` (sets `xin_bk`), `xin_fw_held` | `xin_held` |
| any -> answered | `xin_fw_closed` (from `fw_close`) | connection closed |
| answered -> free | `xin_fw_answers`'s free loop (:1137) | answered, not held, decided, not parked; in order |

- Invariants: a position is reused only after it is freed, which keeps the ring's records valid after A released them. Answers go out in order per connection (FrontReq's order, #644's class). The oldest unanswered staged position is never a parked one (the held list), so a parked record does not stall other connections. F reads A's verdict only after the tail passed it.
- Typed today: `FrontReq` (`node/rpc_fw.tl:1129`) types today's-path requests (`rfr_staged` -> `fw_answer`). `fw_answer_head` routes xe requests (flag 8) to `xin_fw_answer`, which takes no token. `XqBatch` types the ring calls.
- Proposed explicit form: extend FrontReq with a ghost xe arm, byte-identical:
  ```
  session FrontReq {
      -> XfStaged by xin_fw_stage;
      XfStaged -> by xin_fw_answer;
      XfStaged -> by xin_fw_handoff;     // xin_fw_ready's today's-path branch
      XfStaged -> by xin_fw_abandon;     // xin_fw_closed
  }
  ```
  The position table needs a peek over `xin_ab` (`parks xin_ab`) so that only those steps store into it (122). The free loop's four-way guard stays a run-time condition (DST: random close and park interleavings).

### XinLoop: the admission process's loop, its control page, and the request ring
- Where: `xe/xe_in.tl:559 xin_aloop`, :1974 `xin_astep`, :2017 `xin_apend`, :2045 `xin_ahead` (reads XIN_C_HEAD), :2185 `xin_lhead` (writes it), :741 `xin_pub_facts` / :771 `xin_take_facts` (the workers' facts, version word at +0), :2235 `xin_lfill`, :2339 `xin_lalive`. `xe/xe_seam_node.tl:606 enum XsnRk` (Bal 1, Tok 2, New 3), :830 `xsn_ask`, :952 `xsn_bal_get`, :993 `xsn_bal_fill`, :882/905 `xsn_new_get`/`xsn_new_fill`, :1017/1051 `xsn_tok_get`/`xsn_tok_add`, :723/760 `xsn_kv_get`/`xsn_kv_put` (seen table XSN_T_SEEN, mempool table XSN_T_MP), :113 `xe_adm_seen`, :203 `xe_adm_bal`.
- Owner: A runs the loop and makes the asks; L (the consensus process) fills them and publishes the head. Each table has one writer: balance cells, new-sender cells, the token table and XSN_T_MP belong to L, XSN_T_SEEN to A.

| state | encoding |
|---|---|
| spin | `xin_aidle <= XIN_ASPIN` (64) |
| napping | `xo_wait` on XIN_C_NAP (4088), a word nobody writes: a timed sleep of XIN_ANAP 50 us, or XIN_ANAPL 1 ms past XIN_AIDLE passes. Nothing wakes A early. |
| pass | `xin_apend() == 1` (a ring holds entries, or records are parked) |
| head facts | XIN_C_HEAD seq word: odd while L writes; A takes the facts when the seq changed and is even, and is unchanged after the read |
| ask | a XSN_RQE entry on `xsn_rq` (`kind | idx << 8`, address); `xsn_rqk`/`xsn_rqt` drop a repeat within XSN_RQMS (20 ms) |
| cell known | seq even and nonzero, unchanged across the read, head + 1 != 0 and within XSN_BAGE (256) heads, address equal (new-sender cells) |
| cell unknown | `xsn_unk = 1`: a global flag the caller resets before `xe_adm_one` and reads after |

| from -> to | function | owner | guard |
|---|---|---|---|
| spin -> napping -> spin | `xin_aloop` | A | `xin_astep() == 0` |
| unknown -> asked | `xsn_ask` from `xsn_bal_get`/`xsn_tok_get` | A | not asked in the last 20 ms; ring room, else dropped (`xsn_n_askd`) |
| asked -> filled | `xin_lfill` -> `xsn_bal_fill`/`xsn_new_fill`/`xsn_tok_add` | L | at L's next intake step |
| filled -> refreshed | `xsn_refused` after a balance refusal on a cell filled before the head: asks again, the cell not known until a fill at the head, the record parked meanwhile (A); `xsn_tok_refresh` (new head) | A / L | ask: not in the last 20 ms; a refusal on a cell filled at the head stands |
| filled -> stale | head moved XSN_BAGE past the fill | | read-side check |

- Invariants:
  - Every seqlock writer stores seq|1, then the fields, then (seq|1)+1, with no fence (x86 store order). A reader retries at most 4 times, then treats the cell as unknown or 0 (advisory: the kernel checks everything again).
  - A seen-table bucket that overwrote another key's cell raises its @56 watermark, and a key with no cell at or below it is "not known" and goes today's path. 577300f fixed this: a repeat whose cell was evicted was admitted again.
  - The workers' facts publish only once the gas table is set (`GasReady`, 8208c413).
  - L checks once a second that A is alive (`xin_lalive`, exit 97).
- Typed today: `GasReady` (sealed); the request ring is an `XqBatch`. The seqlock protocol, the ask dedupe and the `xsn_unk` side channel are implicit.
- Proposed explicit form:
  - A writer session per seqlock, ghost and so byte-identical: `session Sq { -> SqOpen by sq_open; SqOpen: sq_put; SqOpen -> by sq_close; }`. A writer that forgets the even store is then 124, one that writes a field outside it is 122.
  - Replace `xsn_unk` with a result: `xe_adm_bal` answers a distinct code (Wait) instead of `Acct` plus the flag. That removes `xe_adm_unref`'s takeback. It changes the code (one compare), so it is not byte-identical and needs a bench A/B.
  - The reader's retry and the 4-try give-up are not typable: test them with a DST torn-write injector.

### AixEntry: a sender's account index (none -> indexed)
- Where: `xe/xe_aix.tl:216 xai_find`, :221 `xai_next`, :238 `xai_insert_r` (address stored, then idx + 1 last), :355 `xai_insert_slow` (the stash, published by its count); `xe/xe_adm.tl:884, 937-950` (`xe_adm_one` finds, then inserts through `xe_adm_idx` only once every check passed and the committed balance > 0); `xe/xe_idx.tl:321 xi_get_ax` (inserts only when `xo_getpid() == xi_wpid`); `xe/xe_in.tl:499` sets `xi_wpid` to A's pid.
- Owner: the one writer (A); every process forked after `xm_open` reads.
- States: none (XAI_NONE), slow (XAI_SLOW: in the stash or a full run), indexed (cell idx + 1 != 0), full (`xai_n == xai_maxa`: XAI_NONE forever, general tier).
- Transitions: none -> indexed by `xai_insert_r`/`xai_insert_slow` (writer, guard `xai_next` below maxa); no deletion.
- Invariants:
  - There is one writer. It is checked at run time in `xi_get_ax` only; `xai_insert` itself trusts the comment "the writer only".
  - The idx word is stored after the address.
  - Index only once admitted (7077120: the index filled with senders refused for their balance, and new senders lost the hot path). A recipient is indexed only when its sender has an index; otherwise it is only looked up, so a general-tier sender's recipient never takes a slot.
- Typed today: `@keyed(xai_k0)` on the tables; nothing on the writer.
- Proposed explicit form: `unit XaiW = xai_writer until fork;`, minted in A after its fork and taken by `xai_next`, `xai_insert_r` and `xai_insert_slow`. A reader process that inserts is then 118/115. Units are erased, so it is byte-identical, and the pid check stays as the run-time belt. Add `sealed AdmPays = xad_pays;` (the balance comparison) as a ghost parameter of `xe_adm_idx`, so an insert before the checks is 116 (GasReady's form, byte-identical).

### RfrEntry: today's front-worker ring entry
- Where: `node/rpc_fw.tl:36-44` (layout: n @0, flags @8 bit 1 sender recovered, hash @16, sender @48, answer @72..; header posted +0, done +64), :470 `fw_sender`, :447 `fw_flush`, :1642 `fw_out`, :1129 `FrontReq`; `node/rpc_pool.tl:3551 rfr_dispatch`; `node/val_rpc.tl:247 vr_fr_one`, :281 `vr_fr_drain`, :595 `pl_rec_take`.
- Owner: F writes the entry; the validator's admission (the mempool process with TL_SPLITVAL=1) writes the answer and `done`.
- States: staged (written at `rfr_base + rfr_ns`), posted (< header +0), done (< header +64, answer written), answered (`fw_answer_conn` passed it).
- Transitions: `rfr_dispatch` (staged, sender queued) -> `fw_flush` (flag +8 = 1, `af_wfin`) -> posted word store (`node/rpc_fw.tl:1631`, `fw_post_to`) -> `vr_fr_one` (`pl_admit`, answer at +72) -> done store (`node/val_rpc.tl:297`) -> `fw_answer`.
- Invariants: F writes nothing in a posted entry until it is answered. The validator reads the sender only with flag bit 1 and an equal hash (`pl_rec_take` :600). The answer is stored before done advances.
- Typed today: `FrontReq` (#644), `SenderOk` into `af_wpre`.
- Proposed explicit form: make the rfr ring an `XqBatch`-shaped session (`-> RfFree by rfr_reserve; RfFree -> by rfr_post; -> RfPosted by vr_fr_peek; RfPosted -> by vr_fr_done;`), ghost and byte-identical. Cross-process ordering stays a run-time property.

### MpEntry: the consensus process's mempool entry
- Where: `node/mempool.tl:45 enum MpState` (Free, New, Ok), :504 `mp_add` (New, :575), :371 `mp_drop`, :1010 `mp_include`, :1041 `mp_strike`, :737 `mp_expire`, :1060 `mp_reject`; Ok at `node/propose.tl:1105, 1140` (`pr_classify`, `pr_dresolve`), `node/admok.tl:149` (`ak_fill`); a direct store at `drivers/node_build.tl:1586`; held marks in `node/pr_held.tl` (`mh_seal`, `mh_held`).
- Owner: the consensus process (in xe builds also its `xin_mfeed` cursor; `xsa_unpool` drops).

| from -> to | function | guard |
|---|---|---|
| Free -> New | `mp_add` | not live, not in the last MP_INC included, room (`mp_compact`) |
| New -> Ok | `pr_classify` / `pr_dresolve` / `ak_fill` | decodes, sender recovered |
| New/Ok -> Free | `mp_include` (finalized), `mp_strike` (3 builds, `@effect(strike)`), `mp_expire` (MP_TTL_MS), full ring past MP_HOLD_MS, `mp_reject`, `spv_take` typ 2, `xsa_unpool`/`xsv_v0_unpool` | |

- Invariants: only a finalized block's transactions leave the pool (`@effect(final)` on `mp_seen*`). An entry held by an unfinalized ancestor is skipped, not struck (#573). A slot freed and reused invalidates every ref that names it by position, which is why `xe_src_gone` and `xsa_unpool` compare the hash.
- Typed today: `MpIn` (sealed), `@effect(strike)`, `@effect(final)`, `AdmOk`.
- Proposed explicit form: peeks `-> MpNew by mp_new_of; -> MpLive by mp_live_of;` with steps `MpNew -> by mp_classified; MpLive -> by mp_drop; parks mp_st;`. The driver's direct store becomes a step (122 otherwise). Near zero cost (VtSlot precedent).

### RcwJob: a sender recovery job
- Where: `node/propose.tl:1999-2016` (layout: posted @0 = p + 1, done @8 = p + 1, rc @24, sender @32, flags @56-59, hash @96, classification from @128), :2322 `rcw_dispatch`, :2113 `rcw_worker` (worker w takes positions from w), :2183 `rcw_one`, :2409 `rcw_state` (0 none, 1 done, 2 with its worker); `node/admok.tl:42 ak_take`, :63 `ak_ok`.
- Owner: the consensus process posts; worker w fills; `pl_rec_take` (`node/val_rpc.tl:607`) also reads.
- Transitions: `rcw_dispatch` clears done, writes the job, stores posted last (:2371) -> `rcw_one` writes the result, then done -> `ak_take` copies the header out of the shared ring -> `ak_ok` checks the copy -> `ak_fill`.
- Invariants: a job is reused only when its previous use is done (`load64(j + 8) == p - RCW_N + 1`, :2356). The TOCTOU rule: the consensus process reads only a private copy (AdmOk).
- Typed today: `RcWorker` (pids), `AdmOk` (sealed over the copy). The posted/done words are implicit.
- Proposed explicit form: `unit RcPos = rcw_pos;` minted per posted position, taken by `rcw_state`, so a stale `rcw_jp` cannot name another entry's job without the hash check. Byte-identical. Reuse-before-done stays run-time.

### MpHx: the kept transaction hashes (one block's, keyed by digest)
- Where: `node/mempool.tl:856-866` (`mp_hx`, `mp_hx_n`, `mp_hx_ok`, `mp_hx_d`, `mp_hx_key`, `mp_hx_kon`), :868 `mp_hx_for`, :888 `mp_txh`, :980 `mp_seen_kept`; writers `node/pr_hx.tl:32 pr_hx_seal`, `xe/xe_pipe.tl:925 xe_seal_keep`, :955 `xe_fin_hx`, `node/pipe.tl:751 pp_hx_arm`, and `mp_txh` with a key (`node/voter.tl:1135 vt_mempool_hints`); readers `mp_seen_kept` and `node/val_rpc.tl:409 rs_hx_has`, :417 `rs_hx_at`.
- Owner: the consensus process (one process).

| state | encoding |
|---|---|
| empty | `mp_hx_ok == 0` |
| kept for d | `mp_hx_ok == 1`, `mp_hx_d == d`, `mp_hx_n` |
| armed | `mp_hx_kon == 1`, `mp_hx_key` (the block the next `mp_txh`/`mp_seen_kept` is for) |

- Transitions: any -> empty -> kept(d) by each writer (ok cleared first, set last); armed by `mp_hx_for`, disarmed by `mp_txh`/`mp_seen_kept`. Reading does not empty it. The next writer overwrites it.
- Invariants:
  - A read compares the digest (and count), so a stale cache is a miss, never a wrong hash.
  - The RPC store of a finalized block reads it after `mp_seen_kept` in the same `vt_fin_ovl` iteration (`node/voter.tl:2299-2314`), with nothing in between that writes it.
  - When a later seal replaced block N's hashes before N finalized, `xe_fin_hx` rebuilds them from N's records (#783), and needs those refs still OUT.
  - TL_FIN_HX=2 is the canary (`node/pr_hx.tl:20`).
- Typed today: `@effect(final)` on `mp_seen_kept` and `mp_seen_n`. The four writers are plain.
- Proposed explicit form: one writer function `mp_hx_put(d32, n)` as `@effect(hxkeep)`, granted to the four keep sites, so a store of `mp_hx_ok` anywhere else is 90. Effects add no code (Build precedent), so it is byte-identical apart from the merge. A capacity of one is a performance limit, not a correctness one: say so in the doc rather than type it.

### VtRx: the receipts ring
- Where: `node/voter.tl:2094-2106` (VT_RXN = 4; `vt_rx_ok`, `vt_rx_dig`, `vt_rx_next`), :2126 `vt_rx_save`, :2188 `vt_rx_take`, :2220 `vt_rx_load`, :2254 `vt_fin_ovl`; `xe/xe_pipe.tl:1018` (save at the seal); `node/rpc.tl:452` (the store's use).
- Owner: the consensus process.
- States: empty (`vt_rx_ok[e] == 0`), kept(d) (ok 1, digest, n, used, reached). Loading does not change it; there is no USED state.
- Transitions: `vt_rx_save` clears ok, copies, sets ok last, advances `vt_rx_next` round-robin. A fifth save evicts the oldest whatever its age. `vt_rx_take` (a forked build's receipts) ends in `vt_rx_save`. `vt_rx_load` copies entry d back into `imp_kept*`.
- Invariants: a load matches by digest. `rpc_after_block` then trusts `imp_kept*` by number and count only (`imp_kept_num == num + 1 && imp_kept_n == ntx`, :452), so `imp_kept` must be this block's when `vt_committed` runs: `vt_fin_ovl` loads, or executes again (`vt_apply`), first. More than 4 blocks between seal and finalization cost a re-execution (`vt_n_rx`), not a wrong receipt.
- Typed today: nothing.
- Proposed explicit form: `sealed RxFor = vt_rx_for;`, made from the digest compare (load) or the execution of that block, and taken by `rpc_after_block` as a ghost, so a store path that reaches it without either is 116. Byte-identical.

### RpcSlot: the RPC store's block slot (and where a filer would go)
- Where: `node/rpc.tl:422 rpc_after_block` (record written :517-597, then `rs_num[s] = num + 1` :603, `rs_head`, `rs_have`, `rs_ht_put`), the reorg drop :495-506 (`rs_num[ds] = 0`), the re-send check :483; readers `node/rpc_leaf.tl:266` and `node/rpc_logz.tl:927` (`rs_num[s] == num + 1`), eviction in `node/rpc_store.tl:120, 137`.
- Owner: the process that runs the RPC (the mempool process when split).
- States: empty (`rs_num[s] == 0`), stored and visible (`rs_num[s] == num + 1`, `rs_head ≥ num`), lists pending (`lz_pend_set`: logs encoded later).
- Invariants: the publication word `rs_num[s]` is stored after the record. Single-process today, so the order is incidental. A filer in another process (TL_XE_FIN_W, not on main at 3c2d60a0) would make it a rule: the record, a fence, then `rs_num[s]`; readers check `rs_num[s] == block + 1` and the digest at `rec + 32`.
- Typed today: nothing.
- Proposed explicit form: for the filer, an `XqBatch`-style publish (`-> RsFiling by rs_reserve; RsFiling -> by rs_publish;`) with `@after(rs_publish)` on the head move. Cross-process visibility needs a DST case (a reader racing the filer).

### Today's pool entry (RPC pool) and the sealed-block entry, briefly
- RPC pool (`node/rpc_pool.tl`): `pl_used` (:1620/1734), `pl_sub` PL_PENDING/PL_QUEUED (:1784 `pl_resub`), `pl_new` (turned pending, not announced: :1760, cleared in `pl_announce_new` :1961). Transitions: `pl_put` (:1605), `pl_place` (:1827), `rpool_on_block` (:2553, reclassify and drop the included), `pl_evict` (:2244), `pl_remove` (:1688). Every pending entry reaches the builder through `pl_sink_add` (:3052, :2608) and leaves it through `pl_sink_del` (:2853, :2229). Implicit today; peek form `parks pl_sub`.
- Sealed-block entry (`xe/xe_pipe.tl`): `xfn_on`, `xfn_fz` (set by `xe_fin_note` :531), `xpp_own[ref] = id`. Transitions: `xe_fin_keep` (:1217, after XeBlock's `XeSealed`), `xe_fin_poll` (:1143) -> `xfn_fin` (free to the source) or `xfn_back` (requeue: a dead branch, a re-seal, ring overwrite). The token ends at `xe_fin_keep` today, so the entry's lifetime is untyped. Proposed: `parks xfn_on` with `-> XfKept by xfn_kept_of; XfKept -> by xfn_fin; XfKept -> by xfn_back;`.

### Open questions
- RPC store in the split validator: does the mempool process's `rs_hx_has` ever hit (its `mp_hx` is not the consensus process's)? If not, every block's tx hashes are computed again there. Measure `vt_n_hxkeep` against the RPC side's hits.
- Should `xad_free` count a not-pooled or out-of-part ref as a fault, rather than skip it, so DST sees a double give?
- `XadRej.Idx` is unused, and `Wait`'s counter would alias index 0: drop `Idx` and widen `xad_n_ref`, or keep codes below 16?
- Is A's timed nap (nothing wakes it; up to 1 ms when idle) intended, given F's publish eventfd is unwired in the consensus process once A runs (`np_xfd = 0`, `xe/xe_in.tl:504`)?
- Can `xe_adm_one` take a ghost token without moving locals (it has 3 real parameters, so a fourth, ghost, crosses tl0c's register count: the hd_ftf_pre caveat)?
- The fusion target: should the RPC store take the XR record and raw bytes (still OUT until `xe_fin_poll`) instead of re-decoding the block, and what then owns the ref until the store is done?

## Block lifecycle and consensus (building, cut, sealed, proposed, voted, finalized, persisted)

At 3c2d60a0 (main). The paths are under src-tl/. "Typed" means a tl0c session, sealed type, minted unit, @after or @effect that rejects the illegal step at compile time. "Convention" means only the order of the code holds it.

### BkSt: block bookkeeping (sealed to committed)
- Names: BkSt and its state names are proposed here; none of them exists on main at 3c2d60a0 (rg finds no match in src-tl or docs). Each state below is a plain word today; the table says which.
- Owner today: L (the validator's consensus thread) performs every edge. With TL_BS_W=1 (val_glue.tl:1442, on from 4 CPUs through lib/layout.tl LY_BSW), the forked writer (net/bstore.tl bs_wloop:1023) does the checksum and pwrite of each record. The fdatasync itself is not the writer's: bs_durable:736 runs on L and calls bs_wdrain (L waits until the writer's END word covers bs_size), then bs_sync, an fdatasync on L's own bs_fd. So the Stored -> Durable edge, if it moves to a stage, is today split: the writer writes, L waits (the drain) and syncs. That L wait measured about 0.19 us/tx (main 1345a977, TL_XE=4 at 150k tx/s, N=3): bs_durable's drain and fdatasync take 6.5-7.5 ms a block, with L on-CPU 3.59 us/tx.

| BkSt | encoded today | set by (path:line) |
|---|---|---|
| Sealed | the block in a VtSt.Valid slot (our own build marks it, vt_mark_ok), digest returned by node_propose | xe: xe_seal_block:987, x3_sealed; classic: pr_end:3424; pipe: pp_seal:590 |
| NotarJournaled | sv_mynotar[s] = k+1 and vt_notar[s*SX_NMAX+me] = k+1, then a Notarize record appended and synced | sx_vote_notarize:1318 -> sx_emit:1265 -> sx_journal:1237 -> journal_persist (drivers/sx_validator.tl:847) |
| Notarized | sv_cnotar[s] != 0 (a quorum counted) | sx_tally:1032 -> sx_tally_votes (sx_count_notar:697) |
| FinJournaled | sv_myfin[s] = k+1 and vt_fin[me] set, then a Finalize record synced | sx_vote_finalize:1350 -> sx_emit |
| Finalized | sv_cfin[s] != 0, then reported once (sv_rep[s] = 1) | sx_tally (sx_count_fin:710); sx_report:1475 |
| Stored | bs_put returned 1: bs_size advanced and indexed (with TL_BS_W=1, an entry in the ring at HEAD) | vg_commit (val_fin.tl:166-178) -> bs_put:643 / bs_wput:948 |
| Durable | bs_dsize == bs_size after bs_durable returned 0 | bs_durable:736 (called from vg_commit; vd_die 66 on failure) |
| Committed | state_commit (or ovl_commit), then vt_set_tip (vt_tip, vt_have_tip) | vg_fin_state:200 -> vt_node_finalized:2329 / vt_fin_ovl:2254 |

- Edges:

| edge | where | typed? |
|---|---|---|
| journal_persist (write and fdatasync) before any vote send | sx_emit: sx_journal, then sx_queue; vd_flush:1346 sends later (np_bcast) | typed: sealed JrOk = sx_journal, and new votes queue only through sx_queue_new, `@ghost(ok) @after(sx_journal)` (bugrev/sx_vote_unjournaled 132, bugrev/sx_vote_journal_unchecked 116); journal_persist dies on a failed write (40) or fdatasync (42), so its return means durable; jr_fd == 0 (tests) skips it |
| journal_persist before our partial enters a certificate | sx_vote_* writes vt_notar/vt_fin/vt_null[me] before sx_emit. That count is read only at the next sx_tally (sx_on_vote:1738 after sx_step, or :1885 after a deadline nullify), after the journal returned. cct_vote (certificate cache) gets our vote in vd_flush after np_bcast | convention (order inside one thread). A record the journal has no room for halts the voter (sx_journal, rt_fatal 70, as commonware's voter does when a journal append fails), so no partial is counted without its record (simplex_regress full) |
| bs_durable before the state commit | vg_fin_state @after(bs_durable) (c0c4927, #848; bugrev/bs_commit_unsynced) | typed (132). It checks only that bs_durable was called; the sk_bad -> vd_die(66) check is a convention |
| FIFO finalization order | sx_report walks the parent views back and reports oldest first (sx_stack); sx_reported is monotone; vg_commit and vt_node_finalized go down vt_path's chain in order; vt_apply and vt_set_tip take a VtLink | ancestor-before-descendant is typed by VtLink (115). Report order and exactly-once (sv_rep) are conventions |
| Stored before Durable | the bs_put loop, then bs_durable (vg_commit) | convention |
| Durable before JOURNAL.cand is dropped | ppc_drop @after(bs_durable) | typed |

- Proposed explicit form (single process, zero-cost):
  - Done: sx_queue_new @after(sx_journal) for new votes (retransmissions keep sx_queue with re = 1), with sealed JrOk = sx_journal taken as its ghost.
  - sealed BsDur = bs_durable == 0;, taken as a ghost by vg_fin_state, so the success is typed too.
- If bookkeeping moves to a stage after L (cross-process): @after cannot follow an edge across processes. Durable then needs a published "durable through height H" word (writer side, written once) that the commit on L reads before vg_fin_state. Make it a minted unit (unit BsDurH = bs_dur_take) and test it in the DST with a crash between the stage's fdatasync and L's commit.

### Proposal cadence (held, due, proposing, full-cut)
- Where: node/val_glue.tl node_propose:4367 (pace check at :4384), vg_pace_wait:4312, vg_spec_run:3993 (also waits on the pace); xe/xe_glue.tl vgl_vt_node_propose:162, xgg_full_init:91, xgg_q_full:111, xgg_full_after:128; xe/xe_pipe.tl xe_sel_take:557 (xpp_l_full and xpp_l_stop at :585-598), xpp_l_cut (set at :757, cleared in xe_exec_run:829); node/pipe_glue.tl vgl_vt_node_propose:131 and ppg_cadence:85 (TL_PIPE); consensus/simplex.tl sx_try_propose:1436.
- Owner: L's consensus thread, through simplex's sx_node_propose:1216.
- States:

| state | encoding today |
|---|---|
| held | node_propose returns 0 because vg_pace_wait > 0; sx_proposed[inst] stays below v, so the next sx_step asks again |
| due | vg_pace_wait == 0: vg_block_ms == 0, or now >= parent ms + vg_block_ms - min(pr_ms, vg_block_ms/2), or the parent is the last block of an epoch |
| proposing (xe) | xpp_busy = 1 (xe_pipe.tl:1296-1298) |
| proposed | node_propose -> 1; sx_proposed[inst] = v (simplex.tl:1453) |
| full-cut | vg_block_ms = 0, set by xgg_full_after:144 or ppg_cadence |
| cadence mode | xgg_full: 0 = not read yet, 1 = off (TL_XE_FULL=0), 2 = cap/cut rule (TL_XE_FULL=1), 3 = queue-holds-a-block rule (TL_XE_FULL>=2; the default for TL_XE>=3, since f5c1d1d). The env value is one less than the internal code. |
| why the selection stopped | xpp_l_stop: 0 = empty source, 1 = count, 2 = gas, 3 = bytes. xpp_l_full = 1 unless the source ran dry |
| saved cadence | xgg_bms (xe), ppg_bms/ppg_have (pipe) |

- Transitions:

| from -> to | function | guard |
|---|---|---|
| held -> due | vg_pace_wait | time passes, or vg_block_ms == 0 |
| due -> proposing | vgl_vt_node_propose -> xgg_full_init (puts back vg_block_ms = xgg_bms) -> xg_propose | multi on, or a lone validator |
| proposing -> full-cut | xgg_full_after:137-146 | ok == 1, and mode 2: xpp_l_full == 1 or xpp_l_cut > 0; mode 3: xgg_q_full() |
| proposing -> old path | xpp_xfail == 1 -> vt_node_propose | xe's whole execution failed |

- Invariants:
  - vg_block_ms == 0 lasts for one call. xgg_full_init and xgg_full_after both put back xgg_bms before deciding again.
  - A failed or empty proposal never skips the cadence (ok != 1 returns first).
  - Within one call, the pace check in node_propose reads the 0 before xgg_full_init replaces it.
- Typed today: nothing.
- Proposed explicit form:
  - enum XeFull { Unread, Off, OnCap, OnQueue } and enum XeStop { Empty, Count, Gas, Bytes }: byte-identical, and a match makes a forgotten mode error 80.
  - sealed Cadence = xgg_cad; as vg_block_ms's type, minted only by read_in's parse, xgg_full_init, xgg_full_after and ppg_cadence. Erased, so zero-cost.
  - "0 for one call" needs a DST check.

### Speculative build (classic path)
- Where: val_glue.tl vg_spec_run:3993 (vg_sp_pend); propose.tl vt_node_propose:4014 (pr_sp_ok and its key fields), pr_fork:3855, pr_fx_take:3940, pr_fx_reap:3681; xe_glue.tl xgg_nospec:58 and xgg_nospec_multi:158 (vg_spec = 0, which never comes back on).
- States: off for good / pending (vg_sp_pend) / child building (pr_fx_pid[0]) / result ready (pr_sp_ok 1) / used or discarded.
- Invariant: reused only if view, parent, epoch, parent view and extra data match, the age is within PR_SP_AGE_MS and the slot is VtSt.Valid (:4024-4027).
- Typed today: the child process (FxChild). The result's validity is implicit.
- Proposed: sealed SpOk = pr_sp_match; zero-cost if inlined (check with cmp).

### xe block (selected, executed, sealed, kept)
- Where: xe_pipe.tl xg_propose1:1302, in order: xe_fin_poll:1143, xe_sel_take:557, xe_exec_run:825, xe_seal_block:987, x3_sealed, xe_fin_keep:1217.
- Typed today: session XeBlock (xe_pipe.tl:503, Selected -> Executed -> Sealed -> kept); execution and seal are @after(pr_fee_own). TYPESTATE.md has no row for XeBlock.
- Implicit:
  - xe_fin_poll before xe_sel_take. Proposed: @after(xe_fin_poll) on xe_sel_take, byte-identical.
  - A failed seal returns every ref (xpp_back_all:649 at :1345 and :862). Proposed: an end XeExecuted -> by xpp_back_all.

### Multi-validator ref lifecycle (TL_XE_MULTI, default on since dc2b085)
- Where: xe_pipe.tl xpp_multi_on:512, xe_sel_take:600-625, xe_fin_note:531, xfn_find:1072, xfn_take:1084, xfn_fin:1112, xfn_back:1124, xe_fin_poll:1143, xe_fin_keep:1217; xe_src.tl xe_src_gone:521, xe_src_pop:217, xe_src_requeue:238, xe_src_fin:286; pr_held.tl mh_held:161; voter.tl xe_fin_note calls at :2310 and :2377.
- Owner: L's consensus thread.
- States of one ref:

| state | encoding |
|---|---|
| queued | in xe_src's ready queue |
| selected | in xpp_refs[0..xpp_n) |
| gone | xe_src_gone == 1 (the mempool slot is free or another hash's, or gossip's mp_was_included): freed at once, counted in stale= |
| held | xe_src_gone == 2 (an unfinalized ancestor holds it): xpp_held, then back to the head of the queue |
| owned | xpp_own[r] == xfn_id[i] with xfn_on[i] == 1 |
| noted final | xfn_fz[i] == 1 |
| freed | xfn_fin -> xe_src_fin; xpp_own[r] = 0 |
| dead -> queued | xfn_back -> xe_src_requeue |

- Transitions:
  - queued -> selected / gone / held: xe_sel_take.
  - selected -> owned: xe_fin_keep:1263-1270.
  - selected -> queued: xpp_back_all.
  - owned -> noted: xe_fin_note.
  - owned or noted -> freed: xe_fin_poll:1149-1170.
  - owned -> queued: xe_fin_poll:1204-1209 (not an ancestor), or xe_fin_keep:1228-1260 (sealed again, table full, ring overwrite).
- Invariants:
  - Each ref is in exactly one place. xfn_take frees only refs whose owner id still matches.
  - xfn_fz implies xfn_on.
  - A ref an ancestor holds never enters a sibling block.
  - xpp_tmp is shared, so xfn_take and xfn_back do not nest.
- Typed today: none.
- Proposed:
  - enum XeGone { Live, Gone, Held }: byte-identical.
  - session XeRef with parks xpp_own, where only xfn_own and xfn_unown store into it (122 otherwise). This needs one-ref helpers inside loops; cmp decides whether it stays byte-identical.
  - Conservation (queued + selected + owned + freed == admitted) needs a DST/canary.

### x3 cache tag
- Where: xe_x3.tl x3_valid, x3_tag and x3_live at :220-222; x3_hot:2143 (tag check :2185, x3_valid = 0 at :2188, x3_drop at :2247/:2251, x3_live = 1 at :2268), x3_drop:1403, x3_after:3126, x3_after1:3172, x3_sealed:3232. Callers: xe_exec_run:830/:858/:865, xg_propose1:1344/:1348.
- States:
  - unkept (x3_valid 0) / valid at D (x3_valid 1 and x3_tag == D) / live (x3_live 1) / armed (x3_arm, verify only) / new epoch (x3_ep++).
  - valid at the parent -> live (x3_hot, same fork, plain build); a miss -> x3_drop -> live.
  - live -> unkept (x3_after1 on failure, or a failed seal); live -> valid at out (x3_sealed when ok).
- Invariants:
  - x3_valid = 1 only in x3_sealed and xe_vfy_end, only while live, after x3_after1. It is cleared before the arenas change.
  - A fork change drops the cache.
  - Proposal and verify never share the cache (xpp_busy; x3_x3v.tl:441).
- Typed today: X4Fin only.
- Proposed:
  - fn x3_keep(d) @after(x3_after1) as the only tag writer: a path property, byte-identical if inlined.
  - A linear X3Live token needs changed signatures: not byte-identical.

### Follower verify through xe (TL_XE_VERIFY=1, 50138b1)
- Where: voter.tl vt_apply:1028 (xe_vfy_begin :1078, imp_execute, xe_vfy_end :1080); xe_x3v.tl xe_vfy_begin:426, x3v_begin:447, x3v_hot:230, xe_vfy_end:531; import.tl xok at :6522-6527 (2 = plain verify), xe_block_begin :6529, xe_hot_skip :6540; xe_nb.tl xe_block_begin:433 -> xe_x3.tl xe_hot_put:2913 (x3_vskip = h at :3002).
- Owner: the voter thread, never during L's own proposal.
- States:

| state | encoding |
|---|---|
| begun | x3_vm = 1 |
| kernel run | x3_h = h, x3_live = 1, x3_arm = 1 |
| generic tail | the import loop starts at x3_vskip (set only when ok == 2 and the header facts match; otherwise x3_live = 0) |
| roots compared | imp_execute's e |
| retagged | e == 0, x3_live and x3_jset: x3_after1(1), x3_tag = imp_hash, x3_valid = 1 (:543-549) |
| dropped | otherwise; an XV line if h > 0 |

  - xe_vfy_end always clears x3_live, x3_vm and x3_vskip.
- Invariants:
  - The segment is written only for xok 2 with equal facts.
  - The tag moves only on e == 0.
  - The begin/end pair surrounds exactly one imp_execute.
  - xe_hot_skip is 0 on the leader.
- Typed today: VtLink on vt_apply only.
- Proposed:
  - xe_vfy_end @after(xe_vfy_begin): zero-cost, but it does not catch a missing end.
  - session XeVfy { -> XvOpen by xe_vfy_begin; XvOpen -> by xe_vfy_end; } changes returns (also in xe_none.tl): not byte-identical.
  - sealed ImpOk = imp_execute == 0; as a ghost of x3_keep: zero-cost.

### Block slot and per-view verdicts
- Where: voter.tl enum VtSt:67, session VtSlot:79, peeks :111-114, vt_node_certify:1996, vt_free_below:2069; simplex.tl sp_ver:222, sv_certify:212, sv_rep:213, sx_try_notarize:1400, the decision at :1588-1622.
- Note: VtSt and VtSlot are in node/voter.tl, not simplex.tl.
- States:
  - Slot: Empty/Have/Valid/Invalid. vt_held_of's mask covers Have and Valid, so vt_bad can move Valid -> Invalid.
  - sp_ver and sv_certify: 0 not asked, 1 yes, 2 pending, 3 refused. 1 and 3 are final.
  - sv_certify 1 (no nullify of ours, no equivocation) -> finalize; 3 -> nullify.
- Invariants: certify before finalize is a table read; verify before notarize; a held block is verified before certify (#119).
- Typed: VtSlot, the VtSt match (80), SxParentOk.
- Proposed: enum SxAsk { Unasked, Yes, Pending, No } with a match at the decision: byte-identical.

### Our votes and the vote journal
- Where: simplex.tl SvNull:183, SvNotar:195, SvFin:203; sx_vote_*:1318/1334/1350; sx_emit:1265; sx_journal:1237; sx_queue:1277; sx_validator.tl journal_persist:847, vd_flush:1346 (sign, np_bcast, cct_vote); replay through sx_restore:1980 (sx_quiet = SxQuiet.On: sx_journal returns 1 without writing).
- States per vote: chosen -> journaled (synced) -> queued -> sent. A retransmission is sx_queue(re = 1).
- Typed: which vote may be cast (Sv*). Journal, then queue, then send is a convention. See the BkSt edges above for the proposed forms.

### Own proposal kept before our vote (JOURNAL.cand)
- Where: pipe_cand.tl ppc_keep, ppc_voted (@after(ppc_keep) @pre(k == 1)), ppc_drop (@after(bs_durable)), ppc_init (the restore, the first call of each glue); called from pipe_glue.tl's three returns and from xe_glue.tl's xgg_keep, which every proposal xe's vgl_vt_node_propose returns goes through (xe's lone and multi paths and the classic fallbacks).
- Typed for PIPE_PROPOSE=1 and STATE_FILES=xe builds (scripts/node-devnet/build-validator.sh links pipe_cand.tl before xe_glue.tl). Checked by node_mc's P3 over pipe_glue.tl and by node_mc_xe's over xe_glue.tl.
- Cost: one fdatasync per own block on xe's path, as on the pipelined one (not benched).

### Finalization and commit order
- Where: sx_report:1475 -> val_fin.tl node_finalized:41 -> vg_commit:136 (bs_put loop, bs_durable) -> vg_fin_state:200 -> voter.tl vt_node_finalized:2329 / vt_fin_ovl:2254. For each link: vt_apply (or ovl_commit), mempool removal, state_commit, xe_fin_note, vt_set_tip (@effect(final)), vt_mark_ok, vt_committed. Then vt_free_below; vg_keep_block, vgc_cert, vg_fline (@after(vt_node_finalized), #159).
- Other typed edges: cct_got @after(cwv_cert); epoch.tl ep_publish:631 @after(ep_fsync).
- Conventions: state_commit before vt_set_tip; mempool removal only on finalization (:2370); xe_fin_note before the next xe_fin_poll.
- Proposed: vt_set_tip @after(vt_commit_one), a wrapper for state_commit/ovl_commit, byte-identical if inlined.

### Block store writer (TL_BS_W, shared words)
- Where: bstore.tl bs_put:643 (calls bs_wput:948 when bs_wmine), bs_wroom:932, bs_wsee:1004, bs_wloop:1023, bs_wstart:1067 (forked from val_glue.tl:1683), bs_wdrain:1117, bs_wstop:1125, bs_durable:736, bs_werr:923.
- Owner: the producer L writes HEAD and STOP; the writer writes TAIL, END, ERR, N and NS (:767). The fdatasync (bs_sync) runs on L.
- States:
  - Record: indexed -> in the ring (HEAD) -> written (END) -> durable (bs_dsize).
  - Writer: none / running / stopping / failed (ERR; L halts).
- Invariants:
  - The bytes are stored before HEAD, relying on x86 order (:997) with no fence.
  - END is monotone; reads wait for END; L drains before it syncs; only the forking pid uses the ring.
- Typed today: only the world bstore_writer seams.
- Proposed:
  - unit BsP = bs_prod until fork, plus a reserve/publish session as XqBatch does (124 for an entry never published). cmp decides whether it is byte-identical.
  - The store ordering needs a release store or a canary.

### Classic pipeline (TL_PIPE=1) and propose.tl
- Where: propose.tl Build:3166 (pr_begin:3174 -> pr_end:3424). pr_select:2503 runs in pr_begin, in pr_end's retry and in pr_pipe_select. pr_build:2769, pr_seal:2948 and pr_seal_t are @effect(build); pr_root:2724. pipe.tl adds Build:172 (pp_xbegin:180, pp_xbuild:182) and BlockPipe:396 (pp_exec:428 -> pp_post:503 -> pp_attach:563 -> pp_seal:590 -> pp_done:642; parks pp_tok).
- Typed: selection exactly once, the pending block's whole path, @effect(build), @after(pr_fee_own).
- Implicit:
  - pp_on.
  - pp_why (PP_W_*).
  - pp_fl[q], which drives ppg_cadence.
  - pp_slot's mapping.
  - pp_seal's VtSt.Valid check (:597).
  - pr_select's calls outside a Selected.
- Proposed: Posted: pp_pend_full as a declared use, and enum PpWhy. Both are byte-identical.

Open questions
- @after(bs_durable) types only that bs_durable was called. Add sealed BsDur?
- "Stored -> Durable by the TL_BS_W writer's fdatasync" differs from main, where L does the fdatasync after draining the writer. Does the stage take bs_sync too, and which word publishes the durable height to L's commit?
- Can anything queued during sx_restore (sx_quiet) reach vd_flush?
- TYPESTATE.md has no row for XeBlock.
- Is an aarch64 build planned? bs_wput's HEAD store would then need a release store.

## Roots, seal and the state seam on the xe path

Read at main 3c2d60a0 (paths under src-tl/). Owners: L the leader, Z TL_XE=4's sealer process, W an r3 worker (W0 worker 0), H xe_seal's tx-root helper, S a shard, stg the disk3 stager. What is on main's validator path and what only tests link today:

| piece | linked into the validator | called outside src-tl/tests |
|---|---|---|
| xe/xe_r3.tl (write set -> r3 WSR) | no (xe.files: tests/xe_r3 builds it) | no |
| node/state_disk3_xe.tl d3_r3_range, xc_block, d3_xe_close, d3_xe_root, d3_block_ws, d3_commit, d3_xe_drop | with D3_XE=1 | no (tests: d3xe_seam, refck_d3xe) |
| xe_st.tl xw_begin/xw_put/xw_take/xw_end/xw_release, xw_se_set | yes | no |
| xe_st.tl key table (xs_open, xk_intern, xk_hseal, xk_free, xk_reclaim) | yes | yes: xe_in.tl:380, xe_fp.tl, xe_pipe.tl:817 |
| xe_seal.tl xsl_block, xsl_put*, xsl_start (helper H) | yes | no; production uses xsl_val + xsl_root (xe_pipe.tl:874 xpp_txroot, Z) and xsl_mpt_root (xe_pipe.tl:907 xe_rroot) |
| xw_coalesce, xw_co_late | on main since 960f0854 and ffea552d (after this doc's first read); no streamer calls them yet | |

So the live xe roots are: in memory, store/state_r3.tl's record stream (xn_root_early -> sr3_early, then sr3_post/sr3_take); over disk3 (XE_COLD=disk3), state_root_pre / d3_close -> d3s_post / d3s_take, with node/state_disk3_pipe.tl's deferral.

### R3 worker close (R3Close)
- Where: store/r3.tl:4609 session R3Close; r3_close_p1:4616, r3_close_bar:4627, r3_close_p2:4637, r3_close_end:4647, driven by r3_close_w:4696 (one Close record per worker, posted by r3_close:5843). Leaf heat r3_heat :1268 with unit R3Cl8 = R3Close & 255 (r3.tl:1266).
- Owner: each W runs p1..end for close bn; W0 alone combines the root; the producer only posts.
- States (per worker, per close bn): shared control words written with r3_shw (r3.tl:363).

| state | encoding |
|---|---|
| applying bn | r3_cur == bn (worker-private), Close record not yet drained |
| Flushed | word 1024*w+192 == bn+1 (phase 1 done) |
| Synced | every worker's +192 == bn+1 (r3_wait_all(192, bn+1)) |
| Combined | word 1024*w+256 == bn+1 |
| rooted | W0: root slot R3_OOFF+64*(bn%64) = bn+1 then 32 bytes; word 320 = bn+1 |
| failed | word 1024*w+384 != 0 (r3_cerr), R3Err.Seq / Dead |

- Transitions:

| from -> to | function | owner | guard |
|---|---|---|---|
| applying -> Flushed | r3_close_p1 r3.tl:4616 | W | Close record for bn drained |
| Flushed -> Synced | r3_close_bar :4627 | W | all workers' +192 reach bn+1, else 0 (r3_cerr) |
| Synced -> Combined | r3_close_p2 :4637 | W | |
| Combined -> rooted, r3_cur+1 | r3_close_end :4647 | W (W0 writes the root) | W0 waits all +256 == bn+1 |

- Invariants: closes are taken in order, one per number (r3_close comment "blocks close in order, from any first number"; r3_cur incremented only in r3_close_end). W0 writes the 32 root bytes before the slot's sequence word and word 320 (store order; x86 TSO, no fence). The leaf header keeps only bn & 255: an equality of R3Cl8 values decides nothing alone, R3_H_HL (bit 40) decides (tl0c units 147; tests r3_dst WRAP, d6e1b57).
- Typed today: session R3Close (step order, once each, 127 on a failed barrier); unit R3Close / R3Cl8. Implicit: monotone r3_cur and the bn+1 word encoding.
- Proposed explicit form: nothing more at compile time; the sequence-word rule (payload before word, readers compare the word with bn+1) stays a run-time check (r3_root's R3Err.Seq) plus DST, since the words are shared memory written by other processes.
- Review corrections (main a6155834):
  - r3_cur is the worker's epoch, the close count + 1 (store/r3.tl:3391; 1 at start, :5131; incremented in r3_close_end, :4681), not the close number; the block being applied is r3_blk_q (set in r3_close_p1, :4618). Close numbers start from any first number, so r3_cur != bn in general: the "applying bn" row is r3_blk_q == bn.
  - The worker never checks a Close record's bn: r3_drain reads it off the ring (:5067) and calls r3_close_w(bn) (:5071). "Closes in order, one per number" is the producer's invariant (r3_close posts one Close per worker ring, :5858), not one W enforces.
  - The unit is mixed: var r3_cur: R3Close holds an epoch while every R3Close parameter holds a close number, and R3Cl8 is computed from r3_cur (r3_heat :1273), so comparing r3_cur with a bn compiles. Proposed explicit form: a unit R3Epoch for r3_cur, with R3Cl8 = R3Epoch & 255 (types only).
  - Owner: with r3_inline == 1 (TL_FULL_R3_ONL, d3s_inl) L runs every worker's close itself inside r3_close, through r3_drain (:5870-5882).

### r3 root hand-off (post/take, close numbers)
- Where: r3_close(p: R3Prod, bn) r3.tl:5843 posts; r3_ready :5871 peeks word 320; r3_root(bn, out) :5937 waits (r3_wait_p3) and reads slot bn%64. Three producers on L: sr3_close1 store/state_r3.tl:700 (in memory), d3s_post node/state_disk3_r3.tl:1097 (disk3), d3_xe_close state_disk3_xe.tl:940 (D3_XE seam, tests only). Producer handle: unit R3Prod = r3_prod until fork (r3.tl:280, r3_prod :325).
- Owner: the one producer process (L, or the stager when it forked the workers); W answer.
- States per close: next (sr3_bn / d3s_bn: the next number, R3Close), posted (r3_close done, word 320 < bn+1), ready (word 320 >= bn+1), read, lost (slot reused after 64 more closes, or the engine restarted).
- Transitions:

| from -> to | function | owner | guard |
|---|---|---|---|
| next -> posted, next+1 | r3_close via sr3_close1 :700 / d3s_post :1097 / d3_xe_close :940 | L | R3Prod valid in this process (else exit 100) |
| posted -> ready | r3_close_end (W0) | W0 | |
| ready -> read | r3_root :5937 (d3s_take :1218, sr3_wait :714, d3_xe_root :978) | L | r3_shr(slot) == bn+1 else R3Err.Seq |
| posted -> lost | 64 later closes; d3s_post restart (d3s_stop/d3s_xrestart) | L | d3s_post settles a deferred root first when 32 past it (wsub(d3s_bn, d3p_bn) >= 32) |

- Invariants: close numbers strictly increase per engine (only the three producers add 1); a root is read only for a number posted and at most 63 closes old; a restart forgets every root (d3s_post settles the deferred one first); R3Prod never crosses a fork (MADV_WIPEONFORK page, tl0c 118).
- Typed today: R3Prod (minted until fork), R3Close as a plain unit on sr3_bn, d3s_bn, d3e_lbn, d3p_bn, d3e_bn[]. Implicit: sr3_pbn is a plain u64 (state_r3.tl:154) though it holds a close; d3_pre_bn holds close + 1 (state_disk3.tl:1533) and is taken back by arithmetic; 0 is a valid close number, so a "0 = failed step" token cannot carry one.
- Proposed explicit form: type sr3_pbn as R3Close (types only, byte-identical). A minted unit per producer (unit D3sClose = d3s_post;, unit Sr3Close = sr3_close1;) taken by d3s_take / sr3_wait makes a root read for a number no post made a 115; byte-identical only if d3_pre_bn stops storing bn+1 (TYPESTATE's root-verdict row: that arithmetic turns the unit plain), i.e. keep a separate d3_pre_set flag: a code change, needs a bench A/B. Window and staleness stay run-time (R3Err.Seq).
- Review corrections (main a6155834):
  - The producer is always L. Under the stager (TL_D3_STX=1) the stager only forks and reaps the workers (d3x_r3_fork, state_disk3_stx.tl:1869) and owns their reader slots (R3_C_SLOT, r3.tl:296; r3_remote); it never posts.
  - Missing edge: next -> posted -> read in one call, with no ticket: sr3_root (store/state_r3.tl:796-805: sr3_close1, then r3_root), the in-memory validator's path through state_root; on disk3 d3s_root (state_disk3_r3.tl:1078).
  - The rings are not Close-only: the producer posts r3_evict records after each close under the stager (d3s_evict, state_disk3_r3.tl:1135, :1165, naming a close e < d3s_bn) and Warm records (d3s_warm).
  - Lines on main: d3_xe_close :962 (its r3_close :965), d3_xe_root :1000 (its r3_root :1010), r3_close :5858, r3_ready :5886, r3_root :5952.

### In-memory posted root (sr3 ticket, st_root_ok)
- Where: store/state_r3.tl:72-96 (contract), sr3_post :735, sr3_take :763, sr3_wait :714, sr3_root :776, sr3_early :684; store/state.tl:151 st_root_ok. Reached from xe by xn_root_early (xe/xe_nst.tl:262) via x3_r3_tick (xe_x3.tl:2649) and the import's state_root.
- Owner: L (the r3 producer). Workers only answer.
- States: sr3_pst 0 none / 1 posted (r3_close(sr3_pbn), unread) / 2 read (sr3_prt); st_root_ok 0 neither / 1 st_rootb is the tables' root / 2 the posted root will be (no write since); ticket sr3_seq.
- Transitions:

| from -> to | function | owner | guard |
|---|---|---|---|
| any -> posted (pst 1, root_ok 2), seq+1 | sr3_post :735 | L | st_r3 && sr3_up && st_root_ok != 1; previous post read first (sr3_wait) |
| any -> read (pst 2) without r3 | sr3_post (state_root fallback) | L | r3 off, not started, or nothing changed |
| posted -> read | sr3_wait :714 | L | r3_root ok; root_ok 2 -> 1 (posted root becomes the tables' root) |
| root_ok 2 -> 0 | any state.tl write (state.tl:377, 1541, ...) | L | a write after the post |
| read -> read | sr3_take :763 | L | t == sr3_seq && pst != 0, else exit 74 (R3Err.Seq) |
| mid-block stream | sr3_early :684 | L | st_in_block, r3 up, not inline, r3_isprod; bumps st_tgen |

- Invariants: at most one root posted; a take never passes N's root as N+1's (a write resets root_ok to 0); sr3_early streams records already final at the call (a record written again is marked and streamed again; r3 applies in order); st_tgen moves on every stream so cached tries (xpm walk cache, sf_tclean) notice.
- Typed today: nothing (ticket is a u64).
- Proposed explicit form: unit Sr3Ticket = sr3_post; taken by sr3_take: a take with a hand-written ticket is 115; zero-cost (types only). The latest-ticket rule stays run-time (exit 74), since a dropped ticket is allowed.
- Review corrections (main a6155834):
  - sr3_post and sr3_take have no validator caller: their callers are drivers/node_state_full.tl:630-884 (a test driver) and the stub store/state_r3_none.tl:23, :31. The validator roots through state_root -> sr3_root. "Reached from xe by xn_root_early / x3_r3_tick" describes sr3_early only.
  - Missing transitions: with st_ready 0, sr3_post returns ticket 0 and changes nothing (:736), and sr3_take(0) halts with 74 (:764); over the memory cap sr3_post reads its own post at once (sr3_capd, :748), posted -> read inside the post; sr3_root reads a posted root (:777), then closes again (:796), posted -> read outside sr3_take; seq + 1 happens before the branch, so the fallback path increments it too (:742).
  - unit Sr3Ticket is not types-only as proposed: tl0c's units refuse a plain value into a minted unit outside its maker (115), and the test driver holds the ticket as let tk = 0; tk = sr3_post() (d_pipe :661, the loop at :855), so it needs a flag beside a ticket that is never reset (a test-driver change), and state_r3_none.tl needs the same unit. It guards a test-only path.

### disk3 early close (d3_pre_*)
- Where: node/state_disk3.tl state_root_pre :1544, d3_pre_ok :1576, d3_close :1475 (the take at :1497-1507); called from node/import.tl:6713 (build) and :6738 (verify, root-every blocks) before the receipts root.
- Owner: L (the record table's owner).
- States: none (d3_pre_bn 0); early (d3_pre_bn = bn+1 with d3_pre_top, d3_pre_wv, d3_pre_rs snapshot); taken / dropped (back to 0 in d3_close).
- Transitions:

| from -> to | function | owner | guard |
|---|---|---|---|
| none -> early | state_root_pre :1544 (d3s_post) | L | TL_D3_PRE on, d3s_up, !d3_root_ok, path has writes, tip root not cached |
| early -> taken | d3_close :1498 (d3s_take_pre(d3_pre_bn-1)) | L | d3_pre_ok: same next close, top, write version d3_wv, r3 restarts |
| early -> dropped (root left unread) | d3_close :1502 (d3s_root closes again) | L | anything moved or was written |

- Invariants: the early close is taken only for an unmoved, unwritten position (d3_wv counts writes and stream moves); an unread early close costs a root slot, never a wrong root.
- Typed today: d3_pre_bn declared R3Close but holds close + 1.
- Proposed explicit form: see the hand-off row (separate flag, then a minted unit); the snapshot comparison stays run-time.
- Review corrections (main a6155834):
  - Not every d3_close path clears d3_pre_bn: the no-writes / head-root exit (state_disk3.tl:1482-1487) and the cached-tip exit (:1488-1494) return before the reset (:1507), so the early close survives (early -> early, left set). Harmless: d3_pre_ok compares d3s_bn, top, d3_wv and the restarts, and state_root_pre zeroes it first (:1544).
  - Missing guards: state_root_pre first settles a deferred d3p root (d3p_settle(1), :1557), and refuses in the split mempool process (d3_rd).
  - Callers on main: node/import.tl:6759 (build) and :6784 (verify); state_root_pre is at :1543.

### disk3 pipeline deferral (d3p_blk / d3p_have / d3p_stale)
- Where: node/state_disk3_pipe.tl: d3p_clear :70, d3p_wrote :90, d3p_gone :99, d3p_committed :111, d3p_on_path :120, d3p_apply :173, d3p_take :195, d3p_settle :214, pp_st_defer :222, pp_st_ready :241, pp_st_attach :251, pp_st_drop :301. Callers: node/pipe.tl:507 (defer), :572 (attach); d3s_post settles it.
- Owner: L.
- States:

| state | encoding |
|---|---|
| none | d3p_blk == 0 |
| deferred | d3p_blk = block+1, d3p_x slot, d3p_bn close, have 0, stale 0 |
| stale | d3p_stale = 1 (the open slot was written after its close) |
| collected | d3p_have = 1, d3p_root holds r3's root |
| slot gone | d3p_x = D3_OV after d3p_committed (root kept for attach) |

- Transitions:

| from -> to | function | owner | guard |
|---|---|---|---|
| none -> deferred | pp_st_defer :222 (d3s_post) | L | d3p_on, d3s_up, block open and numbered, no root yet, none deferred |
| deferred -> stale | d3p_wrote :90 (from d3_wrote) | L | write in the deferred open slot |
| deferred -> collected | d3p_take :195 / d3p_settle :214 | L | d3_close on its path, its commit, an r3 restart, 32 closes later |
| collected -> sealed root applied | d3p_apply :173 | L | !stale, slot sealed (v3t_state 2), d3_onum matches, no root yet |
| any -> none | pp_st_attach :251 (returns 9 when stale), pp_st_drop :301, d3p_gone :99 | L | |

- Invariants: root before seal is satisfied by collecting before any root of a position on the deferred path; a stale root is never applied (it returns 9 and the caller roots again); at most one block deferred.
- Typed today: pp_st_* are lifecycle steps not yet typed (lifecycle.list "root"); TYPESTATE's multi-step table lists d3p_* as run-time.
- Proposed explicit form: session D3pDefer { -> D3pOn by pp_st_defer; D3pOn: pp_st_ready; D3pOn -> by pp_st_attach; D3pOn -> by pp_st_drop; parks d3p_blk; } once pp_st_defer returns a token (today 0 = deferred, 1 = refused) as a sealed valid value (sealed D3pOk = pp_st_defer == 0;). The parked one-slot global makes the check a peek, a branch the ELF lacks: not byte-identical; keep stale-detection as a run-time check and add a DST canary for "attach after write" (d3t_p_root exists for a wrong root only).
- Review corrections (main a6155834):
  - node/pipe.tl is not linked into xe builds (scripts/node-devnet/build-validator.sh:84 replaces VGP with pipe_cand.tl and XE_GLUE), so with STATE_FILES=xe XE_COLD=disk3 no pp_st_defer runs and d3p_blk stays 0. The machine is live only with PIPE_PROPOSE=1 STATE_FILES=disk3.
  - The attach also keeps the slot as v2's next layer: d3p_take(1) -> d3p_apply -> d3p_keep -> d3s_keep (state_disk3_pipe.tl:132-170), a d3x_build entry under the stager: a "kept" outcome after "sealed root applied". d3p_apply also sets d3_root and d3_root_ok when x is the tip and no block is open (:185). The defer also refuses on d3_root_ok == 1 and in d3_rd (:227).
  - Callers: pp_st_drop at pipe.tl:534 and :695, pp_st_rename at :614; pp_st_ready has only test callers (tests/refck_pipe.tl:621). It settles in d3_close (state_disk3.tl:1480), state_root_pre (:1557), d3_commit1 (:1795, d3p_take(1)) followed by d3p_committed (:1860), and d3s_post (state_disk3_r3.tl:1117: 32 closes later, or a restart).

### Write-set block range (XwBlock)
- Where: xe/xe_st.tl:849 session XwBlock; xw_begin :861, xw_put_kk :900, xw_put :923, xw_take :1200, xw_end :940, xw_off :945, xw_release :953, xw_coalesce :1059 (its list xw_co_at :1149, xw_co_first :1155), xw_co_late :1125 (line numbers at b6c4cec); control page words XS_C_HEAD 64, XS_C_TAIL 128 (xe_st.tl:105-112); xs_boff (owner-private range start).
- Owner: only L writes the ring (XsOwn); S write their xq rings, never the ring; the finalize stage, once it runs off L, reads the range (xw_coalesce).
- States:

| state | encoding |
|---|---|
| free ring space | head - tail < xs_wcap |
| open range n, streamed prefix p | XwOpen token n+1; [xs_boff, head); xr3_part / d3_r3_range have streamed [off, off + p) to r3 mid-block (the expiring-nonce slices) |
| closed range | xw_end's count; nothing marks it closed: the next xw_begin moves xs_boff |
| coalesced | xw_coalesce(off, n): one kept entry per (kid, kind), accounts then slots, listed by xw_co_at / xw_co_first (an index list over the range, not a new range); xw_co_late(off, p) == 0 |
| streamed to r3 | (tests) xr3_pos / d3e_r3hw past it |
| committed | xs_committed() (XS_C_DONE) >= its block |
| released | tail >= range end (xw_release) |

- Transitions:

| from -> to | function | owner | guard |
|---|---|---|---|
| -> open | xw_begin :861 | L | ring not full; xs_boff = head |
| open: append | xw_put :923, xw_put_kk :900, xw_take :999 | L | ring not full; kid, kind, nibble in range |
| open -> closed | xw_end :940 | L | |
| closed -> coalesced | xw_coalesce :1059 | the finalize stage (L today) | one coalesce at a time: its tables are per-call generations, so the next block's xw_coalesce invalidates this one's list; the list is consumed (streamed or registered) or copied first |
| closed -> streamed | xr3_block xe_r3.tl:180 / xc_block state_disk3_xe.tl:691 | L | tests only on main; streams the raw range, not the coalesced list (Gaps) |
| streamed -> released | xw_release :953 | L | i in [tail, head]; by contract after r3_root of the block, xr3_done(end) and the stager's commit (xe_r3.tl:26-28) |

- Invariants: one entry per (kid, kind) with its final value holds for what r3 and the stager read, the range after xw_coalesce; the raw range may hold a key twice (L writes both tiers in program order, and a DEL comes where it happens). While the block is open with a streamed prefix p, no later entry writes a key in [off, off + p): xw_co_late(off, p) counts those after the coalesce and must be 0, a check after the fact (the pieces are already posted), not prevention. Release needs the coalesced list consumed, r3's close of the block and the stager's done (finalize acknowledges both); L's own entries open the range and an owner's DEL precedes its other entries (xe_st.tl:57-64); the range is frozen (no xw_put) before r3 closes the block; release only past every reader (r3_ws_done, stager commit).
- Typed today: XwBlock (append only while open, one end); XsOwn on begin/release. Implicit: closed vs open after xw_end (the count is a plain u64), released, and "released only after root and commit".
- Proposed explicit form: unit XwLen = xw_end; taken as the n of xw_coalesce, xr3_block (in place of its Len), xc_block and d3_block_ws (types only, byte-identical), and by the test callers that keep n in globals and arrays; not by xw_co_late's p, a piece count: a count not from a closed range is 115. With a typed coalesce, xw_coalesce takes the closed range and returns a Coalesced that the next coalesce may not outlive. Release order: xw_release @after(xr3_done) only works where both sit in one function (they do in tests/xe_r3.tl:660-664); otherwise a run-time assert (xk_reusable == 0 in the stager and r3, which the comment at xe_st.tl:473 asks for).

### Write-set stream into r3 (pieces then close)
- Where: xe/xe_r3.tl xr3_part :137, xr3_block :180, xr3_done :192 (vars xr3_on, xr3_pos); node/state_disk3_xe.tl d3_r3_range :649, d3e_r3_stream :670, xc_block :691 (vars d3e_r3part, d3e_r3lo, d3e_r3hw, d3e_r3x). Not called outside tests at 3c2d60a0.
- Owner: L (R3Prod).
- States: idle (xr3_on 0 / d3e_r3part 0); streaming (on 1, pos = next index; part 1, lo = block start, hw = streamed end); closed (xr3_block / xc_block reset on/part, hw = range end); r3 holds an unregistered range (d3e_r3x 1) until d3_block_ws or undo.
- Transitions:

| from -> to | function | owner | guard |
|---|---|---|---|
| idle -> streaming | xr3_part :137 / d3_r3_range :649 | L | a in order (a == xr3_pos once on; off == hw), whole records (xr3_span), else refused (1) or exit 77 |
| streaming -> streaming | same | L | contiguous, never twice |
| streaming/idle -> closed | xr3_block :180 / xc_block :691 | L | rest from pos when inside the range; xc_block: lo == off and hw inside |

- Invariants: pieces in ring order, none twice; account records before the range's WSR; a refused range posts nothing; every piece entry final when posted (xw_co_late, on main since ffea552d, counts non-final ones after the coalesce: a run-time check after the fact).
- Typed today: R3Prod on xr3_part/xr3_block. Implicit: everything else.
- Proposed explicit form: session XrStream { -> XrOn by xr3_part0; XrOn: xr3_part; XrOn -> by xr3_block; } with xr3_part0 the first piece; needs the token to flow through L's block loop (today the state is global), so the call sites change: not byte-identical. Until then, a DST seed that streams a piece out of order or twice (refck_xecold has piece/split modes) is the check.

### Key table kid lifecycle (xk_*)
- Where: xe/xe_st.tl xk_find :539, xk_intern :560, xk_hseal :625, xk_unpend :679, xk_free :706, xk_reclaim :752, xk_hsealed :465, xk_reusable :475, xs_set_committed :429; callers xe_fp.tl xfp_intern :173, xfp_keep :230 (frees at the seal, from xe_fin_keep), xfp_fin :259 (reclaims at finalization, from xe_fin_poll xe_pipe.tl:1143), xe_pipe.tl:817 xk_hseal.
- Owner: L writes entries, index, free queue/stack and the watermark; every forked process reads by kid.
- States (per kid; entry in shared memory):

| state | encoding |
|---|---|
| never used | kid >= xs_nx |
| free | on the private free stack xs_fs |
| pending | kind byte has XS_K_PEND (128); hashed-owner words hold the pending list (xs_ph) |
| sealed | XS_K_PEND clear; XS_K_NIB = nibble+1 for a slot |
| freed in f | XS_K_FREED = f != 0; (kid, f) in the FIFO xs_fq |
| revived | intern of a freed key: XS_K_FREED back to 0 (counter XS_C_NV) |
| reclaimed | index cell removed (xk_unindex), back on the free stack |

- Transitions:

| from -> to | function | owner | guard |
|---|---|---|---|
| never/free -> pending | xk_intern :560 | L | kind <= ABal; index cell found |
| freed -> revived (same kid, keeps pending/sealed) | xk_intern :560 | L | key still indexed |
| pending -> sealed | xk_hseal :625 | L | before any emit, range publish or hashed-key read |
| live -> freed f | xk_free :706 | L | f >= last free's block, not already freed, f != 0 |
| freed f -> reclaimed | xk_reclaim :752 | L | f <= watermark n and XS_K_FREED still == f |

- Invariants: only L interns, frees, reclaims (XsOwn); hashed keys valid only once sealed (an emit of a pending kid carries nibble 0 and counts in xw_uncarried, so r3 stops with R3_E_WS rather than misroute: 9258076); frees come in block order; a kid freed in f is reused only once f <= min(stager done, r3 closed) (xk_reusable; the stager's "kid freed before its block" exit, state_disk3_xe.tl d3e_stx_reused :1855).
- Typed today: XsOwn (minted until fork) on every owner call. Implicit: the per-kid state (bits in shared memory), sealed-before-emit, watermark monotone (xfp_fin only raises it; xs_set_committed itself accepts any n).
- Proposed explicit form: unit XkSealed = xk_hseal until fork; as a ghost parameter of the emitters on L (xw_put, xr3_part) makes "emit before any seal in this process" a 115 at no cost (ghosts are erased, as TxJournal's). Per-kid state stays run-time (xw_uncarried must be 0, xk_reusable asserts); make xs_set_committed refuse n below the current watermark (one compare: code change, tiny).

### Owner handles across fork (XsOwn, R3Prod, journal owner)
- Where: xs_own xe_st.tl:312 (unit XsOwn = xs_own until fork :277), xs_adopt :409 (a role takes ownership: xs_orole); r3_prod r3.tl:325; xn_d3_own xe_nst_d3.tl:276 (exit 93); d3e_owner / d3e_owner_x state_disk3_xe.tl:200/213 (exit 77).
- Owner: the process that opened (or adopted) the regions.
- States: owner (handle page word 1), not owner (page wiped at fork: 0), adopted (xs_adopt wrote 1 under the right role).
- Invariants: a forked child holds no handle and halts (XS_HALT 93, r3 exit 100) naming the call site; tokens go stale at a fork in the function holding them (tl0c 118).
- Typed today: XsOwn and R3Prod (minted until fork); V3Own for the record table. Implicit: the journal accessors xn_jn/xn_jmark/xn_jent check ownership at run time only.
- Proposed explicit form: give xn_jn, xn_jmark, xn_jent a V3Own ghost parameter (erased: byte-identical); the run-time halt stays for the forked-copy case.

### Shard entries on xq rings (S -> L)
- Where: xe/xe_ring.tl session XqBatch (xq_reserve, xq_slot, xq_pub, xq_peek, xq_at, xq_rel); xe_st.tl xw_se_set :1184, xw_take :1200.
- Owner: S reserves, writes and publishes; L peeks, copies into the open range and releases.
- States: free slots -> reserved (RgFree token) -> written (xw_se_set into xq_slot's address) -> published (head store) -> peeked by L (RgFull) -> copied into the range -> released (xq_rel).
- Invariants: one head store publishes a batch; a kid-0 slot (xw_se_set refused) is skipped by xw_take but should not be published; S never writes L's ring or control page; the nibble is read from the key table L sealed before S got the kid.
- Typed today: XqBatch covers reserve/publish and peek/release; XwBlock covers xw_take. Implicit: xw_se_set takes a raw slot address, not the RgFree token, so writing a slot outside a reserved batch compiles.
- Proposed explicit form: RgFree: xw_se_set (the token as a ghost parameter beside the address): byte-identical. No production shard emits through it on main (callers are tests).

### disk3 xe seam pending blocks (D3_XE=1)
- Where: node/state_disk3_xe.tl d3_xe_close :940, d3_xe_root :978, d3_block_ws :1076, d3_ws_of :1126, d3_xe_drop :1163, d3_commit :1225, d3_xe_committed :1280, d3_xe_head :1061. Tests only at 3c2d60a0.
- Owner: L (V3Own, R3Prod, stager publisher); stg stages the committed range (d3e_stx_stage :1795).
- States: last close unregistered (d3e_lok 1, d3e_lbn, d3e_lnum); root kept (d3e_rbn[bn % 1024] == bn+1, storage roots and bucket records in d3e_xa); pending slot x (d3e_st[x] 1, parent d3e_par, range, bn); r3 position d3e_r3pos (a pending block, NONE-1 the head, NONE lost); committed (head digest, d3e_hnum); free (d3e_st 0).
- Transitions:

| from -> to | function | owner | guard |
|---|---|---|---|
| streamed -> closed | d3_xe_close :940 | L | |
| closed -> rooted | d3_xe_root :978 | L | r3_root ok, else exit 74 |
| rooted -> pending | d3_block_ws :1076 | L | d3e_lok 1, root kept for d3e_lbn, parent pending or head, digest new |
| pending -> committed | d3_commit :1225 | L | parent is the head, d3x_on, root and exports still in the ring |
| pending (and descendants) -> free | d3_xe_drop :1163 | L | |

- Invariants: root before register before commit; commits only a child of the head; siblings not under it are dropped; exports read before r3 closes bn+2 (it keeps them two closes).
- Typed today: unit R3Close on d3e_bn/d3e_rbn. Implicit: the rest.
- Proposed explicit form: session D3eBlk { -> D3eClosed by d3_xe_close; D3eClosed -> D3eRooted by d3_xe_root; D3eRooted -> by d3_block_ws; } needs a close token that is never 0 (close + 1), so d3_xe_close's result changes: not byte-identical, but the seam has no validator caller yet, so it can land typed with the first caller.

### Ordered-trie roots and receipts (xe_seal.tl)
- Where: xe/xe_seal.tl xsl_init :1617, xsl_val :1658, xsl_put :1678, xsl_put_xr :1708, xsl_put_gen :1721, xsl_root :1738, xsl_mpt_root :1819, xsl_block :1850, xsl_receipt :1894, xsl_shape :399, xsl_hash :1203; helper xsl_start :1414, xsl_serve :1375, xsl_hpost :1454, xsl_hwait :1485, xsl_stop :1438. Callers: xe_pipe.tl xpp_txroot :874, xe_rroot :907 (b4ee0d4), xe_x4.tl x4_zserve :932.
- Owner: L (tx root, receipts root on the build), Z (receipts root and optional tx root), H (tests only).
- States:

| state | encoding |
|---|---|
| uninit / ready | xsl_ready 0 / 1 (xsl_init) |
| putting values 0..n-1 | xsl_tp/xsl_tl (and xsl_qp/ql, rp, rs, rf, mo) per k; xsl_bad latch; xsl_gbl ORed blooms |
| shape cached for n | xsl_sn == n (xsl_nk, xsl_nr, xsl_lev) |
| rooted | xsl_root / xsl_block returned; xsl_bad and xsl_gbl cleared; receipts readable by xsl_receipt until the next puts |
| helper off / idle / posted q / answered q / dead | xsl_sh 0; S_REQ == S_DONE; S_REQ = q; S_DONE = q; xo_wait4 reaped (XSL_E_HELPER) |

- Transitions:

| from -> to | function | owner | guard |
|---|---|---|---|
| uninit -> ready | xsl_init | L, Z | once per process (callers test xsl_ready) |
| ready -> putting | xsl_val / xsl_put* | L, Z | k < XSL_MAXN, sizes; refusal sets xsl_bad |
| putting -> rooted | xsl_root :1738 / xsl_block :1850 / xsl_mpt_root :1819 | L, Z | xsl_bad 0 (else XSL_E_PUT, cleared) |
| idle -> posted q | xsl_hpost :1454 | L | previous answer read (S_DONE == seq) before the pairs are overwritten; pairs and n stored before S_REQ |
| posted -> answered | xsl_serve :1375 | H | root and error stored before S_DONE |
| posted -> dead | xsl_hwait :1485 | L | child reaped: caller roots itself |

- Invariants: values stay mapped and unchanged until the root returns (raw arena, mpt arena); xsl_mpt_root only for keys rlp(0..n-1), 2 <= n <= XSL_MAXN, else the caller's trie_root (xe_rroot returns 0 with the trie untouched); one writer per shared word, payload before sequence word (x86 TSO).
- Typed today: nothing.
- Proposed explicit form: unit XslPost = xsl_hpost; taken by xsl_hwait (types only, byte-identical). The put/root latch (xsl_bad) is already a fail-closed run-time check; a session for it would need a per-block token through xpp_txroot and x4_zserve's loops (code change).
- Review corrections (main a6155834):
  - Z reuses one set of columns within one answer: x4_zserve (xe_x4.tl:941) puts the receipts (:999, :1040) and roots them (:1048), then puts the tx bytes into the same xsl_tp / xsl_tl slots 0..n-1 (:1061) and roots them (:1065): an edge rooted -> putting inside one Z answer, with the invariant that the receipts root is taken before the tx puts.
  - unit XslPost is not types-only as proposed: xsl_block (xe_seal.tl:1860-1875) holds the post as let q = 0; q = xsl_hpost(n); ... xsl_hwait(q, out), which tl0c's units refuse (115 at :1875); it needs restructuring, and xsl_block is linked into the validator (only tests call it: tests/xe_seal.tl:651, tests/mc_xseal.tl:82).
  - Landing separately (TL_XE_RSEAL=1): the sealed block's tx root becomes Z's (xe_seal_block takes x4_rs_txr when x4_rs_ok(n) holds; xpp_txroot is the fallback); Z's tx-root loop also writes each block item and the list's end, with a new Z word X4_C_BOK (0 at the loop's start, blk at the list's end) and L's x4_bz / x4_bs (whether the last block is in x4_bb or xpp_buf). x4_sealed's check "Z's tx root == xpp_txr" is then vacuous, so only peers verify Z's tx root. Add these rows when it lands.

### TL_XE=4 L <-> Z sealer
- Where: xe/xe_x4.tl x4_start :221, x4_post :291, x4_wait :269, x4_hot :319, x4_put :396, x4_leave :425, x4_fin :469 (unit X4Fin :468), x4_take :524, x4_sealed :553, x4_zserve :932, x4_zmain :1070; call order in xe_x3.tl x3_after :3126 (x4_fin, x3_after1, x4_take) and x3_hot :2503 (x4_hot).
- Owner: L posts; Z answers. Shared control region x4_sh (X4_C_* words, xe_x4.tl:62-100), imp_kept / imp_kept_logs shared.
- States:

| side | state | encoding |
|---|---|---|
| L | idle | x4_on 0 |
| L | HOT posted | x4_on 1, x4_blk, x4_h, x4_fin = 1 when n == h |
| L | FIN posted early | x4_early = n (x4_leave, the import's last round) |
| L | FIN posted | x4_fin's X4Fin t0 != 0 |
| L | taken | x4_tk 1 (Z's root copied into imp_b_rroot, bloom ORed) |
| L | checked | x4_sealed clears x4_tk; with TL_XE4_TXR, Z's tx root == xpp_txr |
| Z | hot built for blk | x4_zblk, x4_zh, x4_zoff, x4_zvo/zvl |
| Z | answered q | X4_C_DONE = q, X4_C_ERR |

- Transitions:

| from -> to | function | owner | guard |
|---|---|---|---|
| idle -> HOT posted | x4_hot :319 | L | xe_x4, 0 < h <= n; previous answer read |
| HOT -> FIN early | x4_leave :425 | L | last import round |
| HOT -> FIN | x4_fin :469 | L | ok; posts the general rows unless HOT was the end or early posted; exit 91 on mismatch |
| FIN -> taken | x4_take :524 | L | t0 != 0; Z's error 0 else exit 91 |
| Z: HOT/FIN -> answered | x4_zserve :932 | Z | a FIN for an unbuilt HOT builds both; FIN for another block: X4_E_BLK |

- Invariants: Z's receipts root is taken only for a block whose FIN L posted (X4Fin); take before xe_seal_block reads imp_b_rroot and imp_bloom (xe_pipe.tl:990-992); every shared word one writer; L halts rather than seal without Z's root.
- Typed today: X4Fin (minted unit) on x4_take.
- Proposed explicit form: x4_take @after(x4_fin) (both in x3_after: path property, byte-identical). "Taken before the seal reads the roots" crosses xe_exec_run -> xe_seal_block; it would be a ghost in XeExecuted (the session token) or a sealed value made by x4_take and required by xe_seal_block: zero-cost as a ghost.

### xe block on L: execute, roots, seal, keep (XeBlock and its inner order)
- Where: xe/xe_pipe.tl:501 session XeBlock (xe_sel_take :546, xe_exec_run :825, xe_seal_block :987, xe_fin_keep :1217); inside the import's build tail node/import.tl:6707-6727; xpp_fp :801 (footprints interned, xk_hseal).
- Owner: L.
- Order inside the steps (implicit): xpp_fp interns and seals kids -> execution writes the segment (xe_hot_put xe_x3.tl:2913, x3_r3_tick) -> journal mark (xe_x3.tl:2962) -> general segment -> import build tail: state_root_pre (import.tl:6713) -> receipts root xe_rroot (:6716) else trie_root -> imp_st_root (:6720) -> x3_after (x4_fin, x3_after1, x4_take) -> xe_seal_block: copies imp_root, imp_b_rroot, imp_bloom (xe_pipe.tl:990-992), xpp_txroot (:996), header, keccak, vt_node_keep, ovl_seal, vt_mark_ok, vt_rewind_lazy -> xe_fin_keep (xfp_keep frees kids at f = num) -> finalization xe_fin_poll -> xfp_fin (watermark, reclaim).
- Invariants: write set frozen before the root (no state write after imp_st_root; a write resets st_root_ok / d3_wv and is caught only by re-rooting); root before seal; seal before keep; finalize before reclaim (xfp_fin after the stager/r3 watermark).
- Typed today: XeBlock (and Build), @after(pr_fee_own) on the steps; X4Fin.
- Proposed explicit form: imp_st_root @after(state_root_pre) and xe_rroot @after(state_root_pre) in the build tail (one function: byte-identical, AF_T budget 32 permitting). "No write after the root" is not a path property of one function: keep it run-time (st_root_ok / d3_wv) plus the refck state checks.

### Lazy head after a seal (954cc9d)
- Where: node/state_full.tl ovl_home_lazy :971, sf_lazy_set :989, ovl_settle :998, sf_lz_clean :1019, bk_state_home_a :1074, bk_state_home_s :1090, var sf_lazy :158 / bk_home_due :161; node/voter.tl vt_rewind_lazy :972, vt_rewind_to :976; caller xe_seal_block. Disk3: ovl_home_lazy = ovl_home (state_disk3.tl:2091), ovl_settle a no-op.
- Owner: L (the state's process).
- States: home (sf_lazy 0: tables at the committed head); lazy (sf_lazy 1, bk_home_due 1: sealed overlays still applied); open (sf_open 1 or st_in_block 1).
- Transitions:

| from -> to | function | owner | guard |
|---|---|---|---|
| open/home -> lazy | ovl_home_lazy :971 | L | sf_depth > 0 (else ovl_home) |
| lazy -> home | ovl_settle :998 | L | a reader of the head outside a block |
| lazy -> lazy (read served) | bk_state_home_a/s | L | key not written by any applied overlay (sf_lz_clean: capture set still whole) |
| lazy -> open | ovl_open, a block begun on the head | L | ends the lazy head |

- Invariants: every reader of committed state outside a block goes through bk_state_home_* or ovl_settle first (tests/refck_state.tl canaries 8 and 9); a lazy read is skipped only when the key's record is in no applied overlay's capture set of the current epoch.
- Typed today: bk_home_due is "unitless" (a 0/1 switch). Nothing else.
- Proposed explicit form: @effect(headread) on the table readers that bypass the settle, granted only to state_api's readers and bk_state_home_* (effects add no code: byte-identical); a new reader that skips the settle is then 90.

### Journal mark and the cache's tag (x3)
- Where: xe/xe_nst.tl xn_jn :176, xn_jmark :182, xn_jent, xn_jacct :228; xe/xe_nst_d3.tl xn_jn :262, xn_jmark :285, xn_jent, xn_jacct :331 (owner-only, exit 93; mark rules :21-29); xe/xe_x3.tl x3_jm/x3_jset (:240-241, set :2962-2963, cleared :2150, :2630), x3_inv :3029, x3_after1 :3172, cache x3_valid / x3_tag / x3_live (:220-222; check :2185, invalidate :2188, set in x3_sealed :3232); verifier xe_x3v.tl x3v_begin :447 (valid 0 at :267, :484), xe_vfy_end :531 (valid 1 at :547).
- Owner: L (and the verifier's import on the same process).
- States: unmarked (x3_jset 0) -> marked (x3_jm = length after the segment) -> consumed (x3_inv walks [x3_jm, xn_jn)); cache: invalid (x3_valid 0), reflects block D (x3_valid 1, x3_tag D), live this proposal (x3_live 1).
- Invariants: a mark is taken after every checkpoint it can be reverted past (disk3 truncates the journal on a revert); a mark >= xn_jn() means nothing new; the cache is used only when x3_tag == parent; it is valid again only after a seal (x3_sealed) or an imported peer block (xe_vfy_end).
- Typed today: nothing.
- Proposed explicit form: unit XnMark = xn_jmark; on x3_jm and x3_inv's start (types only, byte-identical); sealed X3Tagged for the parent check would need a token through x3_hot's paths (code change).

### Verifier side of the seam
- Where: node/import.tl:6732-6745 (verify: state_root_pre on root-every blocks, trie_root, receipts root compared with the header's), xe/xe_x3v.tl (TL_XE_VERIFY: xe_vfy_begin :426, xe_vfy_end :531), x3v_on, the machine X3vOn (Unread, Off = 1, On = 2; Unread -> Off -> On).
- Owner: L importing a peer's block (vt_apply).
- States: as the cache row above; x3v_on read once.
- Invariants: the verifier's receipts root still goes through trie_root (mpt_root), not xsl_mpt_root (b4ee0d4 changed the build only), and both must give the same bytes (tests/xe_seal mode 1 compares them); the hot run's writes go in only through imp_execute1's plain verify branch, else the import runs every transaction and the cache is dropped.
- Typed today: RootOk / AllOkN on the drivers' count; nothing on the xe side.
- Proposed explicit form: none needed for types; a DST comparison of xsl_mpt_root vs trie_root on the verify path would catch a divergence before a peer refuses a block.

### xe_mem startup regions
- Where: xe/xe_mem.tl xm_plan :96, xm_node :121, xm_open :172, xm_attach :218, xm_attach_all :231, xm_at :130, fault meter xm_fault_warm :242, xm_fault_begin :255, xm_fault_end :261, xm_fault_bad :272.
- Owner: the process that plans (before forks); each forked role attaches.
- States: planning (xm_base 0; xm_rlen[id] 0 or planned once); open (xm_base != 0: plan and node refuse); attached (per child, page tables prefaulted); meter warm (xm_fblk < xm_fwarm) / steady (faults counted bad).
- Invariants: open before any fork, never grown or remapped; every region planned before the open (xs_plan before xm_open); xm_at halts on an unplanned id or an oversized span.
- Typed today: xm_at is @trusted with its proof sketch; nothing types the phases.
- Proposed explicit form: sealed XmOpened = xm_open == 0; as a ghost of xs_open, xq_new and xm_attach (byte-identical): an open of a shared table before the mapping is 116/115.

### TL_XE=2 shadow
- Where: xe/xe_shadow.tl xe_sh_pre :60, xe_sh_post :105 (xe_sh_k: planned k+1, 0 none), called from xe_nb.tl xe_run_tx :1677 and xe_after :1762.
- Owner: L (development mode).
- States: none -> planned k (xe_sh_pre) -> compared (xe_sh_post clears; exit 70 on the first difference).
- Invariants: exec_tx runs between pre and post for the same k; a post for another k is ignored.
- Typed today: nothing. Proposed: leave run-time (a dev check; the token would have to park across the import loop).

### r3 provider caches over the memory store (xe_r3p_mem.tl)
- Where: xe/xe_r3p_mem.tl xpm_ix_ok :146, xpm_ix_build :165, xpm_live :265, xpm_root :282, r3p_sum :548; vars xpm_ixon/xpm_ixw (:85-86), walk cache xpm_cok/xpm_cgen, root cache xpm_rok/xpm_rgen (:99-109), unit XpmNode :98.
- Owner: each W (forked: base snapshot) or L (inline engine: live tries).
- States: index unbuilt / built in this process / built in a forked worker; walk and root caches valid while their st_tgen matches.
- Invariants: forked workers answer from the base snapshot only (state_root just ran before r3_start); inline reads live roots from the account record (xpm_live), never the index copy; a dirty node halts (R3Err.Prov).
- Typed today: XpmNode (a node id, not a root hash). Proposed: generation checks stay run-time.

### Forked workers' listening sockets
- Where: node/hex.tl nd_lfd_add :399, nd_lfd_drop :407 (table nd_lfd/nd_lfk); node/import.tl imp_pdeath_lfd :5517 (unit PdArmed = imp_pdeath until fork :5506); registrations node/val_glue.tl:1674 (consensus), node/val_rpc.tl:109 (RPC); listen retry drivers/sx_validator.tl:3374 (50 tries 100 ms apart, then vd_die(8)).
- Owner: the validator registers; each forked worker drops in its child right after the death signal.
- States: per fd: registered (nd_lfk kind != 0) -> closed in a child (kind 0 there; the parent keeps it).
- Invariants: every fork() child of the validator drops them (70cc366); never in a CLONE_FILES child (rpc_workers: shares the parent's table); a restarted validator retries its consensus listen for up to 5 s (37f683e).
- Typed today: PdArmed (minted until fork) is what the workers take, and imp_pdeath_lfd makes one, so a worker armed by plain imp_pdeath still compiles.
- Proposed explicit form: unit PdLfd = imp_pdeath_lfd until fork; required by the fork() workers (rcw_worker, pr_fx_child, vs_worker, vpx_worker, fpx_worker, spv_child, imp_px_spawn), and @effect(lfddrop) on nd_lfd_drop granted only to imp_pdeath_lfd, so a CLONE_FILES path cannot reach it: both byte-identical.

### Per-transaction work by stage (for fusing kernel + emit + keys + root leaf, and receipt encode + receipts-root leaf)

| stage | function (path:line) | owner | reads | writes |
|---|---|---|---|---|
| kernel | xe_tx xe/xe_kern.tl:765 | L (x3) / shards | record (XR), arenas | result cell, kernel write-set buffer (XM_R_WS) |
| emit to node state (live) | xe_hot_put xe/xe_x3.tl:2913 -> xn_wr / xn_wr_h (:2705-2808) | L | arenas, record keys | state.tl records (journal), dirty marks |
| emit to write set (tests) | xw_put xe_st.tl:923 / xw_se_set :1184 + xw_kk :877 | L / S | key table nibble (XS_K_NIB) | ring entry 40 B + old value 32 B |
| keys | xk_intern xe_st.tl:560 (xfp_intern xe_fp.tl:173); xk_hseal :625 (keccak256_many, 8 a pass); xn_offer xe_nst_c.tl (t32 given to state) | L | raw addr/slot | key table entry, hashed owner/slot |
| early root stream | x3_r3_tick xe_x3.tl:2649 -> sr3_early state_r3.tl:684 | L | dirty records | r3 rings |
| root leaf | r3_wsr r3.tl:5651 / r3_acct :5543 / r3_delacct :5562 (producer); worker apply with r3_heat :1268, r3_written :1306; r3_phase1 :3936 | L posts, W applies and hashes | ring + key table (WSR), or records | trie leaves, hot-leaf list |
| receipt encode, hot (TL_XE=4) | x4_zhot xe_x4.tl:775 (xsl_log / xsl_mlog, x4_abits :673 bloom bits) | Z | record, kept rows | Z value buffer, kept log list at L's offset |
| receipt encode, general | x4_zgen xe_x4.tl:877; on L without x4: x3_tail xe_x3.tl:2825, imp_receipt_tail import.tl:1005, imp_receipt_enc :1038 | Z / L | kept rows, logs | receipt bytes |
| receipt encode (xe_seal API, tests) | xsl_put :1678 / xsl_put_xr :1708 -> xsl_prep :1561 (cum gas, xsl_bhit bits) -> xsl_rput :724 | L | record | xsl_* columns |
| receipts-root leaf | xsl_val :1658 per k then xsl_root :1738 -> xsl_shape (per n, cached) -> xsl_hash :1203 (xsl_fast/xsl_leaf/xsl_leaf_rc, xsl_queue, xsl_flush -> keccak256_many) | Z, or L via xe_rroot -> xsl_mpt_root :1819 (xsl_mkey per entry) | value bytes in place | node references, root |
| tx-root leaf | xpp_txroot xe_pipe.tl:874 (xsl_val of raw bytes, xsl_root) | L (Z too with TL_XE4_TXR) | raw arena | xpp_txr |

Fusion seams the data flow shows: the kernel's written cell, its xn_wr record and (with the write set) its xw_put entry name the same key, and the key's hashed slot is already in the key table once sealed (no second keccak); the r3 leaf needs only that hashed key, the value and the nibble. On the receipt side, x4_zhot builds the receipt bytes that xsl_val then points at, so encode and the ordered-trie leaf (xsl_leaf: header + value copy, then keccak batch) can be one pass per receipt; the shape is fixed by n alone.
- Review corrections (main a6155834):
  - Emit: xn_wr and xn_wr_h are in xe/xe_nst.tl:55, :67 (memory) and xe_nst_d3.tl:185, :42 (disk3); on main xe_hot_put is xe_x3.tl:3111, x3_put_bal :2863, x3_put_nonce :2945, x3_keys :2259, x3_order :2714, x3_r3_tick :2847.
  - Early root stream on disk3: xn_root_early is a no-op there (xe_nst_d3.tl:374); each write streams to r3 as it is made (d3s_aput / d3s_sput -> d3s_live -> d3s_acct_e / d3s_slot_e, state_disk3_r3.tl:680-700), so on disk3 emit and the r3 record are already one call (fusion b).
  - Root leaf: r3_slot (r3.tl:5530) is the slot record the stream uses; r3_wsr (:5651) is the write-set path, which only tests reach on main.
  - Receipts on main: x4_zhot :784, x4_abits :682, x4_zgen :886, x3_tail :3023, imp_receipt_tail :1019, imp_receipt_enc :1052.
  - Missing row: the block item. xpp_block's per-transaction item copy on L reads the same raw bytes as the tx-root leaf; under TL_XE_RSEAL=1 (landing) Z does both in one pass per transaction (xsl_val, then x4_zitem), fusion (c)'s raw-bytes seam on the tx side.

### Open questions
- xe_r3.tl and the D3_XE seam's close/root/register/commit calls have no validator caller at 3c2d60a0: is the write-set path (xw_* -> xr3_* / xc_block -> d3_commit) the target for TL_XE=4, replacing sr3's record stream, or a second backend? The answer decides which of the two hand-offs gets the typed close token first.
- R3Close numbers may start at 0 ("from any first number"): should every producer switch to close + 1 tokens (non-zero) so sessions can carry them, accepting a non-byte-identical change and a bench A/B?
- Who owns the committed watermark rule "min(stager done, r3 closed)" on the in-memory path, where xfp_fin raises it from finalization alone (xe_fp.tl:259)?
- The verifier still roots receipts with trie_root while the build uses xsl_mpt_root: switch the verifier too (same bytes, tested in tests/xe_seal mode 1), or keep the independent implementation as a cross-check?
- Should the streamers iterate xw_coalesce's kept list, or should xw_coalesce compact into a fresh ring range (kept entries, each with its first entry's old value) so every consumer stays range-based? The second keeps xr3_block, xc_block and d3_block_ws as they are.

## xe's environment modes (TL_XE and every TL_XE_* knob), and how a node picks the xe path

All line numbers are at main 3c2d60a0. Two layers pick xe's state machines: the **build** (STATE_FILES=xe, fixed at link time) and the **environment** (TL_XE*, read lazily at run time, once per process, never reloaded). Not on main at 3c2d60a0: TL_XE_SHARD, TL_XE_FIN_W (no hits in src-tl, scripts or docs), TL_XE_DEFER (docs only: docs/EXEC_ENGINE.md:143, docs/engine/disk3.md:914; its xe_dfr.tl is not in src-tl) and TL_XE3_KB (it only exists inside the patch scripts/engine/xe_tb_x3.py:27 applies for an experiment).

**How every knob is read.** Every TL_XE* value goes through node/import.tl imp_env (import.tl:4405). It reads /proc/self/environ into its own mapping on its first call (imp_env_read, import.tl:4390), then parses decimal values, and unset gives the caller's default. xe_getenv (xe_nb.tl:353) is imp_env with default 0. A child forked after the first call inherits the mapping. A child forked before it reads its own /proc/self/environ, which matches its parent's because nothing in src-tl calls setenv. So every process sees the same values, and **no knob can change after startup**. What can differ between processes is *when* each process resolves a value, and so whether it inherited a resolved global or re-read the value itself.

### Build: STATE_FILES=xe (classic vs xe binary)
- Where: src-tl/node/sources.sh:135-156 (XE_FILES from src-tl/xe/xe.files, XE_GLUE = its *_glue.tl lines, SR3_WMIB=6144); sources.sh:141-146 (XE_COLD=disk3: xe_nst.tl becomes xe_nst_d3.tl and STATE_FILES=disk3, else STATE_FILES=full); sources.sh:152-155 (a sed'd copy of rpc_fw.tl with FW_XE = 1 and of xe_src.tl with XSV_ADM = 1); sources.sh:277-278 (XE_HOOK=xe/xe_none.tl unless XE_FILES is set); scripts/node-devnet/build-validator.sh:53 (xe_src_adm.tl plus the XSV_ADM copy in xe_src.tl's place) and :83 (VGP=$XE_GLUE: xe_glue.tl in place of node/val_glue_prop.tl); scripts/node-build/build.sh:32 (XE_PIPE=1: drivers/node_build_xe.tl); scripts/harness/pack.sh:43-46 (XE_COLD=disk3 needs STATE_FILES=xe, else exit 2; it writes the bin/XE_D3 marker); scripts/harness/tempo:346-351 (a bin/XE_D3 bundle defaults TL_XE=3 TL_XE_SRC=0 TL_V3_PF=4 TL_PAR=0 TL_WARM_BUILD=0 unless they are set); sources.sh:297-299 (CANARIES=1 swaps xe_canary_none.tl for tests/xe_canary.tl).
- Owner: the build scripts. At run time nobody can change it.
- States:

| state | encoding |
|---|---|
| classic (full / disk3) | xe/xe_none.tl linked: every xe hook is a @total no-op (xe_none.tl:10-33), FW_XE = 0, XSV_ADM = 0, vgl_vt_node_propose from val_glue_prop.tl:2 (or pipe_glue.tl:131 with PIPE_PROPOSE=1) |
| xe over full | XE_FILES + XE_GLUE, FW_XE = 1, XSV_ADM = 1, STATE_FILES=full (+FULL_R3 files) |
| xe over disk3 | the same with xe_nst_d3.tl, STATE_FILES=disk3, bundle marker bin/XE_D3 |

- Invariants: in a classic build every TL_XE* is inert. The hooks are stubs, and the one TL_XE reader outside xe/ (val_glue.tl:1435) is guarded by FW_XE == 1. XE_COLD requires STATE_FILES=xe (pack.sh:45). STATE_FILES=disk2 is rejected (sources.sh:158).
- Typed today: nothing. The choice is link-time file selection plus two consts patched by sed.
- Proposed explicit form: none needed in tl0. It is already a compile-time fact. A const XE_BUILD (0/1/2) next to FW_XE would let the run-time mode resolution (below) reject TL_XE>0 in a classic build at no cost.

### Run-time path choice inside an xe build (propose and import)
- Where: xe_glue.tl:167 vgl_vt_node_propose; xe_pipe.tl:1295 xg_propose (sets xpp_busy at :1296/1298); xe_pipe.tl:1338 xpp_xfail; node/import.tl:6520-6529 (xok); node/voter.tl:1078-1080 (xe_vfy_begin / imp_execute / xe_vfy_end).
- Owner: the consensus process (leader L when it proposes, verifier when it imports a peer's block).
- States and transitions (per proposal):

| from | to | where | guard |
|---|---|---|---|
| propose | classic vt_node_propose | xe_glue.tl:172-173 | vd_n > 1 and xpp_multi_on() == 0 |
| propose | xe pipeline, lone | xe_glue.tl:177-180 | vd_n <= 1: pr_cls_skip=1, xgg_nospec turns vg_spec off for good |
| propose | xe pipeline, multi | xe_glue.tl:174 | vd_n > 1 and multi on: xgg_nospec_multi turns vg_spec off and reaps a child (pr_fx_reap) |
| xe pipeline | classic, this block | xe_glue.tl:184-188 | xg_propose != 1 and xpp_xfail == 1 (execution failed whole) |
| imp_execute1 | xok=1 (plain build) | import.tl:6522-6523 | imp_build and no deferral, TL_PAR, rq, warm-build or write-back batch |
| imp_execute1 | xok=2 (plain verify) | import.tl:6525-6526 | imp_build == 0 and the same "nothing else on" conditions |
| imp_execute1 | xok=0 | import.tl:6521 | anything else: xe_block_begin returns 0 and the generic path runs |

- Invariants: TL_XE=0 in an xe build still proposes through xe's pipeline (selection, seal and finalization by refs) with generic execution, because vgl_vt_node_propose never reads TL_XE. vg_spec is sticky at 0 once the xe path runs (xe_glue.tl:57-62, :154-164). The verify hooks are skipped while xpp_busy == 1, so the blocks xe's own proposal imports take the generic import (xe_x3v.tl:430).
- Typed today: XeBlock session (xe_pipe.tl:500-505: -> XeSelected by xe_sel_take, ... XeSealed -> by xe_fin_keep) and the Build session for the classic path. The *choice* between them (vd_n, multi, xpp_xfail, xok) is plain u64 flags. xpp_busy is a global flag, not a scope.
- Proposed explicit form: xpp_busy as `@effect(xeprop)` granted only inside xg_propose1's tree, with xe_vfy_begin requiring the absence of the grant. tl0 has no negative effect, so this one stays a run-time flag. xok could be `sealed XeOk = imp_xok;` (a function returning 0/1/2, and xe_block_begin taking an XeOk), so a hand-written ok=1 is 115. That needs one new call at import.tl:6521, so it is not byte-identical: measure the ELF delta.

### TL_XE (0 / 1 / 2 / 3 / 4): the engine mode
- Where parsed (four independent reads, one key):
  1. xe_nb.tl:362 xe_init: xe_mode = xe_getenv("TL_XE="); 4 becomes xe_mode=3 plus xe_x4=1 (:363-366). It resolves lazily on first use: xe_init is called from xe_block_begin (xe_nb.tl:434), xe_seed (:413, offline builder only), xe_vfy_begin (xe_x3v.tl:429), x3_hot (xe_x3.tl:2182, *after* its own xe_mode != 3 test at :2179) and drivers/node_build.tl:2076. Guard: xe_ready (xe_nb.tl:358-361).
  2. xe_src.tl:86 xsv_init (@once, called from @init xe_warm at val_glue.tl:1675, before any fork): TL_XE == 4 makes the v0 feed's slab and raw bytes MAP_SHARED (xo_map) for the sealer forked later.
  3. node/val_glue.tl:1435 vg_par_default (val_glue.tl:1690): FW_XE == 1 and TL_XE >= 3 sets the default TL_PAR workers to 0, because xe_init's own imp_px_dflt = 0 (xe_nb.tl:375) runs only at the first block, after imp_px_init read the default (comment val_glue.tl:1429-1434).
  4. xe_glue.tl:95 xgg_full_init: TL_XE >= 3 sets TL_XE_FULL's default to 2.
- Globals: xe_mode (xe_nb.tl:71: 0 off, 1 on, 2 shadow, 3 x3), xe_x4 (xe_nb.tl:72), xe_ready (:73), xe_run (set at the end of xe_init).
- Default: 0 (unset). The harness's XE_D3 bundles default it to 3 (tempo:347). Benches and tests pass it explicitly.
- What each value runs:

| TL_XE | xe_mode / xe_x4 | runs |
|---|---|---|
| 0 / unset | 0 / 0 | no kernel. xe_block_begin returns 0 (xe_nb.tl:446) and every tx goes to exec_tx. In an xe build the pipeline (selection, seal, finalization) still runs |
| 1 | 1 / 0 | the kernel runs runs of admitted payments inside imp_execute1's plain build branch (xe_block_begin sets xe_blk=1 past the fork, zone and number checks at xe_nb.tl:446-470, then xe_run_tx at :1669 and xe_owns at :1751, the only mode == 1 test). Offline builder M1 mode (scripts/engine/xe_m1_bench.sh:35) |
| 2 | 2 / 0 | shadow: every admitted tx runs alone on the kernel, then exec_tx runs it and the two are compared. The first difference exits 70 (xe_shadow.tl:1-12, xe_sh_pre :60, xe_after xe_nb.tl:1761). A check, never a measurement |
| 3 | 3 / 0 | x3: the pipeline's leading hot segment runs on the kernel in x3_hot (xe_x3.tl:2143, called xe_pipe.tl:830) before the block's import, and xe_hot_put (xe_x3.tl:2913) puts it into the state first (xe_nb.tl:439-443). The general segment runs generic, then x3_after. TL_XE_VERIFY and TL_XE3_* apply |
| 4 | 3 / 1 | x3 plus the forked sealer Z: x4_start (xe_x4.tl:222; at startup from x4_warm, drivers/sx_validator.tl main after node_start, else at the first hot segment from x4_hot) forks Z, which builds the hot and general receipts, receipts root and bloom (and the tx root with TL_XE4_TXR=1). L posts HOT/FIN (x4_leave xe_nb.tl:1659, x3 hooks xe_x3.tl:2500, :2965, :3131-3133). The ring and seen table are exact in the arenas (x4_ring_load xe_x3.tl:2313-2314) |
| >= 5 | 5+ / 0 | **not rejected**. xe_init treats it as "on": it drops TL_PAR's default and indexes accounts. xe_block_begin takes mode 1's path (only xe_owns tests == 1), while readers 3 and 4 treat it as x3-class (TL_PAR default 0, TL_XE_FULL default 2), and xe_summary prints xe=5. By reading, not run |

- Owner: each process resolves its own copy. L (consensus process) resolves it at its first imp_execute or verify. Z (TL_XE=4) is forked by L after xe_init and x3_init ran, so it inherits xe_mode=3, xe_x4=1 and the x3/x4 knobs. Front workers and admission's own process are forked in xin_start (xe_in.tl:458), before L's first block, so they hold xe_ready=0. They never call xe_init (no TL_XE read appears in xe_in.tl, xe_adm.tl or rpc_fw.tl), so the mode does not reach them. The v0 feed's sharing (reader 2) is decided before every fork.
- Transitions (the mode as a machine):

```
              (process start)
                    |
       xe_warm @init: xsv_init reads TL_XE==4 -> shared or private v0 slab
       vg_par_default: TL_XE>=3 -> TL_PAR default 0
                    |
            [unresolved: xe_ready=0, xe_mode=0]
                    |  first xe_block_begin / xe_vfy_begin / x3_hot-after-check / xe_seed
                    v
   xe_init: v=TL_XE ---- 0 ----> [Off]          (xe_run stays 0)
                      |-- 1 ---> [Kernel]
                      |-- 2 ---> [Shadow]
                      |-- 3 ---> [X3]
                      |-- 4 ---> [X3, xe_x4=1] --startup (x4_warm)--> x4_start: fork Z
                      '-- >=5 -> [undeclared: mode-1 path, x3-class defaults]
   (terminal: never left; xe_ready=1)
```

- Invariants:
  - Resolved at most once per process (xe_ready). All four readers must agree. They do only because they read the same immutable environment: readers 2-4 each re-parse instead of reading the resolved mode.
  - **Resolution is lazy, and one consumer looks before it resolves.** x3_hot tests xe_mode != 3 at xe_x3.tl:2179 before calling xe_init at :2182. On a node whose first imp_execute is its own first proposal (a lone validator from genesis), that proposal's hot segment is skipped (xe_mode is still 0), xe_init then runs inside the import, and later blocks get x3. This is safe (generic path) but makes the first block's mode differ from the configured one. By reading, not run.
  - The kernel runs only with no TL_PAR workers (xe_nb.tl:371-375: an explicit TL_PAR=n "still wins, and turns xe off" through xok=0, import.tl:6520-6523).
  - TL_XE=4 requires the shared mappings to exist before Z forks: the v0 slab (decided in xsv_init at startup), the kept receipts and x4_sh (x4_start xe_x4.tl:229-245, imp_keep forced to 1). Z's death halts L (x4_wait, exit X4_HALT).
  - Kernel modes run on T12-T15, outside zones, with block numbers below 2^32 (xe_nb.tl:451-466: xe_bwhy 1-5).
  - refck_x3 forces xe_mode = 0 by direct store (src-tl/tests/refck_x3.tl:1287). Today the global is writable from anywhere.
- Typed today: nothing about the mode. X4Fin (minted unit, xe_x4.tl, x4_fin/x4_take) and XeBlock cover steps *inside* a mode, not which mode is on.
- Proposed explicit form:

```
enum XeMode { Off, Kernel, Shadow, X3, X4 }
sealed XeModeOk = xe_mode_resolve;      // the only maker; exits on TL_XE>=5
var xe_mode: XeModeOk;                  // a store elsewhere (refck_x3's) is 115
```

  xe_mode_resolve would be one @once function called from xe_warm (before every fork, ahead of xsv_init and vg_par_default), so that readers 2-4 read xe_mode instead of re-parsing, and `match` on XeMode at xe_block_begin and xe_run_tx would be exhaustive (rule 80) in place of the == 1 / == 3 / != 0 tests. vg_par_default and xsv_init would get `@after(xe_mode_resolve)` (132; AF_T is 32). The sealed annotation alone is erased (byte-identical) only if xe_init's existing assignment becomes the maker's result. Moving the resolution to startup changes code: it is off the block path (one call at startup, three re-parses removed) and fixes the lazy first-block gap, so it needs an ELF diff and a smoke bench, not a bench A/B. TL_XE>=5 becoming an exit is a behaviour change, and a DST or startup test should cover it.

### TL_XE_FULL (0 / 1 / 2): proposal cadence after a full block
- Where: xe_glue.tl:91 xgg_full_init (key :83, its own TL_XE read :95), xgg_full_after :128, xgg_q_full :113. Called each proposal from vgl_vt_node_propose (:181-183).
- Global: xgg_full (xe_glue.tl:86: 0 unread, 1 off, 2 = FULL=1, 3 = FULL>=2), xgg_bms (the node input's cadence, saved once).
- Default: 0, but 2 when TL_XE >= 3 (so 4 and the undeclared >=5 too). TL_XE_FULL=0 explicitly turns it off under x3. Values >= 2 all behave as 2.
- Enables: after a block whose selection hit a cap or cut tx back (FULL=1: xpp_l_full or xpp_l_cut), or when the ready queue already holds a whole next block (FULL=2: xgg_q_full), vg_block_ms is set to 0 for the next proposal. Otherwise it is restored to xgg_bms. It adds full= and stop= to XP lines.
- Owner: L, consensus process only.
- Legal combinations: any. **TL_XE_FULL=2 does not require TL_XE>=3**: >= 3 only sets the default, and an explicit FULL=2 under TL_XE=0/1 is accepted (nothing checks it). That is harmless: xgg_full_* runs only from xe's glue when it proposes. Measured effect of FULL=2 against 0, N=3 with every chain imported: +36% at 150k and +55% at 200k under TL_XE=4, +13.9% at 150k under TL_XE=3.
- Invariant: vg_block_ms is rewritten each proposal while xgg_full >= 2 (:104-106, :132), so a full skip lasts one proposal.
- Typed today: nothing.
- Proposed explicit form: fold it into the resolved mode record (`enum XeCadence { Node, Full, QueueFull }`, resolved with XeMode, so the TL_XE re-read at :95 goes away). Byte-identical only if left lazy. As a field of the startup record it is one fewer imp_env call, off the block path.

### TL_XE_MULTI: xe's pipeline on a validator of several, and the ref lifecycle it changes
- Where: xe_pipe.tl:512 xpp_multi_on (key :180). Comment block :154-179.
- Globals: xpp_multi (:181: 0 unread, 1 off, 2 on), xpp_multi_x (:183: 1 if TL_XE_MULTI is set non-zero), xpp_nv (:184, written by the glue at each proposal, xe_glue.tl:169).
- Default: on (imp_env default 1). Effective = xpp_multi == 2 and (xpp_nv > 1 or xpp_multi_x == 1) (:522). So a lone validator runs it only when it is set explicitly.
- Read lazily by the first of: vgl_vt_node_propose (xe_glue.tl:172), xe_fin_note (xe_pipe.tl:532, from the voter on each finalization), xe_sel_take (:578), xe_fin_poll (:1161). The value latches. xpp_nv stays 0 until this node's first proposal, so a node that never led ignores fin notes unless TL_XE_MULTI=1.
- Enables (the ref lifecycle switch):

| edge | off | on |
|---|---|---|
| a selected ref whose tx left the mempool (mp_include) | proposed | freed (xe_src_fin), stale= |
| a ref an unfinalized ancestor holds (mh_held) | proposed | back to the queue head after the selection, held= |
| our sealed block named by a finalization (xe_fin_note) | freed only by the walk from the tip | marked xfn_fz, freed at the next xe_fin_poll (fnote=) |
| propose with vd_n > 1 | classic vt_node_propose | xg_propose, speculative child killed (xgg_nospec_multi) |

- Owner: L (selection, fin poll) and the voter in the same process (fin note).
- Invariants: the decision to propose classically or through xe is re-evaluated on every proposal (it depends on vd_n). Fin marks are honoured only once multi is on.
- Typed today: XeBlock covers select -> execute -> seal -> keep. Whether a ref is stale, held or finalized is untyped (array xfn_fz, mempool lookups).
- Proposed explicit form: `sealed XeMulti = xpp_multi_on;` taken as a ghost by the stale/held/fnote branches, so they cannot run on the lone path by accident. It is erased, so byte-identical, as long as xpp_multi_on stays the maker. The per-call xpp_nv dependence must stay run time.

### TL_XE_VERIFY (0 / 1 / 2): a peer block's leading hot run on the kernel
- Where: xe_x3v.tl:85 x3v_enabled (key :68). Hooks xe_vfy_begin :426 and xe_vfy_end :531, called at node/voter.tl:1078-1080 around a peer block's imp_execute.
- Globals: x3v_on (the machine X3vOn: Unread, Off = 1, On = 2), x3v_log (:70: TL_XE_VERIFY=2 also prints an XVB line per block).
- Default: on with TL_XE=3 (x3v_enabled reads TL_XE for it), off under any other TL_XE. 0 is off, 1 and 2 are on, other values are off.
- Effective only if xe_mode == 3, xpp_busy == 0 and x3v_enabled (:430). With xe_x4 == 1 it counts xv_fall and returns (:433-436: Z builds only the leader's receipts). The import's xok must also be 2 (import.tl:6526).
- Owner: the consensus process when it verifies a peer's block. That is any validator while it is not running its own proposal, not a "follower" role check: nothing tests a role, only xpp_busy.
- Rejected combinations: none at startup. TL_XE_VERIFY with TL_XE != 3, or with TL_XE=4, is silently a no-op.
- Invariant: after a verified block, x3's cache tag moves to that block (keep) or is dropped (xe_vfy_end). x3_live must be 0 there (:438-440, "never").
- Typed today: nothing.
- Proposed explicit form: resolve it with XeMode and reject VERIFY=1 under X4 or under anything but X3 at startup (a sealed XeVerify made only when mode == X3). That is a behaviour change (an exit), so it is not byte-identical. The xpp_busy guard stays run time.

### TL_XE_GOSSIP: gossip admitted hot tx to peers
- Where: xe_src_adm.tl:190 xsa_gos_on (key :185), read in xsa_pump :155 and used in xsa_gossip :204. Also read *raw* (xsa_gos == 2, without calling xsa_gos_on) in xe_src_gone, xe_src.tl:531.
- Global: xsa_gos, the machine XsaGos (Unread, Off = 1, On = 2; Unread -> Off -> On). Default off. Only exactly 1 turns it on.
- Linked only with XSV_ADM = 1 (STATE_FILES=xe validator), and it runs only while admission feeds the pipeline (xin_src_on, i.e. TL_XE_SRC=1).
- Enables: hot admitted tx are sent to peers as they reach L's queue. A peer's finalized inclusion frees our copy (xe_src_gone: mp_was_included).
- Owner: L (consensus process). Admission's own process does not gossip.
- Invariants: xe_src_gone relies on xsa_pump having resolved xsa_gos first. Before that it reads 0 and treats gossip as off, which is safe: it only skips an early free. Meaningful only with several validators and TL_XE_SRC=1, and neither is checked.
- Typed today: the machine XsaGos (docs/STATE_MACHINES_PIPELINE.md, "Machines landed"); xe_src_gone still reads the place without resolving it first (an Unread read means off).
- Next: resolve it with the mode, and make xe_src_gone call xsa_gos_on() (not byte-identical).

### TL_XE_SRC and TL_XE_ADM_PROC: who admits, and in which process
- Where: TL_XE_SRC is read in xin_want (xe_in.tl:428, key :205), called from spv_start (node/spv.tl:87) and xin_listen (xe_in.tl:439). TL_XE_ADM_PROC is read three times: xin_init :358 (sets xin_aon), xin_listen :444 (reserves the core) and nowhere it is cached between them.
- Globals: xin_on (:116), xin_aon (:130), xin_role (XinRole: None, Lead = 1 admission+leader or leader only when xin_aon, Worker = 2, Adm = 3 admission's own process), xin_apid, xi_wpid.
- Defaults: SRC=0 (today's mempool intake and the v0 feed), ADM_PROC=1 (default on since 29a20b3).
- Transitions (startup, consensus process):

| from | to | where | guard |
|---|---|---|---|
| start | today's intake (vr_listen) | xe_in.tl:452 | xin_want == 0 (SRC != 1, RPC off, or spv_role != 0) |
| start | rings mapped (xin_on=1) | xin_init :345 | xin_want == 1, from xin_start :459, k workers > 0 |
| rings | workers forked | xin_start :464 rfr_start | vr_fr_n == 0 |
| workers forked | admission process forked (role 3) | xin_afork :484 / xin_achild :515 | xin_aon == 1 and xin_on == 1 |
| any | L role 1 | xin_role_a :593 | xin_on == 1 and xin_role == 0 |

- Invariants: the pool size (xe_adm_size) and xin_aon are chosen before any fork, so every role holds the same values (xe_in.tl:121-123). After xin_afork the account index's single writer is admission's process (xi_wpid = pid, :500). The leader only finds (xi_get_ax). Pool slots below xin_alo belong to admission's process (xe_in.tl:2277, :2296). ADM_PROC without SRC=1 does nothing. SRC=1 needs the RPC on (vr_on) and no split mempool process (spv_role == 0); otherwise it is silently off.
- Children: admission's own process inherits xin_aon and the sizes, and reads TL_XE_ADM_CPU itself (xe_in.tl:517). Front workers read no TL_XE*.
- Typed today: XqBatch / XqP / XqC (`until fork`) for the rings, GasReady for the head facts, FrontReq for a worker's request. The role is the machine XinRole (docs/STATE_MACHINES_PIPELINE.md, "Machines landed"); xin_aon is a plain global.
- Proposed explicit form: `unit XinRole = xin_role_of until fork`, minted per process after its fork in the way XqP/XqC are. xin_aon would be resolved once and stored, so xin_listen's re-read at :444 reads xin_aon (xin_listen runs before xin_init today, so the resolution has to move ahead of both). The unit is erased. The ordering change is a small code change that is not byte-identical.

### Sizing and test knobs (no state machine of their own)

| knob | parsed | default | process | note |
|---|---|---|---|---|
| TL_XE_ACCTS | xe_in.tl:293 xin_acap (admission's index) **and** xe_idx.tl:463 xi_init (L's index) | 131,072 in xin_acap, XI_MAX in xi_init | consensus, before fork | one key, two caps with different defaults and rounding |
| TL_XE_POOL, TL_XE_POOL_RATE | xe_seam_node.tl:374 xe_adm_size | floor XAD_PMIN (XsnPw.Floor) | consensus, before fork (cached in xsn_pn) | an enum XsnPw already records why |
| TL_XE_ADM_CPU | xe_in.tl:517 | ly_hot_cpu(LY_R_ADM) | admission's own process | read in the child |
| TL_XE_SEEN_SB | xe_in.tl:397 | 0 (XSN_SBM) | consensus, before fork | test only |
| TL_XE3_ARRIVAL, TL_XE3_NOR3E, TL_XE3_R3E_N | xe_x3.tl:535-546 x3_init | 0, 0 (r3 early on), X3_R3E_N | L, inherited by Z | x3_init is lazy (first x3_hot or verify) |
| TL_XE4_TXR, TL_XE4_LAG | xe_x4.tl:186-194 x4_init (from x4_start :226 before the fork, and :613) | 0, 0 (capped 1 s) | L, inherited by Z (and published in the control words X4_C_TXR, X4_C_LAG) | |
| TL_XE_CANARY, TL_XE3_CANARY, TL_XE4_CANARY | tests/xe_canary.tl:25 tcx_load | 0 | any | read only in CANARIES=1 builds. Node builds link xe_canary_none.tl, which reads nothing |

### Open questions
- Should TL_XE>=5 exit at startup? Today it runs mode 1's kernel path with x3-class defaults elsewhere.
- Is skipping the first proposal's hot segment (xe_x3.tl:2179 tests xe_mode before xe_init at :2182) intended? If not, resolving at xe_warm fixes it.
- Should TL_XE_VERIFY under TL_XE=4, or with TL_XE!=3, be rejected rather than silently counted (xv_fall) or ignored?
- Should TL_XE_FULL=2 be accepted under TL_XE<3? Nothing forbids it.
- Is it intended that TL_XE_ACCTS gives admission's index (131,072) and L's index (XI_MAX) different defaults?
- Is TL_XE_SRC=1 supported over disk3 (XE_COLD=disk3)? The harness defaults it to 0 there, and nothing checks the combination.
- TL_XE_SHARD, TL_XE_FIN_W and TL_XE_DEFER are not on main at 3c2d60a0. Their sections should be added when they land.

<!-- end: docs/STATE_MACHINES.md; add new rows and sections above this line -->
