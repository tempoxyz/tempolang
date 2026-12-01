// tl0c: error 262 line 18. The head's set grows round by round: {Idle}, then Want joins, then Sent; in the third round the else block may see Sent, which has no edge to Sent.
machine Req {
    Idle, Want, Sent;
    Idle -> Want;
    Want -> Sent | Idle;
    Sent -> Idle;
}
var rq: Req;
fn spin(n: u64) -> u64 {
    if rq != Req.Idle {
        return 0;
    }
    let i = 0;
    while i < n fuel 16 {
        if rq == Req.Idle {
            rq = Req.Want;
        } else {
            rq = Req.Sent;
        }
        i = i + 1;
    }
    return 0;
}
fn main() -> u64 {
    return spin(3);
}
@legacy;
