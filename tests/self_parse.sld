# A parser written in Solidify: the next self-hosting step after self_lex.sld.
# It lexes a fixture, builds a small AST arena, and checks declaration order
# plus construct counts against the bootstrap front end.
# The grammar here is the lowered subset the bootstrap compiler can execute:
# types, classes, interfaces, impls, functions, loops, macros, errors, match,
# and expressions.

type Tok = {
    kind: int,      # 0 EOF, 1 ident, 2 number, 3 string, 4 symbol
    start: int,
    len: int,
};

type Node = {
    kind: int,
    a: int,
    b: int,
    c: int,
    tok: int,       # token index for names and operators
    kids: []int,
};

type P = {
    src: *u8,
    toks: []Tok,
    pos: int,
    nodes: []Node,
    counts: []int,  # shared 45-slot histogram for the front-end diff
    no_struct: int,
    err: int,
    err_tok: int,
};

# node kinds
#  1 program   2 func     3 params   4 param    5 type decl  6 field
# 10 let      11 return  12 expr stmt 13 assign  14 if       15 while
# 16 block    20 binary  21 call    22 member  23 index     24 array lit
# 25 int      26 string  27 true    28 false   29 name      30 struct lit
# 31 field init         32 none    33 type ref 34 unary     35 ptr type
# 36 slice type         17 for     18 loop    19 break     37 continue
# 38 class               39 macro   40 quote   41 unquote
# 42 interface           43 sig     44 impl    45 enum     46 tag
# 47 errors              48 match   49 arm     50 after    51 raise
# 52 rescue              53 lift    54 type err 55 array ty 56 unwrap
# 57 fallback

func is_digit(c: int) -> bool {
    return c >= 48 and c <= 57;
}

func is_alpha(c: int) -> bool {
    if c >= 65 and c <= 90 {
        return true;
    }
    if c >= 97 and c <= 122 {
        return true;
    }
    if c == 95 {
        return true;
    }
    return false;
}

func is_ident(c: int) -> bool {
    return is_alpha(c) or is_digit(c);
}

func is_space(c: int) -> bool {
    return c == 32 or c == 9 or c == 10 or c == 13;
}

# Return the length of the symbol at i. Longest match for two-character forms.
func symbol_len(src: *u8, i: int, n: int) -> int {
    if i + 1 >= n {
        return 1;
    }
    let a = $peek8(src + i);
    let b = $peek8(src + i + 1);
    if a == 45 and b == 62 {
        return 2;
    }
    if a == 61 and b == 62 {
        return 2;
    }
    if a == 46 and b == 46 {
        return 2;
    }
    if a == 33 and b == 33 {
        return 2; # !!
    }
    if a == 63 and b == 58 {
        return 2; # ?:
    }
    if a == 60 and b == 60 {
        return 2; # <<
    }
    if a == 62 and b == 62 {
        return 2; # >>
    }
    if b != 61 {
        return 1;
    }
    if a == 61 or a == 33 or a == 60 or a == 62 {
        return 2;
    }
    if a == 43 or a == 45 or a == 42 or a == 47 or a == 37 {
        return 2;
    }
    return 1;
}

func scan(p: P, n: int) {
    let mut i = 0;
    while i < n {
        let c = $peek8(p.src + i);
        if is_space(c) {
            i += 1;
            continue;
        }
        if c == 35 {
            while i < n and $peek8(p.src + i) != 10 {
                i += 1;
            }
            continue;
        }
        if is_alpha(c) {
            let start = i;
            while i < n and is_ident($peek8(p.src + i)) {
                i += 1;
            }
            p.toks = $push(p.toks, Tok { kind: 1, start: start, len: i - start });
            continue;
        }
        if is_digit(c) {
            let start = i;
            while i < n and is_digit($peek8(p.src + i)) {
                i += 1;
            }
            p.toks = $push(p.toks, Tok { kind: 2, start: start, len: i - start });
            continue;
        }
        if c == 34 {
            let start = i;
            i += 1;
            while i < n and $peek8(p.src + i) != 34 {
                if $peek8(p.src + i) == 92 and i + 1 < n {
                    i += 1;
                }
                i += 1;
            }
            if i < n {
                i += 1;
            }
            p.toks = $push(p.toks, Tok { kind: 3, start: start, len: i - start });
            continue;
        }
        let sl = symbol_len(p.src, i, n);
        p.toks = $push(p.toks, Tok { kind: 4, start: i, len: sl });
        i += sl;
    }
}

