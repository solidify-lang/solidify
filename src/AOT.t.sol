// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./AOT.sol";
import "./Token.sol";
import "./Lexer.sol";

contract AOTTest {
    SolidifyAOT internal aot;

    constructor() {
        aot = new SolidifyAOT();
    }

    function u32(bytes memory b, uint o) internal pure returns (uint32 v) {
        v = uint32(uint8(b[o]))
          | (uint32(uint8(b[o + 1])) << 8)
          | (uint32(uint8(b[o + 2])) << 16)
          | (uint32(uint8(b[o + 3])) << 24);
    }

    function u64(bytes memory b, uint o) internal pure returns (uint64 v) {
        v = uint64(u32(b, o)) | (uint64(u32(b, o + 4)) << 32);
    }

    function testHelloIsMachO() public view {
        SolidifyAOT.Result memory r = aot.build(
            bytes('export func main() -> void { let x = 1 + 2; }')
        );
        bytes memory m = r.macho;

        require(r.diagnostics == 0, "no diagnostics");
        require(r.codeBytes > 0, "emitted code");
        require(m.length >= 480, "file has content");

        require(u32(m, 0) == 0xfeedfacf, "MH_MAGIC_64");
        require(u32(m, 4) == 0x01000007, "CPU_TYPE_X86_64");
        require(u32(m, 8) == 3, "CPU_SUBTYPE_X86_64_ALL");
        require(u32(m, 12) == 2, "MH_EXECUTE");
        require(u32(m, 16) == 6, "six load commands");

        uint32 sizeofcmds = u32(m, 20);
        require(32 + sizeofcmds <= m.length, "commands fit");

        uint off = 32;
        uint32 textOff = 0;
        uint32 textSize = 0;
        uint32 entry = 0;
        bool sawMain = false;
        bool sawSeg = false;

        for (uint i = 0; i < 6; i++) {
            uint32 cmd = u32(m, off);
            uint32 cs = u32(m, off + 4);
            require(cs >= 8 && off + cs <= m.length, "command bounds");

            if (cmd == 0x19) { // LC_SEGMENT_64
                sawSeg = true;
                uint32 nsects = u32(m, off + 64);
                require(nsects == 2, "two sections");
                textOff = u32(m, off + 72 + 48);
                textSize = u32(m, off + 72 + 40);
            } else if (cmd == 0x28) { // LC_MAIN
                entry = u32(m, off + 8);
                sawMain = true;
            } else if (cmd == 0x0f) { // LC_LOAD_DYLINKER
                uint32 nameOff = u32(m, off + 8);
                require(nameOff == 12, "lc_str offset");
                require(m[off + nameOff] == "/", "dyld path");
            }
            off += cs;
        }

        require(sawSeg && sawMain, "segment and entry");
        require(off == 32 + sizeofcmds, "command stream length");
        require(textSize > 0 && textOff + textSize <= m.length, "text bounds");
        require(entry == textOff, "entry at _start");
        require(m[entry] == 0x31 && m[entry + 1] == 0xed, "xor ebp,ebp stub");
    }

    function testStatsHasCanonicalLayout() public view {
        uint32[] memory s = aot.stats(bytes(
            "export func main() -> int { let x = 1; return x; }"
        ));
        require(s.length == 45, "45 canonical slots");
        require(s[0] == 1, "program");
        require(s[2] == 1, "func");
        require(s[3] == 0, "no params");
        require(s[5] == 1, "body block");
        require(s[6] == 1, "let");
        require(s[7] == 1, "return");
        require(s[12] == 1, "one name");
        require(s[13] == 1, "one int literal");
    }

    function testStatsCoverNewGrammar() public view {
        uint32[] memory s = aot.stats(bytes(
            "type E = enum { A, B(n: int) };"
            "errors Net = { Timeout, Broken };"
            "interface I { go(self) -> int; }"
            "impl I for E { func go(self: *E) -> int { return 1; } }"
            "func pick(e: E) -> int {"
            "  match e { A => 0, B(n) => n, }"
            "  return 7;"
            "}"
            "func risky(x: int!! Net) -> int {"
            "  let r = probe(x) rescue |e| { return 0; };"
            "  return !r;"
            "}"
            "export func main() -> int {"
            "  after pick(1);"
            "  after_err pick(2);"
            "  raise 3;"
            "  return pick(none);"
            "}"
        ));
        require(s.length == 45, "45 canonical slots");
        require(s[32] == 1, "interface");
        require(s[33] == 1, "signature");
        require(s[34] == 1, "impl");
        require(s[35] == 1, "enum shape");
        require(s[36] == 2, "enum tags");
        require(s[37] == 1, "error set");
        require(s[38] == 1, "match");
        require(s[39] == 2, "match arms");
        require(s[40] == 2, "after forms");
        require(s[41] == 1, "raise");
        require(s[42] == 1, "rescue");
        require(s[43] == 1, "lift");
        require(s[44] == 1, "type error");
    }

    function testBadSourceStaysWellFormed() public view {
        SolidifyAOT.Result memory r = aot.build(bytes("func ???"));
        require(r.diagnostics > 0, "reports problems");
        require(r.macho.length == 0, "no executable on hard failure");
    }

    function testMacroExpandsBeforeCodegen() public view {
        SolidifyAOT.Result memory r = aot.build(bytes(
            "macro twice(x) => quote (unquote(x) * 2);"
            "export func main() -> int { return twice(21); }"
        ));
        require(r.diagnostics == 0, "macro expands cleanly");
        require(r.codeBytes > 0, "emitted code");
        require(r.macho.length > 0, "built executable");
    }

    function testMacroArityIsDiagnosed() public view {
        SolidifyAOT.Result memory r = aot.build(bytes(
            "macro one(x) => quote (unquote(x));"
            "export func main() -> int { return one(1, 2); }"
        ));
        require(r.diagnostics > 0, "arity error reported");
        require(r.macho.length == 0, "no executable on macro error");
    }

    function testUnknownUnquoteIsDiagnosed() public view {
        SolidifyAOT.Result memory r = aot.build(bytes(
            "macro broken(a) => quote (unquote(nope));"
            "export func main() -> int { return broken(1); }"
        ));
        require(r.diagnostics > 0, "unknown hole reported");
        require(r.macho.length == 0, "no executable on macro error");
    }

    function expectDiag(bytes memory src) internal view {
        SolidifyAOT.Result memory r = aot.build(src);
        require(r.diagnostics > 0, "checker reports problems");
        require(r.macho.length == 0, "no executable when checking fails");
    }

    function testCheckerCatchesUndefinedName() public view {
        expectDiag(bytes(
            "export func main() -> int { return missing; }"
        ));
    }

    function testCheckerCatchesUnknownCall() public view {
        expectDiag(bytes(
            "export func main() -> int { return nope(1); }"
        ));
    }

    function testCheckerCatchesWrongArity() public view {
        expectDiag(bytes(
            "func add(a: int, b: int) -> int { return a + b; }"
            "export func main() -> int { return add(1); }"
        ));
    }

    function testCheckerCatchesImmutableAssign() public view {
        expectDiag(bytes(
            "export func main() -> int { let x = 1; x = 2; return x; }"
        ));
    }

    function testCheckerCatchesBreakOutsideLoop() public view {
        expectDiag(bytes(
            "export func main() -> int { break; return 0; }"
        ));
    }

    function testCheckerCatchesTypeMismatch() public view {
        expectDiag(bytes(
            "export func main() -> int { let s: int = \"text\"; return s; }"
        ));
    }

    function testCheckerCatchesBadReturn() public view {
        expectDiag(bytes(
            "func f() -> int { return \"text\"; }"
            "export func main() -> int { return f(); }"
        ));
    }

    function wrap(string memory pre, string memory mid, string memory post, uint32 n, bytes1 open, bytes1 close)
        internal pure returns (bytes memory)
    {
        bytes memory b = new bytes(bytes(pre).length + n * 2 + bytes(mid).length + bytes(post).length);
        uint o = 0;
        for (uint i = 0; i < bytes(pre).length; i++) b[o++] = bytes(pre)[i];
        for (uint i = 0; i < n; i++) b[o++] = open;
        for (uint i = 0; i < bytes(mid).length; i++) b[o++] = bytes(mid)[i];
        for (uint i = 0; i < n; i++) b[o++] = close;
        for (uint i = 0; i < bytes(post).length; i++) b[o++] = bytes(post)[i];
        return b;
    }

    function testHugeLiteralDoesNotRevert() public view {
        SolidifyAOT.Result memory r = aot.build(bytes(
            "export func main() -> int { return 99999999999999999999999999999999999999; }"
        ));
        require(r.macho.length > 0, "huge literal saturates instead of reverting");
    }

    function testDeepNestingIsDiagnosed() public view {
        bytes memory src = wrap(
            "export func main() -> int { return ", "1", "; }", 600, bytes1("("), bytes1(")")
        );
        SolidifyAOT.Result memory r = aot.build(src);
        require(r.diagnostics > 0, "deep nesting reported");
        require(r.macho.length == 0, "no executable for hostile nesting");
    }

    function testMacroDepthIsDiagnosed() public view {
        string memory pre = "macro m(x) => quote (unquote(x));"
            "export func main() -> int { return ";
        bytes memory b = new bytes(bytes(pre).length + 304);
        uint o = 0;
        for (uint i = 0; i < bytes(pre).length; i++) b[o++] = bytes(pre)[i];
        for (uint i = 0; i < 100; i++) {
            b[o++] = bytes1("m");
            b[o++] = bytes1("(");
        }
        b[o++] = bytes1("1");
        for (uint i = 0; i < 100; i++) b[o++] = bytes1(")");
        b[o++] = bytes1(";");
        b[o++] = bytes1(" ");
        b[o++] = bytes1("}");
        SolidifyAOT.Result memory r = aot.build(b);
        require(r.diagnostics > 0, "macro depth reported");
        require(r.macho.length == 0, "no executable for runaway macros");
    }

    function testCheckerCatchesDivZero() public view {
        expectDiag(bytes(
            "export func main() -> int { return 1 / 0; }"
        ));
    }

    function testFloatProgramBuilds() public view {
        SolidifyAOT.Result memory r = aot.build(bytes(
            "export func main() -> int {"
            " let x = 1.5; if x + 2.25 == 3.75 { return 42; } return 0; }"
        ));
        require(r.diagnostics == 0, "float program passes");
        require(r.macho.length > 0, "built executable");
    }

    function testCheckerMethodArity() public view {
        SolidifyAOT.Result memory ok = aot.build(bytes(
            "type P = { x: int };"
            "impl P { func get(self: *P) -> int { return self.x; } }"
            "export func main() -> int { let p = P { x: 1 }; return p.get(); }"
        ));
        require(ok.diagnostics == 0, "method sugar passes");
        expectDiag(bytes(
            "type P = { x: int };"
            "impl P { func get(self: *P) -> int { return self.x; } }"
            "export func main() -> int { let p = P { x: 1 }; return p.get(1); }"
        ));
    }

    function testCheckerAcceptsGoodProgram() public view {
        SolidifyAOT.Result memory r = aot.build(bytes(
            "static base: int = 40;"
            "func add(a: int, b: int) -> int { return a + b; }"
            "export func main() -> int {"
            " let mut t = base;"
            " for i, v in [1, 2] { t += i + v; }"
            " do { t += 1; } while t < 44;"
            " return add(t, $peek8(\"x\"));"
            "}"
        ));
        require(r.diagnostics == 0, "good program passes");
        require(r.macho.length > 0, "built executable");
    }

    function testExponentLiteralStaysOneToken() public view {
        SolidifyAOT.Result memory r = aot.build(bytes(
            "export func main() -> int { let x = 1e2; return x; }"
        ));
        require(r.diagnostics == 0, "decimal exponent is valid");
        require(r.codeBytes > 0, "exponent emits code");
    }

    function testHexLiteralMinusIsNotExponent() public view {
        SolidifyAOT.Result memory r = aot.build(bytes(
            "export func main() -> int { let x = 0x1e-2; return x; }"
        ));
        require(r.diagnostics == 0, "0x1e-2 is hex 30 minus 2");
        require(r.codeBytes > 0, "hex subtraction emits code");
    }

    function testMacroErrorOverflowIsReported() public view {
        string memory macros = "";
        string memory calls = "";
        for (uint i = 0; i < 60; i++) {
            macros = string.concat(macros, "macro m", vmInt(i), "(x) => quote { unquote(y); };");
            calls = string.concat(calls, "m", vmInt(i), "(1);");
        }
        string memory src = string.concat(
            macros,
            "export func main() -> int { ", calls, " return 0; }"
        );
        SolidifyAOT.Result memory r = aot.build(bytes(src));
        require(r.diagnostics > 0, "overflowed macro errors must fail the build");
        require(r.macho.length == 0, "no executable on error");
        bool sawTruncation = false;
        for (uint i = 0; i < r.errors.length; i++) {
            if (contains(r.errors[i], "truncated")) sawTruncation = true;
        }
        require(sawTruncation, "truncation is surfaced");
    }

    function testHexLiteralWithEDigitIsInt() public pure {
        Token[] memory toks = SolidifyLexer.tokenize(bytes("0x1e"));
        require(toks[0].kind == Tok.IntLit, "0x1e must be an integer token");
        Token[] memory dexp = SolidifyLexer.tokenize(bytes("1e2"));
        require(dexp[0].kind == Tok.FloatLit, "1e2 must stay a float token");
        Token[] memory hexp = SolidifyLexer.tokenize(bytes("0x1ep+2"));
        require(hexp[0].kind == Tok.FloatLit, "0x1ep+2 must stay a float token");
    }

    function testUnknownFieldRejected() public view {
        SolidifyAOT.Result memory r = aot.build(bytes(
            "type P = { x: int };"
            "export func main() -> int { let p = P { x: 1 }; return p.zzz; }"
        ));
        require(r.diagnostics > 0, "unknown field must be diagnosed");
        require(r.macho.length == 0, "no executable for unknown field");
    }

    function testDuplicateFunctionRejected() public view {
        SolidifyAOT.Result memory r = aot.build(bytes(
            "func f() -> int { return 1; }"
            "func f() -> int { return 2; }"
            "export func main() -> int { return f(); }"
        ));
        require(r.diagnostics > 0, "duplicate definition must be diagnosed");
        require(r.macho.length == 0, "no executable for duplicate definition");
    }

    function testIndexScalarRejected() public view {
        SolidifyAOT.Result memory r = aot.build(bytes(
            "export func main() -> int { let x = 5; return x[0]; }"
        ));
        require(r.diagnostics > 0, "indexing a scalar must be diagnosed");
        require(r.macho.length == 0, "no executable for scalar index");
        SolidifyAOT.Result memory okRes = aot.build(bytes(
            "export func main() -> int { let xs = [10, 20]; return xs[1]; }"
        ));
        require(okRes.diagnostics == 0, "array indexing stays valid");
    }

    function vmInt(uint v) internal pure returns (string memory) {
        if (v == 0) return "0";
        uint x = v;
        uint digits = 0;
        while (x > 0) { x /= 10; digits++; }
        bytes memory b = new bytes(digits);
        x = v;
        while (x > 0) { digits--; b[digits] = bytes1(uint8(48 + x % 10)); x /= 10; }
        return string(b);
    }

    function contains(string memory hay, string memory needle) internal pure returns (bool) {
        bytes memory h = bytes(hay);
        bytes memory n = bytes(needle);
        if (n.length == 0 || n.length > h.length) return false;
        for (uint i = 0; i + n.length <= h.length; i++) {
            bool same = true;
            for (uint j = 0; j < n.length; j++) {
                if (h[i + j] != n[j]) { same = false; break; }
            }
            if (same) return true;
        }
        return false;
    }
}
