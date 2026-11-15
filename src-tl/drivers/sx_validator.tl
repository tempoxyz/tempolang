// A voting Simplex validator over src-tl/net: joins a Tempo validator set
// under one committee member's keys and votes with its BLS share.
//
//   sx_validator PORT SK SHARE GENESIS [SECONDS [JOURNAL [TMO_MS [VERBOSE [DROP3 [FETCH_MS [DROP1 [DROP1K [ALONE_MS]]]]]]]]]
//
// PORT is the member's registered consensus address (the others dial it),
// SK its ed25519 secret (hex), SHARE its signing.share file ("0x" index
// scalar), GENESIS the chain's genesis.json: the DKG polynomial and the
// players' keys come from its extraData (net_devnet ident shows them).
//
// Network (net/peers.tl): every member dials us, and we dial the members
// whose key sorts after ours (and all of them while we are no player), so
// two tempolang validators, which both only listen otherwise, connect
// once; each connection is authenticated with SAKE against the
// committee's keys. Channel 0 votes,
// 1 certificates (epoch-muxed), 3 broadcaster (proposed blocks), 6 pending
// transactions between tempolang validators (node_tx_in; tempo registers
// only channels 0..5 and drops a connection that sends on another, so a
// transaction is sent there only to the peers the node input names).
//
// Consensus (consensus/simplex.tl, one instance, elector V1): starts
// passive and follows certificates until the first finalization, then
// votes (in epoch 0 with no certificate seen after two timeouts it votes
// anyway: a genesis whose validators are mostly tempolang has no
// finalization until they do). Incoming votes count for the sender only (the signer field must be
// the authenticated sender's index); each is BLS-checked against the
// sender's share key while the loop is idle (a vote that fails marks the
// sender faulty and its later votes are dropped). Certificates are
// BLS-checked against the network identity before the voter sees them
// (once per view and kind). Own votes are signed with the share
// (consensus/sign.tl: vote and seed signatures) and journaled to JOURNAL
// (fdatasync) before they are sent, so a restart never votes twice in one
// view.
//
// Certificates (consensus/certs.tl): t votes of a kind for a view are
// assembled into a certificate, checked with cwv_cert, broadcast on channel
// 1 and fed to the voter (cct_drain, between handlers); the first verified
// certificate received for a (view, kind) is forwarded instead.
//
// Node hooks: node_verify checks the proposed block (from channel 3): its
// hash is the digest, its parent hash is the parent's digest and its
// TempoConsensusContext is (epoch, view, parent view, leader key); pending
// until the block arrives. node_certify accepts. node_propose builds
// nothing (no execution here: a view we lead times out and is nullified).
// node_finalized prints "F <view> <digest>".
//
// Fetching (net/resolver.tl, channel 4): a block node_verify has waited on
// for FETCH_MS (default 300) ms, or that a notarization or finalization names (after
// VD_FETCH_CERT ms, behind those), is asked
// for by digest (Block key) from one member at a time (another on timeout
// or error) and fed to the voter as a channel-3 block is; peers' requests
// are answered from the blocks held: the last ones received, verified
// notarizations by view, and the finalized blocks with their finalization
// certificates kept in JOURNAL.blocks (net/bstore.tl; Block, Finalized and
// Notarized keys). A notarize vote whose parent view holds no notarization
// here (nullified, or not seen) asks for the parent's Notarized key after
// VD_FETCH_CERT ms; the answer is BLS-checked and its block and
// notarization fed to the voter (a notarization of a view below the
// voter's anchor, at any distance, is a valid parent once every view after
// it is nullified). A block wanted that the store holds is read from it
// instead of fetched. Heights the store lacks below its highest (finalized
// while we were down, or before we joined) are backfilled in the
// background with Finalized{h} requests, whose finalizations are
// BLS-checked against the identity before they are stored. DROP3 = 1
// ignores channel 3 (every block then comes through fetching). DROP1, a
// mask of participant indices (bit i for participant i), is a fault for live
// tests: the channel-1 certificates of the kinds in DROP1K (bit 0
// notarization, 1 nullification, 2 finalization; default 5) are not sent
// to those members, so a member that hears no other peer has to fetch them
// over channel 2 (counted as "ch1 drop").
//
// Epochs (consensus/epoch.tl, consensus/dkg.tl): Tempo runs one Simplex
// instance per epoch of genesis config.epochLength blocks. Each block that
// arrives is parsed for its height and extra data: the last block of the
// epoch carries the next epoch's DKG outcome, the others a dealer's signed
// log (checked against the round and kept for the reveals it holds for us).
// When the voter finalizes that boundary block (or a verified certificate
// of a later epoch leads back to it through parent hashes, fetched over the
// resolver), the validator switches to the next epoch: participants and
// polynomial from the outcome, its identity for certificates, view 1's
// leader (epoch + 1) mod n, the epoch prefix on channels 0, 1 and 5, a new
// journal (JOURNAL.e<epoch>; epoch 0 keeps JOURNAL), and the share the DKG
// gave us. As a player of each reshare it verifies the dealings dealers
// send on channel 5, journals them (JOURNAL.dkg) and answers with its ack;
// at the boundary it combines the selected dealers' dealings (Lagrange at
// 0) and checks the share against the new polynomial; a failed round
// carries the Output and our share forward. Without one it follows the
// epoch as an observer. With a share it also deals in the epoch's round:
// each player gets its evaluation each second of the first half until it
// acks; the signed log is built at the midpoint (and checked), but no block
// carries it (a proposer includes only its own log). JOURNAL.epoch keeps the epoch, its
// boundary digest, outcome and share, so a restart resumes in the epoch it
// was in. Prints "E <epoch> <boundary digest> share|noshare" per epoch
// entered and "EPOCH <e> fin <n> mine <n> sent <n/z/f> ..." when one ends.
//
// VERBOSE 2 also prints each block's extra data ("X <height> <digest>
// <hex>") and each channel-5 message ("K <epoch> <sender key> <hex>"): the
// inputs drivers/epoch_dkg.tl replays.
//
// Removed by a reshare (no player of the epoch it entered after being
// one), it keeps following; once it has no peer, or no finalization fed,
// for ALONE_MS (default 20000) ms, the node writes its committed state to
// JOURNAL.snap (node_stop: node/snap.tl's format, which the RPC follower
// resumes from) and it exits 3.
//
// Prints "V <kind> <view>" per own vote sent and a stats line on stderr
// every 10 s; after SECONDS (default 60) the node writes JOURNAL.snap too,
// and it exits 0 when at least one view was finalized with our finalize
// vote in it.

var vd_hexd: [u8; 16] = "0123456789abcdef";
var vd_m_stat: [u8; 16] = "sx_validator:";
var vd_m_conn: [u8; 8] = " conn ";
var vd_m_view: [u8; 8] = " view ";
var vd_m_fin: [u8; 8] = " fin ";
var vd_m_out: [u8; 16] = " sent n/z/f ";
var vd_m_in: [u8; 16] = " votes in ";
var vd_m_bls: [u8; 24] = " bls ok/bad/batched ";
var vd_m_cert: [u8; 16] = " certs ok/bad ";
var vd_m_blk: [u8; 16] = " blocks ";
var vd_m_ver: [u8; 16] = " verify ok/no ";
var vd_m_ch: [u8; 16] = " ch3/ch4/oth ";
var vd_m_seed: [u8; 16] = " seeds ";
var vd_m_mk: [u8; 32] = " certs made n/z/f/fwd/bad ";
var vd_m_die: [u8; 32] = "sx_validator: fail ";
var vd_m_me: [u8; 32] = "sx_validator: participant ";
var vd_m_of: [u8; 8] = " of ";
var vd_m_act: [u8; 32] = "sx_validator: voting from view ";
var vd_extra: [u8; 16] = "extraData";
var vd_0x: [u8; 8] = "0x";
var vd_ns: [u8; 8] = "TEMPO";
var vd_nsp: [u8; 32];

var vd_me: u64;
var vd_n: u64;
var vd_keys: u64;
var vd_spk: u64;
var vd_ident: u64;
var vd_faulty: [u64; 16];
var vd_epoch: u64;

var vd_m_use: [u8; 144] = "usage: sx_validator PORT SK SHARE|- GENESIS [SECONDS [JOURNAL [TMO_MS [VERBOSE [DROP3 [FETCH_MS [DROP1 [DROP1K [ALONE_MS]]]]]]]]]";
var vd_m_fetch: [u8; 64] = " fetch req/resp/err/tmo/bad/got/late/wantv ";
var vd_m_serve: [u8; 32] = " serve in/ok/err ";
var vd_m_sr: [u8; 64] = " sxres req/resp/err/tmo/bad/got/unres/fed/want ";
var vd_m_srs: [u8; 16] = " ch2 in/ok/err ";
var vd_fetch: u64;
const VD_FETCH_CERT = 1000;
var vd_wantv: u64;
var vd_drop3: u64;
var vd_drop1: u64;
var vd_drop1k: u64;
var vd_drop1n: u64;
var vd_m_d1: [u8; 16] = " ch1 drop ";
var vd_sent: [u64; 3];
var vd_vin: u64;
var vd_bls_ok: u64;
var vd_bls_bad: u64;
var vd_bls_skip: u64;
// votes proven by a certificate instead of their own check (in vd_bls_ok)
var vd_bls_cert: u64;
// votes left unchecked: their (view, kind) already had a certificate
var vd_bls_late: u64;
var vd_cert_ok: u64;
var vd_cert_bad: u64;
var vd_cert_dup: u64;
var vd_fin: u64;
var vd_fin_mine: u64;
var vd_ch3: u64;
var vd_ch4: u64;
var vd_choth: u64;
var vd_blocks: u64;
var vd_ver_ok: u64;
var vd_ver_no: u64;
var vd_active_from: u64;
var vd_verbose: u64;
var vd_restored: u64;
var vd_nmsg: u64;
// Messages handled in a row before transaction intake gets its slice
// anyway (main), and the longest loop turn since the last stats line (ms,
// the network wait not counted).
const VD_BURST = 8;
var vd_busy_max: u64;
var vd_m_busy: [u8; 16] = " busy_max_ms ";

// The stall watchdog: a forked process (vd_wd_run) reads, every
// VD_WD_TICK_MS, a page the loop shares with it: when the current loop turn
// started and the stage the thread is in, which the loop and the node's
// hooks write with plain stores (vd_stage: no clock read, no syscall). A
// turn longer than VD_WD_MS prints one line on stderr when it ends:
//   stall ms=<turn> w=<unix ms at its start> top=<stage> <stage>=<ms>...
// ms by stage: VD_WD_TICK_MS per sample taken past VD_WD_MS (the stage a
// turn is in before then is not sampled), most first. A turn counts from the
// end of the one before, so the network poll's wait is in it (at most 20 ms).
const VD_WD_MS = 200;
const VD_WD_TICK_MS = 5;
const VD_WD_NS = 64;
var vd_wd: u64;              // the page: 0 turn start (ms), 8 stage, 16 turn, 24 a long turn's ms, 32 its start
var vd_wd_ts: u64;
var vd_wd_cnt: [u64; VD_WD_NS];
var vd_m_wd: [u8; 16] = "stall ms=";
var vd_m_wdw: [u8; 8] = " w=";
var vd_m_wdt: [u8; 8] = " top=";
// stage names, by number, comma separated
var vd_wd_nm: [u8; 640] = "?,poll,turn,intake,idle,vote,cert,ch2,block,ch4,dkg,gossip,flush,vq,cct,epoch,deal,dial,alone,rvtick,sync,srtick,local,timeout,compact,stats,verify,propose,final,commit,certify,nblock,spec,mpoll,rcw,precls,dw,stry,gbflush,iqpost,iqadmit,rpc,fstats,fpoll,fprecls,keep,vtfin,boundary,outcome,enter,transition,seed,vtblock,";
const VS_POLL = 1;
const VS_TURN = 2;
const VS_INTAKE = 3;
const VS_IDLE = 4;
const VS_VOTE = 5;
const VS_CERT = 6;
const VS_CH2 = 7;
const VS_BLOCK = 8;
const VS_CH4 = 9;
const VS_DKG = 10;
const VS_GOSSIP = 11;
const VS_FLUSH = 12;
const VS_VQ = 13;
const VS_CCT = 14;
const VS_EPOCH = 15;
const VS_DEAL = 16;
const VS_DIAL = 17;
const VS_ALONE = 18;
const VS_RVTICK = 19;
const VS_SYNC = 20;
const VS_SRTICK = 21;
const VS_LOCAL = 22;
const VS_TIMEOUT = 23;
const VS_COMPACT = 24;
const VS_STATS = 25;
const VS_VERIFY = 26;
const VS_PROPOSE = 27;
const VS_FINAL = 28;
const VS_COMMIT = 29;
const VS_CERTIFY = 30;
const VS_NBLOCK = 31;
const VS_SPEC = 32;
const VS_MPOLL = 33;
const VS_RCW = 34;
const VS_PRECLS = 35;
const VS_DW = 36;
const VS_STRY = 37;
const VS_GBFLUSH = 38;
const VS_IQPOST = 39;
const VS_IQADMIT = 40;
const VS_RPC = 41;
const VS_FSTATS = 42;
const VS_FPOLL = 43;
const VS_FPRECLS = 44;
const VS_KEEP = 45;
const VS_VTFIN = 46;
const VS_BOUNDARY = 47;
const VS_OUTCOME = 48;
const VS_ENTER = 49;
const VS_TRANSITION = 50;
const VS_SEED = 51;
const VS_VTBLOCK = 52;

// The stage the thread enters; returns the one it was in, for a callee to
// put back when it returns.
fn vd_stage(st: u64) -> u64 {
    let w = vd_wd;
    if w == 0 {
        return 0;
    }
    let o = load64(w + 8);
    store64(w + 8, st);
    return o;
}

fn vd_wd_turn(t: u64) -> u64 {
    let w = vd_wd;
    if w != 0 {
        store64(w, t);
        store64(w + 8, VS_POLL);
        store64(w + 16, load64(w + 16) + 1);
    }
    return 0;
}

// a turn that took VD_WD_MS or more: its length and start, for the line
fn vd_wd_long(ms: u64, t: u64) -> u64 {
    let w = vd_wd;
    if w != 0 {
        store64(w + 32, t);
        store64(w + 24, ms);
    }
    return 0;
}