# ---- token access ---------------------------------------------------------

func cur(p: P) -> Tok {
    if p.pos >= p.toks.len {
        return Tok { kind: 0, start: 0, len: 0 };
    }
    return p.toks[p.pos];
}

func word(p: P, s: *u8, n: int) -> bool {
    let t = cur(p);
    if t.kind != 1 or t.len != n {
        return false;
    }
    let mut i = 0;
    while i < n {
        if $peek8(p.src + t.start + i) != $peek8(s + i) {
            return false;
        }
        i += 1;
    }
    return true;
}

func sym(p: P, c: int) -> bool {
    let t = cur(p);
    if t.kind != 4 or t.len != 1 {
        return false;
    }
    return $peek8(p.src + t.start) == c;
}

func sym2(p: P, c1: int, c2: int) -> bool {
    let t = cur(p);
    if t.kind != 4 or t.len != 2 {
        return false;
    }
    if $peek8(p.src + t.start) != c1 {
        return false;
    }
    return $peek8(p.src + t.start + 1) == c2;
}

func next_sym(p: P, c: int) -> bool {
    if p.pos + 1 >= p.toks.len {
        return false;
    }
    let t = p.toks[p.pos + 1];
    if t.kind != 4 or t.len != 1 {
        return false;
    }
    return $peek8(p.src + t.start) == c;
}

func fail(p: P) {
    if p.err == 0 {
        p.err = 1;
        p.err_tok = p.pos;
    }
}

func take(p: P) {
    if p.pos < p.toks.len {
        p.pos += 1;
    }
}

func expect_sym(p: P, c: int) -> bool {
    if sym(p, c) {
        take(p);
        return true;
    }
    fail(p);
    return false;
}

func expect_word(p: P, s: *u8, n: int) -> bool {
    if word(p, s, n) {
        take(p);
        return true;
    }
    fail(p);
    return false;
}

func opt_word(p: P, s: *u8, n: int) -> bool {
    if word(p, s, n) {
        take(p);
        return true;
    }
    return false;
}

func expect_ident(p: P) -> int {
    if cur(p).kind == 1 {
        let at = p.pos;
        take(p);
        return at;
    }
    fail(p);
    return -1;
}

# ---- AST construction -----------------------------------------------------

# Canonical slots shared with SolidifyAOT.stats(). Only constructs the
# bootstrap counts are mapped; other type and holder nodes stay outside it.
func stat_slot(kind: int) -> int {
    if kind == 1 { return 0; }    # program
    if kind == 5 { return 1; }    # type decl
    if kind == 2 { return 2; }    # func decl
    if kind == 4 { return 3; }    # param
    if kind == 6 { return 4; }    # field
    if kind == 16 { return 5; }   # block
    if kind == 10 { return 6; }   # let
    if kind == 11 { return 7; }   # return
    if kind == 14 { return 8; }   # if
    if kind == 15 { return 9; }   # while
    if kind == 13 { return 10; }  # assign
    if kind == 12 { return 11; }  # expr stmt
    if kind == 29 { return 12; }  # name
    if kind == 25 { return 13; }  # int literal
    if kind == 20 { return 14; }  # binary
    if kind == 34 { return 15; }  # unary
    if kind == 21 { return 16; }  # call
    if kind == 22 { return 17; }  # member
    if kind == 23 { return 18; }  # index
    if kind == 24 { return 19; }  # array literal
    if kind == 30 { return 20; }  # struct literal
    if kind == 31 { return 21; }  # field init
    if kind == 27 or kind == 28 { return 22; }  # true/false
    if kind == 32 { return 23; }  # none
    if kind == 17 { return 24; }  # for
    if kind == 18 { return 25; }  # loop
    if kind == 19 { return 26; }  # break
    if kind == 37 { return 27; }  # continue
    if kind == 38 { return 28; }  # class
    if kind == 39 { return 29; }  # macro
    if kind == 40 { return 30; }  # quote
    if kind == 41 { return 31; }  # unquote
    if kind == 42 { return 32; }  # interface
    if kind == 43 { return 33; }  # signature
    if kind == 44 { return 34; }  # impl
    if kind == 45 { return 35; }  # enum shape
    if kind == 46 { return 36; }  # tag
    if kind == 47 { return 37; }  # errors
    if kind == 48 { return 38; }  # match
    if kind == 49 { return 39; }  # arm
    if kind == 50 { return 40; }  # after
    if kind == 51 { return 41; }  # raise
    if kind == 52 { return 42; }  # rescue
    if kind == 53 { return 43; }  # lift
    if kind == 54 { return 44; }  # type error
    return -1;
}

