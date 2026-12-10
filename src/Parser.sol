// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./Token.sol";
import "./Ast.sol";

/// Recursive-descent parser. Errors accumulate.
library SolidifyParser {
    struct State {
        Token[] toks;
        uint pos;
        Arena arena;
        string[] errors;
        uint nerr;
        bool noStruct; // conditions must not swallow '{' as a struct literal
        uint32 depth;
    }

    // ---- plumbing -------------------------------------------------------------

    function num(uint v) internal pure returns (string memory) {
        if (v == 0) return "0";
        uint x = v;
        uint digits = 0;
        while (x > 0) { x /= 10; digits++; }
        bytes memory b = new bytes(digits);
        x = v;
        while (x > 0) {
            digits--;
            b[digits] = bytes1(uint8(48 + x % 10));
            x /= 10;
        }
        return string(b);
    }

    function complain(State memory p, string memory note) internal pure {
        if (p.nerr >= p.errors.length) return;
        p.errors[p.nerr++] = string.concat(
            "line ", num(p.toks[p.pos].line), ": ", note
        );
    }

    function cur(State memory p) internal pure returns (Token memory) {
        return p.toks[p.pos < p.toks.length ? p.pos : p.toks.length - 1];
    }

    function at(State memory p, Tok k) internal pure returns (bool) {
        return cur(p).kind == k;
    }

    function eat(State memory p, Tok k) internal pure returns (bool) {
        if (!at(p, k)) return false;
        if (p.pos < p.toks.length - 1) p.pos++;
        return true;
    }

    function expect(State memory p, Tok k, string memory label)
        internal pure returns (Token memory t)
    {
        t = cur(p);
        if (t.kind == k) {
            eat(p, k);
            return t;
        }
        complain(p, string.concat("expected ", label, ", found '", t.text, "'"));
        if (t.kind != Tok.End) eat(p, t.kind);
    }

    function node(
        State memory p,
        NodeKind k,
        string memory text,
        Token memory origin
    ) internal pure returns (uint32) {
        Node memory n = AstLib.make(k, text, origin.line, origin.col);
        return AstLib.add(p.arena, n);
    }

    // ---- entry ----------------------------------------------------------------

    function parse(Token[] memory toks)
        internal pure returns (Arena memory, string[] memory)
    {
        State memory p = State({
            toks: toks,
            pos: 0,
            arena: AstLib.init(uint32(toks.length * 2 + 16)),
            errors: new string[](toks.length + 8),
            nerr: 0,
            noStruct: false,
            depth: 0
        });

        Token memory origin = Token(Tok.End, "", 1, 1);
        uint32 root = node(p, NodeKind.Program, "", origin);

        while (!at(p, Tok.End)) {
            uint32 d = declaration(p);
            if (d != AstLib.NIL) {
                AstLib.push(p.arena, root, d);
            } else if (!at(p, Tok.End)) {
                complain(p, string.concat("unexpected '", cur(p).text, "'"));
                eat(p, cur(p).kind);
            }
        }

        string[] memory out = new string[](p.nerr);
        for (uint i = 0; i < p.nerr; i++) out[i] = p.errors[i];
        return (p.arena, out);
    }

    // ---- top level ------------------------------------------------------------

    function declaration(State memory p) internal pure returns (uint32) {
        bool exported = eat(p, Tok.KwExport);
        bool externalDecl = eat(p, Tok.KwExtern);
        uint32 ignored = exported || externalDecl ? 1 : 0;
        ignored;

        if (eat(p, Tok.KwUse)) {
            Token memory t = expect(p, Tok.StrLit, "a module path");
            uint32 id = node(p, NodeKind.Use, unquote(t.text), t);
            expect(p, Tok.Semi, "';'");
            return id;
        }

        if (eat(p, Tok.KwErrors)) {
            Token memory name = expect(p, Tok.Ident, "an error-set name");
            uint32 id = node(p, NodeKind.Errors, name.text, name);
            expect(p, Tok.Eq, "'='");
            expect(p, Tok.LBrace, "'{'");
            while (!at(p, Tok.RBrace) && !at(p, Tok.End)) {
                Token memory e = expect(p, Tok.Ident, "an error name");
                AstLib.push(p.arena, id, node(p, NodeKind.Name, e.text, e));
                if (!eat(p, Tok.Comma)) break;
            }
            expect(p, Tok.RBrace, "'}'");
            expect(p, Tok.Semi, "';'");
            return id;
        }

        if (eat(p, Tok.KwType)) return typeDecl(p);
        if (eat(p, Tok.KwClass)) return classDecl(p);
        if (eat(p, Tok.KwMacro)) return macroDecl(p);
        if (eat(p, Tok.KwInterface)) return interfaceDecl(p);
        if (eat(p, Tok.KwImpl)) return implDecl(p);
        if (eat(p, Tok.KwStatic)) {
            Token memory name = expect(p, Tok.Ident, "a global name");
            uint32 id = node(p, NodeKind.StaticDecl, name.text, name);
            if (eat(p, Tok.Colon)) p.arena.slots[id].a = typeExpr(p);
            expect(p, Tok.Eq, "'=' in global");
            p.arena.slots[id].b = expr(p);
            expect(p, Tok.Semi, "';'");
            return id;
        }
        if (at(p, Tok.KwFunc)) return funcDecl(p);

        return AstLib.NIL;
    }

    function typeParams(State memory p) internal pure returns (uint32) {
        Token memory open = expect(p, Tok.LBracket, "'['");
        uint32 holder = node(p, NodeKind.TypeParams, "", open);
        while (!at(p, Tok.RBracket) && !at(p, Tok.End)) {
            Token memory t = expect(p, Tok.Ident, "a type parameter");
            uint32 tp = node(p, NodeKind.TypeParam, t.text, t);
            if (eat(p, Tok.Colon)) p.arena.slots[tp].a = typeExpr(p);
            AstLib.push(p.arena, holder, tp);
            if (!eat(p, Tok.Comma)) break;
        }
        expect(p, Tok.RBracket, "']'");
        return holder;
    }

    function typeDecl(State memory p) internal pure returns (uint32) {
        Token memory name = expect(p, Tok.Ident, "a type name");
        uint32 id = node(p, NodeKind.TypeDecl, name.text, name);

        if (at(p, Tok.LBracket)) p.arena.slots[id].c = typeParams(p);
        expect(p, Tok.Eq, "'='");

        if (eat(p, Tok.LBrace)) {
            uint32 shape = node(p, NodeKind.TypeStruct, "", name);
            while (!at(p, Tok.RBrace) && !at(p, Tok.End)) {
                bool isExport = eat(p, Tok.KwExport);
                isExport;
                Token memory f = expect(p, Tok.Ident, "a field name");
                expect(p, Tok.Colon, "':'");
                uint32 fty = typeExpr(p);
                uint32 fnode = node(p, NodeKind.Field, f.text, f);
                p.arena.slots[fnode].a = fty;
                AstLib.push(p.arena, shape, fnode);
                if (!eat(p, Tok.Comma)) break;
            }
            expect(p, Tok.RBrace, "'}'");
            p.arena.slots[id].a = shape;
        } else if (eat(p, Tok.KwEnum)) {
            uint32 shape = node(p, NodeKind.TypeEnum, "", name);
            expect(p, Tok.LBrace, "'{'");
            while (!at(p, Tok.RBrace) && !at(p, Tok.End)) {
                Token memory tag = expect(p, Tok.Ident, "a variant name");
                uint32 tnode = node(p, NodeKind.Tag, tag.text, tag);
                if (eat(p, Tok.LParen)) {
                    Token memory field = expect(p, Tok.Ident, "a payload field");
                    expect(p, Tok.Colon, "':'");
                    uint32 fty = typeExpr(p);
                    uint32 fnode = node(p, NodeKind.Field, field.text, field);
                    p.arena.slots[fnode].a = fty;
                    AstLib.push(p.arena, tnode, fnode);
                    expect(p, Tok.RParen, "')'");
                }
                AstLib.push(p.arena, shape, tnode);
                if (!eat(p, Tok.Comma)) break;
            }
            expect(p, Tok.RBrace, "'}'");
            p.arena.slots[id].a = shape;
        } else {
            uint32 rhs = typeExpr(p);
            uint32 aliasNode = node(p, NodeKind.TypeAlias, "", name);
            p.arena.slots[aliasNode].a = rhs;
            p.arena.slots[id].a = aliasNode;
        }

        expect(p, Tok.Semi, "';'");
        return id;
    }

    function params(State memory p, uint32 owner) internal pure {
        expect(p, Tok.LParen, "'('");
        while (!at(p, Tok.RParen) && !at(p, Tok.End)) {
            eat(p, Tok.KwMut);
            if (eat(p, Tok.KwLet)) eat(p, Tok.KwMut);
            Token memory name = cur(p);
            if (name.kind != Tok.Ident && name.kind != Tok.KwSelf) {
                expect(p, Tok.Ident, "a parameter name");
                name = cur(p);
            } else {
                eat(p, name.kind);
            }
            uint32 ty = AstLib.NIL;
            // Interface signatures often write `area(self)`; the concrete
            // impl supplies the real pointer type. Accept both spellings.
            if (eat(p, Tok.Colon)) ty = typeExpr(p);
            uint32 pn = node(p, NodeKind.Param, name.text, name);
            p.arena.slots[pn].a = ty;
            AstLib.push(p.arena, owner, pn);
            if (!eat(p, Tok.Comma)) break;
        }
        expect(p, Tok.RParen, "')'");
    }

    function funcDecl(State memory p) internal pure returns (uint32) {
        Token memory kw = expect(p, Tok.KwFunc, "'func'");
        Token memory name = expect(p, Tok.Ident, "a function name");
        uint32 id = node(p, NodeKind.FuncDecl, name.text, name);
        kw;

        if (at(p, Tok.LBracket)) p.arena.slots[id].c = typeParams(p);
        params(p, id);
        if (eat(p, Tok.Arrow)) p.arena.slots[id].a = typeExpr(p);
        if (!eat(p, Tok.Semi)) p.arena.slots[id].b = codeBlock(p);
        return id;
    }

    function interfaceDecl(State memory p) internal pure returns (uint32) {
        Token memory name = expect(p, Tok.Ident, "an interface name");
        uint32 id = node(p, NodeKind.InterfaceDecl, name.text, name);
        expect(p, Tok.LBrace, "'{'");

        while (!at(p, Tok.RBrace) && !at(p, Tok.End)) {
            Token memory m = expect(p, Tok.Ident, "a method name");
            uint32 sig = node(p, NodeKind.Signature, m.text, m);
            params(p, sig);
            if (eat(p, Tok.Arrow)) p.arena.slots[sig].a = typeExpr(p);
            expect(p, Tok.Semi, "';'");
            AstLib.push(p.arena, id, sig);
        }

        expect(p, Tok.RBrace, "'}'");
        eat(p, Tok.Semi);
        return id;
    }

    /// A class is a nominal record with methods. Fields use `name: T;` and
    /// methods are ordinary `func`s whose first parameter is `self`.
    function classDecl(State memory p) internal pure returns (uint32) {
        Token memory name = expect(p, Tok.Ident, "a class name");
        uint32 id = node(p, NodeKind.ClassDecl, name.text, name);
        expect(p, Tok.LBrace, "'{'");

        while (!at(p, Tok.RBrace) && !at(p, Tok.End)) {
            if (at(p, Tok.KwFunc)) {
                AstLib.push(p.arena, id, funcDecl(p));
                continue;
            }
            eat(p, Tok.KwExport);
            Token memory f = expect(p, Tok.Ident, "a field name or 'func'");
            expect(p, Tok.Colon, "':'");
            uint32 fty = typeExpr(p);
            uint32 fnode = node(p, NodeKind.Field, f.text, f);
            p.arena.slots[fnode].a = fty;
            AstLib.push(p.arena, id, fnode);
            if (!eat(p, Tok.Semi)) expect(p, Tok.Comma, "';'");
        }

        expect(p, Tok.RBrace, "'}'");
        eat(p, Tok.Semi);
        return id;
    }

    /// Macro bodies are quote forms.
    function macroDecl(State memory p) internal pure returns (uint32) {
        Token memory name = expect(p, Tok.Ident, "a macro name");
        uint32 id = node(p, NodeKind.MacroDecl, name.text, name);
        expect(p, Tok.LParen, "'('");

        while (!at(p, Tok.RParen) && !at(p, Tok.End)) {
            Token memory t = expect(p, Tok.Ident, "a macro parameter");
            AstLib.push(p.arena, id, node(p, NodeKind.Param, t.text, t));
            if (!eat(p, Tok.Comma)) break;
        }
        expect(p, Tok.RParen, "')'");
        expect(p, Tok.MatchArrow, "'=>'");

        Token memory q = expect(p, Tok.KwQuote, "'quote'");
        uint32 quoted = node(p, NodeKind.Quote, "", q);
        p.arena.slots[quoted].a = quoteBody(p, q);
        p.arena.slots[id].b = quoted;
        expect(p, Tok.Semi, "';'");
        return id;
    }

    /// The part after `quote`: either a statement block or an expression.
    function quoteBody(State memory p, Token memory origin)
        internal pure returns (uint32)
    {
        origin;
        if (at(p, Tok.LBrace)) return codeBlock(p);
        if (eat(p, Tok.LParen)) {
            uint32 e = expr(p);
            expect(p, Tok.RParen, "')'");
            return e;
        }
        return expr(p);
    }

    function implDecl(State memory p) internal pure returns (uint32) {
        Token memory name = expect(p, Tok.Ident, "an interface or type name");
        uint32 id = node(p, NodeKind.ImplDecl, name.text, name);
        if (eat(p, Tok.KwFor)) {
            Token memory target = expect(p, Tok.Ident, "a target type");
            p.arena.slots[id].a = node(p, NodeKind.TypeName, target.text, target);
        }
        expect(p, Tok.LBrace, "'{'");
        while (!at(p, Tok.RBrace) && !at(p, Tok.End)) {
            if (at(p, Tok.KwFunc)) {
                AstLib.push(p.arena, id, funcDecl(p));
            } else {
                complain(p, string.concat("expected 'func', found '", cur(p).text, "'"));
                eat(p, cur(p).kind);
            }
        }
        expect(p, Tok.RBrace, "'}'");
        eat(p, Tok.Semi);
        return id;
    }

    // ---- statements -----------------------------------------------------------

    function codeBlock(State memory p) internal pure returns (uint32) {
        Token memory open = expect(p, Tok.LBrace, "'{'");
        uint32 id = node(p, NodeKind.Block, "", open);
        while (!at(p, Tok.RBrace) && !at(p, Tok.End)) {
            uint32 s = statement(p);
            if (s != AstLib.NIL) AstLib.push(p.arena, id, s);
        }
        expect(p, Tok.RBrace, "'}'");
        return id;
    }

    function condition(State memory p) internal pure returns (uint32) {
        bool old = p.noStruct;
        p.noStruct = true;
        uint32 e = expr(p);
        p.noStruct = old;
        return e;
    }

    function statement(State memory p) internal pure returns (uint32) {
        Token memory t = cur(p);

        if (eat(p, Tok.KwLet) || eat(p, Tok.KwStatic)) {
            bool isMutable = eat(p, Tok.KwMut);
            Token memory name = expect(p, Tok.Ident, "a binding name");
            uint32 id = node(p, NodeKind.LetStmt, name.text, name);
            p.arena.slots[id].c = t.kind == Tok.KwStatic ? 2 : (isMutable ? 1 : 0);
            if (eat(p, Tok.Colon)) p.arena.slots[id].a = typeExpr(p);
            expect(p, Tok.Eq, "'=' in binding");
            p.arena.slots[id].b = expr(p);
            expect(p, Tok.Semi, "';'");
            return id;
        }

        if (eat(p, Tok.KwReturn)) {
            uint32 id = node(p, NodeKind.ReturnStmt, "", t);
            if (!at(p, Tok.Semi)) p.arena.slots[id].a = expr(p);
            expect(p, Tok.Semi, "';'");
            return id;
        }

        if (eat(p, Tok.KwAfter) || eat(p, Tok.KwAfterErr)) {
            uint32 id = node(p, NodeKind.AfterStmt, t.kind == Tok.KwAfter ? "after" : "after_err", t);
            p.arena.slots[id].a = expr(p);
            expect(p, Tok.Semi, "';'");
            return id;
        }

        if (eat(p, Tok.KwRaise)) {
            uint32 id = node(p, NodeKind.RaiseStmt, "", t);
            p.arena.slots[id].a = expr(p);
            expect(p, Tok.Semi, "';'");
            return id;
        }

        if (eat(p, Tok.KwIf)) {
            uint32 id = node(p, NodeKind.IfStmt, "", t);
            p.arena.slots[id].a = condition(p);
            p.arena.slots[id].b = codeBlock(p);
            if (eat(p, Tok.KwElse)) {
                p.arena.slots[id].c = at(p, Tok.KwIf) ? statement(p) : codeBlock(p);
            }
            return id;
        }

        if (eat(p, Tok.KwWhile)) {
            uint32 id = node(p, NodeKind.WhileStmt, "", t);
            p.arena.slots[id].a = condition(p);
            if (eat(p, Tok.Colon)) {
                expect(p, Tok.LParen, "'(' after ':'");
                p.arena.slots[id].b = assignment(p, t);
                expect(p, Tok.RParen, "')'");
            }
            p.arena.slots[id].c = codeBlock(p);
            return id;
        }

        if (eat(p, Tok.KwFor)) {
            Token memory name = expect(p, Tok.Ident, "a loop variable");
            uint32 id = node(p, NodeKind.ForStmt, name.text, name);
            if (eat(p, Tok.Comma)) {
                Token memory value = expect(p, Tok.Ident, "a value variable");
                p.arena.slots[id].c = node(p, NodeKind.Name, value.text, value);
            }
            expect(p, Tok.KwIn, "'in'");
            p.arena.slots[id].a = condition(p);
            p.arena.slots[id].b = codeBlock(p);
            return id;
        }

        if (eat(p, Tok.KwDo)) {
            uint32 id = node(p, NodeKind.DoStmt, "", t);
            p.arena.slots[id].a = codeBlock(p);
            expect(p, Tok.KwWhile, "'while' after 'do' block");
            p.arena.slots[id].b = condition(p);
            expect(p, Tok.Semi, "';'");
            return id;
        }

        if (eat(p, Tok.KwLoop)) {
            uint32 id = node(p, NodeKind.LoopStmt, "", t);
            p.arena.slots[id].a = codeBlock(p);
            return id;
        }

        if (eat(p, Tok.KwMatch)) {
            uint32 id = node(p, NodeKind.MatchStmt, "", t);
            p.arena.slots[id].a = condition(p);
            expect(p, Tok.LBrace, "'{'");
            while (!at(p, Tok.RBrace) && !at(p, Tok.End)) {
                Token memory pat = cur(p);
                eat(p, pat.kind);
                uint32 arm = node(p, NodeKind.MatchArm, pat.text, pat);
                if (pat.kind == Tok.IntLit || pat.kind == Tok.CharLit ||
                    pat.kind == Tok.KwTrue || pat.kind == Tok.KwFalse)
                {
                    p.arena.slots[arm].text = string.concat("#", pat.text);
                    if (pat.kind == Tok.IntLit || pat.kind == Tok.CharLit) {
                        p.arena.slots[arm].number = literalNumber(pat.text);
                    } else {
                        p.arena.slots[arm].number =
                            keccak256(bytes(pat.text)) == keccak256("true")
                                ? int256(1) : int256(0);
                    }
                }
                if (eat(p, Tok.LParen)) {
                    Token memory binding = expect(p, Tok.Ident, "a pattern binding");
                    p.arena.slots[arm].a = node(p, NodeKind.Name, binding.text, binding);
                    expect(p, Tok.RParen, "')'");
                }
                expect(p, Tok.MatchArrow, "'=>'");
                p.arena.slots[arm].b = at(p, Tok.LBrace) ? codeBlock(p) : expr(p);
                AstLib.push(p.arena, id, arm);
                eat(p, Tok.Comma);
            }
            expect(p, Tok.RBrace, "'}'");
            return id;
        }

        if (at(p, Tok.KwBreak) || at(p, Tok.KwContinue)) {
            bool isBreak = eat(p, Tok.KwBreak);
            if (!isBreak) eat(p, Tok.KwContinue);
            uint32 id = node(p, isBreak ? NodeKind.BreakStmt : NodeKind.ContinueStmt, "", t);
            if (at(p, Tok.Ident)) {
                Token memory label = cur(p);
                eat(p, Tok.Ident);
                p.arena.slots[id].text = label.text;
            }
            if (!at(p, Tok.Semi)) p.arena.slots[id].a = expr(p);
            expect(p, Tok.Semi, "';'");
            return id;
        }

        uint32 s = assignment(p, t);
        expect(p, Tok.Semi, "';'");
        return s;
    }

    /// An expression, optionally followed by an assignment operator.
    /// Shared by statement bodies and `while cond : (step)` continuations.
    function assignment(State memory p, Token memory origin)
        internal pure returns (uint32)
    {
        uint32 lhs = expr(p);
        Tok k = cur(p).kind;
        if (k == Tok.Eq || k == Tok.PlusEq || k == Tok.MinusEq ||
            k == Tok.StarEq || k == Tok.SlashEq || k == Tok.PercentEq ||
            k == Tok.AmpEq || k == Tok.PipeEq || k == Tok.CaretEq ||
            k == Tok.ShlEq || k == Tok.ShrEq)
        {
            eat(p, k);
            uint32 id = node(p, NodeKind.AssignStmt, spell(k), origin);
            p.arena.slots[id].a = lhs;
            p.arena.slots[id].b = expr(p);
            return id;
        }
        uint32 plain = node(p, NodeKind.ExprStmt, "", origin);
        p.arena.slots[plain].a = lhs;
        return plain;
    }

    // ---- expressions ----------------------------------------------------------

    function precedence(Tok k) internal pure returns (uint8) {
        if (k == Tok.Range) return 1; // lowest: `a + 1..b * 2` is (a+1)..(b*2)
        if (k == Tok.OrOr || k == Tok.KwOr) return 2;
        if (k == Tok.AndAnd || k == Tok.KwAnd) return 3;
        if (k == Tok.EqEq || k == Tok.Ne) return 4;
        if (k == Tok.Lt || k == Tok.Le || k == Tok.Gt || k == Tok.Ge) return 5;
        if (k == Tok.Pipe) return 6;
        if (k == Tok.Caret) return 7;
        if (k == Tok.Amp) return 8;
        if (k == Tok.Shl || k == Tok.Shr) return 9;
        if (k == Tok.Plus || k == Tok.Minus) return 10;
        if (k == Tok.Star || k == Tok.Slash || k == Tok.Percent) return 11;
        if (k == Tok.KwAs) return 12;
        return 0;
    }

    function spell(Tok k) internal pure returns (string memory) {
        if (k == Tok.Plus) return "+";
        if (k == Tok.Minus) return "-";
        if (k == Tok.Star) return "*";
        if (k == Tok.Slash) return "/";
        if (k == Tok.Percent) return "%";
        if (k == Tok.EqEq) return "==";
        if (k == Tok.Ne) return "!=";
        if (k == Tok.Lt) return "<";
        if (k == Tok.Le) return "<=";
        if (k == Tok.Gt) return ">";
        if (k == Tok.Ge) return ">=";
        if (k == Tok.AndAnd || k == Tok.KwAnd) return "and";
        if (k == Tok.OrOr || k == Tok.KwOr) return "or";
        if (k == Tok.Amp) return "&";
        if (k == Tok.Pipe) return "|";
        if (k == Tok.Caret) return "^";
        if (k == Tok.Shl) return "<<";
        if (k == Tok.Shr) return ">>";
        if (k == Tok.Range) return "..";
        if (k == Tok.KwAs) return "as";
        if (k == Tok.Eq) return "=";
        if (k == Tok.PlusEq) return "+=";
        if (k == Tok.MinusEq) return "-=";
        if (k == Tok.StarEq) return "*=";
        if (k == Tok.SlashEq) return "/=";
        if (k == Tok.PercentEq) return "%=";
        if (k == Tok.AmpEq) return "&=";
        if (k == Tok.PipeEq) return "|=";
        if (k == Tok.CaretEq) return "^=";
        if (k == Tok.ShlEq) return "<<=";
        if (k == Tok.ShrEq) return ">>=";
        return "?";
    }

    function expr(State memory p) internal pure returns (uint32) {
        if (p.depth >= 16) {
            complain(p, "expression nested too deeply");
            return node(p, NodeKind.IntLit, "0", cur(p));
        }
        p.depth++;
        uint32 r = binary(p, 1);
        p.depth--;
        return r;
    }

    function binary(State memory p, uint8 minPrec) internal pure returns (uint32) {
        uint32 lhs = unary(p);
        while (true) {
            uint8 prec = precedence(cur(p).kind);
            if (prec == 0 || prec < minPrec) break;
            Token memory op = cur(p);
            eat(p, op.kind);
            uint32 rhs = binary(p, prec + 1);
            uint32 id = node(p, NodeKind.Binary, spell(op.kind), op);
            p.arena.slots[id].a = lhs;
            p.arena.slots[id].b = rhs;
            lhs = id;
        }
        return lhs;
    }

    function unary(State memory p) internal pure returns (uint32) {
        Token memory t = cur(p);
        if (eat(p, Tok.Minus)) return deep(p, NodeKind.Unary, "-", t);
        if (eat(p, Tok.KwNot)) return deep(p, NodeKind.Unary, "not", t);
        if (eat(p, Tok.Tilde)) return deep(p, NodeKind.Unary, "~", t);
        if (eat(p, Tok.Star)) return deep(p, NodeKind.Unary, "*", t);
        if (eat(p, Tok.Amp)) return deep(p, NodeKind.Unary, "&", t);
        if (eat(p, Tok.Bang)) return deep(p, NodeKind.Lift, "!", t);
        return postfix(p);
    }

    // Bounds prefix/nesting recursion so hostile input cannot exhaust the stack.
    function deep(State memory p, NodeKind k, string memory text, Token memory t)
        internal pure returns (uint32)
    {
        if (p.depth >= 16) {
            complain(p, "expression nested too deeply");
            return node(p, NodeKind.IntLit, "0", t);
        }
        p.depth++;
        uint32 r = wrap(p, k, text, t);
        p.depth--;
        return r;
    }

    function wrap(State memory p, NodeKind k, string memory text, Token memory origin)
        internal pure returns (uint32)
    {
        uint32 id = node(p, k, text, origin);
        p.arena.slots[id].a = unary(p);
        return id;
    }

    function structLiteral(State memory p, string memory typeName, Token memory origin)
        internal pure returns (uint32)
    {
        uint32 lit = node(p, NodeKind.StructLit, typeName, origin);
        uint32 typeNode = node(p, NodeKind.TypeName, typeName, origin);
        p.arena.slots[lit].a = typeNode;
        expect(p, Tok.LBrace, "'{'");
        while (!at(p, Tok.RBrace) && !at(p, Tok.End)) {
            Token memory f = expect(p, Tok.Ident, "a field name");
            expect(p, Tok.Colon, "':'");
            uint32 fname = node(p, NodeKind.FieldInit, f.text, f);
            p.arena.slots[fname].a = expr(p);
            AstLib.push(p.arena, lit, fname);
            if (!eat(p, Tok.Comma)) break;
        }
        expect(p, Tok.RBrace, "'}'");
        return lit;
    }

    function postfix(State memory p) internal pure returns (uint32) {
        uint32 e = primary(p);
        while (true) {
            if (at(p, Tok.LParen)) {
                uint32 holder = node(p, NodeKind.Block, "", cur(p));
                expect(p, Tok.LParen, "'('");
                while (!at(p, Tok.RParen) && !at(p, Tok.End)) {
                    AstLib.push(p.arena, holder, expr(p));
                    if (!eat(p, Tok.Comma)) break;
                }
                expect(p, Tok.RParen, "')'");
                uint32 call = node(p, NodeKind.Call, "", cur(p));
                p.arena.slots[call].a = e;
                p.arena.slots[call].b = holder;
                e = call;
                continue;
            }
            if (eat(p, Tok.Dot)) {
                Token memory f = expect(p, Tok.Ident, "a field name");
                uint32 id = node(p, NodeKind.Member, f.text, f);
                p.arena.slots[id].a = e;
                e = id;
                continue;
            }
            if (eat(p, Tok.LBracket)) {
                uint32 inside = expr(p);
                expect(p, Tok.RBracket, "']'");
                if (at(p, Tok.LBrace) && !p.noStruct &&
                    p.arena.slots[e].kind == NodeKind.Name)
                {
                    // `Stack[T]{ ... }` is a generic literal, not an index.
                    e = structLiteral(p, p.arena.slots[e].text, cur(p));
                } else {
                    uint32 id = node(p, NodeKind.Index, "", cur(p));
                    p.arena.slots[id].a = e;
                    p.arena.slots[id].b = inside;
                    e = id;
                }
                continue;
            }
            if (eat(p, Tok.Question)) {
                uint32 id = node(p, NodeKind.Unwrap, "?", cur(p));
                p.arena.slots[id].a = e;
                e = id;
                continue;
            }
            if (eat(p, Tok.Elvis)) {
                uint32 id = node(p, NodeKind.Fallback, "?:", cur(p));
                p.arena.slots[id].a = e;
                p.arena.slots[id].b = expr(p);
                e = id;
                continue;
            }
            if (eat(p, Tok.KwRescue)) {
                uint32 id = node(p, NodeKind.Rescue, "", cur(p));
                expect(p, Tok.Pipe, "'|'");
                Token memory binding = expect(p, Tok.Ident, "an error binding");
                expect(p, Tok.Pipe, "'|'");
                p.arena.slots[id].text = binding.text;
                p.arena.slots[id].a = e;
                p.arena.slots[id].b = at(p, Tok.LBrace) ? codeBlock(p) : expr(p);
                e = id;
                continue;
            }
            break;
        }
        return e;
    }

    function primary(State memory p) internal pure returns (uint32) {
        Token memory t = cur(p);

        if (t.kind == Tok.IntLit || t.kind == Tok.FloatLit ||
            t.kind == Tok.StrLit || t.kind == Tok.CharLit ||
            t.kind == Tok.KwTrue || t.kind == Tok.KwFalse || t.kind == Tok.KwNone)
        {
            eat(p, t.kind);
            NodeKind k = NodeKind.Name;
            if (t.kind == Tok.IntLit) k = NodeKind.IntLit;
            else if (t.kind == Tok.FloatLit) k = NodeKind.FloatLit;
            else if (t.kind == Tok.StrLit) k = NodeKind.StrLit;
            else if (t.kind == Tok.CharLit) k = NodeKind.CharLit;
            else if (t.kind == Tok.KwTrue || t.kind == Tok.KwFalse) k = NodeKind.BoolLit;
            else if (t.kind == Tok.KwNone) k = NodeKind.NoneLit;

            uint32 id = node(p, k, t.kind == Tok.StrLit ? unquote(t.text) : t.text, t);
            if (k == NodeKind.IntLit || k == NodeKind.CharLit) {
                p.arena.slots[id].number = literalNumber(t.text);
            } else if (k == NodeKind.FloatLit) {
                p.arena.slots[id].number = int256(floatBits(t.text));
            }
            return id;
        }

        if (eat(p, Tok.KwQuote)) {
            uint32 quoted = node(p, NodeKind.Quote, "", t);
            p.arena.slots[quoted].a = quoteBody(p, t);
            return quoted;
        }

        if (eat(p, Tok.KwUnquote)) {
            uint32 hole = node(p, NodeKind.Unquote, "", t);
            expect(p, Tok.LParen, "'(' after unquote");
            p.arena.slots[hole].a = expr(p);
            expect(p, Tok.RParen, "')'");
            return hole;
        }

        if (at(p, Tok.LBrace)) {
            // A bare block is an expression node so a macro can receive a
            // statement fragment as an argument: `unless(cond, { ... })`.
            return codeBlock(p);
        }

        if (eat(p, Tok.Dollar)) {
            Token memory name = expect(p, Tok.Ident, "an intrinsic name");
            uint32 callee = node(p, NodeKind.Name, string.concat("$", name.text), name);
            uint32 holder = node(p, NodeKind.Block, "", name);
            expect(p, Tok.LParen, "'('");
            while (!at(p, Tok.RParen) && !at(p, Tok.End)) {
                AstLib.push(p.arena, holder, expr(p));
                if (!eat(p, Tok.Comma)) break;
            }
            expect(p, Tok.RParen, "')'");
            uint32 call = node(p, NodeKind.Call, "", name);
            p.arena.slots[call].a = callee;
            p.arena.slots[call].b = holder;
            return call;
        }

        if (eat(p, Tok.LParen)) {
            uint32 first = expr(p);
            if (!eat(p, Tok.Comma)) {
                expect(p, Tok.RParen, "')'");
                return first;
            }
            uint32 tuple = node(p, NodeKind.ArrayLit, "", t);
            AstLib.push(p.arena, tuple, first);
            while (!at(p, Tok.RParen) && !at(p, Tok.End)) {
                AstLib.push(p.arena, tuple, expr(p));
                if (!eat(p, Tok.Comma)) break;
            }
            expect(p, Tok.RParen, "')'");
            return tuple;
        }

        if (eat(p, Tok.LBracket)) {
            uint32 arr = node(p, NodeKind.ArrayLit, "", t);
            while (!at(p, Tok.RBracket) && !at(p, Tok.End)) {
                AstLib.push(p.arena, arr, expr(p));
                if (!eat(p, Tok.Comma)) break;
            }
            expect(p, Tok.RBracket, "']'");
            return arr;
        }

        if (t.kind == Tok.Ident || t.kind == Tok.KwSelf) {
            eat(p, t.kind);
            if (keccak256(bytes(t.text)) == keccak256("error") && eat(p, Tok.Dot)) {
                Token memory e = expect(p, Tok.Ident, "an error name");
                return node(p, NodeKind.Name, string.concat("error.", e.text), e);
            }

            if (at(p, Tok.LBrace) && !p.noStruct) {
                return structLiteral(p, t.text, t);
            }

            return node(p, NodeKind.Name, t.text, t);
        }

        complain(p, string.concat("unexpected '", t.text, "' in expression"));
        if (t.kind != Tok.End) eat(p, t.kind);
        return node(p, NodeKind.Name, t.text, t);
    }

    // ---- types ----------------------------------------------------------------

    function typeExpr(State memory p) internal pure returns (uint32) {
        Token memory t = cur(p);
        uint32 base;

        if (eat(p, Tok.Star)) {
            bool frozen = eat(p, Tok.KwConst);
            uint32 inner = typeExpr(p);
            uint32 id = node(p, NodeKind.TypePtr, frozen ? "const" : "", t);
            p.arena.slots[id].a = inner;
            base = id;
        } else if (eat(p, Tok.LBracket)) {
            if (eat(p, Tok.RBracket)) {
                eat(p, Tok.KwConst);
                uint32 inner = typeExpr(p);
                uint32 id = node(p, NodeKind.TypeSlice, "", t);
                p.arena.slots[id].a = inner;
                base = id;
            } else {
                uint32 size = expr(p);
                expect(p, Tok.RBracket, "']'");
                uint32 inner = typeExpr(p);
                uint32 id = node(p, NodeKind.TypeArray, "", t);
                p.arena.slots[id].a = inner;
                p.arena.slots[id].b = size;
                base = id;
            }
        } else if (eat(p, Tok.Question)) {
            uint32 inner = typeExpr(p);
            uint32 id = node(p, NodeKind.TypeOpt, "", t);
            p.arena.slots[id].a = inner;
            base = id;
        } else if (eat(p, Tok.KwAny)) {
            Token memory iface = expect(p, Tok.Ident, "an interface name");
            base = node(p, NodeKind.TypeAny, iface.text, iface);
        } else if (eat(p, Tok.LParen)) {
            uint32 tuple = node(p, NodeKind.TypeTuple, "", t);
            while (!at(p, Tok.RParen) && !at(p, Tok.End)) {
                AstLib.push(p.arena, tuple, typeExpr(p));
                if (!eat(p, Tok.Comma)) break;
            }
            expect(p, Tok.RParen, "')'");
            base = tuple;
        } else {
            Token memory name = cur(p);
            if (name.kind != Tok.Ident && name.kind != Tok.KwVoid && name.kind != Tok.KwConst) {
                expect(p, Tok.Ident, "a type name");
                name = cur(p);
            }
            eat(p, name.kind);
            if (at(p, Tok.LBracket)) {
                uint32 generic = node(p, NodeKind.TypeGeneric, name.text, name);
                expect(p, Tok.LBracket, "'['");
                while (!at(p, Tok.RBracket) && !at(p, Tok.End)) {
                    AstLib.push(p.arena, generic, typeExpr(p));
                    if (!eat(p, Tok.Comma)) break;
                }
                expect(p, Tok.RBracket, "']'");
                base = generic;
            } else {
                base = node(p, NodeKind.TypeName, name.text, name);
            }
        }

        if (eat(p, Tok.BangBang)) {
            uint32 errSet = AstLib.NIL;
            if (at(p, Tok.Ident)) errSet = typeExpr(p);
            uint32 id = node(p, NodeKind.TypeErr, "", t);
            p.arena.slots[id].a = base;
            p.arena.slots[id].b = errSet;
            base = id;
        }

        return base;
    }

    // ---- text helpers ---------------------------------------------------------

    function literalNumber(string memory s) internal pure returns (int256) {
        bytes memory b = bytes(s);
        if (b.length == 0) return 0;
        uint base = 10;
        uint i = 0;
        if (b.length > 2 && uint8(b[0]) == 48) {
            uint8 x = uint8(b[1]);
            if (x == 120 || x == 88) { base = 16; i = 2; }
            else if (x == 98 || x == 66) { base = 2; i = 2; }
            else if (x == 111 || x == 79) { base = 8; i = 2; }
        }
        if (b.length == 3 && uint8(b[0]) == 39) return int256(uint256(uint8(b[1])));
        int256 acc = 0;
        for (; i < b.length; i++) {
            uint8 c = uint8(b[i]);
            if (c == 95) continue;
            uint d;
            if (c >= 48 && c <= 57) d = c - 48;
            else if (c >= 65 && c <= 70) d = c - 65 + 10;
            else if (c >= 97 && c <= 102) d = c - 97 + 10;
            else break;
            if (d >= base) break;
            // Saturate instead of overflowing on absurd literals.
            if (acc <= 4611686018427387904) {
                acc = acc * int256(base) + int256(d);
            }
        }
        return acc;
    }

    function bitlen256(uint256 v) internal pure returns (uint256) {
        uint256 n = 0;
        while (v > 0) {
            n++;
            v >>= 1;
        }
        return n;
    }

    // IEEE-754 binary64 bits for a decimal literal. Saturates to 0/inf outside range.
    function floatBits(string memory s) internal pure returns (uint256) {
        bytes memory b = bytes(s);
        uint256 digits = 0;
        int256 e10 = 0;
        bool frac = false;
        bool started = false;
        uint32 sig = 0;
        for (uint i = 0; i < b.length; i++) {
            uint8 c = uint8(b[i]);
            if (c == 46) { frac = true; continue; }
            if (c == 101 || c == 69) {
                i++;
                bool neg = false;
                if (i < b.length && uint8(b[i]) == 45) { neg = true; i++; }
                else if (i < b.length && uint8(b[i]) == 43) { i++; }
                uint256 e = 0;
                for (; i < b.length; i++) {
                    uint8 d = uint8(b[i]);
                    if (d < 48 || d > 57) break;
                    e = e * 10 + (d - 48);
                }
                e10 += neg ? -int256(e) : int256(e);
                break;
            }
            if (c == 95) continue;
            if (c < 48 || c > 57) break;
            uint256 d = c - 48;
            if (!started && d == 0) { if (frac) e10 -= 1; continue; }
            started = true;
            if (sig < 19) {
                digits = digits * 10 + d;
                sig++;
                if (frac) e10 -= 1;
            } else if (!frac) {
                e10 += 1;
            }
        }
        if (digits == 0) return 0;
        if (e10 > 308) return 0x7FF0000000000000;
        if (e10 < -330) return 0;
        uint256 num = digits;
        uint256 den = 1;
        while (e10 > 38) { num *= 10; e10 -= 1; }
        while (e10 < -38) { den *= 10; e10 += 1; }
        if (e10 >= 0) { for (int256 k = 0; k < e10; k++) num *= 10; }
        else { for (int256 k = 0; k < -e10; k++) den *= 10; }
        return rationalToBits(num, den);
    }

    function rationalToBits(uint256 num, uint256 den) internal pure returns (uint256) {
        if (num == 0) return 0;
        uint256 qint = num / den;
        uint256 rem = num % den;
        uint256 mant = 0;
        uint32 sigbits = 0;
        int256 e2 = 0;
        bool seen = false;
        bool sticky = false;
        if (qint > 0) {
            int256 pos = int256(bitlen256(qint)) - 1;
            while (pos >= 0) {
                uint256 bit = (qint >> uint256(pos)) & 1;
                if (!seen) { seen = true; e2 = pos; }
                if (sigbits < 54) { mant = (mant << 1) | bit; sigbits++; }
                else if (bit == 1) sticky = true;
                pos--;
            }
        }
        int256 fpos = -1;
        while (sigbits < 54 && rem > 0) {
            rem *= 2;
            uint256 bit = rem >= den ? 1 : 0;
            if (bit == 1) rem -= den;
            if (!seen) {
                if (bit == 0) { e2 = fpos; fpos--; continue; }
                seen = true;
                e2 = fpos;
            }
            mant = (mant << 1) | bit;
            sigbits++;
            fpos--;
        }
        if (!seen) return 0;
        if (rem > 0) sticky = true;
        if (sigbits < 54) {
            mant <<= (54 - sigbits);
            sigbits = 54;
        }
        uint256 guard = mant & 1;
        mant >>= 1;
        if (guard == 1 && (sticky || (mant & 1) == 1)) mant += 1;
        if (mant >= (uint256(1) << 53)) { mant >>= 1; e2 += 1; }
        if (e2 > 1023) return 0x7FF0000000000000;
        if (e2 >= -1022) {
            uint256 expBits = uint256(e2 + 1023);
            return (expBits << 52) | (mant & ((uint256(1) << 52) - 1));
        }
        uint256 shift = uint256(-1022 - e2);
        if (shift >= 54) return 0;
        uint256 m = mant >> shift;
        bool g = ((mant >> (shift - 1)) & 1) == 1;
        uint256 maskBelow = (uint256(1) << (shift - 1)) - 1;
        bool st = sticky || (mant & maskBelow) != 0;
        if (g && (st || (m & 1) == 1)) m += 1;
        if (m >= (uint256(1) << 52)) return uint256(1) << 52;
        return m;
    }

    function unquote(string memory s) internal pure returns (string memory) {
        bytes memory b = bytes(s);
        if (b.length < 2) return "";
        bytes memory scratch = new bytes(b.length);
        uint j = 0;
        for (uint i = 1; i < b.length - 1; i++) {
            uint8 c = uint8(b[i]);
            if (c == 92 && i + 1 < b.length - 1) {
                uint8 e = uint8(b[++i]);
                if (e == 110) scratch[j++] = bytes1(uint8(10));
                else if (e == 116) scratch[j++] = bytes1(uint8(9));
                else if (e == 114) scratch[j++] = bytes1(uint8(13));
                else if (e == 48) scratch[j++] = bytes1(uint8(0));
                else scratch[j++] = bytes1(e);
            } else {
                scratch[j++] = b[i];
            }
        }
        bytes memory out = new bytes(j);
        for (uint k = 0; k < j; k++) out[k] = scratch[k];
        return string(out);
    }
}
