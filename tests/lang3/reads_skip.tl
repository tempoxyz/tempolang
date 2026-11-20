// lang3: a read obligation's reject. The op skips the counter on the
// else of an id >= 2 check, a path on which kind[id] == 0 still holds
// (#670's shape): error[reads].
ledger reads_skip;

state counter: u256;
state kind: map[u64] u256;

reads lookup: counter in f when kind[id] == 0;

op f(id: u64) {
    if kind[id] == 0 && id >= 2 {
        require id < counter else NotFound;
    }
    kind[id] = 1;
}