func mk_at(p: P, kind: int, tok: int) -> int {
    let nd = Node { kind: kind, a: -1, b: -1, c: -1, tok: tok, kids: [] };
    p.nodes = $push(p.nodes, nd);
    let slot = stat_slot(kind);
    if slot >= 0 {
        let n = p.counts[slot];
        p.counts[slot] = n + 1;
    }
    return p.nodes.len - 1;
}

func mk(p: P, kind: int) -> int {
    return mk_at(p, kind, p.pos);
}

func set_a(p: P, id: int, v: int) {
    let mut nd = p.nodes[id];
    nd.a = v;
    p.nodes[id] = nd;
}

func set_b(p: P, id: int, v: int) {
    let mut nd = p.nodes[id];
    nd.b = v;
    p.nodes[id] = nd;
}

func set_c(p: P, id: int, v: int) {
    let mut nd = p.nodes[id];
    nd.c = v;
    p.nodes[id] = nd;
}

func add_kid(p: P, id: int, kid: int) {
    let mut nd = p.nodes[id];
    nd.kids = $push(nd.kids, kid);
    p.nodes[id] = nd;
}

func binary_node(p: P, op_tok: int, lhs: int, rhs: int) -> int {
    let id = mk_at(p, 20, op_tok);
    set_a(p, id, lhs);
    set_b(p, id, rhs);
    return id;
}

# ---- types ----------------------------------------------------------------

func type_ref(p: P) -> int {
    if sym(p, 42) {
        let at = p.pos;
        take(p);
        opt_word(p, "const", 5);
        let id = mk_at(p, 35, at);
        set_a(p, id, type_ref(p));
        return id;
    }
    if sym(p, 91) {
        let at = p.pos;
        take(p);
        if sym(p, 93) {
            take(p);
            opt_word(p, "const", 5);
            let id = mk_at(p, 36, at);
            set_a(p, id, type_ref(p));
            return id;
        }
        let size = expr(p);
        expect_sym(p, 93);
        let id = mk_at(p, 55, at);
        set_a(p, id, type_ref(p));
        set_b(p, id, size);
        return id;
    }
    let at = expect_ident(p);
    if at < 0 {
        return -1;
    }
    let base = mk_at(p, 33, at);
    if sym2(p, 33, 33) {
        take(p);
        let id = mk_at(p, 54, at);
        set_a(p, id, base);
        if cur(p).kind == 1 {
            set_b(p, id, type_ref(p));
        }
        return id;
    }
    return base;
}

# ---- expressions ----------------------------------------------------------

func expr(p: P) -> int;
func quote_form(p: P) -> int;

func primary(p: P) -> int {
    let t = cur(p);
    if word(p, "quote", 5) {
        return quote_form(p);
    }
    if word(p, "unquote", 7) {
        let at = p.pos;
        take(p);
        expect_sym(p, 40);
        let id = mk_at(p, 41, at);
        set_a(p, id, expr(p));
        expect_sym(p, 41);
        return id;
    }
    if t.kind == 2 {
        let id = mk(p, 25);
        take(p);
        return id;
    }
    if t.kind == 3 {
        let id = mk(p, 26);
        take(p);
        return id;
    }
    if word(p, "true", 4) {
        let id = mk(p, 27);
        take(p);
        return id;
    }
    if word(p, "false", 5) {
        let id = mk(p, 28);
        take(p);
        return id;
    }
    if word(p, "none", 4) {
        let id = mk(p, 32);
        take(p);
        return id;
    }
    if sym(p, 40) {
        take(p);
        let e = expr(p);
        expect_sym(p, 41);
        return e;
    }
    if sym(p, 91) {
        let id = mk(p, 24);
        take(p);
        while p.err == 0 and not sym(p, 93) {
            add_kid(p, id, expr(p));
            if not sym(p, 44) {
                break;
            }
            take(p);
        }
        expect_sym(p, 93);
        return id;
    }
    if t.kind == 1 {
        let at = p.pos;
        # Check for a struct literal before creating the Name node, so the
        # diff histogram matches the bootstrap AST (no discarded names).
        if p.no_struct == 0 and next_sym(p, 123) {
            take(p);
            let lit = mk_at(p, 30, at);
            take(p);
            while p.err == 0 and not sym(p, 125) {
                let fat = expect_ident(p);
                expect_sym(p, 58);
                let fi = mk_at(p, 31, fat);
                set_a(p, fi, expr(p));
                add_kid(p, lit, fi);
                if not sym(p, 44) {
                    break;
                }
                take(p);
            }
            expect_sym(p, 125);
            return lit;
        }
        let name = mk(p, 29);
        take(p);
        return name;
    }
    fail(p);
    return -1;
}

