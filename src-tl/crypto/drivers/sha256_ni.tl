// The sha256 test driver (drivers/sha256.tl, linked as mklibs.sh's
// sha256_lib.tl) with crypto/sha256_shani.tl's SHA-NI dispatch switched on
// (build: tlc build0 rt.tl crypto/sha256.tl crypto/x86_jit.tl
// crypto/sha256_shani.tl crypto/drivers/sha256_lib.tl
// crypto/drivers/sha256_ni.tl -o x). "x have" prints 1 when the CPU has
// the SHA extensions (else 0, and the run is the tl0 path again); other
// arguments as drivers/sha256.tl.
fn main() -> u64 {
    let ok = sha256_use_shani();
    if argc() == 2 {
        put_num(ok);
        put('\n');
        flush();
        return 0;
    }
    return sha256_drv_main();
}
@legacy;
