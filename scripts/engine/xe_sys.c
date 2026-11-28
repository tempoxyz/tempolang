// xe_sys.c: the C floor of the X-M0 systems microbenchmarks (the same
// algorithms, data and arguments as src-tl/xe/drivers/xe_sysbench.tl, whose
// header describes each bench). Lines read lang=c.
//
//   gcc -O2 -march=native -o xe_sys_c scripts/engine/xe_sys.c
//   xe_sys_c probe ACCTS PAGES CELL QUERIES SEED
//   xe_sys_c bal   ACCTS PAGES W TRANSFERS HOT SEED
//   xe_sys_c ring  A_CPU B_CPU B RECORDS PINGPONG PAUSE CAP
//   xe_sys_c bar   P ROUNDS SPIN FUTEX CPU0 CPU1 ...
//   xe_sys_c fault MB
//
// Differences from tl0, on purpose: no bounds checks, spin waits use
// _mm_pause when PAUSE is 1 (inline, not a call), prefetches are
// __builtin_prefetch.
#define _GNU_SOURCE
#include <immintrin.h>
#include <linux/futex.h>
#include <sched.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

typedef uint64_t u64;

#ifndef MAP_HUGE_2MB
#define MAP_HUGE_2MB (21 << 26)
#endif
#ifndef MADV_POPULATE_WRITE
#define MADV_POPULATE_WRITE 23
#endif

enum { GOT_PLAIN, GOT_HUGETLB, GOT_THP, GOT_4K };
static int got;

static u64 now_ns(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (u64)t.tv_sec * 1000000000ull + t.tv_nsec;
}

static u64 cpu_ns(void) {
    struct timespec t;
    clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &t);
    return (u64)t.tv_sec * 1000000000ull + t.tv_nsec;
}

static u64 mix(u64 x) {
    u64 z = x + 11400714819323198485ull;
    z = (z ^ (z >> 30)) ^ ((z << 17) | (z >> 47));
    z = z ^ (z >> 27) ^ ((z << 41) | (z >> 23));
    z = z ^ (z >> 31) ^ ((z << 7) | (z >> 57));
    return z;
}

static int populate(void *p, u64 n) {
    if (madvise(p, n, MADV_POPULATE_WRITE) == 0) return 1;
    for (u64 i = 0; i < n; i += 4096) ((volatile char *)p)[i] = ((volatile char *)p)[i];
    return 0;
}

static u64 r2m(u64 n) { return (n + 2097151) / 2097152 * 2097152; }

