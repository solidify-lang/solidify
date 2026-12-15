// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./Ast.sol";

/// Hygienic quote/unquote macro expansion.
library SolidifyMacro {
    struct State {
        bytes32[] names;
        uint32[] decls;
        uint32 n;
        uint32 gensym;
        uint32 depth;
        uint32 steps;
        string[] errors;
        uint32 nerr;
        bool overflow;
    }

    struct Bind {
        bytes32 name;
        uint32 node;
    }

    struct Env {
        bytes32[] keys;
        string[] vals;
        uint32 n;
    }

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

    function fail(State memory s, string memory note) internal pure {
        if (s.nerr < s.errors.length) s.errors[s.nerr++] = note;
        else s.overflow = true;
    }

    // ---- entry ---------------------------------------------------------------

    function expand(Arena memory a, uint32 root)
        internal pure returns (string[] memory out)
    {
        State memory s;
        s.names = new bytes32[](a.count + 8);
        s.decls = new uint32[](a.count + 8);
        s.errors = new string[](48);

        Node memory r = a.slots[root];
        for (uint i = 0; i < r.kids.length; i++) collect(a, r.kids[i], s);
        for (uint i = 0; i < r.kids.length; i++) expandTop(a, r.kids[i], s);

        if (s.overflow) {
            if (s.nerr == 0) {
                s.errors[0] = "macro: error limit exceeded";
                s.nerr = 1;
            } else {
                s.errors[s.errors.length - 1] = "macro: error list truncated";
            }
        }
        out = new string[](s.nerr);
        for (uint i = 0; i < s.nerr; i++) out[i] = s.errors[i];
    }

    function collect(Arena memory a, uint32 id, State memory s) internal pure {
        Node memory d = a.slots[id];
        if (d.kind != NodeKind.MacroDecl) return;
        if (s.n >= s.names.length) {
            fail(s, "macro: too many declarations");
            return;
        }
        s.names[s.n] = keccak256(bytes(d.text));
        s.decls[s.n] = id;
        s.n++;
    }

    function expandTop(Arena memory a, uint32 id, State memory s) internal pure {
        Node memory d = a.slots[id];
        if (d.kind == NodeKind.FuncDecl) {
            if (d.b != AstLib.NIL) d.b = expandStmt(a, d.b, s);
            a.slots[id] = d;
            return;
        }
        if (d.kind != NodeKind.ClassDecl && d.kind != NodeKind.ImplDecl) return;
        for (uint i = 0; i < d.kids.length; i++) {
            uint32 fid = d.kids[i];
            Node memory f = a.slots[fid];
            if (f.kind != NodeKind.FuncDecl || f.b == AstLib.NIL) continue;
            f.b = expandStmt(a, f.b, s);
            a.slots[fid] = f;
        }
    }

    function findMacro(State memory s, string memory name)
        internal pure returns (uint32 idx, bool found)
    {
        bytes32 h = keccak256(bytes(name));
        for (uint i = 0; i < s.n; i++) {
            if (s.names[i] == h) return (uint32(i), true);
        }
        return (0, false);
    }

    // ---- statements ----------------------------------------------------------

    function isBlock(Arena memory a, uint32 id) internal pure returns (bool) {
        return id != AstLib.NIL && id < a.count &&
            a.slots[id].kind == NodeKind.Block;
    }

    function expandBlock(Arena memory a, uint32 id, State memory s)
        internal pure returns (uint32)
    {
        Node memory b = a.slots[id];
        for (uint i = 0; i < b.kids.length; i++) {
            uint32 kid = b.kids[i];
            Node memory kn = a.slots[kid];
            if (kn.kind == NodeKind.ExprStmt) {
                uint32 e = expandStmtExpr(a, kn.a, s);
                if (isBlock(a, e)) {
                    b.kids[i] = e;
                } else {
                    kn.a = e;
                    a.slots[kid] = kn;
                }
            } else {
                b.kids[i] = expandStmt(a, kid, s);
            }
        }
        a.slots[id] = b;
        return id;
    }

    function expandStmt(Arena memory a, uint32 id, State memory s)
        internal pure returns (uint32)
    {
        if (id == AstLib.NIL || id >= a.count) return id;
        Node memory n = a.slots[id];
        NodeKind k = n.kind;

        if (k == NodeKind.Block) return expandBlock(a, id, s);
        if (k == NodeKind.ExprStmt) {
            uint32 e = expandStmtExpr(a, n.a, s);
            if (isBlock(a, e)) return e;
            n.a = e;
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.LetStmt) {
            n.b = expandExpr(a, n.b, s);
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.AssignStmt) {
            n.a = expandExpr(a, n.a, s);
            n.b = expandExpr(a, n.b, s);
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.ReturnStmt ||
            k == NodeKind.AfterStmt || k == NodeKind.RaiseStmt) {
            if (n.a != AstLib.NIL) n.a = expandExpr(a, n.a, s);
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.IfStmt) {
            n.a = expandExpr(a, n.a, s);
            n.b = expandStmt(a, n.b, s);
            n.c = expandStmt(a, n.c, s);
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.WhileStmt) {
            // a: condition, b: continuation step, c: body.
            n.a = expandExpr(a, n.a, s);
            if (n.b != AstLib.NIL) n.b = expandStmt(a, n.b, s);
            n.c = expandStmt(a, n.c, s);
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.ForStmt) {
            n.a = expandExpr(a, n.a, s);
            n.b = expandStmt(a, n.b, s);
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.LoopStmt) {
            n.a = expandStmt(a, n.a, s);
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.BreakStmt || k == NodeKind.ContinueStmt) {
            if (n.a != AstLib.NIL) n.a = expandExpr(a, n.a, s);
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.MatchStmt) return expandMatch(a, id, s);
        return id;
    }

    function expandMatch(Arena memory a, uint32 id, State memory s)
        internal pure returns (uint32)
    {
        Node memory n = a.slots[id];
        n.a = expandExpr(a, n.a, s);
        for (uint i = 0; i < n.kids.length; i++) {
            uint32 armId = n.kids[i];
            Node memory arm = a.slots[armId];
            arm.a = expandExpr(a, arm.a, s);
            // An arm body is a block or a bare expression.
            arm.b = expandStmtExpr(a, arm.b, s);
            a.slots[armId] = arm;
        }
        a.slots[id] = n;
        return id;
    }

    function expandStmtExpr(Arena memory a, uint32 id, State memory s)
        internal pure returns (uint32)
    {
        if (id == AstLib.NIL || id >= a.count) return id;
        Node memory n = a.slots[id];
        // A block argument linked into statement position is a statement
        // fragment; its body still needs macro expansion.
        if (n.kind == NodeKind.Block) return expandBlock(a, id, s);
        if (n.kind == NodeKind.Call) {
            Node memory callee = a.slots[n.a];
            if (callee.kind == NodeKind.Name) {
                (uint32 idx, bool found) = findMacro(s, callee.text);
                if (found) return expandMacroStmt(a, idx, id, s);
            }
        }
        return expandExpr(a, id, s);
    }

    function expandMacroStmt(Arena memory a, uint32 idx, uint32 callId, State memory s)
        internal pure returns (uint32)
    {
        if (s.depth >= 12) {
            fail(s, "macro: expansion depth limit reached");
            return callId;
        }
        s.steps++;
        if (s.steps > 200000) {
            fail(s, "macro: expansion step limit reached");
            return callId;
        }
        s.depth++;
        Node memory call = a.slots[callId];
        uint32 e = instantiate(a, s.decls[idx], call, s);
        if (e != AstLib.NIL) e = expandStmt(a, e, s);
        s.depth--;
        return e == AstLib.NIL ? callId : e;
    }

    // ---- expressions ---------------------------------------------------------

    function expandArgs(Arena memory a, uint32 holder, State memory s)
        internal pure returns (uint32)
    {
        if (holder == AstLib.NIL) return holder;
        Node memory h = a.slots[holder];
        for (uint i = 0; i < h.kids.length; i++) {
            // Arguments may be expressions or brace-delimited statement
            // fragments; both need expansion.
            h.kids[i] = expandStmtExpr(a, h.kids[i], s);
        }
        a.slots[holder] = h;
        return holder;
    }

    function expandCallExpr(Arena memory a, uint32 id, State memory s)
        internal pure returns (uint32)
    {
        Node memory n = a.slots[id];
        Node memory callee = a.slots[n.a];
        if (callee.kind == NodeKind.Name) {
            (uint32 idx, bool found) = findMacro(s, callee.text);
            if (found) {
                if (s.depth >= 12) {
                    fail(s, "macro: expansion depth limit reached");
                    return id;
                }
                s.steps++;
                if (s.steps > 200000) {
                    fail(s, "macro: expansion step limit reached");
                    return id;
                }
                s.depth++;
                uint32 e = instantiate(a, s.decls[idx], n, s);
                if (e != AstLib.NIL) {
                    if (isBlock(a, e)) {
                        fail(s, "macro: statement macro used in expression position");
                        e = id;
                    } else {
                        e = expandExpr(a, e, s);
                    }
                } else {
                    e = id;
                }
                s.depth--;
                return e;
            }
        }
        n.a = expandExpr(a, n.a, s);
        n.b = expandArgs(a, n.b, s);
        a.slots[id] = n;
        return id;
    }

    function expandExpr(Arena memory a, uint32 id, State memory s)
        internal pure returns (uint32)
    {
        if (id == AstLib.NIL || id >= a.count) return id;
        Node memory n = a.slots[id];
        NodeKind k = n.kind;

        if (k == NodeKind.Call) return expandCallExpr(a, id, s);
        if (k == NodeKind.Binary || k == NodeKind.Index) {
            n.a = expandExpr(a, n.a, s);
            n.b = expandExpr(a, n.b, s);
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.Unary || k == NodeKind.Member ||
            k == NodeKind.FieldInit || k == NodeKind.Lift ||
            k == NodeKind.Unwrap) {
            n.a = expandExpr(a, n.a, s);
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.Fallback) {
            n.a = expandExpr(a, n.a, s);
            n.b = expandExpr(a, n.b, s);
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.Rescue) {
            n.a = expandExpr(a, n.a, s);
            if (n.b != AstLib.NIL) n.b = expandStmtExpr(a, n.b, s);
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.StructLit || k == NodeKind.ArrayLit) {
            for (uint i = 0; i < n.kids.length; i++) {
                uint32 kid = n.kids[i];
                Node memory kn = a.slots[kid];
                if (kn.kind == NodeKind.FieldInit) {
                    kn.a = expandExpr(a, kn.a, s);
                    a.slots[kid] = kn;
                } else {
                    n.kids[i] = expandExpr(a, kid, s);
                }
            }
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.Quote || k == NodeKind.Unquote) {
            fail(s, "macro: quote/unquote is only valid inside a macro body");
            return id;
        }
        return id;
    }

    // ---- instantiation -------------------------------------------------------

    function makeBinds(Arena memory a, Node memory d, Node memory args)
        internal pure returns (Bind[] memory binds)
    {
        binds = new Bind[](d.kids.length);
        for (uint i = 0; i < d.kids.length; i++) {
            Node memory p = a.slots[d.kids[i]];
            binds[i] = Bind(keccak256(bytes(p.text)), args.kids[i]);
        }
    }

    function resolveHole(Arena memory a, Node memory u, Bind[] memory binds, State memory s)
        internal pure returns (uint32)
    {
        if (u.a == AstLib.NIL || u.a >= a.count) {
            fail(s, "macro: malformed unquote");
            return AstLib.NIL;
        }
        Node memory inner = a.slots[u.a];
        if (inner.kind != NodeKind.Name) {
            fail(s, "macro: unquote(...) must name a parameter");
            return AstLib.NIL;
        }
        bytes32 h = keccak256(bytes(inner.text));
        for (uint i = 0; i < binds.length; i++) {
            if (binds[i].name == h) return binds[i].node;
        }
        fail(s, string.concat("macro: no argument for unquote('", inner.text, "')"));
        return AstLib.NIL;
    }

    function instantiate(Arena memory a, uint32 declId, Node memory call, State memory s)
        internal pure returns (uint32)
    {
        Node memory d = a.slots[declId];
        Node memory args = a.slots[call.b];
        if (d.b == AstLib.NIL || args.kids.length != d.kids.length) {
            fail(s, string.concat("macro ", d.text, ": wrong number of arguments"));
            return AstLib.NIL;
        }
        Node memory q = a.slots[d.b];
        if (q.kind != NodeKind.Quote) {
            fail(s, string.concat("macro ", d.text, ": body is not a quote"));
            return AstLib.NIL;
        }

        Bind[] memory binds = makeBinds(a, d, args);
        uint32 start = a.count;
        uint32 clone = cloneTemplate(a, q.a, binds, s);
        if (clone == AstLib.NIL) return AstLib.NIL;

        Env memory env;
        env.keys = new bytes32[](a.count + 8);
        env.vals = new string[](a.count + 8);
        hygienize(a, clone, env, s);
        linkUnquotes(a, start, a.count);

        if (a.slots[clone].kind == NodeKind.Unquote) return a.slots[clone].a;
        return clone;
    }

    // ---- template cloning ----------------------------------------------------

    function blank(Arena memory a, Node memory n) internal pure returns (uint32) {
        Node memory c = AstLib.make(n.kind, n.text, n.line, n.col);
        c.number = n.number;
        return AstLib.add(a, c);
    }

    function cloneKids(
        Arena memory a, uint32[] memory kids, Bind[] memory binds, State memory s
    ) internal pure returns (uint32[] memory out) {
        out = new uint32[](kids.length);
        for (uint i = 0; i < kids.length; i++) {
            out[i] = cloneTemplate(a, kids[i], binds, s);
        }
    }

    function cloneTemplate(
        Arena memory a, uint32 id, Bind[] memory binds, State memory s
    ) internal pure returns (uint32) {
        if (id == AstLib.NIL || id >= a.count) return AstLib.NIL;
        Node memory n = a.slots[id];

        if (n.kind == NodeKind.Unquote) {
            uint32 arg = resolveHole(a, n, binds, s);
            uint32 hole = blank(a, n);
            a.slots[hole].a = arg;
            return hole;
        }

        uint32 out = blank(a, n);
        Node memory c = a.slots[out];
        NodeKind k = n.kind;

        if (k == NodeKind.Block || k == NodeKind.ArrayLit ||
            k == NodeKind.MatchStmt || k == NodeKind.StructLit) {
            c.a = n.a;
            c.kids = cloneKids(a, n.kids, binds, s);
        } else if (k == NodeKind.LetStmt) {
            c.a = n.a;
            c.b = cloneTemplate(a, n.b, binds, s);
            c.c = n.c;
        } else if (k == NodeKind.IfStmt || k == NodeKind.WhileStmt) {
            c.a = cloneTemplate(a, n.a, binds, s);
            c.b = cloneTemplate(a, n.b, binds, s);
            c.c = cloneTemplate(a, n.c, binds, s);
        } else if (k == NodeKind.ForStmt) {
            c.a = cloneTemplate(a, n.a, binds, s);
            c.b = cloneTemplate(a, n.b, binds, s);
            c.c = n.c;
        } else if (k == NodeKind.LoopStmt || k == NodeKind.ReturnStmt ||
                   k == NodeKind.ExprStmt || k == NodeKind.AfterStmt ||
                   k == NodeKind.RaiseStmt || k == NodeKind.BreakStmt ||
                   k == NodeKind.ContinueStmt || k == NodeKind.Member ||
                   k == NodeKind.Lift || k == NodeKind.Unwrap) {
            c.a = cloneTemplate(a, n.a, binds, s);
        } else if (k == NodeKind.AssignStmt || k == NodeKind.Binary ||
                   k == NodeKind.Unary || k == NodeKind.Call ||
                   k == NodeKind.Index || k == NodeKind.FieldInit ||
                   k == NodeKind.Fallback || k == NodeKind.Rescue ||
                   k == NodeKind.MatchArm) {
            c.a = cloneTemplate(a, n.a, binds, s);
            c.b = cloneTemplate(a, n.b, binds, s);
        } else if (k == NodeKind.Quote) {
            c.a = cloneTemplate(a, n.a, binds, s);
        } else {
            c.kids = cloneKids(a, n.kids, binds, s);
        }

        a.slots[out] = c;
        return out;
    }

    /// Replace every reference to an unquote placeholder with its argument.
    function linkUnquotes(Arena memory a, uint32 start, uint32 end) internal pure {
        for (uint id = start; id < end; id++) {
            Node memory n = a.slots[id];
            n.a = ref(a, n.a, start, end);
            n.b = ref(a, n.b, start, end);
            n.c = ref(a, n.c, start, end);
            for (uint i = 0; i < n.kids.length; i++) {
                n.kids[i] = ref(a, n.kids[i], start, end);
            }
            a.slots[id] = n;
        }
    }

    function ref(Arena memory a, uint32 v, uint32 start, uint32 end)
        internal pure returns (uint32)
    {
        if (v >= start && v < end && a.slots[v].kind == NodeKind.Unquote) {
            return a.slots[v].a;
        }
        return v;
    }

    // ---- hygiene -------------------------------------------------------------

    function fresh(State memory s, string memory base)
        internal pure returns (string memory)
    {
        s.gensym++;
        return string.concat("__sldm_", num(s.gensym), "_", base);
    }

    function envFind(Env memory e, string memory name)
        internal pure returns (string memory, bool)
    {
        bytes32 h = keccak256(bytes(name));
        for (uint i = e.n; i > 0; i--) {
            if (e.keys[i - 1] == h) return (e.vals[i - 1], true);
        }
        return ("", false);
    }

    function envPush(Env memory e, string memory oldName, string memory newName)
        internal pure
    {
        e.keys[e.n] = keccak256(bytes(oldName));
        e.vals[e.n] = newName;
        e.n++;
    }

    function hygBlock(Arena memory a, uint32 id, Env memory env, State memory s)
        internal pure
    {
        Node memory b = a.slots[id];
        uint32 mark = env.n;

        for (uint i = 0; i < b.kids.length; i++) {
            uint32 kid = b.kids[i];
            Node memory k = a.slots[kid];

            if (k.kind == NodeKind.LetStmt) {
                k.b = hygExpr(a, k.b, env, s);
                string memory renamed = fresh(s, k.text);
                envPush(env, k.text, renamed);
                k.text = renamed;
                a.slots[kid] = k;
            } else if (k.kind == NodeKind.ForStmt) {
                k.a = hygExpr(a, k.a, env, s);
                string memory renamed = fresh(s, k.text);
                envPush(env, k.text, renamed);
                k.text = renamed;
                k.b = hygStmt(a, k.b, env, s);
                a.slots[kid] = k;
                env.n--;
            } else {
                b.kids[i] = hygStmt(a, kid, env, s);
            }
        }

        a.slots[id] = b;
        env.n = mark;
    }

    function hygStmt(Arena memory a, uint32 id, Env memory env, State memory s)
        internal pure returns (uint32)
    {
        if (id == AstLib.NIL || id >= a.count) return id;
        Node memory n = a.slots[id];
        NodeKind k = n.kind;

        if (k == NodeKind.Block) {
            hygBlock(a, id, env, s);
            return id;
        }
        if (k == NodeKind.LetStmt) {
            n.b = hygExpr(a, n.b, env, s);
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.AssignStmt) {
            n.a = hygExpr(a, n.a, env, s);
            n.b = hygExpr(a, n.b, env, s);
        } else if (k == NodeKind.IfStmt) {
            n.a = hygExpr(a, n.a, env, s);
            n.b = hygStmt(a, n.b, env, s);
            n.c = hygStmt(a, n.c, env, s);
        } else if (k == NodeKind.WhileStmt) {
            // a: condition, b: continuation step, c: body.
            n.a = hygExpr(a, n.a, env, s);
            if (n.b != AstLib.NIL) n.b = hygStmt(a, n.b, env, s);
            n.c = hygStmt(a, n.c, env, s);
        } else if (k == NodeKind.ForStmt) {
            n.a = hygExpr(a, n.a, env, s);
            n.b = hygStmt(a, n.b, env, s);
        } else if (k == NodeKind.LoopStmt) {
            n.a = hygStmt(a, n.a, env, s);
        } else if (k == NodeKind.ReturnStmt || k == NodeKind.ExprStmt ||
                   k == NodeKind.AfterStmt || k == NodeKind.RaiseStmt ||
                   k == NodeKind.BreakStmt || k == NodeKind.ContinueStmt) {
            n.a = hygExpr(a, n.a, env, s);
        } else if (k == NodeKind.MatchStmt) {
            n.a = hygExpr(a, n.a, env, s);
            for (uint i = 0; i < n.kids.length; i++) {
                uint32 armId = n.kids[i];
                Node memory arm = a.slots[armId];
                arm.a = hygExpr(a, arm.a, env, s);
                uint32 mark = env.n;
                if (arm.a != AstLib.NIL) {
                    Node memory bind = a.slots[arm.a];
                    string memory renamed = fresh(s, bind.text);
                    envPush(env, bind.text, renamed);
                    bind.text = renamed;
                    a.slots[arm.a] = bind;
                }
                arm.b = a.slots[arm.b].kind == NodeKind.Block
                    ? hygStmt(a, arm.b, env, s)
                    : hygExpr(a, arm.b, env, s);
                env.n = mark;
                a.slots[armId] = arm;
            }
        }
        a.slots[id] = n;
        return id;
    }

    function hygExpr(Arena memory a, uint32 id, Env memory env, State memory s)
        internal pure returns (uint32)
    {
        if (id == AstLib.NIL || id >= a.count) return id;
        Node memory n = a.slots[id];
        NodeKind k = n.kind;

        if (k == NodeKind.Name) {
            (string memory renamed, bool found) = envFind(env, n.text);
            if (found) {
                n.text = renamed;
                a.slots[id] = n;
            }
            return id;
        }
        if (k == NodeKind.Unary || k == NodeKind.Member ||
            k == NodeKind.FieldInit || k == NodeKind.Lift ||
            k == NodeKind.Unwrap) {
            n.a = hygExpr(a, n.a, env, s);
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.Binary || k == NodeKind.Index ||
            k == NodeKind.Fallback) {
            n.a = hygExpr(a, n.a, env, s);
            n.b = hygExpr(a, n.b, env, s);
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.Call) {
            n.a = hygExpr(a, n.a, env, s);
            if (n.b != AstLib.NIL) {
                Node memory holder = a.slots[n.b];
                for (uint i = 0; i < holder.kids.length; i++) {
                    holder.kids[i] = hygExpr(a, holder.kids[i], env, s);
                }
                a.slots[n.b] = holder;
            }
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.Rescue) {
            n.a = hygExpr(a, n.a, env, s);
            uint32 mark = env.n;
            string memory renamed = fresh(s, n.text);
            envPush(env, n.text, renamed);
            n.text = renamed;
            n.b = a.slots[n.b].kind == NodeKind.Block
                ? hygStmt(a, n.b, env, s)
                : hygExpr(a, n.b, env, s);
            env.n = mark;
            a.slots[id] = n;
            return id;
        }
        if (k == NodeKind.StructLit || k == NodeKind.ArrayLit) {
            for (uint i = 0; i < n.kids.length; i++) {
                uint32 kid = n.kids[i];
                Node memory kn = a.slots[kid];
                if (kn.kind == NodeKind.FieldInit) {
                    kn.a = hygExpr(a, kn.a, env, s);
                    a.slots[kid] = kn;
                } else {
                    n.kids[i] = hygExpr(a, kid, env, s);
                }
            }
            a.slots[id] = n;
            return id;
        }
        // Quote and Unquote are compile-time markers; leave them untouched.
        return id;
    }

    function hygienize(Arena memory a, uint32 root, Env memory env, State memory s)
        internal pure
    {
        if (a.slots[root].kind == NodeKind.Block) {
            hygBlock(a, root, env, s);
        } else {
            hygStmt(a, root, env, s);
        }
    }
}
