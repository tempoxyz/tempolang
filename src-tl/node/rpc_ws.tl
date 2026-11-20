// WebSocket JSON-RPC for the follower (node/rpc_http.tl's listener, RFC
// 6455 through node/ws.tl): an HTTP request with "Upgrade: websocket" and a
// Sec-WebSocket-Key is answered 101 and its connection kept (RW_N at most);
// each text or binary message from it is one JSON-RPC request or batch
// (node/rpc.tl rpc_handle), answered with one text frame. A message may come
// in fragments (a first frame without FIN, continuation frames, the last
// with FIN; RFC 6455 5.4), reassembled in the connection's own buffer, with
// control frames between them answered at once: ping gets pong, close gets
// close. An unmasked frame, reserved bits, a continuation outside a
// message, a new message inside one, a fragmented or over-long control
// frame, a reserved opcode or a message past RW_IN fails the connection
// with close 1000, as jsonrpsee (soketto) closes on a protocol error.
// Subscriptions as reth serves them (crates/rpc/rpc/src/eth/pubsub.rs,
// rpc-eth-api's subscriptions.rs, jsonrpsee): eth_subscribe newHeads (each imported block's header,
// eth_getHeaderByNumber's object), logs with an optional filter (each
// matching log of each imported block, one notification per log),
// newPendingTransactions (each hash the pool announces, or with true each
// transaction pending as it was added, node/rpc_pool.tl), syncing (false,
// sent after the subscription's id: the follower never reports syncing, and
// reth sends again only when that changes) and transactionReceipts,
// accepted but never notified; eth_unsubscribe of the connection's own ids.
// A reorg (node/rpc.tl rpc_after_block given a block at or below the head
// with another hash) first sends each logs subscription the dropped blocks'
// matching logs with removed true, oldest block first, then the new
// blocks' logs and headers as they import, the order of reth's
// CanonStateNotification::Reorg (reverted chain, then committed); newHeads
// gets only the new chain's headers.
// Notifications are
// {"jsonrpc":"2.0","method":"eth_subscription","params":{"subscription":id,"result":...}},
// written into their own buffer (the request being answered keeps rj). Ids
// come from node/rpc_filter.tl's generator. Over HTTP or J lines the two
// methods answer -32603 "Internal error", as jsonrpsee does. Names rw_.

const RW_N = 64;
const RW_IN = 1048576;
const RW_SUBS = 256;
const RW_JCAP = 16384;
const RW_NB = RJ_CAP;            // notification buffer: rw_begin makes it rj, which rj_b bounds by RJ_CAP
// A subscription slot's kind (rw_kind holds it; Free = an unused slot).
enum SubKind {
    Free,
    Heads,       // newHeads
    Logs,        // logs
    Pending,     // newPendingTransactions (hashes)
    PendingFull, // newPendingTransactions, true (full transactions)
    Quiet,       // accepted, never notified (receipts)
    Sync,        // syncing
}

var rw_fd: [u64; RW_N];          // fd + 1, 0 free
var rw_bn: [u64; RW_N];
var rw_buf: u64;                 // RW_N x RW_IN
var rw_asm: u64;                 // RW_N x RW_IN: a fragmented message so far
var rw_an: [u64; RW_N];
var rw_aop: [u64; RW_N];         // its opcode, 0 when none is open
var rw_snew: [u64; 16];          // syncing subscriptions made by the request
var rw_nsnew: u64;               // being answered, notified after its answer
var rw_cur: u64;                 // the connection being answered + 1
var rw_nconn: u64;
var rw_kind: [u64; RW_SUBS];     // 0 free
var rw_conn: [u64; RW_SUBS];
var rw_jlen: [u64; RW_SUBS];
var rw_id: u64;                  // RW_SUBS x 16
var rw_json: u64;                // RW_SUBS x RW_JCAP: a logs filter
var rw_nsub: u64;
var rw_nb: u64;                  // notification buffer
var rw_hd: u64;                  // 512: response head / frame header
var rw_sv_rj: u64;
var rw_sv_n: u64;
var rw_sv_need: u64;
var rw_sv_after: u64;
var rw_sv_full: u64;

