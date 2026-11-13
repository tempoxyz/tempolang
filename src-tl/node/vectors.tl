// Vector input for node drivers: the whole of stdin in inb, and readers for
// the lines src-tl/node/fetch.sh writes ("B <number> <hash> <ntx>",
// "T <tx hash>", "R <raw block hex>"), plus numbered output words.

const IN_CAP = 268435456;
var inb: [u8; IN_CAP];
var in_len: u64;
var ip: u64;
var in_trunc: u64;   // read_in hit IN_CAP and dropped the input's tail

var raw: u64;      // arena: decoded raw block
var tmp: u64;      // arena: scratch hash outputs
var bh: u64;       // arena: expected block hash
var txh: u64;      // arena: expected tx hashes (32 each)
const MAX_TX = 65536;
// Raw block buffer (tl0's arena is 16 GiB from selfhost3 9d9e9b8, so the
// node drivers keep half the input buffer again, as before the 1 GiB squeeze).
const RAW_CAP = 134217728;

fn read_in() -> u64 {
    while 1 fuel 268435457 {
        let r = read(0, inb, in_len, IN_CAP - in_len);
        if r == 0 {
            break;
        }
        in_len = in_len + r;
        if in_len == IN_CAP {
            // Input larger than the buffer: keep the complete lines read so
            // far and drop the rest (in_trunc tells the driver).
            cap_hit(CAP_INPUT);
            in_trunc = 1;
            while in_len > 0 && inb[in_len - 1] != '\n' fuel IN_CAP {
                in_len = in_len - 1;
            }
            break;
        }
    }
    return 0;
}

fn skip_sp() -> u64 {
    while ip < in_len && (inb[ip] == ' ' || inb[ip] == '\n' || inb[ip] == '\r') fuel IN_CAP {
        ip = ip + 1;
    }
    return 0;
}

fn get_dec() -> u64 {
    skip_sp();
    let v = 0;
    while ip < in_len && inb[ip] >= '0' && inb[ip] <= '9' fuel 21 {
        v = v * 10 + (inb[ip] - '0');
        ip = ip + 1;
    }
    return v;
}

// Hex token into dst; returns its byte count. Accepts an optional 0x.
fn get_hex(dst: u64) -> u64 {
    skip_sp();
    if ip + 1 < in_len && inb[ip] == '0' && inb[ip + 1] == 'x' {
        ip = ip + 2;
    }
    let s = ip;
    while ip < in_len && inb[ip] != ' ' && inb[ip] != '\n' fuel IN_CAP {
        ip = ip + 1;
    }
    let n = 0;
    let k = s;
    while k < ip fuel IN_CAP {
        let h = hex_val(inb[k]);
        let l = hex_val(inb[k + 1]);
        if h > 15 || l > 15 {
            exit(5);
        }
        store8(dst + n, h * 16 + l);
        n = n + 1;
        k = k + 2;
    }
    return n;
}

fn get_tag() -> u64 {
    skip_sp();
    if ip >= in_len {
        return 0;
    }
    let c = inb[ip];
    ip = ip + 1;
    return c;
}

// Output words, numbered by position: put_lbl(k) prints word k.
var lbl: [u8; 128] = "blocks decoded identical hash_ok ctx txs tx_hash_ok fail dec tail bytes hash ntx txh type ";

fn put_lbl(k: u64) -> u64 {
    let i = 0;
    while k > 0 fuel 128 {
        if lbl[i] == ' ' {
            k = k - 1;
        }
        i = i + 1;
    }
    while lbl[i] != ' ' fuel 128 {
        put(lbl[i]);
        i = i + 1;
    }
    return 0;
}


// Skips the rest of the current line (vector lines a driver does not use).
fn skip_line() -> u64 {
    while ip < in_len && inb[ip] != '\n' fuel IN_CAP {
        ip = ip + 1;
    }
    return 0;
}
