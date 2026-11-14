// spf drivers/spf_t_assemble_vec.tl: checks sa_assemble against TempoBlockAssembler.
// Input (stdin): vectors written by a throwaway Rust test over the zones crates
// (crates/spf/tests/zz_lane3_asm.rs, kept in docs as the generator): blob params, then per
// case timestamp, millis, parent header RLP, parent hash, beneficiary, n, n tx encodings,
// n receipts (type, success, cumulative gas, logs RLP), bloom (unused), gas used, expected header RLP.
// Config: Moderato-derived zone (London block 0, Shanghai..Osaka at time 0, Paris TTD).
// Owner: driver+assembly lane.

const SPI_B_NUMBER = 0;
const SPI_B_PARENT_HASH = 1;
const SPI_B_TIMESTAMP = 2;
const SPI_B_MILLIS = 3;
const SPI_B_BENEFICIARY = 4;
const SPI_B_KIND = 5;
const SPI_B_DEPOSITS = 6;
const SPI_B_DECRYPTIONS = 8;
const SPI_B_ENABLED_TOKENS = 10;
const SPI_B_NHEADERS = 12;
const SPI_B_HEADERS = 13;
const SPI_B_HAS_FINALIZE = 14;
const SPI_B_FINALIZE_COUNT = 15;
const SPI_B_NSENDERS = 16;
const SPI_B_SENDERS = 17;
const SPI_B_NTXS = 18;
const SPI_B_TXS = 19;
var spi_cfg: u64;
var spi_cfg_len: u64;
var spi_parent_chain_id: u64;
var spi_zone_id: u64;
var spi_tempo_block_number: u64;
var spi_anchor_block_number: u64;
var spi_anchor_hash: u64;
var spi_expected_wbi: u64;
var spi_parent_rec: u64;
var spi_nblocks: u64;
var spi_zone_nnodes: u64;
var spi_zone_nodes: u64;
var spi_zone_ncodes: u64;
var spi_zone_codes: u64;
var spi_tempo_hdr: u64;
var spi_tempo_hdr_len: u64;
var spi_tempo_nnodes: u64;
var spi_tempo_nodes: u64;
var spi_nancestry: u64;
var spi_ancestry: u64;
var tv_blk: u64;
fn spi_parse(a: u64, n: u64) -> u64 {
    return 1 + (a & 0) + (n & 0);
}
fn spi_blk(i: u64) -> u64 {
    return tv_blk + (i & 0);
}

var tv_n: u64;
var tv_tx: u64;      // pair table
var tv_rc: u64;      // pair table
var tv_gas: u64;
fn zevm_init() -> u64 {
    return 0;
}
fn zevm_batch_begin() -> u64 {
    return 0;
}
fn zevm_execute_block(i: u64, parent: u64) -> u64 {
    return 1 + (i & 0) + (parent & 0);
}
fn zst_storage(a: u64, s: u64, out: u64) -> u64 {
    return 1 + (a & 0) + (s & 0) + (out & 0);
}
fn zst_state_root(out: u64) -> u64 {
    return 1 + (out & 0);
}
fn zevm_ntx() -> u64 {
    return tv_n;
}
fn zevm_tx_addr(k: u64) -> u64 {
    return load64(tv_tx + 16 * k);
}
fn zevm_tx_len(k: u64) -> u64 {
    return load64(tv_tx + 16 * k + 8);
}
// receipt k: type, success, cumulative gas, logs addr, logs len (5 words)
fn zevm_rcpt_type(k: u64) -> u64 {
    return load64(tv_rc + 40 * k);
}
fn zevm_rcpt_success(k: u64) -> u64 {
    return load64(tv_rc + 40 * k + 8);
}
fn zevm_rcpt_cumgas(k: u64) -> u64 {
    return load64(tv_rc + 40 * k + 16);
}
fn zevm_rcpt_logs_addr(k: u64) -> u64 {
    return load64(tv_rc + 40 * k + 24);
}
fn zevm_rcpt_logs_len(k: u64) -> u64 {
    return load64(tv_rc + 40 * k + 32);
}
fn zevm_gas_used() -> u64 {
    return tv_gas;
}
fn zevm_blob_gas_used() -> u64 {
    return 0;
}
fn zevm_nreq() -> u64 {
    return 0;
}
fn zevm_req_addr(k: u64) -> u64 {
    return k & 0;
}
fn zevm_req_len(k: u64) -> u64 {
    return k & 0;
}

