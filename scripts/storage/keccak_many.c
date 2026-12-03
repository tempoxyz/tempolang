// keccak_many.c: keccak-256 of many byte ranges of one buffer, for
// scripts/storage/load_qrpc.py (a block's transaction hashes, built from the
// node's block store when its RPC ring no longer holds the block). Built by
// load_qrpc.py as a shared library (cc -O2 -shared -fPIC) and called with
// ctypes. The compact Keccak-f[1600] of scripts/engine/keccak_ref.c.
//   keccak_many(buf, off, len, n, out): out[32 i .. 32 i + 32) is
//   keccak256(buf[off[i] .. off[i] + len[i])) for i < n
#include <stddef.h>
#include <stdint.h>
#include <string.h>
static const uint64_t RC[24] = {
 0x0000000000000001ULL,0x0000000000008082ULL,0x800000000000808aULL,0x8000000080008000ULL,
 0x000000000000808bULL,0x0000000080000001ULL,0x8000000080008081ULL,0x8000000000008009ULL,
 0x000000000000008aULL,0x0000000000000088ULL,0x0000000080008009ULL,0x000000008000000aULL,
 0x000000008000808bULL,0x800000000000008bULL,0x8000000000008089ULL,0x8000000000008003ULL,
 0x8000000000008002ULL,0x8000000000000080ULL,0x000000000000800aULL,0x800000008000000aULL,
 0x8000000080008081ULL,0x8000000000008080ULL,0x0000000080000001ULL,0x8000000080008008ULL};
static const int ROTC[24] = {1,3,6,10,15,21,28,36,45,55,2,14,27,41,56,8,25,43,62,18,39,61,20,44};
static const int PILN[24] = {10,7,11,17,18,3,5,16,8,21,24,4,15,23,19,13,12,2,20,14,22,9,6,1};
#define ROTL(x,y) (((x)<<(y))|((x)>>(64-(y))))
static inline void kf(uint64_t st[25]) {
  uint64_t t, bc[5];
  for (int r = 0; r < 24; r++) {
    for (int i = 0; i < 5; i++) bc[i] = st[i]^st[i+5]^st[i+10]^st[i+15]^st[i+20];
    for (int i = 0; i < 5; i++) { t = bc[(i+4)%5] ^ ROTL(bc[(i+1)%5],1); for (int j = 0; j < 25; j += 5) st[j+i] ^= t; }
    t = st[1];
    for (int i = 0; i < 24; i++) { int j = PILN[i]; bc[0] = st[j]; st[j] = ROTL(t, ROTC[i]); t = bc[0]; }
    for (int j = 0; j < 25; j += 5) { for (int i = 0; i < 5; i++) bc[i] = st[j+i];
      for (int i = 0; i < 5; i++) st[j+i] ^= (~bc[(i+1)%5]) & bc[(i+2)%5]; }
    st[0] ^= RC[r];
  }
}
// little-endian lanes (x86-64 and arm64, the bench boxes)
static void keccak256(const uint8_t *in, size_t n, uint8_t out[32]) {
  uint64_t st[25] = {0};
  while (n >= 136) { for (int i = 0; i < 17; i++) { uint64_t w; memcpy(&w, in + 8*i, 8); st[i] ^= w; } kf(st); in += 136; n -= 136; }
  uint8_t blk[136] = {0}; memcpy(blk, in, n); blk[n] ^= 0x01; blk[135] ^= 0x80;
  for (int i = 0; i < 17; i++) { uint64_t w; memcpy(&w, blk + 8*i, 8); st[i] ^= w; }
  kf(st); memcpy(out, st, 32);
}
void keccak_many(const uint8_t *buf, const uint64_t *off, const uint64_t *len, uint64_t n, uint8_t *out) {
  for (uint64_t i = 0; i < n; i++) keccak256(buf + off[i], len[i], out + 32 * i);
}
