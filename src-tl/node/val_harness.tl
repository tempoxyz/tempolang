// What a benchmark harness (tempoxyz/tempo-multi-region-benchmark and its
// load generator, tempoxyz/txgen) asks of a validator beside the JSON-RPC
// itself (node/val_rpc.tl): the RPC's bind address and a second port, the
// development faucet behind tempo_fundAddress, clearing the pool, and
// Prometheus text endpoints. Node input lines (node/val_glue.tl):
//
//   H <port> <ring bytes, 0 the default> <a.b.c.d>
//       the address the RPC binds (default 127.0.0.1; 0.0.0.0 for every
//       interface), read by vh_addr after H's port and ring
//   J <port>
//       a second listener on H's address serving the same JSON-RPC
//       (HTTP, and WebSocket by upgrade): a node's --ws.port beside its
//       --http.port. After H.
//   Q <secret, 32 bytes hex> <amount, decimal or 0x hex> <token> [<token> ...]
//       tempo_fundAddress(address), as the Rust node's --faucet.enabled
//       with --faucet.private-key, --faucet.amount and --faucet.address
//       (crates/faucet): one Tempo transaction (0x76) per 32 tokens from the
//       secret's address, calling each token's TIP-20 mint(address, amount)
//       in the order given, with an expiring nonce (nonce key 2^256-1,
//       nonce 0, valid before now + 25 s), pathUSD as fee token, priority
//       fee 1, max fee 2 base fee + 1 and 313,256 gas per call (what alloy's
//       fillers give the Rust faucet's). Each enters this node's pool as
//       eth_sendRawTransaction's would (so it gossips and is built); the
//       answer is the array of their hashes. At most 16 tokens.
//   X <a.b.c.d>:<port>, Y <a.b.c.d>:<port>
//       Prometheus text on every path of that address: the execution
//       metrics (--metrics) and the consensus ones
//       (--consensus.metrics-address). Both serve the same text, from a
//       forked process reading a shared page node_finalized writes
//       (vh_fin): reth_sync_checkpoint{stage="Finish"} and
//       {stage="Execution"} (the last finalized height),
//       tempo_consensus_finalized_blocks_total and
//       tempo_consensus_finalized_blocks_proposed_by_self_total (finalized
//       blocks whose view this validator led), as txgen's warm-up reads
//       them (a name ending in the suffix).
//
// Methods (vh_more, through node/val_rpc.tl pl_sink_more):
// tempo_fundAddress, debug_clearTxpool (every pool entry removed, the block
// builder's copy too; null, as reth), admin_clearTxpool (the same; how many
// were removed) and web3_clientVersion ("tempolang/v0.1.0").
//
// Raw syscalls: socket 41, setsockopt 54, bind 49, listen 50, accept 43,
// poll 7, read 0, write 1, close 3, mmap 9, fork 57, prctl 157,
// clock_gettime 228. Names vh_.

var vh_k_fund: [u8; 24] = "tempo_fundAddress";
var vh_k_dclr: [u8; 24] = "debug_clearTxpool";
var vh_k_aclr: [u8; 24] = "admin_clearTxpool";
var vh_k_cver: [u8; 24] = "web3_clientVersion";
var vh_cver: [u8; 24] = "tempolang/v0.1.0";
var vh_e_addr: [u8; 24] = "invalid address";
var vh_e_sign: [u8; 24] = "faucet signing failed";
var vh_m_ok: [u8; 8] = " ok";
var vh_m_fail: [u8; 8] = " failed";
var vh_m_node: [u8; 16] = "node: ";
var vh_m_ws: [u8; 16] = "rpc2 ";
var vh_m_fct: [u8; 16] = "faucet ";
var vh_m_met: [u8; 16] = "metrics ";

// ---- the node input line --------------------------------------------------

// Spaces and tabs at ip, not the line's end.
fn vh_sp() -> u64 {
    while ip < in_len && (inb[ip] == ' ' || inb[ip] == 9) fuel IN_CAP {
        ip = ip + 1;
    }
    return 0;
}

fn vh_isdig() -> u64 {
    if ip < in_len && inb[ip] >= '0' && inb[ip] <= '9' {
        return 1;
    }
    return 0;
}

