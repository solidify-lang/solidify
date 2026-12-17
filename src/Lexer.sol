// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./Token.sol";

/// Hand-written scanner.
library SolidifyLexer {
    struct Cursor {
        bytes src;
        uint i;
        uint line;
        uint col;
    }

    // ---- character predicates -------------------------------------------------

    function peek(Cursor memory c) internal pure returns (uint8) {
        return c.i < c.src.length ? uint8(c.src[c.i]) : 0;
    }

    function peek2(Cursor memory c) internal pure returns (uint8) {
        return c.i + 1 < c.src.length ? uint8(c.src[c.i + 1]) : 0;
    }

    function peek3(Cursor memory c) internal pure returns (uint8) {
        return c.i + 2 < c.src.length ? uint8(c.src[c.i + 2]) : 0;
    }

    function advance(Cursor memory c) internal pure returns (uint8 v) {
        v = uint8(c.src[c.i++]);
        if (v == 10) {
            c.line++;
            c.col = 1;
        } else {
            c.col++;
        }
    }

    function isDigit(uint8 x) internal pure returns (bool) {
        return x >= 48 && x <= 57;
    }

    function isHex(uint8 x) internal pure returns (bool) {
        return isDigit(x) || (x >= 65 && x <= 70) || (x >= 97 && x <= 102);
    }

    function isAlpha(uint8 x) internal pure returns (bool) {
        return (x >= 65 && x <= 90) || (x >= 97 && x <= 122) || x == 95;
    }

    function isAlnum(uint8 x) internal pure returns (bool) {
        return isAlpha(x) || isDigit(x);
    }

    function isSpace(uint8 x) internal pure returns (bool) {
        return x == 32 || x == 9 || x == 10 || x == 13;
    }

    // ---- token emission -------------------------------------------------------

    function sliceText(bytes memory src, uint from, uint to)
        internal pure returns (string memory)
    {
        bytes memory out = new bytes(to - from);
        for (uint i = from; i < to; i++) out[i - from] = src[i];
        return string(out);
    }

    function push(
        Token[] memory out,
        uint n,
        Tok kind,
        Cursor memory c,
        uint start
    ) internal pure returns (uint) {
        out[n] = Token(kind, sliceText(c.src, start, c.i), uint32(c.line), uint32(c.col));
        return n + 1;
    }

    // ---- trivia ---------------------------------------------------------------

    function skipTrivia(Cursor memory c) internal pure {
        while (c.i < c.src.length) {
            uint8 a = peek(c);
            if (isSpace(a)) {
                advance(c);
                continue;
            }
            if (a == 35) { // '#'
                while (c.i < c.src.length && peek(c) != 10) advance(c);
                continue;
            }
            if (a == 47 && peek2(c) == 42) { // '/*'
                advance(c);
                advance(c);
                uint depth = 1;
                while (c.i < c.src.length && depth > 0) {
                    if (peek(c) == 47 && peek2(c) == 42) {
                        advance(c);
                        advance(c);
                        depth++;
                    } else if (peek(c) == 42 && peek2(c) == 47) {
                        advance(c);
                        advance(c);
                        depth--;
                    } else {
                        advance(c);
                    }
                }
                continue;
            }
            break;
        }
    }

    // ---- literals -------------------------------------------------------------

    function scanNumber(Cursor memory c) internal pure {
        bool isHexMode = false;
        if (peek(c) == 48 && (peek2(c) == 120 || peek2(c) == 88)) { // 0x
            advance(c);
            advance(c);
            isHexMode = true;
        } else if (peek(c) == 48 && (peek2(c) == 98 || peek2(c) == 66)) { // 0b
            advance(c);
            advance(c);
        } else if (peek(c) == 48 && (peek2(c) == 111 || peek2(c) == 79)) { // 0o
            advance(c);
            advance(c);
        }

        while (c.i < c.src.length) {
            uint8 x = peek(c);
            if (isAlnum(x) || x == 95) {
                advance(c);
                continue;
            }
            // fractional part: only when a digit follows the dot
            if (x == 46 && peek2(c) >= 48 && peek2(c) <= 57) {
                advance(c);
                continue;
            }
            // exponent sign: only for a real exponent marker followed by a
            // digit. 'e' is a hex digit, so 0x1e-2 must stay two tokens.
            if ((x == 43 || x == 45) && c.i > 0 && isDigit(peek2(c))) {
                uint8 prev = uint8(c.src[c.i - 1]);
                bool marker = isHexMode
                    ? (prev == 112 || prev == 80)
                    : (prev == 101 || prev == 69);
                if (marker) {
                    advance(c);
                    continue;
                }
            }
            break;
        }
        if (isHexMode) {
            // Hex floats are consumed as one token above; nothing extra to do.
        }
    }

    function scanQuoted(Cursor memory c, uint8 quote) internal pure returns (bool closed) {
        advance(c); // opening quote
        while (c.i < c.src.length) {
            uint8 x = peek(c);
            if (x == quote) {
                advance(c);
                return true;
            }
            if (x == 92) { // backslash
                advance(c);
                if (c.i >= c.src.length) return false;
                uint8 e = peek(c);
                if (e == 120) { // \xNN
                    advance(c);
                    if (isHex(peek(c))) advance(c);
                    if (isHex(peek(c))) advance(c);
                } else if (e == 117 && peek2(c) == 123) { // \u{...}
                    advance(c);
                    advance(c);
                    while (c.i < c.src.length && peek(c) != 125) advance(c);
                    if (c.i < c.src.length) advance(c);
                } else {
                    advance(c);
                }
                continue;
            }
            advance(c);
        }
        return false;
    }

    // ---- identifiers ----------------------------------------------------------

    function classify(string memory word) internal pure returns (Tok) {
        bytes32 h = keccak256(bytes(word));
        if (h == keccak256("func")) return Tok.KwFunc;
        if (h == keccak256("let")) return Tok.KwLet;
        if (h == keccak256("mut")) return Tok.KwMut;
        if (h == keccak256("const")) return Tok.KwConst;
        if (h == keccak256("static")) return Tok.KwStatic;
        if (h == keccak256("type")) return Tok.KwType;
        if (h == keccak256("class")) return Tok.KwClass;
        if (h == keccak256("macro")) return Tok.KwMacro;
        if (h == keccak256("quote")) return Tok.KwQuote;
        if (h == keccak256("unquote")) return Tok.KwUnquote;
        if (h == keccak256("interface")) return Tok.KwInterface;
        if (h == keccak256("impl")) return Tok.KwImpl;
        if (h == keccak256("for")) return Tok.KwFor;
        if (h == keccak256("in")) return Tok.KwIn;
        if (h == keccak256("any")) return Tok.KwAny;
        if (h == keccak256("if")) return Tok.KwIf;
        if (h == keccak256("else")) return Tok.KwElse;
        if (h == keccak256("while")) return Tok.KwWhile;
        if (h == keccak256("do")) return Tok.KwDo;
        if (h == keccak256("loop")) return Tok.KwLoop;
        if (h == keccak256("match")) return Tok.KwMatch;
        if (h == keccak256("otherwise")) return Tok.KwOtherwise;
        if (h == keccak256("break")) return Tok.KwBreak;
        if (h == keccak256("continue")) return Tok.KwContinue;
        if (h == keccak256("return")) return Tok.KwReturn;
        if (h == keccak256("after_err")) return Tok.KwAfterErr;
        if (h == keccak256("after")) return Tok.KwAfter;
        if (h == keccak256("raise")) return Tok.KwRaise;
        if (h == keccak256("rescue")) return Tok.KwRescue;
        if (h == keccak256("export")) return Tok.KwExport;
        if (h == keccak256("use")) return Tok.KwUse;
        if (h == keccak256("self")) return Tok.KwSelf;
        if (h == keccak256("enum")) return Tok.KwEnum;
        if (h == keccak256("as")) return Tok.KwAs;
        if (h == keccak256("not")) return Tok.KwNot;
        if (h == keccak256("and")) return Tok.KwAnd;
        if (h == keccak256("or")) return Tok.KwOr;
        if (h == keccak256("true")) return Tok.KwTrue;
        if (h == keccak256("false")) return Tok.KwFalse;
        if (h == keccak256("none")) return Tok.KwNone;
        if (h == keccak256("errors")) return Tok.KwErrors;
        if (h == keccak256("extern")) return Tok.KwExtern;
        if (h == keccak256("void")) return Tok.KwVoid;
        return Tok.Ident;
    }

    // ---- operators ------------------------------------------------------------

    function twoByte(Cursor memory c) internal pure returns (Tok) {
        uint8 a = peek(c);
        uint8 b = peek2(c);
        if (a == 45 && b == 62) return Tok.Arrow;      // ->
        if (a == 61 && b == 62) return Tok.MatchArrow;  // =>
        if (a == 46 && b == 46) return Tok.Range;      // ..
        if (a == 33 && b == 33) return Tok.BangBang;   // !!
        if (a == 63 && b == 58) return Tok.Elvis;      // ?:
        if (a == 38 && b == 38) return Tok.AndAnd;     // &&
        if (a == 124 && b == 124) return Tok.OrOr;     // ||
        if (a == 60 && b == 60) return Tok.Shl;        // <<
        if (a == 62 && b == 62) return Tok.Shr;        // >>
        if (a == 61 && b == 61) return Tok.EqEq;       // ==
        if (a == 33 && b == 61) return Tok.Ne;         // !=
        if (a == 60 && b == 61) return Tok.Le;         // <=
        if (a == 62 && b == 61) return Tok.Ge;         // >=
        if (a == 43 && b == 61) return Tok.PlusEq;     // +=
        if (a == 45 && b == 61) return Tok.MinusEq;    // -=
        if (a == 42 && b == 61) return Tok.StarEq;     // *=
        if (a == 47 && b == 61) return Tok.SlashEq;    // /=
        if (a == 37 && b == 61) return Tok.PercentEq;  // %=
        if (a == 38 && b == 61) return Tok.AmpEq;      // &=
        if (a == 124 && b == 61) return Tok.PipeEq;    // |=
        if (a == 94 && b == 61) return Tok.CaretEq;    // ^=
        return Tok.Invalid;
    }

    function oneByte(uint8 a) internal pure returns (Tok) {
        if (a == 40) return Tok.LParen;
        if (a == 41) return Tok.RParen;
        if (a == 123) return Tok.LBrace;
        if (a == 125) return Tok.RBrace;
        if (a == 91) return Tok.LBracket;
        if (a == 93) return Tok.RBracket;
        if (a == 44) return Tok.Comma;
        if (a == 58) return Tok.Colon;
        if (a == 59) return Tok.Semi;
        if (a == 46) return Tok.Dot;
        if (a == 63) return Tok.Question;
        if (a == 33) return Tok.Bang;
        if (a == 126) return Tok.Tilde;
        if (a == 43) return Tok.Plus;
        if (a == 45) return Tok.Minus;
        if (a == 42) return Tok.Star;
        if (a == 47) return Tok.Slash;
        if (a == 37) return Tok.Percent;
        if (a == 38) return Tok.Amp;
        if (a == 124) return Tok.Pipe;
        if (a == 94) return Tok.Caret;
        if (a == 61) return Tok.Eq;
        if (a == 60) return Tok.Lt;
        if (a == 62) return Tok.Gt;
        if (a == 36) return Tok.Dollar;
        return Tok.Invalid;
    }

    /// A number is a float only with a fraction or a genuine exponent:
    /// decimal `e`/`E`, or hex `p`/`P`. Hex digits such as `e` in `0x1e`
    /// must not turn an integer literal into a float.
    function numberKind(string memory t) internal pure returns (Tok) {
        bytes memory b = bytes(t);
        if (b.length >= 2 && uint8(b[0]) == 48 && (uint8(b[1]) == 120 || uint8(b[1]) == 88)) {
            for (uint i = 2; i < b.length; i++) {
                uint8 x = uint8(b[i]);
                if (x == 46) return Tok.FloatLit;
                if (x == 112 || x == 80) return Tok.FloatLit;
            }
            return Tok.IntLit;
        }
        if (b.length >= 2 && uint8(b[0]) == 48 && (uint8(b[1]) == 98 || uint8(b[1]) == 66 || uint8(b[1]) == 111 || uint8(b[1]) == 79)) {
            return Tok.IntLit;
        }
        for (uint i = 0; i < b.length; i++) {
            uint8 x = uint8(b[i]);
            if (x == 46) return Tok.FloatLit;
            if ((x == 101 || x == 69) && i > 0) return Tok.FloatLit;
        }
        return Tok.IntLit;
    }

    // ---- entry point ----------------------------------------------------------

    function tokenize(bytes memory s) internal pure returns (Token[] memory tokens) {
        Cursor memory c = Cursor({src: s, i: 0, line: 1, col: 1});

        // One token consumes at least one byte, so this bound always holds.
        Token[] memory out = new Token[](s.length + 1);
        uint n = 0;

        while (c.i < s.length) {
            skipTrivia(c);
            if (c.i >= s.length) break;

            uint start = c.i;
            uint8 a = peek(c);
            uint8 b = peek2(c);

            if (isAlpha(a)) {
                while (c.i < s.length && isAlnum(peek(c))) advance(c);
                n = push(out, n, classify(sliceText(s, start, c.i)), c, start);
                continue;
            }

            if (isDigit(a) || (a == 46 && isDigit(b))) {
                scanNumber(c);
                string memory t = sliceText(s, start, c.i);
                n = push(out, n, numberKind(t), c, start);
                continue;
            }

            if (a == 34) { // string
                bool closed = scanQuoted(c, 34);
                n = push(out, n, closed ? Tok.StrLit : Tok.Invalid, c, start);
                continue;
            }

            if (a == 39) { // char
                bool closed = scanQuoted(c, 39);
                n = push(out, n, closed ? Tok.CharLit : Tok.Invalid, c, start);
                continue;
            }

            Tok pair = (a == 60 && b == 60 && peek3(c) == 61) ? Tok.ShlEq :
                (a == 62 && b == 62 && peek3(c) == 61) ? Tok.ShrEq : Tok.Invalid;
            if (pair == Tok.ShlEq || pair == Tok.ShrEq) {
                advance(c);
                advance(c);
                advance(c);
                n = push(out, n, pair, c, start);
                continue;
            }
            pair = twoByte(c);
            if (pair != Tok.Invalid) {
                advance(c);
                advance(c);
                n = push(out, n, pair, c, start);
                continue;
            }

            Tok single = oneByte(a);
            advance(c);
            n = push(out, n, single, c, start);
        }

        Token[] memory result = new Token[](n + 1);
        for (uint i = 0; i < n; i++) result[i] = out[i];
        result[n] = Token({kind: Tok.End, text: "", line: uint32(c.line), col: uint32(c.col)});
        return result;
    }
}
