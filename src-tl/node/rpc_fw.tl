// A validator's front workers (node/val_rpc.tl rfr_start): a few event-loop
// processes (TL_RPCW, FW_MAX at most) that read and answer the HTTP of
// eth_sendRawTransaction requests themselves, each owning many keep-alive
// connections. Per loop a worker waits in epoll_wait(2) only (its own set:
// its connections, edge-triggered and registered once, the shared set of
// the listeners and of the connections the validator hands back, and its
// eventfd), reads every ready connection once (recvfrom MSG_DONTWAIT; the
// socket stays blocking for the validator), stages every complete request's
// calls straight into ring entries (node/rpc_pool.tl rfr_dispatch: hex,
// hash, decode, the sender queued for the batched recovery), recovers all
// queued senders in one batch (crypto/hooks.tl srq_flush, 8-lane IFMA) and
// posts them with one store of the ring's posted word. It never waits on
// admission: a request stays pending on its connection until the
// validator's thread (node/val_rpc.tl vr_fr_drain, pl_admit) has answered
// all its entries, and each loop answers, in order per connection
// (HTTP/1.1 pipelining as rh_serve_all), every request whose entries are
// done, one send per connection (fw_out). The validator writes the worker's
// eventfd after answering it only while the worker sleeps with entries out
// (its asleep word); a 2 ms timeout covers a missed store order (xe's
// worker fences between its asleep word and its read of the ring's tail,
// so it does not miss one). In xe builds a loop that finds records decided
// answers them (fw_out) before it reads, stages and recovers new requests,
// then again at its end. A request with
// any other method, a transaction over RFR_RAW bytes, a WebSocket upgrade
// or a request too large for a connection's buffer goes to the validator
// with the connection (its fd number, fw_hand; node/rpc_workers.tl rwp_recv) once its
// earlier answers are written, as before. With io_uring (store/uring.tl
// ur_sk_*; TL_FW_URING=0 turns it off) a loop's reads, and its sends, go
// in one io_uring_enter each when there are two or more (fw_rbatch,
// fw_sbatch). With TL_FW_ZC=1 (and io_uring) a loop's wait, its eventfd
// write and its sends go in one io_uring_enter (fw_zwait: an
// IORING_OP_EPOLL_WAIT kept in flight on the worker's set, the timeout
// IORING_ENTER_EXT_ARG's; epoll_wait(2) as before on a kernel without it),
// and the clock is read only by a loop that uses it (fw_clock).
// TL_FW_STATS=1: a line a second per worker on stderr (fw_stats: loops,
// requests, syscalls by kind, CPU). Raw syscalls: epoll_ctl 233 and
// epoll_wait 232 (fw_ep); recvfrom 45, sendto 44, accept 43, setsockopt
// 54, poll 7, write 1, close 3, clock_gettime 228 typed. Names fw_.

@deterministic;

// The ring (shared, mapped by rfr_start before the clones): 128 bytes per
// slot (RWP_MAX; the last is the hold word), then RFR_N entries of RFR_ES
// bytes per worker. A worker's header: posted at +0, requests held +8, calls
// refused +16, ms held +24, asleep +32, connections +40, loops +48, reads
// and writes on connections +56 (the worker's line);
// done at +64 (the validator's). An entry (rfr_ent): n at +0, flags at +8
// (1: the sender at +48 was recovered), the hash at +16; the validator's
// answer: pl_admit's result at +72, then the error's sign, code, message
// length, data flag, data kind and data length at +80..+120, the message at
// +256, the data at +4352; the raw bytes at +8448. Between, at +128..+256
// and in the message area until the validator answers: the worker's
// precompute of the admission (node/adm_fast.tl AFE_*, af_wpre, af_wfin),
// against the head the validator publishes in header slot 62 (AF_PUB).
const FW_MAX = 16;           // front workers at most
// 1 in STATE_FILES=xe builds (node/sources.sh links a copy of this file with
// it set): eth_sendRawTransaction requests of xe's hot shape go through xe's
// intake (src-tl/xe/xe_in.tl, TL_XE_SRC=1); 0 everywhere else, where the
// branches on it compile to nothing.
const FW_XE = 0;
const RFR_N = 4096;          // ring entries per front worker (a power of two; RFR_MAXB)
const RFR_ES = 12288;        // entry bytes
const RFR_RAW = 3840;        // raw transaction bytes an entry holds
const RFR_MAXB = 4096;       // calls of one request a front worker answers itself
const RFR_EMSG = 256;
const RFR_EDATA = 4352;
const RFR_EBYTES = 8448;
const FW_RING0 = 805314560;  // 128 * RWP_MAX + FW_MAX * RFR_N * RFR_ES
const FW_RING = 805445632;   // FW_RING0 + FW_MAX * FW_MAX * FW_MB (the balance mailboxes, fw_bal_box)
var fw_ring: u64;            // the ring (nd_mmap_shared)
var rfr_hold_ms: Millis;     // the validator's TL_RPC_HOLD_MS, set before the fork
var fw_pep: [u64; 16];       // each worker's own epoll set + 1 (node/rpc_workers.tl rwp_fresh)
var vr_fr_e: u64;            // the validator: the entry pl_admit is admitting (node/val_rpc.tl vr_fr_one)
var vr_n_fr: u64;            // and the calls it admitted from the rings
var fw_efd: [u64; 16];       // and its eventfd + 1

// Worker s's header, and its entry for ring position i.
@halts("unreviewed") @span(return, 128) fn rfr_hdr(s: u64) -> u64 {
    if fw_ring == 0 || s >= 64 {
        rt_fatal(93);
    }
    return mem_sl(fw_ring, FW_RING, 128 * s, 128);
}

@halts("unreviewed") @span(return, RFR_ES) fn rfr_ent(s: u64, i: u64) -> u64 {
    if fw_ring == 0 || s >= FW_MAX {
        rt_fatal(93);
    }
    return mem_sl(fw_ring, FW_RING, 8192 + (s * RFR_N + (i & 4095)) * RFR_ES, RFR_ES);
}

// The validator: worker s woken after its answers (only while it sleeps
// with entries out: its asleep word).
var fw_one: [u8; 8];
var fw_xone: [u8; 8];
// the world seam: thin syscall wrappers a simulation world replaces
world rpc_fw_os { clock: fw_clk; net: fw_ep; env: fw_rlimit; out: fw_write; }

@total fn rfr_wake(s: u64) -> u64 {
    if s >= FW_MAX || fw_efd[s] == 0 {
        return 0;
    }
    let h = rfr_hdr(s);
    mfence();
    if load64(h + 32) == 0 {
        return 0;
    }
    store64(bufaddr(fw_one), 1);
    return fw_write(wsub(fw_efd[s], 1), bufaddr(fw_one), 8);
}

// The seam's write(2): n bytes at p to fd (an eventfd's 8, the stats line).
@total @span(p, n) fn fw_write(fd: u64, p: u64, n: u64) -> u64 {
    return syscall6(1, fd, p, n, 0, 0, 0);
}

// Holding under a backlog (node/val_rpc.tl vr_hold_tick): the validator
// sets the hold word while its pool's pending subpool is TL_RPC_HOLD deep
// or more. A front worker then stages no request with an
// eth_sendRawTransaction call: it leaves it on its connection (its loop
// waking every 2 ms) for up to rfr_hold_ms, so a client's requests wait at
// the RPC, then answers every call "txpool is full" (-32003) before its hex
// is decoded or a sender recovered. Counted in the worker's header.
@nondeterministic("sets the RPC front workers' shared hold word and wakes them through their eventfds: transaction intake backpressure, timing-dependent by design and outside block execution") @total fn rfr_hold_set(v: u64) -> u64 {
    if fw_ring == 0 {
        return 0;
    }
    store64(rfr_hdr(63), v);
    if v == 0 {
        let s = 0;
        while s < FW_MAX fuel FW_MAX {
            if fw_efd[s] != 0 {
                store64(bufaddr(fw_one), 1);
                syscall6(1, wsub(fw_efd[s], 1), bufaddr(fw_one), 8, 0, 0, 0);
            }
            s = s + 1;
        }
    }
    return 0;
}

// The validator: worker header word off summed over the front workers.
@total fn rfr_hold_sum(off: u64) -> u64 {
    if fw_ring == 0 || off > 120 {
        return 0;
    }
    let s = 0;
    let t = 0;
    while s < rwp_n && s < FW_MAX fuel FW_MAX {
        t = wadd(t, load64(rfr_hdr(s) + off));
        s = s + 1;
    }
    return t;
}

// The ring, mapped once before the workers fork (node/rpc_workers.tl
// rfr_start).
@nondeterministic("creates the xe eventfd and maps the RPC front workers' shared request ring before they fork: RPC serving only, not block results") fn fw_map() -> u64 {
    if FW_XE == 1 && np_xfd == 0 {
        // xe: the eventfd the workers write after publishing records, which
        // the consensus process polls with its network (net/peers.tl np_poll)
        let ef = syscall6(290, 0, 2048, 0, 0, 0, 0);
        if sk_bad(ef) == 0 {
            np_xfd = wadd(ef, 1);
        }
    }
    if fw_ring == 0 {
        fw_ring = nd_mmap_sparse(FW_RING);
        nd_pool_note(fw_ring, FW_RING, ND_P_FW_RING);
    }
    fw_nofile();
    return 0;
}

// The open-file limit (RLIMIT_NOFILE, 7) of the validator's process, which
// its front workers share (one file table, CLONE_FILES), raised to its hard
// limit, at most FW_NOFILE: at the usual soft limit of 1,024 the workers
// held ~990 connections, accept failed with EMFILE, and every further client
// (txgen's ~2,000 connections at 150k tx/s, an eth_blockNumber) waited in the
// listener's queue until load stopped. Rust tempo and txgen raise theirs too.
const FW_NOFILE = 65536;
var fw_rl: [u8; 16];
// getrlimit(2) (op 97) or setrlimit(2) (op 160) of RLIMIT_NOFILE with the
// 16-byte rlimit buffer fw_rl; 22 for any other op.
@total fn fw_rlimit(op: u64) -> u64 {
    if op == 97 {
        return syscall6(97, 7, bufaddr(fw_rl), 0, 0, 0, 0);
    }
    if op == 160 {
        return syscall6(160, 7, bufaddr(fw_rl), 0, 0, 0, 0);
    }
    return 22;
}
fn fw_nofile() -> u64 {
    if fw_rlimit(97) != 0 {
        return 0;
    }
    let want = FW_NOFILE;
    let hard = mem_ld64(bufaddr(fw_rl), 2, 1);
    if hard < want {
        want = hard;
    }
    if mem_ld64(bufaddr(fw_rl), 2, 0) >= want {
        return 0;
    }
    mem_st64(bufaddr(fw_rl), 2, 0, want);
    return fw_rlimit(160);
}

// epoll(7): op 0 waits for at most n events into ev (12 bytes each: u32
// events, u64 data, packed), else epoll_ctl of fd with the event at ev;
// -EINVAL for n 0. The wait's count is a constant per call, as the
// epoll_wait contract proves 12 bytes per event: FW_EV (256) when n is at
// least that, else 16 when n is, else 1 (its waits pass FW_EV and 16).
@blocks(ms) @total @span(ev, n * 12) fn fw_ep(ep: u64, op: u64, fd: u64, ev: u64, n: u64, ms: u64) -> u64 {
    if n == 0 {
        return wsub(0, 22);
    }
    if op == 0 {
        if n >= FW_EV {
            return syscall6(232, ep, ev, FW_EV, ms, 0, 0);
        }
        if n >= 16 {
            return syscall6(232, ep, ev, 16, ms, 0, 0);
        }
        return syscall6(232, ep, ev, 1, ms, 0, 0);
    }
    return syscall6(233, ep, op, fd, ev, 0, 0);
}

// A request body p..p+n through node/rpc.tl (rpc_ws.tl's forwarder) in a
// front worker: ph 1 stages its eth_sendRawTransaction calls into the ring
// from position a on, b entries at most (node/rpc_pool.tl rfr_dispatch):
// how many (rfr_main 1: the validator serves the request; rfr_again 1: the
// ring had no room; rfr_ci its calls); ph 2 answers it into rj from the
// entries from a on (b 1: every call was staged).
@span(p, n) fn fw_rpc(ph: u64, a: u64, b: u64, p: u64, n: u64) -> u64 {
    rfr_ph = ph;
    rfr_base = a;
    rfr_room = b;
    rfr_all = b;
    rfr_ns = 0;
    rfr_k = 0;
    rfr_ci = 0;
    rfr_main = RfrMain.Here;
    rfr_again = RfrAgain.No;
    rpc_handle(p, n);
    rfr_ph = 0;
    return rfr_ns;
}

// node/rpc_pool.tl rfr_dispatch: a batch request's call whose verdict xe
// kept (src-tl/xe/xe_in.tl xin_bov), answered from it: 0 or 1, else 2.
fn fw_bov() -> u64 {
    if FW_XE == 1 {
        return xin_bov();
    }
    return 2;
}

// ---- a worker's state --------------------------------------------------------

