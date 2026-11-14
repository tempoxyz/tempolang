// spf assemble.tl: the canonical header of an executed zone block, as
// tempo_evm::TempoBlockAssembler::assemble_block (tempo 446e948e crates/evm/src/assemble.rs)
// over reth's EthBlockAssembler (crates/ethereum/evm/src/build.rs) builds it in
// zone_spf::prove_zone_batch. Owner: driver+assembly lane. Pure. Prefix sa_.
//
//   sa_init()                                one-time scratch (spf.tl's sp_init calls it)
//   sa_assemble(i, parent, state_root, out) -> 0 / 1
//       out (a header.tl record) = the header of block i on top of the header record
//       parent, after zevm_execute_block(i) succeeded and zst_state_root gave state_root.
//   sa_ordered_root(kind, n, out32)          ordered trie root (keys rlp(k)) of the n
//       items: transactions zevm_tx_addr(k) (kind 0) or the receipt encodings sa_receipts
//       built (kind 1): alloy's ordered_trie_root_with_encoder (calculate_transaction_root /
//       calculate_receipt_root)
//   sa_receipts(n)                           receipt k = EIP-2718 ReceiptWithBloom of
//       (zevm_rcpt_type, zevm_rcpt_success, zevm_rcpt_cumgas, zevm_rcpt_logs_addr/_len):
//       [type byte unless legacy] rlp([success, cumulative_gas_used, bloom, logs]); the
//       block's logs bloom = OR of the receipt blooms (alloy m3_2048 over address and topics)
//   sa_abi_count(addr, len)                  the length of an abi.encode(T[]) array
//
// The EVM environment the assembler reads is the one ZoneEvmConfig::next_evm_env builds:
// number = parent.number + 1, timestamp = block.timestamp, beneficiary = block.beneficiary,
// basefee = 0 (ZoneChainSpec::next_block_base_fee), gas_limit = parent.gas_limit,
// difficulty = 0, prevrandao = Some(0) when Paris is active at the number (else None),
// timestamp_millis_part = block.timestamp_millis_part. The execution context is the SPF's
// next_block_execution_context: parent_hash = block.parent_hash, parent_beacon_block_root =
// Some(0) when Cancun is active at the timestamp, withdrawals = Some([]) when Shanghai is,
// empty extra data, no slot number, general / shared gas limits 0, no consensus context.

const SA_DATA_GAS_PER_BLOB = 131072;
const SA_STACK = 268435456;      // node-encoding scratch (256 MiB of address space)

var sa_ready: u64;
var sa_keys: u64;     // per sorted position: nibble count (u64) then 24 nibble bytes
var sa_idx: u64;      // per sorted position: the item index
var sa_cap: u64;      // positions allocated
var sa_stk: u64;      // scratch base
var sa_sp: u64;       // scratch top
var sa_kind: u64;
var sa_nstart: u64;   // the last node encoding sa_node wrote
var sa_nlen: u64;
var sa_tmp: u64;      // 64 bytes

var sa_rc_tab: u64;   // receipt encodings of the block: pair table (addr, len)
var sa_rc_cap: u64;
var sa_rc_heap: u64;
var sa_bloom: u64;    // the block's logs bloom (256 bytes)
var sa_rbloom: u64;   // one receipt's bloom

const SA_RC_HEAP = 1073741824;   // receipt encodings of one block (address space)

var sa_empty_root: [u8; 32];
var sa_empty_ommers: [u8; 32];

fn sa_init() -> u64 {
    if sa_ready == 1 {
        return 0;
    }
    sa_ready = 1;
    sa_stk = arena_alloc(SA_STACK);
    sa_tmp = arena_alloc(64);
    sa_cap = 0;
    sa_rc_cap = 0;
    sa_rc_heap = arena_alloc(SA_RC_HEAP);
    sa_bloom = arena_alloc(256);
    sa_rbloom = arena_alloc(256);
    // keccak(rlp("")) = EMPTY_ROOT_HASH, keccak(rlp([])) = EMPTY_OMMER_ROOT_HASH
    store8(sa_tmp, 0x80);
    keccak256(sa_tmp, 1, bufaddr(sa_empty_root));
    store8(sa_tmp, 0xc0);
    keccak256(sa_tmp, 1, bufaddr(sa_empty_ommers));
    return 0;
}