var rw_k_upgrade: [u8; 16] = "upgrade:";
var rw_k_key: [u8; 24] = "sec-websocket-key:";
var rw_websocket: [u8; 16] = "websocket";
var rw_101: [u8; 128] = "HTTP/1.1 101 Switching Protocols|Upgrade: websocket|Connection: Upgrade|Sec-WebSocket-Accept: ";
var rn_subscribe: [u8; 16] = "eth_subscribe";
var rn_unsubscribe: [u8; 16] = "eth_unsubscribe";
var rk_subscription: [u8; 16] = "subscription";
var rw_m_sub: [u8; 24] = "eth_subscription";
var rw_m_internal: [u8; 16] = "Internal error";
var rw_v_heads: [u8; 16] = "newHeads";
var rw_v_logs: [u8; 8] = "logs";
var rw_v_pend: [u8; 24] = "newPendingTransactions";
var rw_v_sync: [u8; 8] = "syncing";
var rw_v_rcpt: [u8; 24] = "transactionReceipts";
var rw_m_var1: [u8; 24] = "unknown variant `";
var rw_m_var2: [u8; 128] = "`, expected one of `newHeads`, `logs`, `newPendingTransactions`, `syncing`, `transactionReceipts` at line 1 column ";

@total fn rw_init() -> u64 {
    if rw_buf != 0 {
        return 0;
    }
    rw_buf = nd_mmap(RW_N * RW_IN);
    rw_asm = nd_mmap(RW_N * RW_IN);
    rw_id = nd_mmap(RW_SUBS * 16);
    rw_json = nd_mmap(RW_SUBS * RW_JCAP);
    rw_nb = nd_mmap(RW_NB);
    rw_hd = nd_alloc(512);
    return 0;
}

// ---- connections -------------------------------------------------------------

// The value after header name k (lower case, with its colon, NUL-terminated
// in its kn bytes) in the head h..h+n, its offset in rw_vo and length in
// rw_vn; 1 when present.
var rw_vo: u64;
var rw_vn: u64;
fn rw_header(h: u64, n: u64, k: u64, kn: u64) -> u64 {
    let kl = rh_lit_len(k, kn);
    let p = 0;
    while p + kl < n fuel 65536 {
        if (p == 0 || load8(h + p - 1) == 10) && rh_ieq(h + p, n - p, k, kn) == 1 {
            let q = p + kl;
            while q < n && load8(h + q) == ' ' fuel 256 {
                q = q + 1;
            }
            let e = q;
            while e < n && load8(h + e) != 13 && load8(h + e) != 10 fuel 4096 {
                e = e + 1;
            }
            while e > q && load8(h + e - 1) == ' ' fuel 256 {
                e = e - 1;
            }
            rw_vo = h + q;
            rw_vn = e - q;
            return 1;
        }
        p = p + 1;
    }
    return 0;
}

// node/rpc_http.tl rh_serve: the request head at h (n bytes) on fd; when it
// asks for a WebSocket, answers 101, keeps the connection (with the extra
// bytes already read after the head) and returns 1; else 0.
fn rws_try_upgrade(fd: u64, h: u64, n: u64, extra: u64, en: u64) -> u64 {
    rw_init();
    if rw_header(h, n, bufaddr(rw_k_upgrade), 16) == 0 || rw_vn != 9 || rh_ieq(rw_vo, rw_vn, bufaddr(rw_websocket), 16) == 0 {
        return 0;
    }
    if rw_header(h, n, bufaddr(rw_k_key), 24) == 0 || rw_vn == 0 || rw_vn > 64 {
        return 0;
    }
    let i = 0;
    while i < RW_N && rw_fd[i] != 0 fuel RW_N {
        i = i + 1;
    }
    if i == RW_N || en > RW_IN {
        return 0;
    }
    let o = rh_crlf(rw_hd, 512, bufaddr(rw_101), 128);
    o = o + rws_accept(rw_vo, rw_vn, rw_hd + o);
    store8(rw_hd + o, 13);
    store8(rw_hd + o + 1, 10);
    store8(rw_hd + o + 2, 13);
    store8(rw_hd + o + 3, 10);
    if rh_write(fd, rw_hd, o + 4) != 0 {
        return 0;
    }
    rw_fd[i] = fd + 1;
    mem_copy(rw_buf + i * RW_IN, extra, en);
    rw_bn[i] = en;
    rw_an[i] = 0;
    rw_aop[i] = 0;
    rw_nconn = rw_nconn + 1;
    rw_frames(i);
    return 1;
}

