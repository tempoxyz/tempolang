// spf spf.tl: the Zone stateless proof function, zone_spf::prove_zone_batch
// (tempoxyz/zones crates/spf/src/lib.rs at d62366c5), as one pure function:
//   spf_run(in_addr, in_len, out_addr, out_cap) -> out_len
// reads the SPFW v1 witness at in_addr (docs/ARCHITECTURE.md, Zone SPF), writes the result line
// ("ok ..." or "err ...", out.tl) at out_addr and returns its length. Owner: driver+assembly
// lane. Pure (tests/spf/purity.sh): arena memory and the input/output buffers only.
//
// Every validation runs in the Rust order:
//   EmptyZoneBatch, ZoneChainId / ChainIdMismatch, the Zone witness (zdb_init),
//   initial ZoneInbox reads, the Tempo witness (twd_init), InitialTempoCheckpointMismatch,
//   then per block: BlockParentHashMismatch, BlockNumberOverflow / BlockNumberMismatch,
//   timestamps, system inputs, batch shape, Tempo import, execution (zevm), state root,
//   assembly (assemble.tl); then the final reads, FinalTempoBlockNumberMismatch, the
//   Tempo anchor (ancestry headers) and WithdrawalBatchIndexMismatch.
// Seams (docs/ARCHITECTURE.md, Zone SPF): spi_* (input.tl), sh_* (header.tl), zdb_* (zone_db.tl),
// twd_* (tempo_db.tl), zevm_* / zst_* (zevm.tl), scfg_* (the config reader below), sa_* (assemble.tl).
// Prefixes sp_ / SP_ (flow) and scfg_ / SCFG_ (config).

const SP_MAINNET_CHAIN_ID = 4217;
const SP_MODERATO_CHAIN_ID = 42431;
const SP_ZONE_CHAIN_ID_BASE = 421700000;
const SP_ZONE_CHAIN_ID_RANGE = 1002610000;
const SP_ZONE_CHAIN_ID_BASE_TESTNET = 1424310000;
const SP_ZONE_CHAIN_ID_RANGE_TESTNET = 723173648;
const SP_MAX_GENERIC_PARENT_CHAIN_ID = 1048574;     // (1 << 20) - 2
const SP_MAX_UNPROCESSED_DEPOSITS = 230;
const SP_MAX_UNPROCESSED_TOKEN_ENABLEMENTS = 8;
const SP_U64_MAX = 0xffffffffffffffff;

// Storage slots (tempo-precompiles #[contract] layout of the zone predeploys):
// TempoState { tempo_block_hash: B256 @0, tempo_block_number: u64 @1 }
// ZoneInbox { processed_deposit_queue_hash @0, processed_deposit_number @1,
//             withdrawal_bounce_backs @2, processed_token_enablement_hash @3,
//             processed_enabled_token_count @4 }
// ZoneOutbox { tempo_gas_rate u128 + next_withdrawal_index u64 @0, withdrawal_queue_hash @1,
//              withdrawal_batch_index u64 (low 64 bits) @2, ... }
const SP_SLOT_TEMPO_BLOCK_HASH = 0;
const SP_SLOT_TEMPO_BLOCK_NUMBER = 1;
const SP_SLOT_PROCESSED_DEPOSIT_QUEUE_HASH = 0;
const SP_SLOT_PROCESSED_DEPOSIT_NUMBER = 1;
const SP_SLOT_PROCESSED_ENABLED_TOKEN_COUNT = 4;
const SP_SLOT_WITHDRAWAL_QUEUE_HASH = 1;
const SP_SLOT_WITHDRAWAL_BATCH_INDEX = 2;

// The zone predeploys: 0x1c00..00 TempoState, 0x1c00..01 ZoneInbox, 0x1c00..02 ZoneOutbox.
const SP_TEMPO_STATE = 0;
const SP_ZONE_INBOX = 1;
const SP_ZONE_OUTBOX = 2;


var sp_ready: u64;
var sp_addr: u64;      // 20-byte predeploy address scratch
var sp_slot: u64;      // 32-byte slot scratch
var sp_val: u64;       // 32-byte read result
var sp_hash: u64;      // 32-byte hash scratch
var sp_root: u64;      // 32-byte state root of the block just executed
var sp_prev_processed_hash: u64;
var sp_next_processed_hash: u64;
var sp_wq_hash: u64;
var sp_tempo_hash: u64;
var sp_out_parent_hash: u64;
var sp_next_block_hash: u64;
var sp_prev_number: u64;
var sp_next_number: u64;
var sp_prev_tokens: u64;
var sp_next_tokens: u64;
var sp_wbi: u64;
var sp_hdr_a: u64;     // two header records, swapped per block (previous_header, assembled)
var sp_hdr_b: u64;
var sp_anc: u64;       // decoded ancestry header

