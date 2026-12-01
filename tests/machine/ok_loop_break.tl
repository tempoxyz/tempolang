// Runs: exit 0. A loop's head holds what enters it joined with what its
// body's end and continues bring back, to a fixed point; a store followed
// by break reaches only the loop's exit. scan's head stays Idle (Idle ->
// Want once, then break); flip's body goes Idle -> Want -> Idle, so its
// head stays Idle without a Want -> Want edge; past a while c, the
// states where c fails.
machine Req {
    Idle, Want, Sent;
    Idle -> Want;
    Want -> Sent | Idle;
    Sent -> Idle;
}
var rq: Req;
var rq_h: u64;
fn scan(n: u64) -> u64 {
    if rq != Req.Idle {
        return 0;
    }
    let i = 0;
    while i < n fuel 16 {
        if i == 3 {
            rq_h = i;
            rq = Req.Want;
            break;
        }
        i = i + 1;
    }
    if rq == Req.Want {
        rq = Req.Sent;
    }
    return 0;
}
fn flip(n: u64) -> u64 {
    if rq != Req.Idle {
        return 0;
    }
    let i = 0;
    while i < n fuel 16 {
        i = i + 1;
        rq = Req.Want;
        if i == 2 {
            rq = Req.Idle;
            continue;
        }
        rq = Req.Idle;
    }
    return 0;
}
fn drain(n: u64) -> u64 {
    let i = 0;
    while rq != Req.Idle && i < n fuel 16 {
        if rq == Req.Sent {
            rq = Req.Idle;
        } else {
            rq = Req.Idle;
        }
        i = i + 1;
    }
    return 0;
}
fn main() -> u64 {
    scan(8);
    if rq != Req.Sent || rq_h != 3 {
        return 1;
    }
    drain(4);
    flip(5);
    if rq != Req.Idle {
        return 1;
    }
    return 0;
}
@legacy;