// ---- RLP writers (at p, returning the bytes written) ----

fn sa_be_len(v: u64) -> u64 {
    let n = 0;
    while v > 0 fuel 9 {
        n = n + 1;
        v = v >> 8;
    }
    return n;
}

fn sa_put_be(p: u64, v: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 8 {
        store8(p + i, (v >> (8 * (n - 1 - i))) & 255);
        i = i + 1;
    }
    return n;
}

// The header of a string (base 0x80) or list (base 0xc0) of payload length len.
fn sa_hdr_len(len: u64) -> u64 {
    if len <= 55 {
        return 1;
    }
    return 1 + sa_be_len(len);
}

fn sa_put_hdr(p: u64, base: u64, len: u64) -> u64 {
    if len <= 55 {
        store8(p, base + len);
        return 1;
    }
    let n = sa_be_len(len);
    store8(p, base + 55 + n);
    sa_put_be(p + 1, len, n);
    return 1 + n;
}

fn sa_put_str(p: u64, src: u64, n: u64) -> u64 {
    if n == 1 && load8(src) < 0x80 {
        store8(p, load8(src));
        return 1;
    }
    let h = sa_put_hdr(p, 0x80, n);
    sp_copy(p + h, src, n);
    return h + n;
}

// ---- the ordered trie ----

// Item k (kind 0 transactions, 1 receipts) of the block just executed.
fn sa_item(k: u64) -> u64 {
    if sa_kind == 0 {
        return zevm_tx_addr(k);
    }
    return load64(sa_rc_tab + 16 * k);
}

fn sa_item_len(k: u64) -> u64 {
    if sa_kind == 0 {
        return zevm_tx_len(k);
    }
    return load64(sa_rc_tab + 16 * k + 8);
}

fn sa_key(pos: u64) -> u64 {
    return sa_keys + 32 * pos;
}

// Nibble j of the key at sorted position pos.
fn sa_nib(pos: u64, j: u64) -> u64 {
    return load8(sa_key(pos) + 8 + j);
}

fn sa_nlen_of(pos: u64) -> u64 {
    return load64(sa_key(pos));
}

// The key rlp(k) as nibbles at position pos.
fn sa_set_key(pos: u64, k: u64) -> u64 {
    let a = sa_key(pos);
    let b = sa_tmp;
    let n = 0;
    if k == 0 {
        store8(b, 0x80);
        n = 1;
    } else if k < 128 {
        store8(b, k);
        n = 1;
    } else {
        let l = sa_be_len(k);
        store8(b, 0x80 + l);
        sa_put_be(b + 1, k, l);
        n = 1 + l;
    }
    store64(a, 2 * n);
    let i = 0;
    while i < n fuel 9 {
        store8(a + 8 + 2 * i, load8(b + i) >> 4);
        store8(a + 8 + 2 * i + 1, load8(b + i) & 15);
        i = i + 1;
    }
    store64(sa_idx + 8 * pos, k);
    return 0;
}

// Hex-prefix encoding of the nibbles [from, to) of the key at pos, as an RLP string at p.
fn sa_put_hp(p: u64, pos: u64, from: u64, to: u64, leaf: u64) -> u64 {
    let n = to - from;
    let b = sa_tmp;
    let flag = 0;
    if leaf == 1 {
        flag = 2;
    }
    let o = 0;
    let j = from;
    if n % 2 == 1 {
        store8(b, ((flag + 1) << 4) | sa_nib(pos, from));
        j = from + 1;
    } else {
        store8(b, flag << 4);
    }
    o = 1;
    while j < to fuel 32 {
        store8(b + o, (sa_nib(pos, j) << 4) | sa_nib(pos, j + 1));
        o = o + 1;
        j = j + 2;
    }
    return sa_put_str(p, b, o);
}

