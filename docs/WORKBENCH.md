# The language workbench (wb)

wb turns a language's definition into its front end: edit a syntax
definition and a set of binding rules, and the lexer, parser, printer and
name resolution follow, with no hand-written parser code. It is written in
tl0 (src-tl/wb/, every function checked: no `@legacy`, no `@trusted`), and
its first language is tl0 itself, defined in src-tl/wb/lang/:

| file | what |
|---|---|
| tl0.syn | tl0's syntax: token sorts, layout, reserved words, productions with constructors, priorities and associativity |
| tl0.bind | tl0's name binding: which constructs declare which names where, and which names refer |
| tl0.ds | desugarings: tl0's Rust-style forms as tree rewrites to plain tl0 |

What a definition generates is a set of tables (the lexer table, the
productions with their levels, the symbols) that one generic engine runs,
as SDF3's parse tables drive one SGLR parser. `wb gen` prints them
(tests/wb/tl0.gen) and `wb emit` writes them as a tl0 module
(src-tl/wb/gen/tl0.tl) that tl0p (src-tl/wb/tl0p.tl) builds in: a tl0
parser and printer that reads no definition at run time.

The hand-written front end (src-tl/tl0c) stays the production path. wb
runs beside it as a differential checker (tests/wb, in scripts/test.sh):
the generated tl0 front end must read every file and program of src-tl as
tl0c does before anything replaces tl0c's.

## Prior art

- **Spoofax** (metaborg): SDF3 syntax definitions generate a parse table
  for a generic SGLR parser, a pretty-printer and syntax colouring;
  productions carry constructors (`Exp.Add = Exp "+" Exp {left}`), and
  priorities and `{left}` disambiguate. Statix gives static semantics as
  constraints over scope graphs. wb's .syn notation is SDF3's (sorts,
  constructors, injections, `{bracket}`, priorities), and so is its split
  between a generic engine and tables generated from the definition.
- **Scope graphs** (rust-scopegraphs; Néron et al. 2015, van Antwerpen et
  al. 2018): scopes, labelled edges between them, declarations in scopes,
  and resolution as a query over paths, with a label order deciding
  shadowing. wb uses the restricted graph tl0 needs: one parent edge per
  scope, declarations in namespaces, and one query, "the nearest scope up
  the parent edges with this name in one of these namespaces" (a scope's
  own declarations before its parent's: shadowing). No imports or
  type-directed edges yet.
- **Abstract binding trees** (Harper's PFPL, jsiek/abstract-binding-trees):
  one generic tree whose operators declare, per child, which variables
  they bind; renaming and substitution are defined once for every
  language. wb's tree is one table for every language (production,
  children, token span), its binding is per constructor (.bind), and
  capture-free renaming (`wb rename`) is defined once over it.
- **awb** (tempoxyz/awb, the agent language workbench): per-application
  languages in a .lang file (a PEG grammar with elaboration templates and a
  security profile) elaborate to one small checked kernel, which re-checks
  every program; language changes are data, checked against accept and
  reject corpora. wb takes the same stance (definitions are data, checked
  against a corpus), its .ds rewrites are awb's elaboration templates over
  a tree, and the trusted checker stays tl0c.