const FW_CN = 2048 - TL_WASM_TF * (2048 - 64);          // connections per worker
const FW_IB = 1048576;       // a connection's request bytes
const FW_IBT = 2147483648 - TL_WASM_TF * (2147483648 - 67108864);   // FW_CN * FW_IB
const FW_OB = 65536;         // a connection's unsent answer bytes
const FW_OBT = 134217728 - TL_WASM_TF * (134217728 - 4194304);    // FW_CN * FW_OB
const FW_SB = 67108864;      // answers waiting behind earlier requests
const FW_PQ = 32;            // requests pending on a connection
const FW_PAB = 256;          // a pending request's precomputed answer (fw_pacell)
const FW_PAT = 16777216 - TL_WASM_TF * (16777216 - 524288);     // FW_CN * FW_PQ * FW_PAB
const FW_CW = 16;            // words per connection
const FW_EV = 256;           // events per epoll_wait
const FW_TAG_SH = 1099511627776;   // event data: the shared set (2^40)
const FW_TAG_EV = 2199023255552;   // and the eventfd (2^41)
const FW_EVM = 2147491845;   // EPOLLIN | EPOLLOUT | EPOLLRDHUP | EPOLLET
const FW_EAGAIN = 18446744073709551605;   // -11

// A connection's words (fw_c): its fd + 1 (0: free slot), the bytes read,
// the parse position (the first request not staged), the pending queue's
// head and length, the unsent answer bytes' start and end, flags, when its
// held request was first held (us + 1).
const FC_FD = 0;
const FC_RD = 1;
const FC_POS = 2;
const FC_QH = 3;
const FC_QN = 4;
const FC_OH = 5;
const FC_ON = 6;
const FC_FL = 7;
const FC_HOLD = 8;
const FC_PV = 9;             // the parsed request's position + 1 (fw_preq's cache; 0 none)
const FC_PHE = 10;           // its head's end
const FC_PCL = 11;           // its body length | 1 << 63 when it has an eth_send... call
const FC_RFT = 12;           // when its request first found the xe ring full (us + 1; fw_xring_full), 0: not waiting
const FC_LD = 13;            // bytes read on it since the last balance window (fw_bal_step)
const FL_ACT = 1;            // in fw_act
const FL_RD = 2;             // the socket may have more bytes
const FL_EOF = 4;            // the client sent its last bytes
const FL_CLOSE = 8;          // no keep-alive: closed once answered
const FL_HAND = 16;          // the request at pos goes to the validator once answered
const FL_DIRTY = 32;         // in fw_dirty
const FL_HUP = 64;           // an event saw the peer hang up: read to the end
const FL_BLK = 128;          // parsing waits on the ring or the hold
const FL_LISTS = 33;         // FL_ACT | FL_DIRTY: kept when the slot is freed

// A pending request (fw_q, 4 words): flags (1 staged, 2 keep-alive, 4
// every call staged) | the entries it staged << 8; its body's offset |
// length << 32; its first ring position; an immediate answer's stash offset
// | length << 32.
const FW_CWN = 32768 - TL_WASM_TF * (32768 - 1024);    // FW_CN * FW_CW: fw_c's words
const FW_QN = 262144 - TL_WASM_TF * (262144 - 8192);   // FW_PQ * FW_CN * 4: fw_q's words
var fw_c: [u64; FW_CWN];
var fw_q: [u64; FW_QN];
var fw_ib: u64;              // FW_CN request buffers (nd_mmap_shared)
var fw_ob: u64;              // FW_CN answer buffers
var fw_sb: u64;              // the stash
var fw_pa: u64;              // FW_CN * FW_PQ precomputed answers (fw_pacell)
var fw_n_pre: u64;           // answers written from them
var fw_sbn: u64;             // stash bytes used
var fw_sblive: u64;          // stashed answers not yet written
var fw_free: [u64; 2048];    // free connection slots
@capacity(FW_CN, drop, 16384) var fw_fn: u64;
var fw_nconn: u64;
var fw_act: [u64; 2048];     // connections to step
@capacity(FW_CN, drop, 16384) var fw_actn: u64;
var fw_dirty: [u64; 2048];   // connections with answer bytes to send
@capacity(FW_CN, drop, 16384) var fw_dn: u64;
var fw_hc: [u64; 4096];      // staged requests in post order: connection,
var fw_he: [u64; 4096];      // and the ring position past its entries
var fw_hh: u64;
@capacity(RFR_N, drop, 131072) var fw_hn: u64;
var fw_ans: [u8; 4096];      // per ring entry: answered (or abandoned)
var fw_cur: u64;             // the next ring position to stage
var fw_cons: u64;            // ring positions below this are free again
var fw_done: u64;            // the done word the last answer pass saw
// Wait: a request outgrew the ring's room, so nothing is staged until it is empty.
machine FwDwait {
    Go, Wait;
    Go -> Wait;
    Wait -> Wait;
    * -> Go;
}
var fw_dwait: FwDwait;
// Held: a request waits on the hold this loop.
machine FwHeld {
    No, Held;
    No -> Held;
    Held -> Held;
    * -> No;
}
var fw_held: FwHeld;
// Ready: a connection can progress without an event.
machine FwGo {
    Idle, Ready;
    Idle -> Ready;
    Ready -> Ready;
    * -> Idle;
}
var fw_go: FwGo;
var fw_ep0: u64;             // this worker's epoll set
var fw_qi: [u64; 256];       // per recovery queue position: its ring position + 1
var fw_ev: [u8; 3072];       // FW_EV events
var fw_sev: [u8; 192];       // 16 events of the shared set
var fw_cev: [u8; 16];        // one event for epoll_ctl
var fw_hd: [u8; 256];        // an answer's head
var fw_ts: [u8; 16];
var fw_pf: [u8; 8];
var fw_opt: [u8; 8];
var fw_iter: u64;
var fw_nsys: u64;            // reads and writes on connections
// Ring: reads and writes go in io_uring batches; Plain: one syscall each.
machine FwUr {
    Plain, Ring;
    Plain -> Ring;
    Ring -> Ring;
}
var fw_ur: FwUr;
var fw_k_ur: [u8; 16] = "TL_FW_URING=";
var fw_k_zc: [u8; 16] = "TL_FW_ZC=";
var fw_k_st: [u8; 16] = "TL_FW_STATS=";
// TL_FW_ZC=1 with io_uring (fw_zw, fw_zwait, fw_clock), and TL_FW_STATS=1
// (fw_stats): each read once at the worker's start (machines).
enum FwZc {
    Off,
    On,
}
enum FwStats {
    Off,
    On,
}
var fw_zc: FwZc;
var fw_st: FwStats;
var fw_st_t: u64;            // the next stats line (us)
var fw_n_ep: u64;            // counters: epoll_wait calls, clock reads, eventfd writes,
var fw_n_clk: u64;           // recvfrom and sendto calls (one per syscall), requests taken
var fw_n_efd: u64;
var fw_n_rcv: u64;
var fw_n_snd: u64;
var fw_n_req: u64;
var fw_n_zw: u64;            // fw_zwait's enters
var fw_n_early: u64;         // requests refused before any decode (fw_xearly)
var fw_n_rfull: u64;         // requests refused after waiting FW_RFULL_US on a full ring (fw_xring_full)
var fw_k_early: [u8; 16] = "TL_FW_EARLY=";
// TL_FW_EARLY=1 (default 0): fw_xearly on, read once at the worker's start;
// TL_FW_RFULL=1 (default 0): fw_xring_full's bound on a full ring's wait;
// fw_xfull's hysteresis: admitting, or refusing from fw_xhi on until below
// fw_xlo (machines).
enum FwEarly {
    Off,
    On,
}
enum FwXf {
    Admit,
    Refuse,
}
var fw_early: FwEarly;
enum FwRfull {
    Off,
    On,
}
var fw_rfull: FwRfull;
var fw_k_rfull: [u8; 16] = "TL_FW_RFULL=";
var fw_xpool: u64;           // xe: admission's pooled count as this loop read it
var fw_xf: FwXf;
var fw_xhi: u64;             // its thresholds: xin_full_at() and FW_XGAP below, or TL_FW_XHI (tests) and 15/16 of it
var fw_xlo: u64;
var fw_k_xhi: [u8; 16] = "TL_FW_XHI=";
const FW_UD_SND = 65536;     // a batched op's user data: a send's is FW_UD_SND + its connection (a receive's the connection)
const FW_UD_EFD = 131072;    // and the eventfd write's
var fw_ln: [u8; 512];        // the stats line
var fw_lk: [u8; 128] = "fw_stats s= pid= loops= req= ep= zw= ent= clk= efd= rcv= snd= ut= st= cpu= zc= early= rec= xp= xi= xf= rfull= fy= fyus= mo= mi=";

@total fn fw_cg(c: u64, f: u64) -> u64 {
    if c >= FW_CN || f >= FW_CW {
        return 0;
    }
    return fw_c[c * FW_CW + f];
}

@total fn fw_cs(c: u64, f: u64, v: u64) -> u64 {
    if c >= FW_CN || f >= FW_CW {
        return 0;
    }
    fw_c[c * FW_CW + f] = v;
    return 0;
}

@total fn fw_fset(c: u64, b: u64) -> u64 {
    return fw_cs(c, FC_FL, fw_cg(c, FC_FL) | b);
}

@total fn fw_fclr(c: u64, b: u64) -> u64 {
    return fw_cs(c, FC_FL, fw_cg(c, FC_FL) & (18446744073709551615 - b));
}

@total fn fw_has(c: u64, b: u64) -> u64 {
    if (fw_cg(c, FC_FL) & b) != 0 {
        return 1;
    }
    return 0;
}

// Word f of connection c's j-th pending request. Queue position i of every
// connection is one run of FW_CN entries (i-major), and a queue that empties
// starts again at position 0 (fw_answer_conn): a worker's pending requests
// sit in the first runs, a few pages of fw_q and fw_pa however many
// connections it holds, where c-major cells left two pages of fw_pa and
// fw_q's 1 KiB written for every connection (its private memory).
@total fn fw_qa(c: u64, j: u64, f: u64) -> u64 {
    let i = wadd(fw_cg(c, FC_QH), j) % FW_PQ;
    if c >= FW_CN || f >= 4 {
        return 0;
    }
    return (i * FW_CN + c) * 4 + f;
}

@total fn fw_qg(c: u64, j: u64, f: u64) -> u64 {
    let a = fw_qa(c, j, f);
    if a >= FW_QN {
        return 0;
    }
    return fw_q[a];
}

@total fn fw_qs(c: u64, j: u64, f: u64, v: u64) -> u64 {
    let a = fw_qa(c, j, f);
    if a >= FW_QN {
        return 0;
    }
    fw_q[a] = v;
    return 0;
}

// Connection c's request and answer buffers.
@halts("unreviewed") @span(return, FW_IB) fn fw_ibuf(c: u64) -> u64 {
    if fw_ib == 0 || c >= FW_CN {
        rt_fatal(93);
    }
    return mem_sl(fw_ib, FW_IBT, c * FW_IB, FW_IB);
}

@halts("unreviewed") @span(return, FW_OB) fn fw_obuf(c: u64) -> u64 {
    if fw_ob == 0 || c >= FW_CN {
        rt_fatal(93);
    }
    return mem_sl(fw_ob, FW_OBT, c * FW_OB, FW_OB);
}

// Connection c's pending request j's precomputed answer: the body staging
// rendered when every call was staged, each with its hash as its result
// (node/rpc_pool.tl rfr_dispatch), which is the answer when the validator
// admitted them all (fw_answer).
@halts("unreviewed") @span(return, FW_PAB) fn fw_pacell(c: u64, j: u64) -> u64 {
    if fw_pa == 0 || c >= FW_CN {
        rt_fatal(93);
    }
    let i = wadd(fw_cg(c, FC_QH), j) % FW_PQ;
    return mem_sl(fw_pa, FW_PAT, (i * FW_CN + c) * FW_PAB, FW_PAB);
}

// 1 when the validator admitted each of ring entries [a, a + n) (pl_admit's
// result 0, the answer node/rpc_workers.tl rfr_reply gives as the hash).
@total fn fw_pass(a: u64, n: u64) -> u64 {
    let k = 0;
    while k < n && k < RFR_MAXB fuel RFR_MAXB {
        if load64(rfr_ent(rwp_ms, wadd(a, k)) + 72) != 0 {
            return 0;
        }
        k = k + 1;
    }
    return 1;
}

@halts("unreviewed") @span(return, FW_SB) fn fw_sbuf() -> u64 {
    if fw_sb == 0 {
        rt_fatal(93);
    }
    return mem_sl(fw_sb, FW_SB, 0, FW_SB);
}

// The seam's clock_gettime(2) in us: CLOCK_MONOTONIC (id 1), or this
// thread's CPU clock (id 3, CLOCK_THREAD_CPUTIME_ID: fw_stats).
@total fn fw_clk(id: u64) -> u64 {
    if id == 3 {
        syscall6(228, 3, bufaddr(fw_ts), 0, 0, 0, 0);
    } else {
        syscall6(228, 1, bufaddr(fw_ts), 0, 0, 0, 0);
    }
    return wadd(wmul(load64(bufaddr(fw_ts)), 1000000), load64(bufaddr(fw_ts) + 8) / 1000);
}

