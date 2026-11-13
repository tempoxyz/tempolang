// tl-exec differential: random cases in the line protocol (dump.tl).
//   diffgen SEED COUNT FORK [fee]    (SEED decimal)
// fee (Tempo forks): Tempo-scale fees (base fee 1e10, prices up to 2e10)
// and a pathUSD balance for the sender (dump.tl dp_put_fee_bal: usually
// 1e18, one case in ten a random amount under 30000 units).
// Each case: a sender, 2..5 contracts at 0x1000.. with random bytecode and
// slots (templates: calls into each other, SSTORE/SLOAD, LOG, CREATE,
// SELFDESTRUCT, plus random opcodes and bytes), a random transaction
// (legacy / 2930 / 1559, call or create, random calldata, value, gas,
// sometimes a wrong nonce or too little balance) and a fixed block.
var dg_arg: [u8; 64];
var dg_s: u64;
var dg_fork: [u8; 64];
var dg_fl: u64;
var dg_feem: u64;   // 1: Tempo fee mode
var dg_ops: [u8; 192] = "0102030405060708090a0b101112131415161718191a1b1c1d20303132333435363738393a3b3c3d3e3f404142434445464748494a505152535455565758595a5b5c5d5e5f8081829091a0a1a2f0f1f2f3f4f5fafdfeff001e0b1415";   // opcodes as hex pairs
const DG_NOPS = 92;

fn dg_next() -> u64 {
    let x = dg_s;
    x = x ^ (x << 13);
    x = x ^ (x >> 7);
    x = x ^ (x << 17);
    dg_s = x;
    return wmul(x, 0x2545F4914F6CDD1D) >> 11;
}

fn dg_r(n: u64) -> u64 {
    return dg_next() % n;
}

fn dg_byte(b: u64) -> u64 {
    put_hex_digit(b >> 4);
    put_hex_digit(b & 15);
    return 0;
}

fn dg_push1(v: u64) -> u64 {
    dg_byte(0x60);
    dg_byte(v & 255);
    return 3;
}

fn dg_push2(v: u64) -> u64 {
    dg_byte(0x61);
    dg_byte((v >> 8) & 255);
    dg_byte(v & 255);
    return 3;
}

// A small stack value: mostly tiny, sometimes 0x20-aligned or 255.
fn dg_small() -> u64 {
    let k = dg_r(8);
    if k < 4 {
        return dg_r(4);
    }
    if k < 6 {
        return 32 * dg_r(4);
    }
    if k == 6 {
        return dg_r(256);
    }
    return 255;
}

// One random code fragment; ncontracts for call targets. Returns bytes written.
fn dg_frag(nc: u64) -> u64 {
    let k = dg_r(20);
    if k < 3 {
        // call template: retLen retOff argLen argOff [value] addr gas CALL*
        dg_push1(dg_r(2) * 32);
        dg_push1(0);
        dg_push1(dg_small());
        dg_push1(0);
        let op = dg_r(4);
        if op == 0 || op == 1 {
            dg_push1(dg_r(3));
        }
        dg_push2(0x1000 + dg_r(nc + 1));
        if dg_r(3) == 0 {
            dg_push2(dg_r(30000));
        } else {
            dg_byte(0x5a);
        }
        if op == 0 {
            dg_byte(0xf1);
        } else if op == 1 {
            dg_byte(0xf2);
        } else if op == 2 {
            dg_byte(0xf4);
        } else {
            dg_byte(0xfa);
        }
        return 20;
    }
    if k < 6 {
        // SSTORE / TSTORE
        dg_push1(dg_small());
        dg_push1(dg_r(4));
        if dg_r(4) == 0 {
            dg_byte(0x5d);
        } else {
            dg_byte(0x55);
        }
        return 5;
    }
    if k < 8 {
        // SLOAD / TLOAD then store the result in slot k+8
        dg_push1(dg_r(4));
        if dg_r(4) == 0 {
            dg_byte(0x5c);
        } else {
            dg_byte(0x54);
        }
        dg_push1(8 + dg_r(4));
        dg_byte(0x55);
        return 6;
    }
    if k == 8 {
        // LOGn
        let n = dg_r(3);
        let t = 0;
        while t < n fuel 4 {
            dg_push1(dg_r(256));
            t = t + 1;
        }
        dg_push1(dg_small());
        dg_push1(dg_small());
        dg_byte(0xa0 + n);
        return 10;
    }
    if k == 9 {
        // CREATE / CREATE2 of a short initcode in memory
        dg_push1(0x60 + dg_r(2) * 0x9d);   // 0x60 or 0xfd
        dg_push1(0);
        dg_byte(0x53);
        if dg_r(2) == 0 {
            dg_push1(dg_r(4));
            dg_push1(dg_r(3));
            dg_push1(0);
            dg_push1(dg_r(2));
            dg_byte(0xf5);
        } else {
            dg_push1(dg_r(3));
            dg_push1(0);
            dg_push1(dg_r(2));
            dg_byte(0xf0);
        }
        dg_push1(16 + dg_r(4));
        dg_byte(0x55);
        return 20;
    }
    if k == 10 && dg_r(4) == 0 {
        dg_push2(0x1000 + dg_r(nc + 1));
        dg_byte(0xff);
        return 4;
    }
    if k < 14 {
        dg_push1(dg_small());
        return 2;
    }
    if k < 19 {
        let o = dg_r(DG_NOPS);
        dg_byte(dp_hexv(dg_ops[2 * o]) * 16 + dp_hexv(dg_ops[2 * o + 1]));
        return 1;
    }
    dg_byte(dg_r(256));
    return 1;
}