fn rw_close(i: u64) -> u64 {
    if rw_fd[i] == 0 {
        return 0;
    }
    syscall6(3, rw_fd[i] - 1, 0, 0, 0, 0, 0);
    rw_fd[i] = 0;
    rw_bn[i] = 0;
    rw_an[i] = 0;
    rw_aop[i] = 0;
    rw_nconn = rw_nconn - 1;
    let j = 0;
    while j < RW_SUBS fuel RW_SUBS {
        if SubKind(rw_kind[j]) != SubKind.Free && rw_conn[j] == i {
            rw_kind[j] = 0;
            rw_nsub = rw_nsub - 1;
        }
        j = j + 1;
    }
    return 0;
}

// One frame of opcode op with the n bytes at p to connection i; 1 when the
// connection failed (and was closed).
fn rw_send(i: u64, op: u64, p: u64, n: u64) -> u64 {
    if rw_fd[i] == 0 {
        return 1;
    }
    let h = wsf_head(rw_hd, op, n, WSF_NOMASK);
    if rh_write(rw_fd[i] - 1, rw_hd, h) != 0 || rh_write(rw_fd[i] - 1, p, n) != 0 {
        rw_close(i);
        return 1;
    }
    return 0;
}

// Fails connection i: close frame with status st, then the socket.
var rw_cst: [u8; 2];
fn rw_fail(i: u64, st: u64) -> u64 {
    rw_cst[0] = st >> 8;
    rw_cst[1] = st & 255;
    rw_send(i, 8, bufaddr(rw_cst), 2);
    return rw_close(i);
}

// One whole message (n bytes at p) from connection i: its answer, then the
// first notification of each syncing subscription it made; 1 when the
// connection failed.
fn rw_message(i: u64, p: u64, n: u64) -> u64 {
    rw_cur = i + 1;
    rw_nsnew = 0;
    rpc_handle(p, n);
    rw_cur = 0;
    if rw_send(i, 1, rj, rj_n) != 0 {
        return 1;
    }
    let k = 0;
    while k < rw_nsnew fuel 16 {
        let j = rw_snew[k];
        if SubKind(rw_kind[j]) == SubKind.Sync {
            rw_begin(j);
            rj_bool(0);
            rw_end(j);
        }
        k = k + 1;
    }
    rw_nsnew = 0;
    return rw_fd[i] == 0;
}

// The whole frames buffered for connection i.
fn rw_frames(i: u64) -> u64 {
    let b = rw_buf + i * RW_IN;
    let a = rw_asm + i * RW_IN;
    while rw_fd[i] != 0 fuel 1048576 {
        let t = wsf_parse(b, rw_bn[i]);
        if t == 0 {
            if rw_bn[i] == RW_IN {
                rw_fail(i, 1000);
            }
            return 0;
        }
        wsf_unmask(b, rw_bn[i]);
        if (load8(b) & 112) != 0 || wsf_mask == 0 {
            // RSV1-3 without an extension that defines them, or a client
            // frame without its mask (RFC 6455 5.1)
            return rw_fail(i, 1000);
        }
        if wsf_op == 1 || wsf_op == 2 {
            if rw_aop[i] != 0 {
                return rw_fail(i, 1000);
            }
            if wsf_fin == 1 {
                if rw_message(i, b + wsf_off, wsf_len) != 0 {
                    return 0;
                }
            } else {
                mem_copy(a, b + wsf_off, wsf_len);
                rw_an[i] = wsf_len;
                rw_aop[i] = wsf_op;
            }
        } else if wsf_op == 0 {
            if rw_aop[i] == 0 {
                return rw_fail(i, 1000);
            }
            if rw_an[i] + wsf_len > RW_IN {
                return rw_fail(i, 1000);
            }
            mem_copy(a + rw_an[i], b + wsf_off, wsf_len);
            rw_an[i] = rw_an[i] + wsf_len;
            if wsf_fin == 1 {
                let mn = rw_an[i];
                rw_an[i] = 0;
                rw_aop[i] = 0;
                if rw_message(i, a, mn) != 0 {
                    return 0;
                }
            }
        } else if wsf_op == 8 || wsf_op == 9 || wsf_op == 10 {
            if wsf_fin == 0 || wsf_len > 125 {
                return rw_fail(i, 1000);
            }
            if wsf_op == 9 {
                rw_send(i, 10, b + wsf_off, wsf_len);
            } else if wsf_op == 8 {
                rw_send(i, 8, b + wsf_off, 0);
                rw_close(i);
                return 0;
            }
        } else {
            return rw_fail(i, 1000);
        }
        let k = 0;
        while k < rw_bn[i] - t fuel RW_IN {
            store8(b + k, load8(b + t + k));
            k = k + 1;
        }
        rw_bn[i] = rw_bn[i] - t;
    }
    return 0;
}