// Writes the encoding of the node over sorted positions [lo, hi) at nibble depth d on the
// scratch stack: sa_nstart / sa_nlen. The stack top ends just past it.
fn sa_node(lo: u64, hi: u64, d: u64) -> u64 {
    let start = sa_sp;
    let pay = start + 9;
    let o = 0;
    if hi - lo == 1 {
        // leaf: [hp(rest, leaf), value]
        let k = load64(sa_idx + 8 * lo);
        o = sa_put_hp(pay, lo, d, sa_nlen_of(lo), 1);
        o = o + sa_put_str(pay + o, sa_item(k), sa_item_len(k));
    } else {
        // the common prefix of the first and last keys (sorted) from d
        let cp = d;
        let m = sa_nlen_of(lo);
        if sa_nlen_of(hi - 1) < m {
            m = sa_nlen_of(hi - 1);
        }
        while cp < m && sa_nib(lo, cp) == sa_nib(hi - 1, cp) fuel 32 {
            cp = cp + 1;
        }
        if cp > d {
            // extension: [hp(prefix), child]
            o = sa_put_hp(pay, lo, d, cp, 0);
            sa_sp = pay + o + 40;
            o = o + sa_ref(lo, hi, cp, pay + o);
        } else {
            // branch: 16 children, then the (absent) value
            sa_sp = pay + 17 * 33 + 64;
            let p = lo;
            let c = 0;
            while c < 16 fuel 16 {
                let q = p;
                while q < hi && sa_nib(q, d) == c fuel 1099511627776 {
                    q = q + 1;
                }
                if q > p {
                    o = o + sa_ref(p, q, d + 1, pay + o);
                } else {
                    store8(pay + o, 0x80);
                    o = o + 1;
                }
                p = q;
                c = c + 1;
            }
            store8(pay + o, 0x80);
            o = o + 1;
        }
    }
    let h = sa_hdr_len(o);
    sa_put_hdr(pay - h, 0xc0, o);
    sa_nstart = pay - h;
    sa_nlen = o + h;
    sa_sp = pay + o;
    return 0;
}

// The reference to the node over [lo, hi) at depth d, written at dst: the node itself when
// its encoding is under 32 bytes, else 0xa0 || keccak(node). Returns its length.
fn sa_ref(lo: u64, hi: u64, d: u64, dst: u64) -> u64 {
    let save = sa_sp;
    sa_node(lo, hi, d);
    let n = sa_nlen;
    if n < 32 {
        sp_copy(dst, sa_nstart, n);
    } else {
        keccak256(sa_nstart, n, dst + 1);
        store8(dst, 0xa0);
        n = 33;
    }
    sa_sp = save;
    return n;
}

fn sa_ordered_root(kind: u64, n: u64, out: u64) -> u64 {
    if n == 0 {
        sp_copy(out, bufaddr(sa_empty_root), 32);
        return 0;
    }
    if n > sa_cap {
        sa_cap = n + 64;
        sa_keys = arena_alloc(32 * sa_cap);
        sa_idx = arena_alloc(8 * sa_cap);
    }
    sa_kind = kind;
    // sorted rlp(k): 1..127, then 0 (0x80), then 128.. (0x81 .., 0x82 .., numeric order)
    let pos = 0;
    let k = 1;
    while k < n && k < 128 fuel 128 {
        sa_set_key(pos, k);
        pos = pos + 1;
        k = k + 1;
    }
    sa_set_key(pos, 0);
    pos = pos + 1;
    k = 128;
    while k < n fuel 1099511627776 {
        sa_set_key(pos, k);
        pos = pos + 1;
        k = k + 1;
    }
    sa_sp = sa_stk;
    sa_node(0, n, 0);
    keccak256(sa_nstart, sa_nlen, out);
    return 0;
}

// ---- receipts and blooms ----

