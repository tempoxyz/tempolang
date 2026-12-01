# The standard library (src-tl/std)

tl0 programs are file lists: there are no modules or imports in the
language, and until now every program repeated the helpers it needed (a
32-byte copy under nine prefixes, the hex digit under seventeen). `src-tl/std/`
is the one copy: small checked modules with one naming scheme
(`std_<module>_<function>`), linked by name.

    use std::ring;
    use std::{span, u256};

at item level in any file links those modules into the program. tl0c's
desugarer drops the line (`tl0c/lex.tl` ds0_use; the line stays, empty, so
every other line keeps its number) and the build tooling,
`scripts/std.sh`, resolves the names to files: each module goes into the
file list once, just before the first file that uses it, after the modules
it uses itself. `scripts/build0.sh`, `scripts/list.sh` (every
`src-tl/tests/*.files` driver) and `tests/crypto/tlc.sh` (the node and
crypto builds' front) call it, so a program stops listing library files by
hand. A module already in the list (named by hand) is not added again, and a
list with no use line is passed through untouched. It costs nothing: the
program written with use and the same program with its modules listed by
hand build to the same ELF bytes (tests/std/same_use.tl and
same_plain.tl).

    scripts/std.sh expand FILE...    the list with the modules put in
    scripts/std.sh deps FILE...      only the modules it adds
    scripts/std.sh path NAME         a module's file

## Contracts

Every module opens with its contract: what each function guarantees and
which checks prove it, so an auditor reads the contract and the checker's
result instead of the body. The checks, for every module:

- `@total` on every function: no trap is reachable (overflow, an index
  past an array, exhausted fuel), checked by tl0c in every program that
  links the module (checked code is the default; tests/std/run.sh's check0
  step requires all of them @total with no unproven site).
- `@span(p, n)` on every address argument: each load and store is proven
  inside the n bytes, and each caller proves its argument maps them (error
  65 in checked code; tests/std/reject_span.tl).
- `@pre` bounds that make the loops finite (STD_*_MAX), proven at each
  checked call.
- `@must` where a full container answers 0 (fixed_vec, ring, table): the
  caller has to read the answer (error 64; tests/std/reject_must.tl).
- A header word read back from memory (a length, a ring's indices) is
  checked before use, and a bad one halts with the module's code
  (tests/std/halt_*.tl) rather than reaching past the block.

No std file has `@trusted` or `@legacy`. The trusted leaves stay where
they were and are std modules by name (std::mem, std::io, std::rlp below).

## Modules

| module | file | API |
|---|---|---|
| std::bytes | std/bytes.tl | `std_bytes_zero32(p)`, `std_bytes_cp32(d, s)`, `std_bytes_cp20(d, s)`, `std_bytes_is_zero32(p)`, `std_bytes_eq32(a, b)`, `std_bytes_be64(p)`, `std_bytes_put_be64(p, v)` |
| std::hex | std/hex.tl | `std_hex_val(c)` (0..15, 16 for a non-digit), `std_hex_digit(v)`, `std_hex_decode(d, dn, s, sn)`, `std_hex_encode(d, dn, s, sn)` (STD_HEX_BAD on a bad digit, odd length or short buffer) |
| std::os | std/os.tl | `std_os_clock_ns(clk, ts)`: clock_gettime(clk) into the 16 bytes at ts, as nanoseconds; its world `std_os` is the clock seam the node, store, xe, net and exec clock wrappers (xo_now, r3s_clock, dd_now_ms, ...) reach through |
| std::u256 | std/u256.tl | `std_u256_set64(d, v)`, `std_u256_add(d, a, b)` -> carry, `std_u256_sub(d, a, b)` -> borrow, `std_u256_cmp(a, b)` (0 <, 1 ==, 2 >); 4 limbs little-endian at a 32-byte address, d may alias a or b; uses std::bytes for zero and equality |
| std::span | std/span.tl | `std_span_split_at(b, n, k)`, `std_span_fill(b, n, v)`, `std_span_copy(d, dn, s, sn)`, `std_span_eq(a, an, b, bn)`, `std_span_find8(b, n, c)`; element access and the length-carrying sub-slice are std::mem's |
| std::fixed_vec | std/fixed_vec.tl | a block of n words, capacity n - 1: `std_fixed_vec_init`, `_len`, `_push` (@must, 0 when full), `_get`, `_set`, `_pop`, `_clear` |
| std::ring | std/ring.tl | a FIFO in a block of n words, capacity n - 2, the full policy chosen by the call: `std_ring_push` (reject, @must) or `std_ring_push_evict` (drop the oldest); `std_ring_init`, `_len`, `_pop`, `_peek` |
| std::bitset | std/bitset.tl | 64n bits in n words: `std_bitset_set`, `_clear`, `_test`, `_count`, `_zero` |
| std::sort | std/sort.tl | `std_sort_u64(a, n)` (in-place heapsort), `std_sort_is_sorted(a, n)`, `std_sort_find(a, n, x)` (lower bound) |
| std::table | std/table.tl | open addressing, n slots (a power of two) of key and value, key 0 empty: `std_table_zero`, `_put` (@must, 0 when full), `_get(t, n, k, dflt)`, `_has`, `_len`; no delete |
| std::fmt | std/fmt.tl | rt.tl's `put`, `put_num`, `flush` and `std_fmt_hex(v, w)`, `std_fmt_dec(v, w)`, `std_fmt_bytes(b, n)`, `std_fmt_hexbytes(b, n)` |
| std::mem | lib/mem.tl | the audited span accessors `mem_ld8`, `mem_st8`, `mem_ld64`, `mem_st64`, `mem_sl`, `mem_at`, arena spans, big- and little-endian u64, `mem_eq`, `mem_cmp`, `sk_bad` |
| std::io | sys.tl | the syscall leaves (`sys_open`, `sys_close`, `sys_read_file`, `sys_write_file`, `sys_write_all`, argv, processes); until the deterministic world seams land, I/O goes through these |
| std::rlp | rlp.tl | the strict RLP decoder (`rlp_hdr`, `rlp_list`, `rlp_str`, `rlp_uint`, `rlp_check`) and the span writers `rlp_put_*_s` |

std::mem, std::io and std::rlp are existing shared files that every build
already links by path; `src-tl/std/MODULES` maps the names to them, so
`use std::mem;` and a hand-listed `lib/mem.tl` are the same file, linked
once. Every program's first file is its runtime (rt.tl, or the SPF core's
rt_core.tl), which provides rt_fatal and put; std modules call nothing else
outside std.

A vector whose capacity is part of the program's type is a global array with
an `@capacity(N, full)` fill counter, which tl0c proves itself (73, 74; see
docs/ARCHITECTURE.md, "tl0 safety"); std::fixed_vec is the block form for
memory the program allocates.

std::table hashes with a fixed mix (std_table_hash). Keyed tables (a seeded
hash against chosen keys) replace it when the deterministic runtime's keyed
hashing lands.

## Reuse is metered

`scripts/meter.sh` (its plugin `scripts/meter.d/std.sh`) prints the
function lines of std and the function lines elsewhere under src-tl whose
normalized body (`scripts/fns.awk`: the function, parameter and local names
renamed) is a std function's, one `reimpl` row each: a reimplementation
that should call std. With --check those lines (the meter std_reimpl) may
not rise above docs/ARCHITECTURE.md's "Std reuse ratchet: std_reimpl <= N",
which only goes down as copies move onto std.

## Method calls

There is no `x.len()` / `r.push(v)` sugar. It is not a pure desugaring
in tl0: a receiver is a u64 (a block address) with no nominal type, so
`r.push(v)` cannot tell `std_ring_push(r, n, v)` from
`std_fixed_vec_push(r, n, v)` without the parser's symbol tables, and std's
calls also need the block length n, which the receiver does not carry; and
`x.f` is already struct field access. The function names say the module
instead.

## Tests

tests/std/run.sh TLC (scripts/test.sh, core group): the unit test of each
module (t_*.tl, t_fmt.out its output), the halts on a bad index or header
(halt_*.tl), the rejects of checked misuse (reject_*.tl: @must, @span),
check0 of every std function, the resolver (dependency order, once, an
existing listed module, the MODULES names, list.sh's paths, an unknown
module, no use line), tlc desugar0 of a use line, error 185 for a malformed
one, and the byte-identity of same_use.tl and same_plain.tl.
