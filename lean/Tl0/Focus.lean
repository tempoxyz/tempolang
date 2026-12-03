/- Small programs that run the combinations random grammar rarely reaches,
   plus first-principles semantics edge-case stress tests (call depth and
   inlined leaf depth guards, arithmetic/shift/div/store overflow traps,
   arena alignment/size bounds and loop fuel boundaries, write/layout/range
   propagation). Uses the same Program/Print/Parse path and shrinker as
   grammar cases. -/
import Tl0.Gen

namespace Tl0.Focus
open Tl0.Surface Tl0.Gen

def call (f : String) (es : List Expr) : Expr := .call f es
def ret (e : Expr) : Stmt := .ret (some e)
def effect (i : Intr) (es : List Expr) : Stmt := .expr (.intr i es)
def byteBuffer (s : String) : Global :=
  { name := "trace", ty := .array .u8 s.length,
    init := some (s.toList.map fun c => BitVec.ofNat 8 c.toNat) }

/-- Index and RHS effects are distinguishable, including when the outer or
inner bounds check traps. Mix u8/u64 and give the inner struct padding. -/
def places (k : Nat) : Program :=
  let ty := STy.arr (.st "Row") 2
  let st : Structs := [
    ("Cell", [("head", .u8), ("byte", .arr .u8 3), ("word", .arr .u64 3)]),
    ("Row", [("tag", .u8), ("cell", .st "Cell")])]
  let side (tag value : Nat) := call "mark" [natE tag, natE value]
  let field := if k % 2 == 0 then "byte" else "word"
  let a := (placeAddr st "rows" ty [
    .idx (side 0 (if k % 7 == 0 then 2 else k % 2)), .fld "cell", .fld field,
    .idx (side 1 (if k % 7 == 1 then 3 else k % 3))]).toOption.getD default
  let scalar := if k % 2 == 0 then STy.u8 else STy.u64
  let b := (placeAddr st "rows" ty [
    .idx (natE (k % 2)), .fld "cell", .fld field, .idx (natE (k % 3))]).toOption.getD default
  { globals := [byteBuffer "oir", { name := "rows", ty := coreTy st ty }],
    structs := st.map fun (n, fs) => (n, fs.map fun (f, t) => (f, t.show)),
    fns := [
      { name := "mark", params := ["t", "v"], body := [
          .expr (.write (.num 1) "trace" (.var "t") (.num 1)), ret (.var "v")] },
      { name := "main", params := [], body := [
          store a.1 scalar (side 2 (if k % 7 == 2 then 256 else 73)),
          ret (load b.1 scalar)] }] }

/-- Nonmonotone values, one evaluation of the scrutinee, grouped arms,
both exhaustive and wildcard matches, and values outside the variants. -/
def enums (k : Nat) : Program :=
  let v (s : String) (n : Nat) := Expr.intr (.variant "Kind" s n) []
  let vals := [("A", 15), ("B", 2), ("C", 7)]
  let x := [15, 2, 7, 0][k % 4]!
  let wild := k / 4 % 2 == 0
  let arm := ([v "A" 15, v "C" 7], [ret (.num 41)])
  let arms := if wild then [arm] else [arm, ([v "B" 2], [ret (.num 42)])]
  { globals := [byteBuffer "s"], enums := [("Kind", vals)],
    fns := [
      { name := "scrut", params := [], body := [
        .expr (.write (.num 1) "trace" (.num 0) (.num 1)), ret (natE x)] },
      { name := "main", params := [], body := [
        .decl "count" (v "count" 3),
        matchStmt "chosen" (.intr (.cast "Kind") [call "scrut" []]) arms
          (if wild then some [ret (.var "count")] else none),
        ret (.num 0)] }] }