@total fn fw_now_us() -> u64 {
    return fw_clk(1);
}

@total fn fw_ctl(op: u64, fd: u64, data: u64, ev: u64) -> u64 {
    store64(bufaddr(fw_cev), (ev & 4294967295) | (data << 32));
    store64(bufaddr(fw_cev) + 8, data >> 32);
    return fw_ep(fw_ep0, op, fd, bufaddr(fw_cev), 1, 0);
}

@total fn fw_activate(c: u64) -> u64 {
    if c >= FW_CN || fw_has(c, FL_ACT) == 1 || fw_actn >= FW_CN {
        return 0;
    }
    fw_fset(c, FL_ACT);
    fw_act[fw_actn] = c;
    fw_actn = fw_actn + 1;
    return 0;
}

@total fn fw_mark_dirty(c: u64) -> u64 {
    if c >= FW_CN || fw_has(c, FL_DIRTY) == 1 || fw_dn >= FW_CN {
        return 0;
    }
    fw_fset(c, FL_DIRTY);
    fw_dirty[fw_dn] = c;
    fw_dn = fw_dn + 1;
    return 0;
}

// Ring entries [a, a + n) answered (their request done or its connection gone).
@total fn fw_mark(a: u64, n: u64) -> u64 {
    let k = 0;
    while k < n && k < RFR_N fuel RFR_N {
        fw_ans[wadd(a, k) & 4095] = 1;
        k = k + 1;
    }
    return 0;
}

// The queued recoveries done; each valid one marks its entry's sender found
// (node/rpc_pool.tl rfr_dispatch queues them).
@total fn fw_flush() -> u64 {
    let n = srq_flush();
    let i = 0;
    while i < n && i < 256 fuel 256 {
        if srq_rc[i] == 0 && fw_qi[i] != 0 {
            let e = rfr_ent(rwp_ms, wsub(fw_qi[i], 1));
            store64(e + 8, 1);
            af_wfin(e);
        }
        fw_qi[i] = 0;
        i = i + 1;
    }
    return n;
}

// node/rpc_pool.tl rfr_dispatch's staged call at ring position i,
// decoded as slot t (POOL: not one transaction): its sender, as pl_admit
// would recover it (a 0x76 transaction's only with a primitive secp256k1
// signature, sighash.tl tx_direct_secp), queued for the batched recovery
// (crypto/hooks.tl srq_*: one inversion for up to EB_MAX signatures),
// flushed when the queue fills and once per loop (fw_flush); and the
// admission's stateless part (node/adm_fast.tl af_wpre, then af_wfin once
// the sender is known).
var fw_fph: [u8; 32];

fn fw_sender(t: u64, i: u64) -> u64 {
    let e = rfr_ent(rwp_ms, i);
    store64(e + 8, 0);
    store64(e + AFE_FL, 0);
    if t >= POOL {
        return 0;
    }
    if tx_direct_secp(t) == 1 && (TxType(pool_o(t)) != TxType.Tempo || pool_p(fld(pool_v(t), T_FEE_PAYER)) == 0) {
        let pos = srq_arm(e + 48);
        let rc = recover_sender(t, e + 48);
        srq_disarm();
        if rc != IfRes.Ok {
            return 0;
        }
        af_wpre(t, e, rc);
        if srq_n > pos && pos < 256 {
            fw_qi[pos] = wadd(i, 1);
            if srq_full() == 1 {
                fw_flush();
            }
        } else {
            store64(e + 8, 1);
            af_wfin(e);
        }
        return 0;
    }
    let rc = recover_sender(t, e + 48);
    if rc != IfRes.Ok {
        return 0;
    }
    let fl = 1;
    if TxType(pool_o(t)) == TxType.Tempo {
        if sg_user != 0 && sh_buf != 0 {
            mem_copy(mem_sl(e, RFR_ES, 136, 20), mem_sl(sh_buf, 128, 64, 20), 20);
            fl = fl | 2 | ((sg_prim & 255) << 8);
        }
        if pool_p(fld(pool_v(t), T_FEE_PAYER)) != 0 {
            if tx_fee_payer_hash(t, mem_sl(e, RFR_ES, 48, 20), bufaddr(fw_fph)) == 0 && sh_r != 0 && sh_s != 0 {
                if secp256k1_recover(bufaddr(fw_fph), sh_recid, sh_r, sh_s, mem_sl(e, RFR_ES, 160, 20)) == 0 {
                    fl = fl | 4;
                }
            }
        }
    }
    store64(e + 8, fl);
    return 0;
}

// ---- connections -----------------------------------------------------------

// Closes connection c; its pending requests' entries are abandoned.
@nondeterministic("closes an RPC client's socket and abandons its pending requests: client connections are outside consensus") fn fw_close(c: u64) -> u64 {
    let fd1 = fw_cg(c, FC_FD);
    if fd1 == 0 || c >= FW_CN {
        return 0;
    }
    if FW_XE == 1 {
        xin_fw_closed(c);
    }
    let qn = fw_cg(c, FC_QN);
    let j = 0;
    while j < qn && j < FW_PQ fuel FW_PQ {
        let w0 = fw_qg(c, j, 0);
        if (w0 & 1) == 1 {
            fw_mark(fw_qg(c, j, 2), w0 >> 8);
        } else if fw_sblive > 0 {
            fw_sblive = fw_sblive - 1;
        }
        j = j + 1;
    }
    syscall6(3, fd1 - 1, 0, 0, 0, 0, 0);
    return fw_close_slot(c);
}

// Connection c's slot free again.
@total fn fw_close_slot(c: u64) -> u64 {
    if c >= FW_CN {
        return 0;
    }
    let keep = fw_cg(c, FC_FL) & FL_LISTS;
    let f = 0;
    while f < FW_CW fuel FW_CW {
        fw_cs(c, f, 0);
        f = f + 1;
    }
    fw_cs(c, FC_FL, keep);
    if fw_fn < FW_CN {
        fw_free[fw_fn] = c;
        fw_fn = fw_fn + 1;
    }
    if fw_nconn > 0 {
        fw_nconn = fw_nconn - 1;
    }
    store64(rfr_hdr(rwp_ms) + 40, fw_nconn);
    return 0;
}

// A connection fd (accepted, or handed back by the validator) into a slot
// and this worker's set, once: edge-triggered, TCP_NODELAY.
@nondeterministic("takes an accepted RPC client socket into a front worker's slot and epoll set (setsockopt, close on failure): RPC serving only") fn fw_adopt(fd: u64) -> u64 {
    if fw_fn == 0 || fw_fn > FW_CN {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        return 0;
    }
    fw_fn = fw_fn - 1;
    let c = fw_free[fw_fn];
    if c >= FW_CN {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        return 0;
    }
    let keep = fw_cg(c, FC_FL) & FL_LISTS;
    let f = 0;
    while f < FW_CW fuel FW_CW {
        fw_cs(c, f, 0);
        f = f + 1;
    }
    fw_cs(c, FC_FL, keep);
    fw_cs(c, FC_FD, wadd(fd, 1));
    store64(bufaddr(fw_opt), 1);
    syscall6(54, fd, 6, 1, bufaddr(fw_opt), 4, 0);
    if sk_bad(fw_ctl(1, fd, c + 1, FW_EVM)) {
        syscall6(3, fd, 0, 0, 0, 0, 0);
        fw_cs(c, FC_FD, 0);
        if fw_fn < FW_CN {
            fw_free[fw_fn] = c;
            fw_fn = fw_fn + 1;
        }
        return 0;
    }
    fw_nconn = wadd(fw_nconn, 1);
    store64(rfr_hdr(rwp_ms) + 40, fw_nconn);
    return 0;
}

// What the shared set holds: new connections on a listener (fewer when this
// worker holds more than the others) and connections the validator kept.
@nondeterministic("accepts RPC client connections from the shared listener set, balanced by the other workers' connection counts: depends on clients and worker timing") fn fw_take() -> u64 {
    let n = fw_ep(wsub(rwp_ep, 1), 0, 0, bufaddr(fw_sev), 16, 0);
    if sk_bad(n) || n > 16 {
        return 0;
    }
    let lo = fw_nconn;
    let s = 0;
    while s < rwp_n && s < FW_MAX fuel FW_MAX {
        let k = load64(rfr_hdr(s) + 40);
        if s != rwp_ms && k < lo {
            lo = k;
        }
        s = s + 1;
    }
    let quota = 32;
    if fw_nconn > wadd(lo, 8) {
        quota = 1;
    }
    let i = 0;
    while i < n fuel 16 {
        let fd = load64(bufaddr(fw_sev) + 12 * i + 4) & 4294967295;
        if (rh_lfd != 0 && fd == rh_lfd - 1) || (rh_lfd2 != 0 && fd == rh_lfd2 - 1) {
            let a = 0;
            while a < quota fuel 32 {
                let c = syscall6(43, fd, 0, 0, 0, 0, 0);
                if sk_bad(c) {
                    break;
                }
                fw_adopt(c);
                a = a + 1;
            }
        } else {
            fw_ep(wsub(rwp_ep, 1), 2, fd, bufaddr(fw_cev), 1, 0);
            fw_adopt(fd);
        }
        i = i + 1;
    }
    return 0;
}

// The unsent answer bytes of c written without waiting (wait 0), or waiting
// up to 5 s at a time for room (wait 1); a failed connection is closed. 1
// when all were written.
@nondeterministic("writes a connection's queued RPC answer bytes (send, poll for room, close on failure): output to RPC clients") fn fw_send(c: u64, wait: u64) -> u64 {
    let ob = fw_obuf(c);
    let fd1 = fw_cg(c, FC_FD);
    let oh = fw_cg(c, FC_OH);
    let on = fw_cg(c, FC_ON);
    if fd1 == 0 {
        return 0;
    }
    if on > FW_OB || oh > on {
        fw_close(c);
        return 0;
    }
    let k = 0;
    while oh < on && k < 1048576 fuel 1048576 {
        let m = on - oh;
        let r = syscall6(44, fd1 - 1, mem_sl(ob, FW_OB, oh, m), m, 16448, 0, 0);
        fw_nsys = wadd(fw_nsys, 1);
        fw_n_snd = wadd(fw_n_snd, 1);
        if r == FW_EAGAIN {
            if wait == 0 {
                break;
            }
            store64(bufaddr(fw_pf), (fd1 - 1) | (4 << 32));
            if syscall6(7, bufaddr(fw_pf), 1, 5000, 0, 0, 0) != 1 {
                fw_close(c);
                return 0;
            }
        } else if sk_bad(r) || r == 0 || r > m {
            fw_close(c);
            return 0;
        } else {
            oh = oh + r;
        }
        k = k + 1;
    }
    if oh >= on {
        fw_cs(c, FC_OH, 0);
        fw_cs(c, FC_ON, 0);
        return 1;
    }
    fw_cs(c, FC_OH, oh);
    fw_cs(c, FC_ON, on);
    return 0;
}

// n bytes at src to connection c after its unsent ones: into its answer
// buffer (sent at the loop's end), else (they do not fit) after the buffer
// was written, waiting; 1 when the connection failed.
@nondeterministic("queues RPC answer bytes for a client, or writes them at once when they do not fit (send, poll): output to RPC clients") @span(src, n) fn fw_put(c: u64, src: u64, n: u64) -> u64 {
    let ob = fw_obuf(c);
    let fd1 = fw_cg(c, FC_FD);
    let oh = fw_cg(c, FC_OH);
    let on = fw_cg(c, FC_ON);
    if fd1 == 0 || on > FW_OB || oh > on {
        return 1;
    }
    if n > FW_OB - on && oh > 0 {
        mem_copy(ob, mem_sl(ob, FW_OB, oh, on - oh), on - oh);
        on = on - oh;
        oh = 0;
        fw_cs(c, FC_OH, 0);
        fw_cs(c, FC_ON, on);
    }
    if n > FW_OB - on {
        if fw_send(c, 1) == 0 {
            return 1;
        }
        on = 0;
        if n > FW_OB {
            let k = 0;
            while k < n fuel 18446744073709551615 {
                let r = syscall6(44, fd1 - 1, src + k, n - k, 16448, 0, 0);
                if r == FW_EAGAIN {
                    store64(bufaddr(fw_pf), (fd1 - 1) | (4 << 32));
                    if syscall6(7, bufaddr(fw_pf), 1, 5000, 0, 0, 0) != 1 {
                        fw_close(c);
                        return 1;
                    }
                } else if sk_bad(r) || r == 0 || r > n - k {
                    fw_close(c);
                    return 1;
                } else {
                    k = k + r;
                }
            }
            return 0;
        }
    }
    if n > FW_OB - on {
        return 1;
    }
    mem_copy(mem_sl(ob, FW_OB, on, n), src, n);
    fw_cs(c, FC_ON, on + n);
    fw_mark_dirty(c);
    return 0;
}

