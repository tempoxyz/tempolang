/- Small programs that run the combinations random grammar rarely reaches.
   They use the same Program/Print/Parse path and shrinker as grammar cases. -/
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

def program (seed : Nat) : Program :=
  let k := seed / 4
  match seed % 4 with
  | 0 => places k
  | 1 => enums k
  | 2 => vectors k
  | _ => calls k

end Tl0.Focus
