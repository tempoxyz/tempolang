#!/usr/bin/env python3
"""WebAuthn vector generator for tests/crypto/webauthn/run.sh (vectors only).

usage: gen_vectors.py OUTFILE [N_RANDOM] [SEED]

Writes lines for src-tl/crypto/drivers/p256.tl:
  D <webauthn_data> <hash> <reason> <digest|->   rule checks (wa_digest)
  W <webauthn_data> <hash> <r> <s> <x> <y> <0|2>  end to end (webauthn_verify)

Reasons follow verify_webauthn_data_internal in tempoxyz/tempo
crates/primitives/src/transaction/tt_signature.rs: 1 shorter than 37 + 32
bytes, 2 neither UP nor UV, 3 AT set, 4 ED set, 5 clientDataJSON rejected by
serde_json (1.0.151) as struct { type: &str, challenge: &str }, 6 type is not
"webauthn.get", 7 challenge is not base64url(hash) unpadded. The JSON cases
below are labelled by hand from serde_json's source (de.rs ignore_value,
deserialize_struct, end_seq/end_map; read.rs parse_str/ignore_str); Python's
json module is not used as an oracle because it accepts what serde rejects.
Signatures come from 'cryptography' (low-s normalized as Tempo signers do).
"""
import base64, hashlib, os, random, sys
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec, utils

N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551
HERE = os.path.dirname(os.path.abspath(__file__))