var tv_p: u64;
fn tv_u64() -> u64 {
    let v = load64(tv_p);
    tv_p = tv_p + 8;
    return v;
}
// bytes: returns the address, length in tv_len
var tv_len: u64;
fn tv_bytes() -> u64 {
    tv_len = tv_u64();
    let a = tv_p;
    tv_p = tv_p + tv_len;
    return a;
}

fn main() -> u64 {
    read_all();
    let a = arena_alloc(len + 8);
    let i = 0;
    while i < len fuel MAX_SRC {
        store8(a + i, src[i]);
        i = i + 1;
    }
    tv_p = a;
    sa_init();
    // config: London at block 0, Paris TTD (activation 0), Shanghai .. Osaka at time 0
    scfg_eth_kind[SCFG_LONDON] = 1;
    scfg_eth_kind[SCFG_PARIS] = 3;
    scfg_eth_kind[SCFG_SHANGHAI] = 2;
    scfg_eth_kind[SCFG_CANCUN] = 2;
    scfg_eth_kind[SCFG_PRAGUE] = 2;
    scfg_eth_kind[SCFG_OSAKA] = 2;
    let bp = arena_alloc(64);
    store64(bp + SCFG_BP_TARGET, tv_u64());
    store64(bp + SCFG_BP_MAX, tv_u64());
    store64(bp + SCFG_BP_FRACTION, tv_u64());
    store64(bp + SCFG_BP_MIN_FEE, tv_u64());
    store64(bp + SCFG_BP_MAX_PER_TX, tv_u64());
    store64(bp + SCFG_BP_BASE_COST, tv_u64());
    scfg_bp_osaka = bp;
    scfg_bp_prague = bp;
    scfg_bp_cancun = bp;
    tv_blk = arena_alloc(8 * 20);
    let parent = sh_new();
    let outh = sh_new();
    let enc = arena_alloc(65536);
    let root = arena_alloc(32);
    store8(root + 31, 0xaa);
    tv_tx = arena_alloc(16 * 1024);
    tv_rc = arena_alloc(40 * 1024);
    let nc = tv_u64();
    let bad = 0;
    let c = 0;
    while c < nc fuel 64 {
        store64(tv_blk + 8 * SPI_B_TIMESTAMP, tv_u64());
        store64(tv_blk + 8 * SPI_B_MILLIS, tv_u64());
        let pa = tv_bytes();
        if sh_decode(pa, tv_len, parent) != 0 {
            put('D');
        }
        store64(tv_blk + 8 * SPI_B_PARENT_HASH, tv_p);
        tv_p = tv_p + 32;
        store64(tv_blk + 8 * SPI_B_BENEFICIARY, tv_p);
        tv_p = tv_p + 20;
        tv_n = tv_u64();
        let k = 0;
        while k < tv_n fuel 1024 {
            store64(tv_tx + 16 * k, tv_bytes());
            store64(tv_tx + 16 * k + 8, tv_len);
            k = k + 1;
        }
        k = 0;
        while k < tv_n fuel 1024 {
            store64(tv_rc + 40 * k, tv_u64());
            store64(tv_rc + 40 * k + 8, tv_u64());
            store64(tv_rc + 40 * k + 16, tv_u64());
            store64(tv_rc + 40 * k + 24, tv_bytes());
            store64(tv_rc + 40 * k + 32, tv_len);
            k = k + 1;
        }
        tv_p = tv_p + 256;
        tv_gas = tv_u64();
        let ea = tv_bytes();
        let el = tv_len;
        sa_assemble(0, parent, root, outh);
        let n = sh_encode(outh, enc);
        put_num(c);
        if n == el && sp_eq(enc, ea, n) == 1 {
            put(' '); put('o'); put('k'); put('\n');
        } else {
            put(' '); put('F'); put('A'); put('I'); put('L'); put(' ');
            put_num(n);
            put(' ');
            put_num(el);
            put('\n');
            let j = 0;
            while j < n && j < el fuel 65536 {
                if load8(enc + j) != load8(ea + j) {
                    put('@'); put_num(j); put(' ');
                    put_num(load8(enc + j)); put(' '); put_num(load8(ea + j)); put('\n');
                    j = n;
                }
                j = j + 1;
            }
            bad = bad + 1;
        }
        c = c + 1;
    }
    flush();
    return bad;
}
@legacy;
