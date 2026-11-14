// tl-proto's explicit-state bounded model checker (tl0). Protocol-generic:
// it explores every reachable global state of an I/O automaton breadth first
// and checks the protocol's safety predicate on each one. The protocol file
// built before this one defines the interface:
//
//   const KW                  words in one packed global state (<= 64)
//   fn proto_reset()          set the current state to the initial one
//   fn proto_pack(addr)       write the current state as KW words at addr
//   fn proto_unpack(addr)     load the current state from KW words at addr
//   fn proto_n_actions()      action ids are 0 .. proto_n_actions() - 1
//   fn proto_enabled(a)       1 if action a is enabled in the current state
//   fn proto_apply(a)         take action a (only called when enabled)
//   fn proto_check()          0 when every safety invariant holds, else a code
//   fn proto_put_action(a)    print action a for counterexample traces
//
// and one hook file (proto/mc_hooks.tl: identity defaults; or a protocol's
// own, e.g. proto/simplex_sym.tl) the reduction hooks shared with mc_hc.tl:
//
//   fn proto_canon(addr)      canonicalize the packed state at addr in place:
//                             a member of its orbit under a symmetry group G
//                             of the automaton (g maps transitions to
//                             transitions and the initial state to itself,
//                             proto_check is G-invariant). Must leave the
//                             current (unpacked) state unchanged.
//   fn proto_next_action(a)   the smallest action id >= a that may be enabled
//                             in the current state, or proto_n_actions(); it
//                             never skips an enabled action
//   fn proto_ample()          0, or a + 1 for one enabled action a that is an
//                             ample set {a} of the current state on its own
//                             (C0-C3 below)
//
// Build: tlc build0 rt.tl proto/<p>.tl proto/mc.tl <hooks>.tl [proto/mc_hc.tl]
// drivers/<d>.tl. Handlers must be total: an enabled action never traps.
//
// Options (globals the driver sets before mc_run; 0 is the plain search):
//   mc_sym   1: store proto_canon of every state (one representative per
//            orbit; sound for any proto_canon that stays in the orbit, a
//            weaker form only saves less).
//   mc_por   1: partial-order reduction (also read by mc_hc.tl). When
//            proto_ample returns a + 1 the state is expanded by a alone. The
//            hook guarantees for {a}: C0 a is enabled; C1 on every path from
//            the state, no action dependent on a runs before one with a's
//            effect (or the hook argues the path's state is reached through
//            a); C2 a is invisible (changes no variable proto_check reads);
//            C3 the state graph is acyclic (a ranking every action strictly
//            increases), so no cycle postpones a. Safety is preserved.
//
// Memory: every state (KW words), a trace link (parent << 24 | action) and a
// table of 2 * cap slots holding index + 1, all from mmap rather than the
// arena, so cap is bounded only by RAM (mc_hc.tl is the compact store).
//
// Counterexample traces are replayed: with mc_sym the stored actions act on
// representatives, so mc_put_trace re-finds at each step a concrete enabled
// action whose canonical successor is the stored state, printing a concrete
// run from the initial state.

const MC_FUEL = 1099511627776;
const MC_ACT_BITS = 24;

var mc_sym: u64;
var mc_por: u64;

var mc_cap: u64;
var mc_n: u64;
var mc_head: u64;
var mc_edges: u64;
var mc_violation: u64;
var mc_code: u64;
var mc_truncated: u64;
var mc_depth_max: u64;
var mc_ample: u64;
var mc_peak_front: u64;

var mc_alloc: u64;
var mc_slots: u64;
var mc_states_mem: u64;
var mc_table: u64;
var mc_info: u64;
var mc_tmp: u64;
var mc_r1: u64;
var mc_r2: u64;
var mc_r3: u64;
var mc_r4: u64;

fn mc_copy(dst: u64, src: u64) -> u64 {
    let i = 0;
    while i < KW fuel 64 {
        store64(dst + i * 8, load64(src + i * 8));
        i = i + 1;
    }
    return 0;
}