// An answer's head in fw_hd for a body of n bytes (keep: the connection
// stays open): its length.
@total fn fw_head(keep: u64, n: u64) -> u64 {
    let hd = bufaddr(fw_hd);
    let h = 0;
    if keep == 1 {
        h = rh_crlf(hd, 256, bufaddr(rh_ok_ka), 80);
    } else {
        h = rh_crlf(hd, 256, bufaddr(rh_ok), 96);
    }
    if h > 200 {
        return 0;
    }
    let d = 1;
    let t = n;
    while t >= 10 && d < 24 fuel 24 {
        d = d + 1;
        t = t / 10;
    }
    let v = n;
    let k = d;
    while k > 0 fuel 24 {
        k = k - 1;
        store8(hd + h + k, '0' + v % 10);
        v = v / 10;
    }
    h = h + d;
    store8(hd + h, 13);
    store8(hd + h + 1, 10);
    store8(hd + h + 2, 13);
    store8(hd + h + 3, 10);
    return h + 4;
}

// The answer in rj (node/rpc_json.tl) to c, with its head.
fn fw_put_rj(c: u64, keep: u64) -> u64 {
    let bn = rj_n;
    if bn > RJ_CAP {
        fw_close(c);
        return 1;
    }
    let h = fw_head(keep, bn);
    if h == 0 || h > 256 || fw_put(c, bufaddr(fw_hd), h) != 0 {
        return 1;
    }
    if bn == 0 {
        return 0;
    }
    return fw_put(c, mem_sl(rj_mem(), RJ_CAP, 0, bn), bn);
}

// ---- requests --------------------------------------------------------------

// Where the head starting at pos ends (past its CRLF CRLF) in the rd bytes
// at b; 0 when it is not all here.
@total @span(b, FW_IB) fn fw_hend(b: u64, pos: u64, rd: u64) -> u64 {
    if rd > FW_IB || pos >= rd {
        return 0;
    }
    let i = pos + 3;
    while i < rd fuel FW_IB {
        if mem_ld8(b, FW_IB, i) == 10 && mem_ld8(b, FW_IB, i - 1) == 13 && mem_ld8(b, FW_IB, i - 2) == 10 && mem_ld8(b, FW_IB, i - 3) == 13 {
            return i + 1;
        }
        i = i + 1;
    }
    return 0;
}

// 1 when a header line among the head's bytes [pos, he) at b starts with
// the literal s (lower case, NUL-terminated in its sn bytes) after its
// newline; its value's start + 1 in fw_hv.
var fw_hv: u64;
@total @span(b, FW_IB, s, sn) fn fw_hline(b: u64, pos: u64, he: u64, s: u64, sn: u64) -> u64 {
    fw_hv = 0;
    if he > FW_IB || sn > 64 || pos >= he {
        return 0;
    }
    let ln = rh_lit_len(s, sn);
    let i = pos;
    while i < he && i < FW_IB && ln < he - i fuel FW_IB {
        if mem_ld8(b, FW_IB, i) == 10 {
            let r = FW_IB - i - 1;
            if rh_ieq(mem_sl(b, FW_IB, i + 1, r), r, s, sn) == 1 {
                fw_hv = wadd(wadd(i, 2), ln);
                return 1;
            }
        }
        i = i + 1;
    }
    return 0;
}

// Its Content-Length (wrapping, as rh_serve reads it), 0 when absent.
@total @span(b, FW_IB) fn fw_clen(b: u64, pos: u64, he: u64) -> u64 {
    if fw_hline(b, pos, he, bufaddr(rh_cl), 24) == 0 || fw_hv == 0 {
        return 0;
    }
    let q = fw_hv - 1;
    let t = 0;
    while t < 64 && q < FW_IB && mem_ld8(b, FW_IB, q) == ' ' fuel 64 {
        q = q + 1;
        t = t + 1;
    }
    let v = 0;
    t = 0;
    while t < 20 && q < FW_IB fuel 20 {
        let ch = mem_ld8(b, FW_IB, q);
        if ch < '0' || ch > '9' {
            break;
        }
        v = wadd(wmul(v, 10), ch - '0');
        q = q + 1;
        t = t + 1;
    }
    return v;
}

// Whether the connection stays open after this request (node/rpc_workers.tl
// rwp_keep): an HTTP/1.1 request line, no Connection: close.
@total @span(b, FW_IB) fn fw_keep(b: u64, pos: u64, he: u64) -> u64 {
    if he > FW_IB || pos >= he {
        return 0;
    }
    let i = pos;
    while i < he && i < FW_IB && 10 < he - i && mem_ld8(b, FW_IB, i) != 13 fuel FW_IB {
        i = i + 1;
    }
    if i < pos + 8 || rwp_has(mem_sl(b, FW_IB, i - 8, 8), 8, bufaddr(rwp_h11), 8) == 0 {
        return 0;
    }
    let at = pos;
    let t = 0;
    while t < 64 fuel 64 {
        if fw_hline(b, at, he, bufaddr(rwp_conn), 24) == 0 || fw_hv == 0 {
            return 1;
        }
        let j = fw_hv - 1;
        let u = 0;
        while u < 64 && j < FW_IB && mem_ld8(b, FW_IB, j) == ' ' fuel 64 {
            j = j + 1;
            u = u + 1;
        }
        if j < FW_IB {
            let jn = FW_IB - j;
            if rh_ieq(mem_sl(b, FW_IB, j, jn), jn, bufaddr(rwp_close), 8) == 1 {
                return 0;
            }
        }
        at = j;
        t = t + 1;
    }
    return 1;
}

// The hold (rfr_hold_set) for c's request body p..p+n: 1 to leave it for
// now, else 0 (rfr_shed 1: its calls are refused). more 1: c's buffer holds
// bytes read behind this request (pipelined), which waited behind it.
@span(p, n) fn fw_hold(c: u64, p: u64, n: u64, more: u64) -> u64 {
    let h = rfr_hdr(rwp_ms);
    let t0 = fw_cg(c, FC_HOLD);
    let w = load64(rfr_hdr(63));
    if w == 0 && t0 == 0 {
        return 0;
    }
    // the caller holds only requests with an eth_send... call (fw_preq)
    let now = wadd(fw_clock(), 1);
    if w != 0 {
        if t0 == 0 {
            t0 = now;
            fw_cs(c, FC_HOLD, t0);
            store64(h + 8, wadd(load64(h + 8), 1));
        }
        let ms = rfr_hold_ms;
        if ms > 3600000 {
            ms = 3600000;
        }
        if wsub(now, t0) < ms * 1000 {
            fw_held = FwHeld.Held;
            return 1;
        }
        rfr_shed = RfrShed.Shed;
    }
    if t0 != 0 {
        store64(h + 24, wadd(load64(h + 24), wsub(now, t0) / 1000));
        fw_cs(c, FC_HOLD, 0);
        // refused at the bound with requests read behind it: they have
        // waited since t0 too, so the next one's hold goes on from t0 (and
        // is refused at once while the hold lasts), never a whole
        // rfr_hold_ms again (k pipelined requests waited k times it)
        if rfr_shed == RfrShed.Shed && more == 1 {
            fw_cs(c, FC_HOLD, t0);
            store64(h + 8, wadd(load64(h + 8), 1));
        }
    }
    return 0;
}

// A request answered at once (nothing staged: every call refused or
// malformed): its answer now, or after the requests before it (stashed).
fn fw_immediate(c: u64, keep: u64) -> u64 {
    let qn = fw_cg(c, FC_QN);
    if qn == 0 {
        return fw_put_rj(c, keep);
    }
    let bn = rj_n;
    if fw_sblive == 0 {
        fw_sbn = 0;
    }
    let o = fw_sbn;
    let h = fw_head(keep, bn);
    if qn >= FW_PQ || bn > RJ_CAP || h == 0 || h > 256 || o > FW_SB {
        fw_close(c);
        return 1;
    }
    let room = FW_SB - o;
    if bn > room || h > room - bn {
        fw_close(c);
        return 1;
    }
    let sb = fw_sbuf();
    mem_copy(mem_sl(sb, FW_SB, o, h), bufaddr(fw_hd), h);
    mem_copy(mem_sl(sb, FW_SB, o + h, bn), mem_sl(rj_mem(), RJ_CAP, 0, bn), bn);
    fw_sbn = o + h + bn;
    fw_sblive = wadd(fw_sblive, 1);
    fw_qs(c, qn, 0, keep << 1);
    fw_qs(c, qn, 3, o | ((h + bn) << 32));
    fw_cs(c, FC_QN, qn + 1);
    return 0;
}

// Connection c's complete requests staged in order, while it, the ring and
// the hold allow.
// The complete request at pos on connection c (its rd bytes read): 1 with
// its head's end, body length and whether it sends a transaction in
// fw_p_he, fw_p_cl and fw_p_snd, else 0 (not all here yet, or handed to
// the validator: FL_HAND). Parsed once per request: a request that waits
// on the ring or the hold is looked at again every loop, so its head and
// the scan for its method are kept on the connection (FC_PV..FC_PCL,
// cleared when the connection's buffer moves or the request is done).
var fw_p_he: u64;
var fw_p_cl: u64;
var fw_p_snd: u64;
var fw_n_preq: u64;          // requests parsed
var fw_n_pcache: u64;        // and looked at again from the cache
@span(b, FW_IB) fn fw_preq(c: u64, b: u64, pos: u64, rd: u64, qn: u64) -> u64 {
    if rd > FW_IB || pos >= rd {
        return 0;
    }
    if fw_cg(c, FC_PV) == wadd(pos, 1) {
        let he0 = fw_cg(c, FC_PHE);
        let w = fw_cg(c, FC_PCL);
        let cl0 = w & 4294967295;
        if he0 > pos && he0 <= rd && cl0 <= rd - he0 {
            fw_p_he = he0;
            fw_p_cl = cl0;
            fw_p_snd = w >> 63;
            fw_n_pcache = wadd(fw_n_pcache, 1);
            return 1;
        }
        fw_cs(c, FC_PV, 0);
    }
    let he = fw_hend(b, pos, rd);
    if he == 0 || he <= pos {
        // a head past 64 KiB, or a request this buffer cannot hold: the
        // validator's rh_serve answers it (400, or reads the rest)
        if rd - pos >= 65536 || rd == FW_IB {
            fw_fset(c, FL_HAND);
        }
        return 0;
    }
    if he > rd {
        return 0;
    }
    let clen = fw_clen(b, pos, he);
    if fw_hline(b, pos, he, bufaddr(rwp_up), 16) == 1 || clen > FW_IB - (he - pos) {
        fw_fset(c, FL_HAND);
        return 0;
    }
    if clen > rd - he {
        if qn == 0 && clen > FW_IB - he {
            // room at the buffer's start: moved there for the rest
            mem_copy(b, mem_sl(b, FW_IB, pos, rd - pos), rd - pos);
            fw_cs(c, FC_RD, rd - pos);
            fw_cs(c, FC_POS, 0);
            fw_cs(c, FC_PV, 0);
            fw_go = FwGo.Ready;
        }
        return 0;
    }
    // only a request with an eth_send... call waits on the ring or the
    // hold; any other (eth_blockNumber, eth_getTransactionCount, ...)
    // stages nothing and goes to the validator at once, never behind
    // admission (under a send flood the rings stayed full for seconds
    // and such calls timed out)
    let snd = rwp_has(mem_sl(b, FW_IB, he, clen), clen, bufaddr(rwp_k2), 8);
    fw_p_he = he;
    fw_p_cl = clen;
    fw_p_snd = snd;
    fw_n_preq = wadd(fw_n_preq, 1);
    if clen <= 4294967295 {
        fw_cs(c, FC_PV, wadd(pos, 1));
        fw_cs(c, FC_PHE, he);
        fw_cs(c, FC_PCL, clen | (snd << 63));
    }
    return 1;
}