// A dotted IPv4 address at ip (after spaces): a << 24 | ... | d; 1 << 40
// when there is none or it is malformed.
fn vh_ipv4() -> u64 {
    vh_sp();
    if vh_isdig() == 0 {
        return 1 << 40;
    }
    let a = 0;
    let k = 0;
    while k < 4 fuel 4 {
        let v = 0;
        let d = 0;
        while vh_isdig() == 1 && d < 4 fuel 4 {
            v = v * 10 + (inb[ip] - '0');
            ip = ip + 1;
            d = d + 1;
        }
        if d == 0 || v > 255 {
            return 1 << 40;
        }
        a = (a << 8) | v;
        k = k + 1;
        if k < 4 {
            if ip >= in_len || inb[ip] != '.' {
                return 1 << 40;
            }
            ip = ip + 1;
        }
    }
    return a;
}

// After H's port and ring: the optional bind address.
fn vh_addr() -> u64 {
    vh_sp();
    if vh_isdig() == 0 {
        return 0;
    }
    let a = vh_ipv4();
    if a < (1 << 32) {
        rh_addr = a | (1 << 32);
    }
    return 0;
}

fn vh_puts(s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && load8(s + i) != 0 fuel 64 {
        put(load8(s + i));
        i = i + 1;
    }
    return 0;
}

// The faucet (Q)
var vh_fon: u64;
var vh_key: [u8; 32];
var vh_amt: [u8; 32];
const VH_TOK = 16;
var vh_tok: [u8; 320];
var vh_ntok: u64;
var vh_tmp: [u8; 64];

// Metrics (X, Y): listening fds + 1
var vh_mfd: [u64; 2];

fn vh_listen(a: u64, port: u64) -> u64 {
    let fd = syscall6(41, 2, 1, 0, 0, 0, 0);
    if fd > 4294967295 {
        return 0;
    }
    let one = bufaddr(vh_tmp);
    store64(one, 1);
    syscall6(54, fd, 1, 2, one, 4, 0);
    let sa = bufaddr(vh_tmp) + 16;
    store64(sa, 0);
    store64(sa + 8, 0);
    store8(sa, 2);
    store8(sa + 2, (port >> 8) & 255);
    store8(sa + 3, port & 255);
    store8(sa + 4, (a >> 24) & 255);
    store8(sa + 5, (a >> 16) & 255);
    store8(sa + 6, (a >> 8) & 255);
    store8(sa + 7, a & 255);
    if syscall6(49, fd, sa, 16, 0, 0, 0) != 0 {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        return 0;
    }
    if syscall6(50, fd, 128, 0, 0, 0, 0) != 0 {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        return 0;
    }
    return fd + 1;
}

// One of the lines above (its tag read); prints a node: line for each.
fn vh_line(tag: u64) -> u64 {
    if tag == 'J' {
        let port = get_dec();
        vh_puts(bufaddr(vh_m_node), 16);
        vh_puts(bufaddr(vh_m_ws), 16);
        put_num(port);
        if rh_listen2(port) == 0 {
            vh_puts(bufaddr(vh_m_ok), 8);
        } else {
            vh_puts(bufaddr(vh_m_fail), 8);
        }
        put(10);
        flush();
    } else if tag == 'Q' {
        get_hex(bufaddr(vh_key), 32);
        vh_sp();
        let i = 0;
        while i < 32 fuel 32 {
            vh_amt[i] = 0;
            i = i + 1;
        }
        if ip + 1 < in_len && inb[ip] == '0' && inb[ip + 1] == 'x' {
            let n = get_hex(bufaddr(vh_tmp), 32);
            let j = 0;
            while j < n fuel 32 {
                vh_amt[32 - n + j] = vh_tmp[j];
                j = j + 1;
            }
        } else {
            let v = get_dec();
            let j = 0;
            while j < 8 fuel 8 {
                vh_amt[31 - j] = (v >> (8 * j)) & 255;
                j = j + 1;
            }
        }
        vh_ntok = 0;
        vh_sp();
        while ip < in_len && inb[ip] != 10 && vh_ntok < 16 fuel VH_TOK {
            if get_hex(bufaddr(vh_tok) + 20 * vh_ntok, 20) == 20 {
                vh_ntok = vh_ntok + 1;
            }
            vh_sp();
        }
        vh_fon = 1;
        vh_puts(bufaddr(vh_m_node), 16);
        vh_puts(bufaddr(vh_m_fct), 16);
        put_num(vh_ntok);
        put(10);
        flush();
    } else if tag == 'X' || tag == 'Y' {
        let a = vh_ipv4();
        let port = 0;
        if a < (1 << 32) && ip < in_len && inb[ip] == ':' {
            ip = ip + 1;
            port = get_dec();
        }
        let k = 0;
        if tag == 'Y' {
            k = 1;
        }
        vh_puts(bufaddr(vh_m_node), 16);
        vh_puts(bufaddr(vh_m_met), 16);
        put(tag);
        put(' ');
        put_num(port);
        if port != 0 && vh_mfd[k] == 0 {
            vh_mfd[k] = vh_listen(a, port);
        }
        if vh_mfd[k] != 0 {
            vh_puts(bufaddr(vh_m_ok), 8);
        } else {
            vh_puts(bufaddr(vh_m_fail), 8);
        }
        put(10);
        flush();
    }
    skip_line();
    return 0;
}