// Connection i is readable (node/rpc_http.tl rh_wait).
fn rws_readable(i: u64) -> u64 {
    let b = rw_buf + i * RW_IN;
    let r = syscall6(0, rw_fd[i] - 1, b + rw_bn[i], RW_IN - rw_bn[i], 0, 0, 0);
    if sk_bad(r) || r == 0 {
        return rw_close(i);
    }
    rw_bn[i] = rw_bn[i] + r;
    return rw_frames(i);
}

// ---- notifications --------------------------------------------------------------

fn rw_begin(j: u64) -> u64 {
    rw_sv_rj = rj;
    rw_sv_n = rj_n;
    rw_sv_need = rj_need;
    rw_sv_after = rj_afterkey;
    rw_sv_full = rj_full;
    rj = rw_nb;
    rj_n = 0;
    rj_need = 0;
    rj_afterkey = 0;
    rj_full = 0;
    rj_obj();
    rj_key(rk_jsonrpc); rj_strz(rk_v20);
    rj_key(rk_method); rj_strz(rw_m_sub);
    rj_key(rk_params);
    rj_obj();
    rj_key(rk_subscription); rj_qty_be(rw_id + j * 16, 16);
    rj_key(rk_result);
    return 0;
}

fn rw_end(j: u64) -> u64 {
    rj_end_obj();
    rj_end_obj();
    if rj_full == 0 {
        rw_send(rw_conn[j], 1, rj, rj_n);
    }
    rj = rw_sv_rj;
    rj_n = rw_sv_n;
    rj_need = rw_sv_need;
    rj_afterkey = rw_sv_after;
    rj_full = rw_sv_full;
    return 0;
}

// The logs of the opened block (rpc_open) that pass subscription j's filter
// (removed as node/rpc.tl's rpc_log_removed says).
fn rw_logs(j: u64) -> u64 {
    let o = rw_json + j * RW_JCAP;
    rpc_filter(o, rw_jlen[j]);
    let ntx = load64(rpc_hdr() + 8);
    let li = 0;
    let k = 0;
    while k < ntx fuel IMP_MAX_TX {
        let nl = rpc_logs_of(k);
        let q = rpc_lg;
        let qe = rpc_lg_end;
        let i = 0;
        while i < nl fuel 1048576 {
            rlp_list(q, qe);
            let next = rd_end;
            if rpc_log_match(q, qe) == 1 {
                rw_begin(j);
                rpc_log_json(q, qe, k, li + i);
                rw_end(j);
                // rw_end restored rj; the filter globals are unchanged
            }
            q = next;
            i = i + 1;
        }
        li = li + nl;
        k = k + 1;
    }
    return 0;
}

