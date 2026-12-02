# Protocol invariants: tempo's runtime checks, tempolang's specs and the Lean proofs

tempo's `crates/invariants` checks protocol invariants at run time (47 IDs in
its INVARIANTS.md). This catalogue maps each one, and the nonce invariants, to
the tempolang code it concerns and to a target level, and records what the
Lean semantics of tl-ledger (lean/Ledger/) proves about it (lean/Invariants/).
The chain from these theorems to the node, and its gaps, is in README.md.

## Proved in Lean

Every theorem below quantifies over every op of its spec, every argument and
every state where its premise holds (an op that reverts or faults leaves the
state as it was), over the spec's AST as the parser bridge builds it from the
source with the sha256 in lean/Ledger/Specs/NAME.lean (MANIFEST.tsv; checked
by scripts/ledger-specs.sh --check). Axioms: propext, Quot.sound,
Classical.choice only (scripts/ledger-axioms.sh). "invariant NAME" theorems
are about the spec's own declared invariant as tlc run evaluates it
(Ledger.Inv.holds, which the differential fuzzer compares with interp.tl's
after every op). Step invariants (old(..), when) are proved in the cell-wise
form their text states.

## Scoreboard

Of tempo's 47 runtime checks, as their specs state them:

| Status | Checks |
|---|---|
| proved for every op (spec-level) | TEMPO-TIP20-SUPPLY-CAP (tip20, tip20_core, tip20_node), TEMPO-TIP20-BALANCE-SUM (as ==, stronger than the check's <=), TEMPO-TIP20-ROLE-AUTHZ (tip20.tl, tip20_role_authz; the node's mint path stays (c)), the state-delta half of TEMPO-TIP20-TRANSFER-EVENTS (tip20.tl, per op exact), TEMPO-ACCOUNT-COMMITMENT-KEPT (configurable_once), TEMPO-FEE5 (fees.tl, per token as an equality; Invariants/Fees/Custody.lean), TEMPO-FEE5-STEP (fees.tl, per token, given the driver's exact is_fee_manager flag) |
| proved in a weaker or summed form | TEMPO-AMM14 (per pool on fees.tl and fee_manager_node.tl, without the 1000 margin), TEMPO-AMM30 (only its u128 reserve range: fee_manager_node.tl both reserves, fees.tl the validator reserve), TEMPO-DEX10 (internal and escrow totals, no holdings cell in the spec) |
| proved as per-op contracts (ledger part; the transient words are state, their seeding from the transaction is level c) | TEMPO-ACCOUNT-GRANT-AUTHORITY (caller = tx origin from T2, no admin access key from T14, at the caller's own key rows; per op and over whole runs, Keychain/Grant.lean), TEMPO-ACCOUNT-COMMITMENT-BY-SELF, UPDATE-QUORUM, UPDATE-VERSION (the version; the salt is not ledger state), UPGRADE-ROOT, UPGRADE-FRESH, UPGRADE-CONFIG (version 1; the hash is not ledger state) |
| level (a) or (b), not proved in Lean | AMM2, AMM3, AMM4, AMM5, AMM30's pool shape, AMM-EXIT, DEX10-STEP (per-op ensures and keyed forms; check.tl proves the stated clauses) |
| proved per op and over whole runs of the spec (lean/Invariants/Keychain/) | KEYCHAIN-REVOKED-KEY-SPENDS (revoked_once, revoke_permanent), KEYCHAIN-EXPIRED-KEY-SPENDS (expired_never_spends), KEYCHAIN-SPEND-LIMIT per op (xfer_ok, approve_ok: non-periodic exact, periodic within remaining or max; the block sum is level c), and max_u128_row for every op and run (Limits.lean) |
| level (c): node behaviour | TRANSFER-EVENTS (the link to logs), CLAIM-AUTHORITY, BLOCK-GAS-MONOTONIC and the remaining TEMPO-ACCOUNT-* checks |

Nonces: nonce.tl nonce_mono and ptr_bound, tip20.tl's permit nonce_mono and
receive_policy_guard's nonce_bound and nonce_mono are proved, and so is
nonce.tl's nonce_u64 (lean/Invariants/Nonce/Ops.lean). Over whole runs
(any ops, any arguments, the host writing externs, a clock that never goes
back; lean/Invariants/Nonce/Run.lean), a used 2D nonce never becomes current
again and a marked (hash, valid_before) never marks again
(lean/Invariants/Nonce/Replay.lean).

All of these are about the specs under the Lean semantics; README.md says
what links them to the node.

TIP-20 per op (Invariants/Tip20/, namespace Invariants.Tip20; examples/tip20.tl, every op, argument and state; 37 theorems):

| Theorem | Clause | What / catalogue |
|---|---|---|
| `Invariants.Tip20.tip20_role_authz` | requires of the role-gated ops | TEMPO-TIP20-ROLE-AUTHZ: mint*, burn*, pause, unpause, burn_blocked, burn_at and the admin ops complete only when the caller held the role |
| `Invariants.Tip20.tip20_supply_up_issuer` | cells of total_supply | whatever op raises the supply had a caller with ISSUER_ROLE |
| `Invariants.Tip20.tip20_supply_down_burner` | cells of total_supply | whatever op lowers the supply had a caller with ISSUER_ROLE, BURN_BLOCKED_ROLE or BURN_AT_ROLE |
| `Invariants.Tip20.tip20_paused_frozen` | cells of balance, total_supply | while paused, no op moves a balance or the supply |
| `Invariants.Tip20.tip20_paused_by_roles` | cells of paused | paused changes only under PAUSE_ROLE or UNPAUSE_ROLE |
| `Invariants.Tip20.tip20_config_by_admin` | cells of supply_cap, transfer_policy_id, logo_uri, next_quote_token, quote_token | the admin configuration changes only under DEFAULT_ADMIN_ROLE |
| `Invariants.Tip20.tip20_roles_by_admin` | cells of roles | a role changes only under its admin role, or by its holder renouncing it |
| `Invariants.Tip20.tip20_role_admins_by_admin` | cells of role_admins | a role admin changes only under the current admin role of that role |
| `Invariants.Tip20.tip20_nonce_signed` | cells of permit_nonces | a permit nonce moves only under a valid permit signature |
| `Invariants.Tip20.tip20_allowance_writers` | cells of allowance | only transfer_from*, approve and permit write an allowance |
| `Invariants.Tip20.tip20_transfer` | op transfer, exact | TEMPO-TIP20-TRANSFER-EVENTS (state delta): when it completes and the state it leaves |
| `Invariants.Tip20.tip20_transfer_from` | op transfer_from, exact | TEMPO-TIP20-TRANSFER-EVENTS (state delta); an infinite allowance is not spent |
| `Invariants.Tip20.tip20_approve` | op approve, exact | sets allowance[sender][spender] only |
| `Invariants.Tip20.tip20_permit` | op permit, exact | nonce + 1 and the allowance, only under a valid signature before the deadline |
| `Invariants.Tip20.tip20_mint` | op mint, exact | TEMPO-TIP20-TRANSFER-EVENTS (state delta), within the supply cap |
| `Invariants.Tip20.tip20_burn` | op burn, exact | TEMPO-TIP20-TRANSFER-EVENTS (state delta) |
| `Invariants.Tip20.tip20_burn_blocked` | op burn_blocked, exact | TEMPO-TIP20-TRANSFER-EVENTS (state delta), only from a blocked, unprotected holder |
| `Invariants.Tip20.tip20_burn_at` | op burn_at, exact | TEMPO-TIP20-TRANSFER-EVENTS (state delta), only from an unprotected holder |
| `Invariants.Tip20.tip20_claim_rewards` | op claim_rewards, exact | pays min(reward_balance, the token balance) from the token |
| `Invariants.Tip20.tip20_pause` | op pause, exact | sets paused, only under PAUSE_ROLE |
| `Invariants.Tip20.tip20_unpause` | op unpause, exact | clears paused, only under UNPAUSE_ROLE |
| `Invariants.Tip20.tip20_set_supply_cap` | op set_supply_cap, exact | never below the supply, at most u128::MAX |
| `Invariants.Tip20.tip20_grant_role` | op grant_role, exact | only under the admin role of the role |
| `Invariants.Tip20.tip20_revoke_role` | op revoke_role, exact | only under the admin role of the role |
| `Invariants.Tip20.tip20_renounce_role` | op renounce_role, exact | only a role the caller holds, only for the caller |
| `Invariants.Tip20.tip20_set_role_admin` | op set_role_admin, exact | only under the current admin role of the role |
| `Invariants.Tip20.tip20_transfer_with_memo` | op transfer_with_memo | runs exactly as transfer |
| `Invariants.Tip20.tip20_transfer_from_with_memo` | op transfer_from_with_memo | runs exactly as transfer_from |
| `Invariants.Tip20.tip20_mint_with_memo` | op mint_with_memo | runs exactly as mint |
| `Invariants.Tip20.tip20_burn_with_memo` | op burn_with_memo | runs exactly as burn |
| `Invariants.Tip20.tip20_supply_writers` | cells of total_supply | only mint*, burn*, burn_blocked and burn_at write the supply |
| `Invariants.Tip20.tip20_balance_writers` | cells of balance | only the transfers, mints, burns and claim_rewards write a balance |
| `Invariants.Tip20.tip20_supply_exact` | cell total_supply, per op exact | every op moves the supply by exactly its amount (mints up, burns down, others not) |
| `Invariants.Tip20.tip20_mint_within_cap` | ops mint, mint_with_memo | a completed mint stays within supply_cap and credits exactly its amount |
| `Invariants.Tip20.tip20_allowance_changes` | cells of allowance, per op exact | an allowance changes only by its owner setting it or its spender spending exactly the amount, never from u256::MAX |
| `Invariants.Tip20.tip20_allowance_raise_owner` | cells of allowance | only the owner raises an allowance (approve, permit) |
| `Invariants.Tip20.tip20_infinite_allowance` | cells of allowance | an infinite allowance is never spent |

Headline theorems (Invariants/Headline.lean), in plain terms:

| Theorem | Statement | Catalogue |
|---|---|---|
| `Invariants.tip20_supply_conservation` | every tip20.tl op changes sum(balance) and total_supply by the same amount, from any state | TEMPO-TIP20-BALANCE-SUM |
| `Invariants.tip20_supply_cap` | total_supply <= supply_cap is kept by every tip20.tl op | TEMPO-TIP20-SUPPLY-CAP |
| `Invariants.fees_escrow_conservation` | every fees.tl op changes sum(fm_balance) by exactly the change of sum(reserve_user) + sum(reserve_validator) + sum(collected_fees) + sum(fee_escrow), from any state | TEMPO-FEE5, TEMPO-FEE5-STEP (summed over tokens) |
| `Invariants.fees_token_conservation` | every fees.tl op keeps sum(balance) + sum(fm_balance) - token_supply | TEMPO-FEE5 (no value created or lost) |
| `Invariants.nonce_nonce_mono` | no nonce.tl op lowers any nonces[a][k] | nonce.tl nonce_mono |
| `Invariants.tip20_nonce_mono` | no tip20.tl op lowers any permit_nonces[a] | tip20.tl nonce_mono |

All invariant theorems (113, plus the 4 headline ones; the three in Invariants/Typed.lean assume the arguments fit their parameters' types, as the node's decoding guarantees):

| Theorem | Spec | Clause | What / catalogue |
|---|---|---|---|
| `Invariants.tip20_cap_bound` | examples/tip20.tl | invariant cap_bound | TEMPO-TIP20-SUPPLY-CAP (the cap's own bound) |
| `Invariants.tip20_supply_bound` | examples/tip20.tl | invariant supply_bound | TEMPO-TIP20-SUPPLY-CAP |
| `Invariants.tip20_conserve` | examples/tip20.tl | invariant conserve | TEMPO-TIP20-BALANCE-SUM (== over every holder, stronger than the Rust <= over observed ones) |
| `Invariants.tip20_nonce_mono` | examples/tip20.tl | step invariant nonce_mono | permit nonces never decrease |
| `Invariants.tip20_reward_balance_anti` | examples/tip20.tl | cells of reward_balance | frozen reward balances only fall (claim_rewards) |
| `Invariants.tip20_core_cap_bound` | examples/tip20_core.tl | invariant cap_bound | TEMPO-TIP20-SUPPLY-CAP (the cap's own bound) |
| `Invariants.tip20_core_supply_bound` | examples/tip20_core.tl | invariant supply_bound | TEMPO-TIP20-SUPPLY-CAP |
| `Invariants.tip20_core_conserve` | examples/tip20_core.tl | invariant conserve | TEMPO-TIP20-BALANCE-SUM |
| `Invariants.tip20_node_cap_bound` | examples/precompiles/tip20_node.tl | invariant cap_bound | TEMPO-TIP20-SUPPLY-CAP (the cap's own bound) |
| `Invariants.tip20_node_supply_bound` | examples/precompiles/tip20_node.tl | invariant supply_bound | TEMPO-TIP20-SUPPLY-CAP |
| `Invariants.tip20_node_conserve` | examples/precompiles/tip20_node.tl | invariant conserve | TEMPO-TIP20-BALANCE-SUM |
| `Invariants.tip20_node_supply_kept` | examples/precompiles/tip20_node.tl | step invariant supply_kept | the node module's ops never move supply (tip20_core's do) |
| `Invariants.tip20_node_balance_kept` | examples/precompiles/tip20_node.tl | step invariant balance_kept | the node module's ops never move balances |
| `Invariants.fees_moves` | examples/fees.tl | invariant moves | TEMPO-FEE5 (token conservation: holders plus the fee manager's backing equal supply) |
| `Invariants.fees_solvent` | examples/fees.tl | invariant solvent | TEMPO-FEE5 (summed over tokens, as an equality: backing equals reserves, collected fees and escrow) |
| `Invariants.fees_lp` | examples/fees.tl | invariant lp | TEMPO-AMM14 (summed over pools, without the MIN_LIQUIDITY margin) |
| `Invariants.fees_token_supply_cells` | examples/fees.tl | cells of token_supply | no fee manager op mints or burns |
| `Invariants.fee_manager_node_lp` | examples/precompiles/fee_manager_node.tl | invariant lp | TEMPO-AMM14 (summed over pools, without the MIN_LIQUIDITY margin) |
| `Invariants.Fees.fees_escrow_conservation_per_token` | examples/fees.tl | invariant solvent, per token, per op exact | TEMPO-FEE5-STEP: every op changes fm_balance[t] by exactly the change of t's reserves, collected fees and escrow, for every token t, from any state |
| `Invariants.Fees.fees_solvent_per_token` | examples/fees.tl | invariant solvent, per token | TEMPO-FEE5 per token, as an equality, kept by every op |
| `Invariants.Fees.fees_custody` | examples/fees.tl | invariant solvent, per token | TEMPO-FEE5 as crates/invariants states it: balanceOf(fee manager) covers reserves and collected fees per token |
| `Invariants.Fees.fees_moves_per_token` | examples/fees.tl | invariant moves, per token, per op exact | no op mints or burns any token |
| `Invariants.Fees.fees_lp_per_pool` | examples/fees.tl | invariant lp, per pool, per op | TEMPO-AMM14 per pool, without the MIN_LIQUIDITY margin: no op raises Σ lp_balance[p] - lp_supply[p] |
| `Invariants.Fees.fees_lp_per_pool_kept` | examples/fees.tl | invariant lp, per pool | TEMPO-AMM14 per pool, without the margin, kept by every op |
| `Invariants.Fees.fees_surplus_mono` | examples/fees.tl | cells of balance[t][FEE_MANAGER] | nothing spends the fee manager's surplus (given is_fee_manager[FEE_MANAGER]) |
| `Invariants.Fees.fees_custody_step` | examples/fees.tl | step, per token | TEMPO-FEE5-STEP per token, escrow counted as owed |
| `Invariants.Fees.fees_custody_step_rust` | examples/fees.tl | step, per token | TEMPO-FEE5-STEP in crates/invariants' terms, for ops that leave the token's escrow as it was |
| `Invariants.Fees.fees_reserve_validator_u128` | examples/fees.tl | reserve_validator <= max_u128 (unstated in fees.tl) | TEMPO-AMM30's reserve range, validator side; the user side is open (see Fees/Reserves.lean) |
| `Invariants.Fees.fee_manager_node_pool_u128` | examples/precompiles/fee_manager_node.tl | invariants pool_user_u128[k], pool_validator_u128[k] | TEMPO-AMM30's reserve range |
| `Invariants.Fees.fee_manager_node_lp_per_pool` | examples/precompiles/fee_manager_node.tl | invariant lp, per pool, per op | TEMPO-AMM14 per pool, without the margin |
| `Invariants.Fees.fee_manager_node_lp_per_pool_kept` | examples/precompiles/fee_manager_node.tl | invariant lp, per pool | TEMPO-AMM14 per pool, without the margin, kept by every op |
| `Invariants.Fees.fees_collected_mono` | examples/fees.tl | cells of collected_fees, every op but distribute_fees | collected fees only grow until distributed |
| `Invariants.Fees.fees_distribute_collected_anti` | examples/fees.tl | cells of collected_fees, distribute_fees | distribute_fees never raises collected fees |
| `Invariants.Fees.fees_collected_covered` | examples/fees.tl | invariant solvent, per token | each validator's collected fees in t are at most the fee manager's backing in t |
| `Invariants.Fees.fees_covered_kept` | examples/fees.tl | invariant solvent per token, and fm_balance at key 0 | both kept by every op (and true of the empty store: covered_empty) |
| `Invariants.Fees.fees_distribute_check` | examples/fees.tl | distribute_fees require collected <= fm_balance | the fee manager's balance check in distribute_fees never fails in a reachable state (the fees.tl header's claim) |
| `Invariants.nonce_ptr_bound` | examples/precompiles/nonce.tl | invariant ptr_bound | expiring-nonce ring pointer bound |
| `Invariants.nonce_nonce_mono` | examples/precompiles/nonce.tl | step invariant nonce_mono | 2D nonces never decrease (no replay) |
| `Invariants.receive_policy_guard_nonce_bound` | examples/precompiles/receive_policy_guard.tl | invariant nonce_bound | receipt nonce fits u64 |
| `Invariants.stablecoin_dex_base_internal` | examples/precompiles/stablecoin_dex.tl | invariant base_internal | TEMPO-DEX10 (internal balances equal their total) |
| `Invariants.stablecoin_dex_base_escrow` | examples/precompiles/stablecoin_dex.tl | invariant base_escrow | TEMPO-DEX10 (ask escrow equals its total) |
| `Invariants.stablecoin_dex_quote_internal` | examples/precompiles/stablecoin_dex.tl | invariant quote_internal | TEMPO-DEX10 (internal balances equal their total) |
| `Invariants.stablecoin_dex_quote_escrow` | examples/precompiles/stablecoin_dex.tl | invariant quote_escrow | TEMPO-DEX10 (bid escrow equals its total) |
| `Invariants.stablecoin_dex_seq_bound` | examples/precompiles/stablecoin_dex.tl | invariant seq_bound | order sequence fits u64 |
| `Invariants.stablecoin_dex_seq_mono` | examples/precompiles/stablecoin_dex.tl | step invariant seq_mono | order ids never go back |
| `Invariants.stablecoin_dex_books_mono` | examples/precompiles/stablecoin_dex.tl | step invariant books_mono | books are only added |
| `Invariants.stablecoin_dex_node_books_bound` | examples/precompiles/stablecoin_dex_node.tl | invariant books_bound | book count fits u32 |
| `Invariants.storage_credits_pending_mono` | examples/precompiles/storage_credits.tl | step invariant pending_mono | pending refunds never fall |
| `Invariants.tip20_channel_reserve_cap_bound` | examples/precompiles/tip20_channel_reserve.tl | invariant cap_bound | held plus reserve fit u128 |
| `Invariants.tip20_channel_reserve_holders` | examples/precompiles/tip20_channel_reserve.tl | invariant holders | channel holders' balances equal held |
| `Invariants.tip20_channel_reserve_node_settled_kept` | examples/precompiles/tip20_channel_reserve_node.tl | step invariant settled_kept | node ops keep channel records |
| `Invariants.tip20_channel_reserve_node_deposit_kept` | examples/precompiles/tip20_channel_reserve_node.tl | step invariant deposit_kept | node ops keep channel records |
| `Invariants.tip20_channel_reserve_node_close_at_kept` | examples/precompiles/tip20_channel_reserve_node.tl | step invariant close_at_kept | node ops keep channel records |
| `Invariants.tip20_channel_reserve_node_credits_kept` | examples/precompiles/tip20_channel_reserve_node.tl | step invariant credits_kept | node ops keep channel credits |
| `Invariants.tip20_factory_tip20_once` | examples/precompiles/tip20_factory.tl | step invariant tip20_once | a deployed token stays a token |
| `Invariants.account_keychain_witness_burned` | examples/precompiles/account_keychain.tl | step invariant witness_burned | a burned witness stays burned |
| `Invariants.configurable_account_configurable_once` | examples/precompiles/configurable_account.tl | step invariant configurable_once | TEMPO-ACCOUNT-COMMITMENT-KEPT |
| `Invariants.tip403_registry_binding_once` | examples/precompiles/tip403_registry.tl | step invariant binding_once | a token's policy binding stays set |
| `Invariants.validator_config_count_bound` | examples/precompiles/validator_config.tl | invariant count_bound | validator count fits u64 |
| `Invariants.validator_config_count_mono` | examples/precompiles/validator_config.tl | step invariant count_mono | validators are only added |
| `Invariants.validator_config_v2_active_slots` | examples/precompiles/validator_config_v2.tl | invariant active_slots | active count equals live validators |
| `Invariants.validator_config_v2_active_bound` | examples/precompiles/validator_config_v2.tl | invariant active_bound | active <= total validators |
| `Invariants.validator_config_v2_count_bound` | examples/precompiles/validator_config_v2.tl | invariant count_bound | validator count fits u64 |
| `Invariants.validator_config_v2_count_mono` | examples/precompiles/validator_config_v2.tl | step invariant count_mono | validators are only added |
| `Invariants.validator_config_v2_init_once` | examples/precompiles/validator_config_v2.tl | step invariant init_once | initialised stays initialised |
| `Invariants.validator_config_v2_node_validator_count_u32` | examples/precompiles/validator_config_v2_node.tl | invariant validator_count_u32 | validator count fits u32 |
| `Invariants.receive_policy_guard_solvent` | examples/precompiles/receive_policy_guard.tl | invariant solvent | sum(balances) == escrowed: receipts' balances equal the escrowed total |
| `Invariants.stablecoin_dex_base_cap` | examples/precompiles/stablecoin_dex.tl | invariant base_cap | base balances plus ask escrow fit u128 |
| `Invariants.stablecoin_dex_quote_cap` | examples/precompiles/stablecoin_dex.tl | invariant quote_cap | quote balances plus bid escrow fit u128 |
| `Invariants.tip20_channel_reserve_reserved` | examples/precompiles/tip20_channel_reserve.tl | invariant reserved | channel escrows equal the reserve balance |
| `Invariants.zone_factory_zone_id_bound` | examples/precompiles/zone_factory.tl | invariant zone_id_bound | zone ids fit u32 |
| `Invariants.zone_factory_zone_id_mono` | examples/precompiles/zone_factory.tl | step invariant zone_id_mono | zone ids only go up |
| `Invariants.tip20_policy_bound` | examples/tip20.tl | invariant policy_bound | transfer policy id fits u64 (on arguments that fit their types) |
| `Invariants.current_committee_epoch_bound` | examples/precompiles/current_committee.tl | invariant epoch_bound | epoch fits u64 (on arguments that fit their types) |
| `Invariants.validator_config_epoch_bound` | examples/precompiles/validator_config.tl | invariant epoch_bound | next DKG ceremony epoch fits u64 (on arguments that fit their types) |
| `Invariants.receive_policy_guard_nonce_mono` | examples/precompiles/receive_policy_guard.tl | step invariant nonce_mono | the receipt nonce never goes back |
| `Invariants.stablecoin_dex_node_books_mono` | examples/precompiles/stablecoin_dex_node.tl | step invariant books_mono | books are only added |
| `Invariants.validator_config_v2_node_active_down` | examples/precompiles/validator_config_v2_node.tl | step invariant active_down | the active count never rises |
| `Invariants.validator_config_v2_node_count_mono` | examples/precompiles/validator_config_v2_node.tl | step invariant count_mono | validators are only added |
| `Invariants.Policy.tip403_registry_counter_bound` | examples/precompiles/tip403_registry.tl | invariant counter_bound | policy id counter fits u64 (ops with loops) |
| `Invariants.Policy.tip403_registry_created_fit` | examples/precompiles/tip403_registry.tl | invariant created_fit | a created policy id fits u64 (ops with loops) |
| `Invariants.Policy.tip403_registry_counter_mono` | examples/precompiles/tip403_registry.tl | step invariant counter_mono | policy ids never go back |
| `Invariants.Policy.tip403_registry_records_once` | examples/precompiles/tip403_registry.tl | cells of policy_type, compound_* | a policy's type and compound sub-policies are written once (ids below max(counter, 2) keep them) |
| `Invariants.Policy.tip403_registry_type_forever` | examples/precompiles/tip403_registry.tl | cells of policy_type, compound_*, any op sequence | an existing policy keeps its type and compound sub-policies for good |
| `Invariants.Dex.stablecoin_dex_books_bound` | examples/precompiles/stablecoin_dex.tl | invariant books_bound | book count fits u32 |
| `Invariants.Dex.stablecoin_dex_orders_down` | examples/precompiles/stablecoin_dex.tl | cells of ask_rem, bid_rem, bid_escrow, order_maker, order_flip | a placed order (id below order_seq) never gains remaining, escrow, maker or flip |
| `Invariants.Dex.stablecoin_dex_orders_forever` | examples/precompiles/stablecoin_dex.tl | the same, any op sequence | a placed order's escrow only drains, for good |
| `Invariants.Dex.stablecoin_dex_book_once` | examples/precompiles/stablecoin_dex.tl | step invariant book_once | a book's position, once set, never changes |
| `Invariants.Dex.stablecoin_dex_node_balance_down` | examples/precompiles/stablecoin_dex_node.tl | step invariant balance_down | the node module never raises a DEX balance |

Per-op contracts (Invariants/configurable_account_contracts.lean, over
Ledger/Contract.lean: leadReq_pre, an op that completes started where its
leading requires held; kframe_step, keyed modifies frames; exact post-states
by unfolding the body):

| Theorem | Statement | Catalogue |
|---|---|---|
| `Invariants.configurable_account_update_config_auth` | an update_config that completes had sender != 0, directly_authorized_account == sender, configurable[sender], current_version == config_version[sender] < U64_MAX in the state before it | TEMPO-ACCOUNT-UPDATE-QUORUM (ledger part) |
| `Invariants.configurable_account_update_config_post` | its state after is the state before with config_version[sender] + 1, nothing else | TEMPO-ACCOUNT-UPDATE-VERSION (the version), modifies |
| `Invariants.configurable_account_upgrade_account_auth` | an upgrade_account that completes had tx_origin == sender, upgrade_eligibility == PRIMITIVE_ROOT (not HAS_AUTHORIZATION_LIST), no code and !configurable[sender] before it | TEMPO-ACCOUNT-UPGRADE-ROOT, TEMPO-ACCOUNT-UPGRADE-FRESH |
| `Invariants.configurable_account_upgrade_account_post` | its state after sets configurable[sender] and config_version[sender] = 1, nothing else | TEMPO-ACCOUNT-UPGRADE-CONFIG (version 1), modifies |
| `Invariants.configurable_account_register_post` | register always completes; it sets configurable and config_version = version for an account without a commitment, and changes nothing otherwise | registration (COMMITMENT-BY-SELF's first case) |
| `Invariants.configurable_account_set_authority_frame` | set_authority writes only tx_origin, directly_authorized_account, upgrade_eligibility | modifies |
| `Invariants.configurable_account_commitment_by_self` | for every op, a change of configurable[a] or config_version[a] is at a == sender (b == 0) by update_config, upgrade_account, or register of an account with no commitment | TEMPO-ACCOUNT-COMMITMENT-BY-SELF (ledger frame) |

Its controls: update_config without its caller require loses the
authorization atom from its leading requires; an update and a migration run
in concrete states and revert when the caller or the commitment is wrong.

Clause theorems (Invariants/Clauses/, generated by scripts/ledger-clauses.sh;
README.md, "The specs' own clauses"): each op's ensures and modifies
clauses as Lean statements over the parser bridge's reading of them, proved
by sym_wp and mod_step where those go through: 332 of 494 ensures and 139 of
146 modifies, every stated clause of 111 of 151 ops. Catalogue rows whose
level is (a) "per-op ensures" are proved for an op when its row in
Invariants/Clauses/SUMMARY.tsv says so.

Controls (Invariants/Controls.lean): five mutants (tip20 mint without its
supply write, mint without its cap require, burn without its debit, nonce.tl
with its increment turned into a decrement, fees.tl distribute_fees without
its debit of the fee manager) are each refused by the decided check, and
four concrete runs (an in-cap mint, an over-cap mint reverting, an
increment_nonce, a distribute_fees) show the premises hold in states where
the ops complete and move the cells.

Declared invariants the checker does not prove (check.tl does): every keyed (per-key) bound, and the step invariants
whose writes are not all += / -= / a constant (version_mono,
receipt_no_grow, pubkey_once, reserve_user_u128: keyed cells whose writes
are not all += / -= / a constant). Invariants.Chk (Policy/Chk.lean), which
steps over loops, prunes infeasible paths and guards writes by key, proves
tip403_registry counter_bound, created_fit and counter_mono, stablecoin_dex
books_bound and book_once, and stablecoin_dex_node balance_down.


This file lists every check in tempo's `crates/invariants` (INVARIANTS.md, 47 IDs), plus the nonce invariants. For each one it says what the Rust check compares and which tempolang code covers it. It also gives the level at which a Lean proof would state it.

- tempo: `6281b01cfb1f5a1b9ec45e08e5fdde12ab3d9fba`. Paths are under `crates/invariants/src/`. Each check is a `check!` entry in a `CHECKS`, `STEP_CHECKS` or `LEAF_CHECKS` const array, not a function, so it is cited as `file:ARRAY[ID]`.
- tempolang: `0efde959cf5d5e59460ef935bf39aa220dd7b443`. The specs are in `examples/` and gen0's node modules in `src-tl/node/pc_lg_<spec>.tl`. Each module's header names the spec it was generated from.

Levels:
- **(a)**: a declared ledger clause (`invariant`, keyed `invariant`, `guard`, or an op's `ensures`) already states it, and `./seed/tlc check FILE` proves it.
- **(b)**: provable in Lean over the single-op step semantics of a tl-ledger spec, but no clause states it yet.
- **(c)**: about node behaviour across transactions or blocks (events, signatures, receipts, tx validation). It needs node (tl0) semantics, not a single ledger op.

"Events are not state" holds in every spec: each spec header says so. So no spec states anything about logs.

## TIP-20

| ID | Statement | Rust check | tempolang code | Existing clause | Level | Notes |
|---|---|---|---|---|---|---|
| TEMPO-TIP20-SUPPLY-CAP | totalSupply ≤ supplyCap | tip20/checks.rs:CHECKS[SUPPLY_CAP]: state check, `supply <= supply_cap` (skipped when the cap read fails) | examples/tip20.tl, tip20_core.tl, precompiles/tip20_node.tl: state total_supply, supply_cap; ops mint*, set_supply_cap. gen0: pc_lg_tip20_core.tl, pc_lg_tip20_node.tl | `invariant supply_bound: total_supply <= supply_cap;` (all three files); also `cap_bound: supply_cap <= max_u128` | a | Same statement. A zero cap is not exempt on either side. |
| TEMPO-TIP20-BALANCE-SUM | Σ observed balances ≤ totalSupply | tip20/checks.rs:CHECKS[BALANCE_SUM]: sum of the balances read (any subset of holders) ≤ supply, failing on overflow | same files; state balance / balances | tip20.tl, tip20_core.tl `invariant conserve: sum(balance) == total_supply;`; tip20_node.tl `conserve: sum(balances) == total_supply` + `supply_kept`, `balance_kept[a]` | a | The spec is stronger: == over all holders, against the Rust ≤ over the observed ones. tip20.tl: "The pre-T8 accrual ... is not modelled"; claimRewards is a transfer from TOKEN. tip20_node.tl's ops never write balances or supply (supply_kept, balance_kept), because the moves run in tip20_core's module (pc_tip20.tl calls `tlg_tip20_core_do_transfer/_mint/_burn`). |
| TEMPO-TIP20-TRANSFER-EVENTS | Each observed balance moves exactly by the step's Transfer events, and the supply by its mints/burns | tip20/checks.rs:STEP_CHECKS[TRANSFER_EVENTS]: replays the step's `Transfer` logs from the token (from 0 = mint, to 0 = burn) over the pre-ledger restricted to the accounts both reads share, and requires exact equality with the post balances and supply | tip20.tl ops transfer*, mint*, burn*, burn_blocked, burn_at, claim_rewards (`ensures balance[...] == old(...) ± amount`, `total_supply == old(...) ± amount`). Events are emitted only in node code: src-tl/node/pc_tip20.tl np_t20_mint_em, np_t20_burn_em, np_t20_bfrom_em and the transfer emit | per-op `ensures` on the balance/supply deltas, e.g. mint: `ensures total_supply == old(total_supply) + amount && balance[to] == old(balance[to]) + amount && total_supply <= supply_cap` | c | The state-delta half is (a) per op. The link to logs is node-only. tip20.tl: "events are not state and are left out". Rust also handles pre-T3 mint-to-zero and burn-from-zero, which the T12+ specs don't model. |
| TEMPO-TIP20-ROLE-AUTHZ | Only a role holder directly calls mint/mintWithMemo/pause/unpause/burnBlocked/burnAt | tip20/roles.rs:STEP_CHECKS[ROLE_AUTHZ]: for each committed call frame into the token with one of those selectors, the caller held the role (keccak of its name) in the pre-state, updated by `RoleMembershipUpdated` logs earlier in the step | tip20.tl ops mint, mint_with_memo, pause, unpause, burn_blocked, burn_at (`require roles[sender][X_ROLE] else Unauthorized`). tip20_node.tl: burn, burn_from, pause, unpause require the role, but its `mint` op is empty: the ISSUER check is in pc_tip20.tl np_t20_mint_em | per-op `ensures`, e.g. `ensures paused && roles[sender][PAUSE_ROLE]`, `ensures roles[sender][BURN_BLOCKED_ROLE] && !paused && !protected[from] && !may_send[from]`, `ensures roles[sender][BURN_AT_ROLE] && ...`, mint `ensures roles[sender][ISSUER_ROLE] && ...`. Related guards: `admin_only`, `role_admin` | a (tip20.tl); c for the node's mint path | No `guard` gates the role writes (`guard admin_only` covers DEFAULT_ADMIN state only). The "same tx granted the role earlier" case is a cross-call fact (c). |

### TIP-20 transfer, transfer_from and approve: every clause, at the spec and at gen0's code

Every ensures and modifies clause of these ops is a theorem, for every
argument and store (Invariants/Tip20/Clauses.lean, namespace
Invariants.Tip20.Clauses; the generated Invariants/Clauses/NAME/OP.lean
prove the rest, and SUMMARY.tsv still counts only those). Each AllHold
theorem (OP_all) bundles one op's whole clause set; clauses_stated checks
by decide that the bridge skipped none. Each clause holds on every
completed run (the op's requires held and its arithmetic fit u256), as
Ledger/Clause.lean reads ensures; arithmetic is over the naturals, exact
here because the step theorems give amount <= balance and the credit fits.

For tip20_core and tip20_node's approve the clause set also holds of gen0's
tl0 (Gen0/Spec.lean, namespace Gen0.Spec): under exactly the hypotheses of
the refines theorem, the call returns ret and changes only memory and the
carry, and either ret = 0 and the memory represents a store where every
clause of the op holds from the store before (arguments: the 32-byte words
at a), or ret != 0 and the spec stopped: a revert's error number with the
store unchanged, or LR_FAULT on a u256 fault. ret = 0 exactly when the
op's requires hold and its arithmetic fits (written out in each theorem).

| Spec | Op | Clause | Spec-level theorem | Implementation-level theorem (gen0 tl0) |
|---|---|---|---|---|
| tip20.tl | transfer | modifies balance[sender], balance[to] | Invariants.Clauses.tip20.transfer_modifies | none: tip20.tl is reference-only (the node runs tip20_node, pc_tip20.tl and tip20_core) |
| tip20.tl | transfer | ens 0: balance[sender] == old - amount && balance[to] == old + amount when sender != to | Invariants.Tip20.Clauses.tip20_transfer_ens_0 | none |
| tip20.tl | transfer | ens 1: balance[sender] == old(balance[sender]) when sender == to | Invariants.Tip20.Clauses.tip20_transfer_ens_1 | none |
| tip20.tl | transfer | ens 2: !paused && !invalid_recipient[to] && may_send[sender] && may_receive[to] && !reserved_recipient[to] | Invariants.Clauses.tip20.transfer_ens_2 | none |
| tip20.tl | transfer_with_memo | modifies, ens 0, 1, 2 (as transfer) | transfer_with_memo_modifies; Tip20.Clauses.tip20_transfer_with_memo_ens_0, _1; Clauses.tip20.transfer_with_memo_ens_2 | none |
| tip20.tl | transfer_from | modifies balance[from], balance[to], allowance[from][sender] | Invariants.Clauses.tip20.transfer_from_modifies | none |
| tip20.tl | transfer_from | ens 0: allowance == old - amount when allowance < max_u256 | Invariants.Clauses.tip20.transfer_from_ens_0 | none |
| tip20.tl | transfer_from | ens 1: allowance == max_u256 when allowance == max_u256 | Invariants.Clauses.tip20.transfer_from_ens_1 | none |
| tip20.tl | transfer_from | ens 2: balance[from] == old - amount && balance[to] == old + amount when from != to | Invariants.Tip20.Clauses.tip20_transfer_from_ens_2 | none |
| tip20.tl | transfer_from | ens 3: balance[from] == old(balance[from]) when from == to | Invariants.Tip20.Clauses.tip20_transfer_from_ens_3 | none |
| tip20.tl | transfer_from | ens 4: !paused && !invalid_recipient[to] && may_send[from] && may_receive[to] && !reserved_recipient[to] | Invariants.Clauses.tip20.transfer_from_ens_4 | none |
| tip20.tl | transfer_from_with_memo | modifies, ens 0-4 (as transfer_from) | transfer_from_with_memo_modifies, _ens_0, _1, _4; Tip20.Clauses.tip20_transfer_from_with_memo_ens_2, _3 | none |
| tip20.tl | approve | modifies allowance[sender][spender]; ens 0: allowance[sender][spender] == amount | Invariants.Clauses.tip20.approve_modifies, approve_ens_0 | none (the node's approve is tip20_node's, below) |
| tip20_core.tl | transfer | modifies balance[from], balance[to] | Invariants.Clauses.tip20_core.transfer_modifies | Gen0.Spec.transfer_spec (tlg_tip20_core_transfer) |
| tip20_core.tl | transfer | ens 0: balance[from] == old - amount && balance[to] == old + amount when from != to | Invariants.Tip20.Clauses.core_transfer_ens_0 | Gen0.Spec.transfer_spec |
| tip20_core.tl | transfer | ens 1: balance[from] == old(balance[from]) when from == to | Invariants.Tip20.Clauses.core_transfer_ens_1 | Gen0.Spec.transfer_spec |
| tip20_core.tl | transfer | ens 2: total_supply == old(total_supply) | Invariants.Clauses.tip20_core.transfer_ens_2 | Gen0.Spec.transfer_spec |
| tip20_core.tl | transfer_from | modifies allowance[from][spender], balance[from], balance[to] | Invariants.Clauses.tip20_core.transfer_from_modifies | Gen0.Spec.transfer_from_spec (tlg_tip20_core_transfer_from) |
| tip20_core.tl | transfer_from | ens 0: balance[from] == old - amount && balance[to] == old + amount when from != to | Invariants.Tip20.Clauses.core_transfer_from_ens_0 | Gen0.Spec.transfer_from_spec |
| tip20_core.tl | transfer_from | ens 1: balance[from] == old(balance[from]) when from == to | Invariants.Tip20.Clauses.core_transfer_from_ens_1 | Gen0.Spec.transfer_from_spec |
| tip20_core.tl | transfer_from | ens 2: allowance == old - amount when allowance != max_u256 | Invariants.Clauses.tip20_core.transfer_from_ens_2 | Gen0.Spec.transfer_from_spec |
| tip20_core.tl | transfer_from | ens 3: allowance == max_u256 when allowance == max_u256 | Invariants.Clauses.tip20_core.transfer_from_ens_3 | Gen0.Spec.transfer_from_spec |
| tip20_core.tl | transfer_from | ens 4: total_supply == old(total_supply) | Invariants.Clauses.tip20_core.transfer_from_ens_4 | Gen0.Spec.transfer_from_spec |
| tip20_core.tl | approve | modifies allowance[owner][spender]; ens 0: allowance[owner][spender] == amount | Invariants.Clauses.tip20_core.approve_modifies, approve_ens_0 | Gen0.Spec.approve_spec (tlg_tip20_core_approve; always ret = 0) |
| tip20_node.tl | approve | modifies allowances[owner][spender], kc_old, kc_new, out; ens 0: allowances[owner][spender] == amount && kc_new == amount && kc_old == old(allowances[owner][spender]) | Invariants.Clauses.tip20_node.approve_modifies, approve_ens_0 | Gen0.Spec.node_approve_spec (tlg_tip20_node_approve; always ret = 0) |

Whole sets: Invariants.Tip20.Clauses.tip20_transfer_all, tip20_transfer_with_memo_all,
tip20_transfer_from_all, tip20_transfer_from_with_memo_all, tip20_approve_all,
core_transfer_all, core_transfer_from_all, core_approve_all, node_approve_all.

Assumptions of the implementation-level theorems: those of the refines
theorems (Gen0/Transfer.lean, TransferFrom.lean, Approve.lean,
T20N/Flags.lean): the environment holds gen0's functions as extracted
(Mod, ModC, T20N.Mod/Fns; Gen0/Src.lean checks the extract against
pc_lg_tip20_core.tl and pc_lg_tip20_node.tl at build time); the storage
hosts get and put meet their contracts over a store relation Rel (Host);
the argument words lie in the data segment apart from the workspace; the
workspace's first word is 0 (T20N: Init, the @once constants); a call
depth bound; tl0's Lean semantics (lean/Tl0), fuzzed against tl0c, not
proved equal to it.

validate_transfer (pc_tip20.tl np_t20_vpol, np_t20_valid_to,
np_t20_inbound): proved from source under host contracts, Glue.V.vpol_spec,
valid_to_spec and inbound_spec (Invariants/README.md, "From these theorems
to the node"). np_t20_consume (transferFrom's allowance spend): proved
from source under host contracts, Glue.consume_spec and Glue.consume_ens
(tip20.tl transfer_from ens 0 and 1 at the node's code).

Not covered: the rest of the node's glue around these calls (the
composition np_t20_transfer of validate_transfer, the spend and the move;
np_t20_move and gen0's
wrapper tlg_tip20_core_do_transfer, which decodes the 20/20/32-byte
big-endian inputs, sets the host mode and encodes the InsufficientBalance
revert); the keychain spending-limit hooks; the Transfer and Approval
events; tl0c's x86-64 for these functions (tl0tv does not cover the pc_lg
modules yet).
## Fee manager / fee AMM

| ID | Statement | Rust check | tempolang code | Existing clause | Level | Notes |
|---|---|---|---|---|---|---|
| TEMPO-FEE5 | Per token, FM balance ≥ Σ pool reserves in it + collected fees in it | fee_amm/checks.rs:CHECKS[FEE_CUSTODY]: per token, `balanceOf(feeManager) >= Σ reserve_user (pools whose user token it is) + Σ reserve_validator (validator token) + Σ collectedFees(validator, token)` over the observed pools and validators | examples/fees.tl: state fm_balance, balance[t][FEE_MANAGER], reserve_user, reserve_validator, collected_fees, fee_escrow. Node: precompiles/fee_manager_node.tl → pc_lg_fee_manager_node.tl. Fee collection: handler.tl hd_fee_pre/hd_fee_post, pc_fee.tl | fees.tl `invariant solvent: sum(reserve_user) + sum(reserve_validator) + sum(collected_fees) + sum(fee_escrow) == sum(fm_balance);` | b (per token); a only summed over tokens | Mismatch: the spec sums over all tokens, while Rust checks each token. The fees.tl header says the per-token form holds but is "not stated, as no invariant here quantifies over a key". The spec also splits backing (fm_balance) from surplus (balance[t][FEE_MANAGER]), and Rust's holdings are their sum. fee_manager_node.tl: "fees.tl's moves and solvent ... do not hold of this program: it has no TIP-20 balance cells". Rust doesn't count fee_escrow: it reads between transactions. |
| TEMPO-AMM30 | A pool is uninitialized (0 supply, 0 reserves, 0 LP) or has supply ≥ MIN_LIQUIDITY | fee_amm/checks.rs:CHECKS[POOL_SHAPE]: per pool, if total_supply == 0 then both reserves are 0 and Σ observed LP == 0, else total_supply ≥ 1000 | fees.tl ops mint, burn, rebalance_swap, collect_fee_*; fee_manager_node.tl state pool_user, pool_validator, total_supply, liquidity_balances | none (only `lp` summed, `pool_user_u128[k]`, `pool_validator_u128[k]`) | b | fees.tl keys reserves by pair and LP by a caller-computed pool id ("keccak256 of the pair, computed by the caller"), so a per-pool link needs pool id = f(pair) as an assumption. fee_manager_node.tl keys both by pool_id, so it can state this directly as a keyed invariant. Can burn reach supply < 1000 with nonzero supply? The 1000 locked has no holder, so it needs AMM14 as a lemma. |
| TEMPO-AMM14 | Initialized pool: Σ LP holders ≤ supply − MIN_LIQUIDITY | fee_amm/checks.rs:CHECKS[LP_SUPPLY]: per pool with supply ≥ 1000, `Σ observed lp + 1000 <= total_supply` | fees.tl lp_supply, lp_balance; fee_manager_node.tl total_supply, liquidity_balances | fees.tl `invariant lp: sum(lp_balance) <= sum(lp_supply);`; fee_manager_node.tl `invariant lp: sum(liquidity_balances) <= sum(total_supply);` | b (per pool, with −1000); a for the weaker sum | The spec is weaker: summed over pools and without the 1000 margin. Its comment gives the reason for the margin: "an empty pool's first mint adds MIN_LIQUIDITY to its supply and to no holder". |
| TEMPO-FEE5-STEP | FM holdings per token never fall by more than its obligations fall | fee_amm/checks.rs:STEP_CHECKS[CUSTODY_STEP]: per token, `held_after + owed_before >= held_before + owed_after` (owed = reserves + collected fees) | fees.tl, all ops | none per token; `moves: sum(balance) + sum(fm_balance) == token_supply` and `solvent` summed | b | Follows from a per-token solvent (equality) plus "Nothing spends the surplus" (fees.tl header), i.e. balance[t][FEE_MANAGER] is non-decreasing. Neither is stated per token. |
| TEMPO-AMM2 | LP supply grows by exactly the minted liquidity, +1000 on first mint | fee_amm/checks.rs:STEP_CHECKS[MINT_SUPPLY]: when a step only minted into a pool (no Burn/RebalanceSwap, user reserve unchanged), replays `Mint` events: supply += liquidity (+1000 if supply was 0) and compares with post | fees.tl op mint; fee_manager_node.tl op mint (pc_lg_fee_manager_node.tl), Mint event in pc_fee.tl fe_mint_em | fees.tl mint `ensures lp_supply[pool] == old(lp_supply[pool]) + 1000 + lp_minted && amount > 2001 when reserve_user[..] == 0 && reserve_validator[..] == 0` and `... + lp_minted when reserve_validator[..] > 0` / `reserve_user[..] > 0`; fee_manager_node.tl `ensures liquidity_balances[pool_id][to] == old(...) + out && total_supply[pool_id] == out_b + out`, `ensures out_b == old(total_supply[pool_id]) + MIN_LIQUIDITY when old(pool_user[pool_id]) == 0 && old(pool_validator[pool_id]) == 0` | a (per op) | Rust's first-mint test is supply == 0, while the spec's is both reserves == 0. They agree under AMM30 (b). The tie to `Mint.liquidity` is event-level (c). fees.tl takes lp_minted as an extern, so its value is not proved. |
| TEMPO-AMM3 | Recipient's LP balance grows by exactly the minted liquidity | fee_amm/checks.rs:STEP_CHECKS[MINT_BALANCE]: same replay, lp[to] += liquidity for observed holders | same ops | fees.tl mint `ensures lp_balance[pool][to] == old(lp_balance[pool][to]) + lp_minted && lp_minted > 0`; fee_manager_node.tl `liquidity_balances[pool_id][to] == old(...) + out` | a (per op) | Events part is c. |
| TEMPO-AMM4 | Validator reserve grows by exactly the deposited validator tokens | fee_amm/checks.rs:STEP_CHECKS[MINT_RESERVE]: same replay, reserve_validator += amountValidatorToken | same ops | fees.tl mint `ensures reserve_validator[user_token][validator_token] == old(...) + amount`; fee_manager_node.tl `ensures pool_validator[pool_id] == old(pool_validator[pool_id]) + amount && step == amount` | a (per op) | Events part is c. |
| TEMPO-AMM5 | Burn pays floor(liquidity·reserve/totalSupply) of each token | fee_amm/exit.rs:CHECKS[BURN_PRO_RATA]: on a probe in which every observed holder burns its whole position in turn, each burn's returned (amountUser, amountValidator) equals `liquidity * reserve / supply` over the pool the earlier burns left | fees.tl op burn (amounts are externs lp_burn_user/lp_burn_validator: "every invariant here is proved for any value"); fee_manager_node.tl op burn computes `au = liquidity * ru / ts`, `av = liquidity * rv / ts` | fee_manager_node.tl burn `ensures pool_user[pool_id] == old(pool_user[pool_id]) - out && pool_validator[pool_id] == old(pool_validator[pool_id]) - out_b` (no clause on out's value) | b | Provable on fee_manager_node.tl: out = ⌊liquidity·ru/ts⌋ is a direct read of the body. fees.tl leaves it out: "LP-share value ... not proved". |
| TEMPO-AMM-EXIT | Burning one's whole LP position never halts or panics | fee_amm/exit.rs:CHECKS[EXIT]: in the same probe, no burn ends in Halt or a Panic revert. Other reverts are allowed | fees.tl op burn; fee_manager_node.tl op burn (its UnderOverflow is the reference's Panic(0x11)) | fees.tl burn `completes when user_token != validator_token && liquidity > 0 && ... && liquidity <= lp_balance[pool][sender] && !lp_calc_fails && ...` | b | Liveness: show the Panic branches of fee_manager_node burn (`liquidity <= max_u256 / ru`, `ts > 0`, `ts2 >= liquidity`) are unreachable when liquidity = the holder's balance. That needs AMM14/AMM30 and the u128 reserve bounds as lemmas, and a bound on ts that no clause states. A multi-holder sequence is a series of ops. |

In Lean (lean/Invariants/Fees/): FEE5 and FEE5-STEP per token on fees.tl
(Custody.lean, through the keyed checker KeyLin.lean); AMM14 per pool on
fees.tl and fee_manager_node.tl without the 1000 margin (Custody.lean,
Node.lean); AMM30's u128 reserve range on fee_manager_node.tl and fees.tl's
validator reserve (Reserves.lean, through the bound checker Bounds.lean;
fees.tl's user reserve is open: the two-hop path writes two reserve_user
cells and the checker forgets the first write's bound); collected fees
(Collected.lean): only distribute_fees lowers them, and its balance check
cannot fail in a state reachable from the empty store.

## Stablecoin DEX

| ID | Statement | Rust check | tempolang code | Existing clause | Level | Notes |
|---|---|---|---|---|---|---|
| TEMPO-DEX10 | Per token, DEX balance ≥ Σ internal balances + live orders' escrow | dex/checks.rs:CHECKS[DEX_CUSTODY]: per token, `balanceOf(DEX) >= Σ internal[(user, token)] + Σ escrow` over observed users and live orders. Ask escrow = remaining base; bid escrow = `ceil(remaining * price / PRICE_SCALE)` (dex/mod.rs Escrow::bid) | examples/precompiles/stablecoin_dex.tl state base_bal, quote_bal, ask_rem, bid_rem, bid_escrow, totals (no gen0 module). stablecoin_dex_node.tl → pc_lg_stablecoin_dex_node.tl (views, withdraw, create_pair, set_book_index). place/cancel/swap are tl0 in src-tl/node/pc_dex.tl (np_dex_rest) | stablecoin_dex.tl `base_internal: sum(base_bal) == base_bal_total`, `base_escrow: sum(ask_rem) == ask_total`, `quote_internal: sum(quote_bal) == quote_bal_total`, `quote_escrow: sum(bid_escrow) == bid_total`, `base_cap`, `quote_cap` | b (needs a holdings cell); c for the node's full order book | The spec has no cell for the DEX's own TIP-20 balance. Its header says "the DEX's base balance equals its base liability; its quote balance is the quote liability plus dust", but nothing states it. The spec's bid_escrow is the quote escrowed at placement minus fills, which is ≥ Rust's recomputed ceil escrow (dust). Left out: "multi-order walks and multi-hop routes (loops); flip_in_place on full fills; ... TIP-20 transfers". stablecoin_dex_node.tl: "conservation ... has no counterpart here". |
| TEMPO-DEX10-STEP | DEX holdings per token never fall by more than its obligations fall | dex/checks.rs:STEP_CHECKS[CUSTODY_STEP]: per token, `held_after + owed_before >= held_before + owed_after` | as above | stablecoin_dex_node.tl `balance_down[u][t]: balances[u][t] <= old(balances[u][t])` (withdraw only) | b | Needs a holdings cell as for DEX10. On stablecoin_dex_node.tl only withdraw moves value, and its header says "withdraw debits exactly the amount it hands the transfer". |

## Account keychain

| ID | Statement | Rust check | tempolang code | Existing clause | Level | Notes |
|---|---|---|---|---|---|---|
| TEMPO-KEYCHAIN-REVOKED-KEY-SPENDS | A revoked access key never spends | keychain/checks.rs:CHECKS[REVOKED]: for a key's spend in a block, `getKey` at the parent state is not `isRevoked` | examples/precompiles/account_keychain.tl ops authorize_transfer, authorize_approve, revoke_key → pc_lg_account_keychain.tl. The node's spend paths are tl0: handler_key.tl hd_kc_validate/hd_kc_spend (fee path), pc_sys.tl np_kc_authorize (TIP-20 path) | authorize_transfer `ensures !key_revoked[account][transaction_key] && block_timestamp < key_expiry[account][transaction_key] when transaction_key != 0 && account == tx_origin` (and authorize_approve's, when new_approval > old_approval); `revoked_once[a][k]`, `revoked_dead[a][k]` | a (per op); c (block, node paths) | The spec gates the check on `account == tx_origin`, as the reference does. Rust judges a whole block's spends against the parent state's key (a key unknown there is skipped). Whether the node's tl0 spend paths match the spec op is a node-semantics question. |
| TEMPO-KEYCHAIN-EXPIRED-KEY-SPENDS | No spend at or past expiry | keychain/checks.rs:CHECKS[EXPIRED]: for a live key (not revoked, keyId ≠ 0), block timestamp < expiry | same | same ensures (`block_timestamp < key_expiry[...]`) | a (per op); c | Same caveats. |
| TEMPO-KEYCHAIN-SPEND-LIMIT | An enforced key never spends more than its remaining limit | keychain/checks.rs:CHECKS[SPEND_LIMIT]: total `amount` the key's transactions moved in the block ≤ `remaining` at the parent state. Skipped if not enforced, the period rolled over by the timestamp, or the block also updated the limit | account_keychain.tl state limit_remaining, limit_max, limit_period, limit_period_end; ops authorize_transfer, authorize_approve, refund_spending_limit, update_spending_limit | authorize_transfer `ensures limit_remaining[limit_key][token] == old(limit_remaining[limit_key][token]) - (amount) when ... key_enforce[...] && limit_period[limit_key][token] == 0`; periodic: `ensures amount == 0 when ... remaining == max_u256` (T7 sentinel); `max_u128_row[k][t]` | a (one op, non-periodic); b (periodic per op); c (block sum) | Per op, the periodic branch has no clause saying amount ≤ old remaining. Rust sums over a block, so it needs a multi-transaction argument: refund_spending_limit can raise remaining within the block. limit_key is a witness: "nothing in tl checks it". |

## Receive policy

| ID | Statement | Rust check | tempolang code | Existing clause | Level | Notes |
|---|---|---|---|---|---|---|
| TEMPO-RECEIVE-POLICY-CLAIM-AUTHORITY | Value claimed to a third party is claimed under a recovery authority the receiver's root or admin key set | receive_policy/checks.rs:CHECKS[CLAIM_AUTHORITY]: for a `ReceiptClaimed` whose `to` is not receiver/recipient/originator and whose authority ≠ receiver, the receiver's latest observed policy update naming that authority was signed by its root or an admin key, not another access key | precompiles/receive_policy_guard.tl op claim → pc_lg_receive_policy_guard.tl (node: pc_guard.tl); precompiles/tip403_registry.tl op set_receive_policy (state recv_recovery_mode, recv_recovery_address) → pc_lg_tip403_registry.tl; signer kind: handler_key.tl | receive_policy_guard.tl claim `ensures is_recovery_authority[sender] && !receipt_invalid && !receiver_invalid`; `solvent: sum(balances) == escrowed`; tip403_registry.tl set_receive_policy `ensures recv_recovery_mode[sender] == MODE_THIRD_PARTY && recv_recovery_address[sender] == recovery_authority when ...` | c | is_recovery_authority is an extern ("RecoveryMode::authority(receipt) == sender"). Which key signed set_receive_policy isn't ledger state anywhere, so this needs tx signature semantics across two transactions. |

## Configurable account (TIP-1107/1111/1113)

The ledger spec is examples/precompiles/configurable_account.tl. Its state is configurable[a] (commitment ≠ 0) and config_version[a]. The commitment hash, configs and code are extern ("tl stores no bytes32 under an address key yet"), and there is no gen0 module for it. The node code is src-tl/node/pc_ca.tl (precompile: ca_update, ca_upgrade, ca_register, ca_check, np_ca_vsig), src-tl/node/sig.tl (ca_validate, sig_config), sighash.tl (approval_recover), authhash.tl (keyauth_signer) and handler.tl (hd_ca_role, hd_t14_roles, sender/marker checks around the tx's nonce step). Declared clauses: `configurable_once[a]`, `version_mono[a]`, `version_u64[a]`.

The Rust checks are configurable_account/checks.rs. Most read the tx's signatures (an `Authority`) and the precompile's events.

| ID | Statement | Rust check | tempolang code | Existing clause | Level | Notes |
|---|---|---|---|---|---|---|
| TEMPO-ACCOUNT-COMMITMENT-KEPT | A commitment is never cleared | STEP_CHECKS[COMMITMENT-KEPT]: pre commitment ≠ 0 ⇒ post ≠ 0 | configurable_account.tl all ops | `invariant configurable_once[a: address]: configurable[a] when old(configurable[a]);` | a | The spec abstracts the commitment to a bool, which is enough here. |
| TEMPO-ACCOUNT-COMMITMENT-BY-SELF | Only registration, own owner update or own migration changes the commitment | STEP_CHECKS[COMMITMENT-BY-SELF]: pre ≠ post ⇒ (pre = 0 and a version-0 quorum for the account) or (sender = account and an owner-update/upgrade event of it) | ops update_config (`modifies config_version[sender]`), upgrade_account (`modifies configurable[sender], config_version[sender]`), register | `modifies` frames of each op; update_config `ensures directly_authorized_account == sender`; upgrade_account `ensures tx_origin == sender` | a (ledger frame); c (tx sender, registration) | Registration is the handler calling register, and the transient context comes from set_authority, so the full claim needs handler semantics. The spec can't see a commitment change at a fixed version (it has no hash cell). |
| TEMPO-ACCOUNT-COMMITMENT-EVENT | A changed commitment is announced | STEP_CHECKS[COMMITMENT-EVENT]: pre ≠ post ⇒ an `AccountUpgraded(account, post)` or `ConfigurableAccountConfigUpdated(account)` event | pc_ca.tl (emits) | none (events not state) | c | |
| TEMPO-ACCOUNT-COMMITMENT-HASH | The commitment is the hash of the config that wrote it | STEP_CHECKS[COMMITMENT-HASH]: post = spec::commitment(last config written by the step's events) | pc_ca.tl ca_commit_hash, ca_write | none: the hash is extern (`current_matches`, `next_hash_invalid`) | c | Not modelled in the ledger (no hashing). |
| TEMPO-ACCOUNT-CONFIG-RULES | Every carried or announced config passes the config rules | STEP_CHECKS[CONFIG-RULES]: each quorum config and event-written config passes spec::broken_rule(threshold, owners) | pc_ca.tl ca_check; sig.tl ca_validate | spec: externs next_bad_owner, next_too_many_owners, next_bad_threshold, next_bad_weight, next_duplicate_owner, next_bad_order gate update_config | c | Rules are extern verdicts in the ledger. |
| TEMPO-ACCOUNT-SIGNER-REGISTERED | Every configurable signer has a commitment afterwards | STEP_CHECKS[SIGNER-REGISTERED]: each quorum's account has post commitment ≠ 0 | handler.tl hd_ca_role → pc_ca.tl ca_register/ca_register_commit; spec op register | register `ensures configurable[account] when !configurable[account]` (a no-op when already set) | c (ledger half a) | That register always runs for a configurable signer is handler behaviour. |
| TEMPO-ACCOUNT-QUORUM-COMMITMENT | A quorum matches its account's commitment, or derives its address | STEP_CHECKS[QUORUM-COMMITMENT]: pre ≠ 0 ⇒ hash(config) = pre; else version 0, derived_address(config) = account, account not an owner, and stored = hash(config) unless updated later | pc_ca.tl ca_derive, np_ca_vsig; sig.tl | none | c | |
| TEMPO-ACCOUNT-SENDER-QUORUM | The tx's own configurable signature names its sender | STEP_CHECKS[SENDER-QUORUM]: Role::Sender quorum's account = tx.sender | handler.tl (sender recovery), sig.tl sig_config | none | c | |
| TEMPO-ACCOUNT-QUORUM-WEIGHT | Approvals are ascending owners reaching threshold, each needed | STEP_CHECKS[QUORUM-WEIGHT]: quorum_weight(q): strictly ascending recovered owners, Σ weight ≥ threshold, and dropping any one falls below it | sig.tl (threshold/reach, ~L172–240); pc_ca.tl ca_weight, ca_owner | none | c | Signature semantics. |
| TEMPO-ACCOUNT-APPROVAL-BOUNDS | 1–8 approvals, each ≤ 2049 bytes | STEP_CHECKS[APPROVAL-BOUNDS]: approvals.len() in 1..=8, max len ≤ 2049 | pc_ca.tl `CA_MAX_APPROVALS = 8`, ca_appr_gas (WebAuthn ≤ 2049) | none | c | Decoding bound. |
| TEMPO-ACCOUNT-UPDATE-QUORUM | Owner updates are signed directly by the account's quorum | STEP_CHECKS[UPDATE-QUORUM]: any owner-update event ⇒ a Role::Sender quorum for the account and tx.sender = account | spec op update_config; pc_ca.tl ca_update | update_config `require sender != 0 && directly_authorized_account == sender`; `ensures directly_authorized_account == sender` | a (given the transient word); c (that the handler seeds it from the outer quorum) | |
| TEMPO-ACCOUNT-UPDATE-VERSION | Each owner update keeps the salt and bumps the version by 1 | STEP_CHECKS[UPDATE-VERSION]: the chain of update events from the signing config: same salt, version + 1 each | spec op update_config | `ensures config_version[sender] == old(config_version[sender]) + 1`, `ensures config_version[sender] == current_version + 1`; `version_mono[a]`, `version_u64[a]` | a (version); c (salt) | The salt is not ledger state. |
| TEMPO-ACCOUNT-UPGRADE-ROOT | Migration is signed by the sender's own original key, without an auth list | STEP_CHECKS[UPGRADE-ROOT]: an AccountUpgraded event ⇒ tx.sender = account, its root Key signs as Sender, no authorization list | spec op upgrade_account; pc_ca.tl ca_upgrade; seeded by ca_seed | `ensures tx_origin == sender`, `ensures upgrade_eligibility == PRIMITIVE_ROOT` (requires ≠ HAS_AUTHORIZATION_LIST) | a (given transient words); c (handler seeding) | |
| TEMPO-ACCOUNT-UPGRADE-FRESH | Only an account without a commitment migrates | STEP_CHECKS[UPGRADE-FRESH]: an upgrade event ⇒ pre commitment = 0 | spec op upgrade_account | `require !configurable[sender] else AccountAlreadyConfigurable`; `ensures config_version[sender] == old(config_version[sender]) when configurable[sender]` | b | Strictly, "completes ⇒ old(configurable) = false" isn't stated as a clause, though the require makes it immediate. |
| TEMPO-ACCOUNT-UPGRADE-CONFIG | Migration stores the version-1 config hash under the upgrade salt | STEP_CHECKS[UPGRADE-CONFIG]: salt = upgrade_salt(account), event commitment = hash(v1 config) = stored | spec op upgrade_account | `ensures configurable[sender] && config_version[sender] == 1` | a (version 1); c (salt, hash) | |
| TEMPO-ACCOUNT-ROOT-KEY-RETIRED | (T14+) An ordinary signature never authorizes an account with a commitment | STEP_CHECKS[ROOT-KEY-RETIRED]: every ordinary-key signer account has pre commitment = 0 | handler.tl (`tp_root_key_retired`, ~L2738, L4083); account_keychain.tl extern retired_root; tip20.tl extern root_key_retired (permit) | none | c | |
| TEMPO-ACCOUNT-FORK-GATED | (pre-T14) No configurable signatures or key-type-3 grants | STEP_CHECKS[FORK-GATED]: no quorums, inline grant type ≠ 3, no KeyAuthorized events with type 3 | handler.tl (tempo_at(Fork.T14) gates); pc_kc.tl selector schedule; account_keychain.tl extern pre_t14 | none | c | Specs model T14+ only. |
| TEMPO-ACCOUNT-FAILED-ROLLBACK | A failed tx keeps no owner update or migration, only registration | STEP_CHECKS[FAILED-ROLLBACK]: a failed tx has no own writes, and its commitment is unchanged or registered at a version-0 config's hash | handler.tl (registration "outside the batch checkpoint", ~L2953); pc_ca.tl | none | c | Revert/checkpoint semantics. |
| TEMPO-ACCOUNT-DERIVED-ADDRESS | A registering account is outside reserved address spaces | STEP_CHECKS[DERIVED-ADDRESS]: version-0 quorum of an uncommitted account ⇒ spec::reserved(account) = None | pc_ca.tl ca_derive | none | c | Hash-derived address. |
| TEMPO-ACCOUNT-GRANT-SIGNER | (T14+) An inline grant is signed by the parent's key/quorum, or by an admin key it already had that also signs the tx | STEP_CHECKS[GRANT-SIGNER]: each key-authorization signer is the sender, or (not via quorum) an access key that signs the tx and is admin at pre-state | authhash.tl keyauth_signer; handler_key.tl hd_kc_validate (`KeyAuthorizationNotSignedByRoot`) | none | c | |
| TEMPO-ACCOUNT-GRANT-TYPE | (T14+) An access key using a same-tx grant signs as the grant's key type | STEP_CHECKS[GRANT-TYPE]: inline grant used by an access key ⇒ access_key_type = grant.key_type | handler_key.tl (`hd_ka_sigty` check) | none | c | |
| TEMPO-ACCOUNT-ACCESS-KEY-TYPE | (T14+) An access key signs as its stored grant type, except a configurable signature may use an ordinary grant whose key ID has a commitment | STEP_CHECKS[ACCESS-KEY-TYPE]: for each non-inline active key, ordinary signature type = stored signatureType; configurable ⇒ stored = 3 or key's commitment ≠ 0 | handler_key.tl; account_keychain.tl state key_sig_type | none | c | |
| TEMPO-ACCOUNT-GRANT-AUTHORITY | (T14+) Grants change only in the parent's own txs, by key or quorum, never as an admin key | STEP_CHECKS[GRANT-AUTHORITY]: each keychain grant event's account = tx.sender, not an admin authorization, and no access-key signer unless it is the one inline-grant event | account_keychain.tl ops authorize_key*, revoke_key, update_spending_limit, set/remove_allowed_calls → pc_lg_account_keychain.tl | `guard admin_caller: tx_origin == sender unless pre_t2 before key_sig_type, key_expiry, key_revoked, key_admin, witnesses, is_scoped, scope_target;` | a (caller = tx origin); c (signer kind, inline exemption) | The ensure_admin_caller T14 rule (header: "a nonzero transaction_key must be the caller's own (unretired) root key") is a require, not a clause. Proved in Lean (Invariants/Keychain/Grant.lean): grant_authority, for every op, and grant_reach, over every run, say a changed grant cell was changed by a grant op whose caller was tx_origin (from T2), signed by an access key only from T6 and by none but its own unretired root from T14, at the caller's own row (is_scoped and scope_target are keyed by the limit key, a witness). The signer kind beyond transaction_key and the inline exemption stay level c. |
| TEMPO-ACCOUNT-MARKER | An account with a commitment has 0xef marker code | LEAF_CHECKS[MARKER]: post commitment ≠ 0 ⇒ code_hash = MARKER_CODE_HASH | handler.tl (marker install ~L2704/2794/2953); pc_ca.tl ca_code_ok | none (account code not in any spec; extern invalid_code) | c | |
| TEMPO-ACCOUNT-MARKER-INSTALL | Only registration and migration install the marker | LEAF_CHECKS[MARKER-INSTALL]: marker newly installed (not a TIP-20-prefix address) ⇒ pre code empty, pre commitment = 0, post ≠ 0 | handler.tl, pc_ca.tl | none | c | |
| TEMPO-ACCOUNT-GRANT-DELEGATE | A key-type-3 grant names a delegate ≠ parent, outside reserved spaces, without other code | LEAF_CHECKS[GRANT-DELEGATE]: delegate ≠ parent, not reserved, pre code empty or marker (or cleared by the auth list) | account_keychain.tl authorize_key (extern `valid_delegate`, const CONFIGURABLE_ACCOUNT = 3); pc_kc.tl | none | c | The code/address checks are extern in the ledger. |
| TEMPO-ACCOUNT-MARKER-KEPT | Nothing changes or clears the marker | LEAF_CHECKS[MARKER-KEPT]: pre code = marker ⇒ post code = marker | handler.tl (EIP-7702 auth apply hd_auth_apply), exec code writes | none | c | |

## Block

| ID | Statement | Rust check | tempolang code | Existing clause | Level | Notes |
|---|---|---|---|---|---|---|
| TEMPO-BLOCK-GAS-MONOTONIC | Receipts' cumulative gas never decreases | block.rs:CHECKS[GAS_MONOTONIC]: for consecutive receipts, cumulative_gas_used[i] ≥ [i−1] | src-tl/node/import.tl imp_execute1: `imp_gas_sum = wadd(imp_gas_sum, if_gas_used)` then `imp_receipt_put(t, kk, imp_gas_sum)`; imp_tx_gas_fits (`@ensures(used <= gl when result != 0)`); final `imp_gas_sum != imp_u(hdr, I_GAS_USED)` check | none (tl0 `@ensures` on imp_tx_gas_fits only) | c | Monotonicity needs wadd not to wrap. It follows from used ≤ gas limit (imp_tx_gas_fits) and gas_used ≤ the tx's limit, but no clause states it. |

## Nonces (no Rust check in crates/invariants)

| ID | Statement | Rust check | tempolang code | Existing clause | Level | Notes |
|---|---|---|---|---|---|---|
| nonce.tl nonce_mono | 2D nonces never decrease | none | examples/precompiles/nonce.tl state nonces; op increment_nonce → pc_lg_nonce.tl (handler.tl hdl_tlg_nonce_incr) | `invariant nonce_mono[a: address][k: bytes32]: old(nonces[a][k]) <= nonces[a][k];` and increment_nonce `ensures nonces[account][nonce_key] == old(nonces[account][nonce_key]) + 1` | a | The spec comment says "a used (account, key, nonce) can never be replayed". Also `nonce_u64[a][k]`. |
| nonce.tl expiring window | Expiring nonces mark only in-window hashes; ring pointer bounded | none | nonce.tl op check_and_mark_expiring_nonce → pc_lg_nonce.tl (hdl_tlg_nonce_mark) | `guard in_window: valid_before > block_timestamp before expiring_nonce_seen, expiring_nonce_ring, expiring_nonce_ring_ptr;`, `invariant ptr_bound: expiring_nonce_ring_ptr < 3000000;`, ensures `old(expiring_nonce_seen[hash]) <= block_timestamp` | a | Spec comment: "(A guard 'nonce_key != 0 before nonces' is not provable yet ...)". A per-op ensures and a revert clause cover it instead: `ensures nonces[...] == old(...) when nonce_key == 0`, `reverts when nonce_key == 0`. |
| protocol nonce (key 0) | The account nonce must equal the tx nonce and goes up by 1 | none | not in nonce.tl ("Key 0 is the protocol nonce, kept in the account, which the precompile does not serve"). src-tl/node/handler.tl ~L2802: `sx_nonce[si] != nonce` drops the tx, then `sx_set_nonce(si, nonce + 1)`; also hd_auth_apply, create/burn paths (`@unspecced("bumps sx_nonce ...")`) | none | c | tl0 marks these functions `@unspecced`. |
| tip20.tl nonce_mono | Permit nonces never decrease, and move only under a valid signature | none | examples/tip20.tl state permit_nonces, op permit; node pc_tip20.tl np_t20_permit (tip20_node.tl has the cell and view only) | `invariant nonce_mono[a: address]: old(permit_nonces[a]) <= permit_nonces[a];`, `guard signed: permit_signature_ok before permit_nonces;` | a | ECDSA is extern (permit_signature_ok). |
| receive_policy_guard nonce_mono | The receipt nonce never decreases | none | receive_policy_guard.tl state nonce | `invariant nonce_mono: old(nonce) <= nonce;`, `nonce_bound` | a | |

## Declared spec clauses relevant to these IDs, per file

- examples/tip20.tl: cap_bound, supply_bound, conserve, policy_bound; guards unpaused, admin_only, signed, known_policy, role_admin; nonce_mono[a].
- examples/tip20_core.tl: cap_bound, supply_bound, conserve. Its "Left out: roles, pause, TIP-403 policies, virtual addresses, memos, events, rewards."
- examples/precompiles/tip20_node.tl: cap_bound, supply_bound, conserve, supply_kept, balance_kept[a].
- examples/fees.tl: moves, solvent, lp, reserve_user_u128[u][v]. The header notes that the reserve_validator u128 step invariant "is left out" because stating it loses an overflow proof; Invariants.Fees.fees_reserve_validator_u128 proves it in Lean.
- examples/precompiles/fee_manager_node.tl: pool_user_u128[k], pool_validator_u128[k], lp. It says it has no moves or solvent.
- examples/precompiles/stablecoin_dex.tl: base_cap, quote_cap, base_internal, base_escrow, quote_internal, quote_escrow, books_bound, seq_bound, seq_mono, books_mono, book_once[k].
- examples/precompiles/stablecoin_dex_node.tl: balance_down[u][t], books_bound, books_mono.
- examples/precompiles/nonce.tl: ptr_bound, in_window (guard), nonce_mono[a][k], nonce_u64[a][k].
- examples/precompiles/account_keychain.tl: admin_caller (guard), witness_burned[a][w], revoked_once[a][k], revoked_dead[a][k], max_u128_row[k][t].
- examples/precompiles/receive_policy_guard.tl: nonce_bound, solvent (`sum(balances) == escrowed`), nonce_mono, receipt_no_grow[k].
- examples/precompiles/configurable_account.tl: configurable_once[a], version_mono[a], version_u64[a].
- examples/precompiles/tip403_registry.tl (receive policies): recv_mode_fit[a], guard receivers.

## Main gaps for the Lean effort

1. Per-token custody (DEX10, DEX10-STEP). stablecoin_dex.tl has no holdings cell. FEE5 and FEE5-STEP are proved per token on fees.tl (Invariants/Fees/Custody.lean, with the keyed checker of Fees/KeyLin.lean), as fees.tl's header argues.
2. Per-pool LP shape (AMM30, AMM14). AMM14 is proved per pool without the MIN_LIQUIDITY margin (Fees/Custody.lean, Fees/Node.lean); the margin and AMM30's shape are open. fee_manager_node.tl keys everything by pool_id, so it's the natural target.
3. Burn pro-rata and exit liveness (AMM5, AMM-EXIT). The fee_manager_node.tl burn body computes the quotient, but no clause states its value or rules out the Panic branches.
4. Everything about events, signatures, receipts, markers and tx-level authority (TRANSFER-EVENTS, most of TEMPO-ACCOUNT-*, CLAIM-AUTHORITY, BLOCK-GAS-MONOTONIC, the protocol nonce) is node behaviour (c), in handler.tl, pc_ca.tl, sig.tl, import.tl and pc_tip20.tl.
