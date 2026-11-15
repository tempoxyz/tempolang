// tl-exec blocktest.tl: Ethereum execution-spec-tests blockchain tests
// through a block importer. bt_main() reads one fixture file from stdin and,
// for every test whose network tl-exec runs (Cancun, Prague, Osaka, the BPO
// forks and the transitions between them), loads pre, decodes genesisRLP
// and imports each block's RLP:
//   decode   the block (header, transactions, no ommers, withdrawals), each
//            transaction (legacy and EIP-2718 types 1..4) with its sender
//            recovered from the signature
//   header   against the parent: parent hash, number, timestamp, gas limit
//            bounds, base fee (EIP-1559), excess blob gas (EIP-4844, EIP-7918
//            from Osaka, the fork's blob schedule from the fixture), extra
//            data, difficulty, nonce, ommers hash, field count per fork, the
//            block RLP size limit (EIP-7934, Osaka)
//   execute  the EIP-4788 beacon root and EIP-2935 history system calls, the
//            transactions (tx.tl) with block gas and blob gas limits, the
//            withdrawals (EIP-4895), the requests (EIP-6110 deposits from
//            logs, EIP-7002 and EIP-7251 system calls, EIP-7685 hash)
//   check    gas used, blob gas used, transactions root, receipts root, logs
//            bloom, withdrawals root, state root, requests hash
// A block marked expectException must be rejected (the state goes back to
// the last valid block by replaying from genesis); every other block must
// be accepted. Then lastblockhash and postState (or postStateHash) must
// match. Output, one line per test:
//   PASS <network> <name>
//   FAIL <network> <name> block <i> <reason>  (or a post state difference)
//   SKIP <network> <name> <reason>
// then "TOTAL <pass> <fail> <skip>". argv[1] = count only counts the tests
// tl-exec runs ("COUNT <n>"); argv[1] = mutants adds the mutants below;
// argv[1] = why also prints, for each block
// rejected as expected, "REJECT <network> <name> block <i> <reason> | <the
// fixture's expectException>". Prefix bt_.

var bt_pool: [u8; 256] = "network|genesisRLP|blocks|rlp|postState|postStateHash|lastblockhash|config|chainid|blobSchedule|target|max|baseFeeUpdateFraction|BPO1|BPO2|BPO3|BPO4|";
const BK_NETWORK = 45;      // after statetest.tl's 45 names
const BK_GENESIS = 46;
const BK_BLOCKS = 47;
const BK_RLP = 48;
const BK_POST = 49;
const BK_POSTHASH = 50;
const BK_LAST = 51;
const BK_CONFIG = 52;
const BK_CHAINID = 53;
const BK_SCHED = 54;
const BK_TARGET = 55;
const BK_MAX = 56;
const BK_FRAC = 57;
const BK_BPO1 = 58;

// Fork ids: tl-exec's forks, then the BPO forks (Osaka rules, own blob schedule).
const BF_CANCUN = 0;
const BF_PRAGUE = 1;
const BF_OSAKA = 2;
const BF_N = 7;
const BF_NONE = 99;

var bt_fnames: [u8; 64] = "Cancun|Prague|Osaka|BPO1|BPO2|BPO3|BPO4|";

// Header record (H_SIZE bytes): hashes and fixed fields big-endian, words
// (difficulty, base fee) as word.tl words, the rest u64.
const H_PARENT = 0;
const H_OMMERS = 32;
const H_COINBASE = 64;      // 20 bytes
const H_STATE = 96;
const H_TXROOT = 128;
const H_RCPT = 160;
const H_BLOOM = 192;        // 256 bytes
const H_DIFF = 448;         // word
const H_NUMBER = 480;
const H_GASLIMIT = 488;
const H_GASUSED = 496;
const H_TIME = 504;
const H_EXTRA = 512;        // address
const H_EXTRALEN = 520;
const H_MIX = 528;
const H_NONCE = 560;        // 8 bytes
const H_BASEFEE = 568;      // word
const H_WROOT = 600;
const H_BLOBUSED = 632;
const H_EXCESS = 640;
const H_BEACON = 648;
const H_REQ = 680;
const H_NF = 712;
const H_HASH = 720;
const H_RAW = 752;
const H_RAWLEN = 760;
const H_SIZE = 768;

// Rejection reasons (bt_msgs).
const BE_RLP = 0;
const BE_HFIELDS = 1;
const BE_PARENT = 2;
const BE_NUMBER = 3;
const BE_TIME = 4;
const BE_GASLIMIT = 5;
const BE_GASOVER = 6;
const BE_EXTRA = 7;
const BE_DIFF = 8;
const BE_NONCE = 9;
const BE_OMMERS = 10;
const BE_BASEFEE = 11;
const BE_EXCESS = 12;
const BE_SIZE = 13;
const BE_TXDEC = 14;
const BE_TXSIG = 15;
const BE_TXCHAIN = 16;
const BE_TXGAS = 17;
const BE_BLOBMAX = 18;
const BE_TXERR = 19;
const BE_WD = 20;
const BE_SYSCALL = 21;
const BE_DEPOSIT = 22;
const BE_GASUSED = 23;
const BE_BLOBUSED = 24;
const BE_TXROOT = 25;
const BE_RCPT = 26;
const BE_BLOOM = 27;
const BE_WROOT = 28;
const BE_STATE = 29;
const BE_REQ = 30;
const BE_ACCEPTED = 31;
const BE_LAST = 32;
const BE_POSTHASH = 33;
const BE_GENESIS = 34;
const BE_NETWORK = 35;
const BE_UNSUPPORTED = 36;
const BE_TXTYPE = 37;
var bt_msgs: [u8; 640] = "rlp|header fields|parent hash|number|timestamp|gas limit|gas used above limit|extra data|difficulty|nonce|ommers|base fee|excess blob gas|block rlp size|tx decode|tx signature|tx chain id|tx gas above block remaining|blob gas above block max|tx invalid txerr=|withdrawal|system call|deposit layout|gas used|blob gas used|transactions root|receipts root|logs bloom|withdrawals root|state root|requests hash|invalid block accepted|last block hash|post state hash|genesis|unsupported network|evm unsupported|tx type|";

const BT_MAXTX = 262144;
const BT_MAXBLK = 65536;
const BT_GAS_PER_BLOB = 131072;
const BT_SYS_GAS = 30000000;
const BT_MAX_RLP_BLOCK = 8388608;   // EIP-7934: 10 MiB minus a 2 MiB margin

var bt_pass: u64;
var bt_fail: u64;
var bt_skip: u64;
var bt_chainid: u64;
var bt_fa: u64;             // fork before the transition (or the only one)
var bt_fb: u64;             // fork from timestamp 15000 on
var bt_target: [u64; 8];    // blob schedule per fork id
var bt_bmax: [u64; 8];
var bt_frac: [u64; 8];
@range(140737488355328) var bt_head: u64;           // header records
@range(140737488355328) var bt_cur: u64;
var bt_gen: u64;            // genesis header
@range(140737488355328) var bt_ring: u64;           // 256 block hashes by number % 256 (evm.tl ev_bh)
var bt_err: u64;            // last rejection reason
var bt_errn: u64;           // its number (txerr)
@range(140737488355328) var bt_w: u64;              // scratch words bt_w + 32k, k < 32
@range(140737488355328) var bt_b: u64;              // 4096 scratch bytes
var bt_sbuf: u64;           // signing payloads, request hashing (mmap'd)
var bt_rbuf: u64;           // receipts (mmap'd)
var bt_rtop: u64;
var bt_roff: u64;           // per tx: receipt offset, length; raw tx address, length
var bt_rlen: u64;
var bt_toff: u64;
var bt_tlen: u64;
var bt_ntx: u64;
@range(140737488355328) var bt_bloom: u64;          // block bloom, 256 bytes
@range(140737488355328) var bt_tbloom: u64;         // tx bloom, 256 bytes
var bt_dep: u64;            // EIP-6110 deposit requests (mmap'd)
var bt_deplen: u64;
var bt_q1: u64;             // EIP-7002 output
var bt_q1len: u64;
var bt_q2: u64;             // EIP-7251 output
var bt_q2len: u64;
var bt_acc: u64;            // accepted blocks: rlp address, length
var bt_accl: u64;
@capacity(BT_MAXBLK, drop) var bt_nacc: u64;
var bt_dirty: u64;          // the state holds a rejected block's partial writes
var bt_test: u64;           // the test object
var bt_fo: [u64; 32];       // field item starts of the list being decoded
var bt_fe: [u64; 32];       // and ends
var bt_nf: u64;
var bt_txs: u64;            // the block's transaction list payload
var bt_txe: u64;
var bt_wds: u64;            // withdrawals list payload
var bt_wde: u64;
var bt_txty: u64;
var bt_nblobs: u64;
@range(140737488355328) var bt_depaddr: u64;        // 20 bytes
@range(140737488355328) var bt_depsig: u64;         // 32 bytes
var bt_why: u64;            // argv[1] = why

