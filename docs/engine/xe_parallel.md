# xe: why the parallel segment equals sequential execution

Status: 2026-11-28, B3. Model and property test: src-tl/xe/xe_ref.tl (sequential, parallel with K shards, builder, verifier, digest), src-tl/xe/xe_adv.tl (adversarial block generator), src-tl/tests/xe_prop.tl (`GROUP=xe bash scripts/test.sh`; 500,000 blocks in xe_prop.heavy). xe's parallel kernel (src-tl/xe/xe_par.tl, below) is checked against its serial twin by src-tl/tests/xe_par.tl. The serial kernel (src-tl/xe/xe_kern.tl) is checked against xr_seq_tx and xr_seq_block on the same generator's blocks by src-tl/tests/xe_kprop.tl (its header lists the translation; 500,000 blocks in xe_kprop.heavy).

The hot shape (each must hold, else the transaction is general and runs in the serial segment after the parallel one):
- a 0x76 transaction at T12+ on the expiring nonce key with valid_before in (now, now + 300], no keychain signature, no key authorization, no authorization list;
- fee payer == sender;
- exactly one call: transfer(to, amount) (68 bytes, selector 0xa9059cbb) into an initialized, unpaused TIP-20 whose policy is ALLOW_ALL with no registry binding;
- the recipient has no receive policy, and the keychain's transient slot holds no transaction key;
- the recipient is nonzero, not a TIP-20, not virtual (TIP-1022), not the receive-policy guard, and not the fee manager or any account the fee path writes;
- the fee token is a USD TIP-20 equal to the block coinbase's validator token. Otherwise there is an AMM swap, and the pool reserves are an order-dependent shared cell;
- plain block execution: no simulation, no tracer.

General transactions include sponsored ones (fee payer != sender), access keys and keychain spends (per-key spending limits are shared state), 2D and protocol nonces (per-account sequences), CREATE, batches, transferFrom/approve/mint/burn, AMM fee routes and contract calls. The builder orders the block [parallel segment][serial segment]. A verifier treats the leading hot transactions as the segment.

The conservative check (a failure on any transaction means the builder defers it and the verifier runs the block serially):
1. Static validity: price, gas limit within the block's and at least intrinsic, the window.
2. Debits. Walk each sender's transactions in block order. Require gl * max_fee_per_gas <= committed[fee token][s] - s's earlier debits in the block. Then require amount <= committed[t][s] - earlier debits, less this transaction's charge gl * price when the fee token is t. Every credit (incoming transfers, fee refunds) is ignored. The check uses max_fee_per_gas, as hd_aa does, not the charged price.
3. Zero balances. When amount > 0, the sender's bound after the transfer is > 0. When amount > 0 and the recipient is not the sender, the recipient's committed balance in t is greater than all of its debits in t in the block. This is checked at the merge, the one place that sees the recipient's shard.
4. Nonce. Position j of the segment marks ring slot (ring_ptr + j) mod R, and j < R. The committed seen[h_j] <= now. The committed seen[old_j] <= now, where old_j is the committed ring[slot_j]. h_j differs from every earlier h_i, and old_j differs from every earlier h_i.
5. Block gas: sum of gas limits <= block gas limit. hd_aa checks only each transaction's own limit, so this is the builder's job.

Why it holds:
- Debits. Every debit of an account comes from its own transactions, because fee payer == sender == transfer source. Its shard runs those transactions in block order, so the shard's bound is the committed balance less exactly the debits sequential execution has applied by then. Every earlier transaction passed: it charged gl * price and, when its call succeeded, the amount. The sequential balance is that bound plus the credits received so far, which are >= 0. So each check that passes on the bound passes sequentially: the fee check (>= gl * max_fee), the precharge (>= gl * price), and the transfer's InsufficientBalance check (the call succeeds).
- Gas and status. A transaction's gas depends on its own fields (fee token == transfer token warms the token's slots and the sender's balance slot) and on which of the sender's and recipient's balance values are 0: at transaction start, after the precharge, after the transfer. The SSTORE table and TIP-1060 make these matter: x -> 0 mints a credit to the token's counter (a shared cell), 0 -> x pays 245,000 gas and settles against that counter. Condition 3 makes every such value nonzero in both executions. A bound > 0 implies the sequential value is > 0. The recipient's lower bound, committed less all its debits, is >= 1 throughout. The equalities the SSTORE table reads (orig vs current vs new) are unchanged, because all three sequential values differ from the bound's by the same credit sum. So no credit is minted or spent, and gas, refund (0 from T7), charge, refund to payer and status are the same in both.
- Commutative effects. Each transaction's effects are additions and subtractions: sender minus charge and amount, recipient plus amount, sender plus refund, fee manager plus actual (its "an underflow writes nothing" never fires: it just received the charge), collected_fees[coinbase][fee token] plus actual. The owner shard of each cell applies them in any order. No intermediate value is read, because every check was proven on the lower bound. Credit counters are untouched.
- Nonce. With every transaction valid, the pointer advances once per position, so slot_j is known ahead. Positions interact only through equal hashes:
  (a) the same hash inserted twice: sequential execution rejects the later one as a replay, so it is excluded;
  (b) one slot written twice (j >= R): the later finds the earlier's live entry, so it is excluded;
  (c) a hash inserted at i and evicted at j > i: still live at j, so it is excluded;
  (d) a hash evicted at j and inserted at i > j: allowed. The merge applies every eviction (seen = 0) before every insert (seen = valid_before), which is the sequential result.
  Evicting one hash twice writes 0 twice. seen only rises to a value > now or drops from <= now to 0 within a block, so a committed check that passes passes sequentially.
