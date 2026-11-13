# SPFW v1 config tags

Owner: oracle lane. The SPFW `config` field is a TLV body: repeated `(tag u64, value bytes)` to the end
of the field, where `bytes` = u64 LE length || raw bytes (the SPFW conventions: integers u64 LE, b20/b32 raw,
U256 as b32 big-endian). The oracle writes **every tag below exactly once, in ascending tag order**, and
derives each value from the `SpfConfig` it passes to `zone_spf::prove_zone_batch`
(`config.chain_spec()`, a `ZoneChainSpec` whose `inner` is the `TempoChainSpec`). A reader must reject
(`err MalformedInput`) an unknown tag, a duplicate tag, a value of the wrong length, or a missing tag.

The config is trusted (verifier-chosen), so the core may use the derived tags (ZONE_ID, PORTAL) directly
instead of recomputing them; the oracle guarantees they agree with CHAIN_ID.

## Tags

| Tag | Name | Value | Rust source |
|---|---|---|---|
| `0x01` | CHAIN_ID | u64 | `config.chain_spec().chain_id()` (= genesis `config.chainId`). Used for `ChainIdMismatch` (compared with `zone_chain_id(public.parent_chain_id, public.zone_id)`), `cfg_env.chain_id`, and the `chain_id` of the three system legacy txs. |
| `0x02` | ZONE_ID | u64 (fits u32) | `ZoneChainSpec::zone_id()` = `decode_zone_chain_id(CHAIN_ID).1` |
| `0x03` | PORTAL | b20 | `SpfConfig::portal()` = `tempo_precompiles::zone_factory::portal_address(ZONE_ID)` = 12-byte `ZONE_PORTAL_PREFIX` (`5ad0` then 10 zero bytes) \|\| u64 BE zone id. Passed to `ZoneEvmFactory` (L1OverlayDB + zone precompiles). |
| `0x04` | EPOCH_LENGTH | u64 | `TempoChainSpec.info.epoch_length().unwrap_or(NonZeroU64::MIN)` (effective value, never 0): `TempoBlockEnv.epoch_length` in `TempoEvmConfig::next_evm_env`. |
| `0x05` | DEPOSIT_CONTRACT | b20 | `deposit_contract_address().unwrap_or(MAINNET_DEPOSIT_CONTRACT_ADDRESS)` (effective value): EIP-6110 deposit-request log scan in `EthBlockExecutor::finish` when Prague is active. |
| `0x100 + i` | ETH_FORK[i] | fork condition (below) | `chain_spec.ethereum_fork_activation(EthereumHardfork::VARIANTS[i])`, i = 0..=25, all written (Never included) |
| `0x200 + i` | TEMPO_FORK[i] | fork condition (below) | `chain_spec.tempo_fork_activation(TempoHardfork::VARIANTS[i])`, i = 0..=18, all written |
| `0x300` | BLOB_CANCUN | blob params (below) | `TempoChainSpec.inner.blob_params.cancun` |
| `0x301` | BLOB_PRAGUE | blob params | `.blob_params.prague` |
| `0x302` | BLOB_OSAKA | blob params | `.blob_params.osaka` |
| `0x303` | BLOB_SCHEDULED | u64 count, then count × (timestamp u64, blob params) | `.blob_params.scheduled` (in its order, ascending timestamps) |

EthereumHardfork::VARIANTS (alloy-hardforks 0.4.9), index i → tag 0x100+i:
0 Frontier, 1 Homestead, 2 Dao, 3 Tangerine, 4 SpuriousDragon, 5 Byzantium, 6 Constantinople, 7 Petersburg,
8 Istanbul, 9 MuirGlacier, 10 Berlin, 11 London, 12 ArrowGlacier, 13 GrayGlacier, 14 Paris, 15 Shanghai,
16 Cancun, 17 Prague, 18 Osaka, 19 Bpo1, 20 Bpo2, 21 Bpo3, 22 Bpo4, 23 Bpo5, 24 Amsterdam, 25 Bogota.

TempoHardfork::VARIANTS (tempo 446e948e), index i → tag 0x200+i:
0 Genesis, 1 T0, 2 T1, 3 T1A, 4 T1B, 5 T1C, 6 T2, 7 T3, 8 T4, 9 T5, 10 T6, 11 T7, 12 T8, 13 T9, 14 T10,
15 T11, 16 T12, 17 T13, 18 T14.  (19 entries: i = 0..=18, tags 0x200..=0x212.)

### Fork condition encoding (`alloy_hardforks::ForkCondition`)

    kind u64, then
      kind 0 Never:     nothing                          (8 bytes total)
      kind 1 Block:     block u64                        (16 bytes)
      kind 2 Timestamp: timestamp u64                    (16 bytes)
      kind 3 TTD:       activation_block_number u64, fork_block_present u64 (0/1), fork_block u64 (0 when absent),
                        total_difficulty b32 big-endian  (64 bytes)