// newHeads' object: eth_getHeaderByNumber's with the block's size before
// timestampMillis (reth's Header<TempoHeader> with its size).
var rw_k_tsm: [u8; 24] = "\"timestampMillis\"";
fn rw_head_json() -> u64 {
    let at = rj_n;
    rpc_head_json(3);
    let p = rj_n;
    while p > at fuel RJ_CAP {
        p = p - 1;
        if load8(rj + p) == '"' && mem_eq(rj + p, bufaddr(rw_k_tsm), 17) == 1 {
            break;
        }
    }
    if p == at {
        return 0;
    }
    let tn = rj_n - p;
    mem_copy(rw_nb + RW_NB - tn, rj + p, tn);
    rj_n = p;
    rj_need = 0;
    rj_afterkey = 0;
    rj_key(rk_size);
    rj_qty(load64(rpc_hdr() + 16));
    rj_b(',');
    rj_raw(rw_nb + RW_NB - tn, tn);
    rj_need = 1;
    return 0;
}

// After an imported block in slot s (node/rpc.tl rpc_after_block).
fn rws_on_block(s: u64) -> u64 {
    if rw_nsub == 0 {
        return 0;
    }
    rs_pool_mark();
    if rpc_open(s) == 0 {
        rs_pool_release();
        return 0;
    }
    let rcpt = (load64(rpc_hdr() + 24) & RS_F_RCPT) != 0;
    let j = 0;
    while j < RW_SUBS fuel RW_SUBS {
        if SubKind(rw_kind[j]) == SubKind.Heads {
            rw_begin(j);
            rw_head_json();
            rw_end(j);
        } else if SubKind(rw_kind[j]) == SubKind.Logs && rcpt {
            rw_logs(j);
        }
        j = j + 1;
    }
    rs_pool_release();
    return 0;
}

// A reorg drops stored blocks from..to (node/rpc.tl rpc_after_block, before
// it forgets them): each logs subscription gets their matching logs with
// removed true, oldest block first (reth's reverted chain, in order).
fn rws_on_reorg(from: u64, to: u64) -> u64 {
    if rw_nsub == 0 {
        return 0;
    }
    let pn0 = pn;
    let m = from;
    while m <= to fuel RS_SLOTS {
        let s = rs_slot(m);
        if s != RS_NONE && rpc_open(s) == 1 && (load64(rpc_hdr() + 24) & RS_F_RCPT) != 0 {
            rpc_log_removed = 1;
            let j = 0;
            while j < RW_SUBS fuel RW_SUBS {
                if SubKind(rw_kind[j]) == SubKind.Logs {
                    rw_logs(j);
                }
                j = j + 1;
            }
            rpc_log_removed = 0;
        }
        pn = pn0;
        m = m + 1;
    }
    return 0;
}

// A transaction the pool announced (node/rpc_filter.tl rpc_pending_add):
// its hash, and hd != 0 when it entered pending as it was added.
fn rws_on_pending(h32: u64, hd: u64) -> u64 {
    if rw_nsub == 0 {
        return 0;
    }
    let j = 0;
    while j < RW_SUBS fuel RW_SUBS {
        if SubKind(rw_kind[j]) == SubKind.Pending {
            rw_begin(j);
            rj_hex(h32, 32);
            rw_end(j);
        } else if SubKind(rw_kind[j]) == SubKind.PendingFull && hd != 0 {
            rw_begin(j);
            rpc_pending_tx_json(hd, h32);
            rw_end(j);
        }
        j = j + 1;
    }
    return 0;
}

// ---- methods ---------------------------------------------------------------------

fn rw_internal() -> u64 {
    return rpc_fail(1, 32603, rw_m_internal, 16);
}