fn vd_wd_name(st: u64) -> u64 {
    let k = 0;
    let i = 0;
    while i < 640 fuel 640 {
        let c = vd_wd_nm[i];
        if c == 0 {
            break;
        }
        if c == 44 {
            k = k + 1;
        } else if k == st {
            na_eput(c);
        }
        i = i + 1;
    }
    return 0;
}

fn vd_wd_print(ms: u64, t: u64) -> u64 {
    na_eputs(bufaddr(vd_m_wd));
    na_enum(ms);
    na_eputs(bufaddr(vd_m_wdw));
    na_enum(t);
    let first = 1;
    let n = 0;
    while n < VD_WD_NS fuel VD_WD_NS {
        // the largest count left
        let b = 0;
        let bi = VD_WD_NS;
        let i = 0;
        while i < VD_WD_NS fuel VD_WD_NS {
            if vd_wd_cnt[i] > b {
                b = vd_wd_cnt[i];
                bi = i;
            }
            i = i + 1;
        }
        if bi == VD_WD_NS {
            break;
        }
        if first == 1 {
            na_eputs(bufaddr(vd_m_wdt));
            vd_wd_name(bi);
            first = 0;
        }
        na_eput(32);
        vd_wd_name(bi);
        na_eput(61);
        na_enum(b * VD_WD_TICK_MS);
        vd_wd_cnt[bi] = 0;
        n = n + 1;
    }
    na_eput(10);
    na_eflush();
    return 0;
}

fn vd_wd_run() -> u64 {
    syscall6(157, 1, 9, 0, 0, 0, 0);          // PR_SET_PDEATHSIG, SIGKILL
    na_en = 0;                                // the parent's unflushed bytes
    let w = vd_wd;
    let ts = vd_wd_ts;
    let seq = load64(w + 16);
    let t0 = load64(w);
    let hit = 0;
    let last = 0;
    while 1 fuel 1000000000000 {
        store64(ts, 0);
        store64(ts + 8, VD_WD_TICK_MS * 1000000);
        syscall6(35, ts, 0, 0, 0, 0, 0);
        let s2 = load64(w + 16);
        let st = load64(w + 8);
        let now = sk_now_ms();
        if s2 != seq {
            if hit == 1 {
                // the loop's own count when it is this turn's, else the
                // last sample's
                let ms = last - t0;
                if load64(w + 32) == t0 {
                    ms = load64(w + 24);
                }
                vd_wd_print(ms, t0);
            }
            seq = s2;
            t0 = load64(w);
            hit = 0;
        } else if now >= t0 + VD_WD_MS {
            if st >= VD_WD_NS {
                st = 0;
            }
            vd_wd_cnt[st] = vd_wd_cnt[st] + 1;
            hit = 1;
            last = now;
        }
    }
    syscall6(60, 0, 0, 0, 0, 0, 0);
    return 0;
}

// Starts the watchdog; without it (mmap or fork failed) vd_stage does nothing.
fn vd_wd_start() -> u64 {
    let b = syscall6(9, 0, 4096, 3, 0x21, 18446744073709551615, 0);
    if b > 18446744073709547520 {
        return 0;
    }
    vd_wd_ts = arena_alloc(16);
    vd_wd = b;
    store64(b, sk_now_ms());
    na_eflush();
    flush();
    let pid = syscall6(57, 0, 0, 0, 0, 0, 0);
    if pid == 0 {
        vd_wd_run();
    }
    if pid > 18446744073709547520 {
        vd_wd = 0;
    }
    return 0;
}

// Epochs: the current epoch's outcome (participants, polynomial, the DKG
// round it runs), the next one's once its boundary block arrived.
const VD_OCAP = 32768;
var vd_m_ep: [u8; 8] = "EPOCH ";
var vd_m_epf: [u8; 8] = " fin ";
var vd_m_epm: [u8; 8] = " mine ";
var vd_m_eps: [u8; 8] = " sent ";
var vd_m_epd: [u8; 64] = " dkg dealings/acks/bad/logs/logbad/ourack/rev/usedrev ";
var vd_m_why: [u8; 32] = "sx_validator: no share, reason ";
var vd_m_chase: [u8; 64] = "sx_validator: behind; walking back from a later epoch's block";
var vd_m_eps2: [u8; 16] = " epochs ";
var vd_m_track: [u8; 32] = "sx_validator: tracking peer ";
var vd_m_join: [u8; 64] = "sx_validator: no share; following from epoch ";
var vd_m_left: [u8; 64] = "sx_validator: not a player or next player of epoch ";
var vd_m_left2: [u8; 32] = "; removed, following";
var vd_m_alone: [u8; 64] = "sx_validator: removed, no peers or progress for ";
var vd_m_alone2: [u8; 48] = " ms; following from the RPC";
// The node input's last epoch boundary (node_start of node/val_glue.tl
// fills it): a validator without a share starts in the epoch it begins
// (vd_in_ep, its outcome at vd_in_x, the boundary block's digest).
var vd_in_ep: u64;
var vd_in_n: u64;
var vd_in_x: u64;
var vd_in_dig: u64;
// we were a player of an epoch entered (a later one without us: removed)
var vd_was_player: u64;
// removed (vd_gone): no connected peer, or no finalization fed, for
// vd_alone_ms (ALONE_MS, default 20000): the node writes JOURNAL.snap
// (node_stop), then exit 3, and the launcher follows from an RPC from
// that snapshot instead
var vd_alone_ms: u64;
var vd_spath: u64;           // JOURNAL.snap (0: no journal)
var vd_t_snap: [u8; 8] = "snap";
var vd_gone: u64;
var vd_alone_t: u64;
var vd_alone_p: u64;
// dial the unconnected peers (node_peer_addr) whose key sorts after ours,
// or every peer while we are no player: at most one attempt per peer per
// VD_DIAL_MS, doubling after each failure up to VD_DIAL_MAX while we are a
// player (a dial blocks the loop for up to a second on a peer that is
// partitioned or stopped); entering an epoch dials again at once
const VD_DIAL_MS = 5000;
const VD_DIAL_MAX = 60000;
const VD_DIAL_TICK = 1000;
var vd_dial_last: u64;
var vd_dial_at: [u64; 16];
var vd_dial_bo: [u64; 16];
var vd_m_dial: [u8; 32] = "sx_validator: dialed peer ";
var vd_t_e: [u8; 4] = "e";
var vd_t_dkg: [u8; 4] = "dkg";
var vd_t_ep: [u8; 8] = "epoch";
var vd_epochlen: [u8; 16] = "epochLength";
var vd_cur: u64;
var vd_curn: u64;
var vd_nxt: u64;
var vd_nxtn: u64;
var vd_nxt_dig: u64;
var vd_bound: u64;
var vd_t: u64;
var vd_poly: u64;
var vd_hasshare: u64;
var vd_pmap: [u64; 16];
@capacity(NP_MAX, drop) var vd_npeer: u64;
var vd_mypk: u64;
var vd_sk: u64;
var vd_tmo: u64;
var vd_jpath: u64;
var vd_dpath: u64;
var vd_epath: u64;
var vd_chase_on: u64;
var vd_sy_later: u64;        // a later epoch the node catches up to over the window
var vd_bdd: u64;             // 32: a boundary the node committed
var vd_bdx: u64;             // its extra data (VD_OCAP)
var vd_bd_node: u64;         // epochs entered from the node's boundaries
var vd_logs_node: u64;       // dealer logs taken from the node's blocks
var vd_m_later: [u8; 64] = "sx_validator: behind; catching up over the window from epoch ";
var vd_chase: u64;
var vd_epochs: u64;
var vd_eother: u64;
var vd_ep_fin: u64;
var vd_ep_mine: u64;
var vd_ep_sent: [u64; 3];
var vd_ep_h: u64;
var vd_ch5: u64;
var vd_dealt: u64;
var vd_deal_last: u64;
var vd_dlog: u64;
var vd_dlogn: u64;           // our signed log once built (our proposals carry it)
var vd_m_deal: [u8; 64] = "sx_validator: dealt in epoch ";
var vd_m_dacks: [u8; 16] = " acks ";
var vd_m_dlog: [u8; 32] = " log bytes ";
var vd_m_dath: [u8; 16] = " at height ";
var vd_m_epn: [u8; 16] = " epoch ";
var vd_m_dkg: [u8; 32] = " dkg ch5/deal/ack/logs/ourack ";
var vd_mk: u64;
var vd_jcur: u64;
var vd_share: u64;
const VD_DCAP = 1048576;
var vd_dbuf: u64;

fn vd_die(code: u64) -> u64 {
    na_eputs(bufaddr(vd_m_die));
    na_enum(code);
    na_eput(10);
    na_eflush();
    exit(1);
    return 0;
}

// The n bytes at a as lowercase hex on stdout (n at most 2^20: halts beyond,
// where the old loop ran out of fuel).
@total fn vd_puthex(a: u64, n: u64) -> u64 {
    if n > 1048576 {
        rt_fatal(70);
        return 0;
    }
    let i = 0;
    while i < n fuel 1048576 {
        let b = mem_ld8(a, n, i);
        put(vd_hexd[(b >> 4) & 15]);
        put(vd_hexd[b & 15]);
        i = i + 1;
    }
    return 0;
}

fn vd_find(buf: u64, n: u64, from: u64, lit: u64) -> u64 {
    let m = 0;
    while load8(lit + m) != 0 fuel 256 {
        m = m + 1;
    }
    let i = from;
    while i + m <= n fuel 16777216 {
        let j = 0;
        while j < m && load8(buf + i + j) == load8(lit + j) fuel 256 {
            j = j + 1;
        }
        if j == m {
            return i;
        }
        i = i + 1;
    }
    return U64_ALL;
}

fn vd_unhex(s: u64, n: u64, dst: u64) -> u64 {
    let k = 0;
    while k < n / 2 fuel 1048576 {
        store8(dst + k, na_nib(load8(s + 2 * k)) * 16 + na_nib(load8(s + 2 * k + 1)));
        k = k + 1;
    }
    return n / 2;
}

// --- blocks (channel 3): the RLP execution block, TempoHeader ---------------

const VD_NB = 64;
var sb_len: [u64; VD_NB];
var sb_epoch: [u64; VD_NB];
var sb_view: [u64; VD_NB];
var sb_pview: [u64; VD_NB];
var sb_ctx: [u64; VD_NB];
var sb_num: [u64; VD_NB];
var sb_dig: u64;
var sb_parent: u64;
var sb_prop: u64;
var sb_next: u64;

// Parse block bytes into cache entry e; 1 ok.
fn sb_parse(e: u64, b: u64, n: u64) -> u64 {
    if rlp_list(b, b + n) != 0 {
        return 0;
    }
    let lim = rd_end;
    let hs = rd_off;
    if rlp_list(hs, lim) != 0 {
        return 0;
    }
    let he = rd_end;
    keccak256(hs, he - hs, sb_dig + 32 * e);
    let p = rd_off;
    let f = 0;
    while f < 3 fuel 3 {
        if rlp_uint(p, he, 32) != 0 {
            return 0;
        }
        p = rd_end;
        f = f + 1;
    }
    if rlp_list(p, he) != 0 {
        return 0;
    }
    let ee = rd_end;
    if rlp_fixed(rd_off, ee, 32) != 0 {
        return 0;
    }
    rlp_copy(sb_parent + 32 * e, rd_off, 32);
    p = ee;
    sb_ctx[e] = 0;
    if p < he {
        if rlp_list(p, he) != 0 {
            return 0;
        }
        let ce = rd_end;
        p = rd_off;
        if rlp_u64(p, ce) != 0 {
            return 0;
        }
        sb_epoch[e] = rd_val;
        p = rd_end;
        if rlp_u64(p, ce) != 0 {
            return 0;
        }
        sb_view[e] = rd_val;
        p = rd_end;
        if rlp_u64(p, ce) != 0 {
            return 0;
        }
        sb_pview[e] = rd_val;
        p = rd_end;
        if rlp_fixed(p, ce, 32) != 0 {
            return 0;
        }
        rlp_copy(sb_prop + 32 * e, rd_off, 32);
        sb_ctx[e] = 1;
    }
    sb_len[e] = n;
    return 1;
}

@total fn sb_find(d: u64) -> u64 {
    let e = 0;
    while e < VD_NB fuel VD_NB {
        if sb_len[e] != 0 && ns_eq(mem_at(sb_dig, 32 * VD_NB, 32 * e), d, 32) == 1 {
            return e;
        }
        e = e + 1;
    }
    return U64_ALL;
}

// --- node hooks: consensus/hooks_stub.tl (or node/val_glue.tl) ---------------

// The file at path into dst (at most cap bytes), or U64_ALL when absent.
fn vd_read_opt(path: u64, dst: u64, cap: u64) -> u64 {
    let fd = syscall6(SYS_OPEN, path, 0, 0, 0, 0, 0);
    if sk_bad(fd) {
        return U64_ALL;
    }
    let n = 0;
    while n < cap fuel 1048576 {
        let r = syscall6(SYS_READ, fd, dst + n, cap - n, 0, 0, 0);
        if sk_bad(r) || r == 0 {
            break;
        }
        n = n + r;
    }
    sys_close(fd);
    return n;
}

// --- journal ------------------------------------------------------------------

var jr_fd: u64;

fn journal_persist(addr: u64, len: u64) -> u64 {
    if jr_fd == 0 {
        return 0;
    }
    let k = 0;
    while k < len fuel 1024 {
        let r = syscall6(SYS_WRITE, jr_fd, addr + k, len - k, 0, 0, 0);
        if sk_bad(r) || r == 0 {
            vd_die(40);
        }
        k = k + r;
    }
    // fdatasync: a vote whose record may not be durable is never sent
    if sk_bad(syscall6(75, jr_fd, 0, 0, 0, 0, 0)) {
        vd_die(42);
    }
    return 0;
}

// PATH.tmp (path is NUL-terminated) into vd_jtmp, and the directory part of
// PATH ("." when none) into vd_jdir.
var vd_jtmp: [u8; 4104];
var vd_jdir: [u8; 4104];
fn jr_paths(path: u64) -> u64 {
    let n = 0;
    let sl = U64_ALL;
    while load8(path + n) != 0 && n < 4096 fuel 4096 {
        vd_jtmp[n] = load8(path + n);
        vd_jdir[n] = load8(path + n);
        if load8(path + n) == 47 {
            sl = n;
        }
        n = n + 1;
    }
    vd_jtmp[n] = 46;
    vd_jtmp[n + 1] = 116;
    vd_jtmp[n + 2] = 109;
    vd_jtmp[n + 3] = 112;
    vd_jtmp[n + 4] = 0;
    if sl == U64_ALL {
        vd_jdir[0] = 46;
        vd_jdir[1] = 0;
    } else if sl == 0 {
        vd_jdir[1] = 0;
    } else {
        vd_jdir[sl] = 0;
    }
    return 0;
}

