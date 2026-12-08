// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./MachO.sol";
import "./Asm.sol";

/// Mach-O linker for macOS x86-64. Lays out the load commands, the text
/// section and a data section holding string literals followed by one
/// 8-byte slot per program variable, then patches RIP-relative references.
///
/// Functions stay small because the non-IR code generator has a 16-slot
/// stack limit; via_ir would compile this but needs far more memory.
library Link {
    struct Object {
        bytes code;
        Asm.Fixup[] fixups;
        bytes[] strings;
        bytes32[] varNames;
        uint32 entryOff;
    }

    struct Layout {
        uint32 sizeofcmds;
        uint32 segSize;
        uint32 textOff;
        uint32 textSize;
        uint32 dataOff;
        uint32 dataSize;
        uint32 strBytes;
        uint32 varBase;
        uint32 fileSize;
    }

    function align8(uint32 v) internal pure returns (uint32) {
        return (v + 7) / 8 * 8;
    }

    function align16(uint32 v) internal pure returns (uint32) {
        return (v + 15) / 16 * 16;
    }

    function strDataSize(bytes[] memory strings) internal pure returns (uint32) {
        uint32 total = 0;
        for (uint i = 0; i < strings.length; i++) {
            total += uint32(strings[i].length) + 1; // NUL for $open and friends
        }
        return total;
    }

    function dylinkerSize() internal pure returns (uint32) {
        return uint32(12 + MachO.pad4(MachO.cstr("/usr/lib/dyld")).length);
    }

    function computeLayout(Object memory obj) internal pure returns (Layout memory L) {
        L.segSize = 72 + 80 * 2;                       // segment + two sections
        L.sizeofcmds = L.segSize + 24                  // LC_MAIN
                     + dylinkerSize()                  // LC_LOAD_DYLINKER
                     + 24                               // LC_BUILD_VERSION
                     + 24 + 80;                        // LC_SYMTAB + LC_DYSYMTAB
        L.textOff = align16(32 + L.sizeofcmds);
        L.textSize = uint32(obj.code.length);
        L.strBytes = strDataSize(obj.strings);
        L.varBase = align8(L.strBytes);
        L.dataSize = L.varBase + 8 * uint32(obj.varNames.length);
        L.dataOff = align16(L.textOff + L.textSize);
        L.fileSize = L.dataOff + align16(L.dataSize);
    }

    function copyInto(bytes memory out, uint off, bytes memory src)
        internal pure returns (uint)
    {
        for (uint i = 0; i < src.length; i++) out[off + i] = src[i];
        return off + src.length;
    }

    function buildSeg(Layout memory L) internal pure returns (bytes memory seg) {
        seg = MachO.segcmd(L.segSize, 2);
        seg[8] = 0x5f; seg[9] = 0x5f; seg[10] = 0x54; seg[11] = 0x45; // "__TE"
        seg[12] = 0x58; seg[13] = 0x54;                               // "XT"
        uint64 span = uint64(L.fileSize);
        MachO.put64(seg, 24, 0x100000000); // vmaddr
        MachO.put64(seg, 32, span);        // vmsize
        MachO.put64(seg, 40, 0);           // fileoff (maps the whole file)
        MachO.put64(seg, 48, span);        // filesize
        MachO.put32(seg, 56, MachO.VM_PROT_READ | MachO.VM_PROT_WRITE | MachO.VM_PROT_EXEC);
        MachO.put32(seg, 60, MachO.VM_PROT_READ | MachO.VM_PROT_WRITE | MachO.VM_PROT_EXEC);
        MachO.put32(seg, 64, 2);
        MachO.put32(seg, 68, 0);

        bytes memory st = MachO.sect(
            "__text", "__TEXT",
            0x100000000 + uint64(L.textOff), uint64(L.textSize),
            L.textOff, 4, MachO.SECT_PURE_INSTRUCTIONS);
        bytes memory sd = MachO.sect(
            "__data", "__TEXT",
            0x100000000 + uint64(L.dataOff),
            uint64(align16(L.dataSize)),
            L.dataOff, 4, MachO.SECT_REGULAR);
        for (uint i = 0; i < 80; i++) {
            seg[72 + i] = st[i];
            seg[152 + i] = sd[i];
        }
    }

    function writeCommands(bytes memory out, Layout memory L, uint32 entryOff)
        internal pure returns (uint off)
    {
        off = copyInto(out, off, MachO.header(6, L.sizeofcmds));
        off = copyInto(out, off, buildSeg(L));
        off = copyInto(out, off, MachO.maincmd(uint64(L.textOff + entryOff), 0x100000));
        off = copyInto(out, off, MachO.dylinkercmd());
        off = copyInto(out, off, MachO.buildversioncmd());
        off = copyInto(out, off, MachO.symtabcmd());
        off = copyInto(out, off, MachO.dysymtabcmd());
    }

    function writeCodeData(bytes memory out, Object memory obj, Layout memory L)
        internal pure
    {
        for (uint i = 0; i < obj.code.length; i++) out[L.textOff + i] = obj.code[i];
        uint cur = L.dataOff;
        for (uint i = 0; i < obj.strings.length; i++) {
            bytes memory s = obj.strings[i];
            for (uint j = 0; j < s.length; j++) out[cur++] = s[j];
            out[cur++] = 0;
        }
    }

    function dataAddr(
        bytes[] memory strings,
        uint32 dataOff,
        uint32 varBase,
        uint32 target
    ) internal pure returns (uint32) {
        if ((target & 0xC0000000) != 0) {
            return dataOff + varBase + 8 * (target & 0x3FFFFFFF);
        }
        uint32 off = 0;
        for (uint i = 0; i < target && i < strings.length; i++) {
            off += uint32(strings[i].length) + 1;
        }
        return dataOff + off;
    }

    function applyFixups(bytes memory out, Object memory obj, Layout memory L)
        internal pure
    {
        for (uint i = 0; i < obj.fixups.length; i++) {
            Asm.Fixup memory fx = obj.fixups[i];
            if (fx.kind == 2) continue; // resolved inside the assembler
            uint32 addr = dataAddr(obj.strings, L.dataOff, L.varBase, fx.target);
            int32 disp = int32(addr) - int32(L.textOff + fx.codeOff + 4);
            MachO.put32(out, L.textOff + fx.codeOff, uint32(disp));
        }
    }

    function link(Object memory obj) internal pure returns (bytes memory out) {
        Layout memory L = computeLayout(obj);
        out = new bytes(L.fileSize);
        writeCommands(out, L, obj.entryOff);
        writeCodeData(out, obj, L);
        applyFixups(out, obj, L);
    }
}
