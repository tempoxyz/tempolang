//! Test-only oracle for src-tl/net (tempolang): real commonware-stream and
//! commonware-p2p 2026.10.0 peers.
//!
//!   net-shim vectors
//!       Golden handshakes and records for the 4 SAKE x CUPS version combos:
//!       the real SAKE functions (commonware_cryptography::handshake::sake)
//!       with fixed keys, times and ephemeral secrets, inside the real
//!       Cups upgrader (commonware_stream::cups) over mock channels; every
//!       byte each side wrote is printed (tests/net/stream_vectors.txt).
//!   net-shim listen PORT SAKE CUPS SK PEERPK NS     (hex SK/PEERPK/NS)
//!   net-shim dial   PORT SAKE CUPS SK PEERPK NS
//!       One real Cups<Sake> connection over TCP on 127.0.0.1 (tokio
//!       runtime). The listener echoes each message as "echo:" + msg until
//!       "bye" (answered with "bye"); the dialer sends ping0..ping4 and bye
//!       and checks the echoes. Exit 0 on success.
//!   net-shim p2p PORT SK PEERPK PEERPORT PAYLOADS
//!       A commonware-p2p authenticated::lookup network configured as Tempo
//!       configures it (SAKE V0, CUPS V0, namespace union_unique("TEMPO",
//!       "_P2P"), channels 0..=5) tracking itself and PEERPK, sending each
//!       PAYLOADS line "CH HEX" (votes 0, certificates 1) to the peer with
//!       the epoch-0 mux prefix once it is connected, and printing what it
//!       receives as "recv CH HEX".
use commonware_codec::{Copying, DecodeExt, Encode, FixedSize};
use commonware_cryptography::{
    ChaCha20Poly1305, Signer,
    ed25519::{PrivateKey, PublicKey, Signature},
    handshake::sake::{self as hs, Ack, Context, Syn, SynAck},
    transcript::Transcript,
};
use commonware_p2p::{Receiver as _, Recipients, Sender as _, authenticated::lookup};
use commonware_runtime::{
    Buf, Clock, IoBuf, IoBufs, Listener as _, Network as _, Quota, Runner as _, Sink, Spawner as _,
    Stream, Supervisor as _, deterministic, mocks,
};
use commonware_stream::{
    Handshake, Upgrader,
    cups::{self, Cups},
    sake::{self, Sake},
    utils::codec::{recv_frame, send_frame},
};
use rand_core::CryptoRng;
use std::{
    convert::Infallible,
    io::Write as _,
    net::SocketAddr,
    num::NonZeroU32,
    ops::Range,
    sync::{Arc, Mutex},
    time::Duration,
};

fn hex(b: &[u8]) -> String {
    if b.is_empty() {
        return "-".into();
    }
    b.iter().map(|x| format!("{x:02x}")).collect()
}

fn unhex(s: &str) -> Vec<u8> {
    if s == "-" {
        return vec![];
    }
    (0..s.len() / 2).map(|i| u8::from_str_radix(&s[2 * i..2 * i + 2], 16).unwrap()).collect()
}

fn bytes(mut b: IoBufs) -> Vec<u8> {
    let mut v = vec![0u8; b.remaining()];
    b.copy_to_slice(&mut v);
    v
}

/// An RNG that hands out fixed bytes (the ephemeral x25519 secret).
struct FixedRng(Vec<u8>, usize);
impl rand_core::TryRng for FixedRng {
    type Error = Infallible;
    fn try_next_u32(&mut self) -> Result<u32, Infallible> {
        let mut b = [0u8; 4];
        self.try_fill_bytes(&mut b)?;
        Ok(u32::from_le_bytes(b))
    }
    fn try_next_u64(&mut self) -> Result<u64, Infallible> {
        let mut b = [0u8; 8];
        self.try_fill_bytes(&mut b)?;
        Ok(u64::from_le_bytes(b))
    }
    fn try_fill_bytes(&mut self, dst: &mut [u8]) -> Result<(), Infallible> {
        for d in dst {
            *d = self.0[self.1];
            self.1 += 1;
        }
        Ok(())
    }
}
impl rand_core::TryCryptoRng for FixedRng {}