// bloom |= m3_2048(keccak(x)) for the n bytes at p.
fn sa_bloom_add(bl: u64, p: u64, n: u64) -> u64 {
    keccak256(p, n, sa_tmp);
    let i = 0;
    while i < 6 fuel 3 {
        let bit = ((load8(sa_tmp + i) << 8) | load8(sa_tmp + i + 1)) & 2047;
        let at = bl + 255 - bit / 8;
        store8(at, load8(at) | (1 << (bit % 8)));
        i = i + 2;
    }
    return 0;
}

// The bloom of an RLP list of logs [[address, [topics...], data], ...] at (p, n), into bl.
// 0 ok / 1 when the list is not well formed.
fn sa_logs_bloom(p: u64, n: u64, bl: u64) -> u64 {
    sp_zero(bl, 256);
    let lim = p + n;
    if rlp_hdr(p, lim) != 0 || rd_list == 0 || rd_end != lim {
        return 1;
    }
    let q = rd_off;
    let end = rd_off + rd_len;
    while q < end fuel 1099511627776 {
        if rlp_hdr(q, end) != 0 || rd_list == 0 {
            return 1;
        }
        let next = rd_end;
        let le = rd_off + rd_len;
        if rlp_hdr(rd_off, le) != 0 || rd_list == 1 {
            return 1;
        }
        sa_bloom_add(bl, rd_off, rd_len);
        if rlp_hdr(rd_end, le) != 0 || rd_list == 0 {
            return 1;
        }
        let t = rd_off;
        let te = rd_off + rd_len;
        while t < te fuel 1048576 {
            if rlp_hdr(t, te) != 0 || rd_list == 1 {
                return 1;
            }
            sa_bloom_add(bl, rd_off, rd_len);
            t = rd_end;
        }
        q = next;
    }
    return 0;
}

// An RLP u64 at p.
fn sa_put_u64(p: u64, v: u64) -> u64 {
    if v == 0 {
        store8(p, 0x80);
        return 1;
    }
    if v < 0x80 {
        store8(p, v);
        return 1;
    }
    let n = sa_be_len(v);
    store8(p, 0x80 + n);
    sa_put_be(p + 1, v, n);
    return 1 + n;
}

fn sa_receipts(n: u64) -> u64 {
    if n > sa_rc_cap {
        sa_rc_cap = n + 64;
        sa_rc_tab = arena_alloc(16 * sa_rc_cap);
    }
    sp_zero(sa_bloom, 256);
    let hp = sa_rc_heap;
    let k = 0;
    while k < n fuel 1099511627776 {
        let la = zevm_rcpt_logs_addr(k);
        let ll = zevm_rcpt_logs_len(k);
        if sa_logs_bloom(la, ll, sa_rbloom) != 0 {
            return 1;
        }
        let i = 0;
        while i < 256 fuel 256 {
            store8(sa_bloom + i, load8(sa_bloom + i) | load8(sa_rbloom + i));
            i = i + 1;
        }
        // payload: success, cumulative gas, bloom, logs
        let ok = 0x80;
        if zevm_rcpt_success(k) != 0 {
            ok = 1;
        }
        let gl = sa_put_u64(sa_tmp + 8, zevm_rcpt_cumgas(k));
        let plen = 1 + gl + 3 + 256 + ll;
        let start = hp;
        let ty = zevm_rcpt_type(k);
        if ty != 0 {
            store8(hp, ty);
            hp = hp + 1;
        }
        hp = hp + sa_put_hdr(hp, 0xc0, plen);
        store8(hp, ok);
        hp = hp + 1;
        sp_copy(hp, sa_tmp + 8, gl);
        hp = hp + gl;
        store8(hp, 0xb9);
        store8(hp + 1, 1);
        store8(hp + 2, 0);
        sp_copy(hp + 3, sa_rbloom, 256);
        hp = hp + 259;
        sp_copy(hp, la, ll);
        hp = hp + ll;
        store64(sa_rc_tab + 16 * k, start);
        store64(sa_rc_tab + 16 * k + 8, hp - start);
        k = k + 1;
    }
    return 0;
}

// ---- abi.encode(T[]) ----

fn sa_abi_count(addr: u64, len: u64) -> u64 {
    if len < 64 {
        return 0;
    }
    return sp_be_low64(addr + 32);
}