// ---- metrics --------------------------------------------------------------

// The shared page: [0] the last finalized height, [8] finalized blocks,
// [16] finalized blocks whose view this validator led.
var vh_pg: u64;

// node_finalized (node/val_glue.tl), after the commit: height, and whether
// this validator led the view.
fn vh_fin(height: u64, led: u64) -> u64 {
    if vh_pg == 0 {
        return 0;
    }
    store64(vh_pg, height);
    store64(vh_pg + 8, load64(vh_pg + 8) + 1);
    if led == 1 {
        store64(vh_pg + 16, load64(vh_pg + 16) + 1);
    }
    return 0;
}

var vh_mb: u64;        // the response being built
var vh_mn: u64;
fn vh_b(c: u64) -> u64 {
    if vh_mn < 4000 {
        store8(vh_mb + vh_mn, c);
        vh_mn = vh_mn + 1;
    }
    return 0;
}

fn vh_s(s: u64, n: u64) -> u64 {
    let i = 0;
    while i < n && load8(s + i) != 0 fuel 128 {
        vh_b(load8(s + i));
        i = i + 1;
    }
    return 0;
}

fn vh_num(v: u64) -> u64 {
    let d = bufaddr(vh_tmp);
    let n = 0;
    if v == 0 {
        return vh_b('0');
    }
    while v > 0 && n < 24 fuel 24 {
        store8(d + n, '0' + v % 10);
        v = v / 10;
        n = n + 1;
    }
    while n > 0 fuel 24 {
        n = n - 1;
        vh_b(load8(d + n));
    }
    return 0;
}

var vh_l_ckp: [u8; 32] = "reth_sync_checkpoint{stage=";
var vh_l_fin: [u8; 8] = "Finish";
var vh_l_exe: [u8; 16] = "Execution";
var vh_l_fbt: [u8; 48] = "tempo_consensus_finalized_blocks_total ";
var vh_l_pbs: [u8; 64] = "tempo_consensus_finalized_blocks_proposed_by_self_total ";
var vh_l_tc: [u8; 16] = "# TYPE ";
var vh_l_gauge: [u8; 8] = " gauge";
var vh_l_ctr: [u8; 16] = " counter";
var vh_l_h1: [u8; 48] = "HTTP/1.1 200 OK";
var vh_l_h2: [u8; 64] = "Content-Type: text/plain; version=0.0.4";
var vh_l_h3: [u8; 24] = "Content-Length: ";
var vh_l_h4: [u8; 24] = "Connection: close";

fn vh_crlf() -> u64 {
    vh_b(13);
    return vh_b(10);
}

fn vh_ckp(stage: u64, sn: u64, h: u64) -> u64 {
    vh_s(bufaddr(vh_l_ckp), 32);
    vh_b('"');
    vh_s(stage, sn);
    vh_b('"');
    vh_b('}');
    vh_b(' ');
    vh_num(h);
    return vh_b(10);
}