fn bt_names_init() -> u64 {
    if j_nk != BK_NETWORK {
        exit(90);
    }
    let i = 0;
    let s = 0;
    while i < 256 fuel 300 {
        let c = bt_pool[i];
        if c == 0 {
            break;
        }
        if c == '|' {
            let n = i - s;
            let b = arena_alloc(n + 8);
            let k = 0;
            while k < n fuel 64 {
                store8(b + k, bt_pool[s + k]);
                k = k + 1;
            }
            j_name_add(b, n);
            s = i + 1;
        }
        i = i + 1;
    }
    return 0;
}

@total fn bt_msg(k: u64) -> u64 {
    let i = 0;
    let n = 0;
    while i < 640 fuel 700 {
        let c = bt_msgs[i];
        if c == 0 {
            break;
        }
        if c == '|' {
            n = wadd(n, 1);
        } else if n == k {
            put(c);
        }
        i = i + 1;
    }
    return 0;
}

@total @pre(k < 32) fn bt_tw(k: u64) -> u64 {
    return bt_w + 32 * k;
}

@total fn bt_zero(d: u64, n: u64) -> u64 {
    if n > 1099511627776 { rt_fatal(99); return 0; }
    let nw = n / 8;
    let k = 0;
    while k < nw fuel 137438953472 {
        st_st64(d, nw, k, 0);
        k = k + 1;
    }
    let i = nw * 8;
    while i < n fuel 1099511627776 {
        st_st8(d, n, i, 0);
        i = i + 1;
    }
    return 0;
}