// ---- excess blob gas (alloy_eips BlobParams::next_block_excess_blob_gas_osaka) ----

var sa_hi: u64;

// a * b as 128 bits: low half returned, high half in sa_hi.
fn sa_mul128(a: u64, b: u64) -> u64 {
    let m = 4294967295;
    let a0 = a & m;
    let a1 = a >> 32;
    let b0 = b & m;
    let b1 = b >> 32;
    let p00 = a0 * b0;
    let p01 = a0 * b1;
    let p10 = a1 * b0;
    let p11 = a1 * b1;
    let mid = (p00 >> 32) + (p01 & m) + (p10 & m);
    sa_hi = p11 + (p01 >> 32) + (p10 >> 32) + (mid >> 32);
    return (p00 & m) | ((mid & m) << 32);
}

// eip4844::fake_exponential(min_blob_fee, excess, update_fraction) of the 64-byte blob
// params record bp (BlobParams::calc_blob_fee): the u128 result in sa_fee_lo / sa_fee_hi,
// u128::MAX when it does not fit (alloy saturates). alloy works in U512; with an
// update_fraction below 2^64 (every chain spec) 256 bits overflow only once the result is
// past u128, so 256-bit limbs give the same answer. A larger fraction traps (rt_fatal 120).
var sa_fee_lo: u64;
var sa_fee_hi: u64;
var sa_acc: [u8; 32];
var sa_out: [u8; 32];
var sa_q: [u8; 32];

// x[0..4) *= m; 1 when the product overflows 256 bits.
fn sa_mul256(x: u64, m: u64) -> u64 {
    let carry = 0;
    let k = 0;
    while k < 4 fuel 4 {
        let lo = sa_mul128(load64(x + 8 * k), m);
        let hi = sa_hi;
        let s = wadd(lo, carry);
        if s < lo {
            hi = hi + 1;
        }
        store64(x + 8 * k, s);
        carry = hi;
        k = k + 1;
    }
    return carry != 0;
}

// d[0..4) += a[0..4); 1 on carry out.
fn sa_add256(d: u64, a: u64) -> u64 {
    let c = 0;
    let k = 0;
    while k < 4 fuel 4 {
        let x = load64(d + 8 * k);
        let s = wadd(x, load64(a + 8 * k));
        let c1 = s < x;
        let s2 = wadd(s, c);
        let c2 = s2 < s;
        store64(d + 8 * k, s2);
        c = c1 | c2;
        k = k + 1;
    }
    return c;
}

fn sa_is_zero256(x: u64) -> u64 {
    return load64(x) == 0 && load64(x + 8) == 0 && load64(x + 16) == 0 && load64(x + 24) == 0;
}

// x[0..4) /= (hi:lo), a non-zero 128-bit divisor (bitwise long division).
fn sa_div256(x: u64, lo: u64, hi: u64) -> u64 {
    let q = bufaddr(sa_q);
    store64(q, 0);
    store64(q + 8, 0);
    store64(q + 16, 0);
    store64(q + 24, 0);
    let rlo = 0;
    let rhi = 0;
    let b = 256;
    while b > 0 fuel 256 {
        b = b - 1;
        let bit = (load64(x + 8 * (b / 64)) >> (b % 64)) & 1;
        let top = rhi >> 63;
        rhi = (rhi << 1) | (rlo >> 63);
        rlo = (rlo << 1) | bit;
        if top == 1 || rhi > hi || (rhi == hi && rlo >= lo) {
            let nlo = wsub(rlo, lo);
            let borrow = rlo < lo;
            rhi = wsub(wsub(rhi, hi), borrow);
            rlo = nlo;
            store64(q + 8 * (b / 64), load64(q + 8 * (b / 64)) | (1 << (b % 64)));
        }
    }
    store64(x, load64(q));
    store64(x + 8, load64(q + 8));
    store64(x + 16, load64(q + 16));
    store64(x + 24, load64(q + 24));
    return 0;
}

