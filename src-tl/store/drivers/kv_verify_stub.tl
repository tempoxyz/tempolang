// kv_verify_stub.tl: kv_dst.sh links this when kv.tl has no kv_verify()
// (the store's own invariant check, 0 = ok).

fn kv_verify() -> u64 {
    return 0;
}
@legacy;
