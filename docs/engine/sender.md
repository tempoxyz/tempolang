# The sender: sealing and socket writes off the consensus thread (TL_NSEND)

W6, 2026-11-30. docs/ENGINE.md section 10 budgets the network at 0.2 µs/tx
on the consensus thread. TL_NETPROF on AWS (4 x c6id.8xlarge, ~28k tx/s,
scripts/netbench/netprof.py) puts the thread's network time at ~1.45 µs/tx:
seal ~0.24, open ~0.20 (after 88a9aedb's cipher), write(2) 0.13, read(2)
0.10, framing 0.08, gossip receive 0.09, plus channel 3 receive handling.
TL_NSEND=1 moves every send's seal and write(2) to a sender process: the
consensus thread frames each message once into a shared ring and goes on.
Off by default until the AWS A/B; with it off the send path is the same
code as before (net/peers.tl np_send_framed and its callers take one more
branch on a global that is 0).

## How tl runs concurrent work today

- **No CLONE_VM threads.** tl0c emits no atomics, fences or CAS, and the
  runtime's state is plain globals: the arena's bump pointer, the stdout
  and stderr buffers, every module's scratch (the cipher's JIT control
  block cp_jctl, stream.tl's ns_be, peers.tl's poll table). A thread
  sharing them would race on every helper the sender calls. store/r3.tl,
  r3_sys.tl and v3_rt.tl use fork(2), or clone(2) without CLONE_VM, with
  MAP_SHARED maps made before the fork, MADV_WIPEONFORK pages for
  handles a child must not inherit, and futex sleep and wake on shared
  words.