func call_args(p: P, id: int) {
    # The bootstrap stores arguments in a Block holder; mirror it so the
    # front-end diff sees the same construct counts.
    let holder = mk(p, 16);
    set_b(p, id, holder);
    take(p); # (
    while p.err == 0 and not sym(p, 41) {
        add_kid(p, holder, expr(p));
        if not sym(p, 44) {
            break;
        }
        take(p);
    }
    expect_sym(p, 41);
}

func postfix(p: P) -> int {
    let mut e = primary(p);
    while p.err == 0 {
        if sym(p, 40) {
            let call = mk(p, 21);
            set_a(p, call, e);
            call_args(p, call);
            e = call;
            continue;
        }
        if sym(p, 46) {
            take(p);
            let f = expect_ident(p);
            let m = mk_at(p, 22, f);
            set_a(p, m, e);
            e = m;
            continue;
        }
        if sym(p, 91) {
            take(p);
            let idx = expr(p);
            expect_sym(p, 93);
            let ix = mk(p, 23);
            set_a(p, ix, e);
            set_b(p, ix, idx);
            e = ix;
            continue;
        }
        if sym2(p, 63, 58) {
            take(p);
            let fb = mk(p, 57);
            set_a(p, fb, e);
            set_b(p, fb, expr(p));
            e = fb;
            continue;
        }
        if sym(p, 63) {
            take(p);
            let un = mk(p, 56);
            set_a(p, un, e);
            e = un;
            continue;
        }
        if word(p, "rescue", 6) {
            take(p);
            let rs = mk(p, 52);
            expect_sym(p, 124);
            let bind = expect_ident(p);
            expect_sym(p, 124);
            let mut nd = p.nodes[rs];
            nd.tok = bind;
            p.nodes[rs] = nd;
            set_a(p, rs, e);
            if sym(p, 123) {
                set_b(p, rs, block(p));
            } else {
                set_b(p, rs, expr(p));
            }
            e = rs;
            continue;
        }
        break;
    }
    return e;
}

func unary(p: P) -> int {
    if word(p, "not", 3) {
        let at = p.pos;
        take(p);
        let id = mk_at(p, 34, at);
        set_a(p, id, unary(p));
        return id;
    }
    if sym(p, 45) or sym(p, 126) or sym(p, 42) or sym(p, 38) {
        let at = p.pos;
        take(p);
        let id = mk_at(p, 34, at);
        set_a(p, id, unary(p));
        return id;
    }
    if sym(p, 33) {
        let at = p.pos;
        take(p);
        let id = mk_at(p, 53, at);
        set_a(p, id, unary(p));
        return id;
    }
    return postfix(p);
}

func bin_left(p: P, lhs: int, op_tok: int, rhs: int) -> int {
    return binary_node(p, op_tok, lhs, rhs);
}

func mul_expr(p: P) -> int {
    let mut e = unary(p);
    while p.err == 0 and (sym(p, 42) or sym(p, 47) or sym(p, 37)) {
        let at = p.pos;
        let op = $peek8(p.src + cur(p).start);
        take(p);
        e = bin_left(p, e, at, unary(p));
        if op == 0 {
            fail(p);
        }
    }
    return e;
}

func add_expr(p: P) -> int {
    let mut e = mul_expr(p);
    while p.err == 0 and (sym(p, 43) or sym(p, 45)) {
        let at = p.pos;
        take(p);
        e = bin_left(p, e, at, mul_expr(p));
    }
    return e;
}

