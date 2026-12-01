
def rep(p,a,b):
    s=open(p).read(); assert s.count(a)==1,(p,s.count(a),a[:70]); open(p,'w').write(s.replace(a,b))
r3='src-tl/node/state_disk3_r3.tl'
rep(r3,'var d3s_k_ep: [u8; 16] = "TL_D3_R3_EPOCH=";\n','''var d3s_k_ep: [u8; 16] = "TL_D3_R3_EPOCH=";
// TL_D3S_SDEFER (default 0; 1 on): a slot written on L (d3s_sput) is
// queued, not streamed to r3 at once; the block's queue streams at the
// close (d3s_post, d3_xe_close), each slot's value then, before r3_close.
// A slot written twice streams its final value twice (as the live path
// streams each write). A queue that outlives its path (the top moved: an
// undo or a fork switch) is dropped, since d3s_sync then streams the path
// from the table; a full one streams at once. L's per-put r3 stream was
// 0.35 us/tx at 10 GiB (docs/REAL_STATE.md).
var d3s_k_sdef: [u8; 16] = "TL_D3S_SDEFER=";
var d3s_sdefer: u64;
const D3S_DQN = 262144;
var d3s_dq: [u64; 262144];
@range(262145) var d3s_ndq: u64;
var d3s_dqtop: u64;               // the top the queue was made on
var d3s_n_dqf: u64;               // queued slots streamed at a close, dropped, early flushes
var d3s_n_dqd: u64;
var d3s_n_dqe: u64;
''')
rep(r3,'''    d3s_epoch = d3s_env(bufaddr(d3s_k_ep), 15, n, 256);
''','''    d3s_epoch = d3s_env(bufaddr(d3s_k_ep), 15, n, 256);
    d3s_sdefer = d3s_env(bufaddr(d3s_k_sdef), 14, n, 0);
''')
rep(r3,'''    let rc = v3t_sput(v3t_own(D3Site.Sput), s, val);
    if d3s_live() == 1 {
        d3s_slot_e(s);
    }
    return rc;
}''','''    let rc = v3t_sput(v3t_own(D3Site.Sput), s, val);
    if d3s_live() == 1 {
        if d3s_sdefer == 1 {
            d3s_dq_add(s);
        } else {
            d3s_slot_e(s);
        }
    }
    return rc;
}

// Slot entry s queued for the close (TL_D3S_SDEFER): a queue of another
// top is dropped first; a full one streams now.
fn d3s_dq_add(s: u64) -> u64 {
    let top = d3_top();
    if d3s_ndq > 0 && d3s_dqtop != top {
        d3s_n_dqd = wadd(d3s_n_dqd, d3s_ndq);
        d3s_ndq = 0;
    }
    if d3s_ndq >= D3S_DQN {
        d3s_n_dqe = wadd(d3s_n_dqe, 1);
        d3s_dq_close();
    }
    if d3s_ndq < D3S_DQN {
        d3s_dq[d3s_ndq] = s;
        d3s_ndq = d3s_ndq + 1;
        d3s_dqtop = top;
    }
    return 0;
}

// The queue streamed (its path still the one r3 follows) or dropped.
fn d3s_dq_close() -> u64 {
    let n = d3s_ndq;
    d3s_ndq = 0;
    if n == 0 {
        return 0;
    }
    if d3s_dqtop != d3_top() || d3s_top != d3s_dqtop {
        d3s_n_dqd = wadd(d3s_n_dqd, n);
        return 0;
    }
    let i = 0;
    while i < n && i < D3S_DQN fuel D3S_DQN {
        d3s_slot_e(d3s_dq[i]);
        i = i + 1;
    }
    d3s_n_dqf = wadd(d3s_n_dqf, n);
    return 0;
}

// Counters: 0 queued slots streamed at a close, 1 dropped, 2 early flushes.
@total fn d3s_dq_stat(i: u64) -> u64 {
    if i == 0 {
        return d3s_n_dqf;
    }
    if i == 1 {
        return d3s_n_dqd;
    }
    return d3s_n_dqe;
}''')
rep(r3,'''    d3s_sync();
    d3s_pt0 = r3s_now();''','''    d3s_dq_close();
    d3s_sync();
    d3s_pt0 = r3s_now();''')
xe='src-tl/node/state_disk3_xe.tl'
rep(xe,'''    let bn = d3s_bn;
    r3_close(r3_prod(D3sProd.Close), bn);
    d3s_bn = wadd(bn, 1);''','''    let bn = d3s_bn;
    d3s_dq_close();
    r3_close(r3_prod(D3sProd.Close), bn);
    d3s_bn = wadd(bn, 1);''')