// Keep only the records of views at or after v - SX_W (in memory and on
// disk). The kept records go to PATH.tmp, made durable and renamed over the
// journal (then the directory is synced), so a crash at any point leaves
// either the whole old journal or the whole new one: truncating the journal
// in place would lose every vote of the window to a crash before the
// rewrite is durable, and the restarted voter could vote twice in a view.
fn jr_compact(path: u64) -> u64 {
    let base = sx_jbuf;
    let v0 = 0;
    if sx_view[0] > SX_W {
        v0 = sx_view[0] - SX_W;
    }
    // own votes of the window, then the anchors as they stand
    let w = sx_compact(0, v0);
    jr_paths(path);
    // O_WRONLY|O_CREAT|O_TRUNC
    let fd = syscall6(SYS_OPEN, bufaddr(vd_jtmp), 577, 420, 0, 0, 0);
    if sk_bad(fd) {
        vd_die(41);
    }
    let old = jr_fd;
    jr_fd = fd;
    journal_persist(base, w);
    if sk_bad(syscall6(82, bufaddr(vd_jtmp), path, 0, 0, 0, 0)) {
        vd_die(43);
    }
    // O_RDONLY|O_DIRECTORY, fsync: the rename itself is durable
    let dfd = syscall6(SYS_OPEN, bufaddr(vd_jdir), 65536, 0, 0, 0, 0);
    if sk_bad(dfd) || sk_bad(syscall6(74, dfd, 0, 0, 0, 0, 0)) {
        vd_die(44);
    }
    sys_close(dfd);
    sys_close(old);
    return w;
}

// --- votes --------------------------------------------------------------------

// Ring of received votes awaiting their BLS check: signer + bytes.
const VD_VQ = 256;
const VD_VREC = 192;
var vq_len: [u64; VD_VQ];
var vq_from: [u64; VD_VQ];
var vq_buf: u64;
var vq_head: u64;
var vq_tail: u64;

fn vq_push(from: u64, m: u64, n: u64) -> u64 {
    if n > VD_VREC {
        return 0;
    }
    if vq_head - vq_tail >= VD_VQ {
        vq_tail = vq_tail + 1;
        vd_bls_skip = vd_bls_skip + 1;
    }
    let e = vq_head % VD_VQ;
    sx_copy(vq_buf + VD_VREC * e, m, n);
    vq_len[e] = n;
    vq_from[e] = from;
    vq_head = vq_head + 1;
    return 1;
}

// BLS-check queued votes; 1 when one was taken. The votes still needing a
// check among the oldest few (up to CWV_VBMAX) go as one batch (consensus/
// verify.tl cwv_vb_*: one Miller loop and one final exponentiation for
// all); a failed batch, or a single vote, is checked one by one, so each
// vote's verdict (and a faulty sender) is the one-by-one one. VD_VBATCH 0
// checks one vote per call, one by one, as before.
const VD_VBATCH = 1;
var vq_be: [u64; 4];
var vd_bls_bat: u64;              // batches that verified
var vd_bls_batn: u64;             // votes they verified
fn vq_check() -> u64 {
    if vq_tail == vq_head {
        return 0;
    }
    let want = 1;
    if VD_VBATCH == 1 {
        want = CWV_VBMAX;
    }
    let n = 0;
    let k = 0;
    while vq_tail != vq_head && n < want && k < 8 fuel 8 {
        let e = vq_tail % VD_VQ;
        vq_tail = vq_tail + 1;
        k = k + 1;
        if vq_need(e) == 1 {
            vq_be[n] = e;
            n = n + 1;
        }
    }
    if n >= 2 {
        cwv_vb_reset();
        let ok = 1;
        let i = 0;
        while i < n && ok == 1 fuel 4 {
            let e = vq_be[i];
            if cw_decode_vote(vq_buf + VD_VREC * e, vq_len[e]) == 0 || cwv_vb_add(vd_spk_get(cw_signer)) != 1 {
                ok = 0;
            }
            i = i + 1;
        }
        if ok == 1 && cwv_vb_check() == 1 {
            vd_bls_ok = vd_bls_ok + n;
            vd_bls_bat = vd_bls_bat + 1;
            vd_bls_batn = vd_bls_batn + n;
            return 1;
        }
    }
    let i = 0;
    while i < n fuel 4 {
        vq_one(vq_be[i]);
        i = i + 1;
    }
    return 1;
}

// 1 when queued vote e still needs its BLS check (decoded, this epoch's,
// neither proven by its certificate nor moot).
fn vq_need(e: u64) -> u64 {
    if cw_decode_vote(vq_buf + VD_VREC * e, vq_len[e]) == 0 {
        return 0;
    }
    if cw_epoch != vd_epoch || cw_signer >= vd_n {
        return 0;
    }
    // proven by the certificate its partials built (consensus/certs.tl)
    if cct_proven() == 1 {
        vd_bls_ok = vd_bls_ok + 1;
        vd_bls_cert = vd_bls_cert + 1;
        return 0;
    }
    // its certificate is already out: nothing left for its partials
    if cct_moot() == 1 {
        vd_bls_late = vd_bls_late + 1;
        return 0;
    }
    return 1;
}

// The one-by-one check of queued vote e (vq_need said it needs one).
fn vq_one(e: u64) -> u64 {
    if cw_decode_vote(vq_buf + VD_VREC * e, vq_len[e]) == 0 {
        return 0;
    }
    if cwv_vote(vd_spk_get(cw_signer)) == 1 {
        vd_bls_ok = vd_bls_ok + 1;
    } else {
        vd_bls_bad = vd_bls_bad + 1;
        vd_faulty[vq_from[e]] = 1;
        cct_drop(cw_signer);
    }
    return 1;
}

var vd_vbuf: [u8; 256];

// Member i's share public key (G2) of this epoch's polynomial, computed once.
var vd_spk_ok: [u64; 16];
fn vd_spk_get(i: u64) -> u64 {
    if vd_spk_ok[i] == 0 {
        cws_share_pk(i, vd_spk + 96 * i);
        vd_spk_ok[i] = 1;
    }
    return vd_spk + 96 * i;
}

// Seeds from votes: every vote carries its signer's partial signature of
// the round (the seed); t of them recover the view's seed signature
// (threshold_recover_bytes, Lagrange at 0), which elects the next view's
// leader as soon as the votes arrive, without waiting for a certificate.
// Recovered from partials that are BLS-checked only later, so the
// recovered seed is checked against the identity before the voter sees it
// (a bad partial then costs only the shortcut: the certificate's seed
// elects). Skipped once the next view's leader is known.
const PS_W = 64;
@slots(fe, 1) const VD_SEED = 8175;
var ps_view: [u64; PS_W];
var ps_mask: [u64; PS_W];
var ps_n: [u64; PS_W];
var ps_done: [u64; PS_W];
var ps_buf: u64;
var ps_out: [u8; 48];
var vd_seeds: u64;
var vd_seed_bad: u64;

fn ps_add(now: u64, view: u64, signer: u64, seed: u64) -> u64 {
    if signer >= 16 || cws_t == 0 {
        return 0;
    }
    // the view comes off the wire unchecked: only views near ours may take
    // a slot (one far view per slot would wipe the partials gathered there)
    let cur = sx_view[0];
    if (view > cur && view - cur >= PS_W) || (view < cur && cur - view >= PS_W) {
        return 0;
    }
    let e = view % PS_W;
    if ps_view[e] != view {
        ps_view[e] = view;
        ps_mask[e] = 0;
        ps_n[e] = 0;
        ps_done[e] = 0;
    }
    if ps_done[e] == 1 || ((ps_mask[e] >> signer) & 1) == 1 {
        return 0;
    }
    sx_copy(ps_buf + (e * 16 + signer) * 48, seed, 48);
    ps_mask[e] = ps_mask[e] | (1 << signer);
    ps_n[e] = ps_n[e] + 1;
    if ps_n[e] < cws_t {
        return 0;
    }
    ps_done[e] = 1;
    let s1 = sx_slot(view + 1);
    if s1 != SX_W * SX_NI && sv_leader[s1] != 0 {
        return 0;
    }
    let k = 0;
    let i = 0;
    while i < 16 && k < cws_t fuel 16 {
        if ((ps_mask[e] >> i) & 1) == 1 {
            cwv_load(TH_CSIG + k, ps_buf + (e * 16 + i) * 48, 48);
            th_idx[k] = i;
            k = k + 1;
        }
        i = i + 1;
    }
    if threshold_recover_bytes(VD_SEED, k) != 1 {
        return 0;
    }
    let q = pq_head % PQ_N;
    cws_raw_bytes(VD_SEED, pq_buf + 48 * q, 48);
    // one bad partial gives a wrong seed, and the voter keeps the first
    // seed of a view: check it (one pairing) before it elects a leader, or
    // a member could pick our leaders (a certificate's seed then decides)
    if cwv_seed(vd_ident, vd_epoch, view, pq_buf + 48 * q) != 1 {
        vd_seed_bad = vd_seed_bad + 1;
        return 0;
    }
    pq_view[q] = view;
    pq_head = pq_head + 1;
    vd_seeds = vd_seeds + 1;
    return 1;
}

// Recovered seeds wait here until the outbound queue was sent: sx_on_seed
// begins a new voter step, which clears the voter's outbound queue, so it
// must never run inside a handler or vd_flush.
const PQ_N = 16;
var pq_view: [u64; PQ_N];
var pq_buf: u64;
var pq_head: u64;
var pq_tail: u64;

fn vd_seed_drain(now: u64) -> u64 {
    while pq_tail < pq_head fuel PQ_N {
        let q = pq_tail % PQ_N;
        pq_tail = pq_tail + 1;
        sx_on_seed(now, pq_view[q], pq_buf + 48 * q);
        vd_flush();
    }
    return 0;
}

// TL_TRACE (the node sets vd_tr; 0: off): "TB <event> <view> <unix us> <a>"
// lines, the per-view stage times scripts/mixnet/trace.sh reads. Here the
// votes we send: n (notarize, after our verify), u (nullify), k (finalize,
// once we hold the view's notarization); val_glue adds the rest.
var vd_tr: u64;
var vd_trts: [u8; 16];
fn vd_tr_ev(ev: u64, view: u64, a: u64) -> u64 {
    syscall6(228, 0, bufaddr(vd_trts), 0, 0, 0, 0);
    put('T');
    put('B');
    put(' ');
    put(ev);
    put(' ');
    put_num(view);
    put(' ');
    put_num(load64(bufaddr(vd_trts)) * 1000000 + load64(bufaddr(vd_trts) + 8) / 1000);
    put(' ');
    put_num(a);
    put(10);
    return 0;
}

// Sign and send the voter's outbound queue.
fn vd_flush() -> u64 {
    let o = 0;
    while o < sx_ob_n fuel SX_OBMAX {
        let kind = VoteKind(sx_ob_kind[o]);
        let k = cws_vote(bufaddr(vd_vbuf), kind, vd_epoch, sx_ob_view[o], sx_ob_parent[o], sx_ob_dig + 32 * o, vd_me);
        if k != 0 {
            np_bcast(0, vd_epoch, bufaddr(vd_vbuf), k);
            ps_add(sx_now[0], sx_ob_view[o], vd_me, cws_msg + 176);
            cct_vote(bufaddr(vd_vbuf), k);
            vd_sent[kind] = vd_sent[kind] + 1;
            put('V');
            put(' ');
            put_num(kind);
            put(' ');
            put_num(sx_ob_view[o]);
            if sx_ob_re[o] == 1 {
                put(' ');
                put('r');
            }
            put(10);
            if vd_tr != 0 {
                let ev = 'n';
                if kind == VoteKind.Nullify {
                    ev = 'u';
                } else if kind == VoteKind.Finalize {
                    ev = 'k';
                }
                vd_tr_ev(ev, sx_ob_view[o], 0);
            }
        }
        o = o + 1;
    }
    sx_ob_n = 0;
    flush();
    return 0;
}

var vd_t48: u64;
fn arena_tmp48() -> u64 {
    if vd_t48 == 0 {
        vd_t48 = arena_alloc(48);
    }
    return vd_t48;
}

fn vd_on_vote(now: u64) -> u64 {
    if cw_decode_vote(np_msg, np_len) == 0 {
        return 0;
    }
    if cw_epoch != vd_epoch {
        vd_eother = vd_eother + 1;
        return 0;
    }
    if cw_signer != vd_pmap[np_from] || vd_faulty[np_from] == 1 {
        return 0;
    }
    vd_vin = vd_vin + 1;
    vq_push(np_from, np_msg, np_len);
    if vd_verbose == 1 && cw_kind == VoteKind.Notarize {
        put('N');
        put(' ');
        put_num(cw_view);
        put(' ');
        put_num(cw_signer);
        put(' ');
        put_num(sx_leader(cw_view));
        put(10);
    }
    let v = cw_view;
    let sg = cw_signer;
    let kind = cw_kind;
    let pv = cw_parent;
    let seed = arena_tmp48();
    sx_copy(seed, cw_ssig, 48);
    sx_on_vote(now, cw_kind, cw_signer, cw_epoch, cw_view, cw_parent, cw_payload);
    ps_add(now, v, sg, seed);
    cct_vote(np_msg, np_len);
    // a proposal on a parent view we hold no notarization for (only its
    // nullification, or nothing): fetch the parent's notarization
    if kind == VoteKind.Notarize && pv > sx_finv[0] && pv < v {
        if sx_have_notar(pv) == 0 {
            rv_want_notar(vd_epoch, pv, now + VD_FETCH_CERT);
        }
    }
    // and the nullifications of the views between that it lacks (Simplex's
    // resolver, channel 2), the view's leader asked first
    if kind == VoteKind.Notarize && pv < v && v - pv > 1 {
        vd_sr_need(now, v, pv, sx_leader(v), sg);
    }
    return 0;
}