func rel_expr(p: P) -> int {
    let mut e = add_expr(p);
    while p.err == 0 and
        (sym2(p, 60, 61) or sym2(p, 62, 61) or sym(p, 60) or sym(p, 62)) {
        let at = p.pos;
        take(p);
        e = bin_left(p, e, at, add_expr(p));
    }
    return e;
}

func eq_expr(p: P) -> int {
    let mut e = rel_expr(p);
    while p.err == 0 and (sym2(p, 61, 61) or sym2(p, 33, 61)) {
        let at = p.pos;
        take(p);
        e = bin_left(p, e, at, rel_expr(p));
    }
    return e;
}

func and_expr(p: P) -> int {
    let mut e = eq_expr(p);
    while p.err == 0 and word(p, "and", 3) {
        let at = p.pos;
        take(p);
        e = bin_left(p, e, at, eq_expr(p));
    }
    return e;
}

func or_expr(p: P) -> int {
    let mut e = and_expr(p);
    while p.err == 0 and word(p, "or", 2) {
        let at = p.pos;
        take(p);
        e = bin_left(p, e, at, and_expr(p));
    }
    return e;
}

# Range binds loosest: `a + 1 .. b * 2`.
func expr(p: P) -> int {
    let mut e = or_expr(p);
    while p.err == 0 and sym2(p, 46, 46) {
        let at = p.pos;
        take(p);
        e = bin_left(p, e, at, or_expr(p));
    }
    return e;
}

# ---- statements -----------------------------------------------------------

func block(p: P) -> int {
    let id = mk(p, 16);
    if not expect_sym(p, 123) {
        return id;
    }
    while p.err == 0 and not sym(p, 125) {
        add_kid(p, id, statement(p));
    }
    expect_sym(p, 125);
    return id;
}

func quote_form(p: P) -> int {
    let at = p.pos;
    let id = mk_at(p, 40, at);
    take(p); # quote
    if sym(p, 123) {
        set_a(p, id, block(p));
    } else if sym(p, 40) {
        take(p);
        set_a(p, id, expr(p));
        expect_sym(p, 41);
    } else {
        set_a(p, id, expr(p));
    }
    return id;
}

func let_stmt(p: P) -> int {
    take(p); # let
    if word(p, "mut", 3) {
        take(p);
    }
    let name = expect_ident(p);
    let id = mk_at(p, 10, name);
    if sym(p, 58) {
        take(p);
        set_a(p, id, type_ref(p));
    }
    expect_sym(p, 61);
    set_b(p, id, expr(p));
    expect_sym(p, 59);
    return id;
}

func return_stmt(p: P) -> int {
    take(p);
    let id = mk(p, 11);
    if not sym(p, 59) {
        set_a(p, id, expr(p));
    }
    expect_sym(p, 59);
    return id;
}

func if_stmt(p: P) -> int {
    take(p);
    let id = mk(p, 14);
    p.no_struct += 1;
    set_a(p, id, expr(p));
    p.no_struct -= 1;
    set_b(p, id, block(p));
    if word(p, "else", 4) {
        take(p);
        if word(p, "if", 2) {
            set_c(p, id, if_stmt(p));
        } else {
            set_c(p, id, block(p));
        }
    }
    return id;
}

func while_stmt(p: P) -> int {
    take(p);
    let id = mk(p, 15);
    p.no_struct += 1;
    set_a(p, id, expr(p));
    p.no_struct -= 1;
    if sym(p, 58) {
        take(p);
        expect_sym(p, 40);
        set_b(p, id, assignment(p));
        expect_sym(p, 41);
    }
    set_c(p, id, block(p));
    return id;
}

func for_stmt(p: P) -> int {
    take(p); # for
    let name = expect_ident(p);
    let id = mk_at(p, 17, name);
    expect_word(p, "in", 2);
    p.no_struct += 1;
    set_a(p, id, expr(p));
    p.no_struct -= 1;
    set_b(p, id, block(p));
    return id;
}

func loop_stmt(p: P) -> int {
    take(p); # loop
    let id = mk(p, 18);
    set_a(p, id, block(p));
    return id;
}