- **Forked processes over MAP_SHARED rings.** node/spv.tl's nd_fork (the
  mempool process), net/bstore.tl's block-store writer (fork, a bs_shm
  ring, futex), and xe (xe/xe_ring.tl: SPSC rings with roles and typed
  sessions, xe_sys.tl's JIT mfence, pinned processes). A process forked at
  start-up sees only the fds that existed then: the peer sockets are
  accepted and re-dialed later, so a forked sender would need SCM_RIGHTS
  for each, or would have to own dialing and the handshake.
- **clone(CLONE_FILES | SIGCHLD).** node/rpc_workers.tl's RPC workers and
  front workers: copy-on-write memory, one file table, so an fd the parent
  opens later is the same number in the child. tl0c proves such a clone
  (a constant flags word of CLONE_FILES, CLONE_PARENT and the exit signal:
  tl0c/safety.tl sf_sys_ok), so it needs no @trusted.
- **io_uring.** node/rpc_call.tl and the front workers' batched reads and
  sends (3c781b48). The kernel then does the write(2)s (0.13 µs/tx), but
  the cipher (0.24, the larger part) still runs on whoever submits, and
  each peer's sealed bytes still need a buffer and a completion path.

**Pick: one process cloned with CLONE_FILES | SIGCHLD, a MAP_SHARED ring.**
(a) The file table is shared, so every socket accepted or dialed later is
valid in the sender under the same number: no SCM_RIGHTS, and dialing and
handshakes stay where they are. (b) The sender owns each connection's send
direction: the handshake runs on the consensus thread as before, which
hands the established state (send key and 96-bit counter, in the
connection's NS_BYTES state) to the sender and never seals on that
connection again; the receive direction stays on the consensus thread.
(c) Memory is copy-on-write, so the sender has its own copy of every global
it touches (np_ob, np_c, the poll table, the cipher's scratch) and the only
shared state is the ring map, each word written by one side. (d) The ring
holds framed plaintext once per message, with the mask of the members it
goes to, so a broadcast costs the consensus thread one copy for all peers;
nq_build frames straight into the ring, which replaces np_build's two
copies (msg into npv_out, then into np_txbuf) with one. (e) Drop, redial
and shutdown are ring entries and a getppid check (below).

## Design (net/peers.tl, "the sender")

    consensus thread                       sender process
    np_send / np_bcast / ping              nq_run
      nq_build: frame into the ring  --->    nq_one: entry by entry, in order
      (np_take)  TAKE i gen fd state --->      FRAME: np_send_framed per member
      (np_drop)  DROP i gen fd       --->        (seal into np_ob[i]; queue full:
    np_poll: read, open (as before)              drop; NP_STUCK_MS: give up)
      nq_reap: drop members the      <---      TAKE: copy state, np_fd[i] = fd
      sender gave up (dead words)              DROP: close(fd)
                                             nq_wall / nq_wait: write(2) as
                                               sockets take it (poll POLLOUT)

- **Map** (np_qmap, NQ_SHB = 4 KiB of header words + a 64 MiB ring,
  MAP_NORESERVE): head (bytes published; producer), tail (bytes consumed;
  sender), the sender's sleep word, its counters, and one dead word per
  member (the generation of the connection it gave up). Each word has one
  writer. x86 keeps stores in order (TSO), so a publish is the entry's
  stores, then the head's.
- **Entries**: a 32-byte header (kind | member << 8 | members known << 16,
  length, mask or generation, fd) and the bytes, 32-byte aligned; a WRAP
  entry sends the reader to the ring's start when an entry does not fit
  before its end. FRAME (plaintext as np_build makes it, and the members'
  mask), TAKE (member, generation, fd and the connection's NS_BYTES state),
  DROP (member, generation, fd).
- **Order**: one ring, consumed in order, so each member's frames keep the
  order the consensus thread made them in, across every channel. A TAKE is
  queued right after the handshake (np_take), a DROP before (np_drop), so
  frames before a DROP go to the old connection and frames after a TAKE to
  the new one.
- **Hand-over**: TAKE carries the whole connection state; the sender copies
  it into its np_c[i] and seals with it from the counter the handshake
  left. The consensus thread keeps its copy for ns_open1 and never calls
  ns_seal on a handed-over connection (every send path checks np_nq first).
- **Sockets**: past its TAKE the sender owns writing; on a drop the
  consensus thread forgets the fd and queues DROP, and the sender closes it
  after every frame queued before. Until then the number stays taken, so no
  socket accepted or dialed meanwhile reuses it while the sender may still
  write to it.
- **Backpressure**: as before, but in the sender: each member's sealed
  records wait in its outbound buffer (NP_OCAP) and go out as its socket
  takes them; a frame that does not fit is a drop (np_qdrops), and a member
  without progress for NP_STUCK_MS is given up. A member the sender gives up
  (stuck, or a failed write) is named in its dead word and stops being
  written; np_poll drops it on the consensus thread (nq_reap), which queues
  the DROP. A frame the full ring refuses is a drop for each member it was
  for (np_qfull); NQ_RESV (1 MiB) of the ring is kept for TAKE and DROP.
- **Writes**: the sender seals a batch of entries (up to NQ_BATCH), then
  writes each member's queue once (nq_wall), so several small records go
  out in one write(2); a record of NQ_BIG (64 KiB) or more is written as
  soon as it is sealed.
- **Wake-ups**: NQ_SPIN_US (50 µs) past its last entry the sender sets its
  sleep word, looks once more, and sleeps in poll(2) on its eventfd and the
  sockets with queued bytes (POLLOUT); a publish that sees the sleep word
  writes the eventfd (kicks). A kick costs the consensus thread a write(2)
  and the sender's wake-up, so a burst pays for one. The reordering TSO
  allows (a load passing an earlier store) can lose a wake-up; poll's
  NQ_NAP (1 ms) timeout bounds it, and the sender counts it (lost).
- **Shutdown and failure**: the sender exits (exit_group) when its parent
  is gone (getppid at every wake-up, at least each NQ_NAP). The consensus
  thread checks the sender at each ping round (wait4 WNOHANG, every
  NP_PING): a sender gone turns TL_NSEND off and drops every member, whose
  send state went with it, so they reconnect with fresh state.
- **Start**: node/val_glue.tl node_start reads TL_NSEND after the cipher's
  generated code (cp_use_jit) and TL_NETPROF, so the sender inherits both,
  and before the mempool process forks; it prints "node: nsend 1".

## Counters

On every stat line with TL_NSEND: " nsend
drops/stuck/dead/full/sleeps/lost/kicks" (frames dropped by a full member
queue or the full ring, members dropped as stuck, members the sender gave
up, frames the full ring refused, the sender's sleeps, lost wake-ups, and
the wake-ups the consensus thread sent). With TL_NETPROF the netprof part adds
" nsend_us seal/wr/enq" and " nsend_n seal/wr/enq" (the sender's seal and
write buckets, its own copies of NP_PF_SEAL and NP_PF_WR, and the consensus
thread's NP_PF_ENQ: framing into the ring) and " nsend_sealed"; excl seal,
wr and frame on the consensus thread stay 0. scripts/netbench/netprof.py
prints them and counts enq with the thread's exclusive buckets.

## Budgets and ratchets

- @insns: no budget changed. np_send_framed's bound (validator build) went
  from 7,541,373,170 to 7,564,674,211 of its 8,032,446,184 (np_drop can now
  queue a DROP, whose room loop is NQ_TRIES trips); np_seal_at 7,103,461,432
  to 7,126,762,473 of 7,560,848,927; vg_gossip_send 134,620,776,112 to
  134,993,592,816 of 143,618,270,501; vgb_bp_flush likewise. ns_seal,
  ns_open, cp_seal, cp_open and bp_* are untouched. No @cost.
- @trusted: one new function (np_qmap, the shared map's mmap). Five getters
  in peers.tl leave @trusted (np_g_hc, np_g_hb, np_g_buf, np_g_out,
  np_txbuf): their globals are now span globals (each allocated once with a
  constant length), so the checker proves them. Net -4 functions.

## Tests

- src-tl/tests/net_nsend (drivers): three members dial a process over
  loopback and decrypt their own records: 3,000 messages sent inline, then
  np_nq_start hands their connections over mid-stream (TAKE with each
  state's current counter); nq_build frames as np_build does on every
  channel and epoch size; 20,000 messages
  interleaved over channels 0, 1, 2, 3, 5 and 6 (broadcast, to one, to all
  but one; 9 B to 300 KB; the ring wraps) all arrive, in order, at every
  member they were for; with the sender stopped (SIGSTOP) the full ring
  refuses frames, counted, and every frame it took arrives in order after;
  a member that stops reading gets drops (counted) while the others get
  everything, and stays connected; a member cut mid-stream is dropped and
  the others get everything; it redials with a fresh handshake and gets
  everything after, decrypted from its new state.
- tests/node/tlnet/bp.sh with TL_NSEND=1 (five validators, full state,
  block parts on): digests agree, every transfer included, every proposal
  verified, hits 40 and matches 40, mismatches 0.
- tests/node/tlnet/run.sh with TL_NSEND=1 (stops, restarts from the
  journal and from genesis, a reshare adding and removing a validator, so
  every kind of drop and redial): ok; tests/node/tlnet/verify_net.sh with
  TL_NSEND=1 (the disk3 validator): every proposal verified.
- The mixed devnet (Rust tempo and zempo peers) cannot run on a hosted
  Hand; scripts/mixnet/up.sh passes TL_NSEND through for a box or AWS run,
  and scripts/harness/tempo documents it (the environment reaches the
  validator).

## Measured (hosted Hand, indicative only)

A shared 4-CPU Hand running five validators: not a benchmark. The AWS A/B
(scripts/netbench/aws.sh, both phase orders) decides the default.

- tests/node/tlnet/bp.sh with TL_NETPROF=1, the same binary, one run each,
  sums over the five validators (~23.2 MB of messages out each run): the
  consensus thread's send time (frame + seal + wr off; enq on) 107.6 ms
  off, 13.3 ms on (-88%; 28.1 vs 3.5 us per record sealed). The senders
  spent 18.1 ms sealing and 86.4 ms writing. The thread's rd rose from 19.9
  to 38.6 ms for the same 7.7k recvfrom calls (2.6 to 5.0 us a call: five
  more processes on four CPUs, and the loopback writer now on another core),
  so the thread's net change here is -75 ms; the AWS run says whether rd
  moves there. 187 wake-ups per validator for ~1,000 enqueues (the sender
  sleeps between this test's sparse sends), lost wake-ups 0-1.
- src-tl/tests/net_nsend's timing line (the send calls only, 3,000 each,
  tl0 cipher without the generated code): inline 286-300 ms (95-100 us a
  call, sealing for up to three members), with the sender 16.8-21.8 ms
  (5.6-7.3 us a call, 208-272 wake-ups).

## What is left for 0.2 us/tx (the receive side)

On AWS's 1.45 us/tx the sender takes seal (~0.24) and write(2) (~0.13) off
the thread and turns framing (0.08, two copies) into enq (one copy into the
ring, plus a wake-up when the sender sleeps): about 1.0 us/tx is left, of
which network: open ~0.20, read(2) ~0.10, gossip receive ~0.09, enq, and
poll(2). The mirror of this design takes the next 0.3-0.4: a receiver
process (also CLONE_FILES) owning each connection's receive state (handed
over at the same TAKE) and the reads, writing opened messages into an SPSC
ring this thread polls (an eventfd in np_poll's set, as np_xfd is), and
sending channel 6 transaction batches straight to the mempool process's
ring so gossip never reaches this thread. What remains then is the ring
reads, enq and channel 3's receive handling (not network). If kicks show up
on AWS, the producer can defer channel 6 kicks to the next np_poll (the
sender's 1 ms backstop bounds the rest).
