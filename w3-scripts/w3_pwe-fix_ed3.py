
p='/home/hand/wt/pwe-fix/src-tl/node/state_disk3_fx.tl'
s=open(p).read()
anchor='''// The worker's reader slot armed and parked through its fork: 1, else 0.
fn d3b_pre() -> u64 {'''
assert anchor in s
s=s.replace(anchor,'''// TL_D3_PWPIN=1 (off by default): the worker and the validator each on a
// CPU of its own, when their mask holds two or more: the validator onto
// the mask's first CPU once the worker forked (d3b_forked), the worker
// onto its second (d3b_loop's start, after ly_child), so neither shares
// or trades a core with the other (lib/layout.tl ly_pin_nth). The node's
// other processes still float.
machine D3bPin {
    Unread, Off, On;
    Unread -> Off | On;
}
var d3b_pin: D3bPin;
var d3b_kpin: [u8; 16] = "TL_D3_PWPIN=";

// 1 when TL_D3_PWPIN=1 (read once, before the fork: the worker has its
// parent's answer).
fn d3b_pin_on() -> u64 {
    if d3b_pin == D3bPin.Unread {
        d3b_pin = D3bPin.Off;
        if imp_env(bufaddr(d3b_kpin), 12, 0) == 1 {
            d3b_pin = D3bPin.On;
        }
    }
    if d3b_pin == D3bPin.On {
        return 1;
    }
    return 0;
}

'''+anchor,1)
old='''    d3w_park(a, 0);
    d3q_pre();                                 // TL_D3_PWSEL's region and replica (node/state_disk3_pws.tl)'''
assert old in s
s=s.replace(old,'''    d3w_park(a, 0);
    d3b_pin_on();                              // (read before the fork)
    d3q_pre();                                 // TL_D3_PWSEL's region and replica (node/state_disk3_pws.tl)''',1)
old='''    d3w_park(a, pid);
    d3b_v[1] = pid;'''
assert old in s
s=s.replace(old,'''    d3w_park(a, pid);
    if d3b_pin_on() == 1 {
        ly_pin_nth(0, 0, 2);
    }
    d3b_v[1] = pid;''',1)
old='''fn d3b_loop() -> u64 {
    imp_bp_on = 0;
'''
assert old in s
s=s.replace(old,'''fn d3b_loop() -> u64 {
    imp_bp_on = 0;
    if d3b_pin_on() == 1 {
        ly_pin_nth(0, 1, 2);
    }
''',1)
open(p,'w').write(s)
