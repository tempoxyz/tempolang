//! Throwaway vector generator: verbatim copies of tempoxyz/zones d62366c5
//! crates/precompiles/src/{chaum_pedersen,ecies,aes_gcm}.rs functions (alloy
//! Keccak256 -> sha3::Keccak256, B256/Address -> byte arrays), same k256 /
//! aes-gcm / sha2 versions as the zones Cargo.lock.
use aes_gcm::{aead::{Aead, AeadInPlace}, Aes256Gcm, KeyInit, Nonce, Tag};
use k256::{
    elliptic_curve::{ops::Reduce, sec1::{FromEncodedPoint, ToEncodedPoint}, PrimeField},
    AffinePoint, FieldBytes, ProjectivePoint, Scalar,
};
use sha3::{Digest as _, Keccak256};

// ---------------- verbatim (chaum_pedersen.rs) ----------------
pub struct ChaumPedersenProof { pub s: [u8; 32], pub c: [u8; 32] }

fn verify(ephemeral_pub_x: &[u8; 32], ephemeral_pub_y_parity: u8, shared_secret_x: &[u8; 32], shared_secret_y_parity: u8,
          sequencer_pub_x: &[u8; 32], sequencer_pub_y_parity: u8, proof: &ChaumPedersenProof) -> bool {
    let Some(ephemeral_pub) = recover_point(ephemeral_pub_x, ephemeral_pub_y_parity) else { return false; };
    let Some(shared_secret_point) = recover_point(shared_secret_x, shared_secret_y_parity) else { return false; };
    let Some(sequencer_pub) = recover_point(sequencer_pub_x, sequencer_pub_y_parity) else { return false; };
    let s = <Scalar as Reduce<k256::U256>>::reduce_bytes(&proof.s.into());
    let c = <Scalar as Reduce<k256::U256>>::reduce_bytes(&proof.c.into());
    let r1 = ProjectivePoint::GENERATOR * s - ProjectivePoint::from(sequencer_pub) * c;
    let r2 = ProjectivePoint::from(ephemeral_pub) * s - ProjectivePoint::from(shared_secret_point) * c;
    let r1_affine = AffinePoint::from(r1);
    let r2_affine = AffinePoint::from(r2);
    let c_prime = challenge_hash(&ephemeral_pub, &sequencer_pub, &shared_secret_point, &r1_affine, &r2_affine);
    c == c_prime
}

fn recover_point(x_bytes: &[u8; 32], y_parity: u8) -> Option<AffinePoint> {
    let mut encoded = [0u8; 33];
    encoded[0] = y_parity;
    encoded[1..].copy_from_slice(x_bytes);
    let point = k256::EncodedPoint::from_bytes(encoded).ok()?;
    Option::from(AffinePoint::from_encoded_point(&point))
}

fn challenge_hash(ephemeral_pub: &AffinePoint, sequencer_pub: &AffinePoint, shared_secret: &AffinePoint,
                  r1: &AffinePoint, r2: &AffinePoint) -> Scalar {
    let g_affine = AffinePoint::from(ProjectivePoint::GENERATOR);
    let mut hasher = Keccak256::new();
    for point in [&g_affine, ephemeral_pub, sequencer_pub, shared_secret, r1, r2] {
        hasher.update(point.to_encoded_point(false).as_bytes());
    }
    let hash = hasher.finalize();
    <Scalar as Reduce<k256::U256>>::reduce_bytes(FieldBytes::from_slice(&hash))
}

// ---------------- verbatim (ecies.rs) ----------------
const CP_NONCE_DOMAIN: &[u8] = b"tempo-zone-chaum-pedersen-nonce-v1";

fn decode_compressed_public_key(encoded: &[u8]) -> Option<AffinePoint> {
    let encoded: &[u8; 33] = encoded.try_into().ok()?;
    let parity = encoded[0];
    if !matches!(parity, 0x02 | 0x03) { return None; }
    let x: &[u8; 32] = encoded[1..].try_into().ok()?;
    recover_point(x, parity)
}