# (clientDataJSON template, reason). {C} is the right challenge, {T} the
# right type. Bytes, so raw non-UTF-8 can be expressed.
OK = b'{"type":"{T}","challenge":"{C}"}'
JSON_CASES = [
    (OK, 0),
    (b'{"type":"{T}","challenge":"{C}","origin":"https://wallet.tempo.xyz","crossOrigin":false}', 0),
    (b'{"challenge":"{C}","type":"{T}"}', 0),
    (b' \t\n\r{ "type" :\t"{T}" ,\r\n "challenge" : "{C}" } \n\t\r ', 0),
    (b'["{T}","{C}"]', 0),
    (b' [ "{T}" ,\n "{C}" ] ', 0),
    (b'{"t\\u0079pe":"{T}","challenge":"{C}"}', 0),
    (b'{"\\u0074\\u0079\\u0070\\u0065":"{T}","ch\\u0061llenge":"{C}"}', 0),
    (b'{"type":"{T}","x":[1,-0.5e+3,{"a":[true,false,null,{}]},[],"s\\"\\\\\\/\\b\\f\\n\\r\\t\\u00e9"],"challenge":"{C}"}', 0),
    (b'{"type":"{T}","x":"\\ud800","challenge":"{C}"}', 0),
    (b'{"type":"{T}","x":"\\udc00\\ud800z","challenge":"{C}"}', 0),
    (b'{"type":"{T}","x":"\xff\xfe\xc0\x80","challenge":"{C}"}', 0),
    (b'{"type":"{T}","x":{"\xff":1,"\\ud800":2},"challenge":"{C}"}', 0),
    (b'{"a":1,"a":2,"type":"{T}","challenge":"{C}","a":3}', 0),
    (b'{"":0,"type":"{T}","challenge":"{C}"}', 0),
    (b'{"type":"{T}","x":1E+5,"y":-0,"z":0.0e-0,"w":123456789012345678901234567890e999999,"challenge":"{C}"}', 0),
    (b'{"type":"{T}","\\ud83d\\ude00":1,"challenge":"{C}"}', 0),
    (b'{"type":"{T}","\xc3\xa9\xe2\x82\xac\xf0\x9f\x98\x80\xf4\x8f\xbf\xbf":1,"challenge":"{C}"}', 0),
    (b'{"type":"{T}","x":' + b'[' * 600 + b']' * 600 + b',"challenge":"{C}"}', 0),
    (b'{"type":"{T}","x":"\x7f","challenge":"{C}"}', 0),
    (b'{"type":"{T}","challenge":"{C}","Type":"webauthn.create"}', 0),
    (b'{"Type":"{T}","challenge":"{C}"}', 5),
    (b'{}', 5),
    (b'[]', 5),
    (b'["{T}"]', 5),
    (b'["{T}","{C}","x"]', 5),
    (b'["{T}","{C}",]', 5),
    (b'["{T}" "{C}"]', 5),
    (b'[{"type":"{T}"},"{C}"]', 5),
    (b'["webauthn\\u002eget","{C}"]', 5),
    (b'{"type":"{T}","type":"{T}","challenge":"{C}"}', 5),
    (b'{"type":"{T}","challenge":"{C}","challenge":"{C}"}', 5),
    (b'{"type":"{T}","challenge":"{C}","t\\u0079pe":"x"}', 5),
    (b'{"type":"webauthn\\u002eget","challenge":"{C}"}', 5),
    (b'{"type":"{T}","challenge":"{C}\\u0041"}', 5),
    (b'{"type":"{T}","challenge":"\\/{C}"}', 5),
    (b'{"type":"{T}"}', 5),
    (b'{"challenge":"{C}"}', 5),
    (b'{"type":null,"challenge":"{C}"}', 5),
    (b'{"type":1,"challenge":"{C}"}', 5),
    (b'{"type":["{T}"],"challenge":"{C}"}', 5),
    (b'{"type":"{T}","challenge":"{C}",}', 5),
    (b'{"type":"{T}","challenge":"{C}"}x', 5),
    (b'{"type":"{T}","challenge":"{C}"}}', 5),
    (b'{"type":"{T}","challenge":"{C}"}{}', 5),
    (b'{"type":"{T}","challenge":"{C}"', 5),
    (b'{"type":"{T}" "challenge":"{C}"}', 5),
    (b'{"type":"{T}","challenge" "{C}"}', 5),
    (b'{,"type":"{T}","challenge":"{C}"}', 5),
    (b'{type:"{T}","challenge":"{C}"}', 5),
    (b"{'type':'{T}','challenge':'{C}'}", 5),
    (b'{"type":"{T}","x":01,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":1.,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":.5,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":-,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":1e,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":1e+,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":+1,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":0x10,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":NaN,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":Infinity,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":tru,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":True,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":nul,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":"a\x01b","challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":"a\tb","challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":"\\x","challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":"\\u12","challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":"\\u12G4","challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":"\\U0041","challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":[1,],"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":[1 2],"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":{"a"},"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":{"a":1,},"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":{1:1},"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":[,1],"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","x":' + b'[' * 600 + b']' * 599 + b',"challenge":"{C}"}', 5),
    (b'{"type":"{T}","\\ud800":1,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","\\udc00":1,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","\\ud800\\u0041":1,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","\\ud800x":1,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","\\ud800\\n":1,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","\xff":1,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","\xc0\x80":1,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","\xed\xa0\x80":1,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","\xf4\x90\x80\x80":1,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","\xe2\x82":1,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","\xe2\x82\\u0041":1,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","\x80":1,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","\xf5\x80\x80\x80":1,"challenge":"{C}"}', 5),
    (b'{"type":"{T}","a\x1fb":1,"challenge":"{C}"}', 5),
    (b'"{T}{C}"', 5),
    (b'null', 5),
    (b'1', 5),
    (b'\xef\xbb\xbf{"type":"{T}","challenge":"{C}"}', 5),
    (b'\x0c{"type":"{T}","challenge":"{C}"}', 5),
    (b'{"type":"{T}","challenge":"{C}"}\x0b', 5),
    (b'{"type":"{T}","challenge":"{C}"}\x00', 5),
    (b'{"type":"{T}",/*c*/"challenge":"{C}"}', 5),
    (b'{}' + b' ' * 40, 5),
    (b' ' * 40 + b'[]', 5),
    (b'null' + b' ' * 40, 5),
    (b'1' + b' ' * 40, 5),
    (b'["{T}"]' + b' ' * 40, 5),
    (b'"' + b'a' * 40 + b'"', 5),
    (b'{"type":"webauthn.create","challenge":"{C}"}', 6),
    (b'{"type":"webauthn.get ","challenge":"{C}"}', 6),
    (b'{"type":"","challenge":"{C}"}', 6),
    (b'["WEBAUTHN.GET","{C}"]', 6),
    (b'{"type":"{T}","challenge":"{C}="}', 7),
    (b'{"type":"{T}","challenge":""}', 7),
    (b'{"type":"{T}","challenge":"{S}"}', 7),
    (b'{"type":"{T}","challenge":"{X}"}', 7),
    (b'{"type":"{T}","challenge":"{H}"}', 7),
]

FLAG_CASES = [(0x01, 0), (0x04, 0), (0x05, 0), (0x1d, 0), (0x3f, 0), (0x00, 2),
              (0x02, 2), (0x3a, 2), (0x41, 3), (0x45, 3), (0xc5, 3), (0x81, 4),
              (0x84, 4), (0xbf, 4)]


