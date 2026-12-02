// Runs: exit 0. A place given another place of the same machine (a global,
// a slot): the store is legal when every state the source may hold there
// has an edge from every state the place may hold, and the place then
// holds the source's states, so blk below is Set where its @state needs it.
machine Flag {
    Clear, Set;
    Clear -> Set;
    * -> Clear;
}
var early: Flag;
var blk: Flag;
var tab: [Flag; 4];
@state(blk, Flag.Set)
fn blk_set_only() -> u64 {
    return 1;
}
fn main() -> u64 {
    if blk == Flag.Clear {
        blk = early;
    }
    if blk != Flag.Clear {
        return 1;
    }
    early = Flag.Clear;
    if early == Flag.Clear {
        early = Flag.Set;
    }
    if early == Flag.Set && blk == Flag.Clear {
        blk = early;
        if blk_set_only() != 1 {
            return 2;
        }
    }
    let i = 2;
    if tab[i] == Flag.Clear {
        tab[i] = blk;
    }
    if tab[1] == Flag.Clear {
        tab[1] = tab[i];
    }
    if tab[1] != Flag.Set {
        return 3;
    }
    return 0;
}
@legacy;