fn generate_chaum_pedersen_proof(priv_seq: &Scalar, ephemeral_pub: &AffinePoint, shared_secret: &AffinePoint,
                                 sequencer_pub: &AffinePoint) -> Option<(Scalar, Scalar)> {
    let k = deterministic_cp_nonce(priv_seq, ephemeral_pub, sequencer_pub, shared_secret)?;
    let r1 = AffinePoint::from(ProjectivePoint::GENERATOR * k);
    let r2 = AffinePoint::from(ProjectivePoint::from(*ephemeral_pub) * k);
    let c = challenge_hash(ephemeral_pub, sequencer_pub, shared_secret, &r1, &r2);
    let s = k + c * priv_seq;
    Some((s, c))
}

fn deterministic_cp_nonce(priv_seq: &Scalar, ephemeral_pub: &AffinePoint, sequencer_pub: &AffinePoint,
                          shared_secret: &AffinePoint) -> Option<Scalar> {
    let ephemeral_pub = ephemeral_pub.to_encoded_point(true);
    let sequencer_pub = sequencer_pub.to_encoded_point(true);
    let shared_secret = shared_secret.to_encoded_point(true);
    let mut input = Vec::with_capacity(CP_NONCE_DOMAIN.len() + 33 * 3 + 4);
    input.extend_from_slice(CP_NONCE_DOMAIN);
    input.extend_from_slice(ephemeral_pub.as_bytes());
    input.extend_from_slice(sequencer_pub.as_bytes());
    input.extend_from_slice(shared_secret.as_bytes());
    let secret = priv_seq.to_bytes();
    for counter in 0..=u32::MAX {
        input.extend_from_slice(&counter.to_be_bytes());
        let candidate = hmac_sha256(secret.as_ref(), &input);
        if let Ok(nonce) = k256::SecretKey::from_slice(&candidate) {
            return Some(*nonce.to_nonzero_scalar());
        }
        input.truncate(input.len() - 4);
    }
    None
}

pub fn hmac_sha256(key: &[u8], message: &[u8]) -> [u8; 32] {
    use sha2::{Digest, Sha256};
    let mut key_block = [0u8; 64];
    if key.len() > 64 {
        let hash = Sha256::digest(key);
        key_block[..32].copy_from_slice(&hash);
    } else {
        key_block[..key.len()].copy_from_slice(key);
    }
    let mut ipad = [0x36u8; 64];
    let mut opad = [0x5cu8; 64];
    for i in 0..64 { ipad[i] ^= key_block[i]; opad[i] ^= key_block[i]; }
    let mut hasher = Sha256::new();
    hasher.update(ipad);
    hasher.update(message);
    let inner_hash = hasher.finalize();
    let mut hasher = Sha256::new();
    hasher.update(opad);
    hasher.update(inner_hash);
    hasher.finalize().into()
}

pub fn hkdf_sha256(ikm: &[u8; 32], salt: &[u8], info: &[u8]) -> [u8; 32] {
    let prk = hmac_sha256(salt, ikm);
    let mut expand_input = Vec::with_capacity(info.len() + 1);
    expand_input.extend_from_slice(info);
    expand_input.push(0x01);
    hmac_sha256(&prk, &expand_input)
}

pub fn hkdf_info(portal: &[u8; 20], key_index: &[u8; 32], eph_pub_x: &[u8; 32], sender: &[u8; 20]) -> [u8; 104] {
    let mut info = [0u8; 104];
    info[..20].copy_from_slice(portal);
    info[20..52].copy_from_slice(key_index);
    info[52..84].copy_from_slice(eph_pub_x);
    info[84..].copy_from_slice(sender);
    info
}

// ---------------- verbatim (aes_gcm.rs decrypt) ----------------
fn aes_decrypt(key: &[u8; 32], nonce: &[u8; 12], ciphertext: &[u8], aad: &[u8], tag: &[u8; 16]) -> (Vec<u8>, bool) {
    let cipher = Aes256Gcm::new(key.into());
    let gcm_nonce = Nonce::from_slice(nonce);
    let mut plaintext = ciphertext.to_vec();
    match cipher.decrypt_in_place_detached(gcm_nonce, aad, &mut plaintext, Tag::from_slice(tag)) {
        Ok(()) => (plaintext, true),
        Err(_) => (Vec::new(), false),
    }
}

