// expect: exit 0
// Constant-trip loops (gen.tl t0_unroll): the counter's value in each
// copy, after the loop, an inner if folded on it, a "x = K;" start, a typed
// let, and loops left alone (a break, the counter assigned in the body, a
// trip count past the fuel would trap, so it never unrolls).
var g: [u64; 8];

@trusted("test: unchecked sums") fn sum4(a0: u64) -> u64 {
    let a = a0 & 255;
    let s = 0;
    let i = 0;
    while i < 4 fuel 4 {
        if i == 2 {
            s = s + 100;
        }
        s = s + a * i;
        i = i + 1;
    }
    return s * 16 + i;
}

@trusted("test: unchecked sums") fn fill() -> u64 {
    let k: u64 = 3;
    while k < 8 fuel 8 {
        g[k] = k * k;
        k = k + 1;
    }
    let j = 9;
    j = 1;
    while j < 3 fuel 2 {
        g[j] = 7;
        j = j + 1;
    }
    return g[1] + g[2] + g[3] + g[7] + j;
}

@trusted("test: unchecked sums") fn brk() -> u64 {
    let i = 0;
    let s = 0;
    while i < 6 fuel 6 {
        if i == 3 {
            break;
        }
        s = s + i;
        i = i + 1;
    }
    return s * 10 + i;
}

@trusted("test: unchecked sums") fn main() -> u64 {
    let a = argc() & 255;
    if sum4(a) != (100 + a * 6) * 16 + 4 {
        return 1;
    }
    if fill() != 7 + 7 + 9 + 49 + 3 {
        return 2;
    }
    if brk() != 33 {
        return 3;
    }
    return 0;
}
