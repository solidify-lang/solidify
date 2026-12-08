// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./Token.sol";
import "./Lexer.sol";
import "./Ast.sol";
import "./Parser.sol";
import "./Codegen.sol";

/// Front door for the bootstrap compiler.
///
/// `compile` is the chatty version: it counts runs and emits an event.
/// `compileAot` is the fast path: `view`, no event, no state write, so a build
/// driver can call it with plain eth_call and pay nothing for gas.
contract SolidifyCompiler {
    string public constant VERSION = "0.2-aot";

    uint public runs;

    event Compiled(
        bytes32 indexed sourceHash,
        uint32 nodes,
        uint32 codeBytes,
        uint32 diagnostics
    );

    struct Result {
        uint32 tokens;
        uint32 nodes;
        uint32 codeBytes;
        string[] diagnostics;
        bytes code;
        string[] fnNames;
        uint32[] fnAddrs;
        uint32[] fnArgs;
        string[] fnParams;
        uint32[] fnStarts;
    }

    function lex(bytes calldata source) external pure returns (Token[] memory) {
        return SolidifyLexer.tokenize(source);
    }

    function check(bytes calldata source)
        external pure returns (uint32 nodes, string[] memory diagnostics)
    {
        Token[] memory toks = SolidifyLexer.tokenize(source);
        (Arena memory ast, string[] memory problems) = SolidifyParser.parse(toks);
        return (ast.count, problems);
    }

    function assemble(bytes memory source) internal pure returns (Result memory) {
        Token[] memory toks = SolidifyLexer.tokenize(source);
        (Arena memory ast, string[] memory problems) = SolidifyParser.parse(toks);
        (
            bytes memory code,
            string[] memory names,
            uint32[] memory addrs,
            uint32[] memory args,
            string[] memory params,
            uint32[] memory starts
        ) = SolidifyCodegen.compile(ast);

        return Result({
            tokens: uint32(toks.length),
            nodes: ast.count,
            codeBytes: uint32(code.length),
            diagnostics: problems,
            code: code,
            fnNames: names,
            fnAddrs: addrs,
            fnArgs: args,
            fnParams: params,
            fnStarts: starts
        });
    }

    function compileAot(bytes calldata source) external pure returns (Result memory) {
        return assemble(source);
    }

    function compile(bytes calldata source) external returns (Result memory) {
        runs++;
        bytes memory src = source;
        Result memory r = assemble(src);

        emit Compiled(
            keccak256(src),
            r.nodes,
            r.codeBytes,
            uint32(r.diagnostics.length)
        );
        return r;
    }
}
