/-
  exec/word.tl's 256-bit add (w_add_c_s and the w_store4 it calls), as the
  parser reads lean/examples/word_add.tl (a verbatim copy, which
  scripts/audit.sh checks against word.tl). Generated with tl0lean ast
  examples/word_add.tl; the #guard checks it is still what the parser reads
  from the copy, which wordAddSrc includes.
-/
import Tl0.Parse

namespace Tl0.Examples

def wordAddSrc : String := include_str "../examples/word_add.tl"

def wordAdd : Program :=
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
          { name := "w_add_c",
            params := ["d", "a", "b"],
            body := [Tl0.Stmt.ret
                       (some (Tl0.Expr.call "w_add_c_s" [Tl0.Expr.var "d", Tl0.Expr.var "a", Tl0.Expr.var "b"]))] },
          { name := "w_add_c_s",
            params := ["d", "a", "b"],
            body := [Tl0.Stmt.decl "a0" (Tl0.Expr.intr (Tl0.Intr.load64) [Tl0.Expr.var "a"]),
                     Tl0.Stmt.decl
                       "a1"
                       (Tl0.Expr.intr
                         (Tl0.Intr.load64)
                         [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "a") (Tl0.Expr.num 0x0000000000000008#64)]),
                     Tl0.Stmt.decl
                       "a2"
                       (Tl0.Expr.intr
                         (Tl0.Intr.load64)
                         [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "a") (Tl0.Expr.num 0x0000000000000010#64)]),
                     Tl0.Stmt.decl
                       "a3"
                       (Tl0.Expr.intr
                         (Tl0.Intr.load64)
                         [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "a") (Tl0.Expr.num 0x0000000000000018#64)]),
                     Tl0.Stmt.decl "b0" (Tl0.Expr.intr (Tl0.Intr.load64) [Tl0.Expr.var "b"]),
                     Tl0.Stmt.decl
                       "b1"
                       (Tl0.Expr.intr
                         (Tl0.Intr.load64)
                         [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "b") (Tl0.Expr.num 0x0000000000000008#64)]),
                     Tl0.Stmt.decl
                       "b2"
                       (Tl0.Expr.intr
                         (Tl0.Intr.load64)
                         [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "b") (Tl0.Expr.num 0x0000000000000010#64)]),
                     Tl0.Stmt.decl
                       "b3"
                       (Tl0.Expr.intr
                         (Tl0.Intr.load64)
                         [Tl0.Expr.bin (Tl0.BinOp.add) (Tl0.Expr.var "b") (Tl0.Expr.num 0x0000000000000018#64)]),
                     Tl0.Stmt.decl "r0" (Tl0.Expr.intr (Tl0.Intr.wadd) [Tl0.Expr.var "a0", Tl0.Expr.var "b0"]),
                     Tl0.Stmt.decl "c" (Tl0.Expr.bin (Tl0.BinOp.lt) (Tl0.Expr.var "r0") (Tl0.Expr.var "a0")),
                     Tl0.Stmt.decl "s1" (Tl0.Expr.intr (Tl0.Intr.wadd) [Tl0.Expr.var "a1", Tl0.Expr.var "b1"]),
                     Tl0.Stmt.decl "c1" (Tl0.Expr.bin (Tl0.BinOp.lt) (Tl0.Expr.var "s1") (Tl0.Expr.var "a1")),
                     Tl0.Stmt.decl "r1" (Tl0.Expr.intr (Tl0.Intr.wadd) [Tl0.Expr.var "s1", Tl0.Expr.var "c"]),
                     Tl0.Stmt.assign
                       "c"
                       (Tl0.Expr.bin
                         (Tl0.BinOp.bor)
                         (Tl0.Expr.var "c1")
                         (Tl0.Expr.bin (Tl0.BinOp.lt) (Tl0.Expr.var "r1") (Tl0.Expr.var "s1"))),
                     Tl0.Stmt.decl "s2" (Tl0.Expr.intr (Tl0.Intr.wadd) [Tl0.Expr.var "a2", Tl0.Expr.var "b2"]),
                     Tl0.Stmt.decl "c2" (Tl0.Expr.bin (Tl0.BinOp.lt) (Tl0.Expr.var "s2") (Tl0.Expr.var "a2")),
                     Tl0.Stmt.decl "r2" (Tl0.Expr.intr (Tl0.Intr.wadd) [Tl0.Expr.var "s2", Tl0.Expr.var "c"]),
                     Tl0.Stmt.assign
                       "c"
                       (Tl0.Expr.bin
                         (Tl0.BinOp.bor)
                         (Tl0.Expr.var "c2")
                         (Tl0.Expr.bin (Tl0.BinOp.lt) (Tl0.Expr.var "r2") (Tl0.Expr.var "s2"))),
                     Tl0.Stmt.decl "s3" (Tl0.Expr.intr (Tl0.Intr.wadd) [Tl0.Expr.var "a3", Tl0.Expr.var "b3"]),
                     Tl0.Stmt.decl "c3" (Tl0.Expr.bin (Tl0.BinOp.lt) (Tl0.Expr.var "s3") (Tl0.Expr.var "a3")),
                     Tl0.Stmt.decl "r3" (Tl0.Expr.intr (Tl0.Intr.wadd) [Tl0.Expr.var "s3", Tl0.Expr.var "c"]),
                     Tl0.Stmt.assign
                       "c"
                       (Tl0.Expr.bin
                         (Tl0.BinOp.bor)
                         (Tl0.Expr.var "c3")
                         (Tl0.Expr.bin (Tl0.BinOp.lt) (Tl0.Expr.var "r3") (Tl0.Expr.var "s3"))),
                     Tl0.Stmt.expr
                       (Tl0.Expr.call
                         "w_store4"
                         [Tl0.Expr.var "d",
                          Tl0.Expr.var "r0",
                          Tl0.Expr.var "r1",
                          Tl0.Expr.var "r2",
                          Tl0.Expr.var "r3"]),
                     Tl0.Stmt.ret (some (Tl0.Expr.var "c"))] }] }

#guard (match Parse.program wordAddSrc with | .ok p => p == wordAdd | .error _ => false)

end Tl0.Examples
