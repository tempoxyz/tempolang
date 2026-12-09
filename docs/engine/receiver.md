# The receiver: reads and opens off the consensus thread (TL_NRECV)

The mirror of the sender (docs/engine/sender.md). TL_NETPROF on AWS put the
consensus thread's receive side at about 0.4 µs/tx: open ~0.20 (the
cipher), read(2) ~0.10, gossip receive ~0.09, plus poll. And the thread
reads a block only between its own steps: np_read takes a record's bytes
when np_poll runs, so a 3.4 MB block that needs ~2 ms on the wire waited
for the thread while it built, verified or finalized, and propagation
measured 22-48 ms.

TL_NRECV=1 clones receiver processes that read and open every member's
records as they arrive and write the opened messages into a ring each
(shared memory); np_poll hands those out. On by default since 2026-12-09
(TL_NRECV=0 turns it off), beside the senders only (TL_NSEND on, the
default with peers).
TL_NRECV_N=<n> sets the count (default: as many as senders, at most
NR_MAX = 4). The node logs `node: nrecv <n>` at start (0: none run).

## Design (net/peers.tl, "the receiver")

    consensus thread                         receiver r (of R): members i with i mod R == r
    np_take: TAKE (gen, fd, state)  --->       nr_ctl: copy the state, read fd from now on
    np_drop_rx: DROP gen, wait ack  --->       nr_ctl: never read fd again, ack
      then the sender closes fd                poll(2) its eventfd and members' sockets
    np_poll                                    nr_read: np_read's steps, the record
      nr_next: the next entry, in place <---     opened straight into its ring entry
      nr_release: give it back        --->     nq_cgone: a member given up (EOF, a bad
      nq_reap: drop the given up      <---       read or open), its dead word

- **Processes**: clone(2) CLONE_FILES | SIGCHLD, as the senders (one file
  table: a socket accepted or dialed later is the same number in every
  receiver; memory copy-on-write but for the shared map).
- **Hand-over**: np_take hands the connection to the senders (TAKE, a new
  generation np_gen) and then writes member i's control slot (fd, the
  NS_BYTES state with its receive key and counter, then the request word
  = the generation) and kicks the owner's eventfd. The owner copies the
  state and reads from the next poll. The consensus thread never opens on
  a handed-over connection again.
- **Drop**: np_take and nq_reap drop through np_drop_rx: it writes DROP
  (the generation with the top bit) to the slot, kicks the owner and waits
  for its ack (a yield, then 1 ms naps, ~1 s at most) before np_drop
  queues the senders' DROP, which closes the socket. So no socket number is
  reused while a receiver may still read it. np_drop itself is unchanged:
  its send paths (np_send_framed, np_flush) run only in the senders while
  receivers run, and its @insns budget (np_send_framed's) holds.
- **Given up**: a receiver gives a member up as a sender does (np_nq is 2
  in a receiver, so np_drop is nq_cgone: the connection's generation in
  its dead word), and np_poll's nq_reap drops it.
- **Entries**: a 64-byte header (kind | member << 8, plaintext bytes,
  channel, epoch, the message's offset and length in the plaintext, when
  its record began arriving and when it was opened, µs), then the
  plaintext, 64-byte aligned; a WRAP sends the reader to the ring's start.
  ns_open1 writes into the entry: the cipher's output is the one copy.
- **Lifetime**: np_poll returns one message at a time with np_msg pointing
  into its entry and gives the entry back at the next np_poll call: the
  lifetime np_buf gave a message before.
- **Backpressure**: a record that does not fit its ring stays whole in its
  member's receive buffer, its socket is left out of the receiver's poll
  (TCP holds the rest), and the receiver sets its full word; np_poll kicks
  it when it gives bytes back.
- **Wake-ups**: np_poll waits on one eventfd the receivers write after a
  publish while np_poll's sleep word is set. Both sides store, mfence(),
  then load (publish and sleep word; give-back and full word), so no
  wake-up is lost. np_poll returns up to NR_BURST ring messages in a row
  before it polls its own fds once (accept, handshakes, POLLOUT).
- **Failure**: np_ping_all checks the receivers (wait4 WNOHANG) each
  NP_PING; one gone, or a DROP never acked, kills and reaps the others
  (nr_fallback) and drops every member: their receive state went with the
  receivers, so they reconnect and this process reads again. A sender
  gone (nq_fallback) stops the receivers first (nr_stop), before it closes
  the sockets.
- **Map**: NR_OFF in the shared map (the old end of np_qmap's map): NP_MAX
  control slots of NR_CTL bytes, then per receiver NR_HB bytes of header
  words (head, tail, full, ready, np_poll's sleep word, counters) and its
  NR_RING (48 MiB) ring. NORESERVE: only a running receiver's ring is
  faulted in (by np_nr_start and by the receiver).
- **Counters** (np_nr_stat, the stat line's `nrecv_us rd/open`,
  `nrecv_n rd/open` and `nrecv msgs/pings/bad/full/sleeps/kicks/dead/faults`;
  scripts/netbench/netprof.py prints them): with TL_NETPROF the receivers
  time their read(2) and open as the thread did (NP_PF_RD, NP_PF_OPEN), so
  excl rd and open on the thread drop to 0.

## Not here

- Channel 6 batches still reach the consensus thread through the ring
  (node_tx_in queues them for the mempool process as before). Sending them
  from a receiver straight into the mempool process's ring (node/spv.tl
  spv_gin_put) needs that ring to take a second producer; it belongs with
  the intake work.
- A receiver reads a record at a time as np_read did (5 bytes, then the
  rest): reading whole socket buffers and splitting records in place would
  cut the read(2) count further.

## Tests

- src-tl/tests/net_nrecv (drivers), twice (one receiver, then two): order
  over wrapping rings, a full ring held by TCP, a member cut, a connection
  replaced while up (the ack before the close), redials, and a killed
  receiver (fallback, then read here). tests/net/nrecv.expected.