/// commonware_stream::sake::Sake's protocol (sake/protocol.rs, same frames)
/// with a fixed clock reading, window and ephemeral secret.
#[derive(Clone)]
struct FixedSake {
    signer: PrivateKey,
    version: sake::Version,
    time: u64,
    window: Range<u64>,
    esk: [u8; 32],
}

impl Handshake for FixedSake {
    type PublicKey = PublicKey;
    type Error = sake::Error;

    fn public_key(&self) -> PublicKey {
        self.signer.public_key()
    }

    async fn dial<E, I, O>(
        self,
        _context: E,
        namespace: &[u8],
        peer: PublicKey,
        stream: &mut I,
        sink: &mut O,
    ) -> Result<Transcript, sake::Error>
    where
        E: Clock + CryptoRng,
        I: Stream,
        O: Sink,
    {
        send_frame(sink, self.signer.public_key().encode(), PublicKey::SIZE as u32).await?;
        let ctx = Context::new(namespace, self.time, self.window.clone(), self.signer.clone(), peer, self.version);
        let (state, syn) = hs::dial_start(FixedRng(self.esk.to_vec(), 0), ctx);
        send_frame(sink, syn.encode(), Syn::<Signature>::SIZE as u32).await?;
        let f = recv_frame(stream, SynAck::<Signature>::SIZE as u32).await?;
        let syn_ack = SynAck::<Signature>::decode(f)?;
        let (ack, transcript) = hs::dial_end(state, syn_ack)?;
        send_frame(sink, ack.encode(), Ack::SIZE as u32).await?;
        Ok(transcript)
    }

    async fn listen<E, I, O, B, F>(
        self,
        _context: E,
        namespace: &[u8],
        bouncer: B,
        stream: &mut I,
        sink: &mut O,
    ) -> Result<(PublicKey, Transcript), sake::Error>
    where
        E: Clock + CryptoRng,
        I: Stream,
        O: Sink,
        B: FnOnce(PublicKey) -> F + Send,
        F: std::future::Future<Output = bool> + Send,
    {
        let f = recv_frame(stream, PublicKey::SIZE as u32).await?;
        let peer = PublicKey::decode(f)?;
        if !bouncer(peer.clone()).await {
            return Err(sake::Error::PeerRejected(peer.encode().to_vec()));
        }
        let f = recv_frame(stream, Syn::<Signature>::SIZE as u32).await?;
        let syn = Syn::<Signature>::decode(f)?;
        let ctx = Context::new(namespace, self.time, self.window.clone(), self.signer.clone(), peer.clone(), self.version);
        let (state, syn_ack) = hs::listen_start(FixedRng(self.esk.to_vec(), 0), ctx, syn)?;
        send_frame(sink, syn_ack.encode(), SynAck::<Signature>::SIZE as u32).await?;
        let f = recv_frame(stream, Ack::SIZE as u32).await?;
        let ack = Ack::decode(f)?;
        let transcript = hs::listen_end(state, ack)?;
        Ok((peer, transcript))
    }
}

/// A sink that logs every send's bytes.
struct Cap<S> {
    inner: S,
    log: Arc<Mutex<Vec<Vec<u8>>>>,
}
impl<S: Sink> Sink for Cap<S> {
    async fn send(&mut self, bufs: impl Into<IoBufs> + Send) -> Result<(), commonware_runtime::Error> {
        let v = bytes(bufs.into());
        self.log.lock().unwrap().push(v.clone());
        self.inner.send(IoBuf::from(v)).await
    }
}

fn key(seed: u8) -> PrivateKey {
    let mut b = [0u8; 32];
    for (i, x) in b.iter_mut().enumerate() {
        *x = seed.wrapping_mul(31).wrapping_add(i as u8 * 7);
    }
    PrivateKey::decode(Copying(&b[..])).unwrap()
}

fn sake_v(v: &str) -> sake::Version {
    if v == "1" { sake::Version::V1 } else { sake::Version::V0 }
}
fn cups_v(v: &str) -> cups::Version {
    if v == "1" { cups::Version::V1 } else { cups::Version::V0 }
}