@total fn bt_eq(a: u64, b: u64, n: u64) -> u64 {
    if n > 1099511627776 { rt_fatal(99); return 0; }
    let i = 0;
    while i < n fuel 1099511627776 {
        if st_ld8(a, n, i) != st_ld8(b, n, i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@total fn bt_is_zero(a: u64, n: u64) -> u64 {
    if n > 1099511627776 { rt_fatal(99); return 0; }
    let i = 0;
    while i < n fuel 1099511627776 {
        if st_ld8(a, n, i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Address word from its three big-endian chunks (4, 8 and 8 bytes).
@total fn bt_addr_set(w: u64, hi: u64, mid: u64, lo: u64) -> u64 {
    w_store4(w, lo, mid, hi, 0);
    return w;
}

// ---- network and fork ids ----

// Fork id of the name p[0..n], or BF_NONE.
@total fn bt_fork_named(p: u64, n: u64) -> u64 {
    if n >= 64 { return BF_NONE; }
    let i = 0;
    let s = 0;
    let id = 0;
    while i < 64 fuel 70 {
        let c = bt_fnames[i];
        if c == 0 {
            break;
        }
        if c == '|' {
            if i >= s && i - s == n {
                let k = 0;
                let ok = 1;
                while k < n fuel 64 {
                    if s >= 64 { rt_fatal(99); return 0; }
                    let j = s + k;
                    if j >= 64 { rt_fatal(99); return 0; }
                    if bt_fnames[j] != st_ld8(p, n, k) {
                        ok = 0;
                        break;
                    }
                    k = k + 1;
                }
                if ok == 1 {
                    return id;
                }
            }
            if id >= 64 { rt_fatal(99); return 0; }
            id = id + 1;
            s = i + 1;
        }
        i = i + 1;
    }
    return BF_NONE;
}

// Sets bt_fa / bt_fb from the network string node; 0 when unsupported.
fn bt_network(n: u64) -> u64 {
    let p = j_in + j_start(n);
    let l = j_len(n);
    let f = bt_fork_named(p, l);
    if f != BF_NONE {
        bt_fa = f;
        bt_fb = f;
        return 1;
    }
    // <A>To<B>AtTime15k
    if l < 13 {
        return 0;
    }
    let sfx = p + l - 9;
    if load8(sfx) != 'A' || load8(sfx + 1) != 't' || load8(sfx + 2) != 'T' || load8(sfx + 6) != '1' || load8(sfx + 7) != '5' || load8(sfx + 8) != 'k' {
        return 0;
    }
    let i = 1;
    while i + 2 < l - 9 fuel 64 {
        if load8(p + i) == 'T' && load8(p + i + 1) == 'o' {
            let a = bt_fork_named(p, i);
            let b = bt_fork_named(p + i + 2, l - 9 - i - 2);
            if a != BF_NONE && b != BF_NONE {
                bt_fa = a;
                bt_fb = b;
                return 1;
            }
        }
        i = i + 1;
    }
    return 0;
}

@total fn bt_fork_at(ts: u64) -> u64 {
    if ts >= 15000 {
        return bt_fb;
    }
    return bt_fa;
}

@total fn bt_exec_fork(f: u64) -> u64 {
    if f > BF_OSAKA {
        return FORK_OSAKA;
    }
    return f;
}

fn bt_sched_one(s: u64, f: u64, key: u64) -> u64 {
    let e = j_get(s, key);
    if e == 0 {
        return 0;
    }
    let t = j_get(e, BK_TARGET);
    if t != 0 {
        bt_target[f] = j_hex_u64(t);
    }
    let m = j_get(e, BK_MAX);
    if m != 0 {
        bt_bmax[f] = j_hex_u64(m);
    }
    let fr = j_get(e, BK_FRAC);
    if fr != 0 {
        bt_frac[f] = j_hex_u64(fr);
    }
    return 0;
}

fn bt_config(test: u64) -> u64 {
    bt_target[0] = 3;
    bt_bmax[0] = 6;
    bt_frac[0] = 3338477;
    let f = 1;
    while f < BF_N fuel 8 {
        bt_target[f] = 6;
        bt_bmax[f] = 9;
        bt_frac[f] = 5007716;
        f = f + 1;
    }
    bt_chainid = 1;
    let c = j_get(test, BK_CONFIG);
    if c == 0 {
        return 0;
    }
    let ci = j_get(c, BK_CHAINID);
    if ci != 0 {
        bt_chainid = j_hex_u64(ci);
    }
    let s = j_get(c, BK_SCHED);
    if s == 0 {
        return 0;
    }
    bt_sched_one(s, BF_CANCUN, K_CANCUN);
    bt_sched_one(s, BF_PRAGUE, K_PRAGUE);
    bt_sched_one(s, BF_OSAKA, K_OSAKA);
    f = 3;
    while f < BF_N fuel 8 {
        bt_sched_one(s, f, BK_BPO1 + f - 3);
        f = f + 1;
    }
    return 0;
}

// ---- header ----

// Offset of 32-byte hash field i, or 0 when field i is not one.
@total fn bt_hash_off(i: u64) -> u64 {
    if i == 0 { return H_PARENT + 1; }
    if i == 1 { return H_OMMERS + 1; }
    if i == 3 { return H_STATE + 1; }
    if i == 4 { return H_TXROOT + 1; }
    if i == 5 { return H_RCPT + 1; }
    if i == 13 { return H_MIX + 1; }
    if i == 16 { return H_WROOT + 1; }
    if i == 19 { return H_BEACON + 1; }
    if i == 20 { return H_REQ + 1; }
    return 0;
}

// Decodes header field i at p into record h; rd_end is its end.
fn bt_hfield(h: u64, i: u64, p: u64, lim: u64) -> u64 {
    let ho = bt_hash_off(i);
    if ho != 0 {
        let e = rlp_fixed(p, lim, 32);
        if e != 0 { return e; }
        rlp_copy(h + ho - 1, rd_off, 32);
        return 0;
    }
    if i == 2 {
        let e = rlp_fixed(p, lim, 20);
        if e != 0 { return e; }
        rlp_copy(h + H_COINBASE, rd_off, 20);
        return 0;
    }
    if i == 6 {
        let e = rlp_fixed(p, lim, 256);
        if e != 0 { return e; }
        rlp_copy(h + H_BLOOM, rd_off, 256);
        return 0;
    }
    if i == 7 || i == 15 {
        let e = rlp_uint(p, lim, 32);
        if e != 0 { return e; }
        let d = h + H_DIFF;
        if i == 15 {
            d = h + H_BASEFEE;
        }
        w_zero(d);
        if rd_len > 0 {
            w_from_be(d, rd_off, 0, rd_len);
        }
        return 0;
    }
    if i == 12 {
        let e = rlp_str(p, lim);
        if e != 0 { return e; }
        store64(h + H_EXTRA, rd_off);
        store64(h + H_EXTRALEN, rd_len);
        return 0;
    }
    if i == 14 {
        let e = rlp_fixed(p, lim, 8);
        if e != 0 { return e; }
        rlp_copy(h + H_NONCE, rd_off, 8);
        return 0;
    }
    let e = rlp_u64(p, lim);
    if e != 0 { return e; }
    if i == 8 { store64(h + H_NUMBER, rd_val); }
    if i == 9 { store64(h + H_GASLIMIT, rd_val); }
    if i == 10 { store64(h + H_GASUSED, rd_val); }
    if i == 11 { store64(h + H_TIME, rd_val); }
    if i == 17 { store64(h + H_BLOBUSED, rd_val); }
    if i == 18 { store64(h + H_EXCESS, rd_val); }
    return 0;
}

// The header item at p (ending by lim) into h; its hash too.
fn bt_header(h: u64, p: u64, lim: u64) -> u64 {
    bt_zero(h, H_SIZE);
    let e = rlp_list(p, lim);
    if e != 0 {
        return BE_RLP;
    }
    let q = rd_off;
    let end = rd_end;
    store64(h + H_RAW, p);
    store64(h + H_RAWLEN, end - p);
    let i = 0;
    while q < end fuel 64 {
        if i >= 21 {
            return BE_HFIELDS;
        }
        if bt_hfield(h, i, q, end) != 0 {
            return BE_RLP;
        }
        q = rd_end;
        i = i + 1;
    }
    store64(h + H_NF, i);
    keccak256(p, end - p, h + H_HASH);
    return 0;
}

// ---- items of a list ----

// Splits the list payload [p, lim) into bt_fo / bt_fe (at most max items);
// returns 0 or 1 when malformed or longer.
fn bt_split(p: u64, lim: u64, max: u64) -> u64 {
    bt_nf = 0;
    let q = p;
    while q < lim fuel 64 {
        if bt_nf >= max {
            return 1;
        }
        if rlp_hdr(q, lim) != 0 {
            return 1;
        }
        bt_fo[bt_nf] = q;
        bt_fe[bt_nf] = rd_end;
        bt_nf = bt_nf + 1;
        q = rd_end;
    }
    return 0;
}

// Field k as a canonical integer of at most maxb bytes into word w.
fn bt_fuint(k: u64, maxb: u64, w: u64) -> u64 {
    if rlp_uint(bt_fo[k], bt_fe[k], maxb) != 0 {
        return 1;
    }
    w_zero(w);
    if rd_len > 0 {
        w_from_be(w, rd_off, 0, rd_len);
    }
    return 0;
}

fn bt_fword(k: u64, w: u64) -> u64 {
    return bt_fuint(k, 32, w);
}

// ---- transactions ----

// Access list (list item at field k) into the tx; 1 when malformed.
fn bt_access(k: u64) -> u64 {
    if rlp_list(bt_fo[k], bt_fe[k]) != 0 {
        return 1;
    }
    let q = rd_off;
    let end = rd_end;
    let a = bt_tw(20);
    let key = bt_tw(21);
    while q < end fuel 1099511627776 {
        if rlp_list(q, end) != 0 {
            return 1;
        }
        let ie = rd_end;
        if rlp_fixed(rd_off, ie, 20) != 0 {
            return 1;
        }
        w_from_be(a, rd_off, 0, 20);
        let j = tx_add_access(a);
        if rlp_list(rd_end, ie) != 0 {
            return 1;
        }
        if rd_end != ie {
            return 1;
        }
        let kq = rd_off;
        let ke = rd_end;
        while kq < ke fuel 1099511627776 {
            if rlp_fixed(kq, ke, 32) != 0 {
                return 1;
            }
            w_from_be(key, rd_off, 0, 32);
            tx_add_access_key(j, key);
            kq = rd_end;
        }
        q = ie;
    }
    return 0;
}

fn bt_blob_hashes(k: u64) -> u64 {
    if rlp_list(bt_fo[k], bt_fe[k]) != 0 {
        return 1;
    }
    let q = rd_off;
    let end = rd_end;
    let h = bt_tw(20);
    bt_nblobs = 0;
    while q < end fuel 1099511627776 {
        if rlp_fixed(q, end, 32) != 0 {
            return 1;
        }
        w_from_be(h, rd_off, 0, 32);
        tx_add_blob_hash(h);
        bt_nblobs = bt_nblobs + 1;
        q = rd_end;
    }
    return 0;
}

// EIP-7702 authorization list: [chain_id, address, nonce, y_parity, r, s]...
fn bt_auths(k: u64) -> u64 {
    if rlp_list(bt_fo[k], bt_fe[k]) != 0 {
        return 1;
    }
    let q = rd_off;
    let end = rd_end;
    while q < end fuel 1099511627776 {
        if rlp_list(q, end) != 0 {
            return 1;
        }
        let ie = rd_end;
        let f = rd_off;
        if rlp_uint(f, ie, 32) != 0 { return 1; }
        w_zero(bt_tw(22));
        if rd_len > 0 { w_from_be(bt_tw(22), rd_off, 0, rd_len); }
        f = rd_end;
        if rlp_fixed(f, ie, 20) != 0 { return 1; }
        w_from_be(bt_tw(23), rd_off, 0, 20);
        f = rd_end;
        if rlp_u64(f, ie) != 0 { return 1; }
        w_set64(bt_tw(24), rd_val);
        f = rd_end;
        if rlp_uint(f, ie, 1) != 0 { return 1; }
        w_set64(bt_tw(25), rd_val);
        f = rd_end;
        if rlp_uint(f, ie, 32) != 0 { return 1; }
        w_zero(bt_tw(26));
        if rd_len > 0 { w_from_be(bt_tw(26), rd_off, 0, rd_len); }
        f = rd_end;
        if rlp_uint(f, ie, 32) != 0 { return 1; }
        w_zero(bt_tw(27));
        if rd_len > 0 { w_from_be(bt_tw(27), rd_off, 0, rd_len); }
        if rd_end != ie { return 1; }
        tx_add_auth(bt_tw(22), bt_tw(23), bt_tw(24), bt_tw(25), bt_tw(26), bt_tw(27));
        q = ie;
    }
    return 0;
}

// "to" at field k: 1 when it is the empty string (create), 0 for an
// address (into TX_TO), 2 when malformed.
fn bt_to(k: u64) -> u64 {
    if rlp_str(bt_fo[k], bt_fe[k]) != 0 {
        return 2;
    }
    if rd_len == 0 {
        return 1;
    }
    if rd_len != 20 {
        return 2;
    }
    let w = bt_tw(20);
    w_from_be(w, rd_off, 0, 20);
    tx_set(TX_TO, w);
    return 0;
}

// Recovers the sender of signing payload bt_sbuf[0..n] with parity y and
// r, s at words bt_tw(28), bt_tw(29); sets TX_SENDER. 0 or BE_TXSIG.
fn bt_recover(n: u64, y: u64) -> u64 {
    let r = bt_tw(28);
    let s = bt_tw(29);
    let lim = bt_tw(30);
    // secp256k1 n and n / 2 (EIP-2: s in the lower half)
    store64(lim, 0xBFD25E8CD0364141);
    store64(lim + 8, 0xBAAEDCE6AF48A03B);
    store64(lim + 16, 0xFFFFFFFFFFFFFFFE);
    store64(lim + 24, 0xFFFFFFFFFFFFFFFF);
    if w_is_zero(r) || w_is_zero(s) || w_lt(r, lim) == 0 {
        return BE_TXSIG;
    }
    store64(lim, 0xDFE92F46681B20A0);
    store64(lim + 8, 0x5D576E7357A4501D);
    store64(lim + 16, 0xFFFFFFFFFFFFFFFF);
    store64(lim + 24, 0x7FFFFFFFFFFFFFFF);
    if w_gt(s, lim) {
        return BE_TXSIG;
    }
    let d = bt_b;
    keccak256(bt_sbuf, n, d);
    w_to_be(d, 32, r);
    w_to_be(d, 64, s);
    let i = 0;
    while i < 96 fuel 96 {
        ec_in[i] = load8(d + i);
        i = i + 1;
    }
    if ecrecover_address(y) == 0 {
        return BE_TXSIG;
    }
    i = 0;
    while i < 20 fuel 20 {
        store8(d + i, ec_addr[i]);
        i = i + 1;
    }
    let w = bt_tw(20);
    w_from_be(w, d, 0, 20);
    tx_set(TX_SENDER, w);
    return 0;
}

// Signing payload of a typed tx: ty || rlp_list(payload[p0, p1)).
fn bt_sign_typed(ty: u64, p0: u64, p1: u64) -> u64 {
    store8(bt_sbuf, ty);
    let h = rlp_put_hdr(bt_sbuf + 1, 0xc0, p1 - p0);
    rlp_copy(bt_sbuf + 1 + h, p0, p1 - p0);
    return 1 + h + p1 - p0;
}

// The legacy tx list payload [p, lim): sets the tx fields; 0 or BE_x.
fn bt_tx_legacy(p: u64, lim: u64) -> u64 {
    if bt_split(p, lim, 9) != 0 || bt_nf != 9 {
        return BE_TXDEC;
    }
    let t = bt_tw(19);
    if rlp_u64(bt_fo[0], bt_fe[0]) != 0 { return BE_TXDEC; }
    w_set64(t, rd_val);
    tx_set(TX_NONCE, t);
    if bt_fuint(1, 16, t) != 0 { return BE_TXDEC; }
    tx_set(TX_GASPRICE, t);
    if rlp_u64(bt_fo[2], bt_fe[2]) != 0 { return BE_TXDEC; }
    w_set64(t, rd_val);
    tx_set(TX_GASLIMIT, t);
    let c = bt_to(3);
    if c == 2 { return BE_TXDEC; }
    w_set64(t, c);
    tx_set(TX_IS_CREATE, t);
    if bt_fword(4, t) != 0 { return BE_TXDEC; }
    tx_set(TX_VALUE, t);
    if rlp_str(bt_fo[5], bt_fe[5]) != 0 { return BE_TXDEC; }
    tx_set_data(rd_off, 0, rd_len);
    if rlp_u64(bt_fo[6], bt_fe[6]) != 0 { return BE_TXDEC; }
    let v = rd_val;
    if bt_fword(7, bt_tw(28)) != 0 { return BE_TXDEC; }
    if bt_fword(8, bt_tw(29)) != 0 { return BE_TXDEC; }
    w_zero(t);
    tx_set(TX_TYPE, t);
    bt_txty = 0;
    let y = 0;
    let n = 0;
    let body = bt_fe[5] - p;
    if v == 27 || v == 28 {
        y = v - 27;
        let h = rlp_put_hdr(bt_sbuf, 0xc0, body);
        rlp_copy(bt_sbuf + h, p, body);
        n = h + body;
    } else {
        if v < 35 {
            return BE_TXSIG;
        }
        if (v - 35) / 2 != bt_chainid {
            return BE_TXCHAIN;
        }
        y = (v - 35) % 2;
        let cb = bt_b + 1024;
        let cl = rlp_put_u64(cb, bt_chainid);
        store8(cb + cl, 0x80);
        store8(cb + cl + 1, 0x80);
        cl = cl + 2;
        let h = rlp_put_hdr(bt_sbuf, 0xc0, body + cl);
        rlp_copy(bt_sbuf + h, p, body);
        rlp_copy(bt_sbuf + h + body, cb, cl);
        n = h + body + cl;
    }
    return bt_recover(n, y);
}

// A typed tx: ty and its list payload [p, lim).
fn bt_tx_typed(ty: u64, p: u64, lim: u64) -> u64 {
    let nf = 0;
    if ty == 1 { nf = 11; }
    if ty == 2 { nf = 12; }
    if ty == 3 { nf = 14; }
    if ty == 4 { nf = 13; }
    if nf == 0 {
        return BE_TXTYPE;
    }
    if bt_split(p, lim, nf) != 0 || bt_nf != nf {
        return BE_TXDEC;
    }
    bt_txty = ty;
    let t = bt_tw(19);
    w_set64(t, ty);
    tx_set(TX_TYPE, t);
    if rlp_u64(bt_fo[0], bt_fe[0]) != 0 { return BE_TXDEC; }
    let chain = rd_val;
    if rlp_u64(bt_fo[1], bt_fe[1]) != 0 { return BE_TXDEC; }
    w_set64(t, rd_val);
    tx_set(TX_NONCE, t);
    let k = 2;
    if ty == 1 {
        if bt_fuint(2, 16, t) != 0 { return BE_TXDEC; }
        tx_set(TX_GASPRICE, t);
        k = 3;
    } else {
        if bt_fuint(2, 16, t) != 0 { return BE_TXDEC; }
        tx_set(TX_MAX_PRIORITY, t);
        if bt_fuint(3, 16, t) != 0 { return BE_TXDEC; }
        tx_set(TX_MAX_FEE, t);
        k = 4;
    }
    if rlp_u64(bt_fo[k], bt_fe[k]) != 0 { return BE_TXDEC; }
    w_set64(t, rd_val);
    tx_set(TX_GASLIMIT, t);
    let c = bt_to(k + 1);
    if c == 2 || (c == 1 && ty >= 3) { return BE_TXDEC; }
    w_set64(t, c);
    tx_set(TX_IS_CREATE, t);
    if bt_fword(k + 2, t) != 0 { return BE_TXDEC; }
    tx_set(TX_VALUE, t);
    if rlp_str(bt_fo[k + 3], bt_fe[k + 3]) != 0 { return BE_TXDEC; }
    tx_set_data(rd_off, 0, rd_len);
    if bt_access(k + 4) != 0 { return BE_TXDEC; }
    let s = k + 5;
    if ty == 3 {
        if bt_fuint(s, 16, t) != 0 { return BE_TXDEC; }
        tx_set(TX_MAX_BLOB_FEE, t);
        if bt_blob_hashes(s + 1) != 0 { return BE_TXDEC; }
        s = s + 2;
    }
    if ty == 4 {
        if bt_auths(s) != 0 { return BE_TXDEC; }
        s = s + 1;
    }
    if rlp_bool(bt_fo[s], bt_fe[s]) != 0 { return BE_TXDEC; }
    let y = rd_val;
    if bt_fword(s + 1, bt_tw(28)) != 0 { return BE_TXDEC; }
    if bt_fword(s + 2, bt_tw(29)) != 0 { return BE_TXDEC; }
    if chain != bt_chainid {
        return BE_TXCHAIN;
    }
    let n = bt_sign_typed(ty, p, bt_fo[s]);
    return bt_recover(n, y);
}

// The transaction item at q (ending by lim) into the tx; bt_toff/bt_tlen
// of index i get its trie encoding. Returns 0 or BE_x; rd_end is not kept.
fn bt_tx(i: u64, q: u64, lim: u64) -> u64 {
    tx_reset();
    bt_nblobs = 0;
    if rlp_hdr(q, lim) != 0 {
        return BE_TXDEC;
    }
    if rd_list == 1 {
        store64(bt_toff + 8 * i, q);
        store64(bt_tlen + 8 * i, rd_end - q);
        return bt_tx_legacy(rd_off, rd_end);
    }
    let s = rd_off;
    let e = rd_end;
    if e - s < 2 {
        return BE_TXDEC;
    }
    store64(bt_toff + 8 * i, s);
    store64(bt_tlen + 8 * i, e - s);
    let ty = load8(s);
    if ty >= 0x80 {
        return BE_TXDEC;
    }
    if rlp_list(s + 1, e) != 0 || rd_end != e {
        return BE_TXDEC;
    }
    return bt_tx_typed(ty, rd_off, rd_end);
}

// ---- receipts and blooms ----

fn bt_bloom_add(bl: u64, src: u64, n: u64) -> u64 {
    let d = bt_b + 2048;
    keccak256(src, n, d);
    let i = 0;
    while i < 6 fuel 3 {
        let bit = ((load8(d + i) << 8) | load8(d + i + 1)) & 2047;
        let at = bl + 255 - bit / 8;
        store8(at, load8(at) | (1 << (bit % 8)));
        i = i + 2;
    }
    return 0;
}

// The receipt of tx i (after tx_run) into bt_rbuf; ORs its bloom into the
// block's and collects EIP-6110 deposits (Prague on). 0 or BE_DEPOSIT.
fn bt_receipt(i: u64, ok: u64, cum: u64, fork: u64) -> u64 {
    bt_zero(bt_tbloom, 256);
    let nl = lg_count();
    let k = 0;
    while k < nl fuel LG_MAX {
        bt_bloom_add(bt_tbloom, lg_addr(k), 20);
        let nt = lg_ntop(k);
        let t = 0;
        while t < nt fuel 4 {
            bt_bloom_add(bt_tbloom, lg_topic(k, t), 32);
            t = t + 1;
        }
        if fork >= BF_PRAGUE && bt_eq(lg_addr(k), bt_depaddr, 20) && nt > 0 && bt_eq(lg_topic(k, 0), bt_depsig, 32) {
            if bt_deposit(lg_data(k), lg_dlen(k)) != 0 {
                return BE_DEPOSIT;
            }
        }
        k = k + 1;
    }
    k = 0;
    while k < 256 fuel 256 {
        store8(bt_bloom + k, load8(bt_bloom + k) | load8(bt_tbloom + k));
        k = k + 1;
    }
    let ll = lg_rlp();
    let lb = lg_rlp_buf();
    let pay = 1 + rlp_be_len(cum) + 1 + 3 + 256 + ll;
    if cum < 0x80 && cum != 0 {
        pay = pay - 1;
    }
    let o = bt_rbuf + bt_rtop;
    let p = o;
    if bt_txty != 0 {
        store8(p, bt_txty);
        p = p + 1;
    }
    p = p + rlp_put_hdr(p, 0xc0, pay);
    if ok {
        store8(p, 1);
    } else {
        store8(p, 0x80);
    }
    p = p + 1;
    p = p + rlp_put_u64(p, cum);
    p = p + rlp_put_bytes(p, bt_tbloom, 256);
    p = p + rlp_copy(p, lb, ll);
    store64(bt_roff + 8 * i, o);
    store64(bt_rlen + 8 * i, p - o);
    bt_rtop = bt_rtop + (p - o);
    return 0;
}

// Big-endian 32-byte ABI word at a equals v.
@total fn bt_abi_is(a: u64, v: u64) -> u64 {
    if bt_is_zero(a, 24) == 0 {
        return 0;
    }
    let x = 0;
    let i = 0;
    while i < 8 fuel 8 {
        x = (x << 8) | st_ld8(a, 32, 24 + i);
        i = i + 1;
    }
    return x == v;
}

// EIP-6110 DepositEvent data: the fixed ABI layout, appended as
// pubkey || withdrawal_credentials || amount || signature || index.
fn bt_deposit(d: u64, n: u64) -> u64 {
    if n != 576 {
        return 1;
    }
    if !bt_abi_is(d, 160) || !bt_abi_is(d + 32, 256) || !bt_abi_is(d + 64, 320) || !bt_abi_is(d + 96, 384) || !bt_abi_is(d + 128, 512) {
        return 1;
    }
    if !bt_abi_is(d + 160, 48) || !bt_abi_is(d + 256, 32) || !bt_abi_is(d + 320, 8) || !bt_abi_is(d + 384, 96) || !bt_abi_is(d + 512, 8) {
        return 1;
    }
    let o = bt_dep + bt_deplen;
    rlp_copy(o, d + 192, 48);
    rlp_copy(o + 48, d + 288, 32);
    rlp_copy(o + 80, d + 352, 8);
    rlp_copy(o + 88, d + 416, 96);
    rlp_copy(o + 184, d + 544, 8);
    bt_deplen = bt_deplen + 192;
    return 0;
}

// ---- system calls ----

// Calls the contract at address word aw from SYSTEM_ADDRESS with data
// [d, d + n) and 30M gas, outside any transaction (no fee, no nonce).
// Returns 0 when it ran (or has no code and checked is 0), 1 when checked
// and the contract is missing or the call failed. Output in ev_r_out/len.
fn bt_syscall(aw: u64, d: u64, n: u64, fork: u64, checked: u64) -> u64 {
    ev_r_len = 0;
    let f = acct_find(aw);
    if f == 0 || acct_code_len(f - 1) == 0 {
        return checked;
    }
    let t = f - 1;
    let ef = bt_exec_fork(fork);
    gas_set_fork(ef, TEMPO_NONE);
    ev_fork = ef;
    ev_logs = 0;
    lg_reset();
    sx_tx_begin();
    ev_ftop = 0;
    let sys = sx_slot(bt_addr_set(bt_tw(18), 0xFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFE));
    ev_origin = sys;
    w_zero(ev_price);
    sx_warm_acct(sys);
    sx_warm_acct(t);
    let zero = bt_tw(17);
    w_zero(zero);
    let st = ev_exec_frame(sx_code[t], sx_clen[t], t, sys, zero, d, n, 0, BT_SYS_GAS, 0);
    if st != EV_OK {
        jr_revert(0);
    }
    lg_sync();
    sx_tx_end();
    lg_reset();
    if checked && st != EV_OK {
        return 1;
    }
    return 0;
}

// ---- withdrawals ----

// Applies the block's withdrawals and puts each into the trie from mark m.
fn bt_withdrawals() -> u64 {
    let q = bt_wds;
    let i = 0;
    let a = bt_tw(16);
    let amt = bt_tw(15);
    let gwei = bt_tw(14);
    while q < bt_wde fuel 1099511627776 {
        if rlp_list(q, bt_wde) != 0 {
            return BE_WD;
        }
        let ie = rd_end;
        if bt_split(rd_off, ie, 4) != 0 || bt_nf != 4 {
            return BE_WD;
        }
        if rlp_u64(bt_fo[0], bt_fe[0]) != 0 || rlp_u64(bt_fo[1], bt_fe[1]) != 0 {
            return BE_WD;
        }
        if rlp_fixed(bt_fo[2], bt_fe[2], 20) != 0 {
            return BE_WD;
        }
        w_from_be(a, rd_off, 0, 20);
        if rlp_u64(bt_fo[3], bt_fe[3]) != 0 {
            return BE_WD;
        }
        let g = rd_val;
        sx_tx_begin();
        let s = sx_slot(a);
        if g != 0 {
            w_set64(amt, g);
            w_set64(gwei, 1000000000);
            w_mul(amt, amt, gwei);
            sx_make_live(s);
            w_add(amt, acct_balance(s), amt);
            sx_set_bal(s, amt);
        }
        sx_touch_j(s);
        sx_tx_end();
        let kb = bt_b + 3072;
        let kl = rlp_put_u64(kb, i);
        mpt_put(kb, kl, q, ie - q);
        q = ie;
        i = i + 1;
    }
    return 0;
}

// ---- the block ----

@total fn bt_fail_blk(e: u64) -> u64 {
    bt_err = e;
    return 1;
}

// keccak(rlp([])), the ommers hash every block carries.
fn bt_empty_ommers(h: u64) -> u64 {
    let d = bt_b + 2560;
    store8(d, 0xc0);
    keccak256(d, 1, d);
    return bt_eq(h + H_OMMERS, d, 32);
}

// EIP-1559 base fee of the child of header p into word d.
fn bt_next_basefee(p: u64, d: u64) -> u64 {
    let target = load64(p + H_GASLIMIT) / 2;
    let used = load64(p + H_GASUSED);
    let b = p + H_BASEFEE;
    if used == target || target == 0 {
        w_copy(d, b);
        return 0;
    }
    let x = bt_tw(10);
    let y = bt_tw(11);
    if used > target {
        w_set64(y, used - target);
        w_mul(x, b, y);
        w_set64(y, target);
        w_div(x, x, y);
        w_set64(y, 8);
        w_div(x, x, y);
        if w_is_zero(x) {
            w_set64(x, 1);
        }
        w_add(d, b, x);
        return 0;
    }
    w_set64(y, target - used);
    w_mul(x, b, y);
    w_set64(y, target);
    w_div(x, x, y);
    w_set64(y, 8);
    w_div(x, x, y);
    w_sub(d, b, x);
    return 0;
}

// EIP-4844 excess blob gas of a child of header p in fork f (EIP-7918 from Osaka).
fn bt_next_excess(p: u64, f: u64) -> u64 {
    let excess = load64(p + H_EXCESS);
    let used = load64(p + H_BLOBUSED);
    let target = bt_target[f] * BT_GAS_PER_BLOB;
    if excess + used < target {
        return 0;
    }
    if f >= BF_OSAKA {
        let fee = bt_tw(12);
        let rhs = bt_tw(13);
        let l = bt_tw(14);
        tz_blob_fee(fee, excess, bt_frac[f]);
        tz_mul64(rhs, fee, BT_GAS_PER_BLOB);
        w_set64(l, 8192);
        tz_mul64(l, l, w_low64(p + H_BASEFEE));
        if w_fits64(p + H_BASEFEE) == 0 || w_gt(l, rhs) {
            let mx = bt_bmax[f];
            return excess + used * (mx - bt_target[f]) / mx;
        }
    }
    return excess + used - target;
}

// Header checks of bt_cur against bt_head before execution.
fn bt_check_header(f: u64) -> u64 {
    let h = bt_cur;
    let p = bt_head;
    let nf = 20;
    if f >= BF_PRAGUE {
        nf = 21;
    }
    if load64(h + H_NF) != nf {
        return bt_fail_blk(BE_HFIELDS);
    }
    if bt_eq(h + H_PARENT, p + H_HASH, 32) == 0 {
        return bt_fail_blk(BE_PARENT);
    }
    if load64(h + H_NUMBER) != load64(p + H_NUMBER) + 1 {
        return bt_fail_blk(BE_NUMBER);
    }
    if load64(h + H_TIME) <= load64(p + H_TIME) {
        return bt_fail_blk(BE_TIME);
    }
    let gl = load64(h + H_GASLIMIT);
    let pgl = load64(p + H_GASLIMIT);
    let adj = pgl / 1024;
    if gl >= pgl + adj || gl + adj <= pgl || gl < 5000 {
        return bt_fail_blk(BE_GASLIMIT);
    }
    if load64(h + H_GASUSED) > gl {
        return bt_fail_blk(BE_GASOVER);
    }
    if load64(h + H_EXTRALEN) > 32 {
        return bt_fail_blk(BE_EXTRA);
    }
    if w_is_zero(h + H_DIFF) == 0 {
        return bt_fail_blk(BE_DIFF);
    }
    if bt_is_zero(h + H_NONCE, 8) == 0 {
        return bt_fail_blk(BE_NONCE);
    }
    if bt_empty_ommers(h) == 0 {
        return bt_fail_blk(BE_OMMERS);
    }
    let bf = bt_tw(9);
    bt_next_basefee(p, bf);
    if w_eq(bf, h + H_BASEFEE) == 0 {
        return bt_fail_blk(BE_BASEFEE);
    }
    if load64(h + H_EXCESS) != bt_next_excess(p, f) {
        return bt_fail_blk(BE_EXCESS);
    }
    return 0;
}

// Decodes block rlp [p, p + n) into bt_cur and the body spans.
fn bt_decode(p: u64, n: u64) -> u64 {
    if rlp_list(p, p + n) != 0 || rd_end != p + n {
        return bt_fail_blk(BE_RLP);
    }
    let bs = rd_off;
    let be = rd_end;
    let e = bt_header(bt_cur, bs, be);
    if e != 0 {
        return bt_fail_blk(e);
    }
    let q = bs + load64(bt_cur + H_RAWLEN);
    if rlp_list(q, be) != 0 {
        return bt_fail_blk(BE_RLP);
    }
    bt_txs = rd_off;
    bt_txe = rd_end;
    q = rd_end;
    if rlp_list(q, be) != 0 {
        return bt_fail_blk(BE_RLP);
    }
    if rd_len != 0 {
        return bt_fail_blk(BE_OMMERS);
    }
    q = rd_end;
    if rlp_list(q, be) != 0 {
        return bt_fail_blk(BE_RLP);
    }
    bt_wds = rd_off;
    bt_wde = rd_end;
    if rd_end != be {
        return bt_fail_blk(BE_RLP);
    }
    return 0;
}

fn bt_set_env(f: u64) -> u64 {
    let h = bt_cur;
    let w = bt_tw(8);
    w_from_be(w, h + H_COINBASE, 0, 20);
    env_set(ENV_COINBASE, w);
    w_set64(w, load64(h + H_NUMBER));
    env_set(ENV_NUMBER, w);
    w_set64(w, load64(h + H_TIME));
    env_set(ENV_TIMESTAMP, w);
    w_set64(w, load64(h + H_GASLIMIT));
    env_set(ENV_GASLIMIT, w);
    env_set(ENV_BASEFEE, h + H_BASEFEE);
    w_from_be(w, h + H_MIX, 0, 32);
    env_set(ENV_PREVRANDAO, w);
    w_zero(w);
    env_set(ENV_DIFFICULTY, w);
    w_set64(w, load64(h + H_EXCESS));
    env_set(ENV_EXCESS_BLOB_GAS, w);
    w_set64(w, bt_chainid);
    env_set(ENV_CHAINID, w);
    tp_blobfee_fixed = 1;
    tz_blob_fee(ev_blobfee, load64(h + H_EXCESS), bt_frac[f]);
    return 0;
}

// Root of the trie entries since mark m into out; drops them.
fn bt_root(m: u64, out: u64) -> u64 {
    mpt_root(m, out);
    mpt_truncate(m);
    return 0;
}

// Imports block rlp [p, p + n): 0 when valid (bt_cur becomes the head),
// else 1 with bt_err (the state may hold partial writes: bt_dirty).
fn bt_import(p: u64, n: u64) -> u64 {
    bt_errn = 0;
    if bt_decode(p, n) != 0 {
        return 1;
    }
    let h = bt_cur;
    let f = bt_fork_at(load64(h + H_TIME));
    if f >= BF_OSAKA && n > BT_MAX_RLP_BLOCK {
        return bt_fail_blk(BE_SIZE);
    }
    if bt_check_header(f) != 0 {
        return 1;
    }
    let ef = bt_exec_fork(f);
    bt_set_env(f);
    bt_dirty = 1;
    // system calls before the transactions
    let aw = bt_tw(7);
    bt_syscall(bt_addr_set(aw, 0x000F3DF6, 0xD732807EF1319FB7, 0xB8BB8522D0BEAC02), h + H_BEACON, 32, f, 0);
    if f >= BF_PRAGUE {
        bt_syscall(bt_addr_set(aw, 0x0000F908, 0x27F1C53A10CB7A02, 0x335B175320002935), bt_head + H_HASH, 32, f, 0);
    }
    // transactions
    bt_zero(bt_bloom, 256);
    bt_rtop = 0;
    bt_deplen = 0;
    let gl = load64(h + H_GASLIMIT);
    let maxblob = bt_bmax[f] * BT_GAS_PER_BLOB;
    let cum = 0;
    let cumblob = 0;
    let q = bt_txs;
    let i = 0;
    while q < bt_txe fuel BT_MAXTX {
        if i >= BT_MAXTX || rlp_hdr(q, bt_txe) != 0 {
            return bt_fail_blk(BE_TXDEC);
        }
        let nx = rd_end;
        let e = bt_tx(i, q, nx);
        if e != 0 {
            return bt_fail_blk(e);
        }
        let tgl = w_low64(tz_f(TX_GASLIMIT));
        if tgl > gl - cum {
            return bt_fail_blk(BE_TXGAS);
        }
        let bg = bt_nblobs * BT_GAS_PER_BLOB;
        if cumblob + bg > maxblob {
            return bt_fail_blk(BE_BLOBMAX);
        }
        tx_set_fork(ef);
        lg_reset();
        evm_unsupported = 0;
        let r = tx_run();
        if evm_unsupported != 0 {
            bt_errn = evm_unsupported;
            return bt_fail_blk(BE_UNSUPPORTED);
        }
        if r != 0 {
            bt_errn = r;
            return bt_fail_blk(BE_TXERR);
        }
        cum = cum + tz_gas_used;
        cumblob = cumblob + bg;
        if bt_receipt(i, tz_status == EV_OK, cum, f) != 0 {
            return bt_fail_blk(BE_DEPOSIT);
        }
        lg_reset();
        q = nx;
        i = i + 1;
    }
    bt_ntx = i;
    if cum != load64(h + H_GASUSED) {
        bt_errn = cum;
        return bt_fail_blk(BE_GASUSED);
    }
    if cumblob != load64(h + H_BLOBUSED) {
        return bt_fail_blk(BE_BLOBUSED);
    }
    // withdrawals (their trie built as they apply)
    let out = bt_b + 3584;
    let m = mpt_mark();
    let we = bt_withdrawals();
    if we != 0 {
        mpt_truncate(m);
        return bt_fail_blk(we);
    }
    bt_root(m, out);
    if bt_eq(out, h + H_WROOT, 32) == 0 {
        return bt_fail_blk(BE_WROOT);
    }
    // requests (EIP-7685)
    if f >= BF_PRAGUE {
        if bt_syscall(bt_addr_set(aw, 0x00000961, 0xEF480EB55E80D19A, 0xD83579A64C007002), bt_b, 0, f, 1) != 0 {
            return bt_fail_blk(BE_SYSCALL);
        }
        bt_q1len = ev_r_len;
        rlp_copy(bt_q1, ev_r_out, ev_r_len);
        if bt_syscall(bt_addr_set(aw, 0x0000BBDD, 0xC7CE488642FB579F, 0x8B00F3A590007251), bt_b, 0, f, 1) != 0 {
            return bt_fail_blk(BE_SYSCALL);
        }
        bt_q2len = ev_r_len;
        rlp_copy(bt_q2, ev_r_out, ev_r_len);
        let acc = bt_b + 3072;
        let na = 0;
        na = na + bt_req_hash(acc + na, 0, bt_dep, bt_deplen);
        na = na + bt_req_hash(acc + na, 1, bt_q1, bt_q1len);
        na = na + bt_req_hash(acc + na, 2, bt_q2, bt_q2len);
        sha256_to(acc, na, out);
        if bt_eq(out, h + H_REQ, 32) == 0 {
            return bt_fail_blk(BE_REQ);
        }
    }
    // roots
    m = mpt_mark();
    let kb = bt_b + 3072;
    let k = 0;
    while k < bt_ntx fuel BT_MAXTX {
        let kl = rlp_put_u64(kb, k);
        mpt_put(kb, kl, load64(bt_toff + 8 * k), load64(bt_tlen + 8 * k));
        k = k + 1;
    }
    bt_root(m, out);
    if bt_eq(out, h + H_TXROOT, 32) == 0 {
        return bt_fail_blk(BE_TXROOT);
    }
    m = mpt_mark();
    k = 0;
    while k < bt_ntx fuel BT_MAXTX {
        let kl = rlp_put_u64(kb, k);
        mpt_put(kb, kl, load64(bt_roff + 8 * k), load64(bt_rlen + 8 * k));
        k = k + 1;
    }
    bt_root(m, out);
    if bt_eq(out, h + H_RCPT, 32) == 0 {
        return bt_fail_blk(BE_RCPT);
    }
    if bt_eq(bt_bloom, h + H_BLOOM, 256) == 0 {
        return bt_fail_blk(BE_BLOOM);
    }
    er_root(out);
    if bt_eq(out, h + H_STATE, 32) == 0 {
        return bt_fail_blk(BE_STATE);
    }
    // accepted
    rlp_copy(bt_head, bt_cur, H_SIZE);
    rlp_copy(bt_ring + 32 * (load64(h + H_NUMBER) % 256), h + H_HASH, 32);
    bt_dirty = 0;
    return 0;
}

// sha256(ty || data) appended at out when data is non-empty; returns 32 or 0.
fn bt_req_hash(out: u64, ty: u64, d: u64, n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    store8(bt_sbuf, ty);
    rlp_copy(bt_sbuf + 1, d, n);
    sha256_to(bt_sbuf, n + 1, out);
    return 32;
}

// ---- tests ----

// Loads pre and the genesis block; 0 or BE_GENESIS.
fn bt_genesis() -> u64 {
    sx_reset();
    st_load_pre(j_get(bt_test, K_PRE));
    bt_zero(bt_ring, 256 * 32);
    let g = j_get(bt_test, BK_GENESIS);
    if g == 0 {
        return BE_GENESIS;
    }
    let p = j_hex_bytes(g);
    let n = j_hex_len(g);
    if rlp_list(p, p + n) != 0 {
        return BE_GENESIS;
    }
    if bt_header(bt_head, rd_off, rd_end) != 0 {
        return BE_GENESIS;
    }
    let out = bt_b + 3584;
    er_root(out);
    if bt_eq(out, bt_head + H_STATE, 32) == 0 {
        return BE_GENESIS;
    }
    rlp_copy(bt_ring + 32 * (load64(bt_head + H_NUMBER) % 256), bt_head + H_HASH, 32);
    return 0;
}

fn bt_line(kind: u64) -> u64 {
    st_head(kind);
    return 0;
}

fn bt_fail_line(blk: u64, e: u64) -> u64 {
    st_head(1);
    if blk != 18446744073709551615 {
        put_s(' ', 'b', 'l', 'o');
        put_s('c', 'k', ' ', 0);
        put_num(blk);
    }
    put(' ');
    bt_msg(e);
    if e == BE_TXERR || e == BE_UNSUPPORTED || e == BE_GASUSED {
        put(' ');
        put_num(bt_errn);
    }
    st_end();
    bt_fail = wadd(bt_fail, 1);
    return 0;
}

// One test: 0 pass, 1 fail, 2 skip (its line printed).
fn bt_run_test(test: u64) -> u64 {
    bt_test = test;
    bt_config(test);
    let ge = bt_genesis();
    if ge != 0 {
        return bt_fail_line(18446744073709551615, ge);
    }
    bt_nacc = 0;
    bt_dirty = 0;
    let blocks = j_get(test, BK_BLOCKS);
    let nb = j_len(blocks);
    let b = 0;
    while b < nb fuel BT_MAXBLK {
        let blk = j_at(blocks, b);
        let r = j_get(blk, BK_RLP);
        let expect = j_get(blk, K_EXPECT) != 0;
        if bt_dirty {
            // back to the last valid block
            bt_genesis();
            let a = 0;
            while a < bt_nacc fuel BT_MAXBLK {
                bt_import(load64(bt_acc + 8 * a), load64(bt_accl + 8 * a));
                a = a + 1;
            }
            bt_dirty = 0;
        }
        let p = j_hex_bytes(r);
        let n = j_hex_len(r);
        let bad = bt_import(p, n);
        if expect {
            if bad == 0 {
                return bt_fail_line(b, BE_ACCEPTED);
            }
            if bt_why {
                put_s('R', 'E', 'J', 'E');
                put_s('C', 'T', ' ', 0);
                j_put_str(st_bt);
                put(' ');
                st_put_name();
                put_s(' ', 'b', 'l', 'o');
                put_s('c', 'k', ' ', 0);
                put_num(b);
                put(' ');
                bt_msg(bt_err);
                if bt_err == BE_TXERR {
                    put(' ');
                    put_num(bt_errn);
                }
                put_s(' ', '|', ' ', 0);
                j_put_str(j_get(blk, K_EXPECT));
                st_end();
            }
        } else {
            if bad != 0 {
                if bt_err == BE_UNSUPPORTED {
                    st_head(2);
                    put(' ');
                    bt_msg(BE_UNSUPPORTED);
                    put(' ');
                    put_num(bt_errn);
                    st_end();
                    bt_skip = bt_skip + 1;
                    return 2;
                }
                return bt_fail_line(b, bt_err);
            }
            if bt_nacc < BT_MAXBLK {
                store64(bt_acc + 8 * bt_nacc, p);
                store64(bt_accl + 8 * bt_nacc, n);
                bt_nacc = bt_nacc + 1;
            }
        }
        b = b + 1;
    }
    if bt_dirty {
        bt_genesis();
        let a = 0;
        while a < bt_nacc fuel BT_MAXBLK {
            bt_import(load64(bt_acc + 8 * a), load64(bt_accl + 8 * a));
            a = a + 1;
        }
        bt_dirty = 0;
    }
    let lh = j_get(test, BK_LAST);
    if lh != 0 {
        let x = bt_tw(5);
        let y = bt_tw(6);
        j_hex_word(lh, x);
        w_from_be(y, bt_head + H_HASH, 0, 32);
        if w_eq(x, y) == 0 {
            return bt_fail_line(18446744073709551615, BE_LAST);
        }
    }
    let ps = j_get(test, BK_POST);
    if ps != 0 {
        if st_compare(ps) {
            bt_fail = bt_fail + 1;
            return 1;
        }
    }
    let ph = j_get(test, BK_POSTHASH);
    if ph != 0 {
        let out = bt_b + 3584;
        er_root(out);
        let x = bt_tw(5);
        let y = bt_tw(6);
        j_hex_word(ph, x);
        w_from_be(y, out, 0, 32);
        if w_eq(x, y) == 0 {
            return bt_fail_line(18446744073709551615, BE_POSTHASH);
        }
    }
    st_head(0);
    st_end();
    bt_pass = bt_pass + 1;
    if bt_mode_mut {
        bt_mutants();
    }
    return 0;
}

fn bt_main() -> u64 {
    exec_init();
    er_init();
    j_init();
    st_names_init();
    bt_names_init();
    st_t0 = w_new();
    st_t1 = w_new();
    st_t2 = w_new();
    st_hbuf = arena_alloc(64);
    bt_w = arena_alloc(32 * 32);
    bt_b = arena_alloc(4096);
    bt_head = arena_alloc(H_SIZE);
    bt_cur = arena_alloc(H_SIZE);
    bt_ring = arena_alloc(256 * 32);
    bt_bloom = arena_alloc(256);
    bt_tbloom = arena_alloc(256);
    bt_depaddr = arena_alloc(32);
    bt_depsig = arena_alloc(32);
    bt_sbuf = rt_mmap(33554432);
    bt_rbuf = rt_mmap(1073741824);
    bt_dep = rt_mmap(16777216);
    bt_q1 = rt_mmap(16777216);
    bt_q2 = rt_mmap(16777216);
    bt_roff = rt_mmap(8 * BT_MAXTX);
    bt_rlen = rt_mmap(8 * BT_MAXTX);
    bt_toff = rt_mmap(8 * BT_MAXTX);
    bt_tlen = rt_mmap(8 * BT_MAXTX);
    bt_acc = rt_mmap(8 * BT_MAXBLK);
    bt_accl = rt_mmap(8 * BT_MAXBLK);
    // 0x00000000219ab540356cBB839Cbe05303d7705Fa (mainnet deposit contract)
    rlp_wr_be(bt_depaddr, 0, 4);
    rlp_wr_be(bt_depaddr + 4, 0x219AB540356CBB83, 8);
    rlp_wr_be(bt_depaddr + 12, 0x9CBE05303D7705FA, 8);
    // keccak("DepositEvent(bytes,bytes,bytes,bytes,bytes)")
    rlp_wr_be(bt_depsig, 0x649BBC62D0E31342, 8);
    rlp_wr_be(bt_depsig + 8, 0xAFEA4E5CD82D4049, 8);
    rlp_wr_be(bt_depsig + 16, 0xE7E1EE912FC0889A, 8);
    rlp_wr_be(bt_depsig + 24, 0xA790803BE39038C5, 8);
    ev_bh = bt_ring;
    bt_mbuf = rt_mmap(67108864);
    bt_mbase = arena_alloc(H_SIZE);
    bt_mzero = arena_alloc(64);
    bt_zero(bt_mzero, 64);
    let count = 0;
    if argc() > 1 {
        st_argv(1);
        if load8(st_t0) == 'w' {
            bt_why = 1;
        } else if load8(st_t0) == 'm' {
            bt_mode_mut = 1;
        } else {
            count = 1;
        }
        st_t0 = w_new();
    }
    j_read_stdin();
    let root = j_parse();
    let nt = j_len(root);
    let t = 0;
    let cases = 0;
    while t < nt fuel ST_CASES {
        let test = j_val(root, t);
        st_name = j_key(root, t);
        let net = j_get(test, BK_NETWORK);
        st_bt = net;
        let ok = net != 0 && bt_network(net);
        if count {
            if ok {
                cases = cases + 1;
            }
        } else if ok == 0 {
            st_head(2);
            put(' ');
            bt_msg(BE_NETWORK);
            st_end();
            bt_skip = bt_skip + 1;
        } else {
            bt_run_test(test);
        }
        t = t + 1;
    }
    if count {
        put_s('C', 'O', 'U', 'N');
        put_s('T', ' ', 0, 0);
        put_num(cases);
        put('\n');
        flush();
        return 0;
    }
    if bt_mode_mut {
        put_s('M', 'U', 'T', 'A');
        put_s('N', 'T', 'S', ' ');
        put_num(bt_mkill);
        put('/');
        put_num(bt_mtot);
        put('
');
    }
    put_s('T', 'O', 'T', 'A');
    put_s('L', ' ', 0, 0);
    put_num(bt_pass);
    put(' ');
    put_num(bt_fail);
    put(' ');
    put_num(bt_skip);
    put('\n');
    flush();
    return 0;
}

// ---- mutants (argv[1] = mutants) ----
// After a test passes, its last valid block is re-encoded with one field
// broken and imported on its parent again: every BM_ mutant below must be
// rejected, and the ones from BM_ACCEPT on (changes that leave the block
// valid) accepted. "MUTANT <network> <name> <id> ok" per mutant; a surviving
// or wrongly rejected one is a FAIL line ("mutant <id> accepted|rejected").

const BM_N = 25;
const BM_ACCEPT = 23;       // 23: extra data of 32 bytes; 24: gas limit up by adj - 1 (no txs)
var bt_mode_mut: u64;
var bt_mbuf: u64;           // the mutant block (mmap'd)
@range(140737488355328) var bt_mbase: u64;          // the last valid block's header record
@range(140737488355328) var bt_mzero: u64;          // 40 zero bytes (extra data)
var bt_mkill: u64;
var bt_mtot: u64;

// Encodes header record h (its first nf fields) at out; returns the length.
fn bt_hencode(h: u64, nf: u64, out: u64) -> u64 {
    let pay = out + 16;
    let p = pay;
    let i = 0;
    let t = bt_b + 1536;
    while i < nf fuel 32 {
        let ho = bt_hash_off(i);
        if ho != 0 {
            p = p + rlp_put_bytes(p, h + ho - 1, 32);
        } else if i == 2 {
            p = p + rlp_put_bytes(p, h + H_COINBASE, 20);
        } else if i == 6 {
            p = p + rlp_put_bytes(p, h + H_BLOOM, 256);
        } else if i == 7 {
            w_to_be(t, 0, h + H_DIFF);
            p = p + rlp_put_uint_be(p, t, 32);
        } else if i == 15 {
            w_to_be(t, 0, h + H_BASEFEE);
            p = p + rlp_put_uint_be(p, t, 32);
        } else if i == 12 {
            p = p + rlp_put_bytes(p, load64(h + H_EXTRA), load64(h + H_EXTRALEN));
        } else if i == 14 {
            p = p + rlp_put_bytes(p, h + H_NONCE, 8);
        } else if i == 8 {
            p = p + rlp_put_u64(p, load64(h + H_NUMBER));
        } else if i == 9 {
            p = p + rlp_put_u64(p, load64(h + H_GASLIMIT));
        } else if i == 10 {
            p = p + rlp_put_u64(p, load64(h + H_GASUSED));
        } else if i == 11 {
            p = p + rlp_put_u64(p, load64(h + H_TIME));
        } else if i == 17 {
            p = p + rlp_put_u64(p, load64(h + H_BLOBUSED));
        } else if i == 18 {
            p = p + rlp_put_u64(p, load64(h + H_EXCESS));
        } else {
            p = p + rlp_put_bytes(p, h + H_PARENT, 32);   // an extra hash field
        }
        i = i + 1;
    }
    let n = p - pay;
    let hl = rlp_put_hdr(out, 0xc0, n);
    rlp_copy(out + hl, pay, n);
    return hl + n;
}

// Back to the state after accepted block k - 1 (genesis for k = 0).
fn bt_to_block(k: u64) -> u64 {
    bt_genesis();
    let a = 0;
    while a < k fuel BT_MAXBLK {
        bt_import(load64(bt_acc + 8 * a), load64(bt_accl + 8 * a));
        a = a + 1;
    }
    bt_dirty = 0;
    return 0;
}

// Builds mutant m of the last valid block [p, p + n) at bt_mbuf; returns
// its length, or 0 when m does not apply to this block.
fn bt_mutant(m: u64, p: u64, n: u64, f: u64) -> u64 {
    let h = bt_cur;
    rlp_copy(h, bt_mbase, H_SIZE);
    let nf = load64(h + H_NF);
    let pgl = load64(bt_head + H_GASLIMIT);
    if m == 0 { store8(h + H_PARENT + 31, load8(h + H_PARENT + 31) ^ 1); }
    if m == 1 { store8(h + H_OMMERS + 31, load8(h + H_OMMERS + 31) ^ 1); }
    if m == 2 { store8(h + H_STATE + 31, load8(h + H_STATE + 31) ^ 1); }
    if m == 3 { store8(h + H_TXROOT + 31, load8(h + H_TXROOT + 31) ^ 1); }
    if m == 4 { store8(h + H_RCPT + 31, load8(h + H_RCPT + 31) ^ 1); }
    if m == 5 { store8(h + H_BLOOM, load8(h + H_BLOOM) ^ 0x80); }
    if m == 6 { w_set64(h + H_DIFF, 1); }
    if m == 7 { store64(h + H_NUMBER, load64(h + H_NUMBER) + 1); }
    if m == 8 { store64(h + H_GASLIMIT, pgl + pgl / 1024); }
    if m == 9 { store64(h + H_GASLIMIT, pgl - pgl / 1024); }
    if m == 10 { store64(h + H_GASUSED, load64(h + H_GASUSED) + 1); }
    if m == 11 { store64(h + H_TIME, load64(bt_head + H_TIME)); }
    if m == 12 {
        store64(h + H_EXTRA, bt_mzero);
        store64(h + H_EXTRALEN, 33);
    }
    if m == 13 { store8(h + H_NONCE + 7, 1); }
    if m == 14 {
        let one = bt_tw(4);
        w_set64(one, 1);
        w_add(h + H_BASEFEE, h + H_BASEFEE, one);
    }
    if m == 15 { store8(h + H_WROOT + 31, load8(h + H_WROOT + 31) ^ 1); }
    if m == 16 { store64(h + H_BLOBUSED, load64(h + H_BLOBUSED) + BT_GAS_PER_BLOB); }
    if m == 17 { store64(h + H_EXCESS, load64(h + H_EXCESS) + 1); }
    if m == 18 {
        if f < BF_PRAGUE {
            return 0;
        }
        store8(h + H_REQ + 31, load8(h + H_REQ + 31) ^ 1);
    }
    if m == 19 { nf = nf - 1; }
    if m == 20 { nf = nf + 1; }
    if m == 23 {
        if f >= BF_OSAKA && n + 33 > BT_MAX_RLP_BLOCK {
            return 0;                // at the EIP-7934 limit 32 more bytes make it invalid
        }
        store64(h + H_EXTRA, bt_mzero);
        store64(h + H_EXTRALEN, 32);
    }
    if m == 24 {
        if bt_txs != bt_txe {
            return 0;
        }
        store64(h + H_GASLIMIT, pgl + pgl / 1024 - 1);
    }
    // the body after the header: [txs, ommers, withdrawals] as they were
    rlp_list(p, p + n);
    let bs = rd_off;
    let rest = bs + load64(bt_mbase + H_RAWLEN);
    let rl = p + n - rest;
    let out = bt_mbuf + 16;
    let q = out;
    q = q + bt_hencode(h, nf, q);
    if m == 21 {
        // one ommer: the parent's header
        let tl = bt_txe - bt_txs;
        let th = rlp_put_hdr_len(tl);
        rlp_copy(q, bt_txs - th, th + tl);
        q = q + th + tl;
        let ol = load64(bt_head + H_RAWLEN);
        q = q + rlp_put_hdr(q, 0xc0, ol);
        q = q + rlp_copy(q, load64(bt_head + H_RAW), ol);
        let wl = bt_wde - bt_wds;
        let wh = rlp_put_hdr_len(wl);
        q = q + rlp_copy(q, bt_wds - wh, wh + wl);
    } else if m == 22 {
        // no withdrawals list
        rl = bt_wds - rlp_put_hdr_len(bt_wde - bt_wds) - rest;
        q = q + rlp_copy(q, rest, rl);
    } else {
        q = q + rlp_copy(q, rest, rl);
    }
    let bl = q - out;
    let hl = rlp_put_hdr_len(bl);
    let start = out - hl;
    rlp_put_hdr(start, 0xc0, bl);
    // callers read the block at bt_mbuf + 16 - hl: keep it in bt_t
    bt_mstart = start;
    return hl + bl;
}

var bt_mstart: u64;

fn bt_mutants() -> u64 {
    if bt_nacc == 0 {
        return 0;
    }
    let last = bt_nacc - 1;
    let p = load64(bt_acc + 8 * last);
    let n = load64(bt_accl + 8 * last);
    bt_to_block(last);
    bt_decode(p, n);
    rlp_copy(bt_mbase, bt_cur, H_SIZE);
    let f = bt_fork_at(load64(bt_mbase + H_TIME));
    let txs = bt_txs;
    let txe = bt_txe;
    let wds = bt_wds;
    let wde = bt_wde;
    let m = 0;
    while m < BM_N fuel 64 {
        bt_txs = txs;
        bt_txe = txe;
        bt_wds = wds;
        bt_wde = wde;
        let ml = bt_mutant(m, p, n, f);
        if ml != 0 {
            bt_mtot = bt_mtot + 1;
            let bad = bt_import(bt_mstart, ml);
            let want_bad = m < BM_ACCEPT;
            if bad == want_bad {
                bt_mkill = bt_mkill + 1;
                put_s('M', 'U', 'T', 'A');
                put_s('N', 'T', ' ', 0);
                j_put_str(st_bt);
                put(' ');
                st_put_name();
                put(' ');
                put_num(m);
                put_s(' ', 'o', 'k', 0);
                st_end();
            } else {
                st_head(1);
                put_s(' ', 'm', 'u', 't');
                put_s('a', 'n', 't', ' ');
                put_num(m);
                if bad {
                    put_s(' ', 'r', 'e', 'j');
                    put_s('e', 'c', 't', 'e');
                    put_s('d', ' ', 0, 0);
                    bt_msg(bt_err);
                } else {
                    put_s(' ', 'a', 'c', 'c');
                    put_s('e', 'p', 't', 'e');
                    put('d');
                }
                st_end();
                bt_fail = bt_fail + 1;
            }
            if bt_dirty || bad == 0 {
                bt_to_block(last);
            }
        }
        m = m + 1;
    }
    return 0;
}

@legacy;