// inbox::recover_encrypted_payload tail (after the CP check and gas)
fn payload(portal: &[u8; 20], key_index: &[u8; 32], eph_x: &[u8; 32], sender: &[u8; 20], ss_x: &[u8; 32],
           nonce: &[u8; 12], ct: &[u8], tag: &[u8; 16]) -> Option<([u8; 20], [u8; 32])> {
    let info = hkdf_info(portal, key_index, eph_x, sender);
    let key = hkdf_sha256(ss_x, b"ecies-aes-key", &info);
    let (plaintext, valid) = aes_decrypt(&key, nonce, ct, &[], tag);
    if !valid || plaintext.len() != 64 { return None; }
    Some((plaintext[..20].try_into().unwrap(), plaintext[20..52].try_into().unwrap()))
}

// ---------------- generator ----------------
struct Rng(u64, [u8; 32]);
impl Rng {
    fn bytes(&mut self, n: usize) -> Vec<u8> {
        use sha2::{Digest, Sha256};
        let mut out = Vec::new();
        while out.len() < n {
            self.0 += 1;
            let mut h = Sha256::new();
            h.update(self.1);
            h.update(self.0.to_be_bytes());
            out.extend_from_slice(&h.finalize());
        }
        out.truncate(n);
        out
    }
    fn b32(&mut self) -> [u8; 32] { self.bytes(32).try_into().unwrap() }
    fn b20(&mut self) -> [u8; 20] { self.bytes(20).try_into().unwrap() }
    fn u(&mut self, n: u64) -> u64 { u64::from_be_bytes(self.bytes(8).try_into().unwrap()) % n }
    fn scalar(&mut self) -> Scalar {
        loop {
            let b = self.b32();
            if let Ok(k) = k256::SecretKey::from_slice(&b) { return *k.to_nonzero_scalar(); }
        }
    }
}

fn hx(b: &[u8]) -> String { if b.is_empty() { "-".into() } else { b.iter().map(|x| format!("{:02x}", x)).collect() } }
fn comp(p: &AffinePoint) -> ([u8; 32], u8) {
    let e = p.to_encoded_point(true);
    (e.x().unwrap().as_slice().try_into().unwrap(), e.as_bytes()[0])
}
fn sb(s: &Scalar) -> [u8; 32] { s.to_repr().into() }

fn cp_line(ex: &[u8; 32], ep: u8, sx: &[u8; 32], sp: u8, qx: &[u8; 32], qp: u8, s: &[u8; 32], c: &[u8; 32]) -> String {
    let ok = verify(ex, ep, sx, sp, qx, qp, &ChaumPedersenProof { s: *s, c: *c });
    format!("c {} {:02x} {} {:02x} {} {:02x} {} {} {}", hx(ex), ep, hx(sx), sp, hx(qx), qp, hx(s), hx(c), ok as u8)
}