// --- Simplex's resolver (net/sxres.tl, channel 2) ------------------------------
//
// Proposals whose ancestry lacks nullifications here: (view, parent view,
// peer to ask first), the last VD_SP seen. Each view between with no
// nullification known to the voter is fed from the certificates held (a
// nullification fetched or received earlier that the voter could not
// join to a run yet: outside its window) or fetched, lowest view first,
// again after every certificate the resolver brings.
const VD_SP = 4;
const VD_SPAN = 256;
var vd_sp_v: [u64; VD_SP];
var vd_sp_pv: [u64; VD_SP];
var vd_sp_ld: [u64; VD_SP];
var vd_sp_next: u64;
var vd_sr_fed: u64;
var vd_sr_want: u64;
var vd_sr_ok: u64;
var vd_ch2: u64;
var vd_srbuf: [u8; 256];

// The peer index of participant p (U64_ALL none).
@total fn vd_peer_of(p: u64) -> u64 {
    let i = 0;
    while i < vd_npeer fuel 16 {
        if vd_pmap[i] == p {
            return i;
        }
        i = i + 1;
    }
    return U64_ALL;
}

fn vd_sr_apply(now: u64, e: u64) -> u64 {
    let v = vd_sp_v[e];
    if v == 0 {
        return 0;
    }
    if v < sx_view[0] || v <= sx_finv[0] {
        vd_sp_v[e] = 0;
        return 0;
    }
    let w = vd_sp_pv[e] + 1;
    if w <= sx_finv[0] {
        w = sx_finv[0] + 1;
    }
    let n = 0;
    while w < v && n < VD_SPAN fuel VD_SPAN {
        if sx_nullified(w) == 0 {
            let c = sq_held(vd_epoch, w);
            if c != 0 {
                let cl = sq_hlen;
                let b = bufaddr(vd_srbuf);
                sx_copy(b, c, cl);
                if cw_decode_cert(b, cl) == 1 {
                    vd_sr_fed = vd_sr_fed + 1;
                    sx_on_cert(now, VoteKind.Nullify, vd_epoch, w, 0, cw_payload, b, cl);
                }
            } else if sq_want(vd_epoch, w, vd_sp_ld[e], now) == 1 {
                vd_sr_want = vd_sr_want + 1;
            }
        }
        w = w + 1;
        n = n + 1;
    }
    return 0;
}

fn vd_sr_apply_all(now: u64) -> u64 {
    let e = 0;
    while e < VD_SP fuel VD_SP {
        vd_sr_apply(now, e);
        e = e + 1;
    }
    return 0;
}

// A proposal at view v on parent view pv (leader: its participant index,
// else the signer's).
fn vd_sr_need(now: u64, v: u64, pv: u64, leader: u64, signer: u64) -> u64 {
    if pv >= v || v - pv < 2 || v < sx_view[0] || v >= sx_view[0] + SX_W {
        return 0;
    }
    let e = 0;
    while e < VD_SP fuel VD_SP {
        if vd_sp_v[e] == v && vd_sp_pv[e] == pv {
            return 0;
        }
        e = e + 1;
    }
    e = vd_sp_next % VD_SP;
    vd_sp_next = vd_sp_next + 1;
    let ld = vd_peer_of(leader);
    if ld == U64_ALL {
        ld = vd_peer_of(signer);
    }
    vd_sp_v[e] = v;
    vd_sp_pv[e] = pv;
    vd_sp_ld[e] = ld;
    vd_sr_apply(now, e);
    return 0;
}

// A certificate the resolver brought for a request (sq_on_resp 3): checked
// as validate() does (sq_check, then BLS against the identity), kept to
// serve, then given to the voter as a channel-1 certificate is.
fn vd_on_srcert(now: u64, c: u64, cl: u64) -> u64 {
    let ok = 0;
    if cl <= 256 && sq_check(c, cl, sq_cep, sq_cview) == 1 && cwv_cert(vd_ident) == 1 {
        ok = 1;
    }
    sq_result(now, ok);
    if ok == 0 {
        vd_cert_bad = vd_cert_bad + 1;
        return 0;
    }
    vd_sr_ok = vd_sr_ok + 1;
    let b = bufaddr(vd_srbuf);
    sx_copy(b, c, cl);
    let kind = cw_kind;
    let v = cw_view;
    let par = cw_parent;
    let pl = b;
    if kind != VoteKind.Nullify {
        pl = b + (cw_payload - c);
    }
    sq_cert(b, cl);
    let cok = cwv_known(b, cl);
    if cok == 1 {
        rv_cert(cok, b, cl);
    }
    if kind != VoteKind.Nullify && sx_slot(v) != SX_W * SX_NI && sb_find(pl) == U64_ALL {
        rv_want(pl, now + VD_FETCH_CERT);
    }
    let pas = sx_passive[0];
    if v >= sx_view[0] + SX_W {
        sx_passive[0] = 1;
    }
    sx_on_cert(now, kind, vd_epoch, v, par, pl, b, cl);
    sx_passive[0] = pas;
    vd_sr_apply_all(now);
    return 0;
}

// Requests due on channel 2, each to one connected member.
fn vd_sr_tick(now: u64) -> u64 {
    let up = 0;
    let i = 0;
    while i < np_n fuel NP_MAX {
        if np_fd[i] != U64_ALL {
            up = up | (1 << i);
        }
        i = i + 1;
    }
    let k = sq_tick(now, sx_finv[0], up, np_me, np_n);
    while k > 0 fuel 16 {
        np_send(sq_to, 2, vd_epoch, sq_tx, k);
        k = sq_tick(now, sx_finv[0], up, np_me, np_n);
    }
    return 0;
}

// A notarization fetched for a proposal's parent (rv_want_notar, rv_on_msg
// 3): BLS-checked as a channel-1 certificate, kept (rv_cert), its block fed
// as a broadcast one, then given to the voter.
var vd_nbuf: [u8; 512];
var vd_nfetch: u64;
fn vd_on_notar(now: u64, m: u64) -> u64 {
    let c = bufaddr(vd_nbuf);
    if rv_ncl + 1 > 512 {
        return 0;
    }
    store8(c, VoteKind.Notarize);
    sx_copy(c + 1, m + rv_off, rv_ncl);
    let cl = rv_ncl + 1;
    let b = m + rv_off + rv_ncl;
    let bl = rv_len - rv_ncl;
    if cw_decode_cert(c, cl) == 0 || cw_kind != VoteKind.Notarize || cw_epoch != vd_epoch || cwv_cert(vd_ident) != 1 {
        vd_cert_bad = vd_cert_bad + 1;
        return 0;
    }
    let v = cw_view;
    let par = cw_parent;
    let pl = cw_payload;
    vd_nfetch = vd_nfetch + 1;
    let cok = cwv_known(c, cl);
    if cok == 1 {
        rv_cert(cok, c, cl);
    }
    sq_cert(c, cl);
    vd_on_block(now, b, bl);
    sx_on_cert(now, VoteKind.Notarize, vd_epoch, v, par, pl, c, cl);
    vd_sr_apply_all(now);
    return 0;
}

// A backfilled height (rv_on_msg 4): its finalization BLS-checked against
// the identity (a reshare keeps it, so any epoch's), then stored.
var vd_bfok: u64;
fn vd_on_bf(now: u64, m: u64) -> u64 {
    let c = bufaddr(vd_nbuf);
    if rv_ncl + 1 > 512 {
        rv_bf_reject(now);
        return 0;
    }
    store8(c, VoteKind.Finalize);
    sx_copy(c + 1, m + rv_off, rv_ncl);
    if cw_decode_cert(c, rv_ncl + 1) == 0 || cw_kind != VoteKind.Finalize || cwv_cert(vd_ident) != 1 {
        vd_cert_bad = vd_cert_bad + 1;
        rv_bf_reject(now);
        return 0;
    }
    vd_bfok = vd_bfok + 1;
    rv_bf_store(m);
    return 0;
}

// Catch-up (rv_sy_*): while the node is behind (node_sync: the next height
// it applies, 0 when not), Finalized{h} answers are taken in height order,
// a run of up to VD_SY_BATCH held heights that link up by hash from the
// tip at a time. The run's top finalization alone is BLS-checked: it
// finalizes the blocks below it, which its block commits to by hash
// (docs/ARCHITECTURE.md, catch-up). Their own finalizations (each naming
// its block) are kept unchecked (rv_sy_done_anc) and checked later as one
// batch (vd_dv_tick) before the store serves them. When the top one fails,
// the whole run's are checked as one batch (cwv_batch_*; one by one when
// the batch fails, up to the first bad one). Then each block is fed as a
// fetched one and committed (node_sync_commit, 1 when it became the tip,
// or the tip is already past its height).
const VD_SY_BATCH = 32;
var vd_sytip: u64;
var vd_sybuf: u64;
var vd_sylen: [u64; VD_SY_BATCH];
var vd_sync_ok: u64;
var vd_sync_batches: u64;
var vd_sync_top: u64;
var vd_dv_ok: u64;
var vd_dv_bad: u64;
var vd_dv_last: u64;
fn vd_sync(now: u64) -> u64 {
    if vd_sytip == 0 {
        vd_sytip = arena_alloc(32);
        vd_sybuf = arena_alloc(256 * VD_SY_BATCH);
    }
    if vd_sy_later != 0 && vd_sy_later <= vd_epoch {
        vd_sy_later = 0;
        node_sync_later(vd_epoch, 0, now);
    }
    rv_sy_set(node_sync(vd_sytip, now), vd_sytip);
    rv_sy_tick(now);
    let k = rv_sy_run(now, VD_SY_BATCH);
    if k == 0 {
        // checks deferred finalizations while nothing is ready: a full
        // batch while catching up, a few at a time while voting
        if rv_sy_on == 1 {
            vd_dv_tick(VD_SY_BATCH);
        } else if now >= vd_dv_last + 200 {
            vd_dv_last = now;
            vd_dv_tick(4);
        }
        return 0;
    }
    let h0 = rv_sy_base;
    // gap blocks (rv_sy_gap: heights no member has a finalization for,
    // fetched by digest from the block above) have none: the run ends at
    // its last finalization, whose check vouches for every block below it
    k = rv_sy_trim(k);
    if k == 0 {
        return 0;
    }
    let gap = rv_sy_rgap;
    // the finalizations, tagged; each names its block (bad: the first
    // that does not decode or name it)
    let good = 1;
    let bad = k - 1;
    let i = 0;
    while i < k fuel VD_SY_BATCH {
        rv_sy_pick_at(i);
        let c = vd_sybuf + 256 * i;
        if rv_sy_cl == 0 {
            vd_sylen[i] = 0;
            i = i + 1;
            continue;
        }
        vd_sylen[i] = rv_sy_cl + 1;
        if rv_sy_cl + 1 > 256 {
            k = i;
            break;
        }
        store8(c, VoteKind.Finalize);
        sx_copy(c + 1, rv_sy_c, rv_sy_cl);
        if cw_decode_cert(c, rv_sy_cl + 1) == 0 || cw_kind != VoteKind.Finalize || ns_eq(cw_payload, rv_sy_d, 32) == 0 {
            if good == 1 {
                bad = i;
            }
            good = 0;
        }
        i = i + 1;
    }
    if k == 0 {
        rv_sy_done(0, now);
        return 0;
    }
    vd_sync_batches = vd_sync_batches + 1;
    let ok = 0;
    let top = 0;
    if good == 1 {
        rv_sy_pick_at(k - 1);
        if cw_decode_cert(vd_sybuf + 256 * (k - 1), vd_sylen[k - 1]) == 1 && cwv_cert(vd_ident) == 1 {
            ok = k;
            top = 1;
            vd_sync_top = vd_sync_top + 1;
        }
    }
    // with a gap block below, only the top finalization vouches for the
    // run: the height whose finalization failed is asked again (failing
    // the base, a gap block, would keep the bad one held)
    if ok == 0 && gap == 1 {
        vd_cert_bad = vd_cert_bad + 1;
        rv_sy_fail_at(bad, now);
        return 0;
    }
    if ok == 0 {
        cwv_batch_reset();
        i = 0;
        while i < k && good == 1 fuel VD_SY_BATCH {
            rv_sy_pick_at(i);
            cw_decode_cert(vd_sybuf + 256 * i, vd_sylen[i]);
            if cwv_batch_add() != 1 {
                good = 0;
            }
            i = i + 1;
        }
        if good == 1 && cwv_batch_check(vd_ident) == 1 {
            ok = k;
        } else {
            // one by one, up to the first bad one
            while ok < k fuel VD_SY_BATCH {
                rv_sy_pick_at(ok);
                let c = vd_sybuf + 256 * ok;
                if cw_decode_cert(c, vd_sylen[ok]) == 0 || cw_kind != VoteKind.Finalize || ns_eq(cw_payload, rv_sy_d, 32) == 0 || cwv_cert(vd_ident) != 1 {
                    break;
                }
                ok = ok + 1;
            }
            if ok == 0 {
                vd_cert_bad = vd_cert_bad + 1;
                rv_sy_done(0, now);
                return 0;
            }
        }
    }
    i = 0;
    while i < ok fuel VD_SY_BATCH {
        if rv_sy_base != h0 + i {
            return i;
        }
        rv_sy_pick_at(0);
        let c = vd_sybuf + 256 * i;
        let ep = 0;
        let v = 0;
        if vd_sylen[i] != 0 {
            cw_decode_cert(c, vd_sylen[i]);
            ep = cw_epoch;
            v = cw_view;
        }
        vd_on_block(now, rv_sy_b, rv_sy_bl);
        // below a checked top: committed without its certificate, which
        // is checked later
        let cl = vd_sylen[i];
        if top == 1 && i + 1 < ok {
            cl = 0;
        }
        if node_sync_commit(rv_sy_d, rv_sy_base, ep, v, c, cl) == 0 {
            rv_sy_done(0, now);
            return i;
        }
        if cl == 0 {
            rv_sy_done_anc(now);
        } else {
            rv_sy_done(1, now);
        }
        vd_sync_ok = vd_sync_ok + 1;
        i = i + 1;
    }
    return ok;
}