Semantics the Rust uses (copy exactly):
- `active_at_timestamp(t)`: true only for kind 2 with `t >= timestamp`. A Block/TTD condition is never active by timestamp.
- `active_at_block(n)`: kind 1 with `n >= block`, or kind 3 with `n >= activation_block_number`.
- `transitions_at_block(n)`: kind 1 with `n == block` (only the DAO drain uses it).
- `is_<eth fork>_active_at_timestamp(t)` (Shanghai, Cancun, Prague, Osaka, Amsterdam…) = ETH_FORK[fork].active_at_timestamp(t);
  `is_london_active_at_block(n)`, `is_paris_active_at_block(n)`, spurious dragon, byzantium etc. = active_at_block(n).
- `tempo_hardfork_at(t)`: scan TempoHardfork::VARIANTS from the last (T14) down; the first whose TEMPO_FORK condition is
  `active_at_timestamp(t)` wins; if none, Genesis. This is `cfg_env.spec` (TempoHardfork) for the block at timestamp t.

Where each is read per zone block (timestamp = block.timestamp, number = block.number):
- `TempoEvmConfig::next_evm_env`: spec = tempo_hardfork_at(t); gas params/tx gas cap from spec; Osaka at t → tx_gas_limit_cap
  (then overwritten by `spec.tx_gas_limit_cap()`); Paris at block → difficulty 0 / prevrandao Some(0); blob params at t →
  `max_blobs_per_tx` and `blob_gasprice = calc_blob_fee(excess)` where excess = parent.next_block_excess_blob_gas(params).
- SPF `next_block_env_attributes` / `next_block_execution_context`: Cancun at t → parent_beacon_block_root Some(0);
  Shanghai at t → withdrawals Some(empty).
- `EthBlockExecutor` (spec = ZoneChainSpec): Prague at t → EIP-2935 parent-hash system call and, in finish, EIP-6110 deposit
  scan (DEPOSIT_CONTRACT) + EIP-7002/7251 system calls; Cancun at t → EIP-4788 call and blob gas accounting; Amsterdam at t →
  EIP-8282 system calls; block reward via base_block_reward (Paris/Byzantium/Constantinople at block); DAO transitions_at_block.
- `TempoBlockAssembler` (spec = TempoChainSpec): Shanghai at t → withdrawals_root; Prague at t → requests_hash; London at
  block → base_fee_per_gas = Some(block_env.basefee) (= 0); Cancun at t → blob_gas_used and excess_blob_gas (Cancun at
  parent.timestamp → `parent.maybe_next_block_excess_blob_gas(blob_params_at(t))`, else
  `BlobParams::cancun().next_block_excess_blob_gas_osaka(0, 0, 0)`).

### Blob params encoding (`alloy_eips::eip7840::BlobParams`), 64 bytes

    target_blob_count u64, max_blob_count u64, update_fraction u128 LE (lo u64, hi u64),
    min_blob_fee u128 LE (lo u64, hi u64), max_blobs_per_tx u64, blob_base_cost u64

`blob_params_at_timestamp(t)` (reth `ChainSpec`): the last BLOB_SCHEDULED entry with `t >= timestamp`, else Osaka active at t →
BLOB_OSAKA, else Prague → BLOB_PRAGUE, else Cancun → BLOB_CANCUN, else None.

## Not in the config, and why

- **Base fee params**: the Zone base fee is always 0 (`ZoneChainSpec::next_block_base_fee` returns `Some(0)` and
  `ZoneEvmConfig::next_evm_env` overwrites `block_env.basefee` with it), so `BaseFeeParams` never reach the output.
  (`TempoChainSpec::next_block_base_fee` is still evaluated first and its value discarded; it only reads the parent base fee,
  which the SPF has already required to be present, `MissingParentBaseFee`.)
- **Gas limits**: the block gas limit is `parent_header.gas_limit` (witness); general/shared gas limits are 0 by construction
  (`ZoneChainSpec` gas policy and the SPF's attributes). No chain-spec gas-limit setting is read.
- **Genesis hash / genesis header**: not read by `prove_zone_batch`; the parent is `witness.parent_header`.
- **Parent Tempo chain id**: comes from public inputs; the only check is CHAIN_ID == `zone_chain_id(parent_chain_id, zone_id)`.

## Inputs the core must reject as MalformedInput (the Rust types cannot hold them)

- `public_inputs.zone_id` > 0xffffffff (Rust `u32`).
- `parent_header` that is not exactly-decodable `TempoHeader` RLP; the oracle always writes canonical RLP, so
  `keccak(parent_header bytes)` = `parent_header.hash_slow()`.
- `deposits` / `decryptions` / `enabled_tokens` that are not a valid `abi.encode(T[])` (alloy `abi_decode` with validation)
  of `QueuedDeposit[]` / `DecryptionData[]` / `EnabledToken[]`; `import_kind` / `has_finalize` outside 0/1;
  trailing bytes after `tempo_ancestry_headers`.
