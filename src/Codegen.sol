// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./Ast.sol";

/// The backend is deliberately tiny: a stack machine, not LLVM.
/// It exists so the front end has somewhere to land and so you can inspect
/// what the parser actually understood. Interface calls, allocators and
/// control flow beyond if/while are represented in the AST but not lowered yet.
enum Op {
    Nop, Pop, PushInt, PushStr, PushBool, PushNone,
    Load, Store, Add, Sub, Mul, Div, Mod, Neg, NotL, Deref,
    Eq, Ne, Lt, Le, Gt, Ge,
    Jump, JumpIfFalse, Call, Ret, Halt,
    LoadField, Index, NewRecord, VCall, Trap, Unresolved
}

struct Emitter {
    bytes code;
    uint32 len;
    uint32[] patchPos;
    string[] patchName;
    uint32 nPatch;
    string[] fnName;
    uint32[] fnAddr;
    uint32[] fnArgs;
    uint32[] fnStart;
    string[] fnParams;
    uint32 nParams;
    uint32 nFn;
}

library SolidifyCodegen {
    function init(uint32 fnSlots) internal pure returns (Emitter memory e) {
        e.code = new bytes(1 << 20);
        e.len = 0;
        e.patchPos = new uint32[](fnSlots * 8 + 128);
        e.patchName = new string[](fnSlots * 8 + 128);
        e.nPatch = 0;
        e.fnName = new string[](fnSlots * 4 + 32);
        e.fnAddr = new uint32[](fnSlots * 4 + 32);
        e.fnArgs = new uint32[](fnSlots * 4 + 32);
        e.fnStart = new uint32[](fnSlots * 4 + 32);
        e.fnParams = new string[](fnSlots * 16 + 256);
        e.nParams = 0;
        e.nFn = 0;
    }

    function raw(Emitter memory e, bytes1 b) internal pure {
        require(e.len < e.code.length, "code buffer full");
        e.code[e.len++] = b;
    }

    function op(Emitter memory e, Op o) internal pure {
        raw(e, bytes1(uint8(o)));
    }

    function u32(Emitter memory e, uint32 v) internal pure {
        raw(e, bytes1(uint8(v)));
        raw(e, bytes1(uint8(v >> 8)));
        raw(e, bytes1(uint8(v >> 16)));
        raw(e, bytes1(uint8(v >> 24)));
    }

    function str(Emitter memory e, string memory s) internal pure {
        bytes memory b = bytes(s);
        require(b.length <= type(uint32).max, "string too long");
        u32(e, uint32(b.length));
        for (uint i = 0; i < b.length; i++) raw(e, b[i]);
    }

    function write32(Emitter memory e, uint32 at, uint32 v) internal pure {
        require(at + 4 <= e.len, "bad patch site");
        e.code[at] = bytes1(uint8(v));
        e.code[at + 1] = bytes1(uint8(v >> 8));
        e.code[at + 2] = bytes1(uint8(v >> 16));
        e.code[at + 3] = bytes1(uint8(v >> 24));
    }

    function find(Emitter memory e, string memory name) internal pure returns (uint32) {
        for (uint i = 0; i < e.nFn; i++) {
            if (keccak256(bytes(e.fnName[i])) == keccak256(bytes(name))) return e.fnAddr[i];
        }
        return 0;
    }

    function nameEq(string memory a, string memory b) internal pure returns (bool) {
        return keccak256(bytes(a)) == keccak256(bytes(b));
    }

    // ---- expressions ----------------------------------------------------------

    function expr(Emitter memory e, Arena memory a, uint32 id) internal pure {
        Node memory n = a.slots[id];
        if (n.kind == NodeKind.IntLit) {
            op(e, Op.PushInt);
            u32(e, uint32(uint256(n.number)));
        } else if (n.kind == NodeKind.StrLit) {
            op(e, Op.PushStr);
            str(e, n.text);
        } else if (n.kind == NodeKind.BoolLit) {
            op(e, Op.PushBool);
            raw(e, bytes1(nameEq(n.text, "true") ? uint8(1) : uint8(0)));
        } else if (n.kind == NodeKind.NoneLit) {
            op(e, Op.PushNone);
        } else if (n.kind == NodeKind.Name) {
            op(e, Op.Load);
            str(e, n.text);
        } else if (n.kind == NodeKind.Unary) {
            expr(e, a, n.a);
            if (nameEq(n.text, "-")) op(e, Op.Neg);
            else if (nameEq(n.text, "not") || nameEq(n.text, "~")) op(e, Op.NotL);
            else if (nameEq(n.text, "*")) op(e, Op.Deref);
            else op(e, Op.Nop);
        } else if (n.kind == NodeKind.Lift || n.kind == NodeKind.Unwrap ||
                   n.kind == NodeKind.Fallback || n.kind == NodeKind.Rescue)
        {
            // Error/optional semantics live above this VM for now.
            expr(e, a, n.a);
            op(e, Op.Nop);
        } else if (n.kind == NodeKind.Binary) {
            expr(e, a, n.a);
            expr(e, a, n.b);
            if (nameEq(n.text, "+")) op(e, Op.Add);
            else if (nameEq(n.text, "-")) op(e, Op.Sub);
            else if (nameEq(n.text, "*")) op(e, Op.Mul);
            else if (nameEq(n.text, "/")) op(e, Op.Div);
            else if (nameEq(n.text, "%")) op(e, Op.Mod);
            else if (nameEq(n.text, "==")) op(e, Op.Eq);
            else if (nameEq(n.text, "!=")) op(e, Op.Ne);
            else if (nameEq(n.text, "<")) op(e, Op.Lt);
            else if (nameEq(n.text, "<=")) op(e, Op.Le);
            else if (nameEq(n.text, ">")) op(e, Op.Gt);
            else if (nameEq(n.text, ">=")) op(e, Op.Ge);
            else op(e, Op.Nop);
        } else if (n.kind == NodeKind.Call) {
            for (uint i = 0; i < a.slots[n.b].kids.length; i++) {
                expr(e, a, a.slots[n.b].kids[i]);
            }
            Node memory callee = a.slots[n.a];
            string memory fname = callee.kind == NodeKind.Name ? callee.text : "";
            uint32 target = find(e, fname);
            op(e, Op.Call);
            if (target != 0) {
                u32(e, target);
            } else {
                if (e.nPatch < e.patchPos.length) {
                    e.patchPos[e.nPatch] = e.len;
                    e.patchName[e.nPatch] = fname;
                    e.nPatch++;
                }
                u32(e, 0);
            }
        } else if (n.kind == NodeKind.Member) {
            expr(e, a, n.a);
            op(e, Op.LoadField);
            str(e, n.text);
        } else if (n.kind == NodeKind.Index) {
            expr(e, a, n.a);
            expr(e, a, n.b);
            op(e, Op.Index);
        } else if (n.kind == NodeKind.StructLit || n.kind == NodeKind.ArrayLit) {
            for (uint i = 0; i < n.kids.length; i++) {
                uint32 field = n.kids[i];
                expr(e, a, a.slots[field].kind == NodeKind.FieldInit ? a.slots[field].a : field);
            }
            op(e, Op.NewRecord);
            u32(e, uint32(n.kids.length));
        } else if (n.kind == NodeKind.FieldInit) {
            expr(e, a, n.a);
        } else {
            op(e, Op.Nop);
        }
    }

    // ---- statements -----------------------------------------------------------

    function stmt(Emitter memory e, Arena memory a, uint32 id) internal pure {
        Node memory n = a.slots[id];
        if (n.kind == NodeKind.Block) {
            for (uint i = 0; i < n.kids.length; i++) stmt(e, a, n.kids[i]);
        } else if (n.kind == NodeKind.LetStmt || n.kind == NodeKind.AssignStmt) {
            if (n.b != AstLib.NIL) expr(e, a, n.b);
            op(e, Op.Store);
            if (n.kind == NodeKind.LetStmt) {
                str(e, n.text);
            } else {
                Node memory lhs = a.slots[n.a];
                str(e, lhs.kind == NodeKind.Name ? lhs.text : "");
            }
        } else if (n.kind == NodeKind.ReturnStmt) {
            if (n.a == AstLib.NIL) op(e, Op.PushNone);
            else expr(e, a, n.a);
            op(e, Op.Ret);
        } else if (n.kind == NodeKind.ExprStmt) {
            expr(e, a, n.a);
            op(e, Op.Pop);
        } else if (n.kind == NodeKind.RaiseStmt) {
            expr(e, a, n.a);
            op(e, Op.Trap);
        } else if (n.kind == NodeKind.IfStmt) {
            expr(e, a, n.a);
            op(e, Op.JumpIfFalse);
            uint32 falseSlot = e.len;
            u32(e, 0);
            stmt(e, a, n.b);
            op(e, Op.Jump);
            uint32 endSlot = e.len;
            u32(e, 0);
            write32(e, falseSlot, e.len);
            if (n.c != AstLib.NIL) stmt(e, a, n.c);
            write32(e, endSlot, e.len);
        } else if (n.kind == NodeKind.WhileStmt) {
            uint32 start = e.len;
            expr(e, a, n.a);
            op(e, Op.JumpIfFalse);
            uint32 falseSlot = e.len;
            u32(e, 0);
            stmt(e, a, n.c);
            if (n.b != AstLib.NIL) {
                stmt(e, a, n.b);
                op(e, Op.Pop);
            }
            op(e, Op.Jump);
            u32(e, start);
            write32(e, falseSlot, e.len);
        } else if (n.kind == NodeKind.ForStmt || n.kind == NodeKind.LoopStmt) {
            // Not lowered yet; the body is emitted once so literals are still
            // visible when you inspect the bytecode.
            stmt(e, a, n.b != AstLib.NIL ? n.b : n.a);
        } else {
            op(e, Op.Nop);
        }
    }

    // ---- program --------------------------------------------------------------

    function compile(Arena memory a) internal pure returns (
        bytes memory code,
        string[] memory names,
        uint32[] memory addrs,
        uint32[] memory argCounts,
        string[] memory params,
        uint32[] memory starts
    ) {
        uint32 root = 0;
        while (root < a.count && a.slots[root].kind != NodeKind.Program) root++;
        Emitter memory e = init(uint32(a.slots[root].kids.length + 1));

        // Pass one: names and their future addresses.
        for (uint i = 0; i < a.slots[root].kids.length; i++) {
            uint32 id = a.slots[root].kids[i];
            Node memory n = a.slots[id];
            if (n.kind == NodeKind.FuncDecl && n.b != AstLib.NIL) {
                e.fnName[e.nFn] = n.text;
                e.fnAddr[e.nFn] = 0;
                e.fnArgs[e.nFn] = uint32(n.kids.length);
                e.fnStart[e.nFn] = e.nParams;
                for (uint p = 0; p < n.kids.length && e.nParams < e.fnParams.length; p++) {
                    e.fnParams[e.nParams++] = a.slots[n.kids[p]].text;
                }
                e.nFn++;
            }
        }

        // Pass two: bodies. Forward calls are patched afterwards.
        for (uint i = 0; i < a.slots[root].kids.length; i++) {
            uint32 id = a.slots[root].kids[i];
            Node memory n = a.slots[id];
            if (n.kind == NodeKind.FuncDecl && n.b != AstLib.NIL) {
                for (uint f = 0; f < e.nFn; f++) {
                    if (nameEq(e.fnName[f], n.text)) {
                        e.fnAddr[f] = e.len;
                        break;
                    }
                }
                stmt(e, a, n.b);
                op(e, Op.Ret);
            }
        }
        op(e, Op.Halt);

        for (uint p = 0; p < e.nPatch; p++) {
            uint32 target = find(e, e.patchName[p]);
            if (target == 0) {
                // An unresolved call must never fall through to address zero:
                // that would silently call main and recurse forever.
                e.code[e.patchPos[p] - 1] = bytes1(uint8(Op.Unresolved));
            }
            write32(e, e.patchPos[p], target);
        }

        code = new bytes(e.len);
        for (uint i = 0; i < e.len; i++) code[i] = e.code[i];

        names = new string[](e.nFn);
        addrs = new uint32[](e.nFn);
        argCounts = new uint32[](e.nFn);
        starts = new uint32[](e.nFn);
        for (uint i = 0; i < e.nFn; i++) {
            names[i] = e.fnName[i];
            addrs[i] = e.fnAddr[i];
            argCounts[i] = e.fnArgs[i];
            starts[i] = e.fnStart[i];
        }
        params = new string[](e.nParams);
        for (uint i = 0; i < e.nParams; i++) params[i] = e.fnParams[i];
    }
}