// Up to max deferred finalizations (rv_dv_*), oldest first, BLS-checked
// as one batch (one by one when it fails) and stored with their blocks;
// a bad one is dropped (the store keeps its block as an ancestor).
fn vd_dv_tick(max: u64) -> u64 {
    let n = rv_dv_count();
    if n == 0 {
        return 0;
    }
    if n > max {
        n = max;
    }
    if n > VD_SY_BATCH {
        n = VD_SY_BATCH;
    }
    cwv_batch_reset();
    let good = 1;
    let i = 0;
    while i < n fuel VD_SY_BATCH {
        let d = rv_dv_at(i);
        let c = vd_sybuf + 256 * i;
        vd_sylen[i] = 0;
        if d != 0 && rv_dv_ccl + 1 <= 256 {
            store8(c, VoteKind.Finalize);
            sx_copy(c + 1, rv_dv_c, rv_dv_ccl);
            vd_sylen[i] = rv_dv_ccl + 1;
        }
        if vd_sylen[i] == 0 {
            good = 0;
        } else if cw_decode_cert(c, vd_sylen[i]) == 0 || cw_kind != VoteKind.Finalize || ns_eq(cw_payload, d, 32) == 0 || cwv_batch_add() != 1 {
            good = 0;
        }
        i = i + 1;
    }
    let all = 0;
    if good == 1 && cwv_batch_check(vd_ident) == 1 {
        all = 1;
    }
    i = 0;
    while i < n fuel VD_SY_BATCH {
        let ok = all;
        if all == 0 {
            let d = rv_dv_at(i);
            let c = vd_sybuf + 256 * i;
            if vd_sylen[i] != 0 {
                if cw_decode_cert(c, vd_sylen[i]) == 1 && cw_kind == VoteKind.Finalize && ns_eq(cw_payload, d, 32) == 1 && cwv_cert(vd_ident) == 1 {
                    ok = 1;
                }
            }
        }
        if ok == 1 && rv_dv_store(i) == 1 {
            vd_dv_ok = vd_dv_ok + 1;
        } else if ok == 0 {
            vd_dv_bad = vd_dv_bad + 1;
        }
        i = i + 1;
    }
    rv_dv_pop(n);
    return n;
}

fn vd_on_cert(now: u64) -> u64 {
    if vd_faulty[np_from] == 1 {
        return 0;
    }
    if cw_decode_cert(np_msg, np_len) == 0 {
        vd_cert_bad = vd_cert_bad + 1;
        return 0;
    }
    if cw_epoch != vd_epoch {
        vd_eother = vd_eother + 1;
        vd_cert_later(now);
        return 0;
    }
    let s = sx_slot(cw_view);
    // a certificate whose seed already set the next view's leader adds
    // nothing once its kind is known for the view
    let s1 = sx_slot(cw_view + 1);
    let seeded = 0;
    if s1 != SX_W * SX_NI && sv_leader[s1] != 0 {
        seeded = 1;
    }
    if s != SX_W * SX_NI && seeded == 1 {
        if cw_kind == VoteKind.Nullify && sv_cnull[s] != 0 {
            vd_cert_dup = vd_cert_dup + 1;
            return 0;
        }
        if cw_kind == VoteKind.Notarize && sv_cnotar[s] != 0 {
            vd_cert_dup = vd_cert_dup + 1;
            return 0;
        }
        if cw_kind == VoteKind.Finalize && sv_cfin[s] != 0 {
            vd_cert_dup = vd_cert_dup + 1;
            return 0;
        }
    } else if cw_view < sx_view[0] {
        vd_cert_dup = vd_cert_dup + 1;
        return 0;
    }
    if cwv_cert(vd_ident) != 1 {
        // an honest member forwards only verified certificates: block the
        // sender (commonware blocks it too), or each forged certificate
        // costs a pairing check and one member could keep the loop busy
        vd_cert_bad = vd_cert_bad + 1;
        vd_faulty[np_from] = 1;
        cct_drop(np_from);
        return 0;
    }
    vd_cert_ok = vd_cert_ok + 1;
    cct_got(cw_kind, cw_view, np_msg, np_len);
    let cok = cwv_known(np_msg, np_len);
    if cok == 1 {
        rv_cert(cok, np_msg, np_len);
    }
    sq_cert(np_msg, np_len);
    if cw_kind != VoteKind.Nullify && s != SX_W * SX_NI && sb_find(cw_payload) == U64_ALL {
        rv_want(cw_payload, now + VD_FETCH_CERT);
    }
    // far ahead (joining, or after a stall): skip there as an observer does
    let pas = sx_passive[0];
    if cw_view >= sx_view[0] + SX_W {
        sx_passive[0] = 1;
    }
    sx_on_cert(now, cw_kind, cw_epoch, cw_view, cw_parent, cw_payload, np_msg, np_len);
    sx_passive[0] = pas;
    return 0;
}

// Certificates we assembled (consensus/certs.tl) or forward, on channel 1.
fn cert_send(buf: u64, len: u64) -> u64 {
    let skip = 0;
    if vd_drop1 != 0 && ((vd_drop1k >> load8(buf)) & 1) == 1 {
        skip = vd_drop1;
        vd_drop1n = vd_drop1n + 1;
    }
    np_bcast_skip(1, vd_epoch, buf, len, skip);
    let cok = cwv_known(buf, len);
    if cok == 1 {
        rv_cert(cok, buf, len);
    }
    sq_cert(buf, len);
    return 0;
}

fn vd_on_block(now: u64, b: u64, n: u64) -> u64 {
    let e = sb_next % VD_NB;
    sb_len[e] = 0;
    if sb_parse(e, b, n) == 0 {
        return 0;
    }
    rv_have(sb_dig + 32 * e);
    rv_store(sb_dig + 32 * e, b, n);
    sb_next = sb_next + 1;
    vd_blocks = vd_blocks + 1;
    vd_block_epoch(e, now, b, n);
    if vd_verbose == 1 {
        put('B');
        put(' ');
        put_num(sb_view[e]);
        put(' ');
        put_num(np_from);
        put(10);
    }
    sx_on_block(now, sb_dig + 32 * e, b, n);
    // a proposed block names its parent view: the nullifications between
    if sb_ctx[e] == 1 && sb_epoch[e] == vd_epoch && sb_pview[e] < sb_view[e] && sb_view[e] - sb_pview[e] > 1 {
        vd_sr_need(now, sb_view[e], sb_pview[e], sx_leader(sb_view[e]), U64_ALL);
    }
    return 0;
}

// --- epochs -------------------------------------------------------------------

// Boundary candidates: blocks at the epoch's last height carrying the next
// epoch's outcome (more than one when views re-proposed the height).
const VD_NC = 4;
var vd_cand_n: [u64; VD_NC];
var vd_cand_dig: u64;
var vd_cand: u64;
var vd_cand_next: u64;
var vd_cand_auth: u64;
var vd_lastfd: u64;
// Boundaries of later epochs met on a walk back from a verified certificate
// of epoch vd_chase_ep (final: below that epoch's first height): entered
// one after another once the walk reached ours.
const VD_NA = 8;
var vd_auth_ep: [u64; VD_NA];
var vd_auth_n: [u64; VD_NA];
var vd_auth_dig: u64;
var vd_auth: u64;
var vd_chase_ep: u64;

@total fn vd_auth_find(ep: u64) -> u64 {
    let a = ep % VD_NA;
    if vd_auth_n[a] != 0 && vd_auth_ep[a] == ep {
        return a;
    }
    return U64_ALL;
}

@total fn vd_cand_find(d: u64) -> u64 {
    let c = 0;
    while c < VD_NC fuel VD_NC {
        if vd_cand_n[c] != 0 && ep_eq(vd_cand_dig + 32 * c, d, 32) == 1 {
            return c;
        }
        c = c + 1;
    }
    return U64_ALL;
}

// Height and extra data of the block just cached at e: a boundary
// candidate, a dealer log of the epoch's DKG round, a step of the walk back
// from a later epoch.
fn vd_block_epoch(e: u64, now: u64, b: u64, n: u64) -> u64 {
    sb_num[e] = U64_ALL;
    if ep_hdr(b, n) == 0 {
        return 0;
    }
    sb_num[e] = ep_h_num;
    if ep_len == 0 {
        return 0;
    }
    let dig = sb_dig + 32 * e;
    let h = ep_h_num;
    let x = ep_h_x;
    let xn = ep_h_xn;
    let par = ep_h_parent;
    if vd_verbose >= 2 && xn > 0 {
        put('X');
        put(' ');
        put_num(h);
        put(' ');
        vd_puthex(dig, 32);
        put(' ');
        vd_puthex(x, xn);
        put(10);
        flush();
    }
    let last = ep_last(vd_epoch);
    if h == last {
        vd_cand_add(dig, x, xn);
    } else if xn > 0 && h < last && ep_of(h) == vd_epoch {
        dk_on_log(x, xn);
    }
    if vd_chase_on == 1 && ep_eq(dig, vd_chase, 32) == 1 {
        vd_walk(now);
    }
    return 0;
}

// A block at the epoch's last height: a boundary candidate when its extra
// data is the next epoch's outcome.
fn vd_cand_add(dig: u64, x: u64, xn: u64) -> u64 {
    if xn == 0 || xn > VD_OCAP || vd_cand_find(dig) != U64_ALL {
        return 0;
    }
    if ep_outcome(x, xn) != 1 || ep_o_epoch != vd_epoch + 1 {
        return 0;
    }
    let c = vd_cand_next % VD_NC;
    vd_cand_next = vd_cand_next + 1;
    ep_cpy(vd_cand + VD_OCAP * c, x, xn);
    ep_cpy(vd_cand_dig + 32 * c, dig, 32);
    vd_cand_n[c] = xn;
    return 1;
}

// One step of the walk back: the block vd_chase (bytes b, n).
fn vd_walk_step(b: u64, n: u64) -> u64 {
    if ep_hdr(b, n) == 0 {
        vd_chase_on = 0;
        return 0;
    }
    let h = ep_h_num;
    let x = ep_h_x;
    let xn = ep_h_xn;
    let last = ep_last(vd_epoch);
    if h == last {
        vd_chase_on = 0;
        vd_cand_add(vd_chase, x, xn);
        vd_cand_auth = vd_cand_find(vd_chase);
        return 0;
    }
    if h < last {
        vd_chase_on = 0;
        return 0;
    }
    let k = ep_of(h);
    if h == ep_last(k) && k < vd_chase_ep && xn > 0 && xn <= VD_OCAP {
        let par = ep_h_parent;
        if ep_outcome(x, xn) == 1 && ep_o_epoch == k + 1 {
            let a = (k + 1) % VD_NA;
            vd_auth_ep[a] = k + 1;
            vd_auth_n[a] = xn;
            ep_cpy(vd_auth + VD_OCAP * a, x, xn);
            ep_cpy(vd_auth_dig + 32 * a, vd_chase, 32);
        }
        ep_cpy(vd_chase, par, 32);
        return 1;
    }
    ep_cpy(vd_chase, ep_h_parent, 32);
    return 1;
}

// Walk back through the blocks held (the resolver's store), fetching the
// first one missing; its arrival continues the walk.
fn vd_walk(now: u64) -> u64 {
    let steps = 0;
    while vd_chase_on == 1 && steps < 1024 fuel 1024 {
        let s = rv_sfind(vd_chase);
        if s == U64_ALL {
            rv_want(vd_chase, now);
            return 0;
        }
        vd_walk_step(rv_sbuf + RV_BMAX * s, rv_slen[s]);
        steps = steps + 1;
    }
    return 0;
}

// A certificate of another epoch: one of a later epoch (BLS-checked against
// the identity, which a reshare keeps) means the network moved on without
// us; walk its block's ancestors back to our epoch's boundary.
fn vd_cert_later(now: u64) -> u64 {
    if cw_epoch <= vd_epoch || ep_len == 0 || cw_kind == VoteKind.Nullify {
        return 0;
    }
    // already catching up over the window to this epoch or a later one
    if vd_sy_later >= cw_epoch && node_sync_later(vd_epoch, vd_sy_later, now) == 1 {
        return 0;
    }
    if vd_chase_on == 1 || vd_cand_auth != U64_ALL {
        return 0;
    }
    if cwv_cert(vd_ident) != 1 {
        vd_cert_bad = vd_cert_bad + 1;
        return 0;
    }
    // the node catches up from its tip over the Finalized window, across
    // the boundaries; the voter follows it (vd_epoch_tick)
    if node_sync_later(vd_epoch, cw_epoch, now) == 1 {
        if vd_sy_later == 0 {
            na_eputs(bufaddr(vd_m_later));
            na_enum(vd_epoch);
            na_eput(32);
            na_enum(cw_epoch);
            na_eput(10);
            na_eflush();
        }
        vd_sy_later = cw_epoch;
        return 0;
    }
    vd_sy_later = 0;
    vd_chase_on = 1;
    vd_chase_ep = cw_epoch;
    ep_cpy(vd_chase, cw_payload, 32);
    na_eputs(bufaddr(vd_m_chase));
    na_eput(10);
    na_eflush();
    vd_walk(now);
    return 0;
}

@total fn vd_put_epoch_line() -> u64 {
    put('E');
    put(' ');
    put_num(vd_epoch);
    put(' ');
    vd_puthex(vd_bound, 32);
    put(' ');
    if vd_hasshare == 1 {
        put('s');
        put('h');
        put('a');
        put('r');
        put('e');
        put(' ');
        put_num(vd_me);
    } else {
        put('n');
        put('o');
        put('s');
        put('h');
        put('a');
        put('r');
        put('e');
    }
    put(10);
    flush();
    return 0;
}

// Dealer logs of epoch in the blocks held (the resolver's store): blocks of
// an epoch that arrived before we entered it (catching up).
fn vd_rescan_logs(epoch: u64) -> u64 {
    if ep_len == 0 {
        return 0;
    }
    let s = 0;
    while s < RV_NS fuel RV_NS {
        if rv_slen[s] != 0 && ep_hdr(rv_sbuf + RV_BMAX * s, rv_slen[s]) == 1 {
            if ep_h_xn > 0 && ep_of(ep_h_num) == epoch && ep_h_num < ep_last(epoch) {
                dk_on_log(ep_h_x, ep_h_xn);
            }
        }
        s = s + 1;
    }
    // and the logs of the blocks the node committed (it may be epochs
    // ahead: a restart, a catch-up)
    vd_logs_node = vd_logs_node + node_logs(epoch);
    return 0;
}

