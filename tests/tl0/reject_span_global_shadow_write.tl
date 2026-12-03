// expect: error error 65 line 18
// A real unproven write to an @span global, with no shadowing local or
// parameter in scope, is still rejected with error 65 even when other
// scopes shadow the name.
@span(64) var wb: u64;

fn shadow_param(wb: u64) -> u64 {
    wb = 7;
    return wb;
}

fn bad_write(a: u64) -> u64 {
    if a == 0 {
        let wb = 1;
        wb = 2;
    }
    // wb is no longer shadowed here: this writes the @span global.
    wb = 3;
    return 0;
}

fn main() -> u64 {
    shadow_param(1);
    return bad_write(0);
}
