# tests/intrin: a differential test per syscall contract

`src-tl/tl0c/intrinsics.tl` holds the contracts the checker takes on trust:
one `// intrinsic NAME: contract` line per builtin and one
`// syscall NR name (args): contract` line per syscall6 contract (the table
`sf_sys_ok` holds every call site to). These programs check each syscall
contract against the running kernel, and syscall6's own instruction
sequence against the x86-64 syscall ABI.

`sh tests/intrin/run.sh [TLC]` (TLC: `tlc build0`, default `$TL0C`, else
`seed/tlc`; `scripts/test.sh` passes the tlc it built from this tree, in the
core group) builds `lib.tl` with each program, runs them, and prints one
`PASS`, `FAIL` or `SKIP` line per syscall number of the registry and a
summary. It takes under a second and needs no root, network or io_uring.

## How a contract is checked

- **Inside the contract.** `gbuf(n)` maps whole pages plus one, makes the
  last `PROT_NONE`, and returns the `n` bytes that end where it starts. The
  syscall gets exactly the contract's bytes there; its result must not be
  `-EFAULT` (14): the kernel touched nothing past the contract. Most checks
  also require the exact result (a byte count, 0, an fd) and what the
  kernel wrote or read (the bytes a read returns, `st_mode` of `/`, a
  pollfd's `revents`, an epoll event's data).
