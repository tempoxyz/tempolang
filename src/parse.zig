//! Lexer and parser for .tl files.
//!
//! program  := "ledger" ident ";" item*
//! item     := "state" ident ":" type ";"
//!           | "invariant" ident ":" (sum "==" ident | ident "==" sum | cond) ";"
//!           | "op" ident "(" [param ("," param)*] ")" block
//! type     := "u256" | "map" "[" "address" "]" ["[" "address" "]"] "u256"
//! param    := ident ":" ("address" | "u256")
//! block    := "{" stmt* "}"
//! stmt     := "require" cond "else" ident ";"
//!           | "let" ident "=" expr ";"
//!           | lvalue ("=" | "+=" | "-=") expr ";"
//!           | "if" cond block ["else" (block | if-stmt)]
//! cond     := atom ("&&" atom)*
//! atom     := expr cmp expr          (or two address parameters with == / !=)
//! expr     := term (("+" | "-") term)*
//! term     := number | "max_u256" | "max_u128" | "(" expr ")" | ident ["[" ident "]" ["[" ident "]"]]

const std = @import("std");
const ast = @import("ast.zig");
const diag_mod = @import("diag.zig");

const Allocator = std.mem.Allocator;
const Diag = diag_mod.Diag;

pub const Tag = enum {
    ident,
    number,
    lparen,
    rparen,
    lbrace,
    rbrace,
    lbracket,
    rbracket,
    colon,
    semicolon,
    comma,
    assign,
    plus_assign,
    minus_assign,
    plus,
    minus,
    eq,
    ne,
    le,
    lt,
    ge,
    gt,
    and_and,
    eof,
};

pub const Token = struct {
    tag: Tag,
    start: u32,
    end: u32,
    line: u32,
};

pub const Error = error{ ParseFailed, OutOfMemory };

/// Bounds of v0: they keep the checker's work small and bounded.
pub const max_states = 16;
pub const max_params = 6;
pub const max_locals = 8;

/// Names the generated Zig code uses, or Zig keywords and primitive types.
const reserved = [_][]const u8{
    "s",        "std",   "assert", "Address",  "Var",               "Error",     "Op",       "delta",
    "dispatch", "args",  "op",     "var_keys", "assert_invariants", "max_u256",  "max_u128", "sum",
    "ledger",   "state", "map",    "address",  "u256",              "invariant", "require",  "else",
    "let",      "if",    "true",   "false",    "null",              "undefined", "error",    "return",
};

pub fn lex(arena: Allocator, src: []const u8, diag: *Diag) Error![]Token {
    var toks: std.ArrayList(Token) = .empty;
    var i: usize = 0;
    var line: u32 = 1;
    while (true) {
        while (i < src.len) {
            const c = src[i];
            if (c == '\n') {
                line += 1;
                i += 1;
            } else if (c == ' ' or c == '\t' or c == '\r') {
                i += 1;
            } else if (c == '/' and i + 1 < src.len and src[i + 1] == '/') {
                while (i < src.len and src[i] != '\n') i += 1;
            } else break;
        }
        if (i >= src.len) {
            try toks.append(arena, .{ .tag = .eof, .start = @intCast(i), .end = @intCast(i), .line = line });
            return toks.items;
        }
        const start = i;
        const c = src[i];
        var tag: Tag = undefined;
        if (std.ascii.isAlphabetic(c) or c == '_') {
            while (i < src.len and (std.ascii.isAlphanumeric(src[i]) or src[i] == '_')) i += 1;
            tag = .ident;
        } else if (std.ascii.isDigit(c)) {
            while (i < src.len and (std.ascii.isAlphanumeric(src[i]) or src[i] == '_')) i += 1;
            tag = .number;
        } else {
            const two: []const u8 = if (i + 1 < src.len) src[i .. i + 2] else "";
            const pairs = [_]struct { []const u8, Tag }{
                .{ "+=", .plus_assign }, .{ "-=", .minus_assign }, .{ "==", .eq },
                .{ "!=", .ne },          .{ "<=", .le },           .{ ">=", .ge },
                .{ "&&", .and_and },
            };
            var matched = false;
            for (pairs) |p| {
                if (std.mem.eql(u8, two, p[0])) {
                    tag = p[1];
                    i += 2;
                    matched = true;
                    break;
                }
            }
            if (!matched) {
                tag = switch (c) {
                    '(' => .lparen,
                    ')' => .rparen,
                    '{' => .lbrace,
                    '}' => .rbrace,
                    '[' => .lbracket,
                    ']' => .rbracket,
                    ':' => .colon,
                    ';' => .semicolon,
                    ',' => .comma,
                    '=' => .assign,
                    '+' => .plus,
                    '-' => .minus,
                    '<' => .lt,
                    '>' => .gt,
                    else => {
                        diag.* = .{ .kind = .syntax, .line = line, .message = try std.fmt.allocPrint(arena, "unexpected character '{c}'", .{c}) };
                        return error.ParseFailed;
                    },
                };
                i += 1;
            }
        }
        try toks.append(arena, .{ .tag = tag, .start = @intCast(start), .end = @intCast(i), .line = line });
    }
}

