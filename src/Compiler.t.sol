// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./Token.sol";
import "./Compiler.sol";

contract CompilerTest {
    SolidifyCompiler internal c;

    constructor() {
        c = new SolidifyCompiler();
    }

    function testLexerSkipsComments() public view {
        Token[] memory t = c.lex(bytes("# note\nlet mut x = 1;"));
        require(t.length == 7, "token count");
        require(t[0].kind == Tok.KwLet, "let");
        require(t[1].kind == Tok.KwMut, "mut");
        require(t[2].kind == Tok.Ident, "identifier");
        require(t[4].kind == Tok.IntLit, "integer");
        require(t[6].kind == Tok.End, "end");
    }

    function testNestedBlockComment() public view {
        Token[] memory t = c.lex(bytes("/* a /* b */ c */ let x = 1;"));
        require(t.length == 6, "nested comment consumed");
        require(t[0].kind == Tok.KwLet, "first token after comment");
    }

    function testOperatorsAreLongestMatch() public view {
        Token[] memory t = c.lex(bytes("-> => .. !! ?: && || << >> +="));
        require(t[0].kind == Tok.Arrow, "->");
        require(t[1].kind == Tok.MatchArrow, "=>");
        require(t[2].kind == Tok.Range, "..");
        require(t[3].kind == Tok.BangBang, "!!");
        require(t[4].kind == Tok.Elvis, "?:");
        require(t[5].kind == Tok.AndAnd, "&&");
        require(t[6].kind == Tok.OrOr, "||");
        require(t[7].kind == Tok.Shl, "<<");
        require(t[8].kind == Tok.Shr, ">>");
        require(t[9].kind == Tok.PlusEq, "+=");
    }

    function testHelloCompiles() public {
        SolidifyCompiler.Result memory r = c.compile(bytes(
            'use "std/io";'
            'export func main() -> int {'
            '  io.puts("Hello, Solidify!");'
            '  return 0;'
            '}'
        ));
        require(r.diagnostics.length == 0, r.diagnostics.length > 0 ? r.diagnostics[0] : "");
        require(r.codeBytes > 0, "no bytecode");
        require(r.tokens > 10, "token count");
    }

    function testClassFreeOopParses() public {
        SolidifyCompiler.Result memory r = c.compile(bytes(
            'type Circle = { r: f64 };'
            'interface Shape { area(self) -> f64; }'
            'impl Shape for Circle {'
            '  func area(self: *const Circle) -> f64 { return self.r * self.r; }'
            '}'
            'func total[T: Shape](xs: []const T) -> f64 {'
            '  let mut acc = 0.0;'
            '  for x in xs { acc += x.area(); }'
            '  return acc;'
            '}'
        ));
        require(r.diagnostics.length == 0, r.diagnostics.length > 0 ? r.diagnostics[0] : "");
        require(r.nodes > 20, "AST looks too small");
    }

    function testErrorsAndEnumsParse() public {
        SolidifyCompiler.Result memory r = c.compile(bytes(
            'errors E = { Empty, Bad };'
            'type Token = enum { Eof, Number(value: i64) };'
            'func f(t: Token) -> E !! u8 {'
            '  if true { raise error.Empty; }'
            '  match t { Eof => 0, Number(n) => 1, otherwise => 2, }'
            '  let v = parse("1") rescue |e| { return 0; };'
            '  return v;'
            '}'
        ));
        require(r.diagnostics.length == 0, r.diagnostics.length > 0 ? r.diagnostics[0] : "");
    }

    function testBadSourceReportsInsteadOfReverting() public {
        SolidifyCompiler.Result memory r = c.compile(bytes(
            'export func f() -> int { let x = ; }'
        ));
        require(r.diagnostics.length > 0, "expected a diagnostic");
        require(r.codeBytes > 0, "still produced bytecode");
    }

    function testRunsCounter() public {
        uint before = c.runs();
        c.compile(bytes("func f() -> void {}"));
        require(c.runs() == before + 1, "run counter");
    }
}
