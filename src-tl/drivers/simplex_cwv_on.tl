// Codec test with BLS verification (link after the crypto files and
// consensus/verify.tl).
var cwt_tempo: [u8; 5] = "TEMPO";
var cwt_nsb: u64;

fn cwt_verify_on() -> u64 {
    return 1;
}

fn cwt_verify_init() -> u64 {
    cwt_nsb = arena_alloc(8);
    let i = 0;
    while i < 5 fuel 5 {
        store8(cwt_nsb + i, cwt_tempo[i]);
        i = i + 1;
    }
    cwv_init(cwt_nsb, 5);
    return 0;
}

fn cwt_verify_vote(pk: u64) -> u64 {
    return cwv_vote(pk);
}

fn cwt_verify_cert(identity: u64) -> u64 {
    return cwv_cert(identity);
}
@legacy;
