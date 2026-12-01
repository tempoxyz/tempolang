// fs_target: a tiny C stand-in for a tl0 fuzz harness. It mirrors
// src-tl/tests/fuzz/fz_rt.tl as closely as C allows, so tl-fuzz can be tested
// end to end before instrumented tempolang targets exist:
//
//   - AFL++ forkserver protocol version 1 on fds 198 (ctl) / 199 (status):
//     0x41464c01, expect its complement, options MAPSIZE | SHDMEM (only
//     with __AFL_SHM_FUZZ_ID), map size 262144, 0x41464c01 again;
//   - coverage map attached from SysV shm __AFL_SHM_ID (any address here,
//     fz_rt uses a fixed one), 8-bit NeverZero hit counters;
//   - test cases from SysV shm __AFL_SHM_FUZZ_ID (u32 length + bytes),
//     else argv[1], else stdin;
//   - persistent mode with __AFL_PERSISTENT: up to 1000 cases per child,
//     SIGSTOP between them; the server waits with WUNTRACED;
//   - crashes: abort() (SIGABRT) on input starting "FUZZ!", compared byte
//     by byte with an edge per byte; "HANG" loops forever (a timeout).
//
// Build: gcc -O2 -o fs_target fs_target.c
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/shm.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#define MAP_SIZE 262144
#define MAX_IN 1048576
#define PLOOP 1000
#define FD_CTL 198
#define FD_ST 199
#define VERSION 0x41464c01u
#define OPT_MAPSIZE 1u
#define OPT_SHDMEM 2u

static uint8_t dummy_map[MAP_SIZE];
static uint8_t *cov = dummy_map;
static uint8_t *in_shm;
static uint8_t inbuf[MAX_IN];

#define COV(id)                                                                \
  do {                                                                         \
    uint8_t v_ = cov[(id)] + 1;                                                \
    cov[(id)] = v_ ? v_ : 1;                                                   \
  } while (0)

static void one(const uint8_t *p, size_t n) {
  COV(1);
  if (n >= 5) {
    COV(2);
    if (p[0] == 'F') {
      COV(3);
      if (p[1] == 'U') {
        COV(4);
        if (p[2] == 'Z') {
          COV(5);
          if (p[3] == 'Z') {
            COV(6);
            if (p[4] == '!') {
              COV(7);
              abort();
            }
          }
        }
      }
    }
  }
  if (n >= 4 && p[0] == 'H') {
    COV(10);
    if (p[1] == 'A') {
      COV(11);
      if (p[2] == 'N') {
        COV(12);
        if (p[3] == 'G') {
          COV(13);
          for (;;) {
          }
        }
      }
    }
  }
  // some length-dependent edges so the corpus has more than one entry
  if (n > 16) COV(20);
  if (n > 64) COV(21);
  if (n > 256) COV(22);
}

static int put32(int fd, uint32_t v) { return write(fd, &v, 4) == 4; }

static int get32(int fd, uint32_t *v) { return read(fd, v, 4) == 4; }

static long env_num(const char *k) {
  const char *s = getenv(k);
  if (!s || !*s) return -1;
  char *e;
  long v = strtol(s, &e, 10);
  return *e ? -1 : v;
}

// 1 in each child, 0 when no fuzzer is on fd 199; the server never returns.
static int forkserver(int pers) {
  if (!put32(FD_ST, VERSION)) return 0;
  uint32_t back;
  if (!get32(FD_CTL, &back) || back != (VERSION ^ 0xffffffffu)) _exit(1);
  uint32_t opts = OPT_MAPSIZE | (in_shm ? OPT_SHDMEM : 0);
  put32(FD_ST, opts);
  put32(FD_ST, MAP_SIZE);
  put32(FD_ST, VERSION);
  pid_t child = 0;
  int stopped = 0;
  for (;;) {
    uint32_t killed;
    if (!get32(FD_CTL, &killed)) _exit(0);
    if (stopped && killed) {
      // same as fz_rt: the fuzzer killed the stopped child, reap it
      int st;
      waitpid(child, &st, 0);
      stopped = 0;
    }
    if (stopped) {
      kill(child, SIGCONT);
      stopped = 0;
    } else {
      child = fork();
      if (child < 0) _exit(1);
      if (child == 0) {
        close(FD_CTL);
        close(FD_ST);
        return 1;
      }
    }
    put32(FD_ST, (uint32_t)child);
    int status;
    if (waitpid(child, &status, pers ? WUNTRACED : 0) < 0) _exit(1);
    if (WIFSTOPPED(status)) stopped = 1;
    put32(FD_ST, (uint32_t)status);
  }
}

static size_t input(const uint8_t **p, int argc, char **argv) {
  if (in_shm) {
    uint32_t n;
    memcpy(&n, in_shm, 4);
    if (n > MAX_IN) n = MAX_IN;
    memcpy(inbuf, in_shm + 4, n);
    *p = inbuf;
    return n;
  }
  int fd = 0;
  if (argc >= 2) {
    fd = open(argv[1], O_RDONLY);
    if (fd < 0) _exit(2);
  }
  size_t n = 0;
  for (;;) {
    ssize_t r = read(fd, inbuf + n, MAX_IN - n);
    if (r <= 0) break;
    n += (size_t)r;
    if (n == MAX_IN) break;
  }
  *p = inbuf;
  return n;
}

int main(int argc, char **argv) {
  long shm = env_num("__AFL_SHM_ID");
  if (shm >= 0) {
    void *a = shmat((int)shm, NULL, 0);
    if (a == (void *)-1) _exit(1);
    cov = a;
  }
  long ins = env_num("__AFL_SHM_FUZZ_ID");
  if (ins >= 0) {
    void *b = shmat((int)ins, NULL, SHM_RDONLY);
    if (b == (void *)-1) _exit(1);
    in_shm = b;
  }
  int pers = getenv("__AFL_PERSISTENT") != NULL;
  int child = forkserver(pers);
  const uint8_t *p;
  if (child && pers) {
    for (int k = 0; k < PLOOP; k++) {
      size_t n = input(&p, argc, argv);
      one(p, n);
      if (k + 1 < PLOOP) raise(SIGSTOP);
    }
    return 0;
  }
  size_t n = input(&p, argc, argv);
  one(p, n);
  return 0;
}
