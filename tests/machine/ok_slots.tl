// Runs: exit 0. One machine per slot of a global array (a peer table):
// each slot's state is followed by its index's name, guarded before the
// store; a store through a literal index; a reset (* -> Free) from every
// state in a loop that stores every slot.
machine Peer {
    Free, Dialing, Live, Closing;
    Free -> Dialing;
    Dialing -> Live | Closing;
    Live -> Closing;
    * -> Free;
}
var pr_st: [Peer; 16];
var pr_n: u64;
fn pr_dial(i: u64) -> u64 {
    if i >= 16 || pr_st[i] != Peer.Free {
        return 1;
    }
    pr_st[i] = Peer.Dialing;
    return 0;
}
fn pr_up(i: u64) -> u64 {
    if i < 16 && pr_st[i] == Peer.Dialing {
        pr_st[i] = Peer.Live;
        pr_n = pr_n + 1;
        return 0;
    }
    return 1;
}
fn pr_close(i: u64) -> u64 {
    if i >= 16 {
        return 1;
    }
    match pr_st[i] {
        Peer.Dialing | Peer.Live => {
            pr_st[i] = Peer.Closing;
        }
        _ => {
            return 1;
        }
    }
    return 0;
}
fn pr_first() -> u64 {
    if pr_st[0] == Peer.Free {
        pr_st[0] = Peer.Dialing;
    }
    return 0;
}
fn pr_reset() -> u64 {
    let i = 0;
    while i < 16 fuel 16 {
        pr_st[i] = Peer.Free;
        i = i + 1;
    }
    pr_n = 0;
    return 0;
}
fn main() -> u64 {
    if pr_dial(3) != 0 || pr_up(3) != 0 || pr_close(3) != 0 {
        return 1;
    }
    if pr_close(4) == 0 {
        return 2;
    }
    pr_first();
    pr_reset();
    if pr_st[3] != Peer.Free || pr_st[0] != Peer.Free {
        return 3;
    }
    return 0;
}
@legacy;