fn vectors() {
    let mut case = 0u8;
    for sv in ["0", "1"] {
        for cv in ["0", "1"] {
            case += 1;
            let c = case;
            deterministic::Runner::default().start(move |context| async move {
                let dsk = key(c);
                let lsk = key(c + 100);
                let ns: Vec<u8> = (0..(c as usize * 5)).map(|i| (i as u8) ^ 0x5a).collect();
                let td: u64 = 1_762_000_000_000 + c as u64 * 1000;
                let tl: u64 = td + 7;
                let mut ed = [0u8; 32];
                let mut el = [0u8; 32];
                for i in 0..32 {
                    ed[i] = (i as u8).wrapping_mul(13).wrapping_add(c);
                    el[i] = (i as u8).wrapping_mul(29).wrapping_add(c + 50);
                }
                let (dsink, lstream) = mocks::Channel::init();
                let (lsink, dstream) = mocks::Channel::init();
                let dlog = Arc::new(Mutex::new(Vec::new()));
                let llog = Arc::new(Mutex::new(Vec::new()));
                let dial = Cups::<_, ChaCha20Poly1305>::new(
                    FixedSake { signer: dsk.clone(), version: sake_v(sv), time: td, window: tl..tl + 1, esk: ed },
                    cups_v(cv),
                );
                let lis = Cups::<_, ChaCha20Poly1305>::new(
                    FixedSake { signer: lsk.clone(), version: sake_v(sv), time: tl, window: td..td + 1, esk: el },
                    cups_v(cv),
                );
                let lpk = lsk.public_key();
                let ns2 = ns.clone();
                let llog2 = llog.clone();
                let h = context.child("listener").spawn(move |ctx| async move {
                    lis.listen(ctx, &ns2, 1 << 20, |_| async { true }, lstream, Cap { inner: lsink, log: llog2 }).await
                });
                let (mut ds, mut dr) = dial
                    .dial(context.child("dialer"), &ns, 1 << 20, lpk, dstream, Cap { inner: dsink, log: dlog.clone() })
                    .await
                    .unwrap();
                let (peer, mut ls, mut lr) = h.await.unwrap().unwrap();
                assert_eq!(peer, dsk.public_key());
                let mut lines = vec![];
                lines.push(format!("V {sv} {cv}"));
                lines.push(format!("K {} {}", hex(&dsk.encode()), hex(&lsk.encode())));
                lines.push(format!("N {}", hex(&ns)));
                lines.push(format!("T {td} {tl}"));
                lines.push(format!("E {} {}", hex(&ed), hex(&el)));
                for f in dlog.lock().unwrap().drain(..) {
                    lines.push(format!("D {}", hex(&f)));
                }
                for f in llog.lock().unwrap().drain(..) {
                    lines.push(format!("L {}", hex(&f)));
                }
                let long: Vec<u8> = (0..300u32).map(|i| (i * 7 + c as u32) as u8).collect();
                let msgs: Vec<(bool, Vec<u8>)> = vec![
                    (true, b"".to_vec()),
                    (true, b"hello".to_vec()),
                    (false, b"world".to_vec()),
                    (true, long.clone()),
                    (false, long[..200].to_vec()),
                    (false, b"".to_vec()),
                ];
                for (from_d, m) in msgs {
                    if from_d {
                        ds.send(IoBuf::from(m.clone())).await.unwrap();
                        let got = bytes(lr.recv().await.unwrap());
                        assert_eq!(got, m);
                        let rec = dlog.lock().unwrap().pop().unwrap();
                        lines.push(format!("d {} {}", hex(&m), hex(&rec)));
                    } else {
                        ls.send(IoBuf::from(m.clone())).await.unwrap();
                        let got = bytes(dr.recv().await.unwrap());
                        assert_eq!(got, m);
                        let rec = llog.lock().unwrap().pop().unwrap();
                        lines.push(format!("l {} {}", hex(&m), hex(&rec)));
                    }
                }
                let mut out = std::io::stdout().lock();
                for l in lines {
                    writeln!(out, "{l}").unwrap();
                }
            });
        }
    }
}

