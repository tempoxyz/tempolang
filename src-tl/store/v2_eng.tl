// v2_eng.tl: store/eng.tl's API over datadir v2 (store/v2.tl), for the
// datadir tool (store/drivers/datadir_tool.tl, built over v2 by
// scripts/harness/build-datadir.sh V2=1). It links in place of eng.tl, so
// the tool's commands (init, import, regenesis, meta, put-lines,
// get-account, set-meta) run unchanged on a v2 datadir; the node binds v2
// directly (node/state_disk2.tl). Differences from eng.tl:
//   - import: eng_bulk_dump (store/datadir_import.tl calls it before its
//     serial stream) imports the whole dump with store/v2_import.tl's
//     forked workers; the genesis accounts, slots and codes that follow are
//     staged (a genesis slot the dump also holds keeps the larger value, as
//     datadir v1 and Rust's ETL) and eng_bulk_finish commits them as block 0.
//   - raw slot keys exist only in a datadir with slot preimages
//     (TL_V2_PREIMAGES=1 at create): without them eng_slots_iter refuses
//     (exit 4 with a message) rather than print hashed keys of zero, so
//     db-state and dump-lines need preimages.
// Knobs read from the environment at create/import: TL_V2_PREIMAGES (1:
// keep slot preimages), TL_V2_WORKERS (import workers; default: the CPUs
// this process may use), TL_V2_BUCKET (leaves per bucket; default 512),
// TL_V2_BALANCE (1: evenly split phase 2 by record count),
// TL_V2_CANARY (store/v2_import.tl's canaries, for tests).

use std::bytes;

@deterministic;

const ENG_MMAX = 256;
const V2E_ENVB = 65536;

var v2e_env: [u8; 65536];
var v2e_envpath: [u8; 32] = "/proc/self/environ";
var v2e_envn: u64;
// set once and never cleared (docs/TYPESTATE.md "Machines")
machine V2eOnce {
    Unset, Ready;
    Unset -> Ready;
    Ready -> Ready;
}
var v2e_envdone: V2eOnce;
var v2e_path: [u8; 4096];
var v2e_k: [u8; 32];
var v2e_v: [u8; 32];
var v2e_h: [u8; 32];
// The bulk genesis load: off, or loading from a create (eng_bulk_begin's
// v2_create) until eng_bulk_finish commits it as block 0. A begin does not
// test it first, so a second begin stores Loading again.
machine V2eBulk {
    Off, Loading;
    Off -> Loading;
    Loading -> Off | Loading;
}
var v2e_bulk: V2eBulk;
var v2e_t0: u64;
var v2e_m_raw: [u8; 80] = "datadir v2: this datadir keeps no slot preimages (TL_V2_PREIMAGES=1)\n";

// The environment (tuning knobs read through v2e_getenv).
world v2_eng_os { env: v2e_env_read; }

@trusted("raw syscalls: open(/proc/self/environ, O_RDONLY), read into its own V2E_ENVB-byte v2e_env, close; the bytes read") fn v2e_env_read() -> u64 {
    let fd = syscall6(2, bufaddr(v2e_envpath), 0, 0, 0, 0, 0);
    if slt(fd, 0) == 1 {
        return 0;
    }
    let k = 0;
    let t = 0;
    while t < 64 && k < V2E_ENVB fuel 65 {
        let r = syscall6(0, fd, bufaddr(v2e_env) + k, V2E_ENVB - k, 0, 0, 0);
        if r == 0 || slt(r, 0) == 1 || r > V2E_ENVB - k {
            t = 64;
        } else {
            k = k + r;
        }
        t = t + 1;
    }
    syscall6(3, fd, 0, 0, 0, 0, 0);
    return k;
}