/-- Sweep all widths rather than just powers and a few tails. Both addresses
stay valid and overlap. The last byte, the copy result and a boolean branch
make missing or out-of-order chunks visible in stdout/exit. -/
def vectors (k : Nat) : Program :=
  let n := 16 + k % 241
  let off := 1 + k / 241 % 7
  let p := Expr.addr "buf"
  let q := Expr.bin .add p (natE off)
  let (d, s) := if k % 2 == 0 then (q, p) else (p, q)
  let last := Expr.bin .add s (natE (n - 1))
  { globals := [{ name := "buf", ty := .array .u8 272 }],
    fns := [{ name := "main", params := [], body := [
      effect .vzero [p, natE n],
      effect .store8 [last, natE (1 + k % 255)],
      .decl "copy" (.intr .vcopy [d, s, natE n]),
      .ite (.intr .viszero [d, natE n]) [ret (.num 1)] [],
      .ite (.intr .veq [d, s, natE n]) [ret (.num 2)] [],
      .ite (.lnot (.intr .veq [d, d, natE n])) [ret (.num 3)] [],
      .expr (.write (.num 1) "buf" (.num 0) (natE (n + off))),
      ret (.var "copy")] }] }

/-- Stack-passed arguments and bare/implicit return, with aligned and
unaligned writes and the same store/fence/read pattern as xo_ntcpy. -/
def calls (k : Nat) : Program :=
  let a := Expr.bin .add (.var "p") (natE ((k / 2) % 8))
  let v := natE (4294967295 + k % 2)
  { globals := [{ name := "buf", ty := .array .u8 16 }],
    fns := [
      { name := "main", params := [], body := [
        .decl "r" (call "sink" [.addr "buf", natE (k % 256), .num 9, v]),
        .decl "value" (.intr .load32 [.bin .add (.addr "buf") (natE ((k / 2) % 8))]),
        .expr (.write (.num 1) "buf" (.num 0) (.num 16)),
        effect .store32 [.addr "buf", natE (4294967295 + (if k % 7 == 0 then 1 else 0))],
        ret (.intr .wadd [.var "r", .var "value"])] },
      { name := "sink", params := ["p", "x", "y", "val"], body :=
        [effect .store64nt [a, .intr .wadd [.var "val", .var "x"]],
         effect .sfence [], effect .mfence []] ++ (if k % 2 == 0 then [.ret none] else []) }] }

/-- Padding statements so wrapper exceeds tl0c's inline threshold (~120 tokens)
while remaining a leaf function (all callees inlined). -/
def padStmts : List Stmt :=
  let names := ["a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n", "o", "p"]
  let decls := (List.range names.length).map fun idx => .decl names[idx]! (natE (idx + 1))
  let sum1 := names.foldl (fun acc nm => .bin .add acc (.var nm)) (.num 0)
  decls ++ [.decl "q" sum1, .decl "r" (.bin .add (.var "q") sum1)]