func match_stmt(p: P) -> int {
    take(p); # match
    let id = mk(p, 48);
    p.no_struct += 1;
    set_a(p, id, expr(p));
    p.no_struct -= 1;
    expect_sym(p, 123);
    while p.err == 0 and not sym(p, 125) {
        let pat = expect_ident(p);
        let arm = mk_at(p, 49, pat);
        if sym(p, 40) {
            take(p);
            let bind = expect_ident(p);
            set_a(p, arm, mk_at(p, 29, bind));
            expect_sym(p, 41);
        }
        if not sym2(p, 61, 62) {
            fail(p);
            return id;
        }
        take(p); # =>
        if sym(p, 123) {
            set_b(p, arm, block(p));
        } else {
            set_b(p, arm, expr(p));
        }
        add_kid(p, id, arm);
        if sym(p, 44) {
            take(p);
        }
    }
    expect_sym(p, 125);
    return id;
}

func after_stmt(p: P) -> int {
    take(p); # after / after_err
    let id = mk(p, 50);
    set_a(p, id, expr(p));
    expect_sym(p, 59);
    return id;
}

func raise_stmt(p: P) -> int {
    take(p); # raise
    let id = mk(p, 51);
    set_a(p, id, expr(p));
    expect_sym(p, 59);
    return id;
}

func jump_stmt(p: P, kind: int) -> int {
    take(p); # break / continue
    let id = mk(p, kind);
    if cur(p).kind == 1 {
        take(p); # optional label
    }
    if not sym(p, 59) {
        set_a(p, id, expr(p));
    }
    expect_sym(p, 59);
    return id;
}

func assignment(p: P) -> int {
    let lhs = expr(p);
    let at = p.pos;
    if sym(p, 61) or sym2(p, 43, 61) or sym2(p, 45, 61) or
       sym2(p, 42, 61) or sym2(p, 47, 61) or sym2(p, 37, 61) {
        take(p);
        let id = mk_at(p, 13, at);
        set_a(p, id, lhs);
        set_b(p, id, expr(p));
        return id;
    }
    let id = mk(p, 12);
    set_a(p, id, lhs);
    return id;
}

func statement(p: P) -> int {
    if word(p, "let", 3) {
        return let_stmt(p);
    }
    if word(p, "return", 6) {
        return return_stmt(p);
    }
    if word(p, "after", 5) {
        return after_stmt(p);
    }
    if word(p, "after_err", 9) {
        return after_stmt(p);
    }
    if word(p, "raise", 5) {
        return raise_stmt(p);
    }
    if word(p, "if", 2) {
        return if_stmt(p);
    }
    if word(p, "while", 5) {
        return while_stmt(p);
    }
    if word(p, "for", 3) {
        return for_stmt(p);
    }
    if word(p, "loop", 4) {
        return loop_stmt(p);
    }
    if word(p, "match", 5) {
        return match_stmt(p);
    }
    if word(p, "break", 5) {
        return jump_stmt(p, 19);
    }
    if word(p, "continue", 8) {
        return jump_stmt(p, 37);
    }
    if sym(p, 123) {
        return block(p);
    }
    let id = assignment(p);
    expect_sym(p, 59);
    return id;
}

# ---- declarations ---------------------------------------------------------

func type_params(p: P) {
    expect_sym(p, 91);
    while p.err == 0 and not sym(p, 93) {
        expect_ident(p);
        if sym(p, 58) {
            take(p);
            type_ref(p);
        }
        if not sym(p, 44) {
            break;
        }
        take(p);
    }
    expect_sym(p, 93);
}

# Parameter types are optional so interface signatures can write `area(self)`.
func params(p: P, owner: int) {
    expect_sym(p, 40);
    while p.err == 0 and not sym(p, 41) {
        opt_word(p, "mut", 3);
        if opt_word(p, "let", 3) {
            opt_word(p, "mut", 3);
        }
        let pn = expect_ident(p);
        let param = mk_at(p, 4, pn);
        if sym(p, 58) {
            take(p);
            set_a(p, param, type_ref(p));
        }
        add_kid(p, owner, param);
        if not sym(p, 44) {
            break;
        }
        take(p);
    }
    expect_sym(p, 41);
}

func func_decl(p: P) -> int {
    take(p); # func
    let name = expect_ident(p);
    let id = mk_at(p, 2, name);
    if sym(p, 91) {
        type_params(p);
    }
    params(p, id);
    if sym2(p, 45, 62) {
        take(p);
        set_b(p, id, type_ref(p));
    }
    if sym(p, 59) {
        take(p);
    } else {
        set_c(p, id, block(p));
    }
    return id;
}