// The decimal value of environment variable name (n bytes with its '='),
// or d when it is absent or not a number.
@span(name, n) fn v2e_getenv(name: u64, n: u64, d: u64) -> u64 {
    if v2e_envdone == V2eOnce.Unset {
        v2e_envn = v2e_env_read();
        v2e_envdone = V2eOnce.Ready;
    }
    let len = v2e_envn;
    if len > V2E_ENVB || n == 0 || n > 64 {
        return d;
    }
    let i = 0;
    while i < len fuel V2E_ENVB {
        // a variable starts at 0 or after a NUL
        if (i == 0 || v2e_env[i - 1] == 0) && len - i > n {
            let j = 0;
            let same = 1;
            while j < n && same == 1 fuel 64 {
                let ix = wadd(i, j);
                if ix >= V2E_ENVB {
                    same = 0;
                } else if v2e_env[ix] != load8(name + j) {
                    same = 0;
                }
                j = j + 1;
            }
            if same == 1 {
                let v = 0;
                let k = i + n;
                let digits = 0;
                while k < len && v2e_env[k] >= '0' && v2e_env[k] <= '9' && digits < 18 fuel 18 {
                    v = wadd(wmul(v, 10), wsub(v2e_env[k], '0'));
                    k = k + 1;
                    digits = digits + 1;
                }
                if digits == 0 {
                    return d;
                }
                return v;
            }
        }
        i = i + 1;
    }
    return d;
}

var v2e_n_pre: [u8; 16] = "TL_V2_PREIMAGES=";
var v2e_n_w: [u8; 16] = "TL_V2_WORKERS=";
var v2e_n_bk: [u8; 16] = "TL_V2_BUCKET=";
var v2e_n_balance: [u8; 16] = "TL_V2_BALANCE=";
var v2e_n_keccak: [u8; 16] = "TL_V2_KECCAK=";
var v2e_n_can: [u8; 16] = "TL_V2_CANARY=";

fn v2e_knobs() -> u64 {
    let b = v2e_getenv(bufaddr(v2e_n_bk), 13, 0);
    if b >= 2 && b <= 65536 {
        v2_config(b);
    }
    return 0;
}

// path NUL-terminated within 4096 bytes into v2e_path: 0, or 7.
fn v2e_cpath(path: u64) -> u64 {
    let i = 0;
    while i < 4095 fuel 4095 {
        let c = load8(path + i);
        v2e_path[i] = c;
        if c == 0 {
            return 0;
        }
        i = i + 1;
    }
    return 7;
}

// eng.tl's codes for v2's: the same numbers (v2.tl follows them).
fn eng_open(path: u64, ram_mib: u64) -> u64 {
    if v2e_cpath(path) != 0 {
        return 7;
    }
    v2e_knobs();
    // a datadir whose Nonce precompile's storage is NDB's (TL_D3_NDB,
    // docs/engine/ndb.md): its owner named, so the open takes the
    // superblock's NDB flag (the owner stays ordinary without it)
    st_keccak256(bufaddr(v2e_naddr), 20, bufaddr(v2e_nhk));
    v2_xown_arm(bufaddr(v2e_nhk));
    return v2_open(bufaddr(v2e_path));
}
var v2e_naddr: [u8; 32] = "NONCE";   // the Nonce precompile, 0x4e4f4e4345 00..
var v2e_nhk: [u8; 32];

fn eng_close() -> u64 {
    return v2_close();
}

@total fn eng_config(disk_mib: u64, log_mib: u64) -> u64 {
    return 0;
}

@total fn eng_config_ram(mib: u64) -> u64 {
    return 0;
}

@span(addr, 20, dst, 136) fn eng_account(addr: u64, dst: u64) -> u64 {
    return v2_account(addr, dst);
}

@span(addr, 20, slot, 32, out, 32) fn eng_slot(addr: u64, slot: u64, out: u64) -> u64 {
    return v2_slot(addr, slot, out);
}

@span(hash, 32, dst, cap) fn eng_code(hash: CodeHash, dst: u64, cap: u64) -> u64 {
    return v2_code(hash, dst, cap);
}

fn eng_accounts_iter() -> u64 {
    return v2_accounts_iter();
}

@span(aout, 20, dst, 136) fn eng_next_account(aout: u64, dst: u64) -> u64 {
    return v2_next_account(aout, dst);
}