// The body at vh_mb + 1024, then the head before it at vh_mb: the response
// at vh_mb (its length returned).
fn vh_resp() -> u64 {
    vh_mn = 0;
    let base = vh_mb;
    vh_mb = base + 1024;
    let h = load64(vh_pg);
    vh_s(bufaddr(vh_l_tc), 16);
    vh_s(bufaddr(vh_l_ckp), 20);
    vh_s(bufaddr(vh_l_gauge), 8);
    vh_b(10);
    vh_ckp(bufaddr(vh_l_fin), 8, h);
    vh_ckp(bufaddr(vh_l_exe), 16, h);
    vh_s(bufaddr(vh_l_tc), 16);
    vh_s(bufaddr(vh_l_fbt), 38);
    vh_s(bufaddr(vh_l_ctr), 16);
    vh_b(10);
    vh_s(bufaddr(vh_l_fbt), 48);
    vh_num(load64(vh_pg + 8));
    vh_b(10);
    vh_s(bufaddr(vh_l_tc), 16);
    vh_s(bufaddr(vh_l_pbs), 55);
    vh_s(bufaddr(vh_l_ctr), 16);
    vh_b(10);
    vh_s(bufaddr(vh_l_pbs), 64);
    vh_num(load64(vh_pg + 16));
    vh_b(10);
    let bn = vh_mn;
    vh_mb = base;
    vh_mn = 0;
    vh_s(bufaddr(vh_l_h1), 48);
    vh_crlf();
    vh_s(bufaddr(vh_l_h2), 64);
    vh_crlf();
    vh_s(bufaddr(vh_l_h3), 24);
    vh_num(bn);
    vh_crlf();
    vh_s(bufaddr(vh_l_h4), 24);
    vh_crlf();
    vh_crlf();
    let i = 0;
    while i < bn fuel 4096 {
        store8(base + vh_mn + i, load8(base + 1024 + i));
        i = i + 1;
    }
    return vh_mn + bn;
}

// The metrics process: answers each connection on the listeners and closes
// it. Never returns.
fn vh_serve() -> u64 {
    // SIGKILL when the validator exits (PR_SET_PDEATHSIG)
    syscall6(157, 1, 9, 0, 0, 0, 0);
    let pf = vh_mb + 8192;
    let rb = vh_mb + 4096;
    while 1 == 1 fuel 18446744073709551615 {
        let np = 0;
        let k = 0;
        while k < 2 fuel 2 {
            if vh_mfd[k] != 0 {
                store64(pf + 8 * np, (vh_mfd[k] - 1) | (1 << 32));
                np = np + 1;
            }
            k = k + 1;
        }
        syscall6(7, pf, np, 1000, 0, 0, 0);
        let i = 0;
        while i < np fuel 2 {
            let e = load64(pf + 8 * i);
            if ((e >> 48) & 65535) != 0 {
                let c = syscall6(43, e & 4294967295, 0, 0, 0, 0, 0);
                if c <= 4294967295 {
                    // SO_RCVTIMEO 1 s: a client that sends nothing
                    store64(bufaddr(vh_tmp), 1);
                    store64(bufaddr(vh_tmp) + 8, 0);
                    syscall6(54, c, 1, 20, bufaddr(vh_tmp), 16, 0);
                    syscall6(0, c, rb, 4096, 0, 0, 0);
                    let n = vh_resp();
                    syscall6(1, c, vh_mb, n, 0, 0, 0);
                    syscall6(3, c, 0, 0, 0, 0, 0);
                }
            }
            i = i + 1;
        }
    }
    return 0;
}

// Before the mempool process forks (node/val_glue.tl, before spv_start):
// the RPC's front workers (deferred so J's listener is in their set), and
// the metrics process when X or Y listens.
fn vh_go() -> u64 {
    vr_fr_go();
    if vh_mfd[0] == 0 && vh_mfd[1] == 0 {
        return 0;
    }
    let pg = syscall6(9, 0, 4096, 3, 33, wsub(0, 1), 0);
    if pg > 18446744073709547520 {
        return 1;
    }
    let mb = syscall6(9, 0, 16384, 3, 34, wsub(0, 1), 0);
    if mb > 18446744073709547520 {
        return 1;
    }
    vh_mb = mb;
    vh_pg = pg;
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        vh_serve();
    }
    // the validator keeps no copy of the listeners
    let k = 0;
    while k < 2 fuel 2 {
        if vh_mfd[k] != 0 {
            syscall6(3, vh_mfd[k] - 1, 0, 0, 0, 0, 0);
        }
        k = k + 1;
    }
    return 0;
}

// ---- JSON-RPC methods -----------------------------------------------------

var vh_eb: u64;        // the transaction being encoded
var vh_ep: u64;
const VH_CAP = 16384;

fn vh_e8(b: u64) -> u64 {
    if vh_ep < 16384 {
        store8(vh_eb + vh_ep, b);
        vh_ep = vh_ep + 1;
    }
    return 0;
}