fn dg_code(nc: u64, len: u64) -> u64 {
    put('0');
    put('x');
    let n = 0;
    while n < len fuel 4096 {
        n = n + dg_frag(nc);
    }
    // end by storing GAS and returning a little memory, so effects show up
    if dg_r(2) == 0 {
        dg_byte(0x5a);
        dg_push1(30);
        dg_byte(0x55);
    }
    dg_push1(dg_small());
    dg_push1(0);
    if dg_r(5) == 0 {
        dg_byte(0xfd);
    } else {
        dg_byte(0xf3);
    }
    return 0;
}

fn dg_hexnum(v: u64) -> u64 {
    put('0');
    put('x');
    let started = 0;
    let k = 16;
    while k > 0 fuel 16 {
        k = k - 1;
        let d = (v >> (k * 4)) & 15;
        if d != 0 || started || k == 0 {
            put_hex_digit(d);
            started = 1;
        }
    }
    return 0;
}

fn dg_addr(v: u64) -> u64 {
    put('0');
    put('x');
    let k = 40;
    while k > 0 fuel 40 {
        k = k - 1;
        if k < 16 {
            put_hex_digit((v >> (k * 4)) & 15);
        } else {
            put('0');
        }
    }
    return 0;
}

fn dg_str(a: u64, b: u64, c: u64, d: u64) -> u64 {
    return put_s(a, b, c, d);
}

// Tempo forks charge fees in TIP-20 tokens the random pre-state lacks, so
// their cases use base fee 0 and gas price 0.
fn dg_tempo() -> u64 {
    return dg_fl > 0 && (dg_fork[0] == 'T' || dg_fork[0] == 'G');
}

// Tempo forks without fee mode: no fees.
fn dg_free() -> u64 {
    return dg_tempo() && dg_feem == 0;
}

fn dg_fee() -> u64 {
    if dg_tempo() && dg_feem == 1 {
        return 10000000000 + dg_r(10000000000);
    }
    if dg_tempo() {
        return 0;
    }
    return 7 + dg_r(10);
}

fn dg_fork_put() -> u64 {
    let i = 0;
    while i < dg_fl fuel 64 {
        put(dg_fork[i]);
        i = i + 1;
    }
    return 0;
}