- **Tight** (`tight` in the program's output). Where the kernel touches
  every byte of the contract (it copies a whole struct in or out), the
  same call with the buffer one byte later, so its last contract byte is
  the guard page's first, must be `-EFAULT`: the contract is no larger than
  the kernel needs. read, write, pread64, pwrite64, sendto, recvfrom and
  getrandom stop at a fault with a short count instead, so they are
  checked inside only.
- **No memory.** Entries whose contract is "no memory" run with scalar
  arguments and must not be `-EFAULT`; where it shows, the bytes of the
  program's pages stay as they were (madvise hints, mlock).
- **SKIP** when the kernel refuses a call before it reads the buffer
  (-ENOSYS, -EPERM, -EACCES, or -EINVAL for an madvise advice not built
  into the kernel): io_uring disabled by sysctl or seccomp, say. An entry
  with only skipped checks prints `SKIP`.
- **Coverage.** run.sh reads the NR and name of every item on the
  `// syscall` lines and fails an entry no check ran for, and a check whose
  NR is no entry. A new contract needs a check here and a row below.

What this shows and what it does not: each run checks the contract on
the kernel it runs on, for the argument values the program passes (the
paths of a kernel the call can reach with them). It does not prove the
kernel stays inside the contract for every argument or every kernel
version; the contracts stay trusted, and this is evidence that they
match the kernel CI runs on. The program's raw sites are `@trusted` on
purpose: a test of the contract cannot lean on it.

## syscall6's instruction sequence

`sys6.tl` makes one `syscall6` of seven distinct 64-bit constants. run.sh
requires that the built ELF holds, exactly once, `mov rax, K; push rax` for
the number and a1..a6 in order, then `pop r9; pop r8; pop r10; pop rdx;
pop rsi; pop rdi; pop rax; syscall` (`41 59 41 58 41 5a 5a 5e 5f 58 0f 05`,
`tl0c/gen.tl` kind 6): the number in rax and a1..a6 in rdi, rsi, rdx, r10,
r8, r9, the kernel's x86-64 order; and that the program gets -ENOSYS at
run time. `mem.tl` case 19 checks the same at run time with all six: a
file mapping at an offset (fd in r8, offset in r9, flags in r10) reads the
file's bytes there.

## The table

Each `// syscall` line of `src-tl/tl0c/intrinsics.tl`, its program and its
checks ("tight": one byte less faults).

| Registry entry | Program | Inside the contract | Tight |
|---|---|---|---|
| 0 read, 1 write, 17 pread64, 18 pwrite64 (fd, b, n): n bytes at b, or b = x + y, n = m - y | rw.tl | 1000 and 4096 bytes through a pipe and a memfd at an offset, and the rest of a 300-byte span from byte 100; the bytes arrive | no (short counts) |
| 2 open (path, flags, mode): 4096 bytes at path | path.tl | 4096 bytes of path without a NUL: -ENAMETOOLONG; `/` opens | 4095 bytes: -EFAULT |
| 82 rename, 87 unlink, 21 access, 80 chdir: 4096 bytes at each path | path.tl | each path of 4096 bytes without a NUL: -ENAMETOOLONG (nothing renamed or removed); access and chdir of `/` | 4095 bytes: -EFAULT (rename: each path) |
| 4 stat (path, st): 4096 bytes at path, 144 at st | path.tl | stat of `/` into 144 bytes (a directory's mode); a 4096-byte path: -ENAMETOOLONG | st 143: -EFAULT; path 4095: -EFAULT |
| 5 fstat (fd, st): 144 bytes at st | path.tl | 144 bytes, a directory's mode | 143: -EFAULT |
| 3 close, 8 lseek, 74 fsync, 75 fdatasync, 77 ftruncate, 285 fallocate, 221 fadvise64, 73 flock, 72 fcntl 1..4: no memory | fd.tl | each on a memfd, exact results; fcntl F_GETFD, F_SETFD, F_GETFL, F_SETFL | (no memory) |
| 7 poll (fds, k, ms): 8 bytes per pollfd, k <= 1024 | fd.tl | 2 pollfds in 16 bytes (revents written); 1024 in 8192 bytes | 15 bytes for 2, 8184 for 1024: -EFAULT |
| 9 mmap fresh (0, n, prot, flags, fd, off) | mem.tl | private, shared, NORESERVE, POPULATE, read-only, file-backed and HUGETLB: page-aligned, below 2^47, n bytes zero and (with PROT_WRITE) written and read; a failure (n = 0, n = 2^62, HUGETLB without huge pages) is at or above 2^64 - 4095 | (new pages) |
| 9 mmap over (a, n, prot, MAP_FIXED \| MAP_SHARED or MAP_PRIVATE, fd, off) | mem.tl | a page ending at a guard page replaced by a file's page; the guard page still faults. Page-multiple assumption: 100 bytes act on the whole page, 4097 on two (the guard page gets mapped), which is why a constant length must be a multiple | (assumption shown) |
| 28 madvise (a, n, advice) | mem.tl | the keeping hints (0-3, 11, 14-17, 19-23) on two pages keep every byte (-EINVAL: SKIP); DONTNEED zeroes its page, FREE, WIPEONFORK, REMOVE (shared memfd pages zeroed), the guard page kept; 1 byte of DONTNEED zeroes the page (the assumption) | (whole pages) |
| 202 futex (w, op, v, ts, 0, 0): 8 bytes at w; ts 0 or 16 | time.tl | WAIT (private, shared) on a word that differs: -EAGAIN; WAKE (private, shared); the word read is the 4 aligned bytes at w; a WAIT with a 16-byte timeout: -ETIMEDOUT | ts 15: -EFAULT; the word: the next aligned 4 bytes (the guard page) -EFAULT, as an unaligned word is -EINVAL; the contract's 8 bytes allow 4 more than the kernel reads |
| 24 sched_yield, 39 getpid, 110 getppid, 109 setpgid, 141 setpriority, 149 mlock, 150 munlock, 37 alarm: no memory | proc.tl, mem.tl | each with scalars; alarm(0) cancels; mlock and munlock keep the bytes; setpriority 10 last | (no memory) |
| 57 fork, 56 clone (CLONE_FILES, the exit signal): no memory | proc.tl | fork and clone(SIGCHLD), clone(SIGCHLD \| CLONE_FILES); children exit 5, 6 and 0 | (no memory) |
| 60 exit, 231 exit_group, 62 kill: no memory | proc.tl | the children's exit and exit_group statuses through wait4; kill(self, 0) | (no memory) |
| 61 wait4 (pid, st, opt, ru): 4 bytes at st, ru 0 | proc.tl | 4 bytes of status: 0x500, 0x600 | 3 bytes: -EFAULT (and the child is reaped all the same) |
| 157 prctl (PR_SET_PDEATHSIG, sig): no memory | proc.tl | prctl(1, 0) | (no memory) |
| 98 getrusage (who, ru): 144 bytes | proc.tl | self and children | 143: -EFAULT |
| 97 getrlimit, 160 setrlimit (res, rl): 16 bytes | proc.tl | RLIMIT_NOFILE read, and set to what was read | 15: -EFAULT (each) |
| 203 sched_setaffinity, 204 sched_getaffinity (pid, n, m): n bytes at m | proc.tl | n = 1024 (the kernel writes or reads its k-byte mask, k <= n), and n = k | k - 1: -EFAULT (each) |
| 237 mbind (a, n, mode, nm, maxnode, flags): maxnode <= 4096; 8 bytes per 64 nodes, or a zero nm | mem.tl | MPOL_DEFAULT with maxnode 64 (8 bytes), 4096 (512), 66 (16), and a zero nm; the pages keep their bytes; -ENOSYS or -EPERM: SKIP | maxnode 64 in 7 bytes, 66 in 15: -EFAULT (the kernel reads whole words of maxnode - 1 bits, so at 65, 129, ... the contract allows 8 bytes more than it reads) |
| 228 clock_gettime (clk, ts): 16 bytes | time.tl | CLOCK_MONOTONIC, written | 15: -EFAULT |
| 35 nanosleep (req, rem): 16 at req; rem 0 or 16 | time.tl | 1 us with a zero rem and with 16 bytes of rem | req 15: -EFAULT (rem is written only when interrupted: not tight-checked) |
| 293 pipe2 (fds, flags): 8 bytes; 53 socketpair (d, t, p, sv): 8 bytes at sv | fd.tl, sock.tl | both fds written and used | 7: -EFAULT (each) |
| 41 socket, 50 listen, 290 eventfd2, 291 epoll_create1, 33 dup2: no memory | sock.tl, fd.tl | AF_UNIX sockets, listen, an eventfd and an epoll fd used below, dup2 to fd 200 | (no memory) |
| 43 accept, 288 accept4 (fd, 0, 0, flags): no memory | sock.tl | each accepts a queued connection on an abstract Unix address | (no memory) |
| 51 getsockname, 52 getpeername (fd, a, lenp), 43 accept, 288 accept4 with an address: 4 bytes at lenp, 128 at a | sock.tl | the listener's, a connected socket's and the accepted peer's abstract Unix address into 128 bytes with *lenp 4096 (more than the buffer): the kernel writes the 16-byte address and sets *lenp to 16 | no (the kernel writes the address's length, not 128) |
| 42 connect, 49 bind (fd, a, n): n bytes at a; 54 setsockopt (fd, level, opt, v, n): n bytes at v | sock.tl | a 16-byte abstract sockaddr_un; SO_SNDBUF of 4 bytes | n - 1: -EFAULT (each) |
| 55 getsockopt (fd, SOL_SOCKET, SO_ERROR, v, lenp): 4 bytes at v and at lenp | sock.tl | SO_ERROR into 4 bytes, *lenp stays 4 | v 3: -EFAULT; lenp 3: -EFAULT |
| 44 sendto, 45 recvfrom (fd, b, n, flags, 0, 0): as write and read | sock.tl | 100 bytes and the rest of a span from byte 40, through a socketpair; the bytes arrive | no (short counts) |
| 233 epoll_ctl (ep, op, fd, ev): 12 bytes at ev, or 0; 232 epoll_wait (ep, ev, k, ms): 12 per event, k <= 1024 | fd.tl | ADD with 12 bytes, DEL with a zero ev; a ready eventfd's event (its data) into 12 bytes, k = 341 into 4092 and k = 1024 into 12288 | epoll_ctl 11: -EFAULT; epoll_wait 11 for one event: -EFAULT |
| 318 getrandom (b, n, flags): n bytes at b | rw.tl | 64 and 4096 bytes, and the last 96 of a page | no (short counts) |
| 425 io_uring_setup (entries, p): 120 bytes | uring.tl | 1 entry: an fd, sq_entries written back; refused (-ENOSYS, -EPERM, -EACCES, -ENOMEM): SKIP | 119: -EFAULT |

The `// intrinsic` lines for CPU instructions are checked by
`tests/intrin/cpu/run.sh`, which run.sh calls when it is present.