// Empty the table the last run filled, then size the regions for this run.
// Regions only grow (there is no munmap), so one sized for the largest run
// is reused.
fn mc_init(cap: u64) -> u64 {
    if mc_tmp == 0 {
        mc_tmp = arena_alloc(KW * 8 + 8);
        mc_r1 = arena_alloc(KW * 8 + 8);
        mc_r2 = arena_alloc(KW * 8 + 8);
        mc_r3 = arena_alloc(KW * 8 + 8);
        mc_r4 = arena_alloc(KW * 8 + 8);
    }
    mc_clear();
    if mc_alloc < cap {
        mc_alloc = cap;
        mc_slots = cap * 2;
        mc_states_mem = mmap(cap * KW * 8);
        mc_table = mmap(mc_slots * 8);
        mc_info = mmap(cap * 8);
    }
    mc_cap = cap;
    mc_n = 0;
    mc_head = 0;
    mc_edges = 0;
    mc_violation = 0;
    mc_code = 0;
    mc_truncated = 0;
    mc_depth_max = 0;
    mc_ample = 0;
    mc_peak_front = 0;
    return 0;
}

// Empty the hash table by visiting only the slots the last run filled.
fn mc_clear() -> u64 {
    let k = 0;
    while k < mc_n fuel MC_FUEL {
        let s = mc_hash(mc_states_mem + k * KW * 8) % mc_slots;
        while load64(mc_table + s * 8) != k + 1 fuel MC_FUEL {
            s = s + 1;
            if s == mc_slots {
                s = 0;
            }
        }
        store64(mc_table + s * 8, 0);
        k = k + 1;
    }
    return 0;
}

// 64-bit hash of a packed state: a multiply-xorshift chain over the words
// and the splitmix64 finalizer; never 0.
fn mc_hash(addr: u64) -> u64 {
    let h = 0x9e3779b97f4a7c15;
    let i = 0;
    while i < KW fuel 64 {
        h = wmul(h ^ load64(addr + i * 8), 0xff51afd7ed558ccd);
        h = h ^ (h >> 32);
        i = i + 1;
    }
    h = h ^ (h >> 30);
    h = wmul(h, 0xbf58476d1ce4e5b9);
    h = h ^ (h >> 27);
    h = wmul(h, 0x94d049bb133111eb);
    h = h ^ (h >> 31);
    if h == 0 {
        h = 1;
    }
    return h;
}

fn mc_eq(a: u64, b: u64) -> u64 {
    let i = 0;
    while i < KW fuel 64 {
        if load64(a + i * 8) != load64(b + i * 8) {
            return 0;
        }
        i = i + 1;
    }
    return 1;
}

// Insert the packed state at mc_tmp: its index + 1 if new, 0 if seen, and
// sets mc_truncated (returning 0) when the store is full.
fn mc_insert(parent: u64, act: u64, depth: u64) -> u64 {
    let s = mc_hash(mc_tmp) % mc_slots;
    while 1 fuel MC_FUEL {
        let e = load64(mc_table + s * 8);
        if e == 0 {
            break;
        }
        if mc_eq(mc_states_mem + (e - 1) * KW * 8, mc_tmp) == 1 {
            return 0;
        }
        s = s + 1;
        if s == mc_slots {
            s = 0;
        }
    }
    if mc_n == mc_cap {
        mc_truncated = 1;
        return 0;
    }
    mc_copy(mc_states_mem + mc_n * KW * 8, mc_tmp);
    store64(mc_table + s * 8, mc_n + 1);
    store64(mc_info + mc_n * 8, (parent << MC_ACT_BITS) | act);
    if depth > mc_depth_max {
        mc_depth_max = depth;
    }
    mc_n = mc_n + 1;
    if mc_n - mc_head > mc_peak_front {
        mc_peak_front = mc_n - mc_head;
    }
    return mc_n;
}

// Take enabled action a from the state being expanded (packed at src) and
// store its successor. Returns 1 when the successor breaks an invariant.
fn mc_step(src: u64, a: u64, dep: u64) -> u64 {
    proto_apply(a);
    mc_edges = mc_edges + 1;
    proto_pack(mc_tmp);
    if mc_sym == 1 {
        proto_canon(mc_tmp);
    }
    let k = mc_insert(mc_head, a, dep);
    if k != 0 {
        let c = proto_check();
        if c != 0 {
            mc_violation = k;
            mc_code = c;
            return 1;
        }
    }
    proto_unpack(src);
    return 0;
}