fn dg_case(id: u64) -> u64 {
    let nc = 2 + dg_r(4);
    let sender = 0xa0;
    let snonce = dg_r(3);
    dg_str('c', 'a', 's', 'e');
    put(' ');
    dg_fork_put();
    dg_str(' ', 'r', 'a', 'n');
    dg_str('d', 'o', 'm', ' ');
    put_num(id);
    put('\n');
    dg_str('f', 'o', 'r', 'k');
    put(' ');
    dg_fork_put();
    put('\n');
    // sender: usually rich
    dg_str('a', 'c', 'c', 't');
    put(' ');
    dg_addr(sender);
    put(' ');
    dg_hexnum(snonce);
    put(' ');
    if dg_r(10) == 0 {
        dg_hexnum(dg_r(1000000));
    } else {
        dg_hexnum(1000000000000000000);
    }
    dg_str(' ', '-', '\n', 0);
    let c = 0;
    while c < nc fuel 8 {
        dg_str('a', 'c', 'c', 't');
        put(' ');
        dg_addr(0x1000 + c);
        put(' ');
        dg_hexnum(dg_r(2));
        put(' ');
        dg_hexnum(dg_r(3) * dg_r(1000));
        put(' ');
        if c > 0 && dg_r(6) == 0 {
            put('-');
        } else {
            dg_code(nc, 4 + dg_r(60));
        }
        put('\n');
        c = c + 1;
    }
    c = 0;
    while c < nc fuel 8 {
        let s = dg_r(3);
        while s > 0 fuel 4 {
            dg_str('s', 'l', 'o', 't');
            put(' ');
            dg_addr(0x1000 + c);
            put(' ');
            dg_hexnum(dg_r(4));
            put(' ');
            dg_hexnum(dg_r(3));
            put('\n');
            s = s - 1;
        }
        c = c + 1;
    }
    dg_str('e', 'n', 'v', ' ');
    dg_str('c', 'o', 'i', 'n');
    dg_str('b', 'a', 's', 'e');
    put(' ');
    dg_addr(0xc0);
    put('\n');
    dg_str('e', 'n', 'v', ' ');
    dg_str('n', 'u', 'm', 'b');
    dg_str('e', 'r', ' ', '0');
    dg_str('x', '1', '\n', 0);
    dg_str('e', 'n', 'v', ' ');
    dg_str('t', 'i', 'm', 'e');
    dg_str('s', 't', 'a', 'm');
    dg_str('p', ' ', '0', 'x');
    dg_str('3', 'e', '8', '\n');
    dg_str('e', 'n', 'v', ' ');
    dg_str('g', 'a', 's', 'l');
    dg_str('i', 'm', 'i', 't');
    dg_str(' ', '0', 'x', '1');
    dg_str('c', '9', 'c', '3');
    dg_str('8', '0', '\n', 0);
    dg_str('e', 'n', 'v', ' ');
    dg_str('b', 'a', 's', 'e');
    dg_str('f', 'e', 'e', ' ');
    if dg_free() {
        dg_str('0', 'x', '0', '\n');
    } else if dg_tempo() {
        dg_hexnum(10000000000);
        put('\n');
    } else {
        dg_str('0', 'x', '7', '\n');
    }
    dg_str('e', 'n', 'v', ' ');
    dg_str('p', 'r', 'e', 'v');
    dg_str('r', 'a', 'n', 'd');
    dg_str('a', 'o', ' ', '0');
    dg_str('x', '2', '0', '0');
    dg_str('0', '0', '\n', 0);
    // transaction
    let ty = dg_r(3);
    let create = dg_r(8) == 0;
    dg_str('t', 'x', ' ', 't');
    dg_str('y', 'p', 'e', ' ');
    dg_hexnum(ty);
    put('\n');
    dg_str('t', 'x', ' ', 'f');
    dg_str('r', 'o', 'm', ' ');
    dg_addr(sender);
    put('\n');
    dg_str('t', 'x', ' ', 't');
    dg_str('o', ' ', 0, 0);
    if create {
        put('-');
    } else {
        dg_addr(0x1000 + dg_r(nc));
    }
    put('\n');
    dg_str('t', 'x', ' ', 'n');
    dg_str('o', 'n', 'c', 'e');
    put(' ');
    if dg_r(16) == 0 {
        dg_hexnum(snonce + 1);
    } else {
        dg_hexnum(snonce);
    }
    put('\n');
    dg_str('t', 'x', ' ', 'v');
    dg_str('a', 'l', 'u', 'e');
    put(' ');
    if dg_tempo() {
        dg_hexnum(0);          // Tempo rejects native value transfers
    } else {
        dg_hexnum(dg_r(3) * dg_r(100000));
    }
    put('\n');
    dg_str('t', 'x', ' ', 'g');
    dg_str('a', 's', ' ', 0);
    let g = dg_r(4);
    if g == 0 {
        dg_hexnum(21000 + dg_r(30000));
    } else if g == 1 {
        dg_hexnum(53000 + dg_r(100000));
    } else {
        dg_hexnum(100000 + dg_r(900000));
    }
    put('\n');
    if ty < 2 {
        dg_str('t', 'x', ' ', 'g');
        dg_str('a', 's', 'p', 'r');
        dg_str('i', 'c', 'e', ' ');
        dg_hexnum(dg_fee());
        put('\n');
    } else {
        dg_str('t', 'x', ' ', 'm');
        dg_str('a', 'x', 'f', 'e');
        dg_str('e', ' ', 0, 0);
        dg_hexnum(dg_fee());
        put('\n');
        dg_str('t', 'x', ' ', 'm');
        dg_str('a', 'x', 'p', 'r');
        dg_str('i', 'o', ' ', 0);
        if dg_free() {
            dg_hexnum(0);
        } else if dg_tempo() {
            dg_hexnum(dg_r(3) * dg_r(1000000000));
        } else {
            dg_hexnum(dg_r(4));
        }
        put('\n');
    }
    dg_str('t', 'x', ' ', 'd');
    dg_str('a', 't', 'a', ' ');
    if create {
        dg_code(nc, 2 + dg_r(30));
    } else if dg_r(3) == 0 {
        put('-');
    } else {
        put('0');
        put('x');
        let n = dg_r(70);
        while n > 0 fuel 128 {
            if dg_r(3) == 0 {
                dg_byte(0);
            } else {
                dg_byte(dg_r(256));
            }
            n = n - 1;
        }
    }
    put('\n');
    if ty >= 1 && dg_r(2) == 0 {
        dg_str('t', 'x', ' ', 'a');
        dg_str('c', 'c', 'e', 's');
        dg_str('s', ' ', 0, 0);
        dg_addr(0x1000 + dg_r(nc));
        put('\n');
        if dg_r(2) == 0 {
            dg_str('t', 'x', ' ', 'k');
            dg_str('e', 'y', ' ', 0);
            dg_hexnum(dg_r(4));
            put('\n');
        }
    }
    if dg_tempo() && dg_feem == 1 {
        let aw = w_new();
        w_set64(aw, sender);
        let bw = w_new();
        if dg_r(10) == 0 {
            w_set64(bw, dg_r(30000));
        } else {
            w_set64(bw, 1000000000000000000);
        }
        dp_put_fee_bal(aw, bw);
    }
    dg_str('r', 'u', 'n', '\n');
    return 0;
}