- Receipts and the rest. Cumulative gas is a prefix sum of per-transaction gas, the bloom an OR, fees a sum. The serial segment then runs on the merged state, as sequential execution continues past the segment. None of the checks depend on K.

Guarantee: when nothing is flagged, the result is byte-identical. Otherwise only the transactions before the first flagged one are known to match one by one, so the verifier runs the whole block serially. tests/xe_prop checks all of this on adversarial blocks for K = 1, 2, 3, 8. Each of four broken variants of the parallel model fails: credits counted, the zero-balance rule dropped, the nonce conflict rule dropped, inserts merged before evictions.

## What the real handler does that the claim rests on (file:line at 5ba9c7bf)

1. The claim as stated is not enough. Per-transaction gas depends on zero balances. The transfer lane refuses x -> 0 and 0 -> x (src-tl/node/handler_ft.tl:1345 sender, :1364 recipient, "a TIP-1060 credit") and the generic path charges for them: node/pc.tl:362-367, exec/tempo.tl:393-470 (tp_sstore_credits), exec/tempo.tl:500-548 (tp_settle_credits). On a transfer token balance (not the fee payer's fee-token slot), x -> 0 mints a credit on the token's counter. 0 -> x pays an extra 245,000 (TP_CREDIT_VALUE, exec/tempo.tl:30) in the default Refund mode and is refunded at the end only for as many credits as the token's counter holds (credits other transactions mint). A recipient whose balance is 0 at commit but credited earlier in the same block pays different gas, and so do the refund, the payer's balance and cumulative gas. Hence conservative condition 3 above. Mutant 2 shows it is needed.
2. Not every x -> 0 mints. The fee payer's fee-token balance slot is non-creditable (collect_fee marks it), so emptying it only reads the counter: node/pc.tl:362-364 (np_noncred, np_credit_read at pc.tl:438). I modelled it: when fee token == transfer token, a sender emptying its balance mints nothing.
3. SSTORE gas uses the value at transaction start (state.tl:1411/1437 reset orig at tx begin). With fee token == transfer token the precharge has already written the sender's slot in the same transaction, so the transfer's SSTORE is warm (100) instead of reset (2900), and the paused, binding, slot-7 and from slots were warmed by the fee lane (handler_ft.tl:808-930). Gas differs by about 10k between fee token == transfer token and !=, though it is static per transaction. T7 table: SET 5100, clear refund 0, refund cap = gas used (exec/gas.tl:297-300).
4. The fee check uses gl * max_fee_per_gas (handler.tl:2676, hd_ftf_resolve :798), but the charge is gl * effective price (handler.tl:2809). Both round up separately: ceil(gas * price / 1e12) (handler.tl:23, hd_spend :1039). The conservative bound must use the max fee.
5. Order in hd_aa: fee check (2683-2694), then nonce mark (2751, hd_inv 17 at 2756), then precharge (2809ff). Any failure drops the whole journal (hd_tx_drop). A call failure reverts only the call (jr_revert(snap), 2893/2981): the fee and nonce stay, status 0, gas consumed. I modelled InsufficientBalance as a revert that keeps the gas used so far, and out of gas as consuming all of gl.
6. The ring holds 3,000,000 entries from T11, not 300,000 (handler_ft.tl:628; pc_lg_nonce.tl:153/174/215/217 has 300000 pre-T11 and 3000000 from T11). The window is (now, now + 300] (handler_ft.tl:590). hd_aa first rejects now >= vb (handler.tl:2303, inv 4) and vb == 0 (2723, inv 16).
7. The replay test is seen[h] > now (handler_ft.tl:600), so a hash whose valid_before has passed can be reused at once even while it is still in the ring. A hash can then sit in two ring slots. Its single seen entry blocks eviction of the older slot until the newest valid_before passes (6, handler_ft.tl:616), and evicting either slot clears it (618-620). The model reproduces this.
8. Eviction is checked against the hash at the slot, so the "per-position independence" needs three in-segment exclusions (dup hash, slot reuse when the segment is longer than R, insert at i < evict at j) plus an evictions-before-inserts merge order. Mutants 3 and 4 show both are needed. Because the j-th slot is ring_ptr + j only if every earlier hot transaction marked, any invalid hot transaction in the segment must be flagged.
9. Fee post: the fee manager's balance less the refund, where "an underflow writes nothing" (handler_ft.tl:965-972), then the payer plus the refund, then collected_fees[coinbase][validator token] += actual (1031-1044). That cell is keyed by coinbase. The fast lane requires the validator token == fee token (840, 955). Otherwise there is an AMM route, which I put outside the hot shape (pool reserves are order-dependent).
10. hd_aa checks only each transaction's gas limit against the block gas limit (handler.tl:2282). The cumulative limit is the builder's. Self-sponsorship is invalid from T2 (handler.tl:2544). hd_ft_admit refuses sponsored transactions (handler_ft.tl:62) and any TL_PAR record (px_rec != 0, :55), so the existing parallel importer and the lanes never run together.
11. The transfer lane sends to the generic path any self-transfer (handler_ft.tl:1220), any recipient that is a TIP-20, virtual or the guard, and any receive policy. The model gives self-transfers the generic semantics: same slot written twice, warm second load, and refund 2800 when the slot returns to its original value. It keeps them in the hot shape, which the property shows is sound under condition 3. The access set is then {sender, fee token, token}.
12. Modelling decisions that do not touch the claim: fixed intrinsic gas (35,000) and floor; price scale 1e3 instead of 1e12 so rounding bites; the window and ring size are parameters (2-12 s, 16-64 slots); one 2D nonce key per account; the fee manager is a cell, not an account; the bloom is one bit per log.


## The kernel (X-M2)

Code: [src-tl/xe/xe_par.tl](../../src-tl/xe/xe_par.tl) (xe_par_block, xe_ser_block, the phases; prefix xy_), [src-tl/xe/xe_pool.tl](../../src-tl/xe/xe_pool.tl) (the shard pool, prefix xh_, which xe_topo.tl replaces). Test: src-tl/tests/xe_par.tl (GROUP=xe). Benchmark: scripts/engine/xe_par.sh (src-tl/xe/drivers/xe_parbench.tl).

xe_par_block(blk, n, ws, dg) runs n of the kernel's records (xe_kern.tl, XE_REC bytes each) on P shards over the kernel's state; xe_ser_block(blk, n, ws, dg) runs the same records through the kernel's own xe_batch on one core. Both leave each record's status, gas and fee in its out words, and the digest words at dg: a sum over transactions of a mix of (position, out words), total gas, total fees, write-set bytes. When xe_par_block returns 0 the state and every out word equal xe_ser_block's.

**Flagged blocks.** xe_par_block returns 1 + the first flagged position and the committed state is exactly as before the call: route, phase A and the merge check write no state (only private maps, the shards' lists, the shared debit/credit cells, which are zeroed before return, and the records' out words, which then mean nothing). There is no undo log and no shadow copy. The builder defers the flagged transaction; a verifier runs the block with xe_ser_block from the same state. Every position before the first flag passed phase A with the serial run's status, gas and fee.

**Ownership.** Account idx belongs to shard idx % P (or contiguous ranges of [0, nacct): the benchmark measures both). A replay hash belongs to the shard whose range of seen cells (2^23 / P each) holds its home cell. The leader L, the calling process, is shard 0; P - 1 workers are forked once by xy_open, pinned one per CPU, and sleep on a futex between blocks.

**Phases**, each ended by a barrier (L gathers every worker at the step, does its serial part, releases it with a decision):

| phase | each shard | state |
|---|---|---|
| route | its n/P slice of positions to their senders' owners | reads |
| A | its senders' transactions in block order: the static checks, the fee check on gl * max fee and the transfer against committed less the sender's own earlier debits (credits never counted), the sender's zero-balance rule, the nonce at slot ptr + j against the committed seen and ring; a pass writes its out words, adds its debits to its own accounts' debit cells, sends a credit to the recipient's owner and an insert and an eviction to the hashes' owners; a failure flags it and stops its sender | reads |
| M | its credits: the recipient's committed balance above all its own debits (condition 3's second half), committed plus all credits below 2^128; its hashes: a hash inserted twice, a hash evicted at j after an insert at i < j (the later position is flagged) | reads |
| L | the first flag over all shards, and the fee manager's balance and collected fees against overflow: a flag ends the round | |
| B1 | its balance cells, once each (committed - debits + credits), then its evictions | writes |
| B2 | the ring slot of each hash it owns, then its inserts (every eviction before any insert) | writes |
| L | ring pointer, fee manager balance, collected fees, status count | writes |

