// A walk's writes past what the interpreter's journal once held (16,384):
// interp.tl journals a cell's first write of an op (jput) and grows the
// journal with the op's cells, so a long walk ends ok and a rollback op that
// reverts after one puts every cell back. count walks n links of a scalar
// NEXT that points at the cursor itself, two writes a link; mark walks n
// fresh cursors (v, v + 1, ...), a fresh cell each, and at its last link
// reverts when keep is 0.
ledger walk_journal;

state cnt: u256;
state link_next: u128;
state head: u128;
state seen: map[u128] u256;

op set_head(h: u128) {
    head = h;
}

op count(n: u256) {
    cnt = 0;
    walk v from head next link_next {
        if cnt < n {
            cnt += 1;
            link_next = v;
        } else {
            link_next = 0;
        }
    }
}

op mark(n: u256, keep: u64) rollback {
    cnt = 0;
    walk v from head next link_next {
        if cnt < n && v < 340282366920938463463374607431768211455 {
            cnt += 1;
            seen[v] = cnt;
            link_next = v + 1;
        } else {
            require keep > 0 else Undone;
            link_next = 0;
        }
    }
}