pub const Parser = struct {
    arena: Allocator,
    src: []const u8,
    toks: []const Token,
    pos: usize = 0,
    diag: *Diag,
    states: std.ArrayList(ast.State) = .empty,
    invariants: std.ArrayList(ast.Invariant) = .empty,
    ops: std.ArrayList(ast.Op) = .empty,
    exprs: std.ArrayList(ast.Expr) = .empty,
    params: std.ArrayList(ast.Param) = .empty,
    locals: std.ArrayList([]const u8) = .empty,
    in_op: bool = false,

    fn peek(p: *Parser) Token {
        return p.toks[p.pos];
    }

    fn peekAt(p: *Parser, n: usize) Token {
        return p.toks[@min(p.pos + n, p.toks.len - 1)];
    }

    fn text(p: *Parser, t: Token) []const u8 {
        return p.src[t.start..t.end];
    }

    fn fail(p: *Parser, kind: diag_mod.Kind, line: u32, comptime fmt: []const u8, args: anytype) Error {
        p.diag.* = .{ .kind = kind, .line = line, .message = try std.fmt.allocPrint(p.arena, fmt, args) };
        return error.ParseFailed;
    }

    fn expect(p: *Parser, tag: Tag) Error!Token {
        const t = p.peek();
        if (t.tag != tag) return p.fail(.syntax, t.line, "expected {s}, found '{s}'", .{ @tagName(tag), p.text(t) });
        p.pos += 1;
        return t;
    }

    fn isWord(p: *Parser, t: Token, word: []const u8) bool {
        return t.tag == .ident and std.mem.eql(u8, p.text(t), word);
    }

    fn expectWord(p: *Parser, word: []const u8) Error!Token {
        const t = p.peek();
        if (!p.isWord(t, word)) return p.fail(.syntax, t.line, "expected '{s}', found '{s}'", .{ word, p.text(t) });
        p.pos += 1;
        return t;
    }

    fn newName(p: *Parser) Error![]const u8 {
        const t = try p.expect(.ident);
        const name = p.text(t);
        for (reserved) |r| {
            if (std.mem.eql(u8, r, name)) return p.fail(.name, t.line, "'{s}' is reserved", .{name});
        }
        if (std.zig.Token.getKeyword(name) != null or std.zig.isPrimitive(name) or std.mem.startsWith(u8, name, "pre_")) {
            return p.fail(.name, t.line, "'{s}' is reserved (a Zig keyword, type or generated name)", .{name});
        }
        if (p.findState(name) != null or p.findParam(name) != null or p.findLocal(name) != null) {
            return p.fail(.name, t.line, "'{s}' is already declared", .{name});
        }
        for (p.ops.items) |o| if (std.mem.eql(u8, o.name, name)) return p.fail(.name, t.line, "'{s}' is already declared", .{name});
        for (p.invariants.items) |inv| if (std.mem.eql(u8, inv.name, name)) return p.fail(.name, t.line, "'{s}' is already declared", .{name});
        return name;
    }

    fn findState(p: *Parser, name: []const u8) ?u8 {
        for (p.states.items, 0..) |st, i| if (std.mem.eql(u8, st.name, name)) return @intCast(i);
        return null;
    }

    fn findParam(p: *Parser, name: []const u8) ?u8 {
        if (!p.in_op) return null;
        for (p.params.items, 0..) |pr, i| if (std.mem.eql(u8, pr.name, name)) return @intCast(i);
        return null;
    }

    fn findLocal(p: *Parser, name: []const u8) ?u8 {
        if (!p.in_op) return null;
        for (p.locals.items, 0..) |l, i| if (std.mem.eql(u8, l, name)) return @intCast(i);
        return null;
    }

    fn addExpr(p: *Parser, e: ast.Expr) Error!ast.ExprId {
        try p.exprs.append(p.arena, e);
        return @intCast(p.exprs.items.len - 1);
    }

    pub fn parseProgram(p: *Parser) Error!ast.Program {
        _ = try p.expectWord("ledger");
        const name = p.text(try p.expect(.ident));
        _ = try p.expect(.semicolon);
        while (p.peek().tag != .eof) {
            const t = p.peek();
            if (p.isWord(t, "state")) {
                try p.parseState();
            } else if (p.isWord(t, "invariant")) {
                try p.parseInvariant();
            } else if (p.isWord(t, "op")) {
                try p.parseOp();
            } else {
                return p.fail(.syntax, t.line, "expected 'state', 'invariant' or 'op', found '{s}'", .{p.text(t)});
            }
        }
        return .{
            .name = name,
            .states = p.states.items,
            .invariants = p.invariants.items,
            .ops = p.ops.items,
            .exprs = p.exprs.items,
        };
    }

    fn parseState(p: *Parser) Error!void {
        const kw = try p.expectWord("state");
        const name = try p.newName();
        _ = try p.expect(.colon);
        var kind: ast.StateKind = .scalar;
        if (p.isWord(p.peek(), "map")) {
            p.pos += 1;
            _ = try p.expect(.lbracket);
            _ = try p.expectWord("address");
            _ = try p.expect(.rbracket);
            kind = .map1;
            if (p.peek().tag == .lbracket) {
                p.pos += 1;
                _ = try p.expectWord("address");
                _ = try p.expect(.rbracket);
                kind = .map2;
            }
        }
        _ = try p.expectWord("u256");
        _ = try p.expect(.semicolon);
        if (p.states.items.len >= max_states) return p.fail(.limit, kw.line, "more than {d} state variables", .{max_states});
        try p.states.append(p.arena, .{ .name = name, .kind = kind, .line = kw.line });
    }

    fn parseInvariant(p: *Parser) Error!void {
        const kw = try p.expectWord("invariant");
        const name = try p.newName();
        _ = try p.expect(.colon);
        const start = p.peek().start;
        var kind: ast.Invariant.Kind = undefined;
        if (p.isWord(p.peek(), "sum")) {
            const m = try p.parseSum();
            _ = try p.expect(.eq);
            kind = .{ .conserve = .{ .map = m, .scalar = try p.parseScalarName() } };
        } else if (p.peek().tag == .ident and p.peekAt(1).tag == .eq and p.isWord(p.peekAt(2), "sum")) {
            const s = try p.parseScalarName();
            _ = try p.expect(.eq);
            kind = .{ .conserve = .{ .map = try p.parseSum(), .scalar = s } };
        } else {
            const cond = try p.parseCond();
            for (cond) |a| {
                switch (a) {
                    .cmp => |c| if (c.op == .ne) return p.fail(.syntax, kw.line, "invariant '{s}': != is not a linear invariant", .{name}),
                    .addr => unreachable,
                }
            }
            kind = .{ .scalar = cond };
        }
        const end_tok = try p.expect(.semicolon);
        try p.invariants.append(p.arena, .{ .name = name, .line = kw.line, .text = p.src[start..end_tok.start], .kind = kind });
    }

    fn parseSum(p: *Parser) Error!u8 {
        _ = try p.expectWord("sum");
        _ = try p.expect(.lparen);
        const t = try p.expect(.ident);
        _ = try p.expect(.rparen);
        const idx = p.findState(p.text(t)) orelse return p.fail(.name, t.line, "unknown state '{s}'", .{p.text(t)});
        if (p.states.items[idx].kind == .scalar) return p.fail(.type, t.line, "sum() needs a map, '{s}' is a scalar", .{p.text(t)});
        return idx;
    }

    fn parseScalarName(p: *Parser) Error!u8 {
        const t = try p.expect(.ident);
        const idx = p.findState(p.text(t)) orelse return p.fail(.name, t.line, "unknown state '{s}'", .{p.text(t)});
        if (p.states.items[idx].kind != .scalar) return p.fail(.type, t.line, "'{s}' is not a scalar", .{p.text(t)});
        return idx;
    }

    fn parseOp(p: *Parser) Error!void {
        const kw = try p.expectWord("op");
        const name = try p.newName();
        p.params = .empty;
        p.locals = .empty;
        p.in_op = true;
        defer p.in_op = false;
        _ = try p.expect(.lparen);
        while (p.peek().tag != .rparen) {
            if (p.params.items.len > 0) _ = try p.expect(.comma);
            const pname = try p.newName();
            _ = try p.expect(.colon);
            const tt = p.peek();
            const ty: ast.Type = if (p.isWord(tt, "address")) .address else if (p.isWord(tt, "u256")) .u256 else return p.fail(.syntax, tt.line, "expected 'address' or 'u256', found '{s}'", .{p.text(tt)});
            p.pos += 1;
            if (p.params.items.len >= max_params) return p.fail(.limit, tt.line, "op '{s}': more than {d} parameters", .{ name, max_params });
            try p.params.append(p.arena, .{ .name = pname, .ty = ty });
        }
        _ = try p.expect(.rparen);
        const body = try p.parseBlock();
        try p.ops.append(p.arena, .{
            .name = name,
            .line = kw.line,
            .params = p.params.items,
            .locals = p.locals.items,
            .body = body,
        });
    }

    fn parseBlock(p: *Parser) Error![]const ast.Stmt {
        _ = try p.expect(.lbrace);
        var stmts: std.ArrayList(ast.Stmt) = .empty;
        while (p.peek().tag != .rbrace) {
            try stmts.append(p.arena, try p.parseStmt());
        }
        _ = try p.expect(.rbrace);
        return stmts.items;
    }

    fn parseStmt(p: *Parser) Error!ast.Stmt {
        const first = p.peek();
        if (p.isWord(first, "require")) {
            p.pos += 1;
            const cond = try p.parseCond();
            _ = try p.expectWord("else");
            const err = p.text(try p.expect(.ident));
            const semi = try p.expect(.semicolon);
            return .{ .line = first.line, .text = p.src[first.start..semi.end], .kind = .{ .require = .{ .cond = cond, .err = err } } };
        }
        if (p.isWord(first, "let")) {
            p.pos += 1;
            const name = try p.newName();
            _ = try p.expect(.assign);
            const e = try p.parseExpr();
            const semi = try p.expect(.semicolon);
            if (p.locals.items.len >= max_locals) return p.fail(.limit, first.line, "more than {d} let bindings", .{max_locals});
            try p.locals.append(p.arena, name);
            return .{ .line = first.line, .text = p.src[first.start..semi.end], .kind = .{ .let = .{ .local = @intCast(p.locals.items.len - 1), .expr = e } } };
        }
        if (p.isWord(first, "if")) {
            p.pos += 1;
            const cond = try p.parseCond();
            const head_end = p.peek().start;
            const then = try p.parseBlock();
            var else_: []const ast.Stmt = &.{};
            if (p.isWord(p.peek(), "else")) {
                p.pos += 1;
                if (p.isWord(p.peek(), "if")) {
                    const nested = try p.arena.alloc(ast.Stmt, 1);
                    nested[0] = try p.parseStmt();
                    else_ = nested;
                } else {
                    else_ = try p.parseBlock();
                }
            }
            return .{ .line = first.line, .text = std.mem.trimEnd(u8, p.src[first.start..head_end], " \t\r\n"), .kind = .{ .if_ = .{ .cond = cond, .then = then, .else_ = else_ } } };
        }
        // Assignment.
        const target_tok = try p.expect(.ident);
        const tname = p.text(target_tok);
        const st = p.findState(tname) orelse {
            if (p.findLocal(tname) != null or p.findParam(tname) != null) {
                return p.fail(.type, target_tok.line, "cannot assign to '{s}': only state is mutable", .{tname});
            }
            return p.fail(.name, target_tok.line, "unknown state '{s}'", .{tname});
        };
        const target: ast.LValue = switch (p.states.items[st].kind) {
            .scalar => .{ .scalar = st },
            else => .{ .map = try p.parseMapKeys(st) },
        };
        const op_tok = p.peek();
        const aop: ast.AssignOp = switch (op_tok.tag) {
            .assign => .set,
            .plus_assign => .add,
            .minus_assign => .sub,
            else => return p.fail(.syntax, op_tok.line, "expected =, += or -=, found '{s}'", .{p.text(op_tok)}),
        };
        p.pos += 1;
        const e = try p.parseExpr();
        const semi = try p.expect(.semicolon);
        return .{ .line = first.line, .text = p.src[first.start..semi.end], .kind = .{ .assign = .{ .target = target, .op = aop, .expr = e } } };
    }

    fn parseMapKeys(p: *Parser, st: u8) Error!ast.MapRef {
        const kind = p.states.items[st].kind;
        var ref: ast.MapRef = .{ .state = st, .k0 = try p.parseKey() };
        if (kind == .map2) ref.k1 = try p.parseKey();
        return ref;
    }

    fn parseKey(p: *Parser) Error!u8 {
        _ = try p.expect(.lbracket);
        const t = try p.expect(.ident);
        _ = try p.expect(.rbracket);
        const idx = p.findParam(p.text(t)) orelse return p.fail(.name, t.line, "map key '{s}' must be an address parameter", .{p.text(t)});
        if (p.params.items[idx].ty != .address) return p.fail(.type, t.line, "map key '{s}' must be an address", .{p.text(t)});
        return idx;
    }

    fn parseCond(p: *Parser) Error!ast.Cond {
        var atoms: std.ArrayList(ast.Atom) = .empty;
        while (true) {
            try atoms.append(p.arena, try p.parseAtom());
            if (p.peek().tag != .and_and) break;
            p.pos += 1;
        }
        return atoms.items;
    }

    fn isAddressParam(p: *Parser, t: Token) ?u8 {
        if (t.tag != .ident) return null;
        const idx = p.findParam(p.text(t)) orelse return null;
        if (p.params.items[idx].ty != .address) return null;
        return idx;
    }

    fn parseAtom(p: *Parser) Error!ast.Atom {
        if (p.isAddressParam(p.peek())) |a| {
            const op_tok = p.peekAt(1);
            if (op_tok.tag != .eq and op_tok.tag != .ne) return p.fail(.type, op_tok.line, "addresses compare only with == or !=", .{});
            const bt = p.peekAt(2);
            const b = p.isAddressParam(bt) orelse return p.fail(.type, bt.line, "'{s}' is not an address parameter", .{p.text(bt)});
            p.pos += 3;
            return .{ .addr = .{ .eq = op_tok.tag == .eq, .a = a, .b = b } };
        }
        const l = try p.parseExpr();
        const op_tok = p.peek();
        const op: ast.CmpOp = switch (op_tok.tag) {
            .le => .le,
            .lt => .lt,
            .ge => .ge,
            .gt => .gt,
            .eq => .eq,
            .ne => .ne,
            else => return p.fail(.syntax, op_tok.line, "expected a comparison, found '{s}'", .{p.text(op_tok)}),
        };
        p.pos += 1;
        const r = try p.parseExpr();
        return .{ .cmp = .{ .op = op, .l = l, .r = r } };
    }

    fn parseExpr(p: *Parser) Error!ast.ExprId {
        var l = try p.parseTerm();
        while (p.peek().tag == .plus or p.peek().tag == .minus) {
            const is_add = p.peek().tag == .plus;
            p.pos += 1;
            const r = try p.parseTerm();
            l = try p.addExpr(if (is_add) .{ .add = .{ l, r } } else .{ .sub = .{ l, r } });
        }
        return l;
    }

    fn parseTerm(p: *Parser) Error!ast.ExprId {
        const t = p.peek();
        switch (t.tag) {
            .number => {
                p.pos += 1;
                const v = std.fmt.parseInt(u256, p.text(t), 0) catch return p.fail(.syntax, t.line, "bad u256 literal '{s}'", .{p.text(t)});
                return p.addExpr(.{ .lit = v });
            },
            .lparen => {
                p.pos += 1;
                const e = try p.parseExpr();
                _ = try p.expect(.rparen);
                return e;
            },
            .ident => {
                p.pos += 1;
                const name = p.text(t);
                if (std.mem.eql(u8, name, "max_u256")) return p.addExpr(.{ .lit = std.math.maxInt(u256) });
                if (std.mem.eql(u8, name, "max_u128")) return p.addExpr(.{ .lit = std.math.maxInt(u128) });
                if (p.findLocal(name)) |i| return p.addExpr(.{ .local = i });
                if (p.findParam(name)) |i| {
                    if (p.params.items[i].ty != .u256) return p.fail(.type, t.line, "address '{s}' used as a number", .{name});
                    return p.addExpr(.{ .param = i });
                }
                if (p.findState(name)) |st| {
                    if (p.states.items[st].kind == .scalar) return p.addExpr(.{ .scalar = st });
                    if (!p.in_op) return p.fail(.type, t.line, "map '{s}' in an invariant: use sum({s})", .{ name, name });
                    return p.addExpr(.{ .map = try p.parseMapKeys(st) });
                }
                return p.fail(.name, t.line, "unknown name '{s}'", .{name});
            },
            else => return p.fail(.syntax, t.line, "expected an expression, found '{s}'", .{p.text(t)}),
        }
    }
};

pub fn parse(arena: Allocator, src: []const u8, diag: *Diag) Error!ast.Program {
    const toks = try lex(arena, src, diag);
    var p: Parser = .{ .arena = arena, .src = src, .toks = toks, .diag = diag };
    return p.parseProgram();
}