fn dg_num_arg(i: u64) -> u64 {
    let n = argv(i, dg_arg, 0, 64);
    let v = 0;
    let k = 0;
    while k < n fuel 64 {
        v = wadd(wmul(v, 10), dg_arg[k] - '0');
        k = k + 1;
    }
    return v;
}

fn main() -> u64 {
    exec_init();
    dp_init();
    if argc() < 4 {
        dg_str('u', 's', 'a', 'g');
        dg_str('e', ':', ' ', 'd');
        dg_str('i', 'f', 'f', 'g');
        dg_str('e', 'n', ' ', 'S');
        dg_str('E', 'E', 'D', ' ');
        dg_str('C', 'O', 'U', 'N');
        dg_str('T', ' ', 'F', 'O');
        dg_str('R', 'K', '\n', 0);
        flush();
        return 2;
    }
    let seed = dg_num_arg(1);
    let count = dg_num_arg(2);
    dg_fl = argv(3, dg_fork, 0, 64);
    if argc() >= 5 && argv(4, dg_arg, 0, 64) == 3 && dg_arg[0] == 'f' {
        dg_feem = 1;
    }
    dg_s = wadd(wmul(seed, 0x9E3779B97F4A7C15), 0x632BE59BD9B4E019);
    if dg_s == 0 {
        dg_s = 1;
    }
    let i = 0;
    while i < count fuel 100000000 {
        dg_case(wadd(wmul(seed, 1000000), i));
        i = i + 1;
    }
    flush();
    return 0;
}