/-- First-principles call-depth edge cases: exact maxDepth (10000) and
maxDepth+1 (10001) across leaf callers with 1- and 2-deep inlined callees
(D3 regression family), inlined calls on untaken branches, in loops that run
zero times and on every path from the entry (D4 regression family), non-leaf
recursion, and calldepth() inside inlines. -/
def depthEdges (k : Nat) : Program :=
  match (k + 3) % 6 with
  | 0 =>
    -- Leaf caller calling 1-deep inlined small(): n=9997 (depth 10000, ok) vs n=9998 (depth 10001, trap)
    let n := if (k / 4) % 2 == 0 then 9997 else 9998
    { globals := [], fns := [
        { name := "small", params := [], body := [ret (.num 7)] },
        { name := "wrapper", params := [],
          body := padStmts ++ [ret (.bin .add (.bin .add (call "small" []) (.num 1)) (.bin .mul (.num 0) (.var "r")))] },
        { name := "rec", params := ["n"],
          body := [.ite (.bin .eq (.var "n") (.num 0)) [ret (call "wrapper" [])] [],
                   ret (call "rec" [.bin .sub (.var "n") (.num 1)])] },
        { name := "main", params := [], body := [ret (call "rec" [natE n])] }] }
  | 1 =>
    -- Leaf caller calling 2-deep inlined small()->tiny(): n=9996 (ok) vs n=9997 (trap)
    let n := if (k / 4) % 2 == 0 then 9996 else 9997
    { globals := [], fns := [
        { name := "tiny", params := [], body := [ret (.num 5)] },
        { name := "small", params := [], body := [ret (.bin .add (call "tiny" []) (.num 2))] },
        { name := "wrapper", params := [],
          body := padStmts ++ [ret (.bin .add (call "small" []) (.bin .mul (.num 0) (.var "r")))] },
        { name := "rec", params := ["n"],
          body := [.ite (.bin .eq (.var "n") (.num 0)) [ret (call "wrapper" [])] [],
                   ret (call "rec" [.bin .sub (.var "n") (.num 1)])] },
        { name := "main", params := [], body := [ret (call "rec" [natE n])] }] }
  | 2 =>
    -- Plain recursion at exact maxDepth (10000: n=9998 ok) vs maxDepth+1 (10001: n=9999 trap)
    let n := if (k / 4) % 2 == 0 then 9998 else 9999
    { globals := [], fns := [
        { name := "rec", params := ["n"],
          body := [.ite (.bin .eq (.var "n") (.num 0)) [ret (.num 42)] [],
                   ret (call "rec" [.bin .sub (.var "n") (.num 1)])] },
        { name := "main", params := [], body := [ret (call "rec" [natE n])] }] }
  | 3 =>
    -- D4: an inlined small() on a branch rec at depth 10000 (n=9998) takes
    -- or not: untaken returns 42, taken calls at depth 10001 and traps; at
    -- n=9997 both run (8 when taken)
    let v := (k / 6) % 4
    let n := if v % 2 == 0 then 9998 else 9997
    let take := v / 2
    { globals := [], fns := [
        { name := "small", params := [], body := [ret (.num 7)] },
        { name := "rec", params := ["n", "take"],
          body := [.ite (.bin .eq (.var "n") (.num 0))
                     [.ite (.bin .ne (.var "take") (.num 0)) [ret (.bin .add (call "small" []) (.num 1))] [],
                      ret (.num 42)] [],
                   ret (call "rec" [.bin .sub (.var "n") (.num 1), .var "take"])] },
        { name := "main", params := [], body := [ret (call "rec" [natE n, natE take])] }] }
  | 4 =>
    -- D4: an inlined small() in a loop at depth 10000 that runs m times
    -- (m=0 returns 42, m=2 traps), or on every path from rec's entry, at
    -- each level (n=9997 reaches depth 10000 inside small, n=9998 traps)
    let v := (k / 6) % 4
    if v < 2 then
      let m := 2 * v
      { globals := [], fns := [
          { name := "small", params := [], body := [ret (.num 7)] },
          { name := "rec", params := ["n", "m"],
            body := [.ite (.bin .eq (.var "n") (.num 0))
                       [.decl "i" (.num 0), .decl "s" (.num 42),
                        .while (.bin .lt (.var "i") (.var "m")) 2 [
                          .assign "s" (.bin .add (.var "s") (call "small" [])),
                          .assign "i" (.bin .add (.var "i") (.num 1))],
                        ret (.var "s")] [],
                     ret (call "rec" [.bin .sub (.var "n") (.num 1), .var "m"])] },
          { name := "main", params := [], body := [ret (call "rec" [natE 9998, natE m])] }] }
    else
      let n := if v == 2 then 9997 else 9998
      { globals := [], fns := [
          { name := "small", params := [], body := [ret (.num 7)] },
          { name := "rec", params := ["n"],
            body := [.decl "v" (call "small" []),
                     .ite (.bin .eq (.var "n") (.num 0)) [ret (.var "v")] [],
                     ret (call "rec" [.bin .sub (.var "n") (.num 1)])] },
          { name := "main", params := [], body := [ret (call "rec" [natE n])] }] }
  | _ =>
    -- calldepth() inside 1-deep and 2-deep inlined callees vs non-inlined callee
    { globals := [], fns := [
        { name := "tiny", params := [], body := [ret (.intr .calldepth [])] },
        { name := "small", params := [], body := [ret (.bin .add (.intr .calldepth []) (.bin .mul (.num 16) (call "tiny" [])))] },
        { name := "big", params := [], body := padStmts ++ [ret (.bin .add (.intr .calldepth []) (.bin .mul (.num 0) (.var "r")))] },
        { name := "main", params := [], body := [ret (.bin .add (call "small" []) (.bin .mul (.num 256) (call "big" [])))] }] }