fn fw_parse(c: u64) -> u64 {
    fw_fclr(c, FL_BLK);
    let b = fw_ibuf(c);
    let steps = 0;
    while steps < FW_PQ fuel FW_PQ {
        steps = steps + 1;
        let fl = fw_cg(c, FC_FL);
        let pos = fw_cg(c, FC_POS);
        let rd = fw_cg(c, FC_RD);
        let qn = fw_cg(c, FC_QN);
        if fw_cg(c, FC_FD) == 0 || (fl & (FL_HAND | FL_CLOSE)) != 0 || qn >= FW_PQ || rd > FW_IB || pos >= rd {
            return 0;
        }
        if fw_preq(c, b, pos, rd, qn) == 0 {
            return 0;
        }
        let he = fw_p_he;
        let clen = fw_p_cl;
        let snd = fw_p_snd;
        let room = wsub(wadd(fw_cons, RFR_N), fw_cur);
        let body = mem_sl(b, FW_IB, he, clen);
        if FW_XE == 1 {
            if snd == 1 && fw_xearly(c, b, pos, he, clen) == 1 {
                fw_cs(c, FC_PV, 0);
                fw_n_req = wadd(fw_n_req, 1);
                continue;
            }
            if snd == 1 {
                let xs = xin_fw_try(c, b, pos, he, clen);
                let wr = 2;
                if xs == 3 {
                    wr = fw_xring_full(c, b, pos, he, clen);
                    if wr == 0 {
                        fw_fset(c, FL_BLK);
                        return 0;
                    }
                    if wr == 1 {
                        fw_cs(c, FC_PV, 0);
                        fw_n_req = wadd(fw_n_req, 1);
                        continue;
                    }
                }
                fw_cs(c, FC_RFT, 0);
                if xs == 1 {
                    fw_cs(c, FC_PV, 0);
                    fw_n_req = wadd(fw_n_req, 1);
                    continue;
                }
            }
        }
        if snd == 1 && (fw_dwait == FwDwait.Wait || room == 0 || room > RFR_N || fw_hn >= RFR_N) {
            fw_fset(c, FL_BLK);
            return 0;
        }
        if room > RFR_N {
            room = 0;
        }
        let more = 0;
        if wadd(he, clen) < rd {
            more = 1;
        }
        if snd == 1 && fw_hold(c, body, clen, more) == 1 {
            fw_fset(c, FL_BLK);
            return 0;
        }
        let keep = fw_keep(b, pos, he);
        let base = fw_cur;
        let ns = fw_rpc(1, base, room, body, clen);
        rfr_shed = RfrShed.No;
        if rfr_main == RfrMain.Main || rfr_again == RfrAgain.Again || ns > room {
            // nothing posted: the queued recoveries' entries are free again
            fw_flush();
            if rfr_main == RfrMain.Main {
                fw_fset(c, FL_HAND);
            } else {
                fw_dwait = FwDwait.Wait;
                fw_fset(c, FL_BLK);
            }
            return 0;
        }
        if ns == 0 {
            if fw_immediate(c, keep) != 0 {
                return 0;
            }
        } else {
            let fl2 = 1 | (keep << 1);
            if rfr_ci == ns {
                fl2 = fl2 | 4;
            }
            // every call staged: staging's answer (each call's hash as its
            // result) kept, the answer when all of them are admitted
            let pn = rj_n;
            if (fl2 & 4) != 0 && pn > 0 && pn <= FW_PAB {
                mem_copy(fw_pacell(c, qn), mem_sl(rj_mem(), RJ_CAP, 0, pn), pn);
                fl2 = fl2 | 16;
            } else {
                pn = 0;
            }
            fw_qs(c, qn, 0, fl2 | (ns << 8));
            fw_qs(c, qn, 1, he | (clen << 32));
            fw_qs(c, qn, 2, base);
            fw_qs(c, qn, 3, pn);
            fw_cs(c, FC_QN, qn + 1);
            fw_cur = wadd(base, ns);
            if fw_hn < RFR_N {
                let hi = wadd(fw_hh, fw_hn) & 4095;
                fw_hc[hi] = c;
                fw_he[hi] = fw_cur;
                fw_hn = fw_hn + 1;
            }
        }
        if fw_cg(c, FC_FD) == 0 {
            return 0;
        }
        fw_cs(c, FC_POS, he + clen);
        fw_cs(c, FC_PV, 0);
        fw_n_req = wadd(fw_n_req, 1);
        if keep == 0 {
            fw_fset(c, FL_CLOSE);
        }
    }
    return 0;
}

// A front worker's request as a session (tl0c/session.tl, docs/TYPESTATE.md):
// a pending request's staged admissions (a Staged: their count, 0 for none)
// are answered from the ring exactly once, and only once checked non-zero
// (127): a request that staged nothing has its answer already, and an
// answer read from the ring then would be a previous request's (#644).
session FrontReq {
    -> Staged by rfr_staged;
    Staged -> by fw_answer;
}

// The admissions connection c's first pending request staged (0: none).
@total fn rfr_staged(c: u64) -> Staged {
    return fw_qg(c, 0, 0) >> 8;
}

// Connection c's first pending request, its s staged calls done, answered
// from the ring (node/rpc.tl rpc_handle, answering).
fn fw_answer(s: Staged, c: u64) -> u64 {
    let w0 = fw_qg(c, 0, 0);
    let w1 = fw_qg(c, 0, 1);
    let base = fw_qg(c, 0, 2);
    let bo = w1 & 4294967295;
    let bn = w1 >> 32;
    fw_mark(base, w0 >> 8);
    if bo > FW_IB || bn > FW_IB - bo {
        fw_close(c);
        return 1;
    }
    // every call admitted: staging's answer, without parsing the request again
    let pn = fw_qg(c, 0, 3) & 4294967295;
    let bs = fw_qg(c, 0, 3) >> 32;
    if (w0 & 16) != 0 && pn > 0 && pn <= FW_PAB && fw_pass(base, w0 >> 8) == 1 {
        let h = fw_head((w0 >> 1) & 1, pn);
        if h == 0 || h > 256 || fw_put(c, bufaddr(fw_hd), h) != 0 {
            return 1;
        }
        fw_n_pre = wadd(fw_n_pre, 1);
        return fw_put(c, mem_sl(fw_pacell(c, 0), FW_PAB, 0, pn), pn);
    }
    let b = fw_ibuf(c);
    if FW_XE == 1 {
        xin_bov_arm(bs);
    }
    fw_rpc(2, base, (w0 >> 2) & 1, mem_sl(b, FW_IB, bo, bn), bn);
    if FW_XE == 1 {
        xin_bov_free(bs);
    }
    return fw_put_rj(c, (w0 >> 1) & 1);
}

// A stashed answer (fw_immediate) of c's first pending request written.
fn fw_unstash(c: u64) -> u64 {
    let w3 = fw_qg(c, 0, 3);
    let o = w3 & 4294967295;
    let n = w3 >> 32;
    if fw_sblive > 0 {
        fw_sblive = fw_sblive - 1;
    }
    if o > FW_SB || n > FW_SB - o {
        fw_close(c);
        return 1;
    }
    return fw_put(c, mem_sl(fw_sbuf(), FW_SB, o, n), n);
}

// Connection c (its fd, n request bytes at p not answered) handed to the
// validator (node/rpc_workers.tl rwp_recv): out of this worker's set, then
// its fd's number (one file table: CLONE_FILES) and n on the worker's
// socket, then the bytes; the validator owns the fd from here.
var fw_hm: [u8; 16];
@span(p, n) fn fw_hand(c: u64, fd: u64, p: u64, n: u64) -> u64 {
    fw_ctl(2, fd, 0, 0);
    if n == 0 || rwp_wsock == 0 {
        fw_close(c);
        return 0;
    }
    store64(bufaddr(fw_hm), fd);
    store64(bufaddr(fw_hm) + 8, n);
    if rh_write(rwp_wsock, bufaddr(fw_hm), 16) != 0 || rh_write(rwp_wsock, p, n) != 0 {
        fw_close(c);
        return 0;
    }
    fw_cs(c, FC_FD, 0);
    fw_cs(c, FC_QN, 0);
    fw_close_slot(c);
    return 0;
}

// Connection c's first pending request answered: from the ring when it
// staged admissions, else its stashed answer.
fn fw_answer_head(c: u64) -> u64 {
    if FW_XE == 1 {
        if (fw_qg(c, 0, 0) & 8) != 0 {
            return xin_fw_answer(c);
        }
    }
    let s = rfr_staged(c);
    if s == 0 {
        return fw_unstash(c);
    }
    return fw_answer(s, c);
}

// After connection c's requests were all answered: the request it hands to
// the validator, a close, or its unparsed bytes moved to its buffer's start.
fn fw_tail(c: u64) -> u64 {
    let fd1 = fw_cg(c, FC_FD);
    if fd1 == 0 || fw_cg(c, FC_QN) != 0 {
        return 0;
    }
    let pos = fw_cg(c, FC_POS);
    let rd = fw_cg(c, FC_RD);
    if pos > rd || rd > FW_IB {
        fw_close(c);
        return 0;
    }
    let b = fw_ibuf(c);
    if fw_has(c, FL_HAND) == 1 {
        if fw_send(c, 1) == 0 {
            return 0;
        }
        let m = rd - pos;
        fw_hand(c, fd1 - 1, mem_sl(b, FW_IB, pos, m), m);
        return 0;
    }
    if pos > 0 {
        mem_copy(b, mem_sl(b, FW_IB, pos, rd - pos), rd - pos);
        fw_cs(c, FC_RD, rd - pos);
        fw_cs(c, FC_POS, 0);
        fw_cs(c, FC_PV, 0);
    }
    if fw_has(c, FL_CLOSE) == 1 || (fw_has(c, FL_EOF) == 1 && fw_has(c, FL_BLK) == 0) {
        if fw_send(c, 0) == 1 {
            fw_close(c);
        }
    }
    return 0;
}

// Connection c's pending requests answered in order while their entries
// are done (below d).
fn fw_answer_conn(c: u64, d: u64) -> u64 {
    let did = 0;
    let k = 0;
    while k < FW_PQ fuel FW_PQ {
        k = k + 1;
        let qn = fw_cg(c, FC_QN);
        if fw_cg(c, FC_FD) == 0 || qn == 0 || qn > FW_PQ {
            break;
        }
        if FW_XE == 1 {
            if xin_fw_ready(c) == 0 {
                break;
            }
        }
        let ns = fw_qg(c, 0, 0) >> 8;
        if ns != 0 && wadd(fw_qg(c, 0, 2), ns) > d {
            break;
        }
        fw_answer_head(c);
        if fw_cg(c, FC_FD) == 0 {
            return 0;
        }
        // an empty queue starts again at position 0 (fw_qa)
        if qn == 1 {
            fw_cs(c, FC_QH, 0);
        } else {
            fw_cs(c, FC_QH, wadd(fw_cg(c, FC_QH), 1) % FW_PQ);
        }
        fw_cs(c, FC_QN, qn - 1);
        did = 1;
    }
    if did == 1 && fw_cg(c, FC_QN) == 0 {
        fw_tail(c);
        if fw_cg(c, FC_FD) != 0 && fw_cg(c, FC_POS) < fw_cg(c, FC_RD) {
            fw_activate(c);
            fw_go = FwGo.Ready;
        }
    }
    return 0;
}

// ---- the loop ----------------------------------------------------------------

// recvfrom's (or a batched recv's) result r on connection c: its bytes
// kept; FL_RD cleared once the socket is drained (a short read with no
// hang-up seen, EAGAIN, the end); a failed connection closed.
fn fw_rgot(c: u64, r: u64) -> u64 {
    let fd1 = fw_cg(c, FC_FD);
    let rd = fw_cg(c, FC_RD);
    if fd1 == 0 || rd >= FW_IB {
        return 0;
    }
    let room = FW_IB - rd;
    if r == FW_EAGAIN {
        fw_fclr(c, FL_RD);
        return 0;
    }
    if sk_bad(r) || r > room {
        fw_close(c);
        return 0;
    }
    if r == 0 {
        fw_fclr(c, FL_RD);
        fw_fset(c, FL_EOF);
        return 0;
    }
    fw_cs(c, FC_RD, rd + r);
    fw_cs(c, FC_LD, wadd(fw_cg(c, FC_LD), r));
    if r < room && fw_has(c, FL_HUP) == 0 {
        fw_fclr(c, FL_RD);
    }
    return 0;
}

// 1 when connection c's socket may have bytes its buffer has room for.
@total fn fw_rwant(c: u64) -> u64 {
    if fw_cg(c, FC_FD) != 0 && fw_has(c, FL_RD) == 1 && fw_cg(c, FC_RD) < FW_IB {
        return 1;
    }
    return 0;
}

// Bytes on connection c read (once, or to its end after a hang-up).
@nondeterministic("reads RPC request bytes from a client socket (recvfrom) into its buffer for the parser: input from clients") fn fw_read(c: u64) -> u64 {
    let b = fw_ibuf(c);
    let k = 0;
    while k < 64 && fw_rwant(c) == 1 fuel 64 {
        k = k + 1;
        let fd1 = fw_cg(c, FC_FD);
        let rd = fw_cg(c, FC_RD);
        if fd1 == 0 || rd >= FW_IB {
            return 0;
        }
        let room = FW_IB - rd;
        let r = syscall6(45, fd1 - 1, mem_sl(b, FW_IB, rd, room), room, 64, 0, 0);
        fw_nsys = wadd(fw_nsys, 1);
        fw_n_rcv = wadd(fw_n_rcv, 1);
        fw_rgot(c, r);
    }
    return 0;
}

// The queued batch's completions (store/uring.tl ur_sk_run) applied.
fn fw_urun() -> u64 {
    let k = ur_sk_run();
    if k == 0 {
        return 0;
    }
    fw_nsys = wadd(fw_nsys, 1);
    return fw_ucomp(k);
}

// The batch's k results (ur_sk_ud, ur_sk_res) applied by their user data:
// a receive's as fw_read's, a send's (FW_UD_SND + c) as fw_send's, the
// eventfd write's (FW_UD_EFD) dropped.
fn fw_ucomp(k: u64) -> u64 {
    let i = 0;
    while i < k && i < 256 fuel 256 {
        let ud = ur_sk_ud[i];
        if ud < FW_CN {
            fw_rgot(ud, ur_sk_res[i]);
        } else if ud >= FW_UD_SND && ud < FW_UD_SND + FW_CN {
            fw_sgot(ud - FW_UD_SND, ur_sk_res[i]);
        }
        i = i + 1;
    }
    return k;
}