- **harnesslang** (nanocode's harness language): a hand-written front end
  with an interpreter as the target-independent semantics and generated
  code tested against it. The lesson wb follows: keep the reference
  executable and test the generated thing against it, here with tl0c as
  the reference.

## Syntax definitions (.syn)

One declaration per line, `//` comments:

    language tl0
    start Program
    lexical ID = [A-Za-z_] [A-Za-z0-9_]*          a token sort and its pattern
    lexical STR = ["] ( [\\] [^] | [^"\\\n] )* ["]
    layout = "//" [^\n]*                          skipped between tokens
    reserved const struct var fn let if else ...  words an ID never is
    Program.Program = {File FS}*                  a list separated by a token sort
    Item.Fn = Attr* Priv? "fn" ID "(" {Param ","}* ")" Ret? Block
    Stmt = If                                     an injection (no node)
    Exp.Paren = "(" Exp ")" {bracket}
    Exp.Add = Exp "+" Exp {left}
    priority Exp.Call Exp.Index Exp.Field > Exp.Not > Exp.Mul Exp.Div Exp.Rem > ...

Symbols are literals, sorts, token sorts, `X*` `X+` `X?` and separated lists
`{X sep}*` `{X sep}+`. A pattern is classes, quoted text, groups,
alternation and `* + ?`, matched greedily and possessively.

What the engine makes of it (src-tl/wb/gram.tl reads it):

- **Lexer** (wb/lexer.tl): at each position the layout patterns are
  skipped, then the longest match among the token sorts' patterns and the
  grammar's punctuation literals is the token (a literal wins a tie). A
  word-like literal (`fn`, `while`) is not a token of its own: it is an ID
  whose text the parser compares, so contextual words (`priv`, `fuel`, `by`)
  stay usable as names, and a reserved word is never an ID.
- **Parser** (wb/parse.tl): recursive descent over the productions in
  order, first match wins, with backtracking. A sort's left-recursive
  productions are its operators, applied by precedence climbing over the
  priority levels (a left-associative operator's right operand needs a
  level above its own); a prefix operator's operand is parsed at its
  level. A production with a constructor makes a node whose children are
  its non-literal symbols, in order; an injection passes its child through.
- **Tree**: one table for every language (production, children, token
  span); leaves are tokens; lists and absent optionals are nodes. `wb parse`
  prints it as an ATerm.
- **Printer** (wb/tree.tl): walks a node's production symbol by symbol,
  keeping every token on its source line (synthesized ones on the current
  line). Brackets by level: as parsed, around every operator node (the
  precedence oracle below), or only where an operand's level is below what
  its place needs, so a rewritten tree prints correctly: `x -= a - b`
  desugars to `x = x - (a - b)` with no rule saying so.

## Binding rules (.bind)

    namespaces val type attr fn effect
    prelude fn exit read write ...          declared in the root scope
    keep main                               never renamed
    Program.Program: let global = new root; scope $1 global
    File.File: let file = new global; scope $1 file
    Item.Fn: let pub = $2 ? file : global; decl $3 fn in pub; let f = new cur; scope $4 f; ...
    Block.Block: let b = new cur; scope $1 b; seq $1
    Stmt.Let: decl $1 val in next
    Exp.Var: ref $1 val|type

A rule names a production's children `$1..$9`. `let V = new S` makes a scope
whose parent is S; `let V = $k ? A : B` picks by whether child k is present
(how `priv` sends an item's declaration to its file's scope instead of the
program's); `decl` declares child k's names in a scope (`decl?` declares
unless the scope has the name, else refers to it: session states, effect
names); `ref` makes child k's names references from the current scope;
`scope $k S`, `skip $k`, `with $k NS` (references in child k also see NS) and
`seq $k` (a list whose elements see the declarations of the ones before:
an element's `decl .. in next` opens a scope for the elements after it, so
a later `let x` shadows an earlier one) place the children.

Walking a tree under the rules builds the scope graph; then every
reference resolves by the one query (wb/bind.tl). The results: name
errors (`wb names`: unresolved, duplicate), the reference-to-declaration map
(`wb resolve`), and capture-free renaming of every declaration with its
references (`wb rename`).

tl0's rules record what tl0c does: functions are a namespace apart from
values (a `var sf_infer` and a `fn sf_infer` coexist in tl0c), a call names a
function or an enum (a cast), a file's `priv` items are seen only from that
file (src-tl/tl0c/scope.tl), session states and effect names are declared
by their first use, and an attribute's arguments see the function's
parameters plus attribute words (`result`, `fatal`, the stages).

## Desugaring rules (.ds)

    Stmt.SubAssign(p, e) -> Stmt.Assign(p, Exp.Sub(p, e))
    Stmt.For(v, Exp.Num("0"), Exp.Var(b), None, Block.Block(ss)) -> list(Stmt.Let(v, None, Exp.Num("0")), Stmt.While(..., Block.Block(cat(rewrite(ss, step), list(...)))))
    step: Stmt.Continue -> list(Stmt.Assign(...), Stmt.Continue)
    stop step Stmt.While Stmt.For Stmt.ForTo

A rule matches a node by pattern (constructors, variables, `_`, token text)
and builds its replacement from a template; a list result is spliced into
the list it replaces; `rewrite(t, SET)` rewrites a subtree top-down with
another rule set, which sees the rule's variables, and stops at that set's
`stop` constructors: how a `continue` in a for loop's body, but not in a loop
inside it, steps the variable first. Templates build plain trees; the
printer adds the brackets the levels need.

## For free

Compound assignment (`+= -= *= &= |= ^= <<= >>=`), `for V in A..B`,
`for V in A..=B` and `#![name]`, done by hand in tl0c's ds0_* desugarers
(src-tl/tl0c/lex.tl, about 1,700 lines with the other forms), are in wb
eleven productions in tl0.syn, two binding rules in tl0.bind (a for loop
declares its variable for the body) and eighteen rules in tl0.ds. The
commit that adds them touches only those three files, tests and the
regenerated tables (src-tl/wb/gen/tl0.tl, tests/wb/tl0.gen). The parser,
printer and resolver follow with no code:

- tests/sugar/t0_compound_sugar.tl and tests/wb/for_sugar.tl desugar to
  programs tl0c compiles to the same ELF as its own reading of the
  sugared files, which run to exit 0, with no sugar left;
- the operand of `x -= 3 - 1` is bracketed by the priority levels alone;
- `for i in ...` resolves `i` in the body to the loop's declaration
  (tests/wb/for_sugar.resolve) and not after it (tests/wb/reject_for.tl).

Not yet: a range whose fuel needs a constant folded (`for a in K + 1..N`,
which ds0 evaluates, and `0..=B`); wb leaves it unrewritten, and tests/wb
fails on any sugar left.

## Checked against tl0c (tests/wb)

tl0c builds no tree: it parses straight from its token table into code
(src-tl/tl0c/parse.tl, gen.tl). So "the same tree as the hand-written
parser" is checked through what tl0c does observe, on the whole tree:

| check | what it shows | result |
|---|---|---|
| emit | src-tl/wb/gen/tl0.tl is what `wb emit` generates from tl0.syn | regenerates byte for byte |
| parse | every .tl file under src-tl parses (wb's own included) | 728 of 728 files |
| relex | `wb print` of each tree, relexed by tl0c's own lexer (wbref, src-tl/wb/ref.tl), gives the source's tokens on the source's lines: the tree holds every token, in order | 728 of 728 |
| embed | tl0p, the engine with the generated tables built in, makes wb's trees | 728 of 728 |
| prec | the precedence oracle: for every ordered pair of tl0's 18 binary operators, and `!` before each, X op1 Y op2 Z as written and as wb brackets it (`wb parens`) run to the same output under tl0c, with values that tell the groupings apart and trap in neither (tests/wb/prec_gen.py); a tl0.syn with + - and * / % swapped fails it | 330 cases (12 pairs no values tell apart) |
| names | every program (src-tl/tlc.files, src-tl/tests/*.files) resolves with no name error but the known one | 120 programs |
| scope | every reference wb resolves to a declaration has that declaration's symbol after tl0c's file scopes (wbref scope: the priv renaming) | about 3.5 million references in the 120 |
| rename | every declaration and its references renamed (`x` to `x_w123`) compiles to the same ELF: alpha-equivalence against tl0c's own resolution of locals, globals, priv, attributes, enums, sessions and units | 10 programs by default; all 116 src-tl/tests programs by hand (TL_HEAVY=1 runs those and tlc's) |
| reject | six programs with a name error: wb reports it and tl0c rejects the program, or accepts it as recorded | 5 agree, 1 recorded |
| sugar | the For free forms: tl0c's ELF for the sugared file | 2 programs |

What the differential found:

- An undeclared type name on a parameter or a let is accepted by tl0c as
  u64 (a var's is error 24). In the net_resolver test program
  (src-tl/tests/net_resolver.files) `rv_cert(ok: CertOk, ..)` names a sealed
  type whose declaration (consensus/verify.tl) is not in that build, so
  the sealed check does not apply to it there. wb reports it
  (tests/wb/names.expected).
- `for i in 0..N { }` leaves `i` declared after the loop: ds0_for emits
  `let i = 0;` in the enclosing block. tl0.bind scopes it to the body, as
  Rust does; tests/wb/reject_for.tl records the difference.
- tl0 has no unary minus (tl0c rejects `-x`), so the grammar has none; fuel
  is one token, a number or a name (`fuel K - 1` is error 10).
- Before the first build of wbref, `wb names` on its build list reported
  the one function tlc.tl defines for the files it leaves out
  (`tlc_eflush`): tl0c's error 43, found without a build.

## Commands

    wb gen SYN               the generated tables (tests/wb/tl0.gen)
    wb emit SYN              the tables as a tl0 module (src-tl/wb/gen/)
    wb tokens SYN < prog     tokens
    wb parse SYN < prog      the tree (ATerm)
    wb check SYN < prog      parse only
    wb print SYN < prog      printed back, lines kept
    wb parens SYN < prog     every operator bracketed
    wb unparen SYN < prog    brackets only where levels need them
    wb resolve SYN BIND      the reference map
    wb names SYN BIND        name errors (exit 1)
    wb rename SYN BIND       every declaration renamed
    wb desugar SYN DS        rewritten and printed
    wb names2 SYN BIND DS    name errors of the desugared program
    tl0p check|parse|print   tl0's front end with the tables built in

Build: `scripts/build0.sh -o wb $(sed 's|^|src-tl/|' src-tl/tests/wb.files)`;
tl0p from src-tl/tests/tl0p.files, and wbref from src-tl/tests/wbref.files
(tlc's files and src-tl/wb/ref.tl, a tlc-sized build). A program is files
joined with the 0x1c separator, as build0 reads them. `sh tests/wb/run.sh
WB WBREF TL0C` runs the differential (WBREF `-` builds it).

## Next

- tl-ledger's .syn: its parser (src-tl/parse.tl) does build a tree, with
  a canonical dump (drivers/parse.tl), so its differential can compare
  trees directly; 497 tl-ledger files are the corpus.
- Specialize the engine to the emitted tables (a parse function per
  production instead of one interpreter), measure it against tl0c's front
  end, then move tl0c's checks (units, sessions, effects) to constraints
  over the same tree.
- Scope graph edges beyond the parent (imports, for `use std::...`), and
  queries with an explicit label order.
- Constant folding in .ds templates (the fuel of `for a in K + 1..N`), and a
  block around a desugared for so its variable stays in the loop.
- Editor services from the same definition: colouring from token sorts and
  reserved words, outline from constructors, go-to-definition from
  `wb resolve`.