A sender stops at its first flag: none of its later transactions runs, so its debits count only up to there. Every flag then depends on the block alone, not on P (the test checks that the first flag is the same for P 1, 2, 3 and 8, and equals an independent reference's).

**Seen table.** The seen table is open addressing over the whole table, so a shard changes only cells of its own range: an eviction or insert whose run (its home to the first empty cell) reaches the range's end goes to L, which runs those alone after the phase's barrier (with the ranges' ends at 2^23 k / P, a few in a million at the steady state's load).

**Write set** (ws != 0): each shard emits the final value of each key it owns into its own slice, once a block: the kernel's XW_BAL per balance cell, XY_W_RING (slot, hash) and XY_W_SEEN (expiry, hash; 0 when evicted and not inserted again); L appends xe_close's entries. xe_st.tl's kids come when L interns the keys.

**Not here:** cumulative gas per receipt (the block total only), logs and blooms (the kernel has none), the block gas limit's sum (condition 5, the builder's: the kernel checks each transaction's own limit).

**Memory.** The pool's shared regions (the shards' arenas, the debit/credit columns, the write-set slices) are xe_mem.tl regions XM_R_PAR, XM_R_PDC and XM_R_PWS (xy_plan, before xm_open, beside XM_R_KERN for the state); every worker calls xm_attach before its first block, since a forked process has none of the shared mapping's page tables. The benchmark meters page faults per block in L and in every worker (faults=, wfaults=: 0 on the Hand). Without a plan (the test's five states) xy_open maps the regions itself. The seen table is used only through xe_kern.tl's functions: xe_seen_find, xe_seen_put, xe_seen_del, and the queries added for this kernel, xe_seen_home, xe_seen_val, xe_seen_run (where a probe run ends, for the range check), xe_seen_slot and xe_pf_seen.