// The eng_* face of store/v2.tl's SlotIter.
session SlotIter {
    -> SlotsOpen by eng_slots_iter;
    SlotsOpen: eng_next;
    SlotsOpen -> by eng_slots_end;
}

@span(addr, 20) fn eng_slots_iter(addr: u64) -> SlotsOpen {
    if (v2_flags & 1) == 0 {
        let i = 0;
        while i < 80 && v2e_m_raw[i] != 0 fuel 80 {
            put(v2e_m_raw[i]);
            i = i + 1;
        }
        flush();
        exit(4);
    }
    return v2_slots_iter(addr);
}

@span(kout, 32, vout, 32) fn eng_next(t: SlotsOpen, kout: u64, vout: u64) -> u64 {
    return v2_next(t, kout, vout);
}

fn eng_slots_end(t: SlotsOpen) -> u64 {
    return v2_slots_end(t);
}

var v2e_cc: [u8; 32];

@trusted("cc is 0 or a caller's 32-byte TIP-1108 commitment (eng_put_account's contract, as eng.tl's eng_bulk_cc)") fn v2e_cc_in(cc: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let c = 0;
        if cc != 0 {
            c = load8(cc + i);
        }
        v2e_cc[i] = c;
        i = i + 1;
    }
    return 0;
}

@span(addr, 20, bal, 32, ch, 32) fn eng_put_account(addr: u64, nonce: Nonce, bal: u64, ch: u64, cc: u64) -> u64 {
    v2e_cc_in(cc);
    return v2_put_account(addr, nonce, bal, ch, bufaddr(v2e_cc));
}

@span(addr, 20, slot, 32, val, 32) fn eng_put_slot(addr: u64, slot: u64, val: u64) -> u64 {
    return v2_put_slot(addr, slot, val);
}

@span(addr, 20) fn eng_del_account(addr: u64) -> u64 {
    return v2_del_account(addr);
}

@span(hash, 32, p, len) fn eng_put_code(hash: CodeHash, p: u64, len: Len) -> u64 {
    return v2_put_code(hash, p, len);
}

@span(p, len) fn eng_set_meta(p: u64, len: Len) -> u64 {
    return v2_set_meta(p, len);
}

fn eng_commit(block: u64) -> u64 {
    return v2_commit(block);
}

fn eng_abort() -> u64 {
    return v2_abort();
}

@span(out, 32) fn eng_root_pending(out: u64) -> u64 {
    return v2_root_pending(out);
}

@span(out, 32) fn eng_root(out: u64) -> u64 {
    return v2_root(out);
}

fn eng_block() -> u64 {
    return v2_block();
}

@span(dst, ENG_MMAX) fn eng_meta(dst: u64) -> u64 {
    return v2_meta(dst);
}

// --- bulk -----------------------------------------------------------------------

// A fresh datadir at path for a bulk load: 0, or an engine code.
fn eng_bulk_begin(path: u64, expected: u64) -> u64 {
    if v2e_cpath(path) != 0 {
        return 7;
    }
    v2e_knobs();
    let pre = v2e_getenv(bufaddr(v2e_n_pre), 16, 0);
    let rc = v2_create(bufaddr(v2e_path), (pre & 1) | 2);
    if rc != 0 {
        return rc;
    }
    v2e_bulk = V2eBulk.Loading;
    return 0;
}

@total fn eng_bulk_ok() -> u64 {
    if v2e_bulk == V2eBulk.Loading {
        return 0;
    }
    return 12;
}

// datadir_import.tl's hook: the validated dump at fd (size bytes) imported
// here, 1 (its non-zero pairs: eng_bulk_entries), or 0 when the engine
// takes the dump pair by pair (eng.tl). Halts (exit 4) on a failed import.
// The standalone importer requires CPUID XSAVE, OSXSAVE and AVX
// before the shared probe checks AVX512F/BW/VL, BMI2 and XCR0.
fn v2e_keccak_cpu() -> u64 {
    if TL_WASM != 0 {
        return 0;
    }
    xjn_probe_build();
    if xj_probe(0, 0, 0) < 7 || ((xj_probe(0, 1, 8) >> 26) & 7) != 7 {
        return 0;
    }
    return xjk_have();
}

