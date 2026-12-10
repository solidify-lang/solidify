// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// The complete token alphabet. Keywords sit at the end so `isKeyword` is one compare.
enum Tok {
    End, Invalid,
    Ident, IntLit, FloatLit, StrLit, CharLit,
    LParen, RParen, LBrace, RBrace, LBracket, RBracket,
    Comma, Colon, Semi, Dot, Question, Bang, Tilde,
    Plus, Minus, Star, Slash, Percent,
    Amp, Pipe, Caret, Shl, Shr,
    Eq, EqEq, Ne, Lt, Le, Gt, Ge,
    AndAnd, OrOr,
    PlusEq, MinusEq, StarEq, SlashEq, PercentEq,
    AmpEq, PipeEq, CaretEq, ShlEq, ShrEq,
    Arrow, MatchArrow, Range, BangBang, Elvis, Dollar,

    KwFunc, KwLet, KwMut, KwConst, KwStatic, KwType, KwInterface, KwImpl,
    KwFor, KwIn, KwAny, KwIf, KwElse, KwWhile, KwDo, KwLoop, KwMatch,
    KwOtherwise, KwBreak, KwContinue, KwReturn, KwAfter, KwAfterErr,
    KwRaise, KwRescue, KwExport, KwUse, KwSelf, KwEnum, KwAs,
    KwNot, KwAnd, KwOr, KwTrue, KwFalse, KwNone, KwErrors, KwExtern, KwVoid,
    KwClass, KwMacro, KwQuote, KwUnquote
}

struct Token {
    Tok kind;
    string text;   // raw spelling, including quotes for literals
    uint32 line;
    uint32 col;
}

library TokLib {
    function isKeyword(Tok k) internal pure returns (bool) {
        return uint(k) >= uint(Tok.KwFunc);
    }

    function isLiteral(Tok k) internal pure returns (bool) {
        return k == Tok.Ident || k == Tok.IntLit || k == Tok.FloatLit ||
               k == Tok.StrLit || k == Tok.CharLit;
    }
}
