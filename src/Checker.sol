// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./Ast.sol";

/// Scope and type checker. Runs after macro expansion.
/// Categories: 0 none, 1 int, 2 bool, 3 bytes, 4 slice, 5 ptr, 6 void, 7 float.
library SolidifyChecker {
    struct Binding {
        bytes32 name;
        uint8 cat;
        string ty;
        bool mut;
    }

    struct Sig {
        bytes32 name;
        uint32 arity;
        uint8 retCat;
        string retTy;
        bool hasBody;
    }

    struct State {
        Arena arena;
        string[] diags;
        uint32 ndiag;
        Binding[] binds;
        uint32 nbind;
        uint32 base;
        Sig[] sigs;
        uint32 nsig;
        bytes32[] types;
        uint32 ntypes;
        bytes32[] tags;
        uint32 ntags;
        bytes32[] errVals;
        uint32 nerr;
        bytes32[] fOwner;
        bytes32[] fName;
        uint8[] fCat;
        string[] fTy;
        uint32 nfield;
        uint8 retCat;
        uint32 loops;
        bool overflow;
    }

    function check(Arena memory a, uint32 root) internal pure returns (string[] memory) {
        State memory s;
        s.arena = a;
        uint cap = a.count + 64;
        s.diags = new string[](cap);
        s.binds = new Binding[](cap);
        s.sigs = new Sig[](cap);
        s.types = new bytes32[](cap);
        s.tags = new bytes32[](cap);
        s.errVals = new bytes32[](cap);
        s.fOwner = new bytes32[](cap);
        s.fName = new bytes32[](cap);
        s.fCat = new uint8[](cap);
        s.fTy = new string[](cap);
        gather(s, root);
        s.base = s.nbind;
        uint32[] memory kids = a.slots[root].kids;
        for (uint i = 0; i < kids.length; i++) {
            if (a.slots[kids[i]].kind == NodeKind.StaticDecl) {
                uint32 b = a.slots[kids[i]].b;
                if (b != AstLib.NIL) walkExpr(s, b);
            }
        }
        for (uint i = 0; i < kids.length; i++) walkDecl(s, kids[i]);
        if (s.overflow) {
            if (s.ndiag >= s.diags.length) {
                s.diags[s.diags.length - 1] = "checker: internal table limit exceeded";
            } else if (s.ndiag == 0) {
                s.diags[0] = "checker: internal table limit exceeded";
                s.ndiag = 1;
            } else {
                s.diags[s.ndiag++] = "checker: internal table limit exceeded";
            }
        }
        string[] memory out = new string[](s.ndiag);
        for (uint i = 0; i < s.ndiag; i++) out[i] = s.diags[i];
        return out;
    }

    function walkDecl(State memory s, uint32 id) internal pure {
        NodeKind k = s.arena.slots[id].kind;
        if (k == NodeKind.FuncDecl) {
            checkFunc(s, id);
        } else if (k == NodeKind.ClassDecl || k == NodeKind.ImplDecl) {
            uint32[] memory kids = s.arena.slots[id].kids;
            for (uint i = 0; i < kids.length; i++) {
                if (s.arena.slots[kids[i]].kind == NodeKind.FuncDecl) checkFunc(s, kids[i]);
            }
        }
    }

    // ---- gather -------------------------------------------------------------

    function hash(string memory n) internal pure returns (bytes32) {
        return keccak256(bytes(n));
    }

    function addType(State memory s, string memory n) internal pure {
        if (s.ntypes >= s.types.length) { s.overflow = true; return; }
        if (findHash(s.types, s.ntypes, hash(n)) < 0) {
            s.types[s.ntypes++] = hash(n);
        }
    }

    function addTag(State memory s, string memory n) internal pure {
        if (s.ntags >= s.tags.length) { s.overflow = true; return; }
        if (findHash(s.tags, s.ntags, hash(n)) < 0) {
            s.tags[s.ntags++] = hash(n);
        }
    }

    function addField(State memory s, string memory owner, uint32 fnode) internal pure {
        if (s.nfield >= s.fOwner.length) { s.overflow = true; return; }
        (uint8 cat, string memory ty) = catOf(s, s.arena.slots[fnode].a);
        uint i = s.nfield++;
        s.fOwner[i] = hash(owner);
        s.fName[i] = hash(s.arena.slots[fnode].text);
        s.fCat[i] = cat;
        s.fTy[i] = ty;
    }

    function addSig(State memory s, string memory name, uint32 fn) internal pure {
        bool hasBody = s.arena.slots[fn].b != AstLib.NIL;
        int256 fi = findSig(s, hash(name));
        if (fi >= 0) {
            uint i = uint256(fi);
            if (s.sigs[i].hasBody && hasBody) {
                diag(s, fn, string.concat("duplicate definition '", name, "'"));
                return;
            }
            if (hasBody && !s.sigs[i].hasBody) {
                (uint8 rc2, string memory rt2) = catOf(s, s.arena.slots[fn].a);
                s.sigs[i].arity = uint32(s.arena.slots[fn].kids.length);
                s.sigs[i].retCat = rc2;
                s.sigs[i].retTy = rt2;
                s.sigs[i].hasBody = true;
            }
            return;
        }
        if (s.nsig >= s.sigs.length) { s.overflow = true; return; }
        (uint8 rc, string memory rt) = catOf(s, s.arena.slots[fn].a);
        uint i = s.nsig++;
        s.sigs[i] = Sig({
            name: hash(name),
            arity: uint32(s.arena.slots[fn].kids.length),
            retCat: rc,
            retTy: rt,
            hasBody: hasBody
        });
    }

    function gather(State memory s, uint32 root) internal pure {
        uint32[] memory kids = s.arena.slots[root].kids;
        for (uint i = 0; i < kids.length; i++) gatherDecl(s, kids[i]);
    }

    function gatherDecl(State memory s, uint32 id) internal pure {
        Node memory n = s.arena.slots[id];
        if (n.kind == NodeKind.TypeDecl) {
            addType(s, n.text);
            gatherShape(s, n.text, n.a);
        } else if (n.kind == NodeKind.ClassDecl) {
            addType(s, n.text);
            for (uint i = 0; i < n.kids.length; i++) {
                NodeKind k = s.arena.slots[n.kids[i]].kind;
                if (k == NodeKind.Field) addField(s, n.text, n.kids[i]);
                if (k == NodeKind.FuncDecl) {
                    addSig(s, string.concat(n.text, ".", s.arena.slots[n.kids[i]].text), n.kids[i]);
                }
            }
        } else if (n.kind == NodeKind.ImplDecl) {
            string memory owner = implOwner(s, id);
            for (uint i = 0; i < n.kids.length; i++) {
                addSig(s, string.concat(owner, ".", s.arena.slots[n.kids[i]].text), n.kids[i]);
            }
        } else if (n.kind == NodeKind.InterfaceDecl) {
            addType(s, n.text);
        } else if (n.kind == NodeKind.Errors) {
            addType(s, n.text);
            for (uint i = 0; i < n.kids.length; i++) {
                if (s.nerr < s.errVals.length) {
                    s.errVals[s.nerr++] = hash(s.arena.slots[n.kids[i]].text);
                } else {
                    s.overflow = true;
                }
            }
        } else if (n.kind == NodeKind.FuncDecl) {
            addSig(s, n.text, id);
        } else if (n.kind == NodeKind.MacroDecl) {
            addSig(s, n.text, id);
        } else if (n.kind == NodeKind.StaticDecl) {
            gatherStatic(s, id);
        }
    }

    function gatherShape(State memory s, string memory tname, uint32 shape) internal pure {
        if (shape == AstLib.NIL) return;
        Node memory sh = s.arena.slots[shape];
        if (sh.kind == NodeKind.TypeStruct) {
            for (uint i = 0; i < sh.kids.length; i++) addField(s, tname, sh.kids[i]);
        } else if (sh.kind == NodeKind.TypeEnum) {
            for (uint i = 0; i < sh.kids.length; i++) addTag(s, s.arena.slots[sh.kids[i]].text);
        }
    }

    function gatherStatic(State memory s, uint32 id) internal pure {
        Node memory n = s.arena.slots[id];
        (uint8 cat, string memory ty) = catOf(s, n.a);
        if (cat == 0 && n.b != AstLib.NIL) cat = literalCat(s.arena.slots[n.b].kind);
        bind(s, n.text, cat, ty, true);
    }

    function implOwner(State memory s, uint32 id) internal pure returns (string memory) {
        uint32 a = s.arena.slots[id].a;
        if (a != AstLib.NIL && s.arena.slots[a].kind == NodeKind.TypeName) {
            return s.arena.slots[a].text;
        }
        return s.arena.slots[id].text;
    }

    // ---- type nodes -----------------------------------------------------------

    function literalCat(NodeKind k) internal pure returns (uint8) {
        if (k == NodeKind.IntLit || k == NodeKind.CharLit) return 1;
        if (k == NodeKind.BoolLit) return 2;
        if (k == NodeKind.StrLit) return 3;
        if (k == NodeKind.FloatLit) return 7;
        return 0;
    }

    function nameCat(string memory n) internal pure returns (uint8) {
        bytes32 h = hash(n);
        if (h == hash("bool")) return 2;
        if (h == hash("str")) return 3;
        if (h == hash("void")) return 6;
        if (h == hash("f32") || h == hash("f64")) return 7;
        bytes32[16] memory ints = [
            hash("int"), hash("uint"), hash("u8"), hash("u16"), hash("u32"),
            hash("u64"), hash("u128"), hash("usize"), hash("i8"), hash("i16"),
            hash("i32"), hash("i64"), hash("i128"), hash("isize"), hash("byte"),
            hash("char")
        ];
        for (uint i = 0; i < 16; i++) {
            if (h == ints[i]) return 1;
        }
        return 0;
    }

    function catOf(State memory s, uint32 id) internal pure returns (uint8, string memory) {
        if (id == AstLib.NIL || id >= s.arena.count) return (0, "");
        Node memory n = s.arena.slots[id];
        if (n.kind == NodeKind.TypeName) return (nameCat(n.text), n.text);
        if (n.kind == NodeKind.Name) return (nameCat(n.text), n.text);
        if (n.kind == NodeKind.TypePtr) return (5, tyOf(s, n.a));
        if (n.kind == NodeKind.TypeSlice) {
            (uint8 c, string memory t) = catOf(s, n.a);
            if (c == 1 && eqStr(t, "byte")) return (3, "");
            return (4, "");
        }
        if (n.kind == NodeKind.TypeOpt || n.kind == NodeKind.TypeErr) return catOf(s, n.a);
        if (n.kind == NodeKind.TypeGeneric) return (0, n.text);
        if (n.kind == NodeKind.TypeAny) return (0, n.text);
        if (n.kind == NodeKind.TypeArray || n.kind == NodeKind.TypeTuple) return (4, "");
        return (0, "");
    }

    function tyOf(State memory s, uint32 id) internal pure returns (string memory) {
        (, string memory t) = catOf(s, id);
        return t;
    }

    function eqStr(string memory a, string memory b) internal pure returns (bool) {
        return keccak256(bytes(a)) == keccak256(bytes(b));
    }

    // ---- tables ---------------------------------------------------------------

    function findHash(bytes32[] memory arr, uint32 n, bytes32 h) internal pure returns (int256) {
        for (uint i = 0; i < n; i++) {
            if (arr[i] == h) return int256(i);
        }
        return -1;
    }

    function bind(State memory s, string memory name, uint8 cat, string memory ty, bool mut) internal pure {
        if (s.nbind >= s.binds.length) { s.overflow = true; return; }
        s.binds[s.nbind++] = Binding({name: hash(name), cat: cat, ty: ty, mut: mut});
    }

    function lookup(State memory s, bytes32 h) internal pure returns (int256) {
        for (uint i = s.nbind; i > 0; i--) {
            if (s.binds[i - 1].name == h) return int256(i - 1);
        }
        return -1;
    }

    function findSig(State memory s, bytes32 h) internal pure returns (int256) {
        for (uint i = 0; i < s.nsig; i++) {
            if (s.sigs[i].name == h) return int256(i);
        }
        return -1;
    }

    function findField(State memory s, bytes32 own, bytes32 fn) internal pure returns (int256) {
        for (uint i = 0; i < s.nfield; i++) {
            if (s.fOwner[i] == own && s.fName[i] == fn) return int256(i);
        }
        return -1;
    }

    function hasFields(State memory s, bytes32 own) internal pure returns (bool) {
        for (uint i = 0; i < s.nfield; i++) {
            if (s.fOwner[i] == own) return true;
        }
        return false;
    }

    // ---- diagnostics ----------------------------------------------------------

    function num(uint v) internal pure returns (string memory) {
        if (v == 0) return "0";
        uint n = v;
        uint len = 0;
        while (n > 0) {
            len++;
            n /= 10;
        }
        bytes memory b = new bytes(len);
        while (v > 0) {
            b[--len] = bytes1(uint8(48 + v % 10));
            v /= 10;
        }
        return string(b);
    }

    function diag(State memory s, uint32 id, string memory msg) internal pure {
        if (s.ndiag >= s.diags.length) { s.overflow = true; return; }
        s.diags[s.ndiag++] = string.concat(
            "line ", num(s.arena.slots[id].line), ": ", msg
        );
    }

    function diagName(State memory s, uint32 id, string memory what, string memory name) internal pure {
        diag(s, id, string.concat(what, " '", name, "'"));
    }

    // Numbers and bools share a word; treat them as one family here.
    function fam(uint8 c) internal pure returns (uint8) {
        return (c == 2 || c == 7) ? 1 : c;
    }

    function mismatch(uint8 a, uint8 b) internal pure returns (bool) {
        if (a == 0 || b == 0) return false;
        if (a == 5 || b == 5) {
            uint8 o = a == 5 ? b : a;
            return o == 3 || o == 4 || o == 7;
        }
        return fam(a) != fam(b);
    }

    // ---- functions --------------------------------------------------------------

    function checkFunc(State memory s, uint32 id) internal pure {
        Node memory f = s.arena.slots[id];
        (uint8 rc, ) = catOf(s, f.a);
        s.retCat = rc;
        for (uint i = 0; i < f.kids.length; i++) {
            Node memory p = s.arena.slots[f.kids[i]];
            (uint8 pc, string memory pt) = catOf(s, p.a);
            bind(s, p.text, pc, pt, true);
        }
        if (f.b != AstLib.NIL) walkStmt(s, f.b);
        s.nbind = s.base;
        s.retCat = 0;
    }

    // ---- statements ---------------------------------------------------------------

    function walkBlock(State memory s, uint32 id) internal pure {
        uint32 mark = s.nbind;
        uint32[] memory kids = s.arena.slots[id].kids;
        for (uint i = 0; i < kids.length; i++) walkStmt(s, kids[i]);
        s.nbind = mark;
    }

    function walkStmt(State memory s, uint32 id) internal pure {
        if (id == AstLib.NIL || id >= s.arena.count) return;
        NodeKind k = s.arena.slots[id].kind;
        if (k == NodeKind.Block) walkBlock(s, id);
        else if (k == NodeKind.LetStmt) stmtLet(s, id);
        else if (k == NodeKind.AssignStmt) stmtAssign(s, id);
        else if (k == NodeKind.ReturnStmt) stmtReturn(s, id);
        else if (k == NodeKind.IfStmt) stmtIf(s, id);
        else if (k == NodeKind.WhileStmt) stmtWhile(s, id);
        else if (k == NodeKind.DoStmt) stmtDo(s, id);
        else if (k == NodeKind.ForStmt) stmtFor(s, id);
        else if (k == NodeKind.LoopStmt) stmtLoop(s, id);
        else if (k == NodeKind.BreakStmt || k == NodeKind.ContinueStmt) stmtJump(s, id);
        else if (k == NodeKind.MatchStmt) stmtMatch(s, id);
        else if (k == NodeKind.AfterStmt || k == NodeKind.RaiseStmt || k == NodeKind.ExprStmt) {
            walkExpr(s, s.arena.slots[id].a);
        } else {
            walkExpr(s, id);
        }
    }

    function stmtLet(State memory s, uint32 id) internal pure {
        Node memory n = s.arena.slots[id];
        (uint8 ic, string memory it) = walkExpr(s, n.b);
        (uint8 ac, string memory at) = catOf(s, n.a);
        if (mismatch(ac, ic)) diagName(s, id, "type mismatch for", n.text);
        uint8 cat = ac != 0 ? ac : ic;
        string memory ty = bytes(at).length > 0 ? at : it;
        bind(s, n.text, cat, ty, n.c != 0);
    }

    function stmtAssign(State memory s, uint32 id) internal pure {
        Node memory n = s.arena.slots[id];
        (uint8 rc, ) = walkExpr(s, n.b);
        if (n.a != AstLib.NIL && s.arena.slots[n.a].kind == NodeKind.Name) {
            string memory nm = s.arena.slots[n.a].text;
            int256 bi = lookup(s, hash(nm));
            if (bi < 0) {
                diagName(s, n.a, "assignment to undefined name", nm);
            } else if (!s.binds[uint256(bi)].mut) {
                diagName(s, n.a, "cannot assign to immutable", nm);
            } else if (eqStr(n.text, "=") && mismatch(s.binds[uint256(bi)].cat, rc)) {
                diagName(s, id, "type mismatch assigning to", nm);
            }
        } else {
            walkExpr(s, n.a);
        }
    }

    function stmtReturn(State memory s, uint32 id) internal pure {
        uint32 a = s.arena.slots[id].a;
        if (a == AstLib.NIL) {
            if (s.retCat != 0 && s.retCat != 6) diag(s, id, "missing return value");
            return;
        }
        (uint8 c, ) = walkExpr(s, a);
        if (s.retCat == 6) diag(s, id, "void function returns a value");
        else if (mismatch(s.retCat, c)) diag(s, id, "return type mismatch");
    }

    function stmtIf(State memory s, uint32 id) internal pure {
        Node memory n = s.arena.slots[id];
        walkExpr(s, n.a);
        walkStmt(s, n.b);
        if (n.c != AstLib.NIL) walkStmt(s, n.c);
    }

    function stmtWhile(State memory s, uint32 id) internal pure {
        Node memory n = s.arena.slots[id];
        walkExpr(s, n.a);
        if (n.b != AstLib.NIL) walkStmt(s, n.b);
        s.loops++;
        walkStmt(s, n.c);
        s.loops--;
    }

    function stmtDo(State memory s, uint32 id) internal pure {
        Node memory n = s.arena.slots[id];
        s.loops++;
        walkStmt(s, n.a);
        s.loops--;
        walkExpr(s, n.b);
    }

    function stmtFor(State memory s, uint32 id) internal pure {
        Node memory n = s.arena.slots[id];
        walkExpr(s, n.a);
        uint32 mark = s.nbind;
        bind(s, n.text, 0, "", true);
        if (n.c != AstLib.NIL) bind(s, s.arena.slots[n.c].text, 1, "", true);
        s.loops++;
        walkStmt(s, n.b);
        s.loops--;
        s.nbind = mark;
    }

    function stmtLoop(State memory s, uint32 id) internal pure {
        s.loops++;
        walkStmt(s, s.arena.slots[id].a);
        s.loops--;
    }

    function stmtJump(State memory s, uint32 id) internal pure {
        if (s.loops == 0) diag(s, id, "break/continue outside a loop");
        uint32 a = s.arena.slots[id].a;
        if (a != AstLib.NIL) walkExpr(s, a);
    }

    function stmtMatch(State memory s, uint32 id) internal pure {
        Node memory n = s.arena.slots[id];
        walkExpr(s, n.a);
        for (uint i = 0; i < n.kids.length; i++) stmtArm(s, n.kids[i]);
    }

    function stmtArm(State memory s, uint32 id) internal pure {
        Node memory arm = s.arena.slots[id];
        checkPattern(s, id);
        uint32 mark = s.nbind;
        if (arm.a != AstLib.NIL) bind(s, s.arena.slots[arm.a].text, 0, "", true);
        if (arm.b != AstLib.NIL) {
            if (s.arena.slots[arm.b].kind == NodeKind.Block) walkStmt(s, arm.b);
            else walkExpr(s, arm.b);
        }
        s.nbind = mark;
    }

    function checkPattern(State memory s, uint32 id) internal pure {
        string memory t = s.arena.slots[id].text;
        if (bytes(t).length == 0 || uint8(bytes(t)[0]) == 35) return;
        if (eqStr(t, "otherwise")) return;
        bytes32 h = hash(t);
        if (findHash(s.tags, s.ntags, h) >= 0) return;
        if (findHash(s.types, s.ntypes, h) >= 0) return;
        diagName(s, id, "unknown match tag", t);
    }

    // ---- expressions ----------------------------------------------------------------

    function walkBody(State memory s, uint32 id) internal pure {
        if (id == AstLib.NIL) return;
        if (s.arena.slots[id].kind == NodeKind.Block) walkStmt(s, id);
        else walkExpr(s, id);
    }

    function walkExpr(State memory s, uint32 id) internal pure returns (uint8, string memory) {
        if (id == AstLib.NIL || id >= s.arena.count) return (0, "");
        Node memory n = s.arena.slots[id];
        NodeKind k = n.kind;
        if (k == NodeKind.IntLit || k == NodeKind.CharLit) return (1, "");
        if (k == NodeKind.FloatLit) return (7, "");
        if (k == NodeKind.BoolLit) return (2, "");
        if (k == NodeKind.StrLit) return (3, "");
        if (k == NodeKind.NoneLit) return (0, "");
        if (k == NodeKind.Name) return resolveName(s, id);
        if (k == NodeKind.Binary) return walkBinary(s, id);
        if (k == NodeKind.Unary) return walkUnary(s, id);
        if (k == NodeKind.Lift || k == NodeKind.Unwrap) return walkExpr(s, n.a);
        if (k == NodeKind.Fallback) return walkFallback(s, id);
        if (k == NodeKind.Call) return walkCall(s, id);
        if (k == NodeKind.Member) return walkMember(s, id);
        if (k == NodeKind.Index) return walkIndex(s, id);
        if (k == NodeKind.StructLit) return walkStructLit(s, id);
        if (k == NodeKind.ArrayLit) return walkArrayLit(s, id);
        if (k == NodeKind.Rescue) return walkRescue(s, id);
        return (0, "");
    }

    function resolveName(State memory s, uint32 id) internal pure returns (uint8, string memory) {
        string memory nm = s.arena.slots[id].text;
        int256 bi = lookup(s, hash(nm));
        if (bi >= 0) return (s.binds[uint256(bi)].cat, s.binds[uint256(bi)].ty);
        if (findHash(s.types, s.ntypes, hash(nm)) >= 0) return (0, nm);
        if (findHash(s.tags, s.ntags, hash(nm)) >= 0) return (0, "");
        if (findSig(s, hash(nm)) >= 0) return (0, "");
        if (nameCat(nm) != 0) return (0, nm);
        if (eqStr(nm, "error")) return (0, "");
        if (bytes(nm).length > 6 && uint8(bytes(nm)[0]) == 101 &&
            uint8(bytes(nm)[1]) == 114 && uint8(bytes(nm)[2]) == 114 &&
            uint8(bytes(nm)[3]) == 111 && uint8(bytes(nm)[4]) == 114 &&
            uint8(bytes(nm)[5]) == 46) return (0, "");
        diagName(s, id, "undefined name", nm);
        return (0, "");
    }

    function walkBinary(State memory s, uint32 id) internal pure returns (uint8, string memory) {
        Node memory n = s.arena.slots[id];
        if (eqStr(n.text, "as")) {
            walkExpr(s, n.a);
            return catOf(s, n.b);
        }
        (uint8 lc, ) = walkExpr(s, n.a);
        (uint8 rc, ) = walkExpr(s, n.b);
        if ((eqStr(n.text, "/") || eqStr(n.text, "%")) &&
            s.arena.slots[n.b].kind == NodeKind.IntLit &&
            s.arena.slots[n.b].number == 0) {
            diag(s, id, "division by zero");
        }
        bool arith = eqStr(n.text, "+") || eqStr(n.text, "-") || eqStr(n.text, "*") ||
            eqStr(n.text, "/") || eqStr(n.text, "%");
        bool mul = eqStr(n.text, "*") || eqStr(n.text, "/") || eqStr(n.text, "%");
        if (mul && (lc == 3 || rc == 3)) diag(s, id, "string used in arithmetic");
        if (eqStr(n.text, "+") && lc == 3 && rc == 3) diag(s, id, "cannot add two strings");
        bool cmp = isCmp(n.text);
        if (cmp && mismatch(lc, rc)) diag(s, id, "mismatched comparison");
        if (cmp || eqStr(n.text, "and") || eqStr(n.text, "or")) return (2, "");
        if (eqStr(n.text, "..")) return (0, "");
        if (arith) return (lc != 0 ? lc : rc, "");
        return (lc, "");
    }

    function isCmp(string memory op) internal pure returns (bool) {
        return eqStr(op, "==") || eqStr(op, "!=") || eqStr(op, "<") ||
            eqStr(op, "<=") || eqStr(op, ">") || eqStr(op, ">=");
    }

    function walkUnary(State memory s, uint32 id) internal pure returns (uint8, string memory) {
        Node memory n = s.arena.slots[id];
        (uint8 c, string memory t) = walkExpr(s, n.a);
        if (eqStr(n.text, "not")) return (2, "");
        if (eqStr(n.text, "*")) return (0, "");
        if (eqStr(n.text, "&")) return (5, "");
        return (c, t);
    }

    function walkFallback(State memory s, uint32 id) internal pure returns (uint8, string memory) {
        Node memory n = s.arena.slots[id];
        (uint8 ac, string memory at) = walkExpr(s, n.a);
        (uint8 bc, string memory bt) = walkExpr(s, n.b);
        return ac != 0 ? (ac, at) : (bc, bt);
    }

    function walkArgs(State memory s, uint32 holder) internal pure returns (uint32) {
        if (holder == AstLib.NIL) return 0;
        uint32[] memory kids = s.arena.slots[holder].kids;
        for (uint i = 0; i < kids.length; i++) walkExpr(s, kids[i]);
        return uint32(kids.length);
    }

    function knownIntrinsic(string memory n) internal pure returns (bool) {
        bytes32 h = hash(n);
        bytes32[31] memory list = [
            hash("$alloc"), hash("$push"), hash("$len"), hash("$peek8"),
            hash("$poke8"), hash("$peek32"), hash("$poke32"), hash("$peek64"),
            hash("$poke64"), hash("$copy"), hash("$read"), hash("$write"),
            hash("$open"), hash("$close"), hash("$exit"), hash("$print"),
            hash("$println"), hash("$add_wrap"), hash("$sub_wrap"),
            hash("$mul_wrap"), hash("$bitcast"), hash("$intcast"),
            hash("$floatcast"), hash("$ptrcast"), hash("$socket"),
            hash("$bind"), hash("$listen"), hash("$accept"), hash("$fcntl"),
            hash("$gettimeofday"), hash("$select")
        ];
        for (uint i = 0; i < 31; i++) {
            if (h == list[i]) return true;
        }
        return false;
    }

    function intrinsicCat(string memory n) internal pure returns (uint8) {
        bytes32 h = hash(n);
        if (h == hash("$peek8") || h == hash("$peek32") || h == hash("$peek64")) return 1;
        if (h == hash("$len")) return 1;
        if (h == hash("$alloc")) return 5;
        return 0;
    }

    function walkCall(State memory s, uint32 id) internal pure returns (uint8, string memory) {
        Node memory n = s.arena.slots[id];
        uint32 callee = n.a;
        if (s.arena.slots[callee].kind == NodeKind.Name) {
            return walkNameCall(s, id, callee);
        }
        if (s.arena.slots[callee].kind == NodeKind.Member) {
            return walkMemberCall(s, id, callee);
        }
        walkExpr(s, callee);
        walkArgs(s, n.b);
        return (0, "");
    }

    function walkNameCall(State memory s, uint32 id, uint32 callee) internal pure returns (uint8, string memory) {
        string memory nm = s.arena.slots[callee].text;
        uint32 nargs = walkArgs(s, s.arena.slots[id].b);
        if (bytes(nm).length > 0 && uint8(bytes(nm)[0]) == 36) {
            if (!knownIntrinsic(nm)) diagName(s, callee, "unknown intrinsic", nm);
            return (intrinsicCat(nm), "");
        }
        int256 si = findSig(s, hash(nm));
        if (si >= 0) {
            if (s.sigs[uint256(si)].arity != nargs) {
                diagName(s, callee, "wrong number of arguments to", nm);
            }
            return (s.sigs[uint256(si)].retCat, s.sigs[uint256(si)].retTy);
        }
        if (findHash(s.tags, s.ntags, hash(nm)) >= 0) return (0, "");
        diagName(s, callee, "call to undefined function", nm);
        return (0, "");
    }

    function walkMemberCall(State memory s, uint32 id, uint32 callee) internal pure returns (uint8, string memory) {
        Node memory m = s.arena.slots[callee];
        (, string memory bt) = walkExpr(s, m.a);
        uint32 nargs = walkArgs(s, s.arena.slots[id].b);
        if (bytes(bt).length == 0) return (0, "");
        int256 si = findSig(s, hash(string.concat(bt, ".", m.text)));
        if (si < 0) return (0, "");
        uint32 want = s.sigs[uint256(si)].arity;
        if (!typeReceiver(s, m.a) && want > 0) want -= 1;
        if (want != nargs) {
            diagName(s, callee, "wrong number of arguments to", m.text);
        }
        return (s.sigs[uint256(si)].retCat, s.sigs[uint256(si)].retTy);
    }

    // TypeName.method(...) passes no receiver; instance calls pass self.
    function typeReceiver(State memory s, uint32 base) internal pure returns (bool) {
        if (s.arena.slots[base].kind != NodeKind.Name) return false;
        string memory nm = s.arena.slots[base].text;
        if (lookup(s, hash(nm)) >= 0) return false;
        return findHash(s.types, s.ntypes, hash(nm)) >= 0;
    }

    function walkMember(State memory s, uint32 id) internal pure returns (uint8, string memory) {
        Node memory n = s.arena.slots[id];
        if (s.arena.slots[n.a].kind == NodeKind.Name &&
            eqStr(s.arena.slots[n.a].text, "error")) {
            if (findHash(s.errVals, s.nerr, hash(n.text)) < 0) {
                diagName(s, id, "unknown error value", n.text);
            }
            return (0, "");
        }
        (, string memory bt) = walkExpr(s, n.a);
        if (eqStr(n.text, "len")) return (1, "");
        if (bytes(bt).length > 0) {
            int256 fi = findField(s, hash(bt), hash(n.text));
            if (fi >= 0) return (s.fCat[uint256(fi)], s.fTy[uint256(fi)]);
            if (hasFields(s, hash(bt))) {
                diagName(s, id, "unknown field", n.text);
            }
        }
        return (0, "");
    }

    function walkIndex(State memory s, uint32 id) internal pure returns (uint8, string memory) {
        Node memory n = s.arena.slots[id];
        (uint8 bc, ) = walkExpr(s, n.a);
        walkExpr(s, n.b);
        if (bc == 1 || bc == 2 || bc == 6 || bc == 7) {
            diag(s, id, "cannot index a scalar value");
        }
        if (bc == 3) return (1, "");
        return (0, "");
    }

    function walkStructLit(State memory s, uint32 id) internal pure returns (uint8, string memory) {
        Node memory n = s.arena.slots[id];
        bytes32 own = hash(n.text);
        if (findHash(s.types, s.ntypes, own) < 0) {
            diagName(s, id, "unknown type", n.text);
        }
        bool any = hasFields(s, own);
        for (uint i = 0; i < n.kids.length; i++) {
            Node memory f = s.arena.slots[n.kids[i]];
            if (any && findField(s, own, hash(f.text)) < 0) {
                diagName(s, n.kids[i], "unknown field", f.text);
            }
            walkExpr(s, f.a);
        }
        return (0, n.text);
    }

    function walkArrayLit(State memory s, uint32 id) internal pure returns (uint8, string memory) {
        uint32[] memory kids = s.arena.slots[id].kids;
        for (uint i = 0; i < kids.length; i++) walkExpr(s, kids[i]);
        return (4, "");
    }

    function walkRescue(State memory s, uint32 id) internal pure returns (uint8, string memory) {
        Node memory n = s.arena.slots[id];
        (uint8 ac, string memory at) = walkExpr(s, n.a);
        uint32 mark = s.nbind;
        bind(s, n.text, 0, "", true);
        walkBody(s, n.b);
        s.nbind = mark;
        return (ac, at);
    }
}
