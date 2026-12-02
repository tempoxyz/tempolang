// The same program as ok_bytes_value.tl with u64 flags of the same values:
// both build to the same ELF (scripts/test.sh compares them with cmp).
const MD_OFF = 0;
const MD_ON = 1;
var md_a: u64;
var md_b: u64;
fn md_get() -> u64 {
    return md_a;
}
fn md_both(x: u64) -> u64 {
    return md_a == MD_ON && x != 0;
}
fn main() -> u64 {
    let was = md_b == MD_ON || md_a == MD_OFF;
    if md_a == MD_OFF {
        md_a = MD_ON;
    }
    if md_b == MD_OFF {
        md_b = md_a;
    }
    let k = md_b;
    md_b = MD_OFF;
    if k != MD_ON || md_get() != MD_ON || md_both(2) != 1 || was != 1 {
        return 1;
    }
    return 0;
}
@legacy;
