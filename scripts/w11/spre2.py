
def rep(p,a,b,c=1):
    s=open(p).read(); assert s.count(a)==c,(p,s.count(a),a[:70]); open(p,'w').write(s.replace(a,b))
rep('src-tl/node/state_disk3.tl','var d3_hck: [u8; 16] = "TL_D3H_CHECK=";\n','var d3_hck: [u8; 16] = "TL_D3H_CHECK=";\nvar d3_spk: [u8; 16] = "TL_D3H_SPRE=";\n')
rep('src-tl/node/state_disk3.tl','    d3h_check = d3_env_num(bufaddr(d3_hck), 13, 0, 0);\n','    d3h_check = d3_env_num(bufaddr(d3_hck), 13, 0, 0);\n    d3h_spre = d3_env_num(bufaddr(d3_spk), 12, 0, 0) & 1;\n')
hot='src-tl/node/state_disk3_hot.tl'
rep(hot,"var d3h_sh: [u8; 32];\n","var d3h_spre: u64;                  // TL_D3H_SPRE: 1 on (state_disk3.tl sb_store_load reads it)\nvar d3h_sh: [u8; 32];\n")
rep(hot,"        if xn_sp_on() == 1 {","        if d3h_spre == 1 {")
nd='src-tl/xe/xe_nst_d3.tl'
rep(nd,"""var xn_sp_k: [u8; 16] = "TL_D3H_SPRE=";
var xn_spv: XnHk;
fn xn_sp_on() -> u64 {
    if xn_spv == XnHk.Unread {
        xn_spv = XnHk.Off;
        if imp_env(bufaddr(xn_sp_k), 12, 0) == 1 {
            xn_spv = XnHk.On;
        }
    }
    if xn_spv == XnHk.On {
        return 1;
    }
    return 0;
}""","""@total fn xn_sp_on() -> u64 {
    if d3h_spre == 1 {
        return 1;
    }
    return 0;
}""")