/-- Targeted mutation of tl0c's inline depth-guard placement (D4's
preconditions, gen.tl il_entry / il_guard): an inlined callee (small(), or
mid() -> small(), 1 or 2 levels) sits in one of eight control-flow positions
(the entry path, a taken or untaken if, an else, a loop that runs 0 or 1
times, an && right operand, past an early return, after a real call), in
rec's base case or at its top (every level), with rec's depth putting the
inlined call exactly at maxDepth (10000) or one past it. A guard folded into
the prologue where some path skips the call, or one dropped where it covered
nothing, shows as exit vs SIGILL. -/
def hoistEdges (k : Nat) : Program :=
  let form := k % 8
  let c := (k / 8) % 2
  let top := (k / 16) % 2 == 1
  let lvl := 1 + (k / 32) % 2
  let over := (k / 64) % 2 == 1
  -- rec(0) runs at depth N + 2; the inlined call at depth N + 2 + lvl
  let n := 10000 - 2 - lvl + (if over then 1 else 0)
  let x : Expr := call (if lvl == 1 then "small" else "mid") []
  let add (e : Expr) : Stmt := .assign "s" (.bin .add (.var "s") e)
  let body : List Stmt := match form with
    | 0 => [add x]
    | 1 => [.ite (.bin .ne (.var "c") (.num 0)) [add x] []]
    | 2 => [.ite (.bin .eq (.var "c") (.num 0)) [add (.num 1)] [add x]]
    | 3 => [.decl "i" (.num 0),
            .while (.bin .lt (.var "i") (.var "c")) 2 [add x, .assign "i" (.bin .add (.var "i") (.num 1))]]
    | 4 => [.ite (.bin .land (.bin .ne (.var "c") (.num 0)) (.bin .eq x (.num 7))) [add (.num 1)] []]
    | 5 => [.ite (.bin .eq (.var "c") (.num 0)) [ret (.var "s")] [], add x]
    | 6 => [add (call "big" []), add x]
    | _ => [.ite (.bin .eq (.var "c") (.num 0)) [add (call "big" [])] [add x], add (.num 2)]
  let recBody : List Stmt :=
    if top then
      [.decl "s" (.num 42)] ++ body ++
      [.ite (.bin .eq (.var "n") (.num 0)) [ret (.var "s")] [],
       ret (call "rec" [.bin .sub (.var "n") (.num 1), .var "c"])]
    else
      [.ite (.bin .eq (.var "n") (.num 0)) ([.decl "s" (.num 42)] ++ body ++ [ret (.var "s")]) [],
       ret (call "rec" [.bin .sub (.var "n") (.num 1), .var "c"])]
  { globals := [], fns := [
      { name := "small", params := [], body := [ret (.num 7)] },
      { name := "mid", params := [], body := [ret (call "small" [])] },
      { name := "big", params := [], body := padStmts ++ [ret (.bin .add (.num 3) (.bin .mul (.num 0) (.var "r")))] },
      { name := "rec", params := ["n", "c"], body := recBody },
      { name := "main", params := [], body := [ret (call "rec" [natE n, natE c])] }] }