fn sa_blob_fee(bp: u64, excess: u64) -> u64 {
    if load64(bp + SCFG_BP_FRACTION_HI) != 0 {
        rt_fatal(120);
    }
    let den = load64(bp + SCFG_BP_FRACTION);
    if den == 0 {
        rt_fatal(121);                   // alloy asserts denominator != 0
    }
    let acc = bufaddr(sa_acc);
    let out = bufaddr(sa_out);
    store64(acc, load64(bp + SCFG_BP_MIN_FEE));
    store64(acc + 8, load64(bp + SCFG_BP_MIN_FEE_HI));
    store64(acc + 16, 0);
    store64(acc + 24, 0);
    sa_mul256(acc, den);
    store64(out, 0);
    store64(out + 8, 0);
    store64(out + 16, 0);
    store64(out + 24, 0);
    let i = 1;
    let sat = 0;
    while sa_is_zero256(acc) == 0 fuel 1099511627776 {
        if sa_add256(out, acc) {
            sat = 1;
            break;
        }
        if sa_mul256(acc, excess) {
            sat = 1;
            break;
        }
        let dlo = sa_mul128(den, i);
        sa_div256(acc, dlo, sa_hi);
        i = i + 1;
    }
    if sat == 0 {
        sa_div256(out, den, 0);
        if load64(out + 16) == 0 && load64(out + 24) == 0 {
            sa_fee_lo = load64(out);
            sa_fee_hi = load64(out + 8);
            return 0;
        }
    }
    sa_fee_lo = 0xffffffffffffffff;
    sa_fee_hi = 0xffffffffffffffff;
    return 0;
}

// BlobParams::next_block_excess_blob_gas_osaka (u64 arithmetic wraps, as in a release build).
fn sa_next_excess(bp: u64, excess: u64, used: u64, base_fee: u64) -> u64 {
    let next = wadd(excess, used);
    let target = wmul(load64(bp + SCFG_BP_TARGET), SA_DATA_GAS_PER_BLOB);
    if next < target {
        return 0;
    }
    // blob_base_cost * base_fee > DATA_GAS_PER_BLOB * calc_blob_fee(excess), in 256 bits
    let llo = sa_mul128(load64(bp + SCFG_BP_BASE_COST), base_fee);
    let lhi = sa_hi;
    sa_blob_fee(bp, excess);
    let r = bufaddr(sa_acc);
    store64(r, sa_fee_lo);
    store64(r + 8, sa_fee_hi);
    store64(r + 16, 0);
    store64(r + 24, 0);
    sa_mul256(r, SA_DATA_GAS_PER_BLOB);
    let gt = 0;
    if load64(r + 16) == 0 && load64(r + 24) == 0 {
        let rlo = load64(r);
        let rhi = load64(r + 8);
        gt = lhi > rhi || (lhi == rhi && llo > rlo);
    }
    if gt == 1 {
        let mx = load64(bp + SCFG_BP_MAX);
        return wadd(excess, wmul(used, wsub(mx, load64(bp + SCFG_BP_TARGET))) / mx);
    }
    return next - target;
}

// ---- requests_hash (alloy_eips Requests::requests_hash) ----

var sa_req_order: [u64; 256];

fn sa_requests_hash(out: u64) -> u64 {
    let n = zevm_nreq();
    let m = 0;
    let k = 0;
    // keep the requests longer than their type byte, stably sorted by type byte
    while k < n && m < 256 fuel 1048576 {
        if zevm_req_len(k) > 1 {
            let j = m;
            while j > 0 && load8(zevm_req_addr(sa_req_order[j - 1])) > load8(zevm_req_addr(k)) fuel 256 {
                sa_req_order[j] = sa_req_order[j - 1];
                j = j - 1;
            }
            sa_req_order[j] = k;
            m = m + 1;
        }
        k = k + 1;
    }
    let digests = arena_alloc(32 * m + 32);
    k = 0;
    while k < m fuel 256 {
        sha256_to(zevm_req_addr(sa_req_order[k]), zevm_req_len(sa_req_order[k]), digests + 32 * k);
        k = k + 1;
    }
    sha256_to(digests, 32 * m, out);
    return 0;
}