// The epoch that ends: its counters, on stdout.
fn vd_put_epoch_end() -> u64 {
    na_eputs(bufaddr(vd_m_ep));
    na_enum(vd_epoch);
    na_eputs(bufaddr(vd_m_epf));
    na_enum(vd_fin - vd_ep_fin);
    na_eputs(bufaddr(vd_m_epm));
    na_enum(vd_fin_mine - vd_ep_mine);
    na_eputs(bufaddr(vd_m_eps));
    na_enum(vd_sent[0] - vd_ep_sent[0]);
    na_eput(47);
    na_enum(vd_sent[1] - vd_ep_sent[1]);
    na_eput(47);
    na_enum(vd_sent[2] - vd_ep_sent[2]);
    na_eputs(bufaddr(vd_m_epd));
    na_enum(dk_n_deal);
    na_eput(47);
    na_enum(dk_n_ack);
    na_eput(47);
    na_enum(dk_n_bad);
    na_eput(47);
    na_enum(dk_n_logs);
    na_eput(47);
    na_enum(dk_n_logbad);
    na_eput(47);
    na_enum(dk_n_logack);
    na_eput(47);
    na_enum(dk_n_rev);
    na_eput(47);
    na_enum(dk_n_used_rev);
    na_eputs(bufaddr(vd_m_dacks));
    na_enum(dk_n_dacks);
    na_eput(10);
    na_eflush();
    put('E');
    put('P');
    put('O');
    put('C');
    put('H');
    put(' ');
    put_num(vd_epoch);
    put(' ');
    put_num(vd_fin - vd_ep_fin);
    put(' ');
    put_num(vd_fin_mine - vd_ep_mine);
    put(' ');
    put_num(vd_sent[0] - vd_ep_sent[0]);
    put(' ');
    put_num(vd_sent[2] - vd_ep_sent[2]);
    put(' ');
    put_num(dk_n_logack);
    put(10);
    flush();
    return 0;
}

// Add the keys of the set encoding at s (count n) that the peer set lacks,
// up to NP_MAX peers; removed validators stay (their votes map to no
// signer in vd_enter and are dropped).
fn vd_track(s: u64, n: u64) -> u64 {
    let k = 0;
    while k < n fuel 16 {
        let key = ep_set_key(s, k);
        let i = 0;
        let have = 0;
        while i < vd_npeer fuel 16 {
            if ns_eq(vd_keys + 32 * i, key, 32) == 1 {
                have = 1;
            }
            i = i + 1;
        }
        if have == 0 && vd_npeer < NP_MAX {
            ep_cpy(vd_keys + 32 * vd_npeer, key, 32);
            // our own key (a validator that joins through a reshare):
            // never dialed, nothing sent to it
            if ns_eq(key, vd_mypk, 32) == 1 {
                np_me = vd_npeer;
            }
            vd_npeer = vd_npeer + 1;
            np_grow(vd_npeer);
            na_eputs(bufaddr(vd_m_track));
            na_enum(vd_npeer - 1);
            na_eput(10);
            na_eflush();
        }
        k = k + 1;
    }
    return 0;
}

// Enter epoch (its outcome in vd_cur): participants, polynomial, share,
// certificate assembly, the DKG round, a fresh voter instance and its
// journal. restoring = 1 at start-up (the passive start rules apply), 0 at
// a boundary (vote from view 1 when we hold a share).
fn vd_enter(epoch: u64, bound: u64, share: u64, now: u64, restoring: u64) -> u64 {
    if ep_outcome(vd_cur, vd_curn) != 1 || ep_o_nplayers > NP_MAX {
        vd_die(30);
    }
    // a reshare that adds validators: its players and the next round's
    // join the peer set (commonware tracks both), so they are accepted
    // and dealt to
    vd_track(ep_o_players, ep_o_nplayers);
    vd_track(ep_o_next, ep_o_nnext);
    // the peers track this epoch's players and next players now: dial at
    // once whatever backoff an earlier refused or failed dial left, so a
    // next player a reshare adds reaches every dealer in the round's
    // first half (backed off to 60 s, it missed a 20-block epoch's round)
    let di = 0;
    while di < 16 fuel 16 {
        vd_dial_at[di] = 0;
        vd_dial_bo[di] = 0;
        di = di + 1;
    }
    vd_epoch = epoch;
    node_floor(epoch);
    ep_cpy(vd_bound, bound, 32);
    vd_poly = ep_o_coef;
    vd_t = ep_o_t;
    vd_ident = vd_poly;
    let n = ep_o_nplayers;
    vd_n = n;
    let pset = ep_o_players;
    vd_me = ep_set_find(pset, n, vd_mypk);
    // removed by a reshare: neither a player nor a next player of this
    // epoch after being a player (the others stop tracking our key; we
    // hold no share and have nothing to deal). It keeps following as an
    // observer while peers still feed it (vd_alone_tick)
    vd_gone = 0;
    if vd_me != U64_ALL {
        vd_was_player = 1;
    } else if vd_was_player == 1 && ep_set_find(ep_o_next, ep_o_nnext, vd_mypk) == U64_ALL {
        vd_gone = 1;
        vd_alone_t = now;
        vd_alone_p = vd_fin + vd_sync_ok;
        na_eputs(bufaddr(vd_m_left));
        na_enum(epoch);
        na_eputs(bufaddr(vd_m_left2));
        na_eput(10);
        na_eflush();
    }
    let i = 0;
    while i < 16 fuel 16 {
        vd_pmap[i] = U64_ALL;
        if i < vd_npeer {
            vd_pmap[i] = ep_set_find(pset, n, vd_keys + 32 * i);
        }
        vd_faulty[i] = 0;
        i = i + 1;
    }
    // the DKG round of this epoch (dealers = its players)
    dk_round(epoch, ep_o_full, ep_o_out, ep_o_outn, vd_poly, vd_t, pset, n, ep_o_next, ep_o_nnext, 1);
    vd_rescan_logs(epoch);
    if ep_outcome(vd_cur, vd_curn) != 1 {
        vd_die(30);
    }
    cws_poly(vd_poly, vd_t);
    cws_have_sk = 0;
    vd_hasshare = 0;
    // members' share keys are computed when a vote of theirs is first
    // checked (vq_check): n G2 evaluations here stalled the loop as the
    // epoch's first views ran
    i = 0;
    while i < 16 fuel 16 {
        vd_spk_ok[i] = 0;
        i = i + 1;
    }
    if vd_me != U64_ALL {
        vd_spk_get(vd_me);
    }
    if share != 0 && vd_me != U64_ALL {
        cws_set_share(share);
        let mk = vd_mk;
        cws_my_pk(mk);
        if ns_eq(mk, vd_spk + 96 * vd_me, 96) == 1 {
            vd_hasshare = 1;
            if share != vd_share {
                ep_cpy(vd_share, share, 32);
            }
        } else {
            cws_have_sk = 0;
        }
    }
    cct_init(vd_ident, vd_t, epoch);
    let me = vd_me;
    if me == U64_ALL {
        me = n;
    }
    sx_init(0, n, me, 1, epoch, 0, vd_tmo, bound);
    sq_select(0);
    sq_reset(epoch);
    vd_sp_next = 0;
    let spi = 0;
    while spi < VD_SP fuel VD_SP {
        vd_sp_v[spi] = 0;
        spi = spi + 1;
    }
    sx_elector(0, SX_EL_V1);
    sx_participants(0, pset + 1, n);
    sx_now[0] = now;
    sx_deadline[0] = now + vd_tmo;
    ep_cpy(vd_lastfd, bound, 32);
    // per-epoch driver state
    vq_tail = vq_head;
    i = 0;
    while i < PS_W fuel PS_W {
        ps_view[i] = 0;
        ps_done[i] = 0;
        i = i + 1;
    }
    pq_tail = pq_head;
    vd_active_from = 0;
    vd_restored = 0;
    i = 0;
    while i < VD_NC fuel VD_NC {
        vd_cand_n[i] = 0;
        i = i + 1;
    }
    vd_cand_auth = U64_ALL;
    vd_chase_on = 0;
    // a boundary of this epoch met on an earlier walk back
    let a = vd_auth_find(epoch + 1);
    if a != U64_ALL {
        ep_cpy(vd_cand, vd_auth + VD_OCAP * a, vd_auth_n[a]);
        ep_cpy(vd_cand_dig, vd_auth_dig + 32 * a, 32);
        vd_cand_n[0] = vd_auth_n[a];
        vd_cand_next = 1;
        vd_cand_auth = 0;
        vd_auth_n[a] = 0;
    }
    // the voter's journal of this epoch
    if vd_jpath != 0 {
        if jr_fd != 0 {
            sys_close(jr_fd);
            jr_fd = 0;
        }
        let jp = vd_jpath;
        if epoch > 0 {
            jp = ep_path(vd_jpath, bufaddr(vd_t_e), epoch);
        }
        vd_jcur = jp;
        let jn = vd_read_opt(jp, sx_jbuf, SX_JCAP);
        if jn != U64_ALL && jn >= SX_JREC {
            sx_jlen[0] = jn - jn % SX_JREC;
            sx_restore(now);
            vd_restored = 1;
        }
        // O_WRONLY|O_CREAT|O_APPEND
        let fd = syscall6(SYS_OPEN, jp, 1089, 420, 0, 0, 0);
        if sk_bad(fd) {
            vd_die(9);
        }
        jr_fd = fd;
    }
    // the DKG journal: dealings of this round
    if vd_dpath != 0 {
        if dk_jfd != 0 {
            sys_close(dk_jfd);
            dk_jfd = 0;
        }
        let fl = 577;
        if restoring == 1 {
            let dn = vd_read_opt(vd_dpath, vd_dbuf, VD_DCAP);
            if dn != U64_ALL {
                dk_replay(vd_dbuf, dn);
            }
            fl = 1089;
        }
        let fd = syscall6(SYS_OPEN, vd_dpath, fl, 384, 0, 0, 0);
        if sk_bad(fd) {
            vd_die(10);
        }
        dk_jfd = fd;
    }
    if restoring == 0 && vd_hasshare == 1 {
        sx_passive[0] = 0;
        vd_active_from = 1;
    }
    // deal in this epoch's round with our share (players ack; the log
    // reaches no block: only a proposer includes its own)
    vd_dealt = 0;
    vd_dlogn = 0;
    vd_deal_last = 0;
    // the dealing (t G2 commitments, n evaluations) starts at once: a view
    // we lead early in the epoch waits for our log (val_glue vg_log_hold)
    dk_d_on = 0;
    vd_deal_due = 0;
    if vd_hasshare == 1 {
        vd_deal_due = now + VD_DEAL_DELAY;
    }
    vd_ep_fin = vd_fin;
    vd_ep_mine = vd_fin_mine;
    vd_ep_sent[0] = vd_sent[0];
    vd_ep_sent[1] = vd_sent[1];
    vd_ep_sent[2] = vd_sent[2];
    dk_n_deal = 0;
    dk_n_ack = 0;
    dk_n_bad = 0;
    dk_n_logs = 0;
    dk_n_logbad = 0;
    dk_n_logack = 0;
    dk_n_rev = 0;
    dk_n_used_rev = 0;
    vd_put_epoch_line();
    return 0;
}

// The boundary block (candidate c) is final: finish the DKG round with its
// outcome, persist the new epoch and enter it.
var vd_m_trans: [u8; 32] = "sx_validator: transition ms ";
fn vd_transition(now: u64, c: u64) -> u64 {
    let t0 = sk_now_ms();
    let n = vd_cand_n[c];
    ep_cpy(vd_nxt, vd_cand + VD_OCAP * c, n);
    vd_nxtn = n;
    ep_cpy(vd_nxt_dig, vd_cand_dig + 32 * c, 32);
    if ep_outcome(vd_nxt, vd_nxtn) != 1 {
        vd_die(31);
    }
    let ok = 0;
    // A failed round carries the Output forward (Tempo keeps the shares):
    // the next epoch's Output is byte for byte ours.
    let carried = 0;
    let no = ep_o_out;
    let non = ep_o_outn;
    if ep_outcome(vd_cur, vd_curn) == 1 && ep_o_outn == non && ep_eq(ep_o_out, no, non) == 1 {
        carried = 1;
    }
    ep_outcome(vd_nxt, vd_nxtn);
    if carried == 1 {
        if vd_hasshare == 1 {
            ok = 1;
            ep_cpy(dk_share, vd_share, 32);
        }
        dk_why = DK_W_ROUND;
    } else {
        ok = dk_finish(ep_o_coef, ep_o_t, ep_o_dealers, ep_o_ndealers, ep_o_players, ep_o_nplayers);
    }
    vd_put_epoch_end();
    let sh = 0;
    if ok == 1 {
        sh = vd_share;
        ep_cpy(sh, dk_share, 32);
    } else {
        na_eputs(bufaddr(vd_m_why));
        na_enum(dk_why);
        na_eput(10);
        na_eflush();
    }
    if vd_epath != 0 {
        if ep_save(vd_epath, vd_epoch + 1, vd_nxt_dig, sh, vd_nxt, vd_nxtn) == 0 {
            vd_die(32);
        }
    }
    ep_cpy(vd_cur, vd_nxt, n);
    vd_curn = n;
    vd_epochs = vd_epochs + 1;
    let t1 = sk_now_ms();
    vd_enter(vd_epoch + 1, vd_nxt_dig, sh, now, 0);
    // the round's finish and the epoch's entry (dealing included): the
    // loop does nothing else meanwhile
    na_eputs(bufaddr(vd_m_trans));
    na_enum(t1 - t0);
    na_eput(32);
    na_enum(sk_now_ms() - t1);
    na_eput(10);
    na_eflush();
    return 1;
}

// Our dealing to every player that has not acked it, each second until
// our signed log (checked as a log) is built. Tempo's dealer builds it at
// the epoch's midpoint (the first finalized block of the Midpoint phase)
// whatever acks it has, but its verify takes a dealer's log in any block
// of the epoch but the boundary, checking only that the block's proposer
// is the dealer and the log's signature (application verify,
// verify_dealer_log: no phase, no ack count), and its players record logs
// from every finalized block of the epoch (record_finalized_header). So we
// build it once it carries our dealing (at most max_reveals = (n - 1) / 3
// players unacked; more makes it a TooManyReveals log, which no round can
// use) and either every player acked, or every player we are connected
// to acked (the others are down: their shares are revealed), or the acks
// stopped (none new for VD_LOG_QUIET ms of resending), or the midpoint
// passed. We deal as soon as we enter the epoch (VD_DEAL_DELAY), so the
// log is usually built within a few hundred ms, and a view we lead before
// then waits for it (val_glue's vg_log_hold). Finalizations arrive in
// bursts, so the midpoint can pass before the acks are in: we then keep
// dealing and build the log when they are, up to the boundary. An early log gives our
// dealing every view we lead before the boundary; it is the log the
// midpoint would build unless a player acks after it (its share is then
// revealed, as for one that never acks, and the log still counts).
const VD_DEAL_DELAY = 0;
const VD_LOG_QUIET = 1200;
var vd_deal_due: u64;
var vd_dack_n: u64;
var vd_dack_at: u64;
// Players we are connected to (or are) that have not acked our dealing.
fn vd_live_unacked() -> u64 {
    let n = 0;
    let i = 0;
    while i < vd_npeer fuel 16 {
        let j = ep_set_find(dk_players, dk_np, vd_keys + 32 * i);
        if j != U64_ALL && dk_dacked[j] == 0 && (i == np_me || np_fd[i] != U64_ALL) {
            n = n + 1;
        }
        i = i + 1;
    }
    return n;
}

