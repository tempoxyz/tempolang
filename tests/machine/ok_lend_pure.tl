// Runs: exit 0. Lending: a place passed to a parameter of its machine's
// type whose function never stores it (it only compares or matches it, or
// lends it on): a global, a slot, a parameter lent again. The callee's
// copy is never stale, since it cannot outlive the call.
machine Req {
    Idle, Want, Sent;
    Idle -> Want;
    Want -> Sent | Idle;
    Sent -> Idle;
}
var rq: Req;
var tab: [Req; 4];
fn rq_size(r: Req) -> u64 {
    match r {
        Req.Idle => {
            return 0;
        }
        Req.Want => {
            return 32;
        }
        _ => {
            return 64;
        }
    }
    return 0;
}
fn rq_busy(r: Req) -> u64 {
    if r == Req.Idle {
        return 0;
    }
    return rq_size(r);
}
fn main() -> u64 {
    if rq != Req.Idle || tab[2] != Req.Idle || rq_busy(rq) != 0 {
        return 1;
    }
    rq = Req.Want;
    tab[2] = Req.Want;
    tab[2] = Req.Sent;
    let i = 2;
    if rq_size(rq) != 32 || rq_busy(tab[i]) != 64 || rq_busy(tab[1]) != 0 {
        return 1;
    }
    rq = Req.Sent;
    return 0;
}
@legacy;
