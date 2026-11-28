// expect: exit 75
// Zero tests no guard decides keep their branch (tl0c/units.tl un_zstable,
// un_zundo): a name assigned after its guard, a guard's fact from an else
// if branch past the whole if, a parameter with a let of the same name,
// and a guard inside a loop on a name the loop assigns.
fn assigned(x: u64, c: u64) -> u64 {
    if x == 0 {
        return 1;
    }
    let y = x;
    if c != 0 {
        y = 0;
    }
    if y == 0 {
        return 7;
    }
    return 9;
}
fn elsif(x: u64, a: u64) -> u64 {
    if a != 0 {
        a = wadd(a, 1);
    } else if x == 0 {
        return 1;
    }
    if x == 0 {
        return 5;
    }
    return 3;
}
fn shadow(x: u64) -> u64 {
    if x == 0 {
        return 1;
    }
    let r = 0;
    if x != 0 {
        let x = 0;
        if x == 0 {
            r = 20;
        }
    }
    return r;
}
fn looped() -> u64 {
    let v = 1;
    let i = 0;
    let z = 0;
    while i < 4 fuel 4 {
        if v == 0 {
            z = wadd(z, 10);
        }
        if v != 0 {
            v = 0;
        }
        i = i + 1;
    }
    return z;
}
fn main() -> u64 {
    let a = wsub(argc(), 1);
    // 7 + 5 + 20 + 30 + 13
    return wadd(wadd(wadd(assigned(wadd(3, a), 1), elsif(a, 1)), wadd(shadow(wadd(2, a)), looped())), 13);
}