fn vd_deal_tick(now: u64) -> u64 {
    if vd_deal_due != 0 && now >= vd_deal_due {
        vd_deal_due = 0;
        if vd_hasshare == 1 {
            dk_deal_start(vd_share);
            vd_dack_n = dk_n_dacks;
            vd_dack_at = now;
        }
    }
    if dk_d_on == 0 || vd_dealt == 1 || ep_len == 0 {
        return 0;
    }
    if dk_n_dacks != vd_dack_n {
        vd_dack_n = dk_n_dacks;
        vd_dack_at = now;
    }
    let mid = 0;
    if vd_ep_h >= ep_first(vd_epoch) + ep_len / 2 && vd_ep_h != U64_ALL {
        mid = 1;
    }
    let build = 0;
    if dk_n_dacks >= dk_np {
        build = 1;
    } else if dk_np - dk_n_dacks <= (dk_np - 1) / 3 {
        if mid == 1 || (vd_deal_last != 0 && now >= vd_dack_at + VD_LOG_QUIET) || vd_live_unacked() == 0 {
            build = 1;
        }
    }
    if build == 1 {
        vd_dealt = 1;
        if vd_dlog == 0 {
            vd_dlog = arena_alloc(65536);
        }
        vd_dlogn = dk_deal_log(vd_dlog);
        let ln = vd_dlogn;
        let ok = dk_on_log(vd_dlog, ln);
        na_eputs(bufaddr(vd_m_deal));
        na_enum(vd_epoch);
        na_eputs(bufaddr(vd_m_dacks));
        na_enum(dk_n_dacks);
        na_eput(47);
        na_enum(dk_np);
        na_eputs(bufaddr(vd_m_dlog));
        na_enum(ln);
        na_eput(47);
        na_enum(ok);
        na_eputs(bufaddr(vd_m_dath));
        na_enum(vd_ep_h);
        na_eput(10);
        na_eflush();
        return 0;
    }
    if now < vd_deal_last + 1000 {
        return 0;
    }
    vd_deal_last = now;
    let i = 0;
    while i < vd_npeer fuel 16 {
        let j = ep_set_find(dk_players, dk_np, vd_keys + 32 * i);
        if j != U64_ALL && dk_dacked[j] == 0 {
            let k = dk_deal_msg(j);
            if k > 0 {
                np_send(i, 5, dk_epoch, dk_dmsg, k);
            }
        }
        i = i + 1;
    }
    return 0;
}

// Between handlers: has the voter finalized the boundary (or did a later
// epoch's certificate lead back to it)? A finalized digest whose block we
// do not hold is fetched: it may be the boundary.
fn vd_epoch_tick(now: u64) -> u64 {
    if ep_len == 0 {
        return 0;
    }
    let fd = sx_findig;
    let c = vd_cand_find(fd);
    if c == U64_ALL {
        c = vd_cand_auth;
    }
    // a boundary the node committed (finalized, or from the operator's
    // RPC at start): no walk back needed
    if c == U64_ALL && vd_bdx != 0 {
        let xn = node_boundary(vd_epoch, vd_bdd, vd_bdx, VD_OCAP);
        if xn > 0 {
            vd_cand_add(vd_bdd, vd_bdx, xn);
            c = vd_cand_find(vd_bdd);
            if c != U64_ALL {
                vd_bd_node = vd_bd_node + 1;
            }
        }
    }
    if c != U64_ALL {
        vd_transition(now, c);
        return 1;
    }
    if ep_eq(fd, vd_lastfd, 32) == 0 {
        ep_cpy(vd_lastfd, fd, 32);
        let e = sb_find(fd);
        if e == U64_ALL {
            rv_want(fd, now + VD_FETCH_CERT);
        } else if sb_num[e] != U64_ALL {
            vd_ep_h = sb_num[e];
        }
    }
    return 0;
}

// Not a player of this epoch (an observer, or a next player a reshare
// adds): tempo's peers dial only players, so dial every peer we hold no
// connection to, at its address in the validator config.
// 1 when the 32-byte key a sorts before b
fn vd_klt(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < 32 fuel 32 {
        let x = load8(a + i);
        let y = load8(b + i);
        if x != y {
            return x < y;
        }
        i = i + 1;
    }
    return 0;
}

// Every VD_ACT_MS the active validators of the committed state join the
// peer set (vd_track), as tempo's peer manager accepts them as secondary
// peers: a validator just added is reached and fed before the boundary
// that names it a next player (accepted only from there, it had to catch
// up a whole epoch over the resolver and missed its round).
const VD_ACT_MS = 5000;
var vd_act: u64;
var vd_act_last: u64;
fn vd_dial_tick(now: u64) -> u64 {
    if now < vd_dial_last + VD_DIAL_TICK {
        return 0;
    }
    vd_dial_last = now;
    if now >= vd_act_last + VD_ACT_MS {
        vd_act_last = now;
        if vd_act == 0 {
            vd_act = arena_alloc(16 + 32 * EP_MAXSET);
        }
        let na = node_active(vd_act);
        if na > 0 {
            vd_track(vd_act, na);
        }
    }
    let i = 0;
    while i < vd_npeer fuel 16 {
        let k = vd_keys + 32 * i;
        if i != np_me && np_fd[i] == U64_ALL && now >= vd_dial_at[i] && (vd_me == U64_ALL || vd_klt(vd_mypk, k) == 1) {
            let a = node_peer_addr(k);
            if a != U64_ALL {
                if np_dial(i, a >> 16, a & 65535) == 1 {
                    vd_dial_bo[i] = 0;
                    vd_dial_at[i] = now + VD_DIAL_MS;
                    na_eputs(bufaddr(vd_m_dial));
                    na_enum(i);
                    na_eput(10);
                    na_eflush();
                } else {
                    let bo = vd_dial_bo[i] * 2;
                    if bo < VD_DIAL_MS {
                        bo = VD_DIAL_MS;
                    }
                    if bo > VD_DIAL_MAX {
                        bo = VD_DIAL_MAX;
                    }
                    // no player: nobody dials us, so keep trying every
                    // VD_DIAL_MS (peers still loading at start-up backed a
                    // validator a reshare adds off for 35 s, past its round)
                    if vd_me == U64_ALL {
                        bo = VD_DIAL_MS;
                    }
                    vd_dial_bo[i] = bo;
                    vd_dial_at[i] = now + bo;
                }
                now = sk_now_ms();
            }
        }
        i = i + 1;
    }
    return 0;
}

// A removed validator (vd_gone) with no connected peer, or no
// finalization or catch-up block fed, for vd_alone_ms: the node writes
// its committed state to JOURNAL.snap (node_stop), then exits 3, so the
// launcher (scripts/node-devnet/tl-validator-full.sh) follows the chain
// from an RPC, resuming from that snapshot, rather than stalling here.
fn vd_alone_tick(now: u64) -> u64 {
    if vd_gone == 0 {
        return 0;
    }
    let p = vd_fin + vd_sync_ok;
    if np_connected() > 0 && p != vd_alone_p {
        vd_alone_t = now;
        vd_alone_p = p;
        return 0;
    }
    if now < vd_alone_t + vd_alone_ms {
        return 0;
    }
    na_eputs(bufaddr(vd_m_alone));
    na_enum(vd_alone_ms);
    na_eputs(bufaddr(vd_m_alone2));
    na_eput(10);
    na_eflush();
    vd_stats();
    node_stop(vd_spath);
    flush();
    exit(3);
    return 0;
}

fn vd_stats() -> u64 {
    na_eputs(bufaddr(vd_m_stat));
    na_eputs(bufaddr(vd_m_conn));
    na_enum(np_connected());
    na_eputs(bufaddr(vd_m_view));
    na_enum(sx_view[0]);
    na_eputs(bufaddr(vd_m_fin));
    na_enum(vd_fin);
    na_eput(47);
    na_enum(vd_fin_mine);
    na_eputs(bufaddr(vd_m_out));
    na_enum(vd_sent[0]);
    na_eput(47);
    na_enum(vd_sent[1]);
    na_eput(47);
    na_enum(vd_sent[2]);
    na_eputs(bufaddr(vd_m_in));
    na_enum(vd_vin);
    na_eputs(bufaddr(vd_m_bls));
    na_enum(vd_bls_ok);
    na_eput(47);
    na_enum(vd_bls_bad);
    na_eput(47);
    na_enum(vd_bls_batn);
    na_eputs(bufaddr(vd_m_cert));
    na_enum(vd_cert_ok);
    na_eput(47);
    na_enum(vd_cert_bad);
    na_eputs(bufaddr(vd_m_blk));
    na_enum(vd_blocks);
    na_eputs(bufaddr(vd_m_ver));
    na_enum(vd_ver_ok);
    na_eput(47);
    na_enum(vd_ver_no);
    na_eputs(bufaddr(vd_m_seed));
    na_enum(vd_seeds);
    na_eputs(bufaddr(vd_m_mk));
    na_enum(cct_made[0]);
    na_eput(47);
    na_enum(cct_made[1]);
    na_eput(47);
    na_enum(cct_made[2]);
    na_eput(47);
    na_enum(cct_fwd[0] + cct_fwd[1] + cct_fwd[2]);
    na_eput(47);
    na_enum(cct_vbad);
    na_eputs(bufaddr(vd_m_ch));
    na_enum(vd_ch3);
    na_eput(47);
    na_enum(vd_ch4);
    na_eput(47);
    na_enum(vd_choth);
    na_eputs(bufaddr(vd_m_fetch));
    na_enum(rv_reqs);
    na_eput(47);
    na_enum(rv_resps);
    na_eput(47);
    na_enum(rv_errs);
    na_eput(47);
    na_enum(rv_tmos);
    na_eput(47);
    na_enum(rv_bad);
    na_eput(47);
    na_enum(rv_got);
    na_eput(47);
    na_enum(rv_late);
    na_eput(47);
    na_enum(vd_wantv);
    na_eputs(bufaddr(vd_m_serve));
    na_enum(rv_inreq);
    na_eput(47);
    na_enum(rv_served);
    na_eput(47);
    na_enum(rv_serr);
    na_eputs(bufaddr(vd_m_sr));
    na_enum(sq_reqs);
    na_eput(47);
    na_enum(sq_resps);
    na_eput(47);
    na_enum(sq_errs);
    na_eput(47);
    na_enum(sq_tmos);
    na_eput(47);
    na_enum(sq_bad);
    na_eput(47);
    na_enum(sq_got);
    na_eput(47);
    na_enum(sq_unres);
    na_eput(47);
    na_enum(vd_sr_fed);
    na_eput(47);
    na_enum(vd_sr_want);
    na_eputs(bufaddr(vd_m_srs));
    na_enum(sq_inreq);
    na_eput(47);
    na_enum(sq_served);
    na_eput(47);
    na_enum(sq_serr);
    if vd_drop1 != 0 {
        na_eputs(bufaddr(vd_m_d1));
        na_enum(vd_drop1n);
    }
    rv_stats();
    na_eputs(bufaddr(vd_m_epn));
    na_enum(vd_epoch);
    na_eput(47);
    na_enum(vd_ep_h);
    na_eput(47);
    na_enum(vd_hasshare);
    na_eputs(bufaddr(vd_m_busy));
    na_enum(vd_busy_max);
    vd_busy_max = 0;
    na_eputs(bufaddr(vd_m_dkg));
    na_enum(vd_ch5);
    na_eput(47);
    na_enum(dk_n_deal);
    na_eput(47);
    na_enum(dk_n_ack);
    na_eput(47);
    na_enum(dk_n_logs);
    na_eput(47);
    na_enum(dk_n_logack);
    na_eput(10);
    na_eflush();
    return 0;
}