**Tokens.** XhOwn (unit, until fork) is a process's own shard identity: made by xh_own in the process that uses it, so a worker cannot pass on the leader's identity it inherited. A round is session XhRound on L (posted, gathered, released, finished on every path) and XhTurn on a worker (taken, arrived at, rested).

**Tests** (tests/xe_par, 2,000 blocks; tests/xe_par.heavy 20,000): five copies of the kernel state in lockstep, S serial and four parallel ones with P 1, 2, 3, 8 of one pool. Blocks have shared recipients, senders spending their whole balance, recipients at 0, balances near 2^128, a fee manager near 2^128, duplicate and replayed hashes, hashes evicted earlier or later in the same block, hashes in two ring slots, ring wrap, colliding seen tags and seen runs across the shards' ranges (homes clustered below the ranges' ends; chains also force deferral with a margin). Half are built (the reference's flags dropped one by one). Per block: the flag equals the reference's for every P; a flagged run leaves the state as it was, and running the block serially then matches S; an unflagged run's state digest and out words equal S's and every serial transaction is XE_OK; before a flag, phase A's out words equal the serial run's; the write set names each balance key once with its final value. Every chain end checks the seen cells logically against S. Three mutants must fail: no recipient zero-balance rule, inserts merged before evictions, no sender zero-balance rule.


**Measured** on the bench box (EPYC 9254, CPUs 0-7, 2 MiB pages; scripts/engine/xe_par.sh N=3, blocks of 20,000 transfers in the steady state; the branch at 4d0cbfa, before the kernel's 8-byte seen cells), ns per transaction, medians:

| run | 20k accounts | 1M accounts | vs serial |
|---|---|---|---|
| xe_ser_block, one core | 114.9 | 134.7 | 1 |
| xe_par_block P=1 | 261 | 337 | 0.44 / 0.40 |
| P=2 | 153 | 187 | 0.75 / 0.72 |
| P=4 (contiguous ownership, pmode 1) | 77 | 99 | 1.49 / 1.36 |
| P=6 | 54.5 | 67.2 | 2.1 / 2.0 |
| P=8 | 85 | 97 | 1.35 / 1.39 |

At P=8 the shards span CCD0 and CPUs 6-7 of the next CCD, and the barrier wait grows to about 350 us a block. The three passes cost 2.3-2.5x the serial kernel's one at P=1, so sharding pays only within one CCD (P=6, 2x), and the hot transfer shape does not need it: the serial kernel alone runs it at about 95-115 ns/tx (with the 8-byte seen cells), far inside the budget. xe_par_block stays for the heavy and footprint-bound operations, where a transaction's own work dwarfs the three passes.