def b64u(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=")


def build(tpl, h, rng):
    c = b64u(h)
    std = base64.b64encode(h).rstrip(b"=")
    if std == c:  # make the std-alphabet case differ from base64url
        std = c[:-1] + (b"A" if c[-1:] != b"A" else b"B")
    other = b64u(bytes(32 - 1) + bytes([h[31] ^ 1]))
    return (tpl.replace(b"{T}", b"webauthn.get").replace(b"{C}", c)
            .replace(b"{S}", std).replace(b"{X}", other).replace(b"{H}", h.hex().encode()))


def auth_data(rng, flags):
    return rng.randbytes(32) + bytes([flags]) + rng.randbytes(4)


def digest(ad, cdj):
    return hashlib.sha256(ad + hashlib.sha256(cdj).digest()).digest()


def sign(key, d):
    r, s = utils.decode_dss_signature(key.sign(d, ec.ECDSA(utils.Prehashed(hashes.SHA256()))))
    return r, (s if s <= N // 2 else N - s)


def wline(wa, h, r, s, x, y, exp):
    return "W %s %s %064x %064x %064x %064x %d" % (wa.hex() or "-", h.hex(), r, s, x, y, exp)


def main():
    path = sys.argv[1]
    nrand = int(sys.argv[2]) if len(sys.argv) > 2 else 50
    rng = random.Random(int(sys.argv[3]) if len(sys.argv) > 3 else 1)
    key = ec.derive_private_key(rng.randrange(1, N), ec.SECP256R1())
    pn = key.public_key().public_numbers()
    out = []
    # Rule checks on the digest step.
    for i, (tpl, reason) in enumerate(JSON_CASES):
        h = rng.randbytes(32)
        ad = auth_data(rng, 0x05)
        cdj = build(tpl, h, rng)
        wa = ad + cdj
        if len(wa) < 69:
            reason = 1   # the length check comes before JSON
        dg = digest(ad, cdj).hex() if reason == 0 else "-"
        out.append("D %s %s %d %s" % (wa.hex(), h.hex(), reason, dg))
        if reason == 0 or i % 4 == 0:
            r, s = sign(key, digest(ad, cdj))
            out.append(wline(wa, h, r, s, pn.x, pn.y, 0 if reason == 0 else 2))
    for flags, reason in FLAG_CASES:
        h = rng.randbytes(32)
        ad = auth_data(rng, flags)
        cdj = build(OK, h, rng)
        out.append("D %s %s %d %s" % ((ad + cdj).hex(), h.hex(), reason,
                                       digest(ad, cdj).hex() if reason == 0 else "-"))
    # Length: 68 bytes is short even with a parseable tail; 69 reaches JSON.
    h = rng.randbytes(32)
    out.append("D %s %s 1 -" % ((auth_data(rng, 5) + b'{' + b' ' * 29 + b'}').hex(), h.hex()))
    out.append("D %s %s 5 -" % ((auth_data(rng, 5) + b'{' + b' ' * 30 + b'}').hex(), h.hex()))
    out.append("D %s %s 1 -" % (auth_data(rng, 5).hex(), h.hex()))
    out.append("D - %s 1 -" % h.hex())
    # End to end with random keys and invalid variants.
    for i in range(nrand):
        k = ec.derive_private_key(rng.randrange(1, N), ec.SECP256R1())
        q = k.public_key().public_numbers()
        h = rng.randbytes(32)
        ad = auth_data(rng, rng.choice([1, 4, 5, 0x1d]))
        cdj = build(JSON_CASES[i % 2][0], h, rng)
        wa = ad + cdj
        d = digest(ad, cdj)
        r, s = sign(k, d)
        out.append(wline(wa, h, r, s, q.x, q.y, 0))
        v = i % 6
        if v == 0:
            out.append(wline(wa, h, r, N - s, q.x, q.y, 2))
        elif v == 1:
            out.append(wline(wa, bytes([h[0] ^ 1]) + h[1:], r, s, q.x, q.y, 2))
        elif v == 2:
            bad = bytearray(wa)
            bad[rng.randrange(33, 37)] ^= 0x10   # signCount: still parses, digest changes
            out.append(wline(bytes(bad), h, r, s, q.x, q.y, 2))
        elif v == 3:
            out.append(wline(wa + b" ", h, r, s, q.x, q.y, 2))   # JSON ok, digest changes
        elif v == 4:
            out.append(wline(wa, h, r, s, q.x, (q.y + 1) % (2**256 - 2**224 + 2**192 + 2**96 - 1), 2))
        else:
            out.append(wline(wa, h, (r + 1) % N, s, q.x, q.y, 2))
    # Real Tempo WebAuthn approvals (mainnet/testnet vectors), plus a wrong hash.
    for ln in open(os.path.join(HERE, "tempo_txs.txt")):
        f = ln.split()
        if not f or f[0] != "W":
            continue
        out.append(ln.strip())
        h = bytes.fromhex(f[2])
        f[2] = (bytes([h[0] ^ 0x80]) + h[1:]).hex()
        f[7] = "2"
        out.append(" ".join(f))
    with open(path, "w") as fo:
        fo.write("\n".join(out) + "\n")
    print("webauthn vectors: %d" % len(out))


main()