fn addr(port: &str) -> SocketAddr {
    format!("127.0.0.1:{port}").parse().unwrap()
}

fn say(s: &str) {
    let mut o = std::io::stdout().lock();
    writeln!(o, "{s}").unwrap();
    o.flush().unwrap();
}

fn upgrader(sv: &str, cv: &str, sk: &str) -> Cups<Sake<PrivateKey>, ChaCha20Poly1305> {
    Cups::new(
        Sake {
            signer: PrivateKey::decode(Copying(&unhex(sk)[..])).unwrap(),
            synchrony_bound: Duration::from_secs(5),
            max_handshake_age: Duration::from_secs(10),
            version: sake_v(sv),
        },
        cups_v(cv),
    )
}

fn tcp(a: Vec<String>) -> i32 {
    let mode = a[1].clone();
    let cfg = commonware_runtime::tokio::Config::default();
    commonware_runtime::tokio::Runner::new(cfg).start(move |context| async move {
        let up = upgrader(&a[3], &a[4], &a[5]);
        let peer = PublicKey::decode(Copying(&unhex(&a[6])[..])).unwrap();
        let ns = unhex(&a[7]);
        if mode == "listen" {
            let mut l = context.bind(addr(&a[2])).await.unwrap();
            say("listening");
            let (_, sink, stream) = l.accept().await.unwrap();
            let want = peer.clone();
            let (got, mut s, mut r) = match up
                .listen(context.child("listen"), &ns, 1 << 20, move |p| async move { p == want }, stream, sink)
                .await
            {
                Ok(x) => x,
                Err(e) => {
                    say(&format!("handshake failed: {e}"));
                    return 1;
                }
            };
            say(&format!("handshake ok peer {}", hex(&got.encode())));
            loop {
                let m = match r.recv().await {
                    Ok(m) => bytes(m),
                    Err(e) => {
                        say(&format!("recv failed: {e}"));
                        return 1;
                    }
                };
                say(&format!("recv {}", hex(&m)));
                if m == b"bye" {
                    s.send(IoBuf::from(b"bye".to_vec())).await.unwrap();
                    say("done");
                    return 0;
                }
                let mut e = b"echo:".to_vec();
                e.extend_from_slice(&m);
                s.send(IoBuf::from(e)).await.unwrap();
            }
        } else {
            let (sink, stream) = context.dial(addr(&a[2])).await.unwrap();
            let (mut s, mut r) = match up.dial(context.child("dial"), &ns, 1 << 20, peer, stream, sink).await {
                Ok(x) => x,
                Err(e) => {
                    say(&format!("handshake failed: {e}"));
                    return 1;
                }
            };
            say("handshake ok");
            for i in 0..5 {
                let m = format!("ping{i}").into_bytes();
                s.send(IoBuf::from(m.clone())).await.unwrap();
                let got = bytes(r.recv().await.unwrap());
                let mut want = b"echo:".to_vec();
                want.extend_from_slice(&m);
                if got != want {
                    say(&format!("bad echo {}", hex(&got)));
                    return 1;
                }
                say(&format!("echo {}", hex(&got)));
            }
            s.send(IoBuf::from(b"bye".to_vec())).await.unwrap();
            let got = bytes(r.recv().await.unwrap());
            if got != b"bye" {
                return 1;
            }
            say("done");
            0
        }
    })
}

