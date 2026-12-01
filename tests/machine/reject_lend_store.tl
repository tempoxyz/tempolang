// tl0c: error 263 line 17. A place lent to a function that stores its parameter: the callee would hold a copy it changes, so the pass is a read as a value.
machine Req {
    Idle, Want, Sent;
    Idle -> Want;
    Want -> Sent | Idle;
    Sent -> Idle;
}
var rq: Req;
fn rq_next(r: Req) -> u64 {
    if r == Req.Idle {
        r = Req.Want;
        return 1;
    }
    return 0;
}
fn main() -> u64 {
    return rq_next(rq);
}
@legacy;
