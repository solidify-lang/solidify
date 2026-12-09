// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// Nodes live in a flat arena and refer to each other by index.
/// A recursive `Node[] kids` struct in memory is awkward in Solidity, and
/// indices also make cycles harmless and patching cheap.
enum NodeKind {
    None, Program,
    Use, Errors, TypeDecl, InterfaceDecl, ImplDecl, FuncDecl, StaticDecl,
    TypeParams, TypeParam, Param, Field, Tag, Signature,
    TypeName, TypeStruct, TypeEnum, TypeAlias, TypePtr, TypeSlice,
    TypeArray, TypeOpt, TypeErr, TypeAny, TypeGeneric, TypeTuple,
    Block, LetStmt, AssignStmt, ReturnStmt, IfStmt, WhileStmt, DoStmt, ForStmt,
    LoopStmt, BreakStmt, ContinueStmt, AfterStmt, RaiseStmt, ExprStmt,
    MatchStmt, MatchArm,
    Name, IntLit, FloatLit, StrLit, CharLit, BoolLit, NoneLit,
    Binary, Unary, Call, Member, Index, StructLit, ArrayLit, FieldInit,
    Rescue, Lift, Unwrap, Fallback, ClassDecl,
    MacroDecl, Quote, Unquote
}

struct Node {
    NodeKind kind;
    string text;        // name, literal spelling, or operator
    int256 number;      // decoded integer literal
    uint32 a;           // generic child slots
    uint32 b;
    uint32 c;
    uint32[] kids;      // ordered children
    uint32 line;
    uint32 col;
}

struct Arena {
    Node[] slots;
    uint32 count;
}

library AstLib {
    uint32 internal constant NIL = type(uint32).max;

    function init(uint32 cap) internal pure returns (Arena memory a) {
        a.slots = new Node[](cap);
        a.count = 0;
    }

    function make(NodeKind k, string memory text, uint32 line, uint32 col)
        internal pure returns (Node memory n)
    {
        n.kind = k;
        n.text = text;
        n.line = line;
        n.col = col;
        n.a = NIL;
        n.b = NIL;
        n.c = NIL;
        n.kids = new uint32[](0);
    }

    function add(Arena memory a, Node memory n) internal pure returns (uint32 id) {
        if (a.count >= a.slots.length) {
            // Macro expansion grows the tree after parsing; keep IDs stable
            // and double the backing store instead of failing the build.
            Node[] memory bigger = new Node[](a.slots.length * 2 + 16);
            for (uint i = 0; i < a.count; i++) bigger[i] = a.slots[i];
            a.slots = bigger;
        }
        id = a.count;
        a.slots[id] = n;
        a.count = id + 1;
    }

    function at(Arena memory a, uint32 id) internal pure returns (Node memory) {
        require(id != NIL && id < a.count, "bad AST reference");
        return a.slots[id];
    }

    /// Append to a node's kid list without reallocating the arena.
    function push(Arena memory a, uint32 id, uint32 kid) internal pure {
        Node memory n = at(a, id);
        uint32[] memory bigger = new uint32[](n.kids.length + 1);
        for (uint i = 0; i < n.kids.length; i++) bigger[i] = n.kids[i];
        bigger[n.kids.length] = kid;
        n.kids = bigger;
        a.slots[id] = n;
    }
}