// Breadth-first search from the initial state. Stops at the first state that
// breaks an invariant (mc_violation = its index + 1, mc_code = the code).
fn mc_run(cap: u64) -> u64 {
    mc_init(cap);
    let na = proto_n_actions();
    if na >= (1 << MC_ACT_BITS) {
        mc_truncated = 1;
        return 0;
    }
    proto_reset();
    proto_pack(mc_tmp);
    if mc_sym == 1 {
        proto_canon(mc_tmp);
    }
    mc_insert(0, 0, 0);
    let c0 = proto_check();
    if c0 != 0 {
        mc_violation = 1;
        mc_code = c0;
        return 1;
    }
    let layer = 0;
    let layer_end = 1;
    while mc_head < mc_n fuel MC_FUEL {
        if mc_head == layer_end {
            layer = layer + 1;
            layer_end = mc_n;
        }
        let src = mc_states_mem + mc_head * KW * 8;
        proto_unpack(src);
        let amp = 0;
        if mc_por == 1 {
            amp = proto_ample();
        }
        if amp != 0 {
            mc_ample = mc_ample + 1;
            if mc_step(src, amp - 1, layer + 1) == 1 {
                return 1;
            }
        } else {
            let a = proto_next_action(0);
            while a < na fuel MC_FUEL {
                if proto_enabled(a) == 1 {
                    if mc_step(src, a, layer + 1) == 1 {
                        return 1;
                    }
                }
                a = proto_next_action(a + 1);
            }
        }
        mc_head = mc_head + 1;
    }
    return 0;
}

// Print the counterexample: one action per line from the initial state.
fn mc_put_trace() -> u64 {
    if mc_violation == 0 {
        return 0;
    }
    let path = arena_alloc(8 * 4096);
    let n = 0;
    let k = mc_violation - 1;
    while k != 0 fuel 4096 {
        let w = load64(mc_info + k * 8);
        store64(path + n * 8, w & ((1 << MC_ACT_BITS) - 1));
        n = n + 1;
        k = w >> MC_ACT_BITS;
    }
    if mc_sym == 0 {
        while n > 0 fuel 4096 {
            n = n - 1;
            put_word(0x20706574732020);
            proto_put_action(load64(path + n * 8));
            put('\n');
        }
        return 0;
    }
    // Replay: mc_r1 = stored representative, mc_r2 = the next one, mc_r3 =
    // the concrete state, mc_r4 = a concrete candidate successor.
    let na = proto_n_actions();
    proto_reset();
    proto_pack(mc_r3);
    mc_copy(mc_r1, mc_r3);
    proto_canon(mc_r1);
    while n > 0 fuel 4096 {
        n = n - 1;
        let a = load64(path + n * 8);
        proto_unpack(mc_r1);
        proto_apply(a);
        proto_pack(mc_r2);
        proto_canon(mc_r2);
        let found = 0;
        let b = 0;
        while b < na && found == 0 fuel MC_FUEL {
            proto_unpack(mc_r3);
            if proto_enabled(b) == 1 {
                proto_apply(b);
                proto_pack(mc_r4);
                mc_copy(mc_tmp, mc_r4);
                proto_canon(mc_tmp);
                if mc_eq(mc_tmp, mc_r2) == 1 {
                    found = 1;
                    put_word(0x20706574732020);
                    proto_put_action(b);
                    put('\n');
                    mc_copy(mc_r3, mc_r4);
                }
            }
            b = b + 1;
        }
        if found == 0 {
            // Unreachable for a correct proto_canon: print the
            // representative step and continue from it.
            put_word(0x203f706574732020);
            proto_put_action(a);
            put('\n');
            mc_copy(mc_r3, mc_r2);
        }
        mc_copy(mc_r1, mc_r2);
    }
    return 0;
}

// Print up to 8 ASCII bytes packed little-endian in w.
fn put_word(w: u64) -> u64 {
    let x = w;
    while x != 0 fuel 8 {
        put(x & 255);
        x = x >> 8;
    }
    return 0;
}
@legacy;
