// meter0's implicit-state rows (src-tl/tl0c/checked.tl ist_meter0,
// scripts/meter.d/state.sh): each S row kind once or more.
const ST_IDLE = 0;
const ST_RUN = 2;
const ST_ALIAS = ST_RUN;
const ST_SUM = ST_RUN + 1;
const SW_PH = 8;
enum Ph { A, B = 5, C, }
machine Lamp {
    Off = 0, On;
    Off -> On;
}
var st_ph: u64;
var st_tab: [u8; 16];
var st_init: u64 = 1;
var st_buf: [u8; 32];
var st_lamp: Lamp;

fn st_use(p: u64, n: u64) -> u64 {
    let k = n + 1;
    st_ph = ST_RUN;
    st_ph = Ph.B;
    st_tab[k] = st_tab[k] | 4;
    st_tab[0] = 1 & st_tab[0];
    st_init = k;
    store64(p + SW_PH, 2);
    store64(p + SW_PH, load64(p + SW_PH) | 1);
    store8(p + SW_PH, k);
    if st_ph == ST_ALIAS && !st_init {
        return 1;
    }
    while 3 != st_tab[k] && (st_tab[1] & 4) != 0 fuel 4 {
        k = k + st_init;
    }
    match st_ph {
        _ => { }
    }
    if load64(p + SW_PH) == 2 || st_ph < k {
        return st_use(bufaddr(st_buf), st_ph);
    }
    return st_tab[2] * 2;
}

// a session's park table (SQ)
session StJob {
    -> StLive by st_on;
    StLive -> by st_park;
    parks st_job;
}
var st_job: [u64; 4];
fn st_on(k: u64) -> StLive {
    return k;
}
fn st_park(s: u64, t: StLive) -> u64 {
    st_job[s & 3] = t;
    return 0;
}

fn main() -> u64 {
    st_park(0, st_on(1));
    return st_use(0, 0);
}
