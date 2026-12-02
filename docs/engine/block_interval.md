# Bytes per transaction, the block interval at n=4, and the protocol options

Status: analysis, 2026-12-02. Source: a 4-validator tip20 benchmark chain at d340ce2c (STATE_FILES=disk3,
4 x AWS c6id.8xlarge in one region, txgen's tip20 load at 50k offered, two phases of 90 s, one node start each,
pacing off with TL_PACE_NET=1). The questions: how many bytes a transaction costs in a block, what sets the
block interval with four validators, which model of the interval extrapolates, and which levers are this
node's own and which need Rust tempo or the protocol to change.

## Answer

1. **A tip20 transaction is 257 B, 260 B in a block.** A block is at most 8,388,608 B of RLP (Rust tempo's
   MAX_RLP_BLOCK_SIZE). The selection (src-tl/xe/xe_pipe.tl xe_sel_take, node/propose.tl pr_sel_add) counts
   each transaction as the bytes the block holds it in, its raw bytes and their RLP string header (257 + 3),
   against 8,388,608 B less a 1,024 B reserve for the header and the list headers (the real header is ~685 B,
   761 B at most with every u64 field at 9 B) and the extra data: 8,387,584 B, **32,259 of them**. The most an
   8 MiB block can hold with a ~685 B header is 32,261. Before that accounting xe counted 261 B a
   transaction against 8,323,072 B (a 65,536 B reserve) and held 31,889, and the propose path counted 265 B
   and held 31,407; the 32,011 this note gave before (8,323,072 / 260) was neither. Choices the load
   generator makes, with the encoding unchanged, take it to 251, 245, 225 or 192 B: 33.4k, 34.2k, 37.3k or
   43.7k transactions per block.
2. **The interval is serial: verify the parent, then build the child.** On a height where the leader changes
   (77% of heights) interval = ~80 ms + ~10-11 us x parent transactions + ~13-14 us x child transactions,
   R^2 0.74-0.75. With equal blocks that is ~80 ms + ~23.5 us x transactions per block: **a ceiling of
   ~42.5k tx/s** (bootstrap 95% CI 38-49k), ~38k tx/s at a full 8 MiB block.