fn p2p(a: Vec<String>) -> i32 {
    let cfg = commonware_runtime::tokio::Config::default();
    commonware_runtime::tokio::Runner::new(cfg).start(move |context| async move {
        let sk = PrivateKey::decode(Copying(&unhex(&a[3])[..])).unwrap();
        let peer = PublicKey::decode(Copying(&unhex(&a[4])[..])).unwrap();
        let payloads: Vec<(u64, Vec<u8>)> = std::fs::read_to_string(&a[6])
            .unwrap()
            .lines()
            .filter(|l| !l.is_empty())
            .map(|l| {
                let mut it = l.split_whitespace();
                (it.next().unwrap().parse().unwrap(), unhex(it.next().unwrap()))
            })
            .collect();
        let me = addr(&a[2]);
        // As tempoxyz/tempo crates/consensus/src/network.rs: SAKE V0, CUPS V0,
        // namespace union_unique(b"TEMPO", b"_P2P").
        let namespace = commonware_utils::union_unique(b"TEMPO", b"_P2P");
        let up = upgrader("0", "0", &a[3]);
        let mut cfg = lookup::Config::local(
            up,
            &namespace,
            me,
            commonware_utils::NZUsize!(8),
            1 << 20,
            commonware_utils::NZUsize!(1024),
        );
        cfg.bypass_ip_check = true;
        let (mut network, mut oracle) = lookup::Network::new(context.child("network"), cfg);
        let peers: commonware_utils::ordered::Map<PublicKey, commonware_p2p::Address> = [
            (sk.public_key(), me.into()),
            (peer.clone(), addr(&a[5]).into()),
        ]
        .try_into()
        .unwrap();
        let _ = commonware_p2p::AddressableManager::track(&mut oracle, 0, peers);
        let quota = Quota::per_second(NonZeroU32::new(1000).unwrap());
        let mut chans = vec![];
        for ch in 0..=5u64 {
            chans.push(network.register(ch, quota));
        }
        network.start();
        say("p2p started");
        let (mut s0, mut r0) = chans.remove(0);
        let _ = &mut s0;
        let (mut s1, _r1) = chans.remove(0);
        // r0 is drained by a task (the runtime's timeout needs 'static futures).
        let (tx, rx) = std::sync::mpsc::channel::<(Vec<u8>, Vec<u8>)>();
        context.child("rx").spawn(move |_| async move {
            while let Ok((from, msg)) = r0.recv().await {
                if tx.send((from.encode().to_vec(), bytes(IoBufs::from(msg)))).is_err() {
                    break;
                }
            }
        });
        // Wait until the peer speaks (its "hello" on channel 0): it is connected.
        let mut heard = false;
        for _ in 0..1200 {
            if let Ok((from, m)) = rx.try_recv() {
                say(&format!("recv 0 {} from {}", hex(&m), hex(&from)));
                heard = true;
                break;
            }
            context.sleep(Duration::from_millis(50)).await;
        }
        if !heard {
            say("peer never connected");
            return 1;
        }
        let mut sent = 0;
        for (ch, p) in &payloads {
            // Votes and certificates run on epoch muxers: subchannel varint(epoch).
            // (the fixture messages are epoch 1)
            let mut m = vec![1u8];
            m.extend_from_slice(p);
            let s = if *ch == 0 { &mut s0 } else { &mut s1 };
            let _ = s.send(Recipients::One(peer.clone()), IoBuf::from(m), false);
            sent += 1;
            context.sleep(Duration::from_millis(20)).await;
        }
        say(&format!("sent {sent}"));
        // Read what the peer sends on channel 0 until its "bye" (90 s at most).
        for _ in 0..1800 {
            if let Ok((from, v)) = rx.try_recv() {
                say(&format!("recv 0 {} from {}", hex(&v), hex(&from)));
                if v.ends_with(b"bye") {
                    break;
                }
                continue;
            }
            context.sleep(Duration::from_millis(50)).await;
        }
        say("done");
        if sent == payloads.len() { 0 } else { 1 }
    })
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let code = match a.get(1).map(|s| s.as_str()) {
        Some("vectors") => {
            vectors();
            0
        }
        Some("listen") | Some("dial") => tcp(a),
        Some("p2p") => p2p(a),
        Some("pk") => {
            // pk SK -> public key hex
            let sk = PrivateKey::decode(Copying(&unhex(&a[2])[..])).unwrap();
            say(&hex(&sk.public_key().encode()));
            0
        }
        _ => {
            eprintln!("usage: net-shim vectors | listen|dial PORT SAKE CUPS SK PEERPK NS | p2p PORT SK PEERPK PEERPORT PAYLOADS | pk SK");
            2
        }
    };
    std::process::exit(code);
}
