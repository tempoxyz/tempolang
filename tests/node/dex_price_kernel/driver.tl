// Shared old/generated driver. Input ONLY headers + before-arenas.
// run.py uses SAME ELF for normal-requests.bin in bulk and then each
// overflow record individually. Trap records MUST actually SIGILL with
// empty output; no expected/oracle bytes are ever in these inputs.
// Each output is one raw fits byte + ALL 128 arena bytes (including guards).
// Binary records: tick LE8, direction, up_raw, out_offset, input_offset,
// four reserved zero bytes, 128 arena bytes. No oracle or expected arguments.
var dpk_arena: [u8; 128];

fn main() -> u64 {
    // Linux piped core collectors can ignore RLIMIT_CORE=0. Suppress dump
    // collection in this test process, not SIGILL or its observed status.
    // PR_SET_DUMPABLE=4, PR_GET_DUMPABLE=3; fail closed if not applied.
    if syscall6(157, 4, 0, 0, 0, 0, 0) != 0 { return 85; }
    if syscall6(157, 3, 0, 0, 0, 0, 0) != 0 { return 86; }
    w_init();
    dx_heap = bufaddr(dpk_heap);
    read_all();
    if len == 0 || len % 144 != 0 || len / 144 > 100000 { return 81; }
    let pos = 0;
    while pos < len fuel MAX_SRC {
        let r = bufaddr(src) + pos;
        let dir = load8(r + 8);
        let up = load8(r + 9);
        let dest = load8(r + 10);
        let inp = load8(r + 11);
        if dir > 1 || (up != 0 && up != 7) || dest > 96 { return 82; }
        if (inp != 32 && inp != 33) || (load64(r + 12) & 4294967295) != 0 { return 83; }
        let arena = bufaddr(dpk_arena);
        let i = 0;
        while i < 128 fuel 128 {
            store8(arena + i, load8(r + 16 + i));
            i = i + 1;
        }
        // Resets only the legacy arm's private scratch bump (same driver).
        dx_hp = 0;
        let fits = 0;
        if dir == 0 {
            fits = dx_b2q(arena + dest, arena + inp, load64(r), up);
        } else {
            fits = dx_q2b(arena + dest, arena + inp, load64(r), up);
        }
        if fits > 1 { return 84; }
        put(fits);
        i = 0;
        while i < 128 fuel 128 {
            put(load8(arena + i));
            i = i + 1;
        }
        pos = pos + 144;
    }
    flush();
    return 0;
}
@legacy;
