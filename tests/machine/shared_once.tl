// The first file of a two-file build (scripts/test.sh, tests/machine): a
// set-once machine in a file every program shares, as rt.tl would hold it.
machine Once {
    Unset, Ready;
    Unset -> Ready;
    Ready -> Ready;
}
var rt_once: Once;