3. **A one-term fit (interval = a + b x txs of one block) overstates the ceiling.** It sees only the share
   of the other block's cost that correlates with its own block, so its slope is ~12-16 us, not ~23.5, and
   its asymptote is 61-84k (101-113k from the load generator's block timestamps). It is worse on every test
   below, and its residuals correlate 0.67-0.76 with the block it leaves out.
4. **Bigger blocks and smaller transactions do not lift the ceiling** at today's serial cost: they move the
   rate toward ~42.5k, not past it. What lifts it is taking verify or build off the serial path
   (pipelined verify, parallel build), both node-local.

## Bytes per transaction

One transaction of the chain, field by field (RLP, type 0x76):

| Part | Bytes |
|---|---:|
| Type byte and the field list's header | 3 |
| Chain id 3, max priority fee 6, max fee 6, gas limit 4 | 19 |
| The call: list headers 4, to 21, value 1, input 70 (header 2, selector 4, recipient word 32, amount word 32; 43 of the 68 data bytes are ABI zero padding) | 96 |
| nonce_key (U256::MAX, the expiring-nonce key) | 33 |
| nonce (a random u64) | 9 |
| valid_before (unix seconds) | 5 |
| fee_token (0x20c0...00) | 21 |
| Empty access list, valid_after, fee payer signature, authorization list | 4 |
| Signature (secp256k1) | 67 |
| **Transaction** | **257** |
| Its byte-string header in the block's transaction list | 3 |
| **In the block** | **260** |

Cuts that keep the encoding (each row includes the ones above it, except the last, which is its own shape),
as transactions per 8,387,584 B (the selection's budget with no extra data):

| Bytes in block | Change | Transactions per block |
|---:|---|---:|
| 260 | today | 32,259 |
| 251 | nonce 0, with uniqueness from a max-fee bump instead of a random nonce | 33,416 |
| 245 | and priority fee 0, gas limit 65,000 | 34,235 |
| 225 | and fee_token omitted (each sender needs a setUserToken first) | 37,278 |
| 192 | a 2D nonce (key 1, nonce under 2^24), no valid_before, priority fee 0, gas limit 65,000, fee_token omitted | 43,685 |

At 251 B and below this node's own 32,768-transaction cap per block (PR_MAXTX) binds before the byte budget;
Rust tempo's consensus cap is 65,536 (MAX_BLOCK_TRANSACTIONS). The 2D nonce row gives up the expiring nonce's
replay window for a per-key sequence.

## The interval, per height

From the proposers' P lines (one per height: height, view, txs t, send time w, build b, the child's
parent-arrival-to-send pa_ms and wait_us). Interval = w(n+1) - w(n). Heights where parent and child each hold
at least 1,000 transactions. p50, phase 1 / phase 2:

| Stage | ms |
|---|---|
| Interval, leader changes (195 / 213 heights) | 404 / 353 |
| Delivery: the parent's send to its arrival at the next leader | 30 / 26 |
| The next leader's verify of the parent and the notarization wait | 183 / 152 (13.2 us per parent transaction) |
| The child's build (select 15 / 14, execute 144 / 136) | 183 / 173 (12.9-13.1 us per child transaction) |
| Interval, same leader (55 / 64 heights; it does not verify its own parent) | 258 / 234 |
| Cadence wait (pace) | 0 at every height |
| Proposal to finalized on the last of the four | 505 / 448 |

## The model

Fitted on the same heights (leader changes, both blocks at least 1,000 transactions), tp the parent's
transactions, tc the child's:

| Form | Phase 1 (n 193) | Phase 2 (n 211) |
|---|---|---|
| **Two terms: a + bp x tp + bc x tc** | **86.2 ms + 10.90 us x tp + 12.69 us x tc**, R^2 0.739, residual sd 54.7 ms, 10-fold CV MAE 40.1 ms | **78.1 ms + 9.43 us x tp + 14.10 us x tc**, R^2 0.750, sd 53.0, CV MAE 34.9 |
| Child only: a + b x tc | 170.4 + 16.25 us x tc, R^2 0.486, sd 76.7, CV MAE 57.8 | 153.7 + 16.31, R^2 0.522, sd 73.3, CV MAE 56.2 |
| Parent only: a + b x tp | 224.9 + 14.18 us x tp, R^2 0.467, sd 78.0, CV MAE 61.4 | 238.4 + 11.87, R^2 0.375, sd 83.8, CV MAE 67.1 |
| Ceiling 1 / slope (two terms: 1 / (bp + bc)) | two terms 42.4k (95% CI 38.4-49.2k); child 61.5k; parent 70.5k | two terms 42.5k (38.3-48.9k); child 61.3k; parent 84.2k |

Parent and child sizes correlate only 0.29 / 0.20, so the two costs separate cleanly. The stages agree with
the terms: the verify-and-notarize stage depends on the parent (14.1-14.6 us x tp, the child's coefficient
negative when added) and the build on the child (11.7-12.0 us x tc, the parent's 0.2-0.5).

Tests of which extrapolation holds (bias = actual - predicted, mean ms):

| Test | Child only | Two terms |
|---|---|---|
| Parent much bigger than child (tp >= 1.5 tc; n 14 / 10) | +66 / +65 | +15 / +15 |
| Child much bigger than parent (tc >= 1.5 tp; n 41 / 48) | -74 / -63 | +7 / +10 |
| Balanced (n 138 / 153) | +15 / +16 | -4 / -4 |
| Fit on small heights (both under 14k), predict big ones (both 18k or more, ~20-21k transactions, interval 558 / 582 ms; parent only: +58 / +161) | +23 / +132 | -5 / +85 |

The big heights ran 36.3k / 36.1k tx/s; the two-term model predicts 565 ms for phase 1's (558 measured). In
phase 2 every form under-predicts the big heights, the two-term least, so if anything the cost per
transaction grows with block size and the ceiling is at or under ~42.5k.

Same-leader heights fit the same shape without delivery: 58 ms + 8.8 us x tp + 10.9 us x tc (phase 1) and
66 + 8.8 + 11.6 (phase 2), R^2 0.60. The leader skips its own verify but waits for the other three to verify
the parent and vote: interval less build is 142-145 ms p50, ~11.5 us per parent transaction. The handoff
fit over-predicts these heights by the ~20 ms delivery and the somewhat smaller slopes (319 / 267 ms against
251 / 234); the child-only fit lands near them (276 / 227) only because their parents are large (13.3-13.8k)
and their children small (4.5-6.5k), so its two errors cancel.

**The agreed model:** interval = a + bp x t(parent) + bc x t(child), with a ~80 ms on a leader change (~12-28 ms
less on the same leader), bp ~10-11 us (the next leader's verify and the votes), bc ~13-14 us (the build).
In steady state, t(parent) = t(child) = T: interval = a + ~23.5 us x T, throughput T / (a + 23.5 us x T),
under ~42.5k tx/s whatever T is. A full block today (32,259) gives ~840 ms and ~38k tx/s; 43,685 (192 B)
gives ~1.1 s and ~39k tx/s.

## Protocol notes

- **Block time is not a consensus rule.** Rust tempo's --consensus.target-block-time (default 550 ms,
  DEFAULT_TARGET_BLOCK_TIME) paces its own payload builder. Validation asks only that a block's timestamp be
  greater than its parent's (TimestampIsInPast).
- **8 MiB is consensus.** A block whose RLP exceeds MAX_RLP_BLOCK_SIZE (8 MiB), or holds more than 65,536
  transactions, is rejected.
- **Gas is the next cap.** The genesis gasLimit is 5.0 Bgas and a tip20 transfer uses 52,367 gas: 95.5k
  transactions per block at most. 24 MiB of 260 B transactions (~96k) needs ~5.03 Bgas, just over it.
- **Rust verifies more slowly.** Rust's newPayload costs ~22 us/tx (docs/engine/netbench_gap.md) against this
  node's ~13 us of verify and votes per transaction, so a network with Rust validators has a larger bp.
- **Bigger blocks alone stop near 42.5k tx/s** at today's serial cost (above).

## Options

Node-local: this node changes alone, the blocks and votes stay the same, Rust validators are unaffected.
Rust: needs Rust tempo or the protocol to change.

| Option | What changes | Effect under the model | Where |
|---|---|---|---|
| Pipelined verify | The next leader starts building the child when the parent arrives and verifies the parent alongside; it votes only after verifying, and drops the build if the parent fails or is not notarized | interval ~ a + max(bp x tp, bc x tc): the ceiling moves to 1 / bc, ~70-79k tx/s (est.) | node-local |
| Parallel build | The child's execution (136-144 ms of a 173-183 ms build) split across lanes, the block byte-identical | halving bc gives ~1 / (bp + bc/2), ~58-61k (est.); with pipelined verify the bound moves to verify | node-local |
| Build deadline | Selection stops at a time budget (today the selection cap stops 9-10% of blocks) | bounds each interval and the latency, not the cost per transaction: the ceiling stays ~42.5k | node-local (Rust's builder already stops at a time budget) |
| Cadence | The target interval between proposals | pace was 0 at every height: a shorter cadence changes nothing here, a longer one only adds wait | node-local (Rust's target block time is local too) |
| Smaller transactions | The cuts above | more transactions per block, the same ceiling; fee_token omitted needs a setUserToken per sender | load generator; no protocol change |
| Bigger blocks | Over 8 MiB, 65,536 transactions or 5.0 Bgas | toward ~42.5k, not past it, until bp or bc falls | Rust: consensus rule and genesis |
