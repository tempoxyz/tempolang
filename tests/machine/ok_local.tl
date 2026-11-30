// Runs: exit 0. Machine places that are locals and parameters: a local
// starts in the state it is given, a parameter in any state; a while
// loop that stores the local starts each round in any state, so the loop
// guards its store.
machine Step {
    Start, Run, Done;
    Start -> Run;
    Run -> Run | Done;
}
fn walk(n: u64) -> u64 {
    let s: Step = Step.Start;
    s = Step.Run;
    let i = 0;
    while i < n && s != Step.Done fuel 64 {
        if s == Step.Run && i == 5 {
            s = Step.Done;
        } else if s == Step.Run {
            s = Step.Run;
        }
        i = i + 1;
    }
    if s == Step.Done {
        return i;
    }
    return 0;
}
fn finish(s: Step) -> u64 {
    if s == Step.Done {
        return 1;
    }
    let t: Step = Step.Start;
    if s == Step.Run {
        t = Step.Run;
        t = Step.Done;
    }
    if t == Step.Done {
        return 2;
    }
    return 0;
}
fn main() -> u64 {
    if walk(10) != 6 {
        return 1;
    }
    if finish(Step.Done) != 1 || finish(Step.Run) != 2 || finish(Step.Start) != 0 {
        return 2;
    }
    return 0;
}
@legacy;