// PAGES as xe_sysbench: 0 private 4k, 1 private THP, 2 shared hugetlb (falls back), 3 shared plain;
// 16 adds prefault, 32 forces shared.
static void *map(u64 n, int pg) {
    int share = (pg == 0 || pg == 1) ? MAP_PRIVATE : MAP_SHARED;
    void *p = MAP_FAILED;
    got = GOT_PLAIN;
    if (pg == 2) {
        p = mmap(0, r2m(n), PROT_READ | PROT_WRITE, share | MAP_ANONYMOUS | MAP_HUGETLB | MAP_HUGE_2MB, -1, 0);
        if (p != MAP_FAILED) got = GOT_HUGETLB;
    }
    if (p == MAP_FAILED) {
        p = mmap(0, n, PROT_READ | PROT_WRITE, share | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
        if (p == MAP_FAILED) { perror("mmap"); exit(88); }
        if (pg == 1 || pg == 2) { if (madvise(p, n, MADV_HUGEPAGE) == 0) got = GOT_THP; }
        else if (pg == 0) { if (madvise(p, n, MADV_NOHUGEPAGE) == 0) got = GOT_4K; }
    }
    return p;
}

static void unmap(void *p, u64 n, int g) { munmap(p, g == GOT_HUGETLB ? r2m(n) : n); }

static void pin(int cpu) {
    cpu_set_t s;
    CPU_ZERO(&s);
    CPU_SET(cpu, &s);
    sched_setaffinity(0, sizeof s, &s);
}

static u64 hugekb(void) {
    FILE *f = fopen("/proc/self/smaps_rollup", "r");
    char line[256];
    u64 tot = 0;
    if (!f) return 0;
    while (fgets(line, sizeof line, f))
        if (strstr(line, "Huge") || strstr(line, "Pmd")) {
            char *c = strchr(line, ':');
            if (c) tot += strtoull(c + 1, 0, 10);
        }
    fclose(f);
    return tot;
}

static const char *pname(int pg) { return pg == 0 ? "4k" : pg == 1 ? "thp" : pg == 2 ? "hugetlb" : "shm"; }
static const char *gname(int g) { return g == GOT_HUGETLB ? "hugetlb" : g == GOT_THP ? "thp" : g == GOT_4K ? "4k" : "plain"; }
static void size(char *b, u64 n) {
    if (n >= 1048576 && n % 1048576 == 0) sprintf(b, "%lluM", (unsigned long long)(n / 1048576));
    else if (n >= 1024 && n % 1024 == 0) sprintf(b, "%lluK", (unsigned long long)(n / 1024));
    else sprintf(b, "%llu", (unsigned long long)n);
}
static void mname(char *b, int m) {
    if (m == 0) strcpy(b, "dep");
    else if (m == 1) strcpy(b, "seq");
    else sprintf(b, "pf%d", m);
}
// two decimals, rounded down, as xe_sysbench prints
static double fx(u64 num, u64 den) { return den ? (double)(num * 100 / den) / 100.0 : 0; }

static u64 arg(int argc, char **argv, int i, u64 def) { return argc > i ? strtoull(argv[i], 0, 10) : def; }

// x, with a value gcc cannot see through: the dep modes' "adds 0" stays a
// data dependency instead of being folded away.
static inline u64 opaque(u64 x) {
    __asm__("" : "+r"(x));
    return x;
}

// ---- probe ----

static u64 find32(const u64 *t, u64 mask, u64 w0, u64 w1, u64 w2) {
    u64 c = w1 & mask;
    for (u64 it = 0; it <= mask; it++) {
        const u64 *e = t + c * 4;
        u64 hi = e[2];
        if ((hi >> 32) == 0) return 0;
        if (e[0] == w0 && e[1] == w1 && (hi & 0xFFFFFFFF) == w2) return hi >> 32;
        c = (c + 1) & mask;
    }
    return 0;
}

static u64 find16(const u64 *t, u64 mask, const u64 *a, u64 w0, u64 w1, u64 w2) {
    u64 c = w1 & mask;
    for (u64 it = 0; it <= mask; it++) {
        u64 v = t[c * 2 + 1];
        if (v == 0) return 0;
        if (t[c * 2] == w0) {
            const u64 *ad = a + (v - 1) * 4;
            if (ad[1] == w1 && (ad[2] & 0xFFFFFFFF) == w2) return v;
        }
        c = (c + 1) & mask;
    }
    return 0;
}

// Each pass loop is specialized per mode (a constant after inlining): with
// mode a runtime value gcc turns "if (mode == 0) dep = r >> 40" into a cmov,
// which makes every mode dependent.
static inline __attribute__((always_inline)) u64 prun_m(const u64 *t, u64 mask, const u64 *a, int cell, const u64 *q, u64 nq, const int mode) {
    u64 err = 0, dep = 0;
    for (u64 i = 0; i < nq; i++) {
        if (mode >= 8 && i + mode < nq) {
            u64 h = q[(i + mode) * 4 + 1] & mask;
            __builtin_prefetch((const char *)t + h * cell);
        }
        const u64 *k = q + i * 4 + dep;
        u64 r = cell == 32 ? find32(t, mask, k[0], k[1], k[2]) : find16(t, mask, a, k[0], k[1], k[2]);
        if (r != k[3] + 1) err++;
        if (mode == 0) dep = opaque(r) >> 40;
    }
    return err;
}

static u64 prun(const u64 *t, u64 mask, const u64 *a, int cell, const u64 *q, u64 nq, int mode) {
    switch (mode) {
    case 0: return cell == 32 ? prun_m(t, mask, a, 32, q, nq, 0) : prun_m(t, mask, a, 16, q, nq, 0);
    case 1: return cell == 32 ? prun_m(t, mask, a, 32, q, nq, 1) : prun_m(t, mask, a, 16, q, nq, 1);
    case 8: return cell == 32 ? prun_m(t, mask, a, 32, q, nq, 8) : prun_m(t, mask, a, 16, q, nq, 8);
    default: return cell == 32 ? prun_m(t, mask, a, 32, q, nq, 16) : prun_m(t, mask, a, 16, q, nq, 16);
    }
}

static int probe(int argc, char **argv) {
    u64 na = arg(argc, argv, 2, 1048576), pg = arg(argc, argv, 3, 2), cell = arg(argc, argv, 4, 32);
    u64 nq = arg(argc, argv, 5, 2097152), seed = arg(argc, argv, 6, 1);
    if (na < 16 || (na & (na - 1)) || na > 268435456 || (cell != 16 && cell != 32)) return 88;
    u64 nc = 2 * na, mask = nc - 1;
    u64 *t = map(nc * cell, pg);
    int g = got;
    u64 *a = map(na * 32, pg);
    u64 s0 = mix(seed);
    for (u64 i = 0; i < na; i++) {
        u64 w0 = mix(i ^ s0), w1 = mix(w0), w2 = mix(w1) & 0xFFFFFFFF;
        a[i * 4] = w0; a[i * 4 + 1] = w1; a[i * 4 + 2] = w2;
        u64 c = w1 & mask;
        if (cell == 32) {
            while (t[c * 4 + 2] >> 32) c = (c + 1) & mask;
            t[c * 4] = w0; t[c * 4 + 1] = w1; t[c * 4 + 2] = w2 | ((i + 1) << 32);
        } else {
            while (t[c * 2 + 1]) c = (c + 1) & mask;
            t[c * 2] = w0; t[c * 2 + 1] = i + 1;
        }
    }
    u64 *q = map(nq * 32, 3 /* plain */);
    munmap(q, nq * 32);
    q = mmap(0, nq * 32, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    u64 qs = mix(seed ^ 77);
    for (u64 i = 0; i < nq; i++) {
        u64 j = mix(qs ^ i) % na;
        memcpy(q + i * 4, a + j * 4, 24);
        q[i * 4 + 3] = j;
    }
    u64 hkb = hugekb();
    int modes[4] = {0, 1, 8, 16};
    char sb[32], mb[16];
    size(sb, na);
    for (int m = 0; m < 4; m++) {
        u64 t0 = now_ns();
        u64 err = prun(t, mask, a, cell, q, nq, modes[m]);
        u64 t1 = now_ns();
        mname(mb, modes[m]);
        printf("xe_sys bench=probe size=%s pages=%s got=%s cell=%llu mode=%s lang=c ns=%.2f huge_mb=%llu err=%llu\n", sb, pname(pg), gname(g),
               (unsigned long long)cell, mb, fx(t1 - t0, nq), (unsigned long long)(hkb / 1024), (unsigned long long)err);
        fflush(stdout);
    }
    return 0;
}

// ---- bal ----

static u64 bfail;

static inline __attribute__((always_inline)) u64 brun8_m(u64 *tk, u64 *fe, const u64 *x, u64 nt, const int mode) {
    u64 coll = 0, fail = 0, dep = 0;
    for (u64 i = 0; i < nt; i++) {
        if (mode >= 8 && i + mode < nt) {
            u64 y = x[(i + mode) * 2];
            __builtin_prefetch(fe + (y & 0xFFFFFFFF));
            __builtin_prefetch(tk + (y & 0xFFFFFFFF));
            __builtin_prefetch(tk + (y >> 32));
        }
        u64 y = x[i * 2 + dep], amt = x[i * 2 + 1 + dep];
        u64 s = y & 0xFFFFFFFF, r = y >> 32, fee = 3 + (amt & 7);
        u64 fb = fe[s], sb = tk[s], rb = tk[r];
        if (fb >= fee && sb >= amt) {
            fe[s] = fb - fee;
            tk[s] = sb - amt;
            tk[r] += amt;
            coll += fee;
        } else fail++;
        if (mode == 0) dep = opaque(fb | sb | rb) >> 63;
    }
    bfail = fail;
    return coll;
}

static inline __attribute__((always_inline)) u64 brun128_m(u64 *tk, u64 *fe, const u64 w, const u64 *x, u64 nt, const int mode) {
    u64 coll = 0, fail = 0, dep = 0, ww = w / 8;
    for (u64 i = 0; i < nt; i++) {
        if (mode >= 8 && i + mode < nt) {
            u64 y = x[(i + mode) * 2];
            __builtin_prefetch(fe + (y & 0xFFFFFFFF) * ww);
            __builtin_prefetch(tk + (y & 0xFFFFFFFF) * ww);
            __builtin_prefetch(tk + (y >> 32) * ww);
        }
        u64 y = x[i * 2 + dep], amt = x[i * 2 + 1 + dep];
        u64 *f = fe + (y & 0xFFFFFFFF) * ww, *s = tk + (y & 0xFFFFFFFF) * ww, *r = tk + (y >> 32) * ww;
        u64 fee = 3 + (amt & 7), hi = f[1] | s[1] | r[1];
        unsigned __int128 fb = (unsigned __int128)f[1] << 64 | f[0], sb = (unsigned __int128)s[1] << 64 | s[0];
        if (fb >= fee && sb >= amt) {
            fb -= fee;
            f[0] = (u64)fb; f[1] = (u64)(fb >> 64);
            sb -= amt;
            s[0] = (u64)sb; s[1] = (u64)(sb >> 64);
            unsigned __int128 rb = ((unsigned __int128)r[1] << 64 | r[0]) + amt;
            r[0] = (u64)rb; r[1] = (u64)(rb >> 64);
            coll += fee;
        } else fail++;
        if (mode == 0) dep = opaque(hi) >> 63;
    }
    bfail = fail;
    return coll;
}

static u64 brun8(u64 *tk, u64 *fe, const u64 *x, u64 nt, int mode) {
    switch (mode) {
    case 0: return brun8_m(tk, fe, x, nt, 0);
    case 1: return brun8_m(tk, fe, x, nt, 1);
    case 8: return brun8_m(tk, fe, x, nt, 8);
    default: return brun8_m(tk, fe, x, nt, 16);
    }
}

static u64 brun128w(u64 *tk, u64 *fe, const u64 w, const u64 *x, u64 nt, int mode) {
    switch (mode) {
    case 0: return brun128_m(tk, fe, w, x, nt, 0);
    case 1: return brun128_m(tk, fe, w, x, nt, 1);
    case 8: return brun128_m(tk, fe, w, x, nt, 8);
    default: return brun128_m(tk, fe, w, x, nt, 16);
    }
}

static u64 brun128(u64 *tk, u64 *fe, u64 w, const u64 *x, u64 nt, int mode) {
    return w == 16 ? brun128w(tk, fe, 16, x, nt, mode) : brun128w(tk, fe, 32, x, nt, mode);
}

static u64 bsum(const u64 *c, u64 na, u64 w) {
    u64 s = 0;
    for (u64 i = 0; i < na; i++) s += c[i * (w / 8)];
    return s;
}

static int bal(int argc, char **argv) {
    u64 na = arg(argc, argv, 2, 1048576), pg = arg(argc, argv, 3, 2), w = arg(argc, argv, 4, 16);
    u64 nt = arg(argc, argv, 5, 2097152), hot = arg(argc, argv, 6, 0), seed = arg(argc, argv, 7, 1);
    if (na < 16 || hot > na || na > 268435456 || (w != 8 && w != 16 && w != 32)) return 88;
    u64 cb = na * w;
    u64 *tk = map(cb, pg);
    int g = got;
    u64 *fe = map(cb, pg);
    u64 init = 17179869184ull;
    for (u64 i = 0; i < na; i++) { tk[i * (w / 8)] = init; fe[i * (w / 8)] = init; }
    u64 *hs = malloc(hot * 8 + 8);
    for (u64 i = 0; i < hot; i++) hs[i] = mix(seed ^ 0x5eed ^ (i << 20)) % na;
    u64 *x = mmap(0, nt * 16, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    u64 ts = mix(seed ^ 99);
    for (u64 i = 0; i < nt; i++) {
        u64 r1 = mix(ts ^ (i * 2)), r2 = mix(r1);
        u64 s = r1 % na, r = r2 % na;
        if (hot) { s = hs[r1 % hot]; r = hs[r2 % hot]; }
        x[i * 2] = s | (r << 32);
        x[i * 2 + 1] = 1 + (r2 >> 54);
    }
    u64 hkb = hugekb(), coll = 0, fails = 0;
    int modes[4] = {0, 1, 8, 16};
    char sb[32], mb[16];
    size(sb, na);
    for (int m = 0; m < 4; m++) {
        u64 t0 = now_ns();
        u64 c = w == 8 ? brun8(tk, fe, x, nt, modes[m]) : brun128(tk, fe, w, x, nt, modes[m]);
        u64 t1 = now_ns();
        coll += c;
        fails += bfail;
        u64 err = fails;
        if (bsum(tk, na, w) != na * init || bsum(fe, na, w) + coll != na * init) err += 1000000;
        mname(mb, modes[m]);
        printf("xe_sys bench=bal size=%s pages=%s got=%s w=%llu hot=%llu mode=%s lang=c ns=%.2f huge_mb=%llu err=%llu\n", sb, pname(pg), gname(g),
               (unsigned long long)w, (unsigned long long)hot, mb, fx(t1 - t0, nt), (unsigned long long)(hkb / 1024), (unsigned long long)err);
        fflush(stdout);
    }
    return 0;
}

// ---- shared-word waits ----

static inline u64 ld(volatile u64 *p) { return *p; }
static inline void st(volatile u64 *p, u64 v) { *p = v; }

static u64 until(volatile u64 *w, u64 v, int pause) {
    u64 x;
    while ((x = ld(w)) < v)
        if (pause) _mm_pause();
    return x;
}

// ---- ring ----
// layout as xe_sysbench: tail at 0, head at 128, ready at 256, bad at 384, done at 392, records from 4096

static int ring(int argc, char **argv) {
    int acpu = arg(argc, argv, 2, 0), bcpu = arg(argc, argv, 3, 1);
    u64 b = arg(argc, argv, 4, 64), total = arg(argc, argv, 5, 4194304), pp = arg(argc, argv, 6, 0);
    int pause = arg(argc, argv, 7, 0);
    u64 cap = arg(argc, argv, 8, 4096);
    if (b < 1 || cap < 1 || (cap & (cap - 1)) || b > cap) return 88;
    total = total / b * b;
    u64 shb = 4096 + cap * 64;
    char *sh = mmap(0, shb, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    populate(sh, shb);
    volatile u64 *tailw = (u64 *)sh, *headw = (u64 *)(sh + 128), *ready = (u64 *)(sh + 256);
    volatile u64 *recs = (u64 *)(sh + 4096);
    pid_t pid = fork();
    if (pid == 0) {
        pin(bcpu);
        st(ready, 1);
        u64 head = 0, tc = 0, bad = 0, sum = 0;
        while (head < total) {
            if (head == tc) {
                st(headw, head);
                tc = until(tailw, head + 1, pause);
            }
            volatile u64 *r = recs + (head & (cap - 1)) * 8;
            u64 w0 = r[0];
            sum += r[1] + r[2] + r[3] + r[4] + r[5] + r[6];
            u64 w7 = r[7];
            if (w0 != head || w7 != head + 7) bad++;
            head++;
        }
        st(headw, head);
        st((u64 *)(sh + 384), bad + (sum & 0));
        st((u64 *)(sh + 392), 1);
        _exit(0);
    }
    pin(acpu);
    until(ready, 1, 0);
    u64 t0 = now_ns(), tail = 0, hc = 0;
    for (u64 k = 0; k < total / b; k++) {
        tail = k * b;
        if (tail + b > cap && hc < tail + b - cap) hc = until(headw, tail + b - cap, pause);
        for (u64 j = 0; j < b; j++) {
            u64 s = tail + j;
            volatile u64 *r = recs + (s & (cap - 1)) * 8;
            r[0] = s; r[1] = s + 1; r[2] = s + 2; r[3] = s + 3; r[4] = s + 4; r[5] = s + 5; r[6] = s + 6; r[7] = s + 7;
        }
        tail += b;
        st(tailw, tail);
        if (pp) hc = until(headw, tail, pause);
    }
    until(headw, total, pause);
    u64 t1 = now_ns();
    waitpid(pid, 0, 0);
    u64 err = *(u64 *)(sh + 384) + (*(u64 *)(sh + 392) != 1) * 1000000;
    u64 ns = t1 - t0;
    printf("xe_sys bench=ring a_cpu=%d b_cpu=%d b=%llu pp=%llu wait=%s lang=c ns=%.2f ns_rec=%.2f mrec_s=%.2f err=%llu\n", acpu, bcpu,
           (unsigned long long)b, (unsigned long long)pp, pause ? "pause" : "spin", fx(ns, total / b), fx(ns, total),
           ns ? (double)(total * 100000 / ns) / 100.0 : 0, (unsigned long long)err);
    return 0;
}

// ---- bar ----

#define MAXP 16

static long futex(volatile u64 *a, int op, u64 v, const struct timespec *ts) {
    return syscall(SYS_futex, (void *)a, op, (unsigned)v, ts, 0, 0);
}

static u64 bwait(char *sh, int p, int i, u64 g, u64 spin, int fx_) {
    u64 sl = 0;
    struct timespec ts = {0, 1000000};
    for (int j = 0; j < p; j++) {
        if (j == i) continue;
        volatile u64 *gj = (u64 *)(sh + 128 * j);
        u64 k = 0, x, t0 = 0;
        int over = 0;
        while ((x = ld(gj)) < g) {
            k++;
            if (fx_ && !over && (k & 15) == 0) {
                _mm_lfence();
                u64 t = __rdtsc();
                if (!t0) t0 = t;
                else if (t - t0 > spin) over = 1;
            }
            if (over) {
                st((u64 *)(sh + 128 * i + 8), g * 64 + j);
                _mm_mfence();
                x = ld(gj);
                if (x < g) { futex(gj, FUTEX_WAIT, x, &ts); sl++; }
                st((u64 *)(sh + 128 * i + 8), 0);
            }
        }
    }
    return sl;
}

static u64 brounds(char *sh, int p, int i, u64 rounds, u64 spin, int fx_) {
    u64 sl = 0;
    for (u64 g = 1; g <= rounds; g++) {
        st((u64 *)(sh + 128 * i), g);
        if (fx_) {
            _mm_mfence();
            for (int j = 0; j < p; j++)
                if (j != i && ld((u64 *)(sh + 128 * j + 8)) == g * 64 + i) futex((u64 *)(sh + 128 * i), FUTEX_WAKE, 64, 0);
        }
        sl += bwait(sh, p, i, g, spin, fx_);
    }
    return sl;
}

static int bar(int argc, char **argv) {
    int p = arg(argc, argv, 2, 2);
    u64 rounds = arg(argc, argv, 3, 1000000), spin = arg(argc, argv, 4, 1000);
    int fx_ = arg(argc, argv, 5, 0);
    int cpus[MAXP];
    if (p < 2 || p > MAXP) return 88;
    for (int i = 0; i < p; i++) cpus[i] = arg(argc, argv, 6 + i, i);
    u64 shb = 128 * MAXP + 128;
    char *sh = mmap(0, shb, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    populate(sh, shb);
    int me = 0;
    for (int i = 1; i < p; i++) {
        if (fork() == 0) { me = i; break; }
    }
    pin(cpus[me]);
    st((u64 *)(sh + 128 * me + 16), 1);
    if (me) {
        until((u64 *)(sh + 128 * MAXP), 1, 0);
        brounds(sh, p, me, rounds, spin, fx_);
        _exit(0);
    }
    for (int i = 1; i < p; i++) until((u64 *)(sh + 128 * i + 16), 1, 0);
    st((u64 *)(sh + 128 * MAXP), 1);
    u64 c0 = cpu_ns(), t0 = now_ns();
    u64 sl = brounds(sh, p, 0, rounds, spin, fx_);
    u64 t1 = now_ns(), c1 = cpu_ns();
    for (int i = 1; i < p; i++) wait(0);
    printf("xe_sys bench=bar p=%d cpus=", p);
    for (int i = 0; i < p; i++) printf(i ? ",%d" : "%d", cpus[i]);
    if (fx_) printf(" wait=futex%llu", (unsigned long long)spin);
    else printf(" wait=spin");
    printf(" lang=c ns=%.2f cpu_ns=%.2f sleeps_k=%.2f err=0\n", fx(t1 - t0, rounds), fx(c1 - c0, rounds), fx(sl * 1000, rounds));
    return 0;
}

// ---- fault ----

static void touch(char *p, u64 n) {
    for (u64 i = 0; i + 8 <= n; i += 4096) *(volatile u64 *)(p + i) = i;
}

static void fline(const char *k, u64 ns, u64 pages, int nopop) {
    printf("xe_sys bench=fault kind=%s lang=c ns=%.2f%s\n", k, fx(ns, pages), nopop ? " pop=fallback" : "");
    fflush(stdout);
}

static int fault(int argc, char **argv) {
    u64 mb = arg(argc, argv, 2, 256);
    if (mb < 2) return 88;
    u64 n = mb << 20, pages = n / 4096, t0, t1, t2;
    char *a = map(n, 3);
    t0 = now_ns(); touch(a, n); t1 = now_ns(); touch(a, n); t2 = now_ns();
    fline("touch", t1 - t0, pages, 0);
    fline("retouch", t2 - t1, pages, 0);
    unmap(a, n, got);
    char *b = map(n, 3);
    t0 = now_ns(); int ok = populate(b, n); t1 = now_ns(); touch(b, n); t2 = now_ns();
    fline("populate", t1 - t0, pages, !ok);
    fline("pop_touch", t2 - t1, pages, 0);
    unmap(b, n, got);
    char *c = map(n, 0);
    t0 = now_ns(); touch(c, n); t1 = now_ns();
    fline("priv_touch", t1 - t0, pages, 0);
    unmap(c, n, got);
    char *d = map(n, 2);
    if (got == GOT_HUGETLB) { t0 = now_ns(); populate(d, n); t1 = now_ns(); fline("huge_pop", t1 - t0, pages, 0); }
    unmap(d, n, got);
    char *e = map(n, 2);
    if (got == GOT_HUGETLB) { t0 = now_ns(); touch(e, n); t1 = now_ns(); fline("huge_touch", t1 - t0, pages, 0); }
    unmap(e, n, got);
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 2) return 88;
    if (!strcmp(argv[1], "probe")) return probe(argc, argv);
    if (!strcmp(argv[1], "bal")) return bal(argc, argv);
    if (!strcmp(argv[1], "ring")) return ring(argc, argv);
    if (!strcmp(argv[1], "bar")) return bar(argc, argv);
    if (!strcmp(argv[1], "fault")) return fault(argc, argv);
    return 88;
}
