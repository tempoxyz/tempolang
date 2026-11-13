# Zone SPF in tempolang

A tempolang implementation of the Tempo Zones stateless proof function
(`zone_spf::prove_zone_batch` in tempoxyz/zones, pinned at d62366c520053a72eabe272bbc2826419335152b),
which agrees with the Rust one on every fixture: the same `BatchOutput` or the same error.

## The line

- **Core** (`src-tl/spf/`, plus every file listed in `src-tl/spf/build.d/*.list`): a pure function
  `spf_run(in_addr, in_len, out_addr, out_cap) -> out_len`. It reads only the input bytes and writes
  only the output buffer and its own preallocated memory. No core file may use `syscall6`, `argv`,
  `argc`, `mmap`, `mprotect`, `exit` or any clock, random source or file call
  (`tests/spf/purity.sh` enforces this over every file in the core lists). No JIT, no disk store, no JSON.
  Arena memory is reserved by the driver before the core runs.
- **Driver** (`src-tl/spf/drivers/spf_main.tl`, the only impure file): reads the whole witness from
  stdin, reserves memory, enters seccomp strict mode (prctl PR_SET_SECCOMP, SECCOMP_MODE_STRICT: only
  read, write, exit stay allowed), calls `spf_run`, writes the result line to stdout, exits 0.
- **Oracle** (`oracle/spf/`, Rust, depends on tempoxyz/zones at the pinned rev): produces the fixtures
  from the Rust SPF. It is test tooling, never linked into the core.

## Input: SPFW v1

Integers are u64 little-endian unless noted. `bytes` = u64 length || raw bytes. `list<T>` = u64 count || items.
`b32` = 32 raw bytes, `b20` = 20 raw bytes. U256 values are b32 big-endian.

    magic            8 bytes "SPFW\0\0\0\x01"
    config           bytes   (TLV body, see below)
    public_inputs    parent_chain_id u64, zone_id u64, tempo_block_number u64,
                     anchor_block_number u64, anchor_block_hash b32,
                     expected_withdrawal_batch_index u64
    parent_header    bytes   (RLP of the TempoHeader, exactly as serde_rlp writes it)
    zone_blocks      list<block>
      block:         number u64, parent_hash b32, timestamp u64, timestamp_millis_part u64,
                     beneficiary b20, import_kind u64 (0 Full, 1 CheckpointOnly),
                     Full:           header_rlp bytes, deposits bytes, decryptions bytes, enabled_tokens bytes
                                     (each the Solidity ABI encoding abi.encode(T[]) of that list, the
                                     tempo_zone_contracts sol types)
                     CheckpointOnly: headers_rlp list<bytes>
                     has_finalize u64 (0/1), finalize_count b32,
                     encrypted_senders list<bytes>, transactions list<bytes> (EIP-2718 encoded)
    zone_state_witness   node_pool list<bytes>, bytecodes list<bytes>
    tempo_state_witness  initial_tempo_header_rlp bytes, node_pool list<bytes>
    tempo_ancestry_headers list<bytes>

Config TLV body: repeated (tag u64, value bytes) until the end. Tags are defined in
`docs/spf/CONFIG_TAGS.md` by the oracle lane: at least chain_id, zone_id, portal address, the Tempo
hardfork activation schedule (fork index and timestamp/block for each fork the ZoneChainSpec carries),
and any chain-spec parameter the EVM config or Tempo block assembler reads (base fee params, gas limits,
genesis hash, etc.). An unknown tag is an error.

## Output: one line of ASCII

    ok <next_zone_height> <prevBlockHash> <nextBlockHash> <prevProcessedHash> <nextProcessedHash> <prevDepositNumber> <nextDepositNumber> <prevProcessedTokenCount> <nextProcessedTokenCount> <withdrawal_queue_hash> <withdrawal_batch_index>
    err <Variant>[ <InnerVariant>][ block_index=<n>]

Numbers decimal, hashes `0x` + 64 lowercase hex. `<Variant>` is the `zone_spf::Error` variant name.
For `MptValidation`, `WitnessDatabase` and `ZoneChainId`, `<InnerVariant>` is the wrapped error's variant
name. `block_index=` is present exactly when the variant has a block_index field. The test compares
this whole line. Malformed SPFW input prints `err MalformedInput` (never produced by the oracle except
for fixtures named malformed_*).

## Fixtures and tests

`tests/spf/fixtures/<name>.spfw` and `<name>.expected` (one line as above), written only by the oracle.
`tests/spf/run.sh` builds the core with stage0, runs `tests/spf/purity.sh`, then runs every fixture through
the binary and fails on any line that differs, printing the name, expected and actual.

## Layout and owners (one lane per file set; never edit another lane's files)

| Lane | Files |
|---|---|
| oracle | `oracle/spf/**`, `tests/spf/fixtures/**`, `docs/spf/CONFIG_TAGS.md` |
| input+trie+headers | `src-tl/spf/input.tl`, `rlp.tl`, `header.tl`, `mpt.tl`, `zone_db.tl`, `tempo_db.tl` |
| driver+assembly | `src-tl/spf/spf.tl`, `assemble.tl`, `out.tl`, `drivers/**`, `build.d/**`, `tests/spf/run.sh`, `tests/spf/purity.sh` |
| zone EVM | `src-tl/spf/zevm*.tl`, `ztx.tl`, `zhandler.tl`, `zsystem.tl` |
| zone precompiles | `src-tl/spf/zpc_*.tl` (all but privacy crypto) |
| privacy crypto | `src-tl/spf/zpc_ecies.tl`, `zpc_aes_gcm.tl`, `zpc_chaum_pedersen.tl`, `src-tl/crypto/aes*.tl`, `hkdf*.tl` |

Reuse `src-tl/exec/` (EVM, gas, tx, tempo.tl), `src-tl/crypto/` and `src-tl/store/` code by listing files,
not by copying; when a reused file needs a change, make it minimal and say so in your result.
Seams between lanes are declared in `docs/spf/SEAMS.md`: append the functions you export and need there.