// The first n active connections' reads in io_uring batches (fw_ur, two or
// more to read): one recv each, as fw_read's first recvfrom, so fw_step
// reads on (fw_read) only after a full buffer or a hang-up.
fn fw_rbatch(n: u64) -> u64 {
    if fw_ur == FwUr.Plain {
        return 0;
    }
    let m = 0;
    let j = 0;
    while j < n && j < FW_CN && m < 2 fuel FW_CN {
        m = m + fw_rwant(fw_act[j]);
        j = j + 1;
    }
    if m < 2 {
        return 0;
    }
    j = 0;
    while j < n && j < FW_CN fuel FW_CN {
        let c = fw_act[j];
        let fd1 = fw_cg(c, FC_FD);
        let rd = fw_cg(c, FC_RD);
        if fd1 != 0 && rd < FW_IB && fw_has(c, FL_RD) == 1 {
            let room = FW_IB - rd;
            ur_sk_push(UR_OP_RECV, fd1 - 1, mem_sl(fw_ibuf(c), FW_IB, rd, room), room, c);
            if ur_sk_room() == 0 {
                fw_urun();
            }
        }
        j = j + 1;
    }
    fw_urun();
    return 0;
}

// A batched send's result r on connection c, as fw_send's (wait 0); then
// its tail once its requests are all answered.
fn fw_sgot(c: u64, r: u64) -> u64 {
    let oh = fw_cg(c, FC_OH);
    let on = fw_cg(c, FC_ON);
    if fw_cg(c, FC_FD) == 0 || oh >= on || on > FW_OB {
        return 0;
    }
    if r != FW_EAGAIN {
        if sk_bad(r) || r == 0 || r > on - oh {
            fw_close(c);
            return 0;
        }
        oh = oh + r;
        if oh >= on {
            oh = 0;
            on = 0;
        }
        fw_cs(c, FC_OH, oh);
        fw_cs(c, FC_ON, on);
    }
    if fw_cg(c, FC_QN) == 0 {
        fw_tail(c);
    }
    return 0;
}

// The dirty connections' answer bytes in io_uring batches (fw_ur): one
// send each, as fw_send(c, 0)'s first sendto; defer 1 (fw_zw) leaves the
// batch queued for the next loop's wait (fw_zwait), which submits it.
fn fw_sbatch(defer: u64) -> u64 {
    let m = 0;
    while m < fw_dn && m < FW_CN fuel FW_CN {
        let c = fw_dirty[m];
        fw_fclr(c, FL_DIRTY);
        let fd1 = fw_cg(c, FC_FD);
        let oh = fw_cg(c, FC_OH);
        let on = fw_cg(c, FC_ON);
        if fd1 != 0 && on > oh {
            if on > FW_OB {
                fw_close(c);
            } else {
                let m2 = on - oh;
                ur_sk_push(UR_OP_SEND, fd1 - 1, mem_sl(fw_obuf(c), FW_OB, oh, m2), m2, FW_UD_SND + c);
                if ur_sk_room() == 0 {
                    fw_urun();
                }
            }
        }
        m = m + 1;
    }
    if defer == 0 {
        fw_urun();
    }
    fw_dn = 0;
    return 0;
}

// One step of connection c: its unsent bytes, what it sent, its requests;
// 1 to step it again next loop.
fn fw_step(c: u64) -> u64 {
    if fw_cg(c, FC_FD) == 0 {
        return 0;
    }
    if fw_cg(c, FC_ON) > fw_cg(c, FC_OH) {
        fw_send(c, 0);
    }
    fw_read(c);
    fw_parse(c);
    fw_tail(c);
    if fw_cg(c, FC_FD) == 0 {
        return 0;
    }
    if fw_has(c, FL_RD) == 1 && fw_cg(c, FC_RD) < FW_IB {
        fw_go = FwGo.Ready;
        return 1;
    }
    return fw_has(c, FL_BLK);
}

// Sender recoveries in batches of eight (one pass of the 8-lane engine:
// crypto/secp256k1.tl ec_recover_batch costs ~27 us a signature alone or
// two at a time, ~7 us from eight): a loop that queued fewer waits, up to
// rfr_rq_us (TL_FW_RQ_US, set by node/val_rpc.tl before the fork; 0 flushes
// every loop) from the first one queued, for more, its entries unposted
// meanwhile (fw_post_to) and its epoll wait 1 ms at most.
const FW_RQ_MIN = 8;
var rfr_rq_us: u64;
var fw_tnow: u64;            // the clock after this loop's epoll_wait (us); TL_FW_ZC: 0 until a use reads it (fw_clock)

// This loop's clock (us): read once, by its first use with TL_FW_ZC.
@total fn fw_clock() -> u64 {
    if fw_tnow == 0 {
        fw_tnow = fw_now_us();
        fw_n_clk = wadd(fw_n_clk, 1);
    }
    return fw_tnow;
}
var fw_rq_t0: u64;           // when the oldest queued recovery was queued (us + 1), 0: none
@total fn fw_flush_due() -> u64 {
    if srq_n == 0 {
        fw_rq_t0 = 0;
        return 0;
    }
    let now = fw_clock();
    if fw_rq_t0 == 0 {
        fw_rq_t0 = wadd(now, 1);
    }
    if srq_n >= FW_RQ_MIN || rfr_rq_us == 0 || wsub(now, wsub(fw_rq_t0, 1)) >= rfr_rq_us {
        fw_flush();
        fw_rq_t0 = 0;
        return 1;
    }
    return 0;
}

// xe's staged records (xe_in.tl xin_fw_try) completed and published
// (xin_fw_flush) when their batch fills the recovery's lanes: at least
// FW_RQ_MIN, with no tail group of fewer than ECV_PAD lanes (crypto/
// secp256k1.tl: those lanes run alone on the scalar code, ~27 us each),
// else once the oldest waited rfr_rq_us (0: every loop), as fw_flush_due.
// A loop takes only ~2-4 requests at 400k tx/s on 16 workers, so a batch
// per loop ran mostly one or two signatures at a time on the scalar code.
var fw_xq_t0: u64;           // when the oldest record now staged was staged (us + 1), 0: none
@total fn fw_xflush_due() -> u64 {
    if FW_XE == 1 {
        let n = xin_staged();
        if n == 0 {
            fw_xq_t0 = 0;
            return 0;
        }
        let now = fw_clock();
        if fw_xq_t0 == 0 {
            fw_xq_t0 = wadd(now, 1);
        }
        let r = n & 7;
        if (n >= FW_RQ_MIN && (r == 0 || r >= 3)) || rfr_rq_us == 0 || wsub(now, wsub(fw_xq_t0, 1)) >= rfr_rq_us {
            return 1;
        }
    }
    return 0;
}

// The ring position to post up to: every staged entry, or those before the
// first one whose sender recovery is still queued.
@total fn fw_post_to() -> u64 {
    if srq_n > 0 && fw_qi[0] != 0 && wsub(fw_qi[0], 1) < fw_cur {
        return wsub(fw_qi[0], 1);
    }
    return fw_cur;
}

// One loop: wait, take what is ready, stage, post, answer, send.
@input @nondeterministic("the RPC front worker's event loop: epoll wait, the monotonic clock for its hold and flush timers, the parent check and the eventfd wake; serves clients, outside block results") @run(report) @span(h, 128) fn fw_loop(h: u64) -> u64 {
    let tmo = 50;
    if fw_cur != fw_cons || fw_held == FwHeld.Held || fw_hn > 0 || fw_actn > 0 {
        tmo = 2;
    }
    if srq_n > 0 {
        tmo = 1;
    }
    if FW_XE == 1 {
        if xin_staged() > 0 {
            tmo = 1;                             // a held batch (fw_xflush_due)
        }
        if xin_fyb() == 1 && tmo > 2 {          // TL_XE_FYIELD's sleep first (xin_fyb)
            tmo = 2;
        }
        if xin_mf_on() == 1 && tmo > 1 {        // the mempool file's lines (xin_mf_step)
            tmo = 1;
        }
    }
    if fw_go == FwGo.Ready {
        tmo = 0;
    }
    fw_go = FwGo.Idle;
    fw_held = FwHeld.No;
    if tmo != 0 && fw_cur != fw_cons {
        store64(h + 32, 1);
        mfence();
        if load64(h + 64) != fw_done {
            tmo = 0;
        }
    }
    if FW_XE == 1 {
        // xe records out: asleep, so admission's rfr_wake reaches this
        // worker once it decided them (the 2 ms wait the backstop)
        if tmo != 0 && xin_busy() == 1 {
            store64(h + 32, 1);
            // the asleep word before the ring's tail is read again (x86
            // keeps a store behind a later load): admission's tail store,
            // then its read of this word (xq_rel fences between them),
            // can no longer both miss, which cost the 2 ms backstop
            xo_fence();
            if xin_fw_due() == 1 {
                tmo = 0;
            }
        }
    }
    let n = fw_wait(tmo);
    store64(h + 32, 0);
    if sk_bad(n) || n > FW_EV {
        n = 0;
    }
    fw_iter = wadd(fw_iter, 1);
    if (n == 0 && tmo == 50) || (fw_iter & 4095) == 0 {
        if nd_getppid() != rwp_ppid {
            exit(0);
        }
    }
    let i = 0;
    while i < n fuel FW_EV {
        let ev = load64(bufaddr(fw_ev) + 12 * i) & 4294967295;
        let data = load64(bufaddr(fw_ev) + 12 * i + 4);
        if data == FW_TAG_SH {
            fw_take();
        } else if data >= 1 && data <= FW_CN {
            let c = data - 1;
            if fw_cg(c, FC_FD) != 0 {
                if (ev & 8217) != 0 {
                    fw_fset(c, FL_RD);
                }
                if (ev & 8216) != 0 {
                    fw_fset(c, FL_HUP);
                }
                fw_activate(c);
            }
        }
        i = i + 1;
    }
    // xe: what admission decided while this worker slept (its eventfd
    // woke it) answered and sent before the new requests are read, staged
    // and recovered, the loop's longest part
    if FW_XE == 1 {
        if xin_fw_due() == 1 {
            fw_out(h, 0);
        }
    } else if load64(h + 64) != fw_done {
        fw_out(h, 0);
    }
    // step every active connection; those added meanwhile stay for the next loop
    let n0 = fw_actn;
    fw_rbatch(n0);
    let w = 0;
    let j = 0;
    while j < n0 && j < FW_CN fuel FW_CN {
        let c = fw_act[j];
        if fw_step(c) == 1 && w < FW_CN {
            fw_act[w] = c;
            w = w + 1;
        } else {
            fw_fclr(c, FL_ACT);
        }
        j = j + 1;
    }
    while j < fw_actn && j < FW_CN && w < FW_CN fuel FW_CN {
        fw_act[w] = fw_act[j];
        w = w + 1;
        j = j + 1;
    }
    fw_actn = w;
    // the staged entries' senders recovered in one batch, then posted
    fw_flush_due();
    if FW_XE == 1 {
        xin_mf_step();
        if fw_xflush_due() == 1 && xin_fw_flush() > 0 {
            fw_xq_t0 = 0;
            if np_xfd != 0 {
                store64(bufaddr(fw_xone), 1);
                fw_xpost();
            }
        }
    }
    fw_pub(h, n);
    return 0;
}

// ---- load balance: connections moved between workers --------------------------
// A connection stays with the worker that accepted it, and the listener's
// accepts are balanced by connection counts (fw_take), but clients load
// their connections unevenly (a pooled HTTP client reuses its most recently
// idle connection, so a few of a pipe's connections carry most of its
// requests): at 640k offered over 20 txgen pipes the busiest of 16 workers
// read 4.5x the requests of the idlest and ran at a full core. With
// TL_FW_BAL=1 (the default in xe builds, FW_XE; 0 off) each worker publishes its CPU per
// FW_BAL_US window (smoothed, header +96), and one more than an eighth over
// the workers' mean and FW_BAL_MIN over the least loaded moves idle
// connections to that worker, up to FW_BAL_K a window, till their share of
// its reads makes up half the gap. Idle: no request pending or unparsed,
// every answer sent, on no list. The fd leaves this worker's set (the
// workers share one file table, CLONE_FILES) and goes in its mailbox to
// the target (fw_bal_box: a ring of FW_MB_N fds after the request rings;
// the sender writes the entries and the tail, the target the head), whose
// wake (rfr_wake) has the target adopt the fds at its next loop
// (fw_bal_recv: edge-triggered, epoll reports bytes that came meanwhile at
// once).
const FW_BAL_US = 100000;    // the window (us)
const FW_BAL_MIN = 10000;    // a gap below this much CPU a window (us) moves nothing
const FW_BAL_K = 32;         // connections moved a window at most
const FW_MB = 512;           // a mailbox: tail +0, head +64, FW_MB_N entries at +128
const FW_MB_N = 32;
enum FwBal {
    Off,
    On,
}
var fw_k_bal: [u8; 16] = "TL_FW_BAL=";
var fw_bal: FwBal;
var fw_bal_end: u64;         // the window's end (us)
var fw_bal_cpu: u64;         // this worker's CPU at its start (us)
var fw_n_mvo: u64;           // connections moved out, in
var fw_n_mvi: u64;

