/-
  exec/word.tl's 256-bit negation (w_neg_s, the w_neg that calls it and
  the w_store4 and w_store4_s it calls), as the parser reads
  lean/examples/word_neg.tl (a verbatim copy of those definitions).
  Generated with tl0lean ast examples/word_neg.tl; the #guard checks it is
  still what the parser reads from the copy, which wordNegSrc includes.
-/
import Tl0.Parse

namespace Tl0.Examples

def wordNegSrc : String := include_str "../examples/word_neg.tl"

def wordNeg : Program :=
{ globals := [],
  fns := [{ name := "w_store4",
            params := ["d", "l0", "l1", "l2", "l3"],
            body := [Tl0.Stmt.ret
                       (some (Tl0.Expr.call
                          "w_store4_s"
                          [Tl0.Expr.var "d",
                           Tl0.Expr.var "l0",
                           Tl0.Expr.var "l1",
                           Tl0.Expr.var "l2",
                           Tl0.Expr.var "l3"]))] },
          { name := "w_store4_s",
            params := ["d", "l0", "l1", "l2", "l3"],
            body := [Tl0.Stmt.expr (Tl0.Expr.intr (Tl0.Intr.store64) [Tl0.Expr.var "d", Tl0.Expr.var "l0"]),
                     Tl0.Stmt.expr
                       (Tl0.Expr.intr
                         (Tl0.Intr.store64)
                         [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "d") (Tl0.Expr.num 0x0000000000000008#64),
                          Tl0.Expr.var "l1"]),
                     Tl0.Stmt.expr
                       (Tl0.Expr.intr
                         (Tl0.Intr.store64)
                         [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "d") (Tl0.Expr.num 0x0000000000000010#64),
                          Tl0.Expr.var "l2"]),
                     Tl0.Stmt.expr
                       (Tl0.Expr.intr
                         (Tl0.Intr.store64)
                         [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "d") (Tl0.Expr.num 0x0000000000000018#64),
                          Tl0.Expr.var "l3"]),
                     Tl0.Stmt.ret (some (Tl0.Expr.num 0x0000000000000000#64))] },
          { name := "w_neg",
            params := ["d", "a"],
            body := [Tl0.Stmt.ret (some (Tl0.Expr.call "w_neg_s" [Tl0.Expr.var "d", Tl0.Expr.var "a"]))] },
          { name := "w_neg_s",
            params := ["d", "a"],
            body := [Tl0.Stmt.decl "l0" (Tl0.Expr.intr (Tl0.Intr.load64) [Tl0.Expr.var "a"]),
                     Tl0.Stmt.decl
                       "l1"
                       (Tl0.Expr.intr
                         (Tl0.Intr.load64)
                         [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "a") (Tl0.Expr.num 0x0000000000000008#64)]),
                     Tl0.Stmt.decl
                       "l2"
                       (Tl0.Expr.intr
                         (Tl0.Intr.load64)
                         [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "a") (Tl0.Expr.num 0x0000000000000010#64)]),
                     Tl0.Stmt.decl
                       "l3"
                       (Tl0.Expr.intr
                         (Tl0.Intr.load64)
                         [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "a") (Tl0.Expr.num 0x0000000000000018#64)]),
                     Tl0.Stmt.decl
                       "r0"
                       (Tl0.Expr.intr (Tl0.Intr.wsub) [Tl0.Expr.num 0x0000000000000000#64, Tl0.Expr.var "l0"]),
                     Tl0.Stmt.decl
                       "w"
                       (Tl0.Expr.bin (Tl0.BinOp.ne) (Tl0.Expr.var "l0") (Tl0.Expr.num 0x0000000000000000#64)),
                     Tl0.Stmt.decl
                       "r1"
                       (Tl0.Expr.intr
                         (Tl0.Intr.wsub)
                         [Tl0.Expr.intr (Tl0.Intr.wsub) [Tl0.Expr.num 0x0000000000000000#64, Tl0.Expr.var "l1"],
                          Tl0.Expr.var "w"]),
                     Tl0.Stmt.assign
                       "w"
                       (Tl0.Expr.bin
                         (Tl0.BinOp.ne)
                         (Tl0.Expr.bin (Tl0.BinOp.bor) (Tl0.Expr.var "l1") (Tl0.Expr.var "w"))
                         (Tl0.Expr.num 0x0000000000000000#64)),
                     Tl0.Stmt.decl
                       "r2"
                       (Tl0.Expr.intr
                         (Tl0.Intr.wsub)
                         [Tl0.Expr.intr (Tl0.Intr.wsub) [Tl0.Expr.num 0x0000000000000000#64, Tl0.Expr.var "l2"],
                          Tl0.Expr.var "w"]),
                     Tl0.Stmt.assign
                       "w"
                       (Tl0.Expr.bin
                         (Tl0.BinOp.ne)
                         (Tl0.Expr.bin (Tl0.BinOp.bor) (Tl0.Expr.var "l2") (Tl0.Expr.var "w"))
                         (Tl0.Expr.num 0x0000000000000000#64)),
                     Tl0.Stmt.decl
                       "r3"
                       (Tl0.Expr.intr
                         (Tl0.Intr.wsub)
                         [Tl0.Expr.intr (Tl0.Intr.wsub) [Tl0.Expr.num 0x0000000000000000#64, Tl0.Expr.var "l3"],
                          Tl0.Expr.var "w"]),
                     Tl0.Stmt.ret
                       (some (Tl0.Expr.call
                          "w_store4"
                          [Tl0.Expr.var "d",
                           Tl0.Expr.var "r0",
                           Tl0.Expr.var "r1",
                           Tl0.Expr.var "r2",
                           Tl0.Expr.var "r3"]))] }] }

#guard (match Parse.program wordNegSrc with | .ok p => p == wordNeg | .error _ => false)

end Tl0.Examples