// ---- the header ----

fn sa_assemble(i: u64, parent: u64, state_root: u64, out: u64) -> u64 {
    let b = spi_blk(i);
    let ts = load64(b + 8 * SPI_B_TIMESTAMP);
    let number = load64(parent + SH_NUMBER) + 1;
    sp_zero(out, SH_SIZE);
    let flags = 0;
    sp_copy(out + SH_PARENT_HASH, load64(b + 8 * SPI_B_PARENT_HASH), 32);
    sp_copy(out + SH_OMMERS_HASH, bufaddr(sa_empty_ommers), 32);
    sp_copy(out + SH_BENEFICIARY, load64(b + 8 * SPI_B_BENEFICIARY), 20);
    sp_copy(out + SH_STATE_ROOT, state_root, 32);
    sa_ordered_root(0, zevm_ntx(), out + SH_TX_ROOT);
    if sa_receipts(zevm_ntx()) != 0 {
        return 1;
    }
    sa_ordered_root(1, zevm_ntx(), out + SH_RECEIPTS_ROOT);
    sp_copy(out + SH_BLOOM, sa_bloom, 256);
    if scfg_eth_at_ts(SCFG_SHANGHAI, ts) == 1 {
        sp_copy(out + SH_WITHDRAWALS_ROOT, bufaddr(sa_empty_root), 32);
        flags = flags | SH_HAS_WITHDRAWALS_ROOT;
    }
    store64(out + SH_TIMESTAMP, ts);
    // mix_hash = prevrandao.unwrap_or_default() = 0; nonce = BEACON_NONCE = 0; difficulty 0
    if scfg_eth_at_block(SCFG_LONDON, number) == 1 {
        store64(out + SH_BASE_FEE, 0);
        flags = flags | SH_HAS_BASE_FEE;
    }
    store64(out + SH_NUMBER, number);
    store64(out + SH_GAS_LIMIT, load64(parent + SH_GAS_LIMIT));
    store64(out + SH_GAS_USED, zevm_gas_used());
    store64(out + SH_EXTRA_LEN, 0);
    if scfg_eth_at_ts(SCFG_CANCUN, ts) == 1 {
        flags = flags | SH_HAS_PARENT_BEACON_ROOT | SH_HAS_BLOB_GAS_USED;
        store64(out + SH_BLOB_GAS_USED, zevm_blob_gas_used());
        let pf = load64(parent + SH_FLAGS);
        if scfg_eth_at_ts(SCFG_CANCUN, load64(parent + SH_TIMESTAMP)) == 1 {
            let bp = scfg_blob_params(ts);
            let need = SH_HAS_EXCESS_BLOB_GAS | SH_HAS_BLOB_GAS_USED | SH_HAS_BASE_FEE;
            if bp != 0 && (pf & need) == need {
                store64(out + SH_EXCESS_BLOB_GAS, sa_next_excess(bp, load64(parent + SH_EXCESS_BLOB_GAS), load64(parent + SH_BLOB_GAS_USED), load64(parent + SH_BASE_FEE)));
                flags = flags | SH_HAS_EXCESS_BLOB_GAS;
            }
        } else {
            // BlobParams::cancun().next_block_excess_blob_gas_osaka(0, 0, 0) = 0
            store64(out + SH_EXCESS_BLOB_GAS, 0);
            flags = flags | SH_HAS_EXCESS_BLOB_GAS;
        }
    }
    if scfg_eth_at_ts(SCFG_PRAGUE, ts) == 1 {
        sa_requests_hash(out + SH_REQUESTS_HASH);
        flags = flags | SH_HAS_REQUESTS_HASH;
    }
    // TempoHeader: general_gas_limit 0, shared_gas_limit 0, no consensus context
    store64(out + SH_MILLIS, load64(b + 8 * SPI_B_MILLIS));
    store64(out + SH_FLAGS, flags);
    return 0;
}
@legacy;