// The mailbox from worker s to worker d.
// (fw_mb0, written by no one, before the ring is mapped: never, as
// fw_bal is on only in a worker, after rfr_start mapped it)
var fw_mb0: [u8; 512];
@span(return, FW_MB) fn fw_bal_box(d: u64, s: u64) -> u64 {
    if fw_ring == 0 {
        return bufaddr(fw_mb0);
    }
    return mem_sl(fw_ring, FW_RING, wadd(FW_RING0, FW_MB * (16 * (d & 15) + (s & 15))), FW_MB);
}

// fd into this worker's mailbox to worker d: 0, 1 when it is full.
fn fw_bal_put(d: u64, fd: u64) -> u64 {
    let b = fw_bal_box(d, rwp_ms);
    let t = load64(b);
    if wsub(t, load64(b + 64)) >= FW_MB_N {
        return 1;
    }
    store64(b + 128 + 8 * (t & (FW_MB_N - 1)), wadd(fd, 1));
    store64(b, wadd(t, 1));
    return 0;
}

// The fds other workers moved here adopted.
fn fw_bal_recv() -> u64 {
    let s = 0;
    while s < rwp_n && s < FW_MAX fuel FW_MAX {
        let b = fw_bal_box(rwp_ms, s);
        let h = load64(b + 64);
        let t = load64(b);
        let k = 0;
        while h != t && k < FW_MB_N fuel FW_MB_N {
            let v = load64(b + 128 + 8 * (h & (FW_MB_N - 1)));
            h = wadd(h, 1);
            store64(b + 64, h);
            if v != 0 {
                fw_adopt(wsub(v, 1));
                fw_n_mvi = wadd(fw_n_mvi, 1);
            }
            k = k + 1;
        }
        s = s + 1;
    }
    return 0;
}

// 1 when connection c may move: open, no request pending or unparsed,
// every answer sent, on no list, nothing held.
@total fn fw_bal_idle(c: u64) -> u64 {
    if fw_cg(c, FC_FD) == 0 || fw_cg(c, FC_QN) != 0 || fw_cg(c, FC_POS) != fw_cg(c, FC_RD) || fw_cg(c, FC_OH) != fw_cg(c, FC_ON) {
        return 0;
    }
    if (fw_cg(c, FC_FL) & (FL_LISTS | FL_RD | FL_EOF | FL_CLOSE | FL_HAND | FL_HUP)) != 0 || fw_cg(c, FC_HOLD) != 0 || fw_cg(c, FC_RFT) != 0 {
        return 0;
    }
    return 1;
}

// At a window's end: this worker's load published, and one connection
// moved when it is the more loaded (above). Every connection's window
// count restarts.
@span(h, 128) fn fw_bal_step(h: u64) -> u64 {
    let now = fw_now_us();
    if now < fw_bal_end {
        return 0;
    }
    let cpu = fw_cpu_us();
    let d = wsub(cpu, fw_bal_cpu);
    fw_bal_cpu = cpu;
    let first = 0;
    if fw_bal_end == 0 {
        first = 1;
    }
    fw_bal_end = wadd(now, FW_BAL_US);
    if first == 1 {
        return 0;
    }
    let ld = wadd(load64(h + 96), d) / 2;
    store64(h + 96, ld);
    let sum = 0;
    let lo = ld;
    let t = rwp_ms;
    let s = 0;
    while s < rwp_n && s < FW_MAX fuel FW_MAX {
        let l = load64(rfr_hdr(s) + 96);
        sum = wadd(sum, l);
        if s != rwp_ms && l < lo {
            lo = l;
            t = s;
        }
        s = s + 1;
    }
    let nw = rwp_n;
    if nw == 0 {
        return 0;
    }
    let mean = sum / nw;
    // the connections' reads this window, and the one to move
    let tot = 0;
    let c = 0;
    while c < FW_CN fuel FW_CN {
        if fw_cg(c, FC_FD) != 0 {
            tot = wadd(tot, fw_cg(c, FC_LD));
        }
        c = c + 1;
    }
    let moved = 0;
    if t != rwp_ms && ld > wadd(mean, mean / 8) && ld > wadd(lo, FW_BAL_MIN) && tot > 0 {
        // idle connections with reads, till they make up the gap's half
        // of this worker's CPU
        let want = wsub(ld, lo) / 2;
        let got = 0;
        c = 0;
        while c < FW_CN && moved < FW_BAL_K fuel FW_CN {
            let b = fw_cg(c, FC_LD);
            if b > 0 && fw_bal_idle(c) == 1 {
                let sh = wmul(b, ld) / tot;
                if wadd(got, sh) <= want {
                    let fd1 = fw_cg(c, FC_FD);
                    fw_ctl(2, wsub(fd1, 1), 0, 0);
                    if fw_bal_put(t, wsub(fd1, 1)) == 0 {
                        fw_cs(c, FC_FD, 0);
                        fw_close_slot(c);
                        fw_n_mvo = wadd(fw_n_mvo, 1);
                        got = wadd(got, sh);
                        moved = moved + 1;
                    } else {
                        // its mailbox is full: the connection stays
                        fw_ctl(1, wsub(fd1, 1), c + 1, FW_EVM);
                        break;
                    }
                }
            }
            c = c + 1;
        }
    }
    c = 0;
    while c < FW_CN fuel FW_CN {
        fw_cs(c, FC_LD, 0);
        c = c + 1;
    }
    if moved > 0 {
        rfr_wake(t);
    }
    return 0;
}

// The loop's wait (fw_loop): io_uring's one enter (fw_zwait, TL_FW_ZC=1)
// or epoll_wait and this loop's clock; then, for the early refusal, the
// pooled count admission published. The event count.
fn fw_wait(tmo: u64) -> u64 {
    let n = 0;
    if fw_zw() == 1 {
        n = fw_zwait(tmo);
        fw_tnow = 0;         // read by its first use (fw_clock)
    } else {
        n = fw_ep(fw_ep0, 0, 0, bufaddr(fw_ev), FW_EV, tmo);
        fw_n_ep = wadd(fw_n_ep, 1);
        fw_tnow = fw_now_us();   // this loop's clock (fw_hold, fw_flush_due)
        fw_n_clk = wadd(fw_n_clk, 1);
    }
    if FW_XE == 1 {
        if fw_early == FwEarly.On && xin_role == XinRole.Worker {
            fw_xpool = xin_pooled();
        }
    }
    return n;
}

// Admission's eventfd written (fw_xone): with the loop's sends in the next
// wait's enter (TL_FW_ZC=1, room left), else at once.
fn fw_xpost() -> u64 {
    if FW_XE == 1 {
        if fw_zw() == 1 && ur_sk_room() > 0 {
            ur_sk_push(UR_OP_WRITE, wsub(np_xfd, 1), bufaddr(fw_xone), 8, FW_UD_EFD);
            return 0;
        }
    }
    fw_n_efd = wadd(fw_n_efd, 1);
    return fw_xwake();
}

// The loop's end (fw_loop, n events): the post timeout and the answers
// out, the loop and syscall counts in the shared header h, the stats line
// (TL_FW_STATS) every 64 loops or idle.
@span(h, 128) fn fw_pub(h: u64, n: u64) -> u64 {
    let pto = fw_post_to();
    if pto != load64(h) {
        store64(h, pto);
        if fw_ring != 0 {
            let wh = rfr_hdr(63);
            store64(wh + 8, wadd(load64(wh + 8), 1));
            mfence();
            if load64(wh + 16) != 0 {
                imp_px_futex(wh + 8, 1, 1, 0);
            }
        }
    }
    fw_out(h, fw_zw());
    store64(h + 48, fw_iter);
    store64(h + 56, fw_nsys);
    if fw_st == FwStats.On && ((fw_iter & 63) == 0 || n == 0) {
        fw_stats();
    }
    // connections moved between the workers (fw_bal_step)
    if fw_bal == FwBal.On {
        fw_bal_recv();
        if (fw_iter & 15) == 0 {
            fw_bal_step(h);
        }
    }
    return 0;
}

// 1 when this loop's wait, eventfd write and sends go in one enter (TL_FW_ZC).
@total fn fw_zw() -> u64 {
    if fw_zc == FwZc.On && ur_ep_bad == UrEpOp.Ok {
        return 1;
    }
    return 0;
}

// TL_FW_ZC's wait: the queued sends and eventfd write submitted, the epoll
// wait armed when none is in flight, and one io_uring_enter waiting up to
// tmo ms (store/uring.tl ur_sk_wait); the sends' results applied
// (fw_sgot); the epoll wait's event count when it completed, else 0.
fn fw_zwait(tmo: u64) -> u64 {
    let k = ur_sk_wait(fw_ep0, bufaddr(fw_ev), FW_EV, tmo);
    fw_n_zw = wadd(fw_n_zw, 1);
    fw_ucomp(k);
    let n = ur_ep_take();
    if n > FW_EV {
        return 0;
    }
    return n;
}

// Early refusal (xe, TL_FW_EARLY=1; off by default). While admission's pool
// is full, a hot request is refused "txpool is full" (-32003, xe_in.tl
// xin_rj_err's answer byte for byte) before its hex is decoded, its RLP
// walked or its sender recovered: fw_xfull judges the pool from the count
// admission publishes (xe_in.tl's control page, offset 40: one line read
// once per loop, fw_xpool) plus the records this worker has in flight
// (staged or on its ring, not yet decided) times the worker count (each
// worker's share of what is about to land in the pool), with hysteresis:
// refusing from fw_xhi on, admitting again below fw_xlo. Without it the
// pooled count alone lags the rings (up to XIN_N records a worker), so
// records were decoded, hashed and recovered only for admission to refuse
// them as a full pool. fw_xhi is admission's own refusal threshold
// (xe_in.tl xin_full_at: the pool's size minus XIN_N, fixed before the
// fork), read once at the worker's start; fw_xlo is FW_XGAP below it (at
// most a sixteenth of it, for a small TL_XE_POOL).
const FW_XGAP = 8192;

// 1 while fw_xfull's hysteresis refuses, else 0 (the stats line's xf=).
@total fn fw_xrefusing() -> u64 {
    if fw_xf == FwXf.Refuse {
        return 1;
    }
    return 0;
}

// 1 while the pool counts as full for this worker's next request.
fn fw_xfull() -> u64 {
    if FW_XE == 1 {
        if xin_role != XinRole.Worker || xin_s >= 16 {
            return 0;
        }
        let infl = wsub(xin_next, xin_free);
        if infl > 65536 {
            infl = 65536;
        }
        let est = wadd(fw_xpool, wmul(xin_k, infl));
        if fw_xf == FwXf.Admit && est >= fw_xhi {
            fw_xf = FwXf.Refuse;
        } else if fw_xf == FwXf.Refuse && est < fw_xlo {
            fw_xf = FwXf.Admit;
        }
        return fw_xrefusing();
    }
    return 0;
}

// Connection c's request at b[pos..he + clen) (an eth_send... call)
// refused at once when the pool is full (fw_xfull) and it reads as xe's
// hot type (xe_fe_peek: the head, the JSON, a 0x76 raw transaction's hex
// checked, nothing decoded): its answer queued as xe_in.tl xin_fw_try's
// full-pool answer is (fw_immediate). 1 when refused, else 0 (the request
// goes on as before).
@span(b, FW_IB) fn fw_xearly(c: u64, b: u64, pos: u64, he: u64, clen: u64) -> u64 {
    if FW_XE == 1 {
        if fw_early == FwEarly.Off || fw_xfull() == 0 {
            return 0;
        }
        if he < pos || he > FW_IB || clen > FW_IB - he || fw_keep(b, pos, he) == 0 {
            return 0;
        }
        if fw_xrefuse(c, b, pos, he, clen) == 0 {
            return 0;
        }
        fw_n_early = wadd(fw_n_early, 1);
        return 1;
    }
    return 0;
}

// Connection c's request at b[pos..he + clen) answered "txpool is full"
// (xe_in.tl xin_fw_try's full-pool answer, fw_immediate) when it reads as
// xe's hot type (xe_fe_peek: the head, the JSON, a 0x76 raw transaction's
// hex checked, nothing decoded): 1, else 0 (nothing answered).
@span(b, FW_IB) fn fw_xrefuse(c: u64, b: u64, pos: u64, he: u64, clen: u64) -> u64 {
    if FW_XE == 1 {
        if he < pos || he > FW_IB || clen > FW_IB - he || fw_keep(b, pos, he) == 0 {
            return 0;
        }
        let n = he - pos + clen;
        if n > FW_IB {
            return 0;
        }
        let q = mem_sl(b, FW_IB, pos, n);
        if xe_fe_peek(q, n) != XfeStat.Ok || xe_fe_used() != n || xe_fe_pty() != 0x76 {
            return 0;
        }
        let ido = xe_fe_pido();
        let idl = xe_fe_pidl();
        if idl > XFE_IDMAX || ido > n || idl > n - ido {
            return 0;
        }
        xin_rj_err(mem_sl(q, n, ido, idl), idl, XadRej.Full);
        fw_cs(c, FC_RFT, 0);
        if fw_immediate(c, 1) != 0 {
            return 1;
        }
        fw_cs(c, FC_POS, he + clen);
        return 1;
    }
    return 0;
}

