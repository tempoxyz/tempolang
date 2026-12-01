// Runs: exit 0. Hooks that store no machine place (a counter, a
// recursion, a call chain) leave every place's known states alone, a
// global's and a slot's: tab[i] and pp_phase keep their states across them.
machine Phase {
    Idle, Building, Sealed;
    Idle -> Building;
    Building -> Sealed | Idle;
    Sealed -> Idle;
}
var pp_phase: Phase;
var tab: [Phase; 8];
var hk_n: u64;
fn hk_count(n: u64) -> u64 {
    if n == 0 {
        return 0;
    }
    hk_n = hk_n + 1;
    return hk_count(n - 1);
}
fn hk_begin() -> u64 {
    return hk_count(2);
}
fn hk_end() -> u64 {
    hk_begin();
    return hk_count(1);
}
fn run(i: u64) -> u64 {
    if i >= 8 || tab[i] != Phase.Idle || pp_phase != Phase.Idle {
        return 1;
    }
    tab[i] = Phase.Building;
    pp_phase = Phase.Building;
    hk_begin();
    hk_end();
    tab[i] = Phase.Sealed;
    pp_phase = Phase.Sealed;
    return 0;
}
fn main() -> u64 {
    if run(3) != 0 || hk_n != 5 || tab[3] != Phase.Sealed {
        return 1;
    }
    return 0;
}
@legacy;