/-- First-principles arithmetic, shift, division, carry-flag peephole, and
store-width overflow trap boundary suite. -/
def overflowEdges (k : Nat) : Program :=
  let umax : Nat := 18446744073709551615
  let hi63 : Nat := 0x8000000000000000
  let lo63 : Nat := 0x7fffffffffffffff
  let subCase := k % 6
  let trap := (k / 6) % 2 == 1
  let body : List Stmt :=
    match subCase with
    | 0 =>
      -- Checked add/sub with comparison carry-flag peephole (x + (a < b), x - (a < b))
      let x := if trap then umax else umax - 1
      let a := if trap then 0 else 1
      [.decl "x" (natE x), .decl "a" (natE a), .decl "b" (.num 1),
       .decl "r" (.bin .add (.var "x") (.bin .lt (.var "a") (.var "b"))),
       ret (.bin .band (.var "r") (.num 255))]
    | 1 =>
      -- Shift-mul overflow boundary (x * 2^s and 2^s * x) for s in 1..63
      let s := 1 + (k / 12) % 63
      let lim := (1 <<< (64 - s)) - (if trap then 0 else 1)
      [.decl "x" (natE lim),
       .decl "p" (if (k / 6) % 3 == 0 then .bin .mul (.var "x") (natE (1 <<< s)) else .bin .mul (natE (1 <<< s)) (.var "x")),
       ret (.bin .band (.var "p") (.num 255))]
    | 2 =>
      -- Magic div/mod and div-test (x % d == 0) on edge divisors and 0-divisor trap
      let divs : List Nat := [3, 6, 7, 10, 12, 255, 0x7fffffffffffffff, 0x8000000000000000, umax]
      let d := if trap && (k / 12) % 4 == 0 then 0 else divs[(k / 12) % divs.length]!
      let x := [0, 1, d, umax, lo63, hi63][(k / 24) % 6]!
      [.decl "x" (natE x), .decl "d" (natE d),
       .decl "q" (.bin .div (.var "x") (.var "d")),
       .decl "r" (.bin .mod (.var "x") (.var "d")),
       ret (.bin .band (.intr .wadd [.var "q", .var "r"]) (.num 255))]
    | 3 =>
      -- Shift/rotate/sar at counts 0, 63, 64
      let sh := if trap then 64 else 63
      let x := [0, 1, lo63, hi63, umax][(k / 12) % 5]!
      [.decl "x" (natE x), .decl "s" (natE sh),
       .decl "a" (.bin .shl (.var "x") (.var "s")),
       .decl "b" (.bin .shr (.var "x") (.var "s")),
       .decl "c" (.intr .sar [.var "x", .var "s"]),
       ret (.bin .band (.intr .wadd [.intr .wadd [.var "a", .var "b"], .var "c"]) (.num 255))]
    | 4 =>
      -- adc/sbb carry-in trap boundary (0, 1 vs 2) and carry() preservation
      let ci := if trap then 2 else (k / 12) % 2
      [.decl "a" (natE umax), .decl "b" (.num 1),
       .decl "s" (.intr .adc [.var "a", .var "b", natE ci]),
       .decl "c1" (.intr .carry []),
       .decl "d" (.intr .sbb [.num 0, .num 1, .var "c1"]),
       .decl "c2" (.intr .carry []),
       ret (.bin .band (.intr .wadd [.var "s", .intr .wadd [.var "d", .var "c2"]]) (.num 255))]
    | _ =>
      -- store8 (255 vs 256) and store32 (2^32-1 vs 2^32) trap boundaries
      let v8 := if trap then 256 else 255
      let v32 := if trap then 4294967296 else 4294967295
      [.decl "p" (.intr .arenaAlloc [.num 16]),
       if (k / 12) % 2 == 0 then effect .store8 [.var "p", natE v8] else effect .store32 [.var "p", natE v32],
       ret (.bin .band (.intr .load64 [.var "p"]) (.num 255))]
  { globals := [], fns := [{ name := "main", params := [], body }] }

/-- First-principles arena allocation bounds (rounding overflow at 2^64-7,
exact 16 GiB fit vs overflow) and loop fuel boundaries (counted and uncounted
loops at N-1, N, N+1 with break/continue). -/
def arenaFuelEdges (k : Nat) : Program :=
  let umax : Nat := 18446744073709551615
  let arena16g : Nat := 17179869184
  match k % 4 with
  | 0 =>
    -- arena_alloc rounding overflow: 2^64-8 vs 2^64-7 vs 2^64-1 vs 0/1/7/8
    let sz := [0, 1, 7, 8, umax - 7, umax - 6, umax][(k / 4) % 7]!
    { globals := [], fns := [{ name := "main", params := [], body := [
        .decl "p" (.intr .arenaAlloc [natE sz]),
        ret (.bin .band (.var "p") (.num 7))] }] }
  | 1 =>
    -- arena_alloc exact 16 GiB fit vs 16 GiB + 8 overflow trap
    let extra := if (k / 4) % 2 == 0 then 8 else 16
    { globals := [], fns := [{ name := "main", params := [], body := [
        .decl "p" (.intr .arenaAlloc [natE (arena16g - 8)]),
        .decl "q" (.intr .arenaAlloc [natE extra]),
        ret (.bin .sub (.var "q") (.var "p") |> fun e => .bin .band e (.num 255))] }] }
  | 2 =>
    -- Counted loop (t0_counted) vs uncounted fuel boundary at exact N vs N+1
    let fuelN := 8
    let limit := if (k / 4) % 2 == 0 then fuelN else fuelN + 1
    { globals := [], fns := [{ name := "main", params := [], body := [
        .decl "i" (.num 0), .decl "acc" (.num 0),
        .while (.bin .lt (.var "i") (natE limit)) fuelN [
          .assign "i" (.bin .add (.var "i") (.num 1)),
          .assign "acc" (.bin .add (.var "acc") (.var "i"))
        ],
        ret (.var "acc")] }] }
  | _ =>
    -- Loop with continue and break hitting exact fuel boundary
    let stopAt := 5 + (k / 4) % 4
    { globals := [], fns := [{ name := "main", params := [], body := [
        .decl "i" (.num 0), .decl "acc" (.num 0),
        .while (.bin .lt (.var "i") (natE stopAt)) 6 [
          .assign "i" (.bin .add (.var "i") (.num 1)),
          .ite (.bin .eq (.var "i") (.num 2)) [.cont] [],
          .assign "acc" (.bin .add (.var "acc") (.var "i")),
          .ite (.bin .eq (.var "i") (.num 6)) [.brk] []
        ],
        ret (.var "acc")] }] }