fn main() -> u64 {
    if argc() < 5 {
        na_eputs(bufaddr(vd_m_use));
        na_eput(10);
        na_eflush();
        return 2;
    }
    let port = na_num(1);
    let sk = arena_alloc(32);
    na_hex(2, sk);
    vd_sk = sk;
    let sharep = sys_argv(3);
    let genp = sys_argv(4);
    let secs = 60;
    if argc() > 5 {
        secs = na_num(5);
    }
    let jpath = 0;
    if argc() > 6 {
        jpath = sys_argv(6);
    }
    let tmo = 2000;
    if argc() > 7 {
        tmo = na_num(7);
    }
    vd_tmo = tmo;
    if argc() > 8 {
        vd_verbose = na_num(8);
    }
    if argc() > 9 {
        vd_drop3 = na_num(9);
    }
    vd_fetch = 300;
    if argc() > 10 {
        vd_fetch = na_num(10);
    }
    vd_drop1k = 5;
    if argc() > 11 {
        vd_drop1 = na_num(11);
    }
    if argc() > 12 {
        vd_drop1k = na_num(12);
    }
    vd_alone_ms = 20000;
    if argc() > 13 {
        vd_alone_ms = na_num(13);
    }
    // genesis: epoch 0's outcome (polynomial and players) and the epoch length
    vd_cur = arena_alloc(VD_OCAP);
    vd_nxt = arena_alloc(VD_OCAP);
    vd_cand = arena_alloc(VD_NC * VD_OCAP);
    vd_cand_dig = arena_alloc(VD_NC * 32);
    vd_auth = arena_alloc(VD_NA * VD_OCAP);
    vd_auth_dig = arena_alloc(VD_NA * 32);
    vd_nxt_dig = arena_alloc(32);
    vd_bound = arena_alloc(32);
    vd_lastfd = arena_alloc(32);
    vd_chase = arena_alloc(32);
    vd_bdd = arena_alloc(32);
    vd_bdx = arena_alloc(VD_OCAP);
    vd_mk = arena_alloc(96);
    vd_share = arena_alloc(32);
    vd_spk = arena_alloc(96 * 16);
    let g = arena_alloc(16777216);
    let gn = sys_read_file(genp, g, 16777216);
    let k = vd_find(g, gn, 0, bufaddr(vd_extra));
    if k == U64_ALL {
        vd_die(2);
    }
    k = vd_find(g, gn, k, bufaddr(vd_0x));
    let x = g + k + 2;
    let xl = 0;
    while x + xl < g + gn && load8(x + xl) != 34 fuel 1048576 {
        xl = xl + 1;
    }
    if xl / 2 > VD_OCAP {
        vd_die(3);
    }
    vd_curn = vd_unhex(x, xl, vd_cur);
    if ep_outcome(vd_cur, vd_curn) != 1 || ep_o_epoch != 0 || ep_o_nplayers > NP_MAX {
        vd_die(3);
    }
    // vd_die above does not return; the check lets the prover see the bound
    let np0 = ep_o_nplayers;
    if np0 <= NP_MAX {
        vd_npeer = np0;
    }
    // room for players a later reshare adds (vd_track)
    vd_keys = arena_alloc(32 * NP_MAX);
    ep_cpy(vd_keys, ep_o_players + 1, 32 * vd_npeer);
    let el = vd_find(g, gn, 0, bufaddr(vd_epochlen));
    if el != U64_ALL {
        let p = g + el + 11;
        while load8(p) == 34 || load8(p) == 58 || load8(p) == 32 fuel 16 {
            p = p + 1;
        }
        let v = 0;
        while load8(p) >= 48 && load8(p) <= 57 fuel 20 {
            v = v * 10 + load8(p) - 48;
            p = p + 1;
        }
        ep_len = v;
    }
    // our key and index among the genesis players (the peer set)
    let c0 = arena_alloc(NS_BYTES);
    nc_init(c0, 0, 0, sk);
    vd_mypk = arena_alloc(32);
    ep_cpy(vd_mypk, c0 + NS_PK, 32);
    let gme = U64_ALL;
    let i = 0;
    while i < vd_npeer fuel 16 {
        if ns_eq(vd_keys + 32 * i, vd_mypk, 32) == 1 {
            gme = i;
        }
        i = i + 1;
    }
    // share: "-" or a missing file is none (a validator that joins
    // through a reshare follows as an observer until a round deals it one);
    // a share needs our key among the genesis players
    let hs = 1;
    if load8(sharep) == 45 && load8(sharep + 1) == 0 {
        hs = 0;
    }
    let sh = arena_alloc(256);
    let raw = arena_alloc(40);
    if hs == 1 {
        let shn = sys_read_file(sharep, sh, 255);
        if shn == U64_ALL {
            hs = 0;
        } else {
            if gme == U64_ALL {
                vd_die(4);
            }
            if shn < 68 {
                vd_die(5);
            }
            vd_unhex(sh + 2, 66, raw);
            if load8(raw) != gme {
                vd_die(6);
            }
        }
    }
    vd_in_x = arena_alloc(VD_OCAP);
    vd_in_dig = arena_alloc(32);
    let nsb = bufaddr(vd_ns);
    cwv_init(nsb, 5);
    na_eputs(bufaddr(vd_m_me));
    na_enum(gme);
    na_eputs(bufaddr(vd_m_of));
    na_enum(vd_npeer);
    na_eputs(bufaddr(vd_m_eps2));
    na_enum(ep_len);
    na_eput(10);
    na_eflush();
    // stream namespace: union_unique("TEMPO", "_P2P") || "_STREAM"
    let ns = bufaddr(vd_nsp);
    store8(ns, 5);
    i = 0;
    while i < 5 fuel 5 {
        store8(ns + 1 + i, vd_ns[i]);
        i = i + 1;
    }
    let suf = arena_alloc(16);
    store8(suf, 95);
    store8(suf + 1, 80);
    store8(suf + 2, 50);
    store8(suf + 3, 80);
    store8(suf + 4, 95);
    store8(suf + 5, 83);
    store8(suf + 6, 84);
    store8(suf + 7, 82);
    store8(suf + 8, 69);
    store8(suf + 9, 65);
    store8(suf + 10, 77);
    i = 0;
    while i < 11 fuel 11 {
        store8(ns + 6 + i, load8(suf + i));
        i = i + 1;
    }
    np_init(sk, ns, 17, vd_keys, vd_npeer, gme);
    if np_listen(port) == 0 {
        vd_die(8);
    }
    // blocks and votes
    sb_dig = arena_alloc(32 * VD_NB);
    sb_parent = arena_alloc(32 * VD_NB);
    sb_prop = arena_alloc(32 * VD_NB);
    vq_buf = arena_alloc(VD_VREC * VD_VQ);
    ps_buf = arena_alloc(PS_W * 16 * 48);
    pq_buf = arena_alloc(PQ_N * 48);
    fr_init();
    keccak_init();
    rv_init(sk_now_ms());
    sq_init();
    rv_trace = vd_verbose;
    if jpath != 0 {
        rv_open(jpath);
    }
    dk_init(sk, vd_mypk);
    // the epoch to start in: the state file's, else epoch 0 from genesis
    let gen = arena_alloc(32);
    if jpath != 0 {
        vd_jpath = jpath;
        vd_epath = ep_path(jpath, bufaddr(vd_t_ep), 0);
        // "JOURNAL.epoch0" -> "JOURNAL.epoch", "JOURNAL.dkg"
        store8(vd_epath + ep_strlen(vd_epath) - 1, 0);
        vd_dpath = ep_path(jpath, bufaddr(vd_t_dkg), 0);
        store8(vd_dpath + ep_strlen(vd_dpath) - 1, 0);
        vd_spath = ep_path(jpath, bufaddr(vd_t_snap), 0);
        store8(vd_spath + ep_strlen(vd_spath) - 1, 0);
        vd_dbuf = arena_alloc(VD_DCAP);
        // the node keeps the dealer logs from the epoch we resume in
        if ep_load(vd_epath) == 1 {
            node_floor(ep_s_epoch);
        }
    }
    node_start(gen);
    let now = sk_now_ms();
    if vd_epath != 0 && ep_load(vd_epath) == 1 && ep_s_epoch > 0 && ep_s_outn <= VD_OCAP {
        ep_cpy(vd_cur, ep_s_out, ep_s_outn);
        vd_curn = ep_s_outn;
        let ss = 0;
        if ep_s_hasshare == 1 {
            ss = vd_share;
            ep_cpy(ss, ep_s_share, 32);
        }
        let b = arena_alloc(32);
        ep_cpy(b, ep_s_bound, 32);
        vd_enter(ep_s_epoch, b, ss, now, 1);
    } else if hs == 1 {
        vd_enter(0, gen, raw + 1, now, 1);
        if vd_hasshare == 0 {
            vd_die(7);
        }
    } else {
        // no share: from the node input's last boundary (its blocks are
        // final), else from genesis
        if vd_in_n != 0 && vd_in_n <= VD_OCAP && ep_outcome(vd_in_x, vd_in_n) == 1 && ep_o_epoch == vd_in_ep && ep_o_nplayers <= 16 {
            ep_cpy(vd_cur, vd_in_x, vd_in_n);
            vd_curn = vd_in_n;
            vd_enter(vd_in_ep, vd_in_dig, 0, now, 1);
        } else {
            vd_enter(0, gen, 0, now, 1);
        }
        na_eputs(bufaddr(vd_m_join));
        na_enum(vd_epoch);
        na_eput(10);
        na_eflush();
    }
    let start = now;
    let last_stat = now;
    let last_tick = now;
    let wait = 20;
    let burst = 0;
    let ihot = 0;
    vd_wd_start();
    let t_turn = now;
    while now < start + secs * 1000 fuel 4294967296 {
        vd_wd_turn(t_turn);
        let got = np_poll(wait);
        now = sk_now_ms();
        let t_poll = now;
        vd_stage(VS_TURN);
        // Consensus first: transaction intake (the queue of peers'
        // transactions and the RPC's requests, node/val_glue.tl
        // node_intake, about 2 ms a call) runs only when no message was
        // waiting, or after VD_BURST messages in a row, so a vote, block
        // or certificate waits behind at most one intake slice, never
        // behind the flood. Channel 6 below only queues.
        if got == 0 || burst >= VD_BURST {
            burst = 0;
            vd_stage(VS_INTAKE);
            ihot = node_intake(now);
            now = sk_now_ms();
        } else {
            burst = burst + 1;
        }
        // a busy node (its intake, its RPC) waits less
        vd_stage(VS_IDLE);
        let hot = node_idle(now);
        if ihot > hot {
            hot = ihot;
        }
        wait = 20;
        if hot == 2 {
            wait = 0;
        } else if hot == 1 {
            wait = 1;
        }
        if got == 1 {
            if np_ch == 0 {
                vd_stage(VS_VOTE);
                vd_on_vote(now);
            } else if np_ch == 1 {
                vd_stage(VS_CERT);
                vd_on_cert(now);
            } else if np_ch == 2 {
                vd_stage(VS_CH2);
                vd_ch2 = vd_ch2 + 1;
                if sq_decode(np_msg, np_len) == 1 {
                    if sq_kind == 0 {
                        let sk2 = sq_answer(np_epoch, np_msg);
                        np_send(np_from, 2, np_epoch, sq_tx, sk2);
                    } else if np_epoch == vd_epoch && sq_on_resp(np_from, now) == 3 {
                        vd_on_srcert(now, np_msg + sq_off, sq_len);
                    }
                }
            } else if np_ch == 3 {
                vd_stage(VS_BLOCK);
                vd_ch3 = vd_ch3 + 1;
                if vd_drop3 == 0 {
                    vd_on_block(now, np_msg, np_len);
                }
            } else if np_ch == 4 {
                vd_stage(VS_CH4);
                vd_ch4 = vd_ch4 + 1;
                let rr = rv_on_msg(np_from, np_msg, np_len, now);
                if rr == 2 {
                    vd_on_block(now, np_msg + rv_off, rv_len);
                } else if rr == 3 {
                    vd_on_notar(now, np_msg);
                } else if rr == 4 {
                    vd_on_bf(now, np_msg);
                }
            } else if np_ch == 5 {
                vd_stage(VS_DKG);
                vd_ch5 = vd_ch5 + 1;
                if vd_verbose >= 2 {
                    put('K');
                    put(' ');
                    put_num(np_epoch);
                    put(' ');
                    vd_puthex(vd_keys + 32 * np_from, 32);
                    put(' ');
                    vd_puthex(np_msg, np_len);
                    put(10);
                    flush();
                }
                if np_epoch == dk_epoch {
                    let rk = dk_on_msg(vd_keys + 32 * np_from, np_msg, np_len);
                    if rk > 0 {
                        np_send(np_from, 5, dk_epoch, dk_reply, rk);
                    }
                }
            } else if np_ch == 6 {
                vd_stage(VS_GOSSIP);
                node_tx_in(np_msg, np_len);
            } else {
                vd_choth = vd_choth + 1;
            }
            vd_stage(VS_FLUSH);
            vd_flush();
            vd_seed_drain(now);
            // BLS checks also run under steady traffic (one per four
            // messages), or a member flooding votes would starve them and
            // its bad partials would block certificate assembly unchecked
            vd_nmsg = vd_nmsg + 1;
            if (vd_nmsg & 3) == 0 {
                vd_stage(VS_VQ);
                vq_check();
            }
        } else {
            vd_stage(VS_VQ);
            vq_check();
        }
        vd_stage(VS_CCT);
        if cct_drain(now) > 0 {
            vd_flush();
        }
        vd_stage(VS_EPOCH);
        if vd_epoch_tick(now) == 1 {
            vd_flush();
        }
        vd_stage(VS_DEAL);
        vd_deal_tick(now);
        vd_stage(VS_DIAL);
        vd_dial_tick(now);
        vd_stage(VS_ALONE);
        vd_alone_tick(now);
        // Start voting at the first finalization or verified certificate
        // (either gives the current view), or, after a restart that
        // restored the journal, once two timeouts passed without either:
        // the network may be stalled waiting for exactly this vote. Only
        // with a share for the epoch (else it follows as an observer).
        // Likewise in epoch 0 when no certificate came in two timeouts: a
        // devnet starting from genesis whose quorum needs tempolang
        // validators finalizes nothing until they vote.
        let gen0 = vd_epoch == 0 && vd_fin == 0 && sx_view[0] <= 1 && now >= start + 2 * tmo;
        if vd_hasshare == 1 && sx_passive[0] == 1 && vd_active_from == 0 && (vd_fin > vd_ep_fin || vd_cert_ok > 0 || gen0 || (vd_restored == 1 && now >= start + 2 * tmo)) {
            sx_passive[0] = 0;
            sx_deadline[0] = now + tmo;
            vd_active_from = sx_view[0];
            na_eputs(bufaddr(vd_m_act));
            na_enum(vd_active_from);
            na_eput(10);
            na_eflush();
        }
        vd_stage(VS_RVTICK);
        rv_tick(now);
        vd_stage(VS_SYNC);
        vd_sync(now);
        vd_stage(VS_SRTICK);
        vd_sr_tick(now);
        vd_stage(VS_LOCAL);
        // blocks wanted that the store holds, at most RV_LOCAL_TICK per
        // turn: each one fed can want its parent from the store again (a
        // walk back while catching up), so the queue refills as it drains;
        // the rest wait for the next turn
        let nl = 0;
        while nl < RV_LOCAL_TICK fuel RV_LOCAL_TICK {
            if rv_local() == 0 {
                break;
            }
            vd_on_block(now, rv_lblk, rv_llen);
            nl = nl + 1;
        }
        if now >= last_tick + 50 {
            last_tick = now;
            vd_stage(VS_TIMEOUT);
            sx_on_timeout(now);
            vd_flush();
            vd_seed_drain(now);
        }
        if jpath != 0 && sx_jlen[0] > SX_JCAP / 2 {
            vd_stage(VS_COMPACT);
            jr_compact(vd_jcur);
        }
        let t_end = sk_now_ms();
        let busy = t_end - t_poll;
        if busy > vd_busy_max {
            vd_busy_max = busy;
        }
        if t_end - t_turn >= VD_WD_MS {
            vd_wd_long(t_end - t_turn, t_turn);
        }
        t_turn = t_end;
        if now >= last_stat + 10000 {
            last_stat = now;
            vd_stage(VS_STATS);
            vd_stats();
        }
    }
    vd_stats();
    node_stop(vd_spath);
    flush();
    if vd_fin_mine == 0 {
        return 1;
    }
    return 0;
}
@legacy;
