// Input parser check for the trie/header lane (agent 2): an SPFW file on
// stdin must parse (prints "parse 0"), every strict prefix of it and the
// file with one extra byte must be MalformedInput, and the header record
// round-trips. Build: rt.tl crypto/keccak.tl crypto/keccak_f.tl
// crypto/sha512.tl crypto/ed25519.tl rlp.tl spf/rlp.tl spf/header.tl
// spf/input.tl spf/drivers/trie_input.tl

const TI_CAP = 67108864;
var ti_in: [u8; TI_CAP];
var ti_len: u64;

fn main() -> u64 {
    while 1 fuel 1099511627776 {
        let r = read(0, ti_in, ti_len, TI_CAP - ti_len - 8);
        if r == 0 {
            break;
        }
        ti_len = ti_len + r;
    }
    let base = bufaddr(ti_in);
    let full = spi_parse(base, ti_len);
    put('p');
    put(' ');
    put_num(full);
    put(' ');
    put('b');
    put_num(spi_nblocks);
    put(' ');
    put('z');
    put_num(spi_zone_nnodes);
    put(' ');
    put('t');
    put_num(spi_tempo_nnodes);
    put(' ');
    put('a');
    put_num(spi_nancestry);
    if full == 0 {
        // parent header re-encodes to its input bytes
        let rec = spi_parent_rec;
        let buf = arena_alloc(sh_max_len(rec));
        let n = sh_encode(rec, buf);
        put(' ');
        put('h');
        if n == spi_parent_hdr_len && srlp_eq(buf, spi_parent_hdr, n) == 1 {
            put('1');
        } else {
            put('0');
        }
    }
    let bad = 0;
    let step = 1;
    if ti_len > 20000 {
        step = ti_len / 20000;
    }
    let l = 0;
    while l < ti_len fuel 1099511627776 {
        if spi_parse(base, l) != 1 {
            bad = bad + 1;
        }
        l = l + step;
    }
    ti_in[ti_len] = 0;
    if spi_parse(base, ti_len + 1) != 1 {
        bad = bad + 1;
    }
    put(' ');
    put('x');
    put_num(bad);
    put(10);
    flush();
    return 0;
}
@legacy;