/-- First-principles write bounds, global data-segment layout (bufaddr),
and range-bound propagation (t0_bm_*) across branches and loops. -/
def ubAndStateEdges (k : Nat) : Program :=
  match k % 3 with
  | 0 =>
    -- write(fd, buf, off, len) at exact length, len+1 trap, and off+len overflow trap
    let (off, len) := match (k / 3) % 4 with
      | 0 => (0, 8)
      | 1 => (4, 4)
      | 2 => (5, 4)
      | _ => (18446744073709551614, 4)
    { globals := [byteBuffer "01234567"],
      fns := [
        { name := "main", params := [], body := [
          .expr (call "noop" [.addr "trace"]),
          .decl "w" (.write (.num 1) "trace" (natE off) (natE len)),
          ret (.var "w")] },
        { name := "noop", params := ["p"], body := [effect .store8 [.var "p", .num 48]] }] }
  | 1 =>
    -- Global layout bufaddr check (D6 regression family: initialized, small, >1MiB class)
    { globals := [
        { name := "initg", ty := .array .u8 5, init := some [1, 2, 3, 4, 5] },
        { name := "smallg", ty := .array .u8 16 },
        { name := "arrg", ty := .array .u8 32 }],
      fns := [{ name := "main", params := [], body := [
        .decl "a" (.addr "initg"),
        .decl "b" (.addr "smallg"),
        .decl "c" (.addr "arrg"),
        ret (.bin .band (.intr .wadd [.intr .wadd [.var "a", .var "b"], .var "c"]) (.num 255))] }] }
  | _ =>
    -- Range-bound propagation (t0_bm_join / t0_bm_loop / t0_cond_marks) across if/else/while
    let x0 := [3, 7, 15, 255][(k / 3) % 4]!
    let take := (k / 12) % 2
    { globals := [{ name := "tbl", ty := .array .u64 16 }],
      fns := [{ name := "main", params := [], body := [
        .store "tbl" (.num 3) (.num 11),
        .store "tbl" (.num 7) (.num 22),
        .decl "x" (.bin .band (natE x0) (.num 7)),
        .ite (natE take) [.assign "x" (natE x0)] [.assign "x" (.num 3)],
        .decl "i" (.num 0),
        .while (.bin .lt (.var "i") (.num 2)) 2 [
          .assign "i" (.bin .add (.var "i") (.num 1)),
          .ite (.bin .eq (.var "i") (.num 2)) [.assign "x" (natE x0)] []
        ],
        ret (.index "tbl" (.var "x"))] }] }

def program (seed : Nat) : Program :=
  let k := seed / 9
  match seed % 9 with
  | 8 => hoistEdges k
  | 0 => places k
  | 1 => enums k
  | 2 => vectors k
  | 3 => calls k
  | 4 => depthEdges k
  | 5 => overflowEdges k
  | 6 => arenaFuelEdges k
  | _ => ubAndStateEdges k

end Tl0.Focus