func type_decl(p: P) -> int {
    take(p); # type
    let name = expect_ident(p);
    let id = mk_at(p, 5, name);
    if sym(p, 91) {
        type_params(p);
    }
    expect_sym(p, 61);

    if sym(p, 123) {
        take(p);
        while p.err == 0 and not sym(p, 125) {
            opt_word(p, "export", 6);
            let fname = expect_ident(p);
            let f = mk_at(p, 6, fname);
            expect_sym(p, 58);
            set_a(p, f, type_ref(p));
            add_kid(p, id, f);
            if not sym(p, 44) {
                break;
            }
            take(p);
        }
        expect_sym(p, 125);
        expect_sym(p, 59);
        return id;
    }

    if word(p, "enum", 4) {
        take(p);
        let shape = mk(p, 45);
        expect_sym(p, 123);
        while p.err == 0 and not sym(p, 125) {
            let tag_at = expect_ident(p);
            let tag = mk_at(p, 46, tag_at);
            if sym(p, 40) {
                take(p);
                let fname = expect_ident(p);
                let f = mk_at(p, 6, fname);
                expect_sym(p, 58);
                set_a(p, f, type_ref(p));
                add_kid(p, tag, f);
                expect_sym(p, 41);
            }
            add_kid(p, shape, tag);
            if not sym(p, 44) {
                break;
            }
            take(p);
        }
        expect_sym(p, 125);
        add_kid(p, id, shape);
        expect_sym(p, 59);
        return id;
    }

    type_ref(p); # alias
    expect_sym(p, 59);
    return id;
}

func interface_decl(p: P) -> int {
    take(p); # interface
    let name = expect_ident(p);
    let id = mk_at(p, 42, name);
    expect_sym(p, 123);
    while p.err == 0 and not sym(p, 125) {
        let m = expect_ident(p);
        let sig = mk_at(p, 43, m);
        params(p, sig);
        if sym2(p, 45, 62) {
            take(p);
            set_a(p, sig, type_ref(p));
        }
        expect_sym(p, 59);
        add_kid(p, id, sig);
    }
    expect_sym(p, 125);
    if sym(p, 59) {
        take(p);
    }
    return id;
}

func impl_decl(p: P) -> int {
    take(p); # impl
    let name = expect_ident(p);
    let id = mk_at(p, 44, name);
    if opt_word(p, "for", 3) {
        expect_ident(p); # target type
    }
    expect_sym(p, 123);
    while p.err == 0 and not sym(p, 125) {
        if not word(p, "func", 4) {
            fail(p);
            break;
        }
        add_kid(p, id, func_decl(p));
    }
    expect_sym(p, 125);
    if sym(p, 59) {
        take(p);
    }
    return id;
}

func errors_decl(p: P) -> int {
    take(p); # errors
    let name = expect_ident(p);
    let id = mk_at(p, 47, name);
    expect_sym(p, 61);
    expect_sym(p, 123);
    while p.err == 0 and not sym(p, 125) {
        let e = expect_ident(p);
        if e < 0 {
            break;
        }
        add_kid(p, id, mk_at(p, 29, e));
        if not sym(p, 44) {
            break;
        }
        take(p);
    }
    expect_sym(p, 125);
    expect_sym(p, 59);
    return id;
}

func class_decl(p: P) -> int {
    take(p); # class
    let name = expect_ident(p);
    let id = mk_at(p, 38, name);
    expect_sym(p, 123);
    while p.err == 0 and not sym(p, 125) {
        if word(p, "func", 4) {
            add_kid(p, id, func_decl(p));
            continue;
        }
        if word(p, "export", 6) {
            take(p);
        }
        let fname = expect_ident(p);
        let f = mk_at(p, 6, fname);
        expect_sym(p, 58);
        set_a(p, f, type_ref(p));
        add_kid(p, id, f);
        if sym(p, 59) {
            take(p);
        } else if sym(p, 44) {
            take(p);
        }
    }
    expect_sym(p, 125);
    if sym(p, 59) {
        take(p);
    }
    return id;
}

