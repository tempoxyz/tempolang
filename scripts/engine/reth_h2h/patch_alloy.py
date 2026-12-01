p='src/utils/mod.rs'; s=open(p).read()
a="fn keccak256_impl(bytes: &[u8]) -> B256 {\n"
assert a in s
s=s.replace(a, a+"    #[cfg(feature = \"std\")]\n    crate::keccak_count::count(bytes.len());\n",1)
b="    pub fn update(&mut self, bytes: impl AsRef<[u8]>) {\n"
assert b in s
s=s.replace(b, b+"        #[cfg(feature = \"std\")]\n        crate::keccak_count::count_bytes(bytes.as_ref().len());\n",1)
c="    pub fn finalize_into_array(self, output: &mut [u8; 32]) {\n"
assert c in s
s=s.replace(c, c+"        #[cfg(feature = \"std\")]\n        crate::keccak_count::count(0);\n",1)
open(p,'w').write(s)
p='src/lib.rs'; s=open(p).read()
d="pub mod utils;\n"
assert d in s
s=s.replace(d, d+"/// sr-h2h keccak counters.\n#[cfg(feature = \"std\")]\npub mod keccak_count;\n",1)
open(p,'w').write(s)
