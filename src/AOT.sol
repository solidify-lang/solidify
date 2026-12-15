// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./Token.sol";
import "./Lexer.sol";
import "./Ast.sol";
import "./Parser.sol";
import "./Macro.sol";
import "./Checker.sol";
import "./Asm.sol";
import "./Link.sol";

/// AOT: Solidify source to Mach-O bytes.
contract SolidifyAOT {
    string public constant VERSION = "0.2.1-aot-macho";

    struct Result {
        bytes macho;      // final Mach-O executable bytes
        uint32 nodes;
        uint32 codeBytes; // native x86-64 text size
        uint32 diagnostics;
        string[] errors;
    }

    function lexParse(bytes calldata source)
        internal pure returns (Arena memory, string[] memory)
    {
        Token[] memory toks = SolidifyLexer.tokenize(source);
        return SolidifyParser.parse(toks);
    }

    function rootOf(Arena memory ast) internal pure returns (uint32) {
        for (uint i = 0; i < ast.count; i++) {
            if (ast.slots[i].kind == NodeKind.Program) return uint32(i);
        }
        return AstLib.NIL;
    }

    /// Canonical construct slots shared with tests/self_parse.sld.
    function statSlot(NodeKind k) internal pure returns (uint) {
        if (k == NodeKind.Program) return 0;
        if (k == NodeKind.TypeDecl) return 1;
        if (k == NodeKind.FuncDecl) return 2;
        if (k == NodeKind.Param) return 3;
        if (k == NodeKind.Field) return 4;
        if (k == NodeKind.Block) return 5;
        if (k == NodeKind.LetStmt) return 6;
        if (k == NodeKind.ReturnStmt) return 7;
        if (k == NodeKind.IfStmt) return 8;
        if (k == NodeKind.WhileStmt) return 9;
        if (k == NodeKind.AssignStmt) return 10;
        if (k == NodeKind.ExprStmt) return 11;
        if (k == NodeKind.Name) return 12;
        if (k == NodeKind.IntLit) return 13;
        if (k == NodeKind.Binary) return 14;
        if (k == NodeKind.Unary) return 15;
        if (k == NodeKind.Call) return 16;
        if (k == NodeKind.Member) return 17;
        if (k == NodeKind.Index) return 18;
        if (k == NodeKind.ArrayLit) return 19;
        if (k == NodeKind.StructLit) return 20;
        if (k == NodeKind.FieldInit) return 21;
        if (k == NodeKind.BoolLit) return 22;
        if (k == NodeKind.NoneLit) return 23;
        if (k == NodeKind.ForStmt) return 24;
        if (k == NodeKind.LoopStmt) return 25;
        if (k == NodeKind.BreakStmt) return 26;
        if (k == NodeKind.ContinueStmt) return 27;
        if (k == NodeKind.ClassDecl) return 28;
        if (k == NodeKind.MacroDecl) return 29;
        if (k == NodeKind.Quote) return 30;
        if (k == NodeKind.Unquote) return 31;
        if (k == NodeKind.InterfaceDecl) return 32;
        if (k == NodeKind.Signature) return 33;
        if (k == NodeKind.ImplDecl) return 34;
        if (k == NodeKind.TypeEnum) return 35;
        if (k == NodeKind.Tag) return 36;
        if (k == NodeKind.Errors) return 37;
        if (k == NodeKind.MatchStmt) return 38;
        if (k == NodeKind.MatchArm) return 39;
        if (k == NodeKind.AfterStmt) return 40;
        if (k == NodeKind.RaiseStmt) return 41;
        if (k == NodeKind.Rescue) return 42;
        if (k == NodeKind.Lift) return 43;
        if (k == NodeKind.TypeErr) return 44;
        return type(uint).max;
    }

    /// Front-end snapshot for the native-parser diff test. The slot order is
    /// duplicated in tests/self_parse.sld; keep the two tables in sync.
    function stats(bytes calldata source) external view returns (uint32[] memory counts) {
        (Arena memory ast, string[] memory problems) = lexParse(source);
        problems;
        counts = new uint32[](45);
        for (uint i = 0; i < ast.count; i++) {
            uint slot = statSlot(ast.slots[i].kind);
            if (slot < counts.length) counts[slot]++;
        }
    }

    function build(bytes calldata source) public pure returns (Result memory) {
        (Arena memory ast, string[] memory problems) = lexParse(source);

        uint32 root = rootOf(ast);
        if (root == AstLib.NIL || problems.length > 0) {
            return Result({
                macho: new bytes(0),
                nodes: ast.count,
                codeBytes: 0,
                diagnostics: uint32(problems.length),
                errors: problems
            });
        }

        string[] memory macroProblems = SolidifyMacro.expand(ast, root);
        if (macroProblems.length > 0) {
            return Result({
                macho: new bytes(0),
                nodes: ast.count,
                codeBytes: 0,
                diagnostics: uint32(macroProblems.length),
                errors: macroProblems
            });
        }

        string[] memory checkProblems = SolidifyChecker.check(ast, root);
        if (checkProblems.length > 0) {
            return Result({
                macho: new bytes(0),
                nodes: ast.count,
                codeBytes: 0,
                diagnostics: uint32(checkProblems.length),
                errors: checkProblems
            });
        }

        Asm.AsmResult memory obj = Asm.assemble(ast, root);

        Link.Object memory lo;
        lo.code = obj.code;
        lo.fixups = obj.fixups;
        lo.strings = obj.strings;
        lo.varNames = obj.varNames;
        lo.entryOff = 0; // _start stub

        return Result({
            macho: Link.link(lo),
            nodes: ast.count,
            codeBytes: uint32(obj.code.length),
            diagnostics: uint32(problems.length),
            errors: problems
        });
    }

    function output(bytes calldata source, string memory path)
        external view returns (bytes memory)
    {
        Result memory r = build(source);
        path;
        return r.macho;
    }
}
