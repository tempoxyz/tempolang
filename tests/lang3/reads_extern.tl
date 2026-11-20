// lang3: a read obligation names storage, not an extern (parse error).
ledger reads_extern;

state counter: u256;
extern pre_t2: bool;

reads lookup: pre_t2 in f when counter == 0;

op f(id: u64) {
    require id < counter else NotFound;
}