fn sp_init() -> u64 {
    if sp_ready == 1 {
        return 0;
    }
    sp_ready = 1;
    sp_addr = arena_alloc(32);
    sp_slot = arena_alloc(32);
    sp_val = arena_alloc(32);
    sp_hash = arena_alloc(32);
    sp_root = arena_alloc(32);
    sp_prev_processed_hash = arena_alloc(32);
    sp_next_processed_hash = arena_alloc(32);
    sp_wq_hash = arena_alloc(32);
    sp_tempo_hash = arena_alloc(32);
    sp_out_parent_hash = arena_alloc(32);
    sp_next_block_hash = arena_alloc(32);
    sp_hdr_a = sh_new();
    sp_hdr_b = sh_new();
    sp_anc = sh_new();
    sa_init();
    zevm_init();
    return 0;
}

// ---- byte helpers ----

fn sp_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1048576 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

fn sp_copy(d: u64, s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1073741824 {
        store8(d + i, load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn sp_zero(d: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1073741824 {
        store8(d + i, 0);
        i = i + 1;
    }
    return 0;
}

// The low 64 bits of a 32-byte big-endian value.
fn sp_be_low64(a: u64) -> u64 {
    let v = 0;
    let i = 24;
    while i < 32 fuel 8 {
        v = (v << 8) | load8(a + i);
        i = i + 1;
    }
    return v;
}

// 1 when the 32-byte big-endian value at a equals the u64 v.
fn sp_be_eq64(a: u64, v: u64) -> u64 {
    let i = 0;
    while i < 24 fuel 24 {
        if load8(a + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return sp_be_low64(a) == v;
}

fn sp_set_be64(d: u64, v: u64) -> u64 {
    sp_zero(d, 24);
    let i = 0;
    while i < 8 fuel 8 {
        store8(d + 31 - i, (v >> (8 * i)) & 255);
        i = i + 1;
    }
    return 0;
}

// The zone predeploy 0x1c000000000000000000000000000000000000NN at sp_addr.
fn sp_predeploy(nn: u64) -> u64 {
    sp_zero(sp_addr, 20);
    store8(sp_addr, 0x1c);
    store8(sp_addr + 19, nn);
    return sp_addr;
}

// ---- error mapping from the trie lane's codes (docs/ARCHITECTURE.md, Zone SPF) ----

// smt code 1..10 -> MptValidation <inner>; zdb code >= 256 -> WitnessDatabase <inner>.
fn sp_dbfail(code: u64, idx: u64) -> u64 {
    if code < 256 {
        return spf_fail(SE_MptValidation, SI_DuplicateNodeHash + code - 1, idx);
    }
    if code < 512 {
        return spf_fail(SE_WitnessDatabase, SI_Mpt, idx);
    }
    return spf_fail(SE_WitnessDatabase, SI_MissingCode + code - 513, idx);
}

// read_zone_storage: zone state (execution overlay, else the witness) at predeploy nn, slot s.
// Result: 32 big-endian bytes at sp_val.
fn sp_read(nn: u64, s: u64) -> u64 {
    sp_predeploy(nn);
    sp_set_be64(sp_slot, s);
    if zst_storage(sp_addr, sp_slot, sp_val) != 0 {
        if spf_failed() == 0 {
            return spf_fail(SE_WitnessDatabase, SI_Mpt, SPF_NOIDX);
        }
        return 1;
    }
    return 0;
}

// ---- zone_primitives::constants::zone_chain_id ----

var sp_chain_id: u64;

fn sp_zone_chain_id(parent: u64, zone: u64) -> u64 {
    if parent == 0 || parent > SP_MAX_GENERIC_PARENT_CHAIN_ID {
        return spf_fail(SE_ZoneChainId, SI_InvalidParentChainId, SPF_NOIDX);
    }
    if (parent == SP_MAINNET_CHAIN_ID && zone >= SP_ZONE_CHAIN_ID_RANGE) || (parent == SP_MODERATO_CHAIN_ID && zone >= SP_ZONE_CHAIN_ID_RANGE_TESTNET) {
        return spf_fail(SE_ZoneChainId, SI_ZoneIdOutOfRange, SPF_NOIDX);
    }
    if parent == SP_MAINNET_CHAIN_ID {
        sp_chain_id = SP_ZONE_CHAIN_ID_BASE + zone;
    } else if parent == SP_MODERATO_CHAIN_ID {
        sp_chain_id = SP_ZONE_CHAIN_ID_BASE_TESTNET + zone;
    } else {
        sp_chain_id = (parent << 32) | zone;
    }
    return 0;
}

// ---- per-block validations ----

fn sp_blk(i: u64, w: u64) -> u64 {
    return load64(spi_blk(i) + 8 * w);
}

// validate_zone_block_timestamp
fn sp_check_timestamp(i: u64, parent: u64) -> u64 {
    let ts = sp_blk(i, SPI_B_TIMESTAMP);
    let ms = sp_blk(i, SPI_B_MILLIS);
    if ms >= 1000 {
        return spf_fail(SE_InvalidTimestampMillisPart, SI_NONE, i);
    }
    if ts > SP_U64_MAX / 1000 || ts * 1000 > SP_U64_MAX - ms {
        return spf_fail(SE_BlockTimestampOverflow, SI_NONE, i);
    }
    let actual = ts * 1000 + ms;
    let pts = load64(parent + SH_TIMESTAMP);
    let pms = load64(parent + SH_MILLIS);
    if pts > SP_U64_MAX / 1000 || pts * 1000 > SP_U64_MAX - pms {
        return spf_fail(SE_ParentTimestampOverflow, SI_NONE, i);
    }
    if actual < pts * 1000 + pms {
        return spf_fail(SE_BlockTimestampRegression, SI_NONE, SPF_NOIDX);
    }
    return 0;
}

// validate_system_inputs
fn sp_check_system_inputs(i: u64) -> u64 {
    let kind = sp_blk(i, SPI_B_KIND);
    if sp_blk(i, SPI_B_NHEADERS) == 0 {
        return spf_fail(SE_MissingTempoHeaders, SI_NONE, i);
    }
    let nsenders = sp_blk(i, SPI_B_NSENDERS);
    let has_fin = sp_blk(i, SPI_B_HAS_FINALIZE);
    if kind == 0 {
        if sa_abi_count(sp_blk(i, SPI_B_DEPOSITS), sp_blk(i, SPI_B_DEPOSITS + 1)) > SP_MAX_UNPROCESSED_DEPOSITS || sa_abi_count(sp_blk(i, SPI_B_ENABLED_TOKENS), sp_blk(i, SPI_B_ENABLED_TOKENS + 1)) > SP_MAX_UNPROCESSED_TOKEN_ENABLEMENTS {
            return spf_fail(SE_PortalWorkCapacityExceeded, SI_NONE, i);
        }
    } else {
        if sp_blk(i, SPI_B_NTXS) != 0 || has_fin != 0 || nsenders != 0 {
            return spf_fail(SE_InvalidCheckpointOnlyBlock, SI_NONE, i);
        }
    }
    if has_fin != 0 {
        if sp_be_eq64(sp_blk(i, SPI_B_FINALIZE_COUNT), nsenders) == 0 {
            return spf_fail(SE_FinalizationEncryptedSenderCountMismatch, SI_NONE, i);
        }
    } else if nsenders != 0 {
        return spf_fail(SE_FinalizationEncryptedSendersWithoutCount, SI_NONE, i);
    }
    return 0;
}

// validate_batch_block_shape
fn sp_check_shape(i: u64, is_last: u64) -> u64 {
    let kind = sp_blk(i, SPI_B_KIND);
    let has_fin = sp_blk(i, SPI_B_HAS_FINALIZE);
    let valid = 0;
    if kind == 1 {
        valid = is_last == 0;
    } else if is_last == 0 {
        valid = has_fin == 0;
    } else {
        valid = has_fin == 1;
    }
    if valid == 0 {
        return spf_fail(SE_InvalidBatchShape, SI_NONE, SPF_NOIDX);
    }
    return 0;
}

// ---- validate_tempo_anchor ----

fn sp_check_anchor(tnum: u64, thash: u64) -> u64 {
    let anum = spi_anchor_block_number;
    if anum < tnum {
        return spf_fail(SE_AnchorBlockNumberBeforeTempo, SI_NONE, SPF_NOIDX);
    }
    let n = spi_nancestry;
    if anum == tnum {
        if n != 0 {
            return spf_fail(SE_UnexpectedTempoAncestryHeaders, SI_NONE, SPF_NOIDX);
        }
        if sp_eq(thash, spi_anchor_hash, 32) == 0 {
            return spf_fail(SE_TempoAnchorHashMismatch, SI_NONE, SPF_NOIDX);
        }
        return 0;
    }
    if n != anum - tnum {
        return spf_fail(SE_TempoAncestryLengthMismatch, SI_NONE, SPF_NOIDX);
    }
    let pnum = tnum;
    sp_copy(sp_hash, thash, 32);
    let k = 0;
    while k < n fuel 1099511627776 {
        let a = load64(spi_ancestry + 16 * k);
        let l = load64(spi_ancestry + 16 * k + 8);
        if sh_decode(a, l, sp_anc) != 0 {
            return spf_fail(SE_TempoAncestryHeaderDecoding, SI_NONE, SPF_NOIDX);
        }
        if pnum == SP_U64_MAX {
            return spf_fail(SE_TempoAncestryBlockNumberOverflow, SI_NONE, SPF_NOIDX);
        }
        if load64(sp_anc + SH_NUMBER) != pnum + 1 {
            return spf_fail(SE_TempoAncestryHeaderNumberMismatch, SI_NONE, SPF_NOIDX);
        }
        if sp_eq(sp_anc + SH_PARENT_HASH, sp_hash, 32) == 0 {
            return spf_fail(SE_TempoAncestryParentHashMismatch, SI_NONE, SPF_NOIDX);
        }
        pnum = pnum + 1;
        keccak256(a, l, sp_hash);
        k = k + 1;
    }
    if sp_eq(sp_hash, spi_anchor_hash, 32) == 0 {
        return spf_fail(SE_TempoAnchorHashMismatch, SI_NONE, SPF_NOIDX);
    }
    return 0;
}

// ---- prove_zone_batch ----

fn sp_prove(in_addr: u64, in_len: u64) -> u64 {
    if spi_parse(in_addr, in_len) != 0 {
        return spf_fail(SE_MalformedInput, SI_NONE, SPF_NOIDX);
    }
    if scfg_parse(spi_cfg, spi_cfg_len) != 0 {
        return spf_fail(SE_MalformedInput, SI_NONE, SPF_NOIDX);
    }
    if sp_check_abi_lists() != 0 {
        return spf_fail(SE_MalformedInput, SI_NONE, SPF_NOIDX);
    }
    let nb = spi_nblocks;
    if nb == 0 {
        return spf_fail(SE_EmptyZoneBatch, SI_NONE, SPF_NOIDX);
    }
    if sp_zone_chain_id(spi_parent_chain_id, spi_zone_id) != 0 {
        return 1;
    }
    if scfg_chain_id != sp_chain_id {
        return spf_fail(SE_ChainIdMismatch, SI_NONE, SPF_NOIDX);
    }

    // The zone database over the parent state root.
    let parent = spi_parent_rec;
    let c = zdb_init(parent + SH_STATE_ROOT, spi_zone_nodes, spi_zone_nnodes, spi_zone_codes, spi_zone_ncodes);
    if c != 0 {
        return sp_dbfail(c, SPF_NOIDX);
    }
    zevm_batch_begin();
    if sp_read(SP_ZONE_INBOX, SP_SLOT_PROCESSED_DEPOSIT_QUEUE_HASH) != 0 {
        return 1;
    }
    sp_copy(sp_prev_processed_hash, sp_val, 32);
    if sp_read(SP_ZONE_INBOX, SP_SLOT_PROCESSED_DEPOSIT_NUMBER) != 0 {
        return 1;
    }
    sp_prev_number = sp_be_low64(sp_val);
    if sp_read(SP_ZONE_INBOX, SP_SLOT_PROCESSED_ENABLED_TOKEN_COUNT) != 0 {
        return 1;
    }
    sp_prev_tokens = sp_be_low64(sp_val);

    // The Tempo witness must sit at the checkpoint the zone's TempoState holds.
    c = twd_init(spi_tempo_hdr, spi_tempo_hdr_len, spi_tempo_nodes, spi_tempo_nnodes);
    if c != 0 {
        return sp_dbfail(c, SPF_NOIDX);
    }
    if sp_read(SP_TEMPO_STATE, SP_SLOT_TEMPO_BLOCK_HASH) != 0 {
        return 1;
    }
    sp_copy(sp_tempo_hash, sp_val, 32);
    if sp_read(SP_TEMPO_STATE, SP_SLOT_TEMPO_BLOCK_NUMBER) != 0 {
        return 1;
    }
    if sp_be_low64(sp_val) != twd_number || sp_eq(sp_tempo_hash, twd_hash, 32) == 0 {
        return spf_fail(SE_InitialTempoCheckpointMismatch, SI_NONE, SPF_NOIDX);
    }

    // ZonePortal's pre-genesis sentinel: the first batch's parent is zero.
    if sp_blk(0, SPI_B_NUMBER) == 1 {
        sp_zero(sp_out_parent_hash, 32);
    } else {
        sh_hash(parent, sp_out_parent_hash);
    }

    let prev = parent;
    let next = sp_hdr_a;
    let i = 0;
    while i < nb fuel 1099511627776 {
        sh_hash(prev, sp_hash);
        if sp_eq(sp_blk(i, SPI_B_PARENT_HASH), sp_hash, 32) == 0 {
            return spf_fail(SE_BlockParentHashMismatch, SI_NONE, i);
        }
        let pn = load64(prev + SH_NUMBER);
        if pn == SP_U64_MAX {
            return spf_fail(SE_BlockNumberOverflow, SI_NONE, SPF_NOIDX);
        }
        if sp_blk(i, SPI_B_NUMBER) != pn + 1 {
            return spf_fail(SE_BlockNumberMismatch, SI_NONE, SPF_NOIDX);
        }
        if sp_check_timestamp(i, prev) != 0 {
            return 1;
        }
        if sp_check_system_inputs(i) != 0 {
            return 1;
        }
        if sp_check_shape(i, i + 1 == nb) != 0 {
            return 1;
        }
        // The last imported Tempo header roots this block's L1 reads.
        let hdrs = sp_blk(i, SPI_B_HEADERS);
        let last = sp_blk(i, SPI_B_NHEADERS) - 1;
        c = twd_import(load64(hdrs + 16 * last), load64(hdrs + 16 * last + 8));
        if c != 0 {
            return sp_dbfail(c, SPF_NOIDX);
        }
        if zevm_execute_block(i, prev) != 0 {
            if twd_missing != 0 {
                spf_err_clear();
                return spf_fail(SE_MissingTempoStorage, SI_NONE, SPF_NOIDX);
            }
            if spf_failed() == 0 {
                return spf_fail(SE_BlockPostExecution, SI_NONE, i);
            }
            return 1;
        }
        c = zst_state_root(sp_root);
        if c != 0 {
            if spf_failed() == 0 {
                return sp_dbfail(c, SPF_NOIDX);
            }
            return 1;
        }
        if sa_assemble(i, prev, sp_root, next) != 0 {
            return spf_fail(SE_BlockAssembly, SI_NONE, i);
        }
        prev = next;
        if next == sp_hdr_a {
            next = sp_hdr_b;
        } else {
            next = sp_hdr_a;
        }
        i = i + 1;
    }

    // Final reads over the execution overlay.
    if sp_read(SP_ZONE_INBOX, SP_SLOT_PROCESSED_DEPOSIT_QUEUE_HASH) != 0 {
        return 1;
    }
    sp_copy(sp_next_processed_hash, sp_val, 32);
    if sp_read(SP_ZONE_INBOX, SP_SLOT_PROCESSED_DEPOSIT_NUMBER) != 0 {
        return 1;
    }
    sp_next_number = sp_be_low64(sp_val);
    if sp_read(SP_ZONE_INBOX, SP_SLOT_PROCESSED_ENABLED_TOKEN_COUNT) != 0 {
        return 1;
    }
    sp_next_tokens = sp_be_low64(sp_val);
    let any_fin = 0;
    i = 0;
    while i < nb fuel 1099511627776 {
        if sp_blk(i, SPI_B_HAS_FINALIZE) != 0 {
            any_fin = 1;
        }
        i = i + 1;
    }
    if any_fin == 1 {
        if sp_read(SP_ZONE_OUTBOX, SP_SLOT_WITHDRAWAL_QUEUE_HASH) != 0 {
            return 1;
        }
        sp_copy(sp_wq_hash, sp_val, 32);
        if sp_read(SP_ZONE_OUTBOX, SP_SLOT_WITHDRAWAL_BATCH_INDEX) != 0 {
            return 1;
        }
        sp_wbi = sp_be_low64(sp_val);
    } else {
        sp_zero(sp_wq_hash, 32);
        sp_wbi = spi_expected_wbi;
    }
    if sp_read(SP_TEMPO_STATE, SP_SLOT_TEMPO_BLOCK_HASH) != 0 {
        return 1;
    }
    sp_copy(sp_tempo_hash, sp_val, 32);
    if sp_read(SP_TEMPO_STATE, SP_SLOT_TEMPO_BLOCK_NUMBER) != 0 {
        return 1;
    }
    let ftn = sp_be_low64(sp_val);
    if ftn != spi_tempo_block_number {
        return spf_fail(SE_FinalTempoBlockNumberMismatch, SI_NONE, SPF_NOIDX);
    }
    if sp_check_anchor(ftn, sp_tempo_hash) != 0 {
        return 1;
    }
    if sp_wbi != spi_expected_wbi {
        return spf_fail(SE_WithdrawalBatchIndexMismatch, SI_NONE, SPF_NOIDX);
    }
    sp_next_height = load64(prev + SH_NUMBER);
    sh_hash(prev, sp_next_block_hash);
    return 0;
}

var sp_next_height: u64;

// ok <next_zone_height> <prevBlockHash> <nextBlockHash> <prevProcessedHash> <nextProcessedHash>
//    <prevDepositNumber> <nextDepositNumber> <prevProcessedTokenCount> <nextProcessedTokenCount>
//    <withdrawal_queue_hash> <withdrawal_batch_index>
fn sp_line_ok() -> u64 {
    so_byte('o');
    so_byte('k');
    so_byte(' ');
    so_dec(sp_next_height);
    so_byte(' ');
    so_hash(sp_out_parent_hash);
    so_byte(' ');
    so_hash(sp_next_block_hash);
    so_byte(' ');
    so_hash(sp_prev_processed_hash);
    so_byte(' ');
    so_hash(sp_next_processed_hash);
    so_byte(' ');
    so_dec(sp_prev_number);
    so_byte(' ');
    so_dec(sp_next_number);
    so_byte(' ');
    so_dec(sp_prev_tokens);
    so_byte(' ');
    so_dec(sp_next_tokens);
    so_byte(' ');
    so_hash(sp_wq_hash);
    so_byte(' ');
    so_dec(sp_wbi);
    so_byte('\n');
    return 0;
}

fn spf_run(in_addr: u64, in_len: u64, out_addr: u64, out_cap: u64) -> u64 {
    spf_err_clear();
    so_begin(out_addr, out_cap);
    sp_init();
    // Only a failing return is an error: an error a lane recorded on a path the Rust
    // recovers from (and then returned success) does not decide the result.
    let r = sp_prove(in_addr, in_len);
    if r != 0 {
        if spf_failed() == 0 {
            spf_fail(SE_Internal, SI_NONE, SPF_NOIDX);
        }
        so_line_err();
    } else {
        sp_line_ok();
    }
    return so_end();
}

// ---- the SPFW config (docs/ARCHITECTURE.md, SPFW v1) ----
// scfg_parse(addr, len) -> 0 / 1 (MalformedInput): every tag exactly once, ascending, with
// its exact length; nothing else. Then:
//   scfg_chain_id, scfg_zone_id, scfg_portal (b20 addr), scfg_epoch_length,
//   scfg_deposit_contract (b20 addr)
//   scfg_eth_at_ts(fork, t), scfg_eth_at_block(fork, n)   (EthereumHardfork index, SCFG_*)
//   scfg_tempo_at_ts(i, t), scfg_tempo_hardfork_at(t)     (TempoHardfork index 0 Genesis .. 18 T14)
//   scfg_blob_params(t) -> record (SCFG_BP_* byte offsets) or 0 for None
const SCFG_NETH = 26;
const SCFG_NTEMPO = 19;
const SCFG_LONDON = 11;
const SCFG_PARIS = 14;
const SCFG_SHANGHAI = 15;
const SCFG_CANCUN = 16;
const SCFG_PRAGUE = 17;
const SCFG_OSAKA = 18;
const SCFG_AMSTERDAM = 24;
// A blob params record as encoded (64 bytes): target, max, update_fraction lo/hi,
// min_blob_fee lo/hi, max_blobs_per_tx, blob_base_cost.
const SCFG_BP_TARGET = 0;
const SCFG_BP_MAX = 8;
const SCFG_BP_FRACTION = 16;
const SCFG_BP_FRACTION_HI = 24;
const SCFG_BP_MIN_FEE = 32;
const SCFG_BP_MIN_FEE_HI = 40;
const SCFG_BP_MAX_PER_TX = 48;
const SCFG_BP_BASE_COST = 56;

var scfg_chain_id: u64;
var scfg_zone_id: u64;
var scfg_portal: u64;
var scfg_epoch_length: u64;
var scfg_deposit_contract: u64;
// Fork conditions: kind (0 Never, 1 Block, 2 Timestamp, 3 TTD) and its block / timestamp /
// activation block number.
var scfg_eth_kind: [u64; 26];
var scfg_eth_val: [u64; 26];
var scfg_tempo_kind: [u64; 19];
var scfg_tempo_val: [u64; 19];
var scfg_bp_cancun: u64;
var scfg_bp_prague: u64;
var scfg_bp_osaka: u64;
var scfg_nsched: u64;
var scfg_sched: u64;     // nsched entries of (timestamp u64, blob params 64 bytes) = 72 bytes each

var scfg_p: u64;
var scfg_end: u64;
var scfg_vlen: u64;
var scfg_val: u64;

// The next (tag, value): requires tag == want; value at scfg_val, length scfg_vlen.
fn scfg_next(want: u64) -> u64 {
    if scfg_end - scfg_p < 16 {
        return 1;
    }
    let tag = load64(scfg_p);
    let n = load64(scfg_p + 8);
    if tag != want || n > scfg_end - scfg_p - 16 {
        return 1;
    }
    scfg_val = scfg_p + 16;
    scfg_vlen = n;
    scfg_p = scfg_p + 16 + n;
    return 0;
}

fn scfg_u64(want: u64) -> u64 {
    if scfg_next(want) != 0 || scfg_vlen != 8 {
        return 1;
    }
    return 0;
}

// A fork condition value; kind / value written to the two arrays at index i.
fn scfg_fork(want: u64, eth: u64, i: u64) -> u64 {
    if scfg_next(want) != 0 || scfg_vlen < 8 {
        return 1;
    }
    let kind = load64(scfg_val);
    let v = 0;
    if kind == 0 {
        if scfg_vlen != 8 {
            return 1;
        }
    } else if kind == 1 || kind == 2 {
        if scfg_vlen != 16 {
            return 1;
        }
        v = load64(scfg_val + 8);
    } else if kind == 3 {
        if scfg_vlen != 64 || load64(scfg_val + 16) > 1 {
            return 1;
        }
        v = load64(scfg_val + 8);
    } else {
        return 1;
    }
    if eth == 1 {
        scfg_eth_kind[i] = kind;
        scfg_eth_val[i] = v;
    } else {
        scfg_tempo_kind[i] = kind;
        scfg_tempo_val[i] = v;
    }
    return 0;
}

fn scfg_blob(want: u64) -> u64 {
    if scfg_next(want) != 0 || scfg_vlen != 64 {
        return 0;
    }
    return scfg_val;
}

fn scfg_parse(addr: u64, len: u64) -> u64 {
    scfg_p = addr;
    scfg_end = addr + len;
    if scfg_u64(1) != 0 {
        return 1;
    }
    scfg_chain_id = load64(scfg_val);
    if scfg_u64(2) != 0 || load64(scfg_val) > 0xffffffff {
        return 1;
    }
    scfg_zone_id = load64(scfg_val);
    if scfg_next(3) != 0 || scfg_vlen != 20 {
        return 1;
    }
    scfg_portal = scfg_val;
    if scfg_u64(4) != 0 {
        return 1;
    }
    scfg_epoch_length = load64(scfg_val);
    if scfg_next(5) != 0 || scfg_vlen != 20 {
        return 1;
    }
    scfg_deposit_contract = scfg_val;
    let i = 0;
    while i < SCFG_NETH fuel SCFG_NETH {
        if scfg_fork(0x100 + i, 1, i) != 0 {
            return 1;
        }
        i = i + 1;
    }
    i = 0;
    while i < SCFG_NTEMPO fuel SCFG_NTEMPO {
        if scfg_fork(0x200 + i, 0, i) != 0 {
            return 1;
        }
        i = i + 1;
    }
    scfg_bp_cancun = scfg_blob(0x300);
    scfg_bp_prague = scfg_blob(0x301);
    scfg_bp_osaka = scfg_blob(0x302);
    if scfg_bp_cancun == 0 || scfg_bp_prague == 0 || scfg_bp_osaka == 0 {
        return 1;
    }
    if scfg_next(0x303) != 0 || scfg_vlen < 8 {
        return 1;
    }
    scfg_nsched = load64(scfg_val);
    if scfg_nsched > (scfg_vlen - 8) / 72 || scfg_vlen != 8 + 72 * scfg_nsched {
        return 1;
    }
    scfg_sched = scfg_val + 8;
    if scfg_p != scfg_end {
        return 1;
    }
    return 0;
}

fn scfg_active_ts(kind: u64, v: u64, t: u64) -> u64 {
    return kind == 2 && t >= v;
}

fn scfg_active_block(kind: u64, v: u64, n: u64) -> u64 {
    return (kind == 1 || kind == 3) && n >= v;
}

fn scfg_eth_at_ts(fork: u64, t: u64) -> u64 {
    return scfg_active_ts(scfg_eth_kind[fork], scfg_eth_val[fork], t);
}

fn scfg_eth_at_block(fork: u64, n: u64) -> u64 {
    return scfg_active_block(scfg_eth_kind[fork], scfg_eth_val[fork], n);
}

fn scfg_tempo_at_ts(i: u64, t: u64) -> u64 {
    return scfg_active_ts(scfg_tempo_kind[i], scfg_tempo_val[i], t);
}

// TempoChainSpec::tempo_hardfork_at: the latest fork active at t, else Genesis (0).
fn scfg_tempo_hardfork_at(t: u64) -> u64 {
    let i = SCFG_NTEMPO;
    while i > 1 fuel SCFG_NTEMPO {
        i = i - 1;
        if scfg_tempo_at_ts(i, t) == 1 {
            return i;
        }
    }
    return 0;
}

// reth ChainSpec::blob_params_at_timestamp: the last scheduled entry active at t, else
// Osaka / Prague / Cancun params by activation, else None (0).
fn scfg_blob_params(t: u64) -> u64 {
    let k = scfg_nsched;
    while k > 0 fuel 1048576 {
        k = k - 1;
        if t >= load64(scfg_sched + 72 * k) {
            return scfg_sched + 72 * k + 8;
        }
    }
    if scfg_eth_at_ts(SCFG_OSAKA, t) == 1 {
        return scfg_bp_osaka;
    }
    if scfg_eth_at_ts(SCFG_PRAGUE, t) == 1 {
        return scfg_bp_prague;
    }
    if scfg_eth_at_ts(SCFG_CANCUN, t) == 1 {
        return scfg_bp_cancun;
    }
    return 0;
}

// ---- the ABI lists of a Full Tempo import (docs/ARCHITECTURE.md, SPFW v1) ----
// deposits = abi.encode(QueuedDeposit[]), decryptions = abi.encode(DecryptionData[]),
// enabled_tokens = abi.encode(EnabledToken[]). Accepted only in their canonical encoding
// (what alloy's abi_encode writes for the decoded values, so the advanceTempo calldata built
// from these bytes equals the Rust re-encoding) with valid values (alloy type_check: enum in
// range, bool 0/1, uint8 < 256, address with 12 zero high bytes, strings valid UTF-8).
//   QueuedDeposit { DepositType depositType; bytes depositData; bool rejected; }
//   DecryptionData { bytes32 sharedSecret; uint8 sharedSecretYParity; (bytes32 s, bytes32 c) }
//   EnabledToken { address token; string name; string symbol; string currency; }

// 1 when the 32-byte word at a is below 2^(8 * keep) (the high bytes zero).
fn sp_word_fits(a: u64, keep: u64) -> u64 {
    let i = 0;
    while i < 32 - keep fuel 32 {
        if load8(a + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// core::str::from_utf8(bytes).is_ok()
fn sp_utf8_ok(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 1099511627776 {
        let b = load8(a + i);
        if b < 0x80 {
            i = i + 1;
            continue;
        }
        let w = 0;
        let lo = 0x80;
        let hi = 0xbf;
        if b >= 0xc2 && b <= 0xdf {
            w = 2;
        } else if b >= 0xe0 && b <= 0xef {
            w = 3;
            if b == 0xe0 {
                lo = 0xa0;
            }
            if b == 0xed {
                hi = 0x9f;
            }
        } else if b >= 0xf0 && b <= 0xf4 {
            w = 4;
            if b == 0xf0 {
                lo = 0x90;
            }
            if b == 0xf4 {
                hi = 0x8f;
            }
        } else {
            return 0;
        }
        if n - i < w {
            return 0;
        }
        let c = load8(a + i + 1);
        if c < lo || c > hi {
            return 0;
        }
        let j = 2;
        while j < w fuel 4 {
            c = load8(a + i + j);
            if c < 0x80 || c > 0xbf {
                return 0;
            }
            j = j + 1;
        }
        i = i + w;
    }
    return 1;
}

var sp_abi_size: u64;

// A canonical dynamic bytes / string at p (its length word), inside [p, end):
// sp_abi_size = 32 + padded length; utf8 = 1 for a string. 0 ok / 1 bad.
fn sp_abi_bytes(p: u64, end: u64, utf8: u64) -> u64 {
    if end - p < 32 || sp_word_fits(p, 8) == 0 {
        return 1;
    }
    let l = sp_be_low64(p);
    if l > end - p - 32 {
        return 1;
    }
    let padded = (l + 31) / 32 * 32;
    if padded > end - p - 32 {
        return 1;
    }
    let i = l;
    while i < padded fuel 32 {
        if load8(p + 32 + i) != 0 {
            return 1;
        }
        i = i + 1;
    }
    if utf8 == 1 && sp_utf8_ok(p + 32, l) == 0 {
        return 1;
    }
    sp_abi_size = 32 + padded;
    return 0;
}

// An offset word at a that must equal want.
fn sp_abi_off(a: u64, want: u64) -> u64 {
    return sp_be_eq64(a, want);
}

// kind 0 QueuedDeposit[], 1 DecryptionData[], 2 EnabledToken[]. 0 ok / 1 malformed.
fn sp_abi_check(addr: u64, len: u64, kind: u64) -> u64 {
    if len < 64 || sp_abi_off(addr, 32) == 0 || sp_word_fits(addr + 32, 8) == 0 {
        return 1;
    }
    let n = sp_be_low64(addr + 32);
    let end = addr + len;
    let base = addr + 64;
    if kind == 1 {
        if n > (len - 64) / 128 || len != 64 + 128 * n {
            return 1;
        }
        let k = 0;
        while k < n fuel 1099511627776 {
            if sp_word_fits(base + 128 * k + 32, 1) == 0 {
                return 1;
            }
            k = k + 1;
        }
        return 0;
    }
    if n > (len - 64) / 32 {
        return 1;
    }
    let cur = 32 * n;
    let k = 0;
    while k < n fuel 1099511627776 {
        if sp_abi_off(base + 32 * k, cur) == 0 {
            return 1;
        }
        let e = base + cur;
        if kind == 0 {
            if end - e < 96 || sp_word_fits(e, 1) == 0 || load8(e + 31) > 1 || sp_abi_off(e + 32, 96) == 0 || sp_word_fits(e + 64, 1) == 0 || load8(e + 95) > 1 {
                return 1;
            }
            if sp_abi_bytes(e + 96, end, 0) != 0 {
                return 1;
            }
            cur = cur + 96 + sp_abi_size;
        } else {
            if end - e < 128 || sp_word_fits(e, 20) == 0 {
                return 1;
            }
            let t = 128;
            let f = 0;
            while f < 3 fuel 3 {
                if sp_abi_off(e + 32 + 32 * f, t) == 0 || sp_abi_bytes(e + t, end, 1) != 0 {
                    return 1;
                }
                t = t + sp_abi_size;
                f = f + 1;
            }
            cur = cur + t;
        }
        k = k + 1;
    }
    if 64 + cur != len {
        return 1;
    }
    return 0;
}

// Every Full block's three lists; 0 ok / 1 malformed.
fn sp_check_abi_lists() -> u64 {
    let i = 0;
    while i < spi_nblocks fuel 1099511627776 {
        if sp_blk(i, SPI_B_KIND) == 0 {
            if sp_abi_check(sp_blk(i, SPI_B_DEPOSITS), sp_blk(i, SPI_B_DEPOSITS + 1), 0) != 0 {
                return 1;
            }
            if sp_abi_check(sp_blk(i, SPI_B_DECRYPTIONS), sp_blk(i, SPI_B_DECRYPTIONS + 1), 1) != 0 {
                return 1;
            }
            if sp_abi_check(sp_blk(i, SPI_B_ENABLED_TOKENS), sp_blk(i, SPI_B_ENABLED_TOKENS + 1), 2) != 0 {
                return 1;
            }
        }
        i = i + 1;
    }
    return 0;
}
@legacy;
