// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./Ast.sol";

/// x86-64 assembler. Args pushed right-to-left; return in rax.
library Asm {
    struct Fixup {
        uint32 codeOff;   // offset of the rel32 field in emitted code
        uint32 target;    // kind 1: string index or 0x8000_0000|var index
                          // kind 2: low 32 bits of the callee name hash
        uint8 kind;       // 1 = RIP-relative data, 2 = call rel32
    }

    struct EmitState {
        bytes code;
        uint32 off;
        Fixup[] fixups;
        uint32 nfix;
        bytes[] strings;
        uint32 nstr;
        bytes32[] fnHashes;
        uint32[] fnOffs;
        uint32[] fnIds;
        uint32 nfn;
        bytes32[] varNames;
        uint32 nvar;
        // lexical scope stack (params and locals of the current function)
        bytes32[] localNames;
        int32[] localDisp;
        uint32[] localTypes;
        uint32 nlocal;
        uint32 localSlots;
        // compile-time struct table (names only; layout is one word per field)
        bytes32[] structNames;
        string[] structRawNames;
        uint32[] structStart;
        uint32[] structNFields;
        uint32[] structKind;      // 0 = record/class, 1 = enum
        uint32[] structEnum;
        uint32 nStruct;
        bytes32[] fieldNames;
        uint32[] fieldTypes;
        uint32 nField;
        // enum table: tags are contiguous per enum, in declaration order
        uint32[] enumStart;
        uint32[] enumNTags;
        uint32 nEnum;
        bytes32[] tagNames;
        uint32[] tagEnum;
        uint32[] tagIds;
        uint32[] tagFields;
        uint32 nTag;
        uint32 root;
        uint32 allocOff;
        // loop stack: jump sites are recorded while a body is emitted and
        // patched once the loop's exit and continue targets are known.
        uint32[] breakSites;
        uint32[] breakMarks;
        uint32 nBreak;
        uint32[] contSites;
        uint32[] contMarks;
        uint32 nCont;
        uint32 nLoop;
        uint32[] loopCleanupMarks;
        // cleanup and error state
        uint32[] cleanupNodes;
        uint32 nCleanup;
        uint32 errVar;
        uint32 suppress;
    }

    struct AsmResult {
        bytes code;
        Fixup[] fixups;
        uint32 nfix;
        bytes[] strings;
        uint32 stringCount;
        bytes32[] varNames;
        uint32 varCount;
        uint32[] fnIds;
        uint32[] fnOffs;
        uint32 nFn;
    }

    // ---- byte emission -------------------------------------------------------

    function emit32(bytes memory b, uint off, uint32 v) internal pure {
        b[off] = bytes1(uint8(v));
        b[off + 1] = bytes1(uint8(v >> 8));
        b[off + 2] = bytes1(uint8(v >> 16));
        b[off + 3] = bytes1(uint8(v >> 24));
    }

    function put1(EmitState memory s, uint8 v) internal pure {
        s.code[s.off++] = bytes1(v);
    }

    function recordFixup(EmitState memory s, uint32 codeOff, uint32 target, uint8 kind)
        internal pure
    {
        s.fixups[s.nfix] = Fixup(codeOff, target, kind);
        s.nfix++;
    }

    function nameHash(string memory s) internal pure returns (uint32) {
        return uint32(uint256(keccak256(bytes(s))));
    }

    function nameEq(string memory a, string memory b) internal pure returns (bool) {
        return keccak256(bytes(a)) == keccak256(bytes(b));
    }

    function hasPrefix(string memory s, string memory prefix) internal pure returns (bool) {
        bytes memory b = bytes(s);
        bytes memory p = bytes(prefix);
        if (b.length < p.length) return false;
        for (uint i = 0; i < p.length; i++) {
            if (b[i] != p[i]) return false;
        }
        return true;
    }

    // ---- scope handling ------------------------------------------------------

    function bind(EmitState memory s, string memory name, int32 disp, uint32 typeKey)
        internal pure
    {
        s.localNames[s.nlocal] = keccak256(bytes(name));
        s.localDisp[s.nlocal] = disp;
        s.localTypes[s.nlocal] = typeKey;
        s.nlocal++;
    }

    function lookupType(EmitState memory s, string memory name)
        internal pure returns (uint32 typeKey)
    {
        bytes32 h = keccak256(bytes(name));
        for (uint i = s.nlocal; i > 0; i--) {
            if (s.localNames[i - 1] == h) return s.localTypes[i - 1];
        }
        return 0;
    }

    function lookup(EmitState memory s, string memory name)
        internal pure returns (int32 disp, bool found)
    {
        bytes32 h = keccak256(bytes(name));
        for (uint i = s.nlocal; i > 0; i--) {
            if (s.localNames[i - 1] == h) return (s.localDisp[i - 1], true);
        }
        return (0, false);
    }

    function loadName(EmitState memory s, string memory name) internal pure {
        (int32 disp, bool found) = lookup(s, name);
        if (found) {
            put1(s, 0x48); put1(s, 0x8b); put1(s, 0x85); // mov rax, [rbp+disp32]
            emit32(s.code, s.off, uint32(disp));
            s.off += 4;
        } else {
            uint32 vi = varIndex(s, name);
            put1(s, 0x48); put1(s, 0x8b); put1(s, 0x05); // mov rax, [rip+disp]
            recordFixup(s, uint32(s.off), 0x80000000 | vi, 1);
            emit32(s.code, s.off, 0);
            s.off += 4;
        }
    }

    function storeName(EmitState memory s, string memory name) internal pure {
        (int32 disp, bool found) = lookup(s, name);
        if (found) {
            put1(s, 0x48); put1(s, 0x89); put1(s, 0x85); // mov [rbp+disp32], rax
            emit32(s.code, s.off, uint32(disp));
            s.off += 4;
        } else {
            uint32 vi = varIndex(s, name);
            put1(s, 0x48); put1(s, 0x89); put1(s, 0x05); // mov [rip+disp], rax
            recordFixup(s, uint32(s.off), 0x40000000 | vi, 1);
            emit32(s.code, s.off, 0);
            s.off += 4;
        }
    }

    function varIndex(EmitState memory s, string memory name) internal pure returns (uint32) {
        bytes32 h = keccak256(bytes(name));
        for (uint i = 0; i < s.nvar; i++) {
            if (s.varNames[i] == h) return uint32(i);
        }
        s.varNames[s.nvar] = h;
        return s.nvar++;
    }

    // ---- operator lowering ---------------------------------------------------

    /// cmp rax, rbx; set<cc> al; movzx rax, al
    function emitCmp(EmitState memory s, uint8 cc) internal pure {
        put1(s, 0x48); put1(s, 0x39); put1(s, 0xd8);
        put1(s, 0x0f); put1(s, cc); put1(s, 0xc0);
        put1(s, 0x48); put1(s, 0x0f); put1(s, 0xb6); put1(s, 0xc0);
    }

    /// `as` is an explicit, truncating cast. Float targets convert via SSE.
    /// rax = int64 in, double bits out. Integer ops only (no cvtsi2sd).
    function emitIntToFloat(EmitState memory s) internal pure {
        put1(s, 0x48); put1(s, 0x85); put1(s, 0xc0);             // test rax,rax
        put1(s, 0x0f); put1(s, 0x85);                            // jnz nz
        uint32 nzSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0xe9);                                           // jmp done
        uint32 doneSite0 = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        patchRel(s, nzSite, s.off);
        put1(s, 0x4d); put1(s, 0x89); put1(s, 0xc0);             // mov r8,rax (sign source)
        put1(s, 0x49); put1(s, 0xc1); put1(s, 0xe8); put1(s, 0x3f); // shr r8,63
        put1(s, 0x48); put1(s, 0x85); put1(s, 0xc0);             // test rax,rax
        put1(s, 0x0f); put1(s, 0x89);                            // jns pos
        uint32 posSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x48); put1(s, 0xf7); put1(s, 0xd8);             // neg rax
        patchRel(s, posSite, s.off);
        put1(s, 0x48); put1(s, 0x0f); put1(s, 0xbd); put1(s, 0xc8); // bsr rcx,rax
        put1(s, 0x49); put1(s, 0x89); put1(s, 0xca);             // mov r10,rcx (e2)
        put1(s, 0x48); put1(s, 0x89); put1(s, 0xce);             // mov rsi,rcx
        put1(s, 0x48); put1(s, 0x81); put1(s, 0xc6);
        emit32(s.code, s.off, 1023);
        s.off += 4;                                              // add rsi,1023
        put1(s, 0xb9); emit32(s.code, s.off, 52); s.off += 4;    // mov ecx,52
        put1(s, 0x48); put1(s, 0xd3); put1(s, 0xe6);             // shl rsi,cl
        put1(s, 0x48); put1(s, 0xc7); put1(s, 0xc1);
        emit32(s.code, s.off, 63);
        s.off += 4;                                              // mov rcx,63
        put1(s, 0x4c); put1(s, 0x29); put1(s, 0xd1);             // sub rcx,r10
        put1(s, 0x48); put1(s, 0xd3); put1(s, 0xe0);             // shl rax,cl
        put1(s, 0x49); put1(s, 0x89); put1(s, 0xc2);             // mov r10,rax
        put1(s, 0x48); put1(s, 0xc7); put1(s, 0xc1);
        emit32(s.code, s.off, 11);
        s.off += 4;                                              // mov rcx,11
        put1(s, 0x48); put1(s, 0xd3); put1(s, 0xe8);             // shr rax,cl
        put1(s, 0x4c); put1(s, 0x89); put1(s, 0xd1);             // mov rcx,r10
        put1(s, 0x48); put1(s, 0x81); put1(s, 0xe1);
        emit32(s.code, s.off, 2047);
        s.off += 4;                                              // and rcx,2047
        put1(s, 0x48); put1(s, 0x81); put1(s, 0xf9);
        emit32(s.code, s.off, 1024);
        s.off += 4;                                              // cmp rcx,1024
        put1(s, 0x0f); put1(s, 0x82);                            // jb noround
        uint32 noroundSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x0f); put1(s, 0x87);                            // ja roundup
        uint32 roundSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x48); put1(s, 0x83); put1(s, 0xe0); put1(s, 0x01); // and rax,1
        put1(s, 0x0f); put1(s, 0x84);                            // jz noround
        uint32 noround2Site = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        patchRel(s, roundSite, s.off);
        put1(s, 0x48); put1(s, 0x83); put1(s, 0xc0); put1(s, 0x01); // add rax,1
        patchRel(s, noroundSite, s.off);
        patchRel(s, noround2Site, s.off);
        put1(s, 0x49); put1(s, 0xba);
        put1(s, 0x00); put1(s, 0x00); put1(s, 0x00); put1(s, 0x00);
        put1(s, 0x00); put1(s, 0x00); put1(s, 0x20); put1(s, 0x00); // mov r10, 1<<53
        put1(s, 0x4c); put1(s, 0x39); put1(s, 0xd0);             // cmp rax,r10
        put1(s, 0x0f); put1(s, 0x82);                            // jb noovf
        uint32 noovfSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x48); put1(s, 0xc1); put1(s, 0xe8); put1(s, 0x01); // shr rax,1
        put1(s, 0xb9); emit32(s.code, s.off, 1); s.off += 4;    // mov ecx,1
        put1(s, 0xb1); put1(s, 0x34);                            // mov cl,52
        put1(s, 0x48); put1(s, 0xd3); put1(s, 0xe1);             // shl rcx,cl
        put1(s, 0x48); put1(s, 0x01); put1(s, 0xce);             // add rsi,rcx
        patchRel(s, noovfSite, s.off);
        put1(s, 0x48); put1(s, 0xb9);
        put1(s, 0xff); put1(s, 0xff); put1(s, 0xff); put1(s, 0xff);
        put1(s, 0xff); put1(s, 0xff); put1(s, 0x0f); put1(s, 0x00); // movabs rcx, (1<<52)-1
        put1(s, 0x48); put1(s, 0x21); put1(s, 0xc8);             // and rax,rcx
        put1(s, 0x48); put1(s, 0x09); put1(s, 0xf0);             // or rax,rsi
        put1(s, 0xb9); emit32(s.code, s.off, 63); s.off += 4;    // mov ecx,63
        put1(s, 0x49); put1(s, 0xd3); put1(s, 0xe0);             // shl r8,cl
        put1(s, 0x4c); put1(s, 0x09); put1(s, 0xc0);             // or rax,r8
        patchRel(s, doneSite0, s.off);
    }

    function emitCast(EmitState memory s, string memory target, bool srcFloat) internal pure {
        bytes32 h = keccak256(bytes(target));
        bool dstFloat = h == keccak256("f64") || h == keccak256("f32");
        if (dstFloat) {
            if (!srcFloat) emitIntToFloat(s);
            return;
        }
        if (srcFloat) {
            put1(s, 0x66); put1(s, 0x48); put1(s, 0x0f); put1(s, 0x6e); put1(s, 0xc0);
            put1(s, 0xf2); put1(s, 0x48); put1(s, 0x0f); put1(s, 0x2c); put1(s, 0xc0);
        }
        if (h == keccak256("u8") || h == keccak256("byte")) {
            put1(s, 0x48); put1(s, 0x25);
            emit32(s.code, s.off, 0xff); s.off += 4;
        } else if (h == keccak256("u16")) {
            put1(s, 0x48); put1(s, 0x25);
            emit32(s.code, s.off, 0xffff); s.off += 4;
        } else if (h == keccak256("u32")) {
            put1(s, 0x89); put1(s, 0xc0);                    // mov eax,eax
        } else if (h == keccak256("i8")) {
            put1(s, 0x48); put1(s, 0x0f); put1(s, 0xbe); put1(s, 0xc0);
        } else if (h == keccak256("i16")) {
            put1(s, 0x48); put1(s, 0x0f); put1(s, 0xbf); put1(s, 0xc0);
        } else if (h == keccak256("i32")) {
            put1(s, 0x48); put1(s, 0x63); put1(s, 0xc0);     // movsxd rax,eax
        } else if (h == keccak256("bool")) {
            put1(s, 0x48); put1(s, 0x85); put1(s, 0xc0);     // test rax,rax
            put1(s, 0x0f); put1(s, 0x95); put1(s, 0xc0);     // setne al
            put1(s, 0x48); put1(s, 0x0f); put1(s, 0xb6); put1(s, 0xc0);
        }
    }

    /// Skip a `ud2` only when the overflow flag is clear.
    function emitOverflowTrap(EmitState memory s) internal pure {
        put1(s, 0x71); put1(s, 0x02); // jno +2
        put1(s, 0x0f); put1(s, 0x0b); // ud2
    }

    function emitDivZeroTrap(EmitState memory s) internal pure {
        put1(s, 0x48); put1(s, 0x85); put1(s, 0xdb); // test rbx,rbx
        put1(s, 0x75); put1(s, 0x02);                // jnz +2
        put1(s, 0x0f); put1(s, 0x0b);                // ud2
    }

    function isFloatNode(Arena memory a, EmitState memory s, uint32 id) internal pure returns (bool) {
        if (id == AstLib.NIL || id >= a.count) return false;
        Node memory n = a.slots[id];
        if (n.kind == NodeKind.FloatLit) return true;
        if (inferTypeKey(a, s, id) == 0xFFFFFFFE) return true;
        if (n.kind == NodeKind.Binary) {
            if (nameEq(n.text, "as")) return typeKeyOf(a, s, n.b) == 0xFFFFFFFE;
            return isFloatNode(a, s, n.a) || isFloatNode(a, s, n.b);
        }
        if (n.kind == NodeKind.Unary && nameHash(n.text) == nameHash("-")) {
            return isFloatNode(a, s, n.a);
        }
        return false;
    }

    function isFloatOp(bytes32 op) internal pure returns (bool) {
        return op == keccak256("+") || op == keccak256("-") || op == keccak256("*") ||
            op == keccak256("/") || op == keccak256("%") || op == keccak256("==") ||
            op == keccak256("!=") || op == keccak256("<") || op == keccak256("<=") ||
            op == keccak256(">") || op == keccak256(">=");
    }

    /// Float combine: lhs in rax, rhs in rbx (bit patterns), result in rax.
    function emitFloatBinOp(EmitState memory s, bytes32 op) internal pure {
        put1(s, 0x66); put1(s, 0x48); put1(s, 0x0f); put1(s, 0x6e); put1(s, 0xc0); // movq xmm0,rax
        put1(s, 0x66); put1(s, 0x48); put1(s, 0x0f); put1(s, 0x6e); put1(s, 0xcb); // movq xmm1,rbx
        if (op == keccak256("+") || op == keccak256("-") ||
            op == keccak256("*") || op == keccak256("/")) {
            uint8 opc = op == keccak256("+") ? 0x58 :
                op == keccak256("-") ? 0x5c : op == keccak256("*") ? 0x59 : 0x5e;
            put1(s, 0xf2); put1(s, 0x0f); put1(s, opc); put1(s, 0xc1);
            put1(s, 0x66); put1(s, 0x48); put1(s, 0x0f); put1(s, 0x7e); put1(s, 0xc0);
            return;
        }
        if (op == keccak256("%")) {
            put1(s, 0xf2); put1(s, 0x0f); put1(s, 0x5e); put1(s, 0xc1);
            put1(s, 0x66); put1(s, 0x48); put1(s, 0x0f); put1(s, 0x7e); put1(s, 0xc0);
            return;
        }
        uint8 cc = op == keccak256("==") ? 0x94 :
            op == keccak256("!=") ? 0x95 : op == keccak256("<") ? 0x92 :
            op == keccak256("<=") ? 0x96 : op == keccak256(">") ? 0x97 : 0x93;
        put1(s, 0x66); put1(s, 0x0f); put1(s, 0x2f); put1(s, 0xc1); // comisd xmm0,xmm1
        put1(s, 0x0f); put1(s, 0x8a);
        uint32 jpSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x0f); put1(s, cc); put1(s, 0xc0);
        put1(s, 0x48); put1(s, 0x0f); put1(s, 0xb6); put1(s, 0xc0);
        put1(s, 0xe9);
        uint32 endSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        patchRel(s, jpSite, s.off);
        put1(s, 0xb8);
        emit32(s.code, s.off, op == keccak256("!=") ? 1 : 0);
        s.off += 4;
        patchRel(s, endSite, s.off);
    }

    /// Combine lhs in rax with rhs in rbx, leaving the result in rax.
    function emitBinOp(EmitState memory s, bytes32 op) internal pure {
        if (op == keccak256("+")) {
            put1(s, 0x48); put1(s, 0x01); put1(s, 0xd8);
            emitOverflowTrap(s);
        } else if (op == keccak256("-")) {
            put1(s, 0x48); put1(s, 0x29); put1(s, 0xd8);
            emitOverflowTrap(s);
        } else if (op == keccak256("*")) {
            put1(s, 0x48); put1(s, 0x0f); put1(s, 0xaf); put1(s, 0xc3);
            emitOverflowTrap(s);
        } else if (op == keccak256("/")) {
            emitDivZeroTrap(s);
            put1(s, 0x48); put1(s, 0x99);
            put1(s, 0x48); put1(s, 0xf7); put1(s, 0xfb);
        } else if (op == keccak256("%")) {
            emitDivZeroTrap(s);
            put1(s, 0x48); put1(s, 0x99);
            put1(s, 0x48); put1(s, 0xf7); put1(s, 0xfb);
            put1(s, 0x48); put1(s, 0x89); put1(s, 0xd0);
        } else if (op == keccak256("==")) {
            emitCmp(s, 0x94);
        } else if (op == keccak256("!=")) {
            emitCmp(s, 0x95);
        } else if (op == keccak256("<")) {
            emitCmp(s, 0x9c);
        } else if (op == keccak256("<=")) {
            emitCmp(s, 0x9e);
        } else if (op == keccak256(">")) {
            emitCmp(s, 0x9f);
        } else if (op == keccak256(">=")) {
            emitCmp(s, 0x9d);
        } else if (op == keccak256("&") || op == keccak256("and")) {
            put1(s, 0x48); put1(s, 0x21); put1(s, 0xd8);
        } else if (op == keccak256("|") || op == keccak256("or")) {
            put1(s, 0x48); put1(s, 0x09); put1(s, 0xd8);
        } else if (op == keccak256("^")) {
            put1(s, 0x48); put1(s, 0x31); put1(s, 0xd8);
        } else if (op == keccak256("<<")) {
            put1(s, 0x48); put1(s, 0x89); put1(s, 0xd9);
            put1(s, 0x48); put1(s, 0xd3); put1(s, 0xe0);
        } else if (op == keccak256(">>")) {
            put1(s, 0x48); put1(s, 0x89); put1(s, 0xd9);
            put1(s, 0x48); put1(s, 0xd3); put1(s, 0xf8);
        } else {
            put1(s, 0x48); put1(s, 0x01); put1(s, 0xd8);
        }
    }

    // ---- compile-time types --------------------------------------------------

    function structIndex(EmitState memory s, string memory name)
        internal pure returns (uint32 idx, bool found)
    {
        bytes32 h = keccak256(bytes(name));
        for (uint i = 0; i < s.nStruct; i++) {
            if (s.structNames[i] == h) return (uint32(i), true);
        }
        return (0, false);
    }

    /// Resolve an enum name to its record-table index and enum-table index.
    function enumIndex(EmitState memory s, string memory name)
        internal pure returns (uint32 structIdx, uint32 enumIdx, bool found)
    {
        bytes32 h = keccak256(bytes(name));
        for (uint i = 0; i < s.nStruct; i++) {
            if (s.structKind[i] == 1 && s.structNames[i] == h) {
                return (uint32(i), s.structEnum[i], true);
            }
        }
        return (0, 0, false);
    }

    /// Resolve a tag within one enum. Tag ids follow declaration order.
    function tagInEnum(EmitState memory s, uint32 enumIdx, string memory name)
        internal pure returns (uint32 id, uint32 fields, bool found)
    {
        bytes32 h = keccak256(bytes(name));
        uint32 start = s.enumStart[enumIdx];
        uint32 end = start + s.enumNTags[enumIdx];
        for (uint i = start; i < end; i++) {
            if (s.tagNames[i] == h) {
                return (s.tagIds[i], s.tagFields[i], true);
            }
        }
        return (0, 0, false);
    }

    /// Tags can be written bare when their name is unique across the program.
    function uniqueTag(EmitState memory s, string memory name)
        internal pure returns (uint32 structIdx, uint32 id, uint32 fields, bool found)
    {
        bytes32 h = keccak256(bytes(name));
        uint32 hits = 0;
        for (uint i = 0; i < s.nTag; i++) {
            if (s.tagNames[i] != h) continue;
            hits++;
            if (hits == 1) {
                id = s.tagIds[i];
                fields = s.tagFields[i];
                uint32 enumIdx = s.tagEnum[i];
                for (uint k = 0; k < s.nStruct; k++) {
                    if (s.structKind[k] == 1 && s.structEnum[k] == enumIdx) {
                        structIdx = uint32(k);
                        break;
                    }
                }
            }
        }
        return (structIdx, id, fields, hits == 1);
    }

    /// 0 = plain word/unknown; `1 + struct index` = struct pointer.
    function typeKeyOf(Arena memory a, EmitState memory s, uint32 t)
        internal pure returns (uint32)
    {
        if (t == AstLib.NIL || t >= a.count) return 0;
        Node memory n = a.slots[t];
        if (n.kind == NodeKind.TypeName || n.kind == NodeKind.TypeGeneric ||
            n.kind == NodeKind.Name) {
            if (keccak256(bytes(n.text)) == keccak256("f64") ||
                keccak256(bytes(n.text)) == keccak256("f32")) {
                return 0xFFFFFFFE; // float sentinel, not a struct index
            }
            (uint32 idx, bool found) = structIndex(s, n.text);
            return found ? idx + 1 : 0;
        }
        if (n.kind == NodeKind.TypeSlice || n.kind == NodeKind.TypeArray) {
            return 0x80000000 | typeKeyOf(a, s, n.a);
        }
        if (n.kind == NodeKind.TypePtr || n.kind == NodeKind.TypeErr ||
            n.kind == NodeKind.TypeOpt)
        {
            return typeKeyOf(a, s, n.a);
        }
        return 0;
    }

    /// Base name of a type or expression node: `Stack[int]` -> "Stack".
    function baseName(Arena memory a, uint32 id) internal pure returns (string memory) {
        if (id == AstLib.NIL || id >= a.count) return "";
        Node memory n = a.slots[id];
        if (n.kind == NodeKind.TypeName || n.kind == NodeKind.TypeGeneric ||
            n.kind == NodeKind.Name)
        {
            return n.text;
        }
        if (n.kind == NodeKind.Index) return baseName(a, n.a);
        if (n.kind == NodeKind.TypePtr || n.kind == NodeKind.TypeSlice ||
            n.kind == NodeKind.TypeArray || n.kind == NodeKind.TypeOpt ||
            n.kind == NodeKind.TypeErr)
        {
            return baseName(a, n.a);
        }
        return "";
    }

    /// Field offset and declared type. When the object's type is unknown, a
    /// field name that occurs in exactly one struct is still usable.
    function lookupField(EmitState memory s, uint32 typeKey, string memory name)
        internal pure returns (uint32 off, uint32 typeNode, bool found)
    {
        bytes32 h = keccak256(bytes(name));
        if (typeKey != 0 && typeKey <= s.nStruct) {
            uint32 st = typeKey - 1;
            uint32 start = s.structStart[st];
            uint32 end = start + s.structNFields[st];
            for (uint i = start; i < end; i++) {
                if (s.fieldNames[i] == h) {
                    return (uint32((i - start) * 8), s.fieldTypes[i], true);
                }
            }
            return (0, 0, false);
        }

        uint32 hits = 0;
        uint32 hit = 0;
        for (uint i = 0; i < s.nField; i++) {
            if (s.fieldNames[i] == h) {
                hits++;
                hit = uint32(i);
            }
        }
        if (hits != 1) return (0, 0, false);

        for (uint st = 0; st < s.nStruct; st++) {
            uint32 start = s.structStart[st];
            if (hit >= start && hit < start + s.structNFields[st]) {
                return (uint32((hit - start) * 8), s.fieldTypes[hit], true);
            }
        }
        return (0, 0, false);
    }

    function returnKeyOf(Arena memory a, EmitState memory s, string memory name)
        internal pure returns (uint32)
    {
        bytes32 h = keccak256(bytes(name));
        for (uint i = 0; i < a.slots[s.root].kids.length; i++) {
            Node memory f = a.slots[a.slots[s.root].kids[i]];
            if (f.kind == NodeKind.FuncDecl && keccak256(bytes(f.text)) == h) {
                return typeKeyOf(a, s, f.a);
            }
        }
        return 0;
    }

    function inferTypeKey(Arena memory a, EmitState memory s, uint32 id)
        internal pure returns (uint32)
    {
        if (id == AstLib.NIL || id >= a.count) return 0;
        Node memory n = a.slots[id];

        if (n.kind == NodeKind.FloatLit) return 0xFFFFFFFE;
        if (n.kind == NodeKind.StructLit) {
            (uint32 idx, bool found) = structIndex(s, n.text);
            return found ? idx + 1 : 0;
        }
        if (n.kind == NodeKind.Name) {
            if (isBound(s, n.text)) return lookupType(s, n.text);
            (uint32 si, , bool isEnum) = enumIndex(s, n.text);
            if (isEnum) return si + 1;
            (uint32 tagSi, , , bool tag) = uniqueTag(s, n.text);
            if (tag) return tagSi + 1;
            return 0;
        }
        if (n.kind == NodeKind.Unary) {
            if (keccak256(bytes(n.text)) == keccak256("&") ||
                keccak256(bytes(n.text)) == keccak256("*") ||
                keccak256(bytes(n.text)) == keccak256("-"))
            {
                return inferTypeKey(a, s, n.a);
            }
        }
        if (n.kind == NodeKind.Member) {
            Node memory base = a.slots[n.a];
            if (base.kind == NodeKind.Name && !isBound(s, base.text)) {
                (uint32 si, uint32 ei, bool isEnum) = enumIndex(s, base.text);
                if (isEnum) {
                    (, , bool tag) = tagInEnum(s, ei, n.text);
                    if (tag) return si + 1;
                }
            }
            uint32 key = inferTypeKey(a, s, n.a);
            if ((key & 0x80000000) == 0) {
                (, uint32 typeNode, bool found) = lookupField(s, key, n.text);
                if (found) return typeKeyOf(a, s, typeNode);
            }
        }
        if (n.kind == NodeKind.Index) {
            uint32 key = inferTypeKey(a, s, n.a);
            if ((key & 0x80000000) != 0) return key & 0x7FFFFFFF;
        }
        if (n.kind == NodeKind.Binary) {
            if (nameEq(n.text, "as")) return typeKeyOf(a, s, n.b);
            if (isFloatNode(a, s, n.a) || isFloatNode(a, s, n.b)) return 0xFFFFFFFE;
            return inferTypeKey(a, s, n.a);
        }
        if (n.kind == NodeKind.ArrayLit) return 0x80000000;
        if (n.kind == NodeKind.Call) {
            Node memory callee = a.slots[n.a];
            if (callee.kind == NodeKind.Name) return returnKeyOf(a, s, callee.text);
            if (callee.kind == NodeKind.Index) {
                return returnKeyOf(a, s, baseName(a, callee.a));
            }
            if (callee.kind == NodeKind.Member) {
                string memory recvName = baseName(a, callee.a);
                if (bytes(recvName).length > 0 && !isBound(s, recvName)) {
                    (uint32 si, uint32 ei, bool isEnum) = enumIndex(s, recvName);
                    if (isEnum) {
                        (, , bool tag) = tagInEnum(s, ei, callee.text);
                        if (tag) return si + 1;
                    }
                    return methodReturnKey(a, s, recvName, callee.text);
                }
                uint32 rk = inferTypeKey(a, s, callee.a);
                if (rk != 0 && (rk & 0x80000000) == 0 && rk <= s.nStruct) {
                    return methodReturnKey(a, s, s.structRawNames[rk - 1], callee.text);
                }
            }
        }
        return 0;
    }

    function isBound(EmitState memory s, string memory name) internal pure returns (bool) {
        (, bool found) = lookup(s, name);
        return found;
    }

    function methodReturnKey(
        Arena memory a, EmitState memory s, string memory owner, string memory method
    ) internal pure returns (uint32) {
        bytes32 oh = keccak256(bytes(owner));
        bytes32 mh = keccak256(bytes(method));
        for (uint i = 0; i < a.slots[s.root].kids.length; i++) {
            Node memory d = a.slots[a.slots[s.root].kids[i]];
            string memory implOwner = d.text;
            if (d.kind == NodeKind.ImplDecl && d.a != AstLib.NIL && d.a < a.count &&
                a.slots[d.a].kind == NodeKind.TypeName)
            {
                implOwner = a.slots[d.a].text;
            }
            if (d.kind == NodeKind.ClassDecl && keccak256(bytes(d.text)) == oh) {
                for (uint j = 0; j < d.kids.length; j++) {
                    Node memory m = a.slots[d.kids[j]];
                    if (m.kind == NodeKind.FuncDecl && keccak256(bytes(m.text)) == mh) {
                        return typeKeyOf(a, s, m.a);
                    }
                }
            } else if (d.kind == NodeKind.ImplDecl &&
                       keccak256(bytes(implOwner)) == oh) {
                for (uint j = 0; j < d.kids.length; j++) {
                    Node memory m = a.slots[d.kids[j]];
                    if (m.kind == NodeKind.FuncDecl && keccak256(bytes(m.text)) == mh) {
                        return typeKeyOf(a, s, m.a);
                    }
                }
            }
        }
        return 0;
    }

    function gatherTypes(Arena memory a, uint32 root, EmitState memory s) internal pure {
        s.root = root;
        for (uint i = 0; i < a.slots[root].kids.length; i++) {
            Node memory d = a.slots[a.slots[root].kids[i]];

            uint32 start = s.nField;
            uint32 fields = 0;
            uint32 kind = 0;
            uint32 enumIdx = 0;

            if (d.kind == NodeKind.TypeDecl && d.a != AstLib.NIL && d.a < a.count &&
                a.slots[d.a].kind == NodeKind.TypeStruct)
            {
                uint32[] memory shapeKids = a.slots[d.a].kids;
                for (uint j = 0; j < shapeKids.length; j++) {
                    Node memory f = a.slots[shapeKids[j]];
                    s.fieldNames[s.nField] = keccak256(bytes(f.text));
                    s.fieldTypes[s.nField] = f.a;
                    s.nField++;
                    fields++;
                }
            } else if (d.kind == NodeKind.TypeDecl && d.a != AstLib.NIL && d.a < a.count &&
                       a.slots[d.a].kind == NodeKind.TypeEnum)
            {
                kind = 1;
                enumIdx = s.nEnum;
                s.enumStart[enumIdx] = s.nTag;
                uint32[] memory tags = a.slots[d.a].kids;
                for (uint j = 0; j < tags.length; j++) {
                    Node memory tag = a.slots[tags[j]];
                    s.tagNames[s.nTag] = keccak256(bytes(tag.text));
                    s.tagEnum[s.nTag] = enumIdx;
                    s.tagIds[s.nTag] = uint32(j);
                    s.tagFields[s.nTag] = uint32(tag.kids.length);
                    s.nTag++;
                }
                s.enumNTags[enumIdx] = uint32(tags.length);
                s.nEnum++;
            } else if (d.kind == NodeKind.ClassDecl) {
                for (uint j = 0; j < d.kids.length; j++) {
                    Node memory f = a.slots[d.kids[j]];
                    if (f.kind != NodeKind.Field) continue;
                    s.fieldNames[s.nField] = keccak256(bytes(f.text));
                    s.fieldTypes[s.nField] = f.a;
                    s.nField++;
                    fields++;
                }
            } else {
                continue;
            }

            s.structNames[s.nStruct] = keccak256(bytes(d.text));
            s.structRawNames[s.nStruct] = d.text;
            s.structStart[s.nStruct] = start;
            s.structNFields[s.nStruct] = fields;
            s.structKind[s.nStruct] = kind;
            s.structEnum[s.nStruct] = enumIdx;
            s.nStruct++;
        }
    }

    // ---- function frames -----------------------------------------------------

    function emitFunction(Arena memory a, uint32 fn, EmitState memory s) internal pure {
        Node memory f = a.slots[fn];
        if (f.b == AstLib.NIL) return;

        put1(s, 0x55);                       // push rbp
        put1(s, 0x48); put1(s, 0x89); put1(s, 0xe5); // mov rbp, rsp
        put1(s, 0x48); put1(s, 0x81); put1(s, 0xec); // sub rsp, frame
        uint32 frameSite = s.off;
        emit32(s.code, s.off, 0); // patched after the body allocates its slots
        s.off += 4;

        s.nlocal = 0;
        s.localSlots = 0;
        s.nLoop = 0;
        s.nBreak = 0;
        s.nCont = 0;
        s.nCleanup = 0;
        s.suppress = 0;
        for (uint i = 0; i < f.kids.length; i++) {
            Node memory p = a.slots[f.kids[i]];
            if (p.kind == NodeKind.Param) {
                bind(s, p.text, int32(uint32(16 + 8 * i)), typeKeyOf(a, s, p.a));
            }
        }

        emitStmt(a, f.b, s);

        emitCleanups(a, s, 0, false); // fallthrough runs normal `after` blocks
        put1(s, 0x31); put1(s, 0xc0);        // xor eax, eax
        put1(s, 0xc9); put1(s, 0xc3);        // leave; ret
        emit32(s.code, frameSite, s.localSlots * 8 + 8);
        s.nlocal = 0;
    }

    // ---- assembler -----------------------------------------------------------

    function assemble(Arena memory a, uint32 root)
        internal pure returns (AsmResult memory r)
    {
        EmitState memory s;
        s.code = new bytes(a.count * 96 + 2048);
        s.fixups = new Fixup[](a.count * 8 + 64);
        s.strings = new bytes[](a.count + 1);
        s.fnHashes = new bytes32[](a.count + 1);
        s.fnOffs = new uint32[](a.count + 1);
        s.fnIds = new uint32[](a.count + 1);
        s.varNames = new bytes32[](a.count + 1);
        s.localNames = new bytes32[](a.count + 16);
        s.localDisp = new int32[](a.count + 16);
        s.localTypes = new uint32[](a.count + 16);
        s.structNames = new bytes32[](a.count + 16);
        s.structRawNames = new string[](a.count + 16);
        s.structStart = new uint32[](a.count + 16);
        s.structNFields = new uint32[](a.count + 16);
        s.structKind = new uint32[](a.count + 16);
        s.structEnum = new uint32[](a.count + 16);
        s.fieldNames = new bytes32[](a.count + 16);
        s.fieldTypes = new uint32[](a.count + 16);
        s.enumStart = new uint32[](a.count + 16);
        s.enumNTags = new uint32[](a.count + 16);
        s.tagNames = new bytes32[](a.count * 4 + 32);
        s.tagEnum = new uint32[](a.count * 4 + 32);
        s.tagIds = new uint32[](a.count * 4 + 32);
        s.tagFields = new uint32[](a.count * 4 + 32);
        s.breakSites = new uint32[](a.count + 16);
        s.breakMarks = new uint32[](64);
        s.contSites = new uint32[](a.count + 16);
        s.contMarks = new uint32[](64);
        s.loopCleanupMarks = new uint32[](64);
        s.cleanupNodes = new uint32[](a.count + 16);
        s.errVar = varIndex(s, "__err");

        gatherTypes(a, root, s);
        emitStart(a, root, s);
        emitAllocator(s);

        for (uint i = 0; i < a.slots[root].kids.length; i++) {
            Node memory d = a.slots[a.slots[root].kids[i]];

            if (d.kind == NodeKind.FuncDecl && d.b != AstLib.NIL) {
                emitFn(a, a.slots[root].kids[i], d.text, s);
                continue;
            }

            if (d.kind == NodeKind.ImplDecl) {
                string memory owner = d.text;
                if (d.a != AstLib.NIL && d.a < a.count &&
                    a.slots[d.a].kind == NodeKind.TypeName)
                {
                    owner = a.slots[d.a].text;
                }
                for (uint j = 0; j < d.kids.length; j++) {
                    Node memory m = a.slots[d.kids[j]];
                    if (m.kind != NodeKind.FuncDecl || m.b == AstLib.NIL) continue;
                    emitFn(a, d.kids[j], string.concat(owner, ".", m.text), s);
                }
                continue;
            }

            if (d.kind != NodeKind.ClassDecl) continue;
            for (uint j = 0; j < d.kids.length; j++) {
                Node memory m = a.slots[d.kids[j]];
                if (m.kind != NodeKind.FuncDecl || m.b == AstLib.NIL) continue;
                emitFn(a, d.kids[j], string.concat(d.text, ".", m.text), s);
            }
        }

        patchCalls(s);
        r = finish(s);
    }

    function emitFn(Arena memory a, uint32 fn, string memory name, EmitState memory s)
        internal pure
    {
        s.fnIds[s.nfn] = fn;
        s.fnHashes[s.nfn] = keccak256(bytes(name));
        s.fnOffs[s.nfn] = s.off;
        s.nfn++;
        emitFunction(a, fn, s);
    }

    function patchCalls(EmitState memory s) internal pure {
        for (uint i = 0; i < s.nfix; i++) {
            Fixup memory fx = s.fixups[i];
            if (fx.kind != 2) continue;

            uint32 target = 0;
            bool found = false;
            for (uint f = 0; f < s.nfn; f++) {
                if (uint32(uint256(s.fnHashes[f])) == fx.target) {
                    target = s.fnOffs[f];
                    found = true;
                    break;
                }
            }

            if (found) {
                emit32(s.code, fx.codeOff, uint32(int32(target) - int32(fx.codeOff + 4)));
            } else {
                s.code[fx.codeOff - 1] = 0x31; // xor eax,eax
                s.code[fx.codeOff] = 0xc0;
                s.code[fx.codeOff + 1] = 0x90;
                s.code[fx.codeOff + 2] = 0x90;
                s.code[fx.codeOff + 3] = 0x90;
            }
        }
    }

    function finish(EmitState memory s) internal pure returns (AsmResult memory r) {
        r.code = new bytes(s.off);
        for (uint i = 0; i < s.off; i++) r.code[i] = s.code[i];

        r.fixups = new Fixup[](s.nfix);
        for (uint i = 0; i < s.nfix; i++) r.fixups[i] = s.fixups[i];
        r.nfix = s.nfix;

        r.strings = new bytes[](s.nstr);
        for (uint i = 0; i < s.nstr; i++) r.strings[i] = s.strings[i];
        r.stringCount = s.nstr;

        r.varNames = new bytes32[](s.nvar);
        for (uint i = 0; i < s.nvar; i++) r.varNames[i] = s.varNames[i];
        r.varCount = s.nvar;

        r.fnIds = new uint32[](s.nfn);
        r.fnOffs = new uint32[](s.nfn);
        for (uint i = 0; i < s.nfn; i++) {
            r.fnIds[i] = s.fnIds[i];
            r.fnOffs[i] = s.fnOffs[i];
        }
        r.nFn = s.nfn;
    }

    // ---- runtime allocator ---------------------------------------------------

    function ripLoad(EmitState memory s, uint8 regOp, uint32 varIndex_) internal pure {
        put1(s, 0x48); put1(s, 0x8b); put1(s, regOp); // mov reg, [rip+disp32]
        recordFixup(s, uint32(s.off), 0x80000000 | varIndex_, 1);
        emit32(s.code, s.off, 0);
        s.off += 4;
    }

    function ripStore(EmitState memory s, uint8 regOp, uint32 varIndex_) internal pure {
        put1(s, 0x48); put1(s, 0x89); put1(s, regOp); // mov [rip+disp32], reg
        recordFixup(s, uint32(s.off), 0x40000000 | varIndex_, 1);
        emit32(s.code, s.off, 0);
        s.off += 4;
    }

    /// Bump allocator: `rax` bytes in, page-aligned pointer out. Chunks come
    /// from anonymous mmap, so the executable's file size does not grow.
    function emitAllocator(EmitState memory s) internal pure {
        s.allocOff = s.off;
        uint32 curVar = varIndex(s, "__heap_cur");
        uint32 endVar = varIndex(s, "__heap_end");

        put1(s, 0x55);                                  // push rbp
        put1(s, 0x48); put1(s, 0x89); put1(s, 0xe5);    // mov rbp,rsp
        put1(s, 0x48); put1(s, 0x83); put1(s, 0xc0); put1(s, 0x0f); // add rax,15
        put1(s, 0x48); put1(s, 0x83); put1(s, 0xe0); put1(s, 0xf0); // and rax,-16

        ripLoad(s, 0x1d, curVar);                       // rbx = heap_cur
        ripLoad(s, 0x0d, endVar);                       // rcx = heap_end
        put1(s, 0x48); put1(s, 0x89); put1(s, 0xda);    // mov rdx,rbx
        put1(s, 0x48); put1(s, 0x01); put1(s, 0xc2);    // add rdx,rax
        put1(s, 0x48); put1(s, 0x39); put1(s, 0xca);    // cmp rdx,rcx
        put1(s, 0x0f); put1(s, 0x86);
        uint32 slowOff = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;

        put1(s, 0x50);                                  // push rax (size)
        put1(s, 0x48); put1(s, 0x89); put1(s, 0xc6);    // mov rsi,rax (map len)
        put1(s, 0x48); put1(s, 0x81); put1(s, 0xfe);    // cmp rsi,1MiB
        emit32(s.code, s.off, 0x100000); s.off += 4;
        put1(s, 0x0f); put1(s, 0x83);                   // jae mmap_ok
        uint32 okOff = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0xbe); emit32(s.code, s.off, 0x100000); s.off += 4; // mov esi,1MiB
        emit32(s.code, okOff, uint32(int32(s.off) - int32(okOff) - 4));
        put1(s, 0x48); put1(s, 0x81); put1(s, 0xc6);    // add rsi,4095
        emit32(s.code, s.off, 4095); s.off += 4;
        put1(s, 0x48); put1(s, 0x81); put1(s, 0xe6);    // and rsi,-4096
        emit32(s.code, s.off, 0xfffff000); s.off += 4;
        put1(s, 0xbf); emit32(s.code, s.off, 0); s.off += 4;        // mov edi,0
        put1(s, 0xba); emit32(s.code, s.off, 3); s.off += 4;        // mov edx,3
        put1(s, 0x41); put1(s, 0xba);
        emit32(s.code, s.off, 0x1002); s.off += 4;      // mov r10d,MAP_PRIVATE|ANON
        put1(s, 0x49); put1(s, 0xc7); put1(s, 0xc0);
        emit32(s.code, s.off, 0xffffffff); s.off += 4;  // mov r8,-1
        put1(s, 0x45); put1(s, 0x31); put1(s, 0xc9);    // xor r9d,r9d
        put1(s, 0xb8); emit32(s.code, s.off, 0x020000C5); s.off += 4; // SYS_mmap
        put1(s, 0x0f); put1(s, 0x05);                   // syscall
        put1(s, 0x5a);                                  // pop rdx (size)
        put1(s, 0x48); put1(s, 0x89); put1(s, 0xc3);    // mov rbx,rax
        put1(s, 0x48); put1(s, 0x89); put1(s, 0xc1);    // mov rcx,rax
        put1(s, 0x48); put1(s, 0x01); put1(s, 0xf1);    // add rcx,rsi (end)
        ripStore(s, 0x1d, curVar);                      // heap_cur = rbx
        ripStore(s, 0x0d, endVar);                      // heap_end = rcx
        put1(s, 0x48); put1(s, 0x01); put1(s, 0xda);    // add rdx,rbx

        uint32 haveOff = s.off;
        emit32(s.code, slowOff, uint32(int32(haveOff) - int32(slowOff) - 4));
        ripStore(s, 0x15, curVar);                      // heap_cur = rdx
        put1(s, 0x48); put1(s, 0x89); put1(s, 0xd8);    // mov rax,rbx
        put1(s, 0xc9); put1(s, 0xc3);                   // leave; ret
    }

    function emitAllocCall(EmitState memory s, uint32 size) internal pure {
        put1(s, 0xb8);
        emit32(s.code, s.off, size);                    // mov eax,size
        s.off += 4;
        put1(s, 0xe8);
        emit32(s.code, s.off, uint32(int32(s.allocOff) - int32(s.off) - 4));
        s.off += 4;
    }

    // ---- _start stub ---------------------------------------------------------

    /// Evaluate top-level `static` initializers once, before `main`.
    function emitStatics(Arena memory a, uint32 root, EmitState memory s) internal pure {
        s.nlocal = 0;
        s.nCleanup = 0;
        s.nLoop = 0;
        s.nBreak = 0;
        s.nCont = 0;
        s.suppress = 0;
        for (uint i = 0; i < a.slots[root].kids.length; i++) {
            Node memory d = a.slots[a.slots[root].kids[i]];
            if (d.kind != NodeKind.StaticDecl || d.b == AstLib.NIL) continue;
            emitExpr(a, d.b, s);
            put1(s, 0x58); // pop rax
            storeName(s, d.text);
        }
    }

    function emitStart(Arena memory a, uint32 root, EmitState memory s) internal pure {
        put1(s, 0x31); put1(s, 0xed);                 // xor ebp, ebp
        emitStatics(a, root, s);
        put1(s, 0xe8);
        recordFixup(s, s.off, nameHash("main"), 2);
        emit32(s.code, s.off, 0);
        s.off += 4;                                   // call main
        put1(s, 0x89); put1(s, 0xc7);                 // mov edi, eax
        put1(s, 0xb8);
        emit32(s.code, s.off, 0x02000001);            // mov eax, SYS_exit
        s.off += 4;
        put1(s, 0x0f); put1(s, 0x05);                 // syscall
    }

    // ---- dispatch ------------------------------------------------------------

    function isStmt(NodeKind k) internal pure returns (bool) {
        return k == NodeKind.Block || k == NodeKind.LetStmt ||
               k == NodeKind.AssignStmt || k == NodeKind.ReturnStmt ||
               k == NodeKind.IfStmt || k == NodeKind.WhileStmt ||
               k == NodeKind.DoStmt ||
               k == NodeKind.ForStmt || k == NodeKind.LoopStmt ||
               k == NodeKind.MatchStmt || k == NodeKind.AfterStmt ||
               k == NodeKind.RaiseStmt || k == NodeKind.ExprStmt ||
               k == NodeKind.BreakStmt || k == NodeKind.ContinueStmt;
    }

    function emitNode(Arena memory a, uint32 id, EmitState memory s) internal pure {
        if (id == AstLib.NIL || id >= a.count) return;
        if (isStmt(a.slots[id].kind)) emitStmt(a, id, s);
        else emitExpr(a, id, s);
    }

    // ---- expressions ---------------------------------------------------------

    function emitExpr(Arena memory a, uint32 id, EmitState memory s) internal pure {
        if (id == AstLib.NIL || id >= a.count) {
            put1(s, 0x6a); put1(s, 0x00);
            return;
        }
        Node memory n = a.slots[id];

        if (n.kind == NodeKind.IntLit || n.kind == NodeKind.CharLit) {
            put1(s, 0x68);
            emit32(s.code, s.off, uint32(uint256(n.number)));
            s.off += 4;
            return;
        }
        if (n.kind == NodeKind.FloatLit) {
            uint256 bits = uint256(n.number) & 0xffffffffffffffff;
            put1(s, 0x48); put1(s, 0xb8); // movabs rax, imm64
            for (uint i = 0; i < 8; i++) put1(s, uint8(bits >> (8 * i)));
            put1(s, 0x50);
            return;
        }
        if (n.kind == NodeKind.StrLit) {
            uint32 idx = s.nstr;
            s.strings[idx] = bytes(n.text);
            s.nstr++;
            put1(s, 0x48); put1(s, 0x8d); put1(s, 0x05); // lea rax, [rip+disp]
            recordFixup(s, uint32(s.off), idx, 1);
            emit32(s.code, s.off, 0);
            s.off += 4;
            put1(s, 0x50);
            return;
        }
        if (n.kind == NodeKind.BoolLit) {
            put1(s, 0x6a);
            put1(s, nameHash(n.text) == nameHash("true") ? 1 : 0);
            return;
        }
        if (n.kind == NodeKind.NoneLit) {
            put1(s, 0x6a); put1(s, 0x00);
            return;
        }
        if (n.kind == NodeKind.Name) {
            if (!isBound(s, n.text)) {
                if (hasPrefix(n.text, "error.")) {
                    put1(s, 0x68); // push imm32 error code
                    uint32 code = nameHash(n.text);
                    emit32(s.code, s.off, code == 0 ? 1 : code);
                    s.off += 4;
                    return;
                }
                (, uint32 tagId, , bool isTag) = uniqueTag(s, n.text);
                if (isTag) {
                    emitEnumTag(s, tagId);
                    return;
                }
            }
            loadName(s, n.text);
            put1(s, 0x50);
            return;
        }
        if (n.kind == NodeKind.Lift) {
            emitExpr(a, n.a, s);
            return;
        }
        if (n.kind == NodeKind.Unwrap) {
            emitExpr(a, n.a, s);
            put1(s, 0x58);                               // pop rax
            put1(s, 0x48); put1(s, 0x85); put1(s, 0xc0); // test rax,rax
            put1(s, 0x0f); put1(s, 0x85);                // jnz ok
            uint32 okSite = s.off;
            emit32(s.code, s.off, 0);
            s.off += 4;
            put1(s, 0x0f); put1(s, 0x0b);                // ud2 on none
            patchRel(s, okSite, s.off);
            put1(s, 0x50);
            return;
        }
        if (n.kind == NodeKind.Fallback) {
            emitExpr(a, n.a, s);
            put1(s, 0x58);                               // pop rax
            put1(s, 0x48); put1(s, 0x85); put1(s, 0xc0); // test rax,rax
            put1(s, 0x0f); put1(s, 0x84);                // jz fallback
            uint32 fallSite = s.off;
            emit32(s.code, s.off, 0);
            s.off += 4;
            put1(s, 0x50);                               // keep value
            uint32 endSite = emitJump(s);
            patchRel(s, fallSite, s.off);
            emitExpr(a, n.b, s);                         // fallback value
            patchRel(s, endSite, s.off);
            return;
        }
        if (n.kind == NodeKind.Rescue) {
            emitRescue(a, n, s);
            return;
        }
        if (n.kind == NodeKind.Binary) {
            if (nameEq(n.text, "as")) {
                emitExpr(a, n.a, s);
                put1(s, 0x58);
                if (a.slots[n.b].kind == NodeKind.Name) {
                    emitCast(s, a.slots[n.b].text, isFloatNode(a, s, n.a));
                }
                put1(s, 0x50);
                return;
            }
            emitExpr(a, n.a, s); // lhs
            emitExpr(a, n.b, s); // rhs
            put1(s, 0x5b);       // pop rbx = rhs
            put1(s, 0x58);       // pop rax = lhs
            {
                bytes32 bop = keccak256(bytes(n.text));
                if (isFloatOp(bop) && (isFloatNode(a, s, n.a) || isFloatNode(a, s, n.b))) {
                    if (!isFloatNode(a, s, n.a)) emitIntToFloat(s);
                    if (!isFloatNode(a, s, n.b)) {
                        put1(s, 0x50);
                        put1(s, 0x48); put1(s, 0x89); put1(s, 0xd8);
                        emitIntToFloat(s);
                        put1(s, 0x48); put1(s, 0x89); put1(s, 0xd8);
                        put1(s, 0x58);
                    }
                    emitFloatBinOp(s, bop);
                } else {
                    emitBinOp(s, bop);
                }
            }
            put1(s, 0x50);
            return;
        }
        if (n.kind == NodeKind.Unary) {
            uint32 un = nameHash(n.text);
            if (un == nameHash("&")) {
                emitAddr(a, n.a, s);
                put1(s, 0x50);
                return;
            }
            emitExpr(a, n.a, s);
            put1(s, 0x58);
            if (un == nameHash("-")) {
                if (isFloatNode(a, s, n.a)) {
                    put1(s, 0x48); put1(s, 0xb9);
                    put1(s, 0x00); put1(s, 0x00); put1(s, 0x00); put1(s, 0x00);
                    put1(s, 0x00); put1(s, 0x00); put1(s, 0x00); put1(s, 0x80);
                    put1(s, 0x48); put1(s, 0x31); put1(s, 0xc8);
                } else {
                    put1(s, 0x48); put1(s, 0xf7); put1(s, 0xd8);
                }
            } else if (un == nameHash("not")) {
                // Logical negation: not 0 == 1, not nonzero == 0.
                put1(s, 0x48); put1(s, 0x85); put1(s, 0xc0); // test rax,rax
                put1(s, 0x0f); put1(s, 0x94); put1(s, 0xc0); // sete al
                put1(s, 0x48); put1(s, 0x0f); put1(s, 0xb6); put1(s, 0xc0); // movzx rax,al
            } else if (un == nameHash("~")) {
                put1(s, 0x48); put1(s, 0xf7); put1(s, 0xd0);
            } else if (un == nameHash("*")) {
                put1(s, 0x48); put1(s, 0x8b); put1(s, 0x00);
            }
            put1(s, 0x50);
            return;
        }
        if (n.kind == NodeKind.StructLit) {
            emitStructLit(a, n, s);
            return;
        }
        if (n.kind == NodeKind.Member) {
            Node memory base = a.slots[n.a];
            if (base.kind == NodeKind.Name && !isBound(s, base.text)) {
                (, uint32 ei, bool isEnum) = enumIndex(s, base.text);
                if (isEnum) {
                    (uint32 tagId, , bool isTag) = tagInEnum(s, ei, n.text);
                    if (isTag) {
                        emitEnumTag(s, tagId);
                        return;
                    }
                }
            }
            emitMember(a, n, s);
            return;
        }
        if (n.kind == NodeKind.ArrayLit) {
            emitArrayLit(a, n, s);
            return;
        }
        if (n.kind == NodeKind.Index) {
            Node memory range = a.slots[n.b];
            if (range.kind == NodeKind.Binary &&
                keccak256(bytes(range.text)) == keccak256(".."))
            {
                emitSliceView(a, n, range, s);
                return;
            }
            emitExpr(a, n.a, s);
            emitExpr(a, n.b, s);
            put1(s, 0x5b);                                   // pop rbx (index)
            put1(s, 0x58);                                   // pop rax (base)
            emitViewIndex(s, isContainer(a, s, n.a));          // flatten a view
            put1(s, 0x48); put1(s, 0x8b); put1(s, 0x44); put1(s, 0xd8); put1(s, 0x08);
            put1(s, 0x50);                                   // load [rax+rbx*8+8]
            return;
        }
        if (n.kind == NodeKind.Call) {
            emitCall(a, n, s);
            return;
        }

        // Unsupported expression: yield zero without disturbing the stack.
        put1(s, 0x6a); put1(s, 0x00);
    }

    /// rescue: run handler if an error is pending.
    function emitRescue(Arena memory a, Node memory n, EmitState memory s) internal pure {
        s.suppress += 1;
        emitExpr(a, n.a, s);
        s.suppress -= 1;

        emitErrorLoadBx(s);                          // rbx = __err
        put1(s, 0x48); put1(s, 0x85); put1(s, 0xdb); // test rbx,rbx
        put1(s, 0x0f); put1(s, 0x84);                // jz success
        uint32 successSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;

        put1(s, 0x58);                               // drop protected value
        uint32 mark = s.nlocal;
        if (bytes(n.text).length > 0) {
            uint32 bindSlot = s.localSlots++;
            int32 bindDisp = -int32(8 * (bindSlot + 1));
            put1(s, 0x48); put1(s, 0x89); put1(s, 0xd8); // mov rax,rbx
            storeDisp(s, bindDisp);
            bind(s, n.text, bindDisp, 0);
        }
        emitErrorClear(s);

        if (isStmt(a.slots[n.b].kind)) {
            emitNode(a, n.b, s);
            put1(s, 0x6a); put1(s, 0x00); // block handler yields 0 on fallthrough
        } else {
            emitExpr(a, n.b, s);
        }
        uint32 endSite = emitJump(s);
        s.nlocal = mark;

        patchRel(s, successSite, s.off);
        patchRel(s, endSite, s.off);
    }

    function isDollar(string memory name) internal pure returns (bool) {
        bytes memory b = bytes(name);
        return b.length > 0 && b[0] == "$";
    }

    function emitCallAlloc(EmitState memory s) internal pure {
        put1(s, 0xe8);
        emit32(s.code, s.off, uint32(int32(s.allocOff) - int32(s.off) - 4));
        s.off += 4;
    }

    /// Print a NUL-terminated byte string to stdout. The length is found by
    /// scanning, so ordinary string literals work without a length argument.
    function emitNulPrint(Arena memory a, Node memory n, EmitState memory s, bool newline)
        internal pure
    {
        uint32 nargs = uint32(a.slots[n.b].kids.length);
        if (nargs > 0) emitExpr(a, a.slots[n.b].kids[0], s);
        else { put1(s, 0x6a); put1(s, 0x00); }
        put1(s, 0x58);                                    // pop rax (string)
        put1(s, 0x48); put1(s, 0x89); put1(s, 0xc3);      // mov rbx, rax
        put1(s, 0x31); put1(s, 0xc9);                     // xor ecx, ecx
        uint32 loopStart = s.off;
        put1(s, 0x80); put1(s, 0x3c); put1(s, 0x0b); put1(s, 0x00); // cmp byte [rbx+rcx],0
        put1(s, 0x0f); put1(s, 0x84);
        uint32 doneSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x48); put1(s, 0xff); put1(s, 0xc1);      // inc rcx
        put1(s, 0xe9);
        emit32(s.code, s.off, uint32(int32(loopStart) - int32(s.off) - 4));
        s.off += 4;
        uint32 done = s.off;
        patchRel(s, doneSite, done);

        put1(s, 0xbf); emit32(s.code, s.off, 1); s.off += 4; // mov edi,1
        put1(s, 0x48); put1(s, 0x89); put1(s, 0xde);      // mov rsi,rbx
        put1(s, 0x48); put1(s, 0x89); put1(s, 0xca);      // mov rdx,rcx
        put1(s, 0xb8); emit32(s.code, s.off, 0x02000004); s.off += 4; // SYS_write
        put1(s, 0x0f); put1(s, 0x05);                     // syscall

        if (!newline) {
            put1(s, 0x50);                                // return bytes written
            return;
        }

        uint32 idx = s.nstr;
        s.strings[idx] = bytes("\n");
        s.nstr++;
        put1(s, 0x48); put1(s, 0x8d); put1(s, 0x35);      // lea rsi,[rip+newline]
        recordFixup(s, uint32(s.off), idx, 1);
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0xbf); emit32(s.code, s.off, 1); s.off += 4; // mov edi,1
        put1(s, 0xba); emit32(s.code, s.off, 1); s.off += 4; // mov edx,1
        put1(s, 0xb8); emit32(s.code, s.off, 0x02000004); s.off += 4;
        put1(s, 0x0f); put1(s, 0x05);
        put1(s, 0x6a); put1(s, 0x00);                     // println returns 0
    }

    /// Evaluate up to three arguments right-to-left, pop them into the syscall
    /// registers, then execute `syscall` and leave the result on the stack.
    function emitSyscall(
        Arena memory a, Node memory n, EmitState memory s, uint32 number
    ) internal pure {
        uint32 nargs = uint32(a.slots[n.b].kids.length);
        for (uint i = nargs; i > 0; i--) emitExpr(a, a.slots[n.b].kids[i - 1], s);
        if (nargs > 0) put1(s, 0x5f); // pop rdi
        if (nargs > 1) put1(s, 0x5e); // pop rsi
        if (nargs > 2) put1(s, 0x5a); // pop rdx
        put1(s, 0xb8); emit32(s.code, s.off, number); s.off += 4;
        put1(s, 0x0f); put1(s, 0x05);
        put1(s, 0x50);
    }

    /// $peek32/$poke32/$peek64/$poke64. Word access.
    function emitWordIntrinsic(
        Arena memory a, bytes32 h, Node memory n, EmitState memory s
    ) internal pure returns (bool) {
        uint32 nargs = uint32(a.slots[n.b].kids.length);
        if (h == keccak256("$peek32") || h == keccak256("$peek64")) {
            if (nargs > 0) emitExpr(a, a.slots[n.b].kids[0], s);
            else { put1(s, 0x6a); put1(s, 0x00); }
            put1(s, 0x58); // pop rax (pointer)
            if (h == keccak256("$peek64")) {
                put1(s, 0x48); put1(s, 0x8b); put1(s, 0x00); // mov rax,[rax]
            } else {
                put1(s, 0x8b); put1(s, 0x00);                // mov eax,[rax]
            }
            put1(s, 0x50);
            return true;
        }
        if (h == keccak256("$poke32") || h == keccak256("$poke64")) {
            if (nargs < 2) { put1(s, 0x6a); put1(s, 0x00); return true; }
            emitExpr(a, a.slots[n.b].kids[0], s); // pointer
            emitExpr(a, a.slots[n.b].kids[1], s); // value
            put1(s, 0x58);                                     // pop rax (value)
            put1(s, 0x5b);                                     // pop rbx (pointer)
            if (h == keccak256("$poke64")) {
                put1(s, 0x48); put1(s, 0x89); put1(s, 0x03);   // mov [rbx],rax
            } else {
                put1(s, 0x89); put1(s, 0x03);                  // mov [rbx],eax
            }
            put1(s, 0x6a); put1(s, 0x00);
            return true;
        }
        return false;
    }

    /// select(nfds, readfds, writefds, timeout): fourth syscall arg is r10.
    function emitSelect(
        Arena memory a, Node memory n, EmitState memory s
    ) internal pure {
        uint32 nargs = uint32(a.slots[n.b].kids.length);
        for (uint i = nargs; i > 0; i--) emitExpr(a, a.slots[n.b].kids[i - 1], s);
        if (nargs > 0) put1(s, 0x5f); // pop rdi
        if (nargs > 1) put1(s, 0x5e); // pop rsi
        if (nargs > 2) put1(s, 0x5a); // pop rdx
        if (nargs > 3) { put1(s, 0x41); put1(s, 0x5a); } // pop r10
        put1(s, 0xb8); emit32(s.code, s.off, 0x0200005d); s.off += 4;
        put1(s, 0x0f); put1(s, 0x05);
        put1(s, 0x50);
    }

    function emitIntrinsic(
        Arena memory a, string memory name, Node memory n, EmitState memory s
    ) internal pure {
        bytes32 h = keccak256(bytes(name));
        uint32 nargs = uint32(a.slots[n.b].kids.length);
        if (emitWordIntrinsic(a, h, n, s)) return;

        if (h == keccak256("$peek8")) {
            if (nargs > 0) emitExpr(a, a.slots[n.b].kids[0], s);
            else { put1(s, 0x6a); put1(s, 0x00); }
            put1(s, 0x58);
            put1(s, 0x48); put1(s, 0x0f); put1(s, 0xb6); put1(s, 0x00);
            put1(s, 0x50); // movzx rax, byte [rax]
            return;
        }
        if (h == keccak256("$poke8")) {
            if (nargs < 2) { put1(s, 0x6a); put1(s, 0x00); return; }
            emitExpr(a, a.slots[n.b].kids[0], s); // pointer
            emitExpr(a, a.slots[n.b].kids[1], s); // byte
            put1(s, 0x58);                                    // pop rax (byte)
            put1(s, 0x5b);                                    // pop rbx (pointer)
            put1(s, 0x88); put1(s, 0x03);                     // mov [rbx], al
            put1(s, 0x6a); put1(s, 0x00);
            return;
        }
        if (h == keccak256("$copy")) {
            if (nargs < 3) { put1(s, 0x6a); put1(s, 0x00); return; }
            emitExpr(a, a.slots[n.b].kids[0], s); // dst
            emitExpr(a, a.slots[n.b].kids[1], s); // src
            emitExpr(a, a.slots[n.b].kids[2], s); // bytes
            put1(s, 0x59);                                    // pop rcx (count)
            put1(s, 0x5e);                                    // pop rsi (src)
            put1(s, 0x5f);                                    // pop rdi (dst)
            put1(s, 0xf3); put1(s, 0xa4);                     // rep movsb
            put1(s, 0x6a); put1(s, 0x00);
            return;
        }
        if (h == keccak256("$write")) { emitSyscall(a, n, s, 0x02000004); return; }
        if (h == keccak256("$socket")) { emitSyscall(a, n, s, 0x02000061); return; }
        if (h == keccak256("$bind")) { emitSyscall(a, n, s, 0x02000068); return; }
        if (h == keccak256("$listen")) { emitSyscall(a, n, s, 0x0200006a); return; }
        if (h == keccak256("$accept")) { emitSyscall(a, n, s, 0x0200001e); return; }
        if (h == keccak256("$fcntl")) { emitSyscall(a, n, s, 0x0200005c); return; }
        if (h == keccak256("$gettimeofday")) { emitSyscall(a, n, s, 0x02000074); return; }
        if (h == keccak256("$select")) { emitSelect(a, n, s); return; }
        if (h == keccak256("$print")) { emitNulPrint(a, n, s, false); return; }
        if (h == keccak256("$println")) { emitNulPrint(a, n, s, true); return; }
        if (h == keccak256("$read")) { emitSyscall(a, n, s, 0x02000003); return; }
        if (h == keccak256("$open")) { emitSyscall(a, n, s, 0x02000005); return; }
        if (h == keccak256("$close")) { emitSyscall(a, n, s, 0x02000006); return; }
        if (h == keccak256("$exit")) {
            emitSyscall(a, n, s, 0x02000001);
            put1(s, 0x0f); put1(s, 0x0b); // unreachable
            return;
        }

        if (h == keccak256("$alloc")) {
            if (nargs > 0) {
                emitExpr(a, a.slots[n.b].kids[0], s);
                put1(s, 0x58);
            } else {
                put1(s, 0x31); put1(s, 0xc0);
            }
            emitCallAlloc(s);
            put1(s, 0x50);
            return;
        }

        if (h == keccak256("$add_wrap") || h == keccak256("$sub_wrap") ||
            h == keccak256("$mul_wrap"))
        {
            if (nargs < 2) { put1(s, 0x6a); put1(s, 0x00); return; }
            emitExpr(a, a.slots[n.b].kids[0], s);
            emitExpr(a, a.slots[n.b].kids[1], s);
            put1(s, 0x5b); // pop rbx (rhs)
            put1(s, 0x58); // pop rax (lhs)
            if (h == keccak256("$mul_wrap")) {
                put1(s, 0x48); put1(s, 0x0f); put1(s, 0xaf); put1(s, 0xc3);
            } else if (h == keccak256("$sub_wrap")) {
                put1(s, 0x48); put1(s, 0x29); put1(s, 0xd8);
            } else {
                put1(s, 0x48); put1(s, 0x01); put1(s, 0xd8);
            }
            put1(s, 0x50);
            return;
        }

        if (h == keccak256("$len")) {
            if (nargs > 0) emitExpr(a, a.slots[n.b].kids[0], s);
            else { put1(s, 0x6a); put1(s, 0x00); }
            put1(s, 0x58);
            put1(s, 0x48); put1(s, 0x8b); put1(s, 0x00);
            emitViewLen(s);
            put1(s, 0x50);
            return;
        }

        if (h == keccak256("$push")) {
            if (nargs < 2) { put1(s, 0x6a); put1(s, 0x00); return; }
            emitExpr(a, a.slots[n.b].kids[0], s); // array or view
            emitExpr(a, a.slots[n.b].kids[1], s); // value
            put1(s, 0x58);                                    // pop rax (value)
            put1(s, 0x5b);                                    // pop rbx (array)
            put1(s, 0x53);                                    // push array
            put1(s, 0x50);                                    // push value

            // Flatten a view to (root, start, len); normal arrays use start 0.
            put1(s, 0x48); put1(s, 0x8b); put1(s, 0x0b);      // rcx = len/tag
            put1(s, 0x31); put1(s, 0xd2);                     // xor edx,edx
            put1(s, 0x48); put1(s, 0x85); put1(s, 0xc9);      // test rcx,rcx
            put1(s, 0x0f); put1(s, 0x89);                     // jns normal
            uint32 normalSite = s.off;
            emit32(s.code, s.off, 0);
            s.off += 4;
            put1(s, 0x48); put1(s, 0x8b); put1(s, 0x53); put1(s, 0x10); // rdx=start
            put1(s, 0x48); put1(s, 0x8b); put1(s, 0x5b); put1(s, 0x08); // rbx=root
            put1(s, 0x48); put1(s, 0xf7); put1(s, 0xd1);      // not rcx
            patchRel(s, normalSite, s.off);

            put1(s, 0x53);                                    // push root
            put1(s, 0x51);                                    // push len
            put1(s, 0x52);                                    // push start
            put1(s, 0x48); put1(s, 0x8d); put1(s, 0x04); put1(s, 0xcd);
            emit32(s.code, s.off, 16);                        // lea rax,[rcx*8+16]
            s.off += 4;
            emitCallAlloc(s);                                 // rax = new array
            put1(s, 0x5a);                                    // pop rdx (start)
            put1(s, 0x59);                                    // pop rcx (len)
            put1(s, 0x5b);                                    // pop rbx (root)
            put1(s, 0x48); put1(s, 0x8d); put1(s, 0x5c); put1(s, 0xd3); put1(s, 0x08);
            // rbx = &root[start]
            put1(s, 0x45); put1(s, 0x31); put1(s, 0xc0);      // xor r8d,r8d
            uint32 copyStart = s.off;
            put1(s, 0x49); put1(s, 0x39); put1(s, 0xc8);      // cmp r8,rcx
            put1(s, 0x0f); put1(s, 0x8d);
            uint32 doneSite = s.off;
            emit32(s.code, s.off, 0);
            s.off += 4;
            put1(s, 0x4e); put1(s, 0x8b); put1(s, 0x0c); put1(s, 0xc3);
            put1(s, 0x4e); put1(s, 0x89); put1(s, 0x4c); put1(s, 0xc0); put1(s, 0x08);
            put1(s, 0x49); put1(s, 0xff); put1(s, 0xc0);      // inc r8
            put1(s, 0xe9);
            emit32(s.code, s.off, uint32(int32(copyStart) - int32(s.off) - 4));
            s.off += 4;
            uint32 done = s.off;
            emit32(s.code, doneSite, uint32(int32(done) - int32(doneSite) - 4));
            put1(s, 0x4c); put1(s, 0x8d); put1(s, 0x49); put1(s, 0x01); // r9=len+1
            put1(s, 0x4c); put1(s, 0x89); put1(s, 0x08);      // new[0]=len+1
            put1(s, 0x4c); put1(s, 0x8b); put1(s, 0x0c); put1(s, 0x24); // r9=[rsp]
            put1(s, 0x4c); put1(s, 0x89); put1(s, 0x4c); put1(s, 0xc8); put1(s, 0x08);
            put1(s, 0x48); put1(s, 0x83); put1(s, 0xc4); put1(s, 0x10); // add rsp,16
            put1(s, 0x50);
            return;
        }

        // Unknown intrinsic: evaluate arguments, yield zero.
        for (uint i = nargs; i > 0; i--) {
            emitExpr(a, a.slots[n.b].kids[i - 1], s);
            put1(s, 0x58);
        }
        put1(s, 0x6a); put1(s, 0x00);
    }

    function emitCallHash(
        Arena memory a, EmitState memory s, uint32 h, uint32 words
    ) internal pure {
        put1(s, 0xe8);
        recordFixup(s, uint32(s.off), h, 2);
        emit32(s.code, s.off, 0);
        s.off += 4;
        if (words > 0) {
            put1(s, 0x48); put1(s, 0x81); put1(s, 0xc4); // add rsp, 8*words
            emit32(s.code, s.off, words * 8);
            s.off += 4;
        }
        put1(s, 0x50); // push rax

        // Outside a rescue, a raised error aborts the current function after
        // running its cleanups. The rescue expression suppresses this check.
        if (s.suppress != 0) return;
        emitErrorLoadBx(s);
        put1(s, 0x48); put1(s, 0x85); put1(s, 0xdb); // test rbx,rbx
        put1(s, 0x0f); put1(s, 0x84);                // jz ok
        uint32 okSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x58); // discard the value
        emitCleanups(a, s, 0, true);
        put1(s, 0xc9); put1(s, 0xc3); // leave; ret
        patchRel(s, okSite, s.off);
    }

    function emitCall(Arena memory a, Node memory n, EmitState memory s) internal pure {
        Node memory callee = a.slots[n.a];
        if (callee.kind == NodeKind.Name && isDollar(callee.text)) {
            emitIntrinsic(a, callee.text, n, s);
            return;
        }

        uint32 nargs = uint32(a.slots[n.b].kids.length);

        if (callee.kind == NodeKind.Index) {
            // `f[int](args)` — type arguments erase; call the base function.
            for (uint i = nargs; i > 0; i--) {
                emitExpr(a, a.slots[n.b].kids[i - 1], s);
            }
            emitCallHash(a, s, nameHash(baseName(a, callee.a)), nargs);
            return;
        }

        if (callee.kind == NodeKind.Member) {
            string memory recvName = baseName(a, callee.a);
            if (bytes(recvName).length > 0 && !isBound(s, recvName)) {
                (, uint32 ei, bool isEnum) = enumIndex(s, recvName);
                if (isEnum) {
                    (uint32 tagId, uint32 tagFields, bool isTag) =
                        tagInEnum(s, ei, callee.text);
                    if (isTag) {
                        emitEnumConstruct(a, n, tagId, tagFields, s);
                        return;
                    }
                }

                (, bool classNamed) = structIndex(s, recvName);
                if (classNamed) {
                    // `Owner.method(args)` — a class-level function.
                    for (uint i = nargs; i > 0; i--) {
                        emitExpr(a, a.slots[n.b].kids[i - 1], s);
                    }
                    emitCallHash(
                        a,
                        s,
                        nameHash(string.concat(recvName, ".", callee.text)),
                        nargs
                    );
                    return;
                }
            }

            uint32 key = inferTypeKey(a, s, callee.a);
            if (key != 0 && (key & 0x80000000) == 0 && key <= s.nStruct) {
                // `value.method(args)` — pass the receiver as the first word.
                for (uint i = nargs; i > 0; i--) {
                    emitExpr(a, a.slots[n.b].kids[i - 1], s);
                }
                emitPointer(a, callee.a, s);
                emitCallHash(
                    a,
                    s,
                    nameHash(string.concat(s.structRawNames[key - 1], ".", callee.text)),
                    nargs + 1
                );
                return;
            }
        }

        for (uint i = nargs; i > 0; i--) {
            emitExpr(a, a.slots[n.b].kids[i - 1], s);
        }
        uint32 h = callee.kind == NodeKind.Name || callee.kind == NodeKind.Member
            ? nameHash(callee.text)
            : 0;
        emitCallHash(a, s, h, nargs);
    }

    /// Like emitExpr, but a dereference is not performed: the value is already
    /// the pointer we want to index into.
    function emitPointer(Arena memory a, uint32 id, EmitState memory s) internal pure {
        if (id != AstLib.NIL && id < a.count) {
            Node memory n = a.slots[id];
            if (n.kind == NodeKind.Unary && keccak256(bytes(n.text)) == keccak256("*")) {
                emitExpr(a, n.a, s);
                return;
            }
        }
        emitExpr(a, id, s);
    }

    function emitAddr(Arena memory a, uint32 id, EmitState memory s) internal pure {
        if (id == AstLib.NIL || id >= a.count) {
            put1(s, 0x6a); put1(s, 0x00);
            return;
        }
        Node memory n = a.slots[id];

        if (n.kind == NodeKind.Name) {
            (int32 disp, bool found) = lookup(s, n.text);
            if (found) {
                put1(s, 0x48); put1(s, 0x8d); put1(s, 0x85); // lea rax,[rbp+disp32]
                emit32(s.code, s.off, uint32(disp));
                s.off += 4;
            } else {
                uint32 vi = varIndex(s, n.text);
                put1(s, 0x48); put1(s, 0x8d); put1(s, 0x05); // lea rax,[rip+disp]
                recordFixup(s, uint32(s.off), 0x80000000 | vi, 1);
                emit32(s.code, s.off, 0);
                s.off += 4;
            }
            return;
        }
        if (n.kind == NodeKind.Member) {
            uint32 key = inferTypeKey(a, s, n.a);
            (uint32 off, , bool found) = lookupField(s, key, n.text);
            if (!found) off = 0;
            emitPointer(a, n.a, s);
            put1(s, 0x48); put1(s, 0x05); // add rax, imm32
            emit32(s.code, s.off, off);
            s.off += 4;
            return;
        }
        if (n.kind == NodeKind.Unary && keccak256(bytes(n.text)) == keccak256("*")) {
            emitExpr(a, n.a, s); // &*p == p
            return;
        }
        // Aggregate literals are already heap pointers; `&[...]` yields that.
        if (n.kind == NodeKind.ArrayLit || n.kind == NodeKind.StructLit) {
            emitExpr(a, id, s);
            return;
        }
        // Not addressable in the bootstrap: produce a null pointer.
        put1(s, 0x6a); put1(s, 0x00);
    }

    function emitEnumTag(EmitState memory s, uint32 tagId) internal pure {
        emitAllocCall(s, 8);
        put1(s, 0x48); put1(s, 0xc7); put1(s, 0x00); // mov qword [rax], tag
        emit32(s.code, s.off, tagId);
        s.off += 4;
        put1(s, 0x50);
    }

    /// Enum records are `[tag, payload0, payload1, ...]`. Construction is
    /// positional: `Token.Ident("abc")` stores the tag and then each argument.
    function emitEnumConstruct(
        Arena memory a, Node memory n, uint32 tagId, uint32 fields, EmitState memory s
    ) internal pure {
        uint32 nargs = uint32(a.slots[n.b].kids.length);
        uint32 words = 1 + (nargs > fields ? nargs : fields);

        emitAllocCall(s, words * 8);
        for (uint j = 1; j < words; j++) {
            put1(s, 0x48); put1(s, 0xc7); put1(s, 0x80); // mov qword [rax+off], 0
            emit32(s.code, s.off, uint32(j * 8));
            s.off += 4;
            put1(s, 0x00); put1(s, 0x00); put1(s, 0x00); put1(s, 0x00);
        }
        put1(s, 0x48); put1(s, 0xc7); put1(s, 0x00); // mov qword [rax], tag
        emit32(s.code, s.off, tagId);
        s.off += 4;
        put1(s, 0x50);

        for (uint j = 0; j < nargs; j++) {
            emitExpr(a, a.slots[n.b].kids[j], s);
            put1(s, 0x58);                                   // pop rax (value)
            put1(s, 0x48); put1(s, 0x8b); put1(s, 0x1c); put1(s, 0x24); // rbx=[rsp]
            put1(s, 0x48); put1(s, 0x89); put1(s, 0x83);     // [rbx+8+8j] = rax
            emit32(s.code, s.off, uint32(8 + j * 8));
            s.off += 4;
        }

        put1(s, 0x58); // pop pointer
        put1(s, 0x50);
    }

    function emitStructLit(Arena memory a, Node memory n, EmitState memory s) internal pure {
        (uint32 idx, bool known) = structIndex(s, n.text);
        uint32 typeKey = known ? idx + 1 : 0;
        uint32 nfields = known ? s.structNFields[idx] : uint32(n.kids.length);

        emitAllocCall(s, nfields * 8);

        // Fresh allocations from mmap are zeroed, but chunks are reused.
        for (uint j = 0; j < nfields; j++) {
            put1(s, 0x48); put1(s, 0xc7); put1(s, 0x80); // mov qword [rax+off], 0
            emit32(s.code, s.off, uint32(j * 8));
            s.off += 4;
            put1(s, 0x00); put1(s, 0x00); put1(s, 0x00); put1(s, 0x00);
        }
        put1(s, 0x50); // save the pointer

        for (uint j = 0; j < n.kids.length; j++) {
            Node memory f = a.slots[n.kids[j]];
            (uint32 off, , bool found) = lookupField(s, typeKey, f.text);
            if (!found) off = uint32(j * 8);

            emitExpr(a, f.a, s);
            put1(s, 0x58);                                   // pop rax (value)
            put1(s, 0x48); put1(s, 0x8b); put1(s, 0x1c); put1(s, 0x24); // rbx=[rsp]
            put1(s, 0x48); put1(s, 0x89); put1(s, 0x83);     // [rbx+off] = rax
            emit32(s.code, s.off, off);
            s.off += 4;
        }

        put1(s, 0x58); // pop the pointer
        put1(s, 0x50); // and leave it as the expression value
    }

    function emitArrayLit(Arena memory a, Node memory n, EmitState memory s) internal pure {
        uint32 count = uint32(n.kids.length);
        emitAllocCall(s, (count + 1) * 8);

        put1(s, 0x48); put1(s, 0xc7); put1(s, 0x00);         // mov qword [rax], count
        emit32(s.code, s.off, count);
        s.off += 4;
        put1(s, 0x50);                                       // save pointer

        for (uint j = 0; j < n.kids.length; j++) {
            emitExpr(a, n.kids[j], s);
            put1(s, 0x58);                                   // pop rax (value)
            put1(s, 0x48); put1(s, 0x8b); put1(s, 0x1c); put1(s, 0x24); // rbx=[rsp]
            put1(s, 0x48); put1(s, 0x89); put1(s, 0x83);     // [rbx+8+8j] = rax
            emit32(s.code, s.off, uint32(8 + j * 8));
            s.off += 4;
        }

        put1(s, 0x58); // pop pointer
        put1(s, 0x50);
    }

    /// Views: [~len, root, start].
    function emitSliceView(
        Arena memory a, Node memory n, Node memory range, EmitState memory s
    ) internal pure {
        emitExpr(a, n.a, s);      // container
        emitExpr(a, range.a, s);  // start
        emitExpr(a, range.b, s);  // end
        put1(s, 0x59);            // rcx = end
        put1(s, 0x5a);            // rdx = start
        put1(s, 0x5b);            // rbx = container

        // Bounds: 0 <= start <= end <= len. Views store ~len in word 0.
        put1(s, 0x4c); put1(s, 0x8b); put1(s, 0x0b);             // mov r9,[rbx]
        put1(s, 0x4d); put1(s, 0x85); put1(s, 0xc9);             // test r9,r9
        put1(s, 0x0f); put1(s, 0x89);                            // jns have_len
        uint32 lenSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x49); put1(s, 0xf7); put1(s, 0xd1);             // not r9 (len)
        patchRel(s, lenSite, s.off);
        put1(s, 0x4c); put1(s, 0x39); put1(s, 0xca);             // cmp rdx,r9
        put1(s, 0x0f); put1(s, 0x86);                            // jbe ok1
        uint32 ok1 = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x0f); put1(s, 0x0b);                            // ud2 (trap)
        patchRel(s, ok1, s.off);
        put1(s, 0x4c); put1(s, 0x39); put1(s, 0xc9);             // cmp rcx,r9
        put1(s, 0x0f); put1(s, 0x86);                            // jbe ok2
        uint32 ok2 = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x0f); put1(s, 0x0b);                            // ud2 (trap)
        patchRel(s, ok2, s.off);
        put1(s, 0x48); put1(s, 0x39); put1(s, 0xca);             // cmp rdx,rcx
        put1(s, 0x0f); put1(s, 0x86);                            // jbe ok3
        uint32 ok3 = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x0f); put1(s, 0x0b);                            // ud2 (trap)
        patchRel(s, ok3, s.off);

        // Flatten nested views so every view points at a normal array.
        put1(s, 0x4c); put1(s, 0x8b); put1(s, 0x03);             // mov r8,[rbx]
        put1(s, 0x4d); put1(s, 0x85); put1(s, 0xc0);             // test r8,r8
        put1(s, 0x0f); put1(s, 0x89);                            // jns flat
        uint32 flatSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x4c); put1(s, 0x8b); put1(s, 0x43); put1(s, 0x10); // r8=[rbx+16]
        put1(s, 0x4c); put1(s, 0x01); put1(s, 0xc2);             // add rdx,r8
        put1(s, 0x4c); put1(s, 0x01); put1(s, 0xc1);             // add rcx,r8
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x5b); put1(s, 0x08); // rbx=[rbx+8]
        patchRel(s, flatSite, s.off);

        put1(s, 0x48); put1(s, 0x29); put1(s, 0xd1);             // len = end-start
        put1(s, 0x48); put1(s, 0xf7); put1(s, 0xd1);             // rcx = ~len
        put1(s, 0x51);                                           // push len
        put1(s, 0x52);                                           // push start
        put1(s, 0x53);                                           // push root
        emitAllocCall(s, 24);
        put1(s, 0x5b);                                           // rbx = root
        put1(s, 0x5a);                                           // rdx = start
        put1(s, 0x59);                                           // rcx = ~len
        put1(s, 0x48); put1(s, 0x89); put1(s, 0x08);             // [rax] = ~len
        put1(s, 0x48); put1(s, 0x89); put1(s, 0x58); put1(s, 0x08); // [rax+8]=root
        put1(s, 0x48); put1(s, 0x89); put1(s, 0x50); put1(s, 0x10); // [rax+16]=start
        put1(s, 0x50);
    }

    function isContainer(Arena memory a, EmitState memory s, uint32 id) internal pure returns (bool) {
        return (inferTypeKey(a, s, id) & 0x80000000) != 0;
    }

    /// rax = container, rbx = index. Turn a view into (root, root index).
    /// With checked=true, out-of-range indexes trap (ud2) on both paths.
    function emitViewIndex(EmitState memory s, bool checked) internal pure {
        if (checked) {
            emitViewIndexChecked(s);
            return;
        }
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x10);             // mov rdx,[rax]
        put1(s, 0x48); put1(s, 0x85); put1(s, 0xd2);             // test rdx,rdx
        put1(s, 0x0f); put1(s, 0x89);                            // jns normal
        uint32 normalSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x50); put1(s, 0x10); // rdx=[rax+16]
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x40); put1(s, 0x08); // rax=[rax+8]
        put1(s, 0x48); put1(s, 0x01); put1(s, 0xd3);             // add rbx,rdx
        patchRel(s, normalSite, s.off);
    }

    function emitViewIndexChecked(EmitState memory s) internal pure {
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x10);             // mov rdx,[rax]
        put1(s, 0x48); put1(s, 0x85); put1(s, 0xd2);             // test rdx,rdx
        put1(s, 0x0f); put1(s, 0x89);                            // jns normal
        uint32 normalSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x48); put1(s, 0x89); put1(s, 0xd1);             // mov rcx,rdx (~len)
        put1(s, 0x48); put1(s, 0xf7); put1(s, 0xd1);             // not rcx (len)
        put1(s, 0x48); put1(s, 0x39); put1(s, 0xcb);             // cmp rbx,rcx
        put1(s, 0x0f); put1(s, 0x82);                            // jb view_ok
        uint32 vokSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x0f); put1(s, 0x0b);                            // ud2 (trap)
        patchRel(s, vokSite, s.off);
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x50); put1(s, 0x10); // rdx=[rax+16]
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x40); put1(s, 0x08); // rax=[rax+8]
        put1(s, 0x48); put1(s, 0x01); put1(s, 0xd3);             // add rbx,rdx
        put1(s, 0xe9);                                           // jmp end
        uint32 endSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        patchRel(s, normalSite, s.off);
        put1(s, 0x48); put1(s, 0x39); put1(s, 0xd3);             // cmp rbx,rdx
        put1(s, 0x0f); put1(s, 0x82);                            // jb ok
        uint32 nokSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x0f); put1(s, 0x0b);                            // ud2 (trap)
        patchRel(s, nokSite, s.off);
        patchRel(s, endSite, s.off);
    }

    /// rcx = container, rbx = index, rax is preserved for the store.
    function emitViewStoreIndex(EmitState memory s, bool checked) internal pure {
        if (checked) {
            emitViewStoreIndexChecked(s);
            return;
        }
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x11);             // mov rdx,[rcx]
        put1(s, 0x48); put1(s, 0x85); put1(s, 0xd2);             // test rdx,rdx
        put1(s, 0x0f); put1(s, 0x89);                            // jns normal
        uint32 normalSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x51); put1(s, 0x10); // rdx=[rcx+16]
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x49); put1(s, 0x08); // rcx=[rcx+8]
        put1(s, 0x48); put1(s, 0x01); put1(s, 0xd3);             // add rbx,rdx
        patchRel(s, normalSite, s.off);
    }

    function emitViewStoreIndexChecked(EmitState memory s) internal pure {
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x11);             // mov rdx,[rcx]
        put1(s, 0x48); put1(s, 0x85); put1(s, 0xd2);             // test rdx,rdx
        put1(s, 0x0f); put1(s, 0x89);                            // jns normal
        uint32 normalSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x4c); put1(s, 0x89); put1(s, 0xd0);             // mov r8,rdx (~len)
        put1(s, 0x49); put1(s, 0xf7); put1(s, 0xd0);             // not r8 (len)
        put1(s, 0x4c); put1(s, 0x39); put1(s, 0xcb);             // cmp rbx,r8
        put1(s, 0x0f); put1(s, 0x82);                            // jb view_ok
        uint32 vokSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x0f); put1(s, 0x0b);                            // ud2 (trap)
        patchRel(s, vokSite, s.off);
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x51); put1(s, 0x10); // rdx=[rcx+16]
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x49); put1(s, 0x08); // rcx=[rcx+8]
        put1(s, 0x48); put1(s, 0x01); put1(s, 0xd3);             // add rbx,rdx
        put1(s, 0xe9);                                           // jmp end
        uint32 endSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        patchRel(s, normalSite, s.off);
        put1(s, 0x48); put1(s, 0x39); put1(s, 0xd3);             // cmp rbx,rdx
        put1(s, 0x0f); put1(s, 0x82);                            // jb ok
        uint32 nokSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x0f); put1(s, 0x0b);                            // ud2 (trap)
        patchRel(s, nokSite, s.off);
        patchRel(s, endSite, s.off);
    }

    /// The length word in rax: normal arrays store `len`, views store `~len`.
    function emitViewLen(EmitState memory s) internal pure {
        put1(s, 0x48); put1(s, 0x85); put1(s, 0xc0);             // test rax,rax
        put1(s, 0x0f); put1(s, 0x89);                            // jns done
        uint32 doneSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x48); put1(s, 0xf7); put1(s, 0xd0);             // not rax
        patchRel(s, doneSite, s.off);
    }

    function emitMember(Arena memory a, Node memory n, EmitState memory s) internal pure {
        uint32 key = inferTypeKey(a, s, n.a);
        bool container = (key & 0x80000000) != 0;

        if (keccak256(bytes(n.text)) == keccak256("len") &&
            (container || (key & 0x7FFFFFFF) == 0))
        {
            emitPointer(a, n.a, s);
            put1(s, 0x58);                                   // pop rax
            put1(s, 0x48); put1(s, 0x8b); put1(s, 0x00);     // mov rax,[rax]
            emitViewLen(s);
            put1(s, 0x50);
            return;
        }

        (uint32 off, , bool found) = lookupField(s, container ? 0 : key, n.text);
        if (!found) off = 0;

        emitPointer(a, n.a, s);
        put1(s, 0x58);                                       // pop rax (object)
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x80);         // mov rax,[rax+off]
        emit32(s.code, s.off, off);
        s.off += 4;
        put1(s, 0x50);
    }

    // ---- statements ----------------------------------------------------------

    function emitStmt(Arena memory a, uint32 id, EmitState memory s) internal pure {
        if (id == AstLib.NIL || id >= a.count) return;
        Node memory n = a.slots[id];

        if (n.kind == NodeKind.Block) {
            emitBlock(a, n, s);
            return;
        }

        if (n.kind == NodeKind.AfterStmt) {
            s.cleanupNodes[s.nCleanup++] = id;
            return;
        }

        if (n.kind == NodeKind.LetStmt) {
            if (n.b != AstLib.NIL) emitExpr(a, n.b, s);
            put1(s, 0x58); // pop rax
            uint32 slot = s.localSlots++;
            int32 disp = -int32(8 * (slot + 1));
            put1(s, 0x48); put1(s, 0x89); put1(s, 0x85); // mov [rbp+disp], rax
            emit32(s.code, s.off, uint32(disp));
            s.off += 4;
            uint32 typeKey = n.a != AstLib.NIL
                ? typeKeyOf(a, s, n.a)
                : inferTypeKey(a, s, n.b);
            bind(s, n.text, disp, typeKey);
            return;
        }

        if (n.kind == NodeKind.AssignStmt) {
            emitAssign(a, n, s);
            return;
        }

        if (n.kind == NodeKind.ReturnStmt) {
            emitReturn(a, n, s);
            return;
        }

        if (n.kind == NodeKind.ExprStmt) {
            emitExpr(a, n.a, s);
            put1(s, 0x58);
            return;
        }

        if (n.kind == NodeKind.IfStmt) {
            emitIf(a, n, s);
            return;
        }

        if (n.kind == NodeKind.WhileStmt) {
            emitWhile(a, n, s);
            return;
        }

        if (n.kind == NodeKind.DoStmt) {
            emitDoWhile(a, n, s);
            return;
        }

        if (n.kind == NodeKind.ForStmt) {
            emitFor(a, n, s);
            return;
        }

        if (n.kind == NodeKind.LoopStmt) {
            emitLoop(a, n, s);
            return;
        }

        if (n.kind == NodeKind.MatchStmt) {
            emitMatch(a, n, s);
            return;
        }

        if (n.kind == NodeKind.BreakStmt) {
            emitBreak(a, s);
            return;
        }

        if (n.kind == NodeKind.ContinueStmt) {
            emitContinue(a, s);
            return;
        }

        if (n.kind == NodeKind.RaiseStmt) {
            emitRaise(a, n, s);
            return;
        }

        // Unsupported statement kind: trap.
        put1(s, 0x0f); put1(s, 0x0b);
    }

    function emitBlock(Arena memory a, Node memory n, EmitState memory s) internal pure {
        uint32 mark = s.nlocal;
        uint32 cleanupMark = s.nCleanup;
        for (uint i = 0; i < n.kids.length; i++) emitNode(a, n.kids[i], s);
        emitCleanups(a, s, cleanupMark, false);
        s.nCleanup = cleanupMark;
        s.nlocal = mark;
    }

    function emitReturn(Arena memory a, Node memory n, EmitState memory s) internal pure {
        if (n.a == AstLib.NIL) {
            put1(s, 0x6a); put1(s, 0x00);
        } else {
            emitExpr(a, n.a, s);
        }
        put1(s, 0x58); // pop rax
        put1(s, 0x50); // save return value across cleanups
        emitCleanups(a, s, 0, false);
        put1(s, 0x58); // restore return value
        put1(s, 0xc9); put1(s, 0xc3); // leave; ret
    }

    function emitRaise(Arena memory a, Node memory n, EmitState memory s) internal pure {
        emitExpr(a, n.a, s);
        put1(s, 0x58); // pop error code
        put1(s, 0x50); // save across cleanups
        emitCleanups(a, s, 0, true);
        put1(s, 0x58);
        emitErrorStoreAx(s);
        put1(s, 0xc9); put1(s, 0xc3); // leave; ret
    }

    /// Run registered `after` statements in reverse order. `includeErr` adds
    /// `after_err` entries, which only run on a raise/propagation path.
    function emitCleanups(
        Arena memory a, EmitState memory s, uint32 from, bool includeErr
    ) internal pure {
        uint32 depth = s.suppress;
        s.suppress = depth + 1;
        for (uint i = s.nCleanup; i > from; i--) {
            Node memory c = a.slots[s.cleanupNodes[i - 1]];
            if (c.a == AstLib.NIL) continue;
            if (!includeErr && !nameEq(c.text, "after")) continue;
            emitExpr(a, c.a, s);
            put1(s, 0x58);
        }
        s.suppress = depth;
    }

    function emitErrorLoadBx(EmitState memory s) internal pure {
        ripLoad(s, 0x1d, s.errVar); // mov rbx, [rip+__err]
    }

    function emitErrorStoreAx(EmitState memory s) internal pure {
        ripStore(s, 0x05, s.errVar); // mov [rip+__err], rax
    }

    function emitErrorClear(EmitState memory s) internal pure {
        put1(s, 0x31); put1(s, 0xc0); // xor eax,eax
        ripStore(s, 0x05, s.errVar);
    }

    // ---- loops and jumps -----------------------------------------------------

    /// Emit `jmp rel32` and return the offset of the rel32 field.
    function emitJump(EmitState memory s) internal pure returns (uint32 site) {
        put1(s, 0xe9);
        site = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
    }

    function patchRel(EmitState memory s, uint32 site, uint32 target) internal pure {
        emit32(s.code, site, uint32(int32(target) - int32(site) - 4));
    }

    /// Patch every recorded site in [from, to) to jump to `target`.
    function patchSites(
        EmitState memory s, uint32[] memory sites, uint32 from, uint32 to, uint32 target
    ) internal pure {
        for (uint i = from; i < to; i++) {
            uint32 site = sites[i];
            emit32(s.code, site, uint32(int32(target) - int32(site + 4)));
        }
    }

    function emitBreak(Arena memory a, EmitState memory s) internal pure {
        if (s.nLoop == 0) {
            put1(s, 0x0f); put1(s, 0x0b); // break outside a loop
            return;
        }
        emitLoopCleanups(a, s);
        s.breakSites[s.nBreak++] = emitJump(s);
    }

    function emitContinue(Arena memory a, EmitState memory s) internal pure {
        if (s.nLoop == 0) {
            put1(s, 0x0f); put1(s, 0x0b); // continue outside a loop
            return;
        }
        emitLoopCleanups(a, s);
        s.contSites[s.nCont++] = emitJump(s);
    }

    /// Run `after` cleanups for scopes exited by break/continue, but stop at
    /// the innermost loop so outer scopes stay armed.
    function emitLoopCleanups(Arena memory a, EmitState memory s) internal pure {
        emitCleanups(a, s, s.loopCleanupMarks[s.nLoop - 1], false);
    }

    function enterLoop(EmitState memory s) internal pure {
        s.breakMarks[s.nLoop] = s.nBreak;
        s.contMarks[s.nLoop] = s.nCont;
        s.loopCleanupMarks[s.nLoop] = s.nCleanup;
        s.nLoop++;
    }

    function leaveLoop(EmitState memory s, uint32 breakTarget, uint32 contTarget) internal pure {
        s.nLoop--;
        uint32 bm = s.breakMarks[s.nLoop];
        uint32 cm = s.contMarks[s.nLoop];
        patchSites(s, s.breakSites, bm, s.nBreak, breakTarget);
        patchSites(s, s.contSites, cm, s.nCont, contTarget);
        s.nBreak = bm;
        s.nCont = cm;
    }

    function baseOp(bytes32 op) internal pure returns (bytes32) {
        if (op == keccak256("+=")) return keccak256("+");
        if (op == keccak256("-=")) return keccak256("-");
        if (op == keccak256("*=")) return keccak256("*");
        if (op == keccak256("/=")) return keccak256("/");
        if (op == keccak256("&=")) return keccak256("&");
        if (op == keccak256("|=")) return keccak256("|");
        if (op == keccak256("^=")) return keccak256("^");
        if (op == keccak256("<<=")) return keccak256("<<");
        if (op == keccak256(">>=")) return keccak256(">>");
        return keccak256("%");
    }

    function emitAssign(Arena memory a, Node memory n, EmitState memory s) internal pure {
        bytes32 op = keccak256(bytes(n.text));
        bool plain = op == keccak256("=");
        Node memory l = a.slots[n.a];

        if (l.kind == NodeKind.Name) {
            if (plain) {
                emitExpr(a, n.b, s);
                put1(s, 0x58);
            } else {
                loadName(s, l.text);
                put1(s, 0x50);
                emitExpr(a, n.b, s);
                put1(s, 0x5b); put1(s, 0x58);
                emitBinOp(s, baseOp(op));
            }
            storeName(s, l.text);
            return;
        }

        if (l.kind == NodeKind.Member) {
            uint32 key = inferTypeKey(a, s, l.a);
            (uint32 off, , bool found) = lookupField(s, key, l.text);
            if (!found) off = 0;

            emitPointer(a, l.a, s); // object pointer
            if (plain) {
                emitExpr(a, n.b, s);
                put1(s, 0x58);                                   // pop rax (value)
            } else {
                emitPointer(a, l.a, s);
                put1(s, 0x58);                                   // pop rax (object)
                put1(s, 0x48); put1(s, 0x8b); put1(s, 0x80);     // load current
                emit32(s.code, s.off, off);
                s.off += 4;
                put1(s, 0x50);
                emitExpr(a, n.b, s);
                put1(s, 0x5b); put1(s, 0x58);
                emitBinOp(s, baseOp(op));
            }
            put1(s, 0x5b);                                       // pop rbx (object)
            put1(s, 0x48); put1(s, 0x89); put1(s, 0x83);         // [rbx+off] = rax
            emit32(s.code, s.off, off);
            s.off += 4;
            return;
        }

        if (l.kind == NodeKind.Index) {
            Node memory range = a.slots[l.b];
            if (range.kind == NodeKind.Binary &&
                keccak256(bytes(range.text)) == keccak256(".."))
            {
                // Slices are views, not assignable targets.
                emitExpr(a, n.b, s);
                put1(s, 0x58);
                return;
            }
            emitExpr(a, l.a, s); // base
            emitExpr(a, l.b, s); // index
            if (plain) {
                emitExpr(a, n.b, s);
                put1(s, 0x58);                                   // pop rax (value)
            } else {
                emitExpr(a, l.a, s);
                emitExpr(a, l.b, s);
                put1(s, 0x5b); put1(s, 0x58);                    // index, base
                emitViewIndex(s, isContainer(a, s, l.a));
                put1(s, 0x48); put1(s, 0x8b); put1(s, 0x44); put1(s, 0xd8); put1(s, 0x08);
                put1(s, 0x50);                                   // load current
                emitExpr(a, n.b, s);
                put1(s, 0x5b); put1(s, 0x58);
                emitBinOp(s, baseOp(op));
            }
            put1(s, 0x5b);                                       // pop rbx (index)
            put1(s, 0x59);                                       // pop rcx (base)
            emitViewStoreIndex(s, isContainer(a, s, l.a));
            put1(s, 0x48); put1(s, 0x89); put1(s, 0x44); put1(s, 0xd9); put1(s, 0x08);
            return;
        }

        // Unsupported assignment target: evaluate for side effects only.
        emitExpr(a, n.b, s);
        put1(s, 0x58);
    }

    function emitIf(Arena memory a, Node memory n, EmitState memory s) internal pure {
        emitExpr(a, n.a, s);
        put1(s, 0x58);
        put1(s, 0x48); put1(s, 0x85); put1(s, 0xc0); // test rax, rax
        put1(s, 0x0f); put1(s, 0x84);
        uint32 jzOff = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;

        emitNode(a, n.b, s);

        if (n.c != AstLib.NIL) {
            put1(s, 0xe9);
            uint32 jmpOff = s.off;
            emit32(s.code, s.off, 0);
            s.off += 4;
            uint32 elseOff = s.off;
            emit32(s.code, jzOff, uint32(int32(elseOff) - int32(jzOff) - 4));
            emitNode(a, n.c, s);
            emit32(s.code, jmpOff, uint32(int32(s.off) - int32(jmpOff) - 4));
        } else {
            emit32(s.code, jzOff, uint32(int32(s.off) - int32(jzOff) - 4));
        }
    }

    /// match: compare tag word 0 per arm.
    function emitMatch(Arena memory a, Node memory n, EmitState memory s) internal pure {
        uint32 subjSlot = s.localSlots++;
        int32 subjDisp = -int32(8 * (subjSlot + 1));
        emitExpr(a, n.a, s);
        put1(s, 0x58); // pop rax
        storeDisp(s, subjDisp);

        bool anyBind = false;
        for (uint i = 0; i < n.kids.length; i++) {
            if (a.slots[n.kids[i]].a != AstLib.NIL) anyBind = true;
        }
        int32 bindDisp = 0;
        if (anyBind) {
            uint32 bindSlot = s.localSlots++;
            bindDisp = -int32(8 * (bindSlot + 1));
        }

        uint32 key = inferTypeKey(a, s, n.a);
        uint32[] memory endSites = new uint32[](n.kids.length);
        for (uint i = 0; i < n.kids.length; i++) {
            endSites[i] = emitMatchArm(
                a, n.kids[i], subjDisp, bindDisp, anyBind, key, s
            );
        }

        uint32 endOff = s.off;
        for (uint i = 0; i < n.kids.length; i++) {
            patchRel(s, endSites[i], endOff);
        }
    }

    function resolveArmTag(EmitState memory s, uint32 key, string memory name)
        internal pure returns (uint32 tagId, bool found)
    {
        if (key != 0 && (key & 0x80000000) == 0 && key <= s.nStruct &&
            s.structKind[key - 1] == 1)
        {
            (tagId, , found) = tagInEnum(s, s.structEnum[key - 1], name);
        } else {
            (, tagId, , found) = uniqueTag(s, name);
        }
    }

    /// Emit `mov rax,[subject]; cmp rax, tag; jne next` and return the
    /// rel32 site of the conditional jump.
    function emitTagCompare(EmitState memory s, int32 subjDisp, uint32 tagId)
        internal pure returns (uint32 nextSite)
    {
        loadDisp(s, subjDisp, false);                     // rax = record
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x00);      // rax = [rax]
        put1(s, 0x48); put1(s, 0x3d);                     // cmp rax, tag
        emit32(s.code, s.off, tagId);
        s.off += 4;
        put1(s, 0x0f); put1(s, 0x85);                     // jne next
        nextSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
    }

    function emitMatchArm(
        Arena memory a,
        uint32 armId,
        int32 subjDisp,
        int32 bindDisp,
        bool anyBind,
        uint32 key,
        EmitState memory s
    ) internal pure returns (uint32 endSite) {
        Node memory arm = a.slots[armId];
        uint32 nextSite = 0;

        if (!nameEq(arm.text, "otherwise")) {
            if (hasPrefix(arm.text, "#")) {
                // Integer or boolean pattern: compare the subject word directly.
                loadDisp(s, subjDisp, false);
                put1(s, 0x48); put1(s, 0x3d); // cmp rax, imm32
                emit32(s.code, s.off, uint32(uint256(arm.number)));
                s.off += 4;
                put1(s, 0x0f); put1(s, 0x85);
                nextSite = s.off;
                emit32(s.code, s.off, 0);
                s.off += 4;
            } else {
                (uint32 tagId, bool found) = resolveArmTag(s, key, arm.text);
                nextSite = found ? emitTagCompare(s, subjDisp, tagId) : emitJump(s);
            }
        }

        uint32 mark = s.nlocal;
        uint32 cleanupMark = s.nCleanup;
        if (anyBind && arm.a != AstLib.NIL) {
            loadDisp(s, subjDisp, false);                 // rax = record
            put1(s, 0x48); put1(s, 0x8b); put1(s, 0x40); put1(s, 0x08);
            storeDisp(s, bindDisp);                       // binding = [record+8]
            bind(s, a.slots[arm.a].text, bindDisp, key);
        }
        if (arm.b != AstLib.NIL) {
            if (isStmt(a.slots[arm.b].kind)) {
                emitNode(a, arm.b, s);
            } else {
                emitExpr(a, arm.b, s);
                put1(s, 0x58);
            }
        }
        s.nCleanup = cleanupMark;
        s.nlocal = mark;

        endSite = emitJump(s);
        if (nextSite != 0) patchRel(s, nextSite, s.off);
    }

    function emitWhile(Arena memory a, Node memory n, EmitState memory s) internal pure {
        uint32 loopStart = s.off;
        emitExpr(a, n.a, s);
        put1(s, 0x58);
        put1(s, 0x48); put1(s, 0x85); put1(s, 0xc0); // test rax, rax
        put1(s, 0x0f); put1(s, 0x84);
        uint32 jzOff = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;

        enterLoop(s);
        emitNode(a, n.c, s); // body

        uint32 stepOff = s.off;
        if (n.b != AstLib.NIL) {
            uint32 mark = s.nlocal;
            emitNode(a, n.b, s); // continuation statement or assignment
            s.nlocal = mark;
        }

        put1(s, 0xe9);
        uint32 jmpBack = s.off;
        emit32(s.code, s.off, uint32(int32(loopStart) - int32(jmpBack) - 4));
        s.off += 4;

        uint32 endOff = s.off;
        emit32(s.code, jzOff, uint32(int32(endOff) - int32(jzOff) - 4));
        leaveLoop(s, endOff, stepOff);
    }

    function emitLoop(Arena memory a, Node memory n, EmitState memory s) internal pure {
        uint32 loopStart = s.off;
        enterLoop(s);
        emitNode(a, n.a, s); // body
        uint32 jmpBack = emitJump(s);
        emit32(s.code, jmpBack, uint32(int32(loopStart) - int32(jmpBack) - 4));
        leaveLoop(s, s.off, loopStart);
    }

    /// `do { body } while cond;` — the body runs before the first test.
    /// `continue` jumps to the condition, `break` jumps past it.
    function emitDoWhile(Arena memory a, Node memory n, EmitState memory s) internal pure {
        uint32 loopStart = s.off;
        enterLoop(s);
        emitNode(a, n.a, s); // body

        uint32 stepOff = s.off;
        emitExpr(a, n.b, s);
        put1(s, 0x58);
        put1(s, 0x48); put1(s, 0x85); put1(s, 0xc0); // test rax, rax
        put1(s, 0x0f); put1(s, 0x85);                // jnz loopStart
        emit32(s.code, s.off, uint32(int32(loopStart) - int32(s.off) - 4));
        s.off += 4;
        leaveLoop(s, s.off, stepOff);
    }

    // ---- frame slot access ---------------------------------------------------

    function loadDisp(EmitState memory s, int32 disp, bool intoBx) internal pure {
        put1(s, 0x48);
        put1(s, intoBx ? 0x8b : 0x8b);
        put1(s, intoBx ? 0x9d : 0x85);
        emit32(s.code, s.off, uint32(disp));
        s.off += 4;
    }

    function storeDisp(EmitState memory s, int32 disp) internal pure {
        put1(s, 0x48); put1(s, 0x89); put1(s, 0x85); // mov [rbp+disp32], rax
        emit32(s.code, s.off, uint32(disp));
        s.off += 4;
    }

    /// Reserve one 8-byte frame slot and return its rbp displacement.
    function allocSlot(EmitState memory s) internal pure returns (int32 disp) {
        uint32 slot = s.localSlots++;
        return -int32(8 * (slot + 1));
    }

    /// Emit `jmp target` (backward or forward) without naming the site.
    function emitJumpTo(EmitState memory s, uint32 target) internal pure {
        put1(s, 0xe9);
        emit32(s.code, s.off, uint32(int32(target) - int32(s.off) - 4));
        s.off += 4;
    }

    /// `for i in start..end { body }` — evaluates both bounds once and keeps
    /// the loop variable in a frame slot, so the loop variable survives calls.
    function emitFor(Arena memory a, Node memory n, EmitState memory s) internal pure {
        Node memory range = a.slots[n.a];
        if (range.kind == NodeKind.Binary &&
            keccak256(bytes(range.text)) == keccak256(".."))
        {
            emitForRange(a, n, range, s);
        } else {
            emitForSlice(a, n, s);
        }
    }

    function emitForRange(
        Arena memory a, Node memory n, Node memory range, EmitState memory s
    ) internal pure {
        uint32 varSlot = s.localSlots++;
        int32 varDisp = -int32(8 * (varSlot + 1));
        uint32 endSlot = s.localSlots++;
        int32 endDisp = -int32(8 * (endSlot + 1));

        emitExpr(a, range.a, s);
        put1(s, 0x58); // pop rax
        storeDisp(s, varDisp);

        emitExpr(a, range.b, s);
        put1(s, 0x58);
        storeDisp(s, endDisp);

        uint32 loopStart = s.off;
        loadDisp(s, varDisp, false); // rax = i
        loadDisp(s, endDisp, true);  // rbx = end
        put1(s, 0x48); put1(s, 0x39); put1(s, 0xd8); // cmp rax, rbx
        put1(s, 0x0f); put1(s, 0x8d);
        uint32 jgeOff = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;

        enterLoop(s);
        uint32 mark = s.nlocal;
        bind(s, n.text, varDisp, 0);
        if (n.c != AstLib.NIL) bind(s, a.slots[n.c].text, varDisp, 0);
        emitNode(a, n.b, s); // body
        s.nlocal = mark;

        uint32 stepOff = s.off;
        put1(s, 0x48); put1(s, 0x83); put1(s, 0x85); // add qword [rbp+disp], 1
        emit32(s.code, s.off, uint32(varDisp));
        s.off += 4;
        put1(s, 0x01);

        uint32 jmpBack = emitJump(s);
        emit32(s.code, jmpBack, uint32(int32(loopStart) - int32(jmpBack) - 4));

        uint32 endOff = s.off;
        emit32(s.code, jgeOff, uint32(int32(endOff) - int32(jgeOff) - 4));
        leaveLoop(s, endOff, stepOff);
    }

    /// `for x in slice { body }` over the length-prefixed array layout. Slice
    /// views are flattened once into (root, start) before the loop.
    function emitForSlice(Arena memory a, Node memory n, EmitState memory s) internal pure {
        int32 cDisp = allocSlot(s);
        int32 iDisp = allocSlot(s);
        int32 vDisp = allocSlot(s);
        int32 sDisp = allocSlot(s);
        int32 lDisp = allocSlot(s);

        emitSliceSetup(a, n.a, cDisp, iDisp, sDisp, lDisp, s);
        uint32 loopStart = s.off;
        uint32 jgeOff = emitSliceCond(iDisp, lDisp, s);
        uint32 stepOff = emitSliceBody(a, n, cDisp, iDisp, vDisp, sDisp, s);
        emitJumpTo(s, loopStart);

        uint32 endOff = s.off;
        emit32(s.code, jgeOff, uint32(int32(endOff) - int32(jgeOff) - 4));
        leaveLoop(s, endOff, stepOff);
    }

    /// Evaluate the container once and normalise a view to (root, start, len).
    function emitSliceSetup(
        Arena memory a, uint32 containerId, int32 cDisp, int32 iDisp, int32 sDisp,
        int32 lDisp, EmitState memory s
    ) internal pure {
        emitExpr(a, containerId, s);
        put1(s, 0x58); // pop rax (container)
        put1(s, 0x31); put1(s, 0xd2);                    // xor edx,edx
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x18);     // rbx = [rax]
        put1(s, 0x48); put1(s, 0x85); put1(s, 0xdb);     // test rbx,rbx
        put1(s, 0x0f); put1(s, 0x89);                    // jns haveLen
        uint32 haveLenSite = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x50); put1(s, 0x10); // rdx=[rax+16]
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x40); put1(s, 0x08); // rax=[rax+8]
        put1(s, 0x48); put1(s, 0xf7); put1(s, 0xd3);     // not rbx
        patchRel(s, haveLenSite, s.off);
        storeDisp(s, cDisp);
        put1(s, 0x48); put1(s, 0x89); put1(s, 0xd0);     // mov rax,rdx
        storeDisp(s, sDisp);
        put1(s, 0x48); put1(s, 0x89); put1(s, 0xd8);     // mov rax,rbx
        storeDisp(s, lDisp);

        put1(s, 0x48); put1(s, 0xc7); put1(s, 0x85);     // index = 0
        emit32(s.code, s.off, uint32(iDisp));
        s.off += 4;
        put1(s, 0x00); put1(s, 0x00); put1(s, 0x00); put1(s, 0x00);
    }

    /// Emit the `index < len` test and return the exit-jump site.
    function emitSliceCond(int32 iDisp, int32 lDisp, EmitState memory s)
        internal pure returns (uint32 jgeOff)
    {
        loadDisp(s, iDisp, false);                       // rax = index
        loadDisp(s, lDisp, true);                        // rbx = len
        put1(s, 0x48); put1(s, 0x39); put1(s, 0xd8);     // cmp rax, rbx
        put1(s, 0x0f); put1(s, 0x8d);
        jgeOff = s.off;
        emit32(s.code, s.off, 0);
        s.off += 4;
    }

    /// Emit the element load, body, and `index += 1`; returns the step site.
    function emitSliceBody(
        Arena memory a, Node memory n, int32 cDisp, int32 iDisp, int32 vDisp,
        int32 sDisp, EmitState memory s
    ) internal pure returns (uint32 stepOff) {
        loadDisp(s, cDisp, false);                       // rax = root
        loadDisp(s, iDisp, true);                        // rbx = index
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x8d);
        emit32(s.code, s.off, uint32(sDisp));            // rcx = start
        s.off += 4;
        put1(s, 0x48); put1(s, 0x01); put1(s, 0xcb);     // rbx += start
        put1(s, 0x48); put1(s, 0x8b); put1(s, 0x44); put1(s, 0xd8); put1(s, 0x08);
        storeDisp(s, vDisp);

        enterLoop(s);
        uint32 mark = s.nlocal;
        if (n.c != AstLib.NIL) {
            bind(s, n.text, iDisp, 0);
            bind(s, a.slots[n.c].text, vDisp, inferTypeKey(a, s, n.a) & 0x7FFFFFFF);
        } else {
            bind(s, n.text, vDisp, inferTypeKey(a, s, n.a) & 0x7FFFFFFF);
        }
        emitNode(a, n.b, s); // body
        s.nlocal = mark;

        stepOff = s.off;
        put1(s, 0x48); put1(s, 0x83); put1(s, 0x85);     // index += 1
        emit32(s.code, s.off, uint32(iDisp));
        s.off += 4;
        put1(s, 0x01);
    }
}
