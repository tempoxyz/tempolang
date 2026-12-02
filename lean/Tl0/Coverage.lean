/- A source-surface inventory, not runtime branch coverage. Count forms in
   the AST that Print emits (before Parse lowers or folds anything else). -/
import Tl0.Print

namespace Tl0.Coverage
open Tl0.Surface

def forms : List String :=
  (Intr.all.map (·.name)) ++ ["write", "bufaddr"] ++
  (["+", "-", "*", "/", "%", "&", "|", "^", "<<", ">>", "==", "!=", "<", "<=", ">", ">=",
    "&&", "||", "!"].map ("op:" ++ ·)) ++
  ["global:scalar", "global:array", "global:init", "global:agg", "struct", "enum",
   "enum:variant", "enum:count", "enum:cast", "match:exhaustive", "match:wildcard", "match:group",
   "place:load", "place:store", "place:field-index", "place:index-field", "place:index-index",
   "place:call-index", "place:field-field", "call", "call:buffer", "call:stack-args",
   "let", "assign", "index:load", "index:store", "expr-stmt", "if", "else", "else-if",
   "while", "break", "continue", "return", "return:void", "return:fallthrough"]

def stepKind : Step → String
  | .idx _ => "index"
  | .fld _ => "field"

def stepForms : List Step → List String
  | a :: b :: rest => s!"place:{stepKind a}-{stepKind b}" :: stepForms (b :: rest)
  | _ => []

mutual
partial def exprForms (e : Expr) : List String :=
  match e with
  | .num _ | .var _ => []
  | .addr _ => ["bufaddr"]
  | .index _ i => "index:load" :: exprForms i
  | .bin o a b => ("op:" ++ Print.BinOp.tok o) :: (exprForms a ++ exprForms b)
  | .lnot e => "op:!" :: exprForms e
  | .call _ args => ["call"] ++ (if args.length > 3 then ["call:stack-args"] else []) ++
      args.flatMap (fun a => match a with | .addr _ => ["call:buffer"] | _ => exprForms a)
  | .write f _ o n => ["write"] ++ exprForms f ++ exprForms o ++ exprForms n
  | .intr i args =>
    match i, args with
    | .load8, [a] | .load64, [a] =>
      match placeView a with
      | some (_, steps) => "place:load" :: placeForms steps
      | none => i.name :: exprForms a
    | .variant _ "count" _, [] => ["enum:count"]
    | .variant .., [] => ["enum:variant"]
    | .cast _, [x] => "enum:cast" :: exprForms x
    | _, _ => i.name :: args.flatMap exprForms

partial def placeForms (steps : List Step) : List String :=
  stepForms steps ++ steps.flatMap fun s => match s with
    | .idx (.call f args) => "place:call-index" :: exprForms (.call f args)
    | .idx e => exprForms e
    | .fld _ => []
end

mutual
partial def stmtForms (s : Stmt) : List String :=
  match matchView s with
  | some (e, arms, wild) =>
    (if wild.isSome then "match:wildcard" else "match:exhaustive") ::
    (if arms.any (fun (vs, _) => vs.length > 1) then ["match:group"] else []) ++
    exprForms e ++ arms.flatMap (fun (vs, b) => vs.flatMap exprForms ++ blockForms b) ++
    blockForms (wild.getD [])
  | none => match s with
    | .decl _ e => "let" :: exprForms e
    | .assign _ e => "assign" :: exprForms e
    | .store _ i e => ["index:store"] ++ exprForms i ++ exprForms e
    | .expr (.intr i [a, v]) =>
      if i == .store8 || i == .store64 then
        match placeView a with
        | some (_, steps) => ["place:store"] ++ placeForms steps ++ exprForms v
        | none => "expr-stmt" :: exprForms (.intr i [a, v])
      else "expr-stmt" :: exprForms (.intr i [a, v])
    | .expr e => "expr-stmt" :: exprForms e
    | .ite c t f =>
      ["if"] ++ (match f with | [] => [] | [.ite ..] => ["else-if"] | _ => ["else"]) ++
        exprForms c ++ blockForms t ++ blockForms f
    | .while c _ b => ["while"] ++ exprForms c ++ blockForms b
    | .ret (some e) => "return" :: exprForms e
    | .ret none => ["return:void"]
    | .brk => ["break"]
    | .cont => ["continue"]

partial def blockForms (b : List Stmt) : List String := b.flatMap stmtForms
end

def sourceForms (p : Program) : List String :=
  (if p.structs.isEmpty then [] else ["struct"]) ++ (if p.enums.isEmpty then [] else ["enum"]) ++
  p.globals.flatMap (fun g => (match g.ty with
    | .scalar _ => ["global:scalar"] | .array .. => ["global:array"] | .agg .. => ["global:agg"]) ++
    (if g.init.isSome then ["global:init"] else [])) ++
  p.fns.flatMap (fun f => (match f.body.getLast? with | some (.ret _) => [] | _ => ["return:fallthrough"]) ++
    blockForms f.body)

end Tl0.Coverage