fn m_subscribe() -> u64 {
    rw_init();
    if rw_cur == 0 {
        return rw_internal();
    }
    if rpc_np < 1 {
        return flt_no_more();
    }
    let a = rq_param(0, rpc_pl[0]);
    let n = rpc_pl[0];
    let kind = SubKind.Free;
    if rq_is_str(a, n, rw_v_heads) == 1 {
        kind = SubKind.Heads;
    } else if rq_is_str(a, n, rw_v_logs) == 1 {
        kind = SubKind.Logs;
    } else if rq_is_str(a, n, rw_v_pend) == 1 {
        kind = SubKind.Pending;
    } else if rq_is_str(a, n, rw_v_sync) == 1 {
        kind = SubKind.Sync;
    } else if rq_is_str(a, n, rw_v_rcpt) == 1 {
        kind = SubKind.Quiet;
    } else if n >= 2 && load8(a) == '"' {
        // serde: unknown variant
        let m = flt_put_lit(0, bufaddr(rw_m_var1), 24);
        let k = 1;
        while k + 1 < n && m < 40 fuel 40 {
            flt_msg[m] = load8(a + k);
            m = m + 1;
            k = k + 1;
        }
        m = flt_put_lit(m, bufaddr(rw_m_var2), 128);
        let col = n;
        if rpc_req_base != 0 && a + n > rpc_req_base {
            col = a + n - rpc_req_base;
        }
        m = flt_put_dec(m, col);
        return flt_serde(m);
    } else {
        return rpc_inv();
    }
    let jo = 0;
    let jn = 0;
    if rpc_np >= 2 {
        let b = rq_param(1, rpc_pl[1]);
        let bn = rpc_pl[1];
        if kind == SubKind.Logs && load8(b) == '{' {
            if bn > RW_JCAP {
                return rpc_inv();
            }
            if flt_check(b, bn) != 0 {
                return 1;
            }
            jo = b;
            jn = bn;
        } else if kind == SubKind.Pending && bn == 4 && load8(b) == 't' {
            kind = SubKind.PendingFull;
        } else if bn == 4 && load8(b) == 'n' {
            // null: no parameters
        } else if kind == SubKind.Pending && bn == 5 && load8(b) == 'f' {
            // false: hashes
        } else {
            return rpc_inv();
        }
    }
    let j = 0;
    while j < RW_SUBS && SubKind(rw_kind[j]) != SubKind.Free fuel RW_SUBS {
        j = j + 1;
    }
    if j == RW_SUBS {
        return rw_internal();
    }
    rw_kind[j] = kind;
    rw_conn[j] = rw_cur - 1;
    rw_jlen[j] = jn;
    if jn > 0 {
        mem_copy(rw_json + j * RW_JCAP, jo, jn);
    }
    let hi = flt_rand();
    let lo = flt_rand();
    let p = rw_id + j * 16;
    let k2 = 0;
    while k2 < 8 fuel 8 {
        store8(p + k2, (hi >> (56 - 8 * k2)) & 255);
        store8(p + 8 + k2, (lo >> (56 - 8 * k2)) & 255);
        k2 = k2 + 1;
    }
    rw_nsub = rw_nsub + 1;
    if kind == SubKind.Sync && rw_nsnew < 16 {
        rw_snew[rw_nsnew] = j;
        rw_nsnew = rw_nsnew + 1;
    }
    return rj_qty_be(p, 16);
}

var rw_ib: [u8; 48];
fn m_unsubscribe() -> u64 {
    rw_init();
    if rw_cur == 0 {
        return rw_internal();
    }
    if rpc_np < 1 {
        return flt_no_more();
    }
    let a = rq_param(0, rpc_pl[0]);
    let n = rpc_pl[0];
    if n < 2 || load8(a) != '"' {
        return rj_bool(0);
    }
    let j = 0;
    while j < RW_SUBS fuel RW_SUBS {
        if SubKind(rw_kind[j]) != SubKind.Free && rw_conn[j] == rw_cur - 1 {
            // the id as a quantity, compared with the request's string
            let save = rj_n;
            let sneed = rj_need;
            let saft = rj_afterkey;
            rj_afterkey = 1;
            rj_qty_be(rw_id + j * 16, 16);
            let w = rj_n - save;
            let same = 0;
            if w == n && mem_eq(rj + save, a, n) == 1 {
                same = 1;
            }
            rj_n = save;
            rj_need = sneed;
            rj_afterkey = saft;
            if same == 1 {
                rw_kind[j] = 0;
                rw_nsub = rw_nsub - 1;
                return rj_bool(1);
            }
        }
        j = j + 1;
    }
    return rj_bool(0);
}

// Called from rpc_dispatch (node/rpc.tl).
@roots(report) fn rpc_ws_methods(m: u64, mn: u64) -> u64 {
    if rq_eq(m, mn, rn_subscribe) == 1 { rpc_extra_ret = m_subscribe(); return 1; }
    if rq_eq(m, mn, rn_unsubscribe) == 1 { rpc_extra_ret = m_unsubscribe(); return 1; }
    return 0;
}
@legacy;