// A hot request's wait on a full ring (xe_in.tl xin_fw_try's 3: this
// worker's records in flight fill its ring) is bounded: the connection
// waits (FL_BLK, stepped again every loop, whose wait is 50 ms at most)
// until FW_RFULL_US from when its request first found the ring full, then
// the request is refused "txpool is full" (-32003, fw_xrefuse; counted in
// the stats line's rfull=) rather than held for as long as admission is
// stalled. Off by default (TL_FW_RFULL=1 turns it on): off, the connection
// waits until room comes back, as before. 0: wait; 1: refused; 2: past the
// bound but not xe's hot shape, so today's path takes it.
const FW_RFULL_US = 100000;

@span(b, FW_IB) fn fw_xring_full(c: u64, b: u64, pos: u64, he: u64, clen: u64) -> u64 {
    if fw_rfull == FwRfull.Off {
        return 0;
    }
    let now = wadd(fw_clock(), 1);
    let t0 = fw_cg(c, FC_RFT);
    if t0 == 0 {
        fw_cs(c, FC_RFT, now);
        return 0;
    }
    if wsub(now, t0) < FW_RFULL_US {
        return 0;
    }
    fw_cs(c, FC_RFT, 0);
    if fw_xrefuse(c, b, pos, he, clen) == 1 {
        fw_n_rfull = wadd(fw_n_rfull, 1);
        return 1;
    }
    return 2;
}

// The stats line's text: n bytes at s, then (k = 1) the number v, at o; the end.
@span(s, n) @pre(n <= 96) fn fw_lput(o: u64, s: u64, n: u64, v: u64, k: u64) -> u64 {
    if o > 400 {
        return o;
    }
    let i = 0;
    while i < n && i < 96 fuel 96 {
        store8(mem_sl(bufaddr(fw_ln), 512, wadd(o, i), 1), load8(s + i));
        i = i + 1;
    }
    let e = wadd(o, i);
    if k == 0 {
        return e;
    }
    let t = v;
    let nd = 1;
    while t >= 10 && nd < 20 fuel 20 {
        t = t / 10;
        nd = nd + 1;
    }
    let j = 0;
    let w = v;
    while j < nd && j < 20 fuel 20 {
        store8(mem_sl(bufaddr(fw_ln), 512, wadd(e, wsub(wsub(nd, 1), j)), 1), '0' + w % 10);
        w = w / 10;
        j = j + 1;
    }
    return wadd(e, nd);
}

// TL_FW_STATS=1: once a second, this worker's counters since its start on
// stderr: "fw_stats s=<slot> pid= loops= req= ep= zw= ent= clk= efd= rcv=
// snd= ut= st= cpu= zc= early=", with xe "rec= xp= xi= xf= rfull= fy= fyus="
// (epoll_wait calls, fw_zwait enters, every io_uring_enter, clock reads,
// eventfd writes, recvfrom and sendto calls; user, system and thread CPU
// in us; requests refused early; sender recoveries, the pooled count, the
// records in flight, fw_xfull refusing, requests refused after a full
// ring's wait: fw_xring_full; TL_XE_FYIELD's sleeps through r3 closes and
// their us, xe_in.tl xin_fy).
fn fw_stats() -> u64 {
    let now = fw_now_us();
    if now < fw_st_t {
        return 0;
    }
    fw_st_t = wadd(now, 1000000);
    let cpu = fw_cpu_us();
    let ut = 0;
    let st = 0;
    if FW_XE == 1 {
        // getrusage(RUSAGE_SELF) of this one-thread process (xe_sys.tl xo_faults, into xo_ru)
        xo_faults();
        ut = xo_rus(0);
        st = xo_rus(1);
    }
    let k = bufaddr(fw_lk);
    let o = fw_lput(0, mem_sl(k, 128, 0, 11), 11, rwp_ms, 1);
    o = fw_lput(o, mem_sl(k, 128, 11, 5), 5, nd_getpid(), 1);
    o = fw_lput(o, mem_sl(k, 128, 16, 7), 7, fw_iter, 1);
    o = fw_lput(o, mem_sl(k, 128, 23, 5), 5, fw_n_req, 1);
    o = fw_lput(o, mem_sl(k, 128, 28, 4), 4, fw_n_ep, 1);
    o = fw_lput(o, mem_sl(k, 128, 32, 4), 4, fw_n_zw, 1);
    o = fw_lput(o, mem_sl(k, 128, 36, 5), 5, ur_n_enter, 1);
    o = fw_lput(o, mem_sl(k, 128, 41, 5), 5, fw_n_clk, 1);
    o = fw_lput(o, mem_sl(k, 128, 46, 5), 5, fw_n_efd, 1);
    o = fw_lput(o, mem_sl(k, 128, 51, 5), 5, fw_n_rcv, 1);
    o = fw_lput(o, mem_sl(k, 128, 56, 5), 5, fw_n_snd, 1);
    o = fw_lput(o, mem_sl(k, 128, 61, 4), 4, ut, 1);
    o = fw_lput(o, mem_sl(k, 128, 65, 4), 4, st, 1);
    o = fw_lput(o, mem_sl(k, 128, 69, 5), 5, cpu, 1);
    o = fw_lput(o, mem_sl(k, 128, 74, 4), 4, fw_zw(), 1);
    o = fw_lput(o, mem_sl(k, 128, 78, 7), 7, fw_n_early, 1);
    if FW_XE == 1 {
        o = fw_lput(o, mem_sl(k, 128, 85, 5), 5, xe_fe_nrec(), 1);
        o = fw_lput(o, mem_sl(k, 128, 90, 4), 4, fw_xpool, 1);
        o = fw_lput(o, mem_sl(k, 128, 94, 4), 4, wsub(xin_next, xin_free), 1);
        o = fw_lput(o, mem_sl(k, 128, 98, 4), 4, fw_xrefusing(), 1);
        o = fw_lput(o, mem_sl(k, 128, 102, 7), 7, fw_n_rfull, 1);
        o = fw_lput(o, mem_sl(k, 128, 109, 4), 4, xin_fy_k, 1);
        o = fw_lput(o, mem_sl(k, 128, 113, 6), 6, xin_fy_ns / 1000, 1);
    }
    o = fw_lput(o, mem_sl(k, 128, 119, 4), 4, fw_n_mvo, 1);
    o = fw_lput(o, mem_sl(k, 128, 123, 4), 4, fw_n_mvi, 1);
    if o < 510 {
        store8(mem_sl(bufaddr(fw_ln), 512, o, 1), 10);
        o = o + 1;
    }
    fw_errw(o);
    return 0;
}

// fw_stats' thread CPU clock in us, and the line's n bytes (fw_ln) to
// stderr, through the seam (world rpc_fw_os: fw_clk, fw_write).
@total fn fw_cpu_us() -> u64 {
    return fw_clk(3);
}

// Admission's eventfd: the 8 bytes at fw_xone written (np_xfd, its fd + 1).
@total fn fw_xwake() -> u64 {
    if FW_XE == 1 {
        return fw_write(wsub(np_xfd, 1), bufaddr(fw_xone), 8);
    }
    return 0;
}

@total fn fw_errw(n: u64) -> u64 {
    if n > 512 {
        return 0;
    }
    return fw_write(2, bufaddr(fw_ln), n);
}

// A loop's answers: each request whose entries the validator has done (and
// xe's decided records), in order per connection, then one send per
// connection that has answer bytes (defer 1: queued for the next wait).
@span(h, 128) fn fw_out(h: u64, defer: u64) -> u64 {
    let d = load64(h + 64);
    fw_done = d;
    let k = 0;
    while fw_hn > 0 && k < RFR_N fuel RFR_N {
        let hi = fw_hh & 4095;
        if fw_he[hi] > d {
            break;
        }
        fw_hh = wadd(fw_hh, 1);
        fw_hn = fw_hn - 1;
        fw_answer_conn(fw_hc[hi], d);
        k = k + 1;
    }
    k = 0;
    while fw_cons < d && fw_ans[fw_cons & 4095] == 1 && k < RFR_N fuel RFR_N {
        fw_ans[fw_cons & 4095] = 0;
        fw_cons = wadd(fw_cons, 1);
        k = k + 1;
    }
    if FW_XE == 1 {
        xin_fw_answers(d);
    }
    if fw_dwait == FwDwait.Wait && fw_cons == fw_cur {
        fw_dwait = FwDwait.Go;
        fw_go = FwGo.Ready;
    }
    // one send per connection that has answer bytes
    if fw_ur == FwUr.Ring && (fw_dn >= 2 || (defer == 1 && fw_dn >= 1)) {
        fw_sbatch(defer);
    }
    let m = 0;
    while m < fw_dn && m < FW_CN fuel FW_CN {
        let c2 = fw_dirty[m];
        fw_fclr(c2, FL_DIRTY);
        if fw_cg(c2, FC_FD) != 0 && fw_cg(c2, FC_ON) > fw_cg(c2, FC_OH) {
            fw_send(c2, 0);
            if fw_cg(c2, FC_QN) == 0 {
                fw_tail(c2);
            }
        }
        m = m + 1;
    }
    fw_dn = 0;
    return 0;
}

// A front worker (cloned by node/rpc_workers.tl rwp_fresh, rwp_ms its slot):
// its buffers and its set, then its loop.
// armed: its death signal, made after the clone (#518)
fn fw_child(armed: PdArmed) -> u64 {
    if rwp_ms >= FW_MAX || fw_pep[rwp_ms] == 0 || rwp_ep == 0 {
        exit(0);
    }
    fw_ib = nd_mmap_sparse(FW_IBT);
    nd_pool_note(fw_ib, FW_IBT, ND_P_FW_IB);
    fw_ob = nd_mmap_sparse(FW_OBT);
    nd_pool_note(fw_ob, FW_OBT, ND_P_FW_OB);
    // the stash and the precomputed answers are this worker's alone (mapped
    // after its fork) and touched a few KiB at a time: 4 KiB pages, as
    // fw_ib and fw_ob (on huge pages each touched 2 MiB counted whole
    // against the worker's private memory)
    fw_sb = nd_mmap_sparse(FW_SB);
    nd_pool_note(fw_sb, FW_SB, ND_P_FW_SB);
    fw_pa = nd_mmap_sparse(FW_PAT);
    nd_pool_note(fw_pa, FW_PAT, ND_P_FW_PA);
    let i = 0;
    while i < FW_CN fuel FW_CN {
        fw_free[i] = FW_CN - 1 - i;
        i = i + 1;
    }
    fw_fn = FW_CN;
    fw_ep0 = wsub(fw_pep[rwp_ms], 1);
    fw_ctl(1, wsub(rwp_ep, 1), FW_TAG_SH, 1);
    if fw_efd[rwp_ms] != 0 {
        fw_ctl(1, wsub(fw_efd[rwp_ms], 1), FW_TAG_EV, 2147483649);
    }
    let h = rfr_hdr(rwp_ms);
    fw_cur = load64(h);
    fw_cons = fw_cur;
    fw_done = load64(h + 64);
    if ur_env_zero(bufaddr(fw_k_ur), 12) == 0 && ur_on() == 1 {
        fw_ur = FwUr.Ring;
    }
    if fw_ur == FwUr.Ring && imp_env(bufaddr(fw_k_zc), 9, 0) == 1 {
        fw_zc = FwZc.On;
    }
    if imp_env(bufaddr(fw_k_st), 12, 0) == 1 {
        fw_st = FwStats.On;
    }
    if imp_env(bufaddr(fw_k_early), 12, 0) == 1 {
        fw_early = FwEarly.On;
    }
    if FW_XE == 1 && imp_env(bufaddr(fw_k_bal), 10, 1) == 1 && rwp_n > 1 && rwp_n <= FW_MAX {
        fw_bal = FwBal.On;
    }
    if imp_env(bufaddr(fw_k_rfull), 12, 0) == 1 {
        fw_rfull = FwRfull.On;
    }
    if FW_XE == 1 {
        let full = xin_full_at();
        fw_xhi = imp_env(bufaddr(fw_k_xhi), 10, full);
        let gap = FW_XGAP;
        if gap > fw_xhi / 16 || fw_xhi != full {
            gap = fw_xhi / 16;
        }
        fw_xlo = wsub(fw_xhi, gap);
        xin_role_f(rwp_ms);
    }
    while 1 fuel 18446744073709551615 {
        fw_loop(h);
    }
    return 0;
}

unitless fw_ep.ms "the epoll_wait timeout in ms, kept u64: this one-line syscall wrapper is inlined, and tl0c binds a literal or lone-local argument only to a parameter spelled u64 (a unit here changes the ELF)";
unitless rfr_hold_sum.off "a header word offset, kept u64: this small summing helper is inlined at callers passing literal offsets, and tl0c binds a literal argument only to a parameter spelled u64 (a unit here changes the ELF)";