fn eng_bulk_dump(fd: u64, size: u64) -> u64 {
    if v2e_bulk == V2eBulk.Off {
        exit(4);
    }
    let w = v2e_getenv(bufaddr(v2e_n_w), 14, 0);
    v2i_canary = v2e_getenv(bufaddr(v2e_n_can), 13, 0);
    // Set TL_V2_BALANCE=0 to restore the old partition ranges.
    let balance = v2e_getenv(bufaddr(v2e_n_balance), 14, 1);
    // TL_V2_KECCAK=1 builds the checked AVX-512 pages before the importer forks.
    if v2e_getenv(bufaddr(v2e_n_keccak), 13, 0) == 1 && v2e_keccak_cpu() == 1 {
        keccak_use_jit();
    }
    let rc = v2i_import(bufaddr(v2e_path), fd, size, w, balance);
    if rc != 0 {
        put_num(rc);
        put(10);
        flush();
        exit(4);
    }
    return 1;
}

@total fn eng_bulk_entries() -> u64 {
    return v2i_entries_n();
}

@span(addr, 20, bal, 32, ch, 32) fn eng_bulk_account(addr: u64, nonce: Nonce, bal: u64, ch: u64, cc: u64) -> u64 {
    if v2e_bulk == V2eBulk.Off {
        return 12;
    }
    v2e_cc_in(cc);
    return v2_put_account(addr, nonce, bal, ch, bufaddr(v2e_cc));
}

// A genesis slot: the larger of its value and the one the dump imported.
@span(addr, 20, slot, 32, val, 32) fn eng_bulk_slot(addr: u64, slot: u64, val: u64) -> u64 {
    if v2e_bulk == V2eBulk.Off {
        return 12;
    }
    let cur = bufaddr(v2e_v);
    std_bytes_zero32(cur);
    v2_slot(addr, slot, cur);
    if pf_cmp(cur, val) == 2 {
        return v2_put_slot(addr, slot, cur);
    }
    return v2_put_slot(addr, slot, val);
}

@span(hash, 32, p, len) fn eng_bulk_code(hash: CodeHash, p: u64, len: Len) -> u64 {
    if v2e_bulk == V2eBulk.Off {
        return 12;
    }
    return v2_put_code(hash, p, len);
}

// The bulk load committed as block 0 (meta: mlen bytes); its root to
// root_out: 0, or an engine code (8: imported slots of an address that no
// genesis account names).
@span(meta, mlen, root_out, 32) fn eng_bulk_finish(meta: u64, mlen: u64, root_out: StateRoot) -> u64 {
    if v2e_bulk == V2eBulk.Off {
        return 12;
    }
    if mlen > ENG_MMAX {
        return 9;
    }
    // every imported owner needs its account in the batch
    let i = 0;
    while i < v2_nbkt && i < V2_BKCAP fuel V2_BKCAP {
        if v2_sa_find(v2_bktp(i)) == V2_NONE {
            return 8;
        }
        i = i + 1;
    }
    v2_set_meta(meta, mlen);
    v2_import_done();
    let rc = v2_commit(0);
    if rc != 0 {
        return rc;
    }
    v2e_bulk = V2eBulk.Off;
    v2_root(root_out);
    return 0;
}

@total @span(d, n) @pre(n <= 512) fn eng_z(d: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 512 {
        store8(d + i, 0);
        i = i + 1;
    }
    return 0;
}

@total @span(p, n) @pre(n <= 512) fn eng_is0(p: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 512 {
        if load8(p + i) != 0 {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

@total @span(a, n, b, n) @pre(n <= 64) fn eng_eq(a: u64, b: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel 64 {
        if load8(a + i) != load8(b + i) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}