fn add_n(b: &[u8; 32]) -> Option<[u8; 32]> {
    // b + n as a 256-bit big-endian integer, when it fits
    let n: [u8; 32] = [0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xfe,
                       0xba,0xae,0xdc,0xe6,0xaf,0x48,0xa0,0x3b,0xbf,0xd2,0x5e,0x8c,0xd0,0x36,0x41,0x41];
    let mut out = [0u8; 32];
    let mut carry = 0u16;
    for i in (0..32).rev() {
        let v = b[i] as u16 + n[i] as u16 + carry;
        out[i] = v as u8;
        carry = v >> 8;
    }
    if carry == 0 { Some(out) } else { None }
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let count: usize = args.get(1).map(|s| s.parse().unwrap()).unwrap_or(50);
    let seed: u64 = args.get(2).map(|s| s.parse().unwrap()).unwrap_or(1);
    let mut r = Rng(0, { use sha2::{Digest, Sha256}; Sha256::digest(seed.to_be_bytes()).into() });
    let mut l: Vec<String> = Vec::new();
    {
        let sel = Keccak256::digest(b"Unauthorized()");
        l.push(format!("# Unauthorized() selector {}", hx(&sel[..4])));
    }
    let g = AffinePoint::from(ProjectivePoint::GENERATOR);
    let p_bytes: [u8; 32] = [0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,
                             0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xfe,0xff,0xff,0xfc,0x2f];
    // ---- recover_point / decode_compressed_public_key
    let mut rp = |x: &[u8; 32], par: u8, l: &mut Vec<String>| {
        match recover_point(x, par) {
            Some(pt) => {
                let e = pt.to_encoded_point(false);
                l.push(format!("r {} {:02x} {}", hx(x), par, hx(&e.as_bytes()[1..])));
            }
            None => l.push(format!("r {} {:02x} fail", hx(x), par)),
        }
    };
    let (gx, _) = comp(&g);
    for par in [0u8, 1, 2, 3, 4, 5, 6, 0xff] { rp(&gx, par, &mut l); }
    rp(&p_bytes, 2, &mut l);
    rp(&[0xff; 32], 3, &mut l);
    rp(&[0u8; 32], 2, &mut l);
    rp(&[0u8; 32], 5, &mut l);
    {   // x = p + small (x >= p but x - p is on the curve?) and x = 1
        let mut x1 = [0u8; 32]; x1[31] = 1; rp(&x1, 2, &mut l); rp(&x1, 3, &mut l);
        let mut pp = p_bytes; pp[31] = 0x30; rp(&pp, 2, &mut l); rp(&pp, 3, &mut l);
    }
    for _ in 0..count {
        let k = r.scalar();
        let pt = AffinePoint::from(ProjectivePoint::GENERATOR * k);
        let (x, par) = comp(&pt);
        rp(&x, par, &mut l);
        rp(&x, par ^ 1, &mut l);
        rp(&x, 5, &mut l);
        let rx = r.b32();
        rp(&rx, 2 + (r.u(2) as u8), &mut l);
    }
    let mut dk = |b: &[u8], l: &mut Vec<String>| {
        l.push(format!("d {} {}", hx(b), decode_compressed_public_key(b).is_some() as u8));
    };
    for _ in 0..count / 2 + 1 {
        let pt = AffinePoint::from(ProjectivePoint::GENERATOR * r.scalar());
        let e = pt.to_encoded_point(true);
        let b = e.as_bytes().to_vec();
        dk(&b, &mut l);
        let mut b2 = b.clone(); b2[0] ^= 1; dk(&b2, &mut l);
        let mut b5 = b.clone(); b5[0] = 5; dk(&b5, &mut l);
        let mut b4 = b.clone(); b4[0] = 4; dk(&b4, &mut l);
        dk(&b[..32], &mut l);
        let mut b34 = b.clone(); b34.push(0); dk(&b34, &mut l);
        let u = pt.to_encoded_point(false); dk(u.as_bytes(), &mut l);
        let mut rnd = vec![2u8 + r.u(2) as u8]; rnd.extend_from_slice(&r.b32()); dk(&rnd, &mut l);
    }
    dk(&[], &mut l);
    let mut pb = vec![2u8]; pb.extend_from_slice(&p_bytes); dk(&pb, &mut l);
    // ---- Chaum-Pedersen
    for i in 0..count {
        let priv_seq = r.scalar();
        let pub_seq = AffinePoint::from(ProjectivePoint::GENERATOR * priv_seq);
        let eph_priv = r.scalar();
        let eph = AffinePoint::from(ProjectivePoint::GENERATOR * eph_priv);
        let ss = AffinePoint::from(ProjectivePoint::from(eph) * priv_seq);
        let (ex, ep) = comp(&eph); let (sx, sp) = comp(&ss); let (qx, qp) = comp(&pub_seq);
        let (s, c) = generate_chaum_pedersen_proof(&priv_seq, &eph, &ss, &pub_seq).unwrap();
        let (s, c) = (sb(&s), sb(&c));
        l.push(cp_line(&ex, ep, &sx, sp, &qx, qp, &s, &c));
        // parity 0x05 aliases (even y) and flipped parities
        l.push(cp_line(&ex, 5, &sx, sp, &qx, qp, &s, &c));
        l.push(cp_line(&ex, ep ^ 1, &sx, sp, &qx, qp, &s, &c));
        l.push(cp_line(&ex, ep, &sx, sp ^ 1, &qx, qp, &s, &c));
        l.push(cp_line(&ex, ep, &sx, sp, &qx, qp ^ 1, &s, &c));
        l.push(cp_line(&ex, ep, &sx, 5, &qx, 5, &s, &c));
        // tampered scalars, unreduced scalars
        let mut s2 = s; s2[31] ^= 1; l.push(cp_line(&ex, ep, &sx, sp, &qx, qp, &s2, &c));
        let mut c2 = c; c2[0] ^= 0x80; l.push(cp_line(&ex, ep, &sx, sp, &qx, qp, &s, &c2));
        if let Some(sn) = add_n(&s) { l.push(cp_line(&ex, ep, &sx, sp, &qx, qp, &sn, &c)); }
        if let Some(cn) = add_n(&c) { l.push(cp_line(&ex, ep, &sx, sp, &qx, qp, &s, &cn)); }
        // wrong shared secret (another point), random garbage
        let other = AffinePoint::from(ProjectivePoint::GENERATOR * r.scalar());
        let (ox, op) = comp(&other);
        l.push(cp_line(&ex, ep, &ox, op, &qx, qp, &s, &c));
        let (gx2, gp2) = (r.b32(), 2 + r.u(2) as u8);
        l.push(cp_line(&gx2, gp2, &sx, sp, &qx, qp, &s, &c));
        let (a, b) = (r.b32(), r.b32());
        l.push(cp_line(&ex, ep, &sx, sp, &qx, qp, &a, &b));
        // degenerate: R1 = R2 = identity, with c = H(G, E, P, S, O, O) so it
        // verifies only when the identity is hashed as the single byte 0x00
        let o = AffinePoint::IDENTITY;
        let c_id = challenge_hash(&eph, &pub_seq, &ss, &o, &o);
        let s_id = c_id * priv_seq;
        l.push(cp_line(&ex, ep, &sx, sp, &qx, qp, &sb(&s_id), &sb(&c_id)));
        let cr = r.scalar();
        l.push(cp_line(&ex, ep, &sx, sp, &qx, qp, &sb(&(cr * priv_seq)), &sb(&cr)));
        // s = 0, c = 0
        l.push(cp_line(&ex, ep, &sx, sp, &qx, qp, &[0u8; 32], &[0u8; 32]));
        l.push(cp_line(&ex, ep, &sx, sp, &qx, qp, &[0u8; 32], &c));
        // edge points: eph = G (so S = P), eph = pubSeq, eph = -pubSeq
        if i % 4 == 0 {
            let cases = [(g, pub_seq), (pub_seq, AffinePoint::from(ProjectivePoint::from(pub_seq) * priv_seq)),
                         (AffinePoint::from(-ProjectivePoint::from(pub_seq)), AffinePoint::from(-ProjectivePoint::from(pub_seq) * priv_seq))];
            for (e2, s2p) in cases {
                let (e2x, e2p) = comp(&e2); let (s2x, s2pp) = comp(&s2p);
                let (s3, c3) = generate_chaum_pedersen_proof(&priv_seq, &e2, &s2p, &pub_seq).unwrap();
                l.push(cp_line(&e2x, e2p, &s2x, s2pp, &qx, qp, &sb(&s3), &sb(&c3)));
                // R1 = identity only: s = c*priv, R2 = c*priv*E - c*S != O when S is wrong
                let c4 = challenge_hash(&e2, &pub_seq, &s2p, &o, &o);
                l.push(cp_line(&e2x, e2p, &s2x, s2pp, &qx, qp, &sb(&(c4 * priv_seq)), &sb(&c4)));
            }
            // pubSeq = G (priv 1)
            let one = Scalar::ONE;
            let ss1 = eph;
            let (s5, c5) = generate_chaum_pedersen_proof(&one, &eph, &ss1, &g).unwrap();
            l.push(cp_line(&ex, ep, &ex, ep, &gx, 2, &sb(&s5), &sb(&c5)));
        }
    }
    // ---- hmac / hkdf / info
    for _ in 0..count {
        let kl = [0usize, 1, 13, 32, 63, 64, 65, 100, 200][r.u(9) as usize];
        let key = r.bytes(kl);
        let ml = r.u(300) as usize;
        let msg = r.bytes(ml);
        l.push(format!("m {} {} {}", hx(&key), hx(&msg), hx(&hmac_sha256(&key, &msg))));
        let ikm = r.b32();
        let sl = [0usize, 13, 32, 64, 65, 80][r.u(6) as usize];
        let salt = r.bytes(sl);
        let il = [0usize, 24, 57, 104, 200][r.u(5) as usize];
        let info = r.bytes(il);
        l.push(format!("k {} {} {} {}", hx(&ikm), hx(&salt), hx(&info), hx(&hkdf_sha256(&ikm, &salt, &info))));
        let (po, ki, ex, se) = (r.b20(), r.b32(), r.b32(), r.b20());
        l.push(format!("i {} {} {} {} {}", hx(&po), hx(&ki), hx(&ex), hx(&se), hx(&hkdf_info(&po, &ki, &ex, &se))));
    }
    // ---- encrypted deposit payloads (encrypt_deposit flow with fixed material)
    for _ in 0..count {
        let seq_priv = r.scalar();
        let seq_pub = AffinePoint::from(ProjectivePoint::GENERATOR * seq_priv);
        let eph_s = r.scalar();
        let eph = AffinePoint::from(ProjectivePoint::GENERATOR * eph_s);
        let (ex, _ep) = comp(&eph);
        let shared = AffinePoint::from(ProjectivePoint::from(seq_pub) * eph_s);
        let (ssx, _) = comp(&shared);
        let (portal, sender) = (r.b20(), r.b20());
        let mut key_index = [0u8; 32];
        key_index[31] = r.u(4) as u8;
        if r.u(4) == 0 { key_index = r.b32(); }
        let info = hkdf_info(&portal, &key_index, &ex, &sender);
        let aes_key = hkdf_sha256(&ssx, b"ecies-aes-key", &info);
        let ptl = [64usize, 64, 64, 63, 65, 0, 52, 128][r.u(8) as usize];
        let mut pt = r.bytes(ptl);
        if ptl == 64 { for b in &mut pt[52..] { *b = 0; } }
        let nonce: [u8; 12] = r.bytes(12).try_into().unwrap();
        let enc = Aes256Gcm::new((&aes_key).into()).encrypt(Nonce::from_slice(&nonce), pt.as_ref()).unwrap();
        let (ct, tag) = (enc[..enc.len() - 16].to_vec(), <[u8; 16]>::try_from(&enc[enc.len() - 16..]).unwrap());
        let mut emit = |portal: &[u8; 20], ki: &[u8; 32], ex: &[u8; 32], sender: &[u8; 20], ss: &[u8; 32], nonce: &[u8; 12], ct: &[u8], tag: &[u8; 16], l: &mut Vec<String>| {
            let res = payload(portal, ki, ex, sender, ss, nonce, ct, tag);
            let tail = match res { Some((to, memo)) => format!("{} {}", hx(&to), hx(&memo)), None => "fail".into() };
            l.push(format!("p {} {} {} {} {} {} {} {} {}", hx(portal), hx(ki), hx(ex), hx(sender), hx(ss), hx(nonce), hx(ct), hx(tag), tail));
        };
        emit(&portal, &key_index, &ex, &sender, &ssx, &nonce, &ct, &tag, &mut l);
        let mut t2 = tag; t2[r.u(16) as usize] ^= 1; emit(&portal, &key_index, &ex, &sender, &ssx, &nonce, &ct, &t2, &mut l);
        let mut s2 = sender; s2[0] ^= 1; emit(&portal, &key_index, &ex, &s2, &ssx, &nonce, &ct, &tag, &mut l);
        if !ct.is_empty() { let mut c2 = ct.clone(); c2[0] ^= 1; emit(&portal, &key_index, &ex, &sender, &ssx, &nonce, &c2, &tag, &mut l); }
    }
    // ---- check_caller
    for _ in 0..count / 5 + 1 {
        let n = r.u(4) as usize;
        let accs: Vec<[u8; 20]> = (0..n).map(|_| r.b20()).collect();
        let caller = if n > 0 && r.u(2) == 0 { accs[r.u(n as u64) as usize] } else { r.b20() };
        let flat: Vec<u8> = accs.iter().flatten().copied().collect();
        l.push(format!("u {} {} {}", hx(&caller), hx(&flat), accs.contains(&caller) as u8));
    }
    println!("{}", l.join("\n"));
}