func macro_decl(p: P) -> int {
    take(p); # macro
    let name = expect_ident(p);
    let id = mk_at(p, 39, name);
    expect_sym(p, 40);
    while p.err == 0 and not sym(p, 41) {
        let pn = expect_ident(p);
        add_kid(p, id, mk_at(p, 4, pn));
        if not sym(p, 44) {
            break;
        }
        take(p);
    }
    expect_sym(p, 41);
    if not sym2(p, 61, 62) {
        fail(p);
        return id;
    }
    take(p); # =>
    if not word(p, "quote", 5) {
        fail(p);
        return id;
    }
    set_b(p, id, quote_form(p));
    expect_sym(p, 59);
    return id;
}

func program(p: P) -> int {
    let root = mk(p, 1);
    while p.err == 0 and cur(p).kind != 0 {
        if word(p, "func", 4) {
            add_kid(p, root, func_decl(p));
            continue;
        }
        if word(p, "export", 6) {
            take(p);
            continue;
        }
        if word(p, "extern", 6) {
            take(p);
            continue;
        }
        if word(p, "type", 4) {
            add_kid(p, root, type_decl(p));
            continue;
        }
        if word(p, "class", 5) {
            add_kid(p, root, class_decl(p));
            continue;
        }
        if word(p, "macro", 5) {
            add_kid(p, root, macro_decl(p));
            continue;
        }
        if word(p, "interface", 9) {
            add_kid(p, root, interface_decl(p));
            continue;
        }
        if word(p, "impl", 4) {
            add_kid(p, root, impl_decl(p));
            continue;
        }
        if word(p, "errors", 6) {
            add_kid(p, root, errors_decl(p));
            continue;
        }
        if word(p, "use", 3) {
            while p.err == 0 and cur(p).kind != 0 and not sym(p, 59) {
                take(p);
            }
            expect_sym(p, 59);
            continue;
        }
        fail(p);
    }
    return root;
}

# ---- driver ---------------------------------------------------------------

func empty_stats() -> []int {
    let mut out = [];
    let mut i = 0;
    while i < 45 {
        out = $push(out, 0);
        i += 1;
    }
    return out;
}

func load(path: *u8) -> P {
    let buf = $alloc(65536);
    let fd = $open(path, 0, 0);
    if fd < 0 {
        return P { src: buf, toks: [], pos: 0, nodes: [],
            counts: empty_stats(), no_struct: 0, err: 9, err_tok: 0 };
    }
    let n = $read(fd, buf, 65536);
    $close(fd);
    let p = P { src: buf, toks: [], pos: 0, nodes: [],
        counts: empty_stats(), no_struct: 0, err: 0, err_tok: 0 };
    scan(p, n);
    return p;
}

func load_stats(path: *u8) -> []int {
    let buf = $alloc(4096);
    let fd = $open(path, 0, 0);
    if fd < 0 {
        return [];
    }
    let n = $read(fd, buf, 4096);
    $close(fd);

    let mut out = [];
    let mut i = 0;
    let mut v = 0;
    let mut in_num = 0;
    while i < n {
        let c = $peek8(buf + i);
        if c >= 48 and c <= 57 {
            v = v * 10 + (c - 48);
            in_num = 1;
        } else {
            if in_num == 1 {
                out = $push(out, v);
                v = 0;
                in_num = 0;
            }
        }
        i += 1;
    }
    if in_num == 1 {
        out = $push(out, v);
    }
    return out;
}

export func main() -> int {
    let p = load("tests/fixtures/parser_input.sld");
    if p.err != 0 {
        return 1;
    }
    let root = program(p);
    if p.err != 0 {
        return 2;
    }
    if p.pos != p.toks.len {
        return 3;
    }
    let top = p.nodes[root];
    let want_kinds = [5, 5, 5, 47, 42, 44, 44, 38, 2, 2, 2, 2, 2, 2, 39, 2];
    if top.kids.len != want_kinds.len {
        return 4;
    }
    let mut k = 0;
    while k < want_kinds.len {
        if p.nodes[top.kids[k]].kind != want_kinds[k] {
            return 5 + k;
        }
        k += 1;
    }
    if p.nodes.len < 150 {
        return 20;
    }

    # Compare construct counts with the bootstrap front-end snapshot.
    let want = load_stats("tests/fixtures/parser_stats.txt");
    if want.len != 45 {
        return 21;
    }
    let mut i = 0;
    while i < 45 {
        if p.counts[i] != want[i] {
            return 100 + i;
        }
        i += 1;
    }
    return 42;
}