fn vh_ecp(a: u64, n: u64) -> u64 {
    let i = 0;
    while i < n fuel VH_CAP {
        vh_e8(load8(a + i));
        i = i + 1;
    }
    return 0;
}

fn vh_blen(v: u64) -> u64 {
    let n = 0;
    while v > 0 fuel 8 {
        n = n + 1;
        v = v >> 8;
    }
    return n;
}

fn vh_ehdr(base: u64, l: u64) -> u64 {
    if l <= 55 {
        return vh_e8(base + l);
    }
    let n = vh_blen(l);
    vh_e8(base + 55 + n);
    while n > 0 fuel 8 {
        n = n - 1;
        vh_e8((l >> (n * 8)) & 255);
    }
    return 0;
}

fn vh_eu64(v: u64) -> u64 {
    if v == 0 {
        return vh_e8(0x80);
    }
    if v < 0x80 {
        return vh_e8(v);
    }
    let n = vh_blen(v);
    vh_e8(0x80 + n);
    while n > 0 fuel 8 {
        n = n - 1;
        vh_e8((v >> (n * 8)) & 255);
    }
    return 0;
}

fn vh_estr(a: u64, n: u64) -> u64 {
    if n == 1 && load8(a) < 0x80 {
        return vh_e8(load8(a));
    }
    vh_ehdr(0x80, n);
    return vh_ecp(a, n);
}

fn vh_ebegin() -> u64 {
    let s = vh_ep;
    vh_e8(0);
    vh_e8(0);
    vh_e8(0);
    return s;
}

fn vh_eend(s: u64) -> u64 {
    let pay = vh_ep - s - 3;
    vh_ep = s;
    vh_ehdr(0xc0, pay);
    let h = vh_ep - s;
    let i = 0;
    while i < pay fuel VH_CAP {
        store8(vh_eb + s + h + i, load8(vh_eb + s + 3 + i));
        i = i + 1;
    }
    vh_ep = s + h + pay;
    return 0;
}

fn vh_ereopen(s: u64) -> u64 {
    let b = load8(vh_eb + s);
    let h = 1;
    if b > 0xf7 {
        h = 1 + b - 0xf7;
    }
    let pay = vh_ep - s - h;
    let i = pay;
    while i > 0 fuel VH_CAP {
        i = i - 1;
        store8(vh_eb + s + 3 + i, load8(vh_eb + s + h + i));
    }
    vh_ep = s + 3 + pay;
    return 0;
}

var vh_to: [u8; 20];
var vh_cd: [u8; 68];
var vh_sh: [u8; 32];
var vh_sig: [u8; 72];
var vh_ft: [u8; 20];
var vh_ts: [u8; 16];
var vh_hs: [u8; 512];

// The signed mint transaction for tokens [t0, t1) into pl_buf: its length,
// 0 when signing failed.
fn vh_mint_tx(t0: u64, t1: u64, base_fee: u64) -> u64 {
    if vh_eb == 0 {
        vh_eb = syscall6(9, 0, VH_CAP, 3, 34, wsub(0, 1), 0);
    }
    // mint(address,uint256)
    vh_cd[0] = 0x40;
    vh_cd[1] = 0xc1;
    vh_cd[2] = 0x0f;
    vh_cd[3] = 0x19;
    let i = 0;
    while i < 12 fuel 12 {
        vh_cd[4 + i] = 0;
        i = i + 1;
    }
    i = 0;
    while i < 20 fuel 20 {
        vh_cd[16 + i] = vh_to[i];
        i = i + 1;
    }
    i = 0;
    while i < 32 fuel 32 {
        vh_cd[36 + i] = vh_amt[i];
        i = i + 1;
    }
    // pathUSD, 0x20c0 then zeros
    i = 0;
    while i < 20 fuel 20 {
        vh_ft[i] = 0;
        i = i + 1;
    }
    vh_ft[0] = 0x20;
    vh_ft[1] = 0xc0;
    syscall6(228, 0, bufaddr(vh_ts), 0, 0, 0, 0);
    let vb = load64(bufaddr(vh_ts)) + 25;
    let nc = t1 - t0;
    vh_ep = 0;
    vh_e8(0x76);
    let s = vh_ebegin();
    vh_eu64(imp_chain);
    vh_eu64(1);
    vh_eu64(2 * base_fee + 1);
    vh_eu64(313256 * nc);
    let c = vh_ebegin();
    let t = t0;
    while t < t1 fuel VH_TOK {
        let ci = vh_ebegin();
        vh_estr(bufaddr(vh_tok) + 20 * t, 20);
        vh_e8(0x80);
        vh_estr(bufaddr(vh_cd), 68);
        vh_eend(ci);
        t = t + 1;
    }
    vh_eend(c);
    vh_e8(0xc0);          // no access list
    vh_e8(0xa0);          // nonce key 2^256-1: the expiring nonce
    i = 0;
    while i < 32 fuel 32 {
        vh_e8(0xff);
        i = i + 1;
    }
    vh_e8(0x80);          // nonce 0
    vh_eu64(vb);
    vh_e8(0x80);          // valid after: none
    vh_estr(bufaddr(vh_ft), 20);
    vh_e8(0x80);          // no fee payer signature
    vh_e8(0xc0);          // no authorizations
    vh_eend(s);
    keccak256(vh_eb, vh_ep, bufaddr(vh_sh));
    if sign_hash(bufaddr(vh_sh), bufaddr(vh_key), bufaddr(vh_sig)) != 0 {
        return 0;
    }
    vh_sig[64] = 27 + (vh_sig[64] & 1);
    vh_ereopen(s);
    vh_estr(bufaddr(vh_sig), 65);
    vh_eend(s);
    if vh_ep > PL_BUFCAP || vh_ep >= 16384 {
        return 0;
    }
    mem_copy(pl_buf, vh_eb, vh_ep);
    return vh_ep;
}

fn vh_fund() -> u64 {
    pl_init();
    if rpc_np < 1 {
        return flt_no_more();
    }
    let n = rq_hex(rq_param(0, rpc_pl[0]), rpc_pl[0], bufaddr(vh_tmp), 64);
    if n != 20 {
        return rpc_fail(1, 32602, bufaddr(vh_e_addr), 24);
    }
    let i = 0;
    while i < 20 fuel 20 {
        vh_to[i] = vh_tmp[i];
        i = i + 1;
    }
    let bf = 0;
    if pl_head_env() == 0 {
        bf = load64(pl_env + BE_BASE_FEE);
    }
    // the hashes, then the answer: the Rust faucet's Vec<B256>
    let hs = bufaddr(vh_hs);
    let nh = 0;
    let t0 = 0;
    while t0 < vh_ntok fuel VH_TOK {
        let t1 = vh_ntok;
        if t1 - t0 > 32 {
            t1 = t0 + 32;
        }
        let tn = vh_mint_tx(t0, t1, bf);
        if tn == 0 {
            return rpc_fail(1, 32000, bufaddr(vh_e_sign), 24);
        }
        if pl_admit(tn) != 0 {
            return 1;
        }
        mem_copy(hs + 32 * nh, pl_tw(14), 32);
        nh = nh + 1;
        t0 = t1;
    }
    rj_arr();
    let k = 0;
    while k < nh fuel VH_TOK {
        rj_hex(hs + 32 * k, 32);
        k = k + 1;
    }
    rj_end_arr();
    return 0;
}

// Every pool entry removed, the block builder's copy too: how many.
fn vh_clear() -> u64 {
    pl_init();
    let n = 0;
    let i = 0;
    while i < PL_N fuel PL_N {
        if pl_used[i] != 0 {
            pl_sink_del(pl_hash + i * 32);
            pl_remove(i);
            n = n + 1;
        }
        i = i + 1;
    }
    return n;
}

// node/rpc_fee.tl rpc_more's hook (node/val_rpc.tl pl_sink_more): 1 when
// the method is one of these, its answer in rpc_extra_ret.
fn vh_more(m: u64, mn: u64) -> u64 {
    if vh_fon == 1 && rq_eq(m, mn, bufaddr(vh_k_fund)) == 1 {
        rpc_extra_ret = vh_fund();
        return 1;
    }
    if rq_eq(m, mn, bufaddr(vh_k_dclr)) == 1 {
        vh_clear();
        rpc_extra_ret = rj_null();
        return 1;
    }
    if rq_eq(m, mn, bufaddr(vh_k_aclr)) == 1 {
        rpc_extra_ret = rj_num(vh_clear());
        return 1;
    }
    if rq_eq(m, mn, bufaddr(vh_k_cver)) == 1 {
        rpc_extra_ret = rj_str(bufaddr(vh_cver), 16);
        return 1;
    }
    return 0;
}
@legacy;
