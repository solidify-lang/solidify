// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// Mach-O 64-bit format writer for macOS x86-64 executables (.out).
/// Produces raw bytes that can be saved to disk and executed on macOS.
/// All integers are little-endian.
library MachO {
    // ---- constants -----------------------------------------------------------

    uint32 public constant MH_MAGIC_64 = 0xfeedfacf;

    uint32 public constant CPU_TYPE_X86_64 = 0x01000007;
    uint32 public constant CPU_SUBTYPE_X86_64_ALL = 3;

    uint32 public constant MH_EXECUTE = 2;

    uint32 public constant LC_SEGMENT_64 = 0x19;
    uint32 public constant LC_MAIN = 0x28;
    uint32 public constant LC_LOAD_DYLINKER = 0x0f;
    uint32 public constant LC_SYMTAB = 0x02;
    uint32 public constant LC_DYSYMTAB = 0x0b;

    uint32 public constant MH_FLAGS =
        0x00000001 |   // MH_NOUNDEFS
        0x00000004 |   // MH_DYLDLINK
        0x00000080 |   // MH_TWOLEVEL
        0x00020000;    // MH_ALLOW_STACK_EXECUTION

    uint32 public constant VM_PROT_READ = 0x1;
    uint32 public constant VM_PROT_WRITE = 0x2;
    uint32 public constant VM_PROT_EXEC = 0x4;

    uint32 public constant SEG_FLAG_HIGHVM = 0x100000;

    uint32 public constant SECT_REGULAR = 0x0;
    uint32 public constant SECT_PURE_INSTRUCTIONS = 0x80000000;
    uint32 public constant SECT_SOME_INSTRUCTIONS = 0x40000000;

    // ---- little-endian encoders ----------------------------------------------

    function u32(uint32 v) internal pure returns (bytes memory b) {
        b = new bytes(4);
        b[0] = bytes1(uint8(v));
        b[1] = bytes1(uint8(v >> 8));
        b[2] = bytes1(uint8(v >> 16));
        b[3] = bytes1(uint8(v >> 24));
    }

    function u64(uint64 v) internal pure returns (bytes memory b) {
        b = new bytes(8);
        for (uint i = 0; i < 8; i++) b[i] = bytes1(uint8(v >> uint64(i * 8)));
    }

    function cstr(string memory s) internal pure returns (bytes memory b) {
        bytes memory raw = bytes(s);
        b = new bytes(raw.length + 1);
        for (uint i = 0; i < raw.length; i++) b[i] = raw[i];
        b[raw.length] = 0;
    }

    function pad4(bytes memory b) internal pure returns (bytes memory out) {
        uint len = b.length;
        uint pad = (4 - len % 4) % 4;
        out = new bytes(len + pad);
        for (uint i = 0; i < len; i++) out[i] = b[i];
    }

    function concat(bytes[] memory parts) internal pure returns (bytes memory out) {
        uint total = 0;
        for (uint i = 0; i < parts.length; i++) total += parts[i].length;
        out = new bytes(total);
        uint off = 0;
        for (uint i = 0; i < parts.length; i++) {
            for (uint j = 0; j < parts[i].length; j++) out[off++] = parts[i][j];
        }
    }

    // ---- Mach-O header -------------------------------------------------------

    /// 32-byte mach_header_64
    function header(uint32 ncmds, uint32 sizeofcmds)
        internal pure returns (bytes memory h)
    {
        h = new bytes(32);
        bytes memory m = u32(MH_MAGIC_64);
        bytes memory c = u32(CPU_TYPE_X86_64);
        bytes memory s = u32(CPU_SUBTYPE_X86_64_ALL);
        bytes memory f = u32(MH_EXECUTE);
        bytes memory n = u32(ncmds);
        bytes memory sc = u32(sizeofcmds);
        bytes memory fl = u32(MH_FLAGS);
        for (uint i = 0; i < 4; i++) {
            h[i] = m[i];
            h[4 + i] = c[i];
            h[8 + i] = s[i];
            h[12 + i] = f[i];
            h[16 + i] = n[i];
            h[20 + i] = sc[i];
            h[24 + i] = fl[i];
            h[28 + i] = 0; // reserved
        }
    }

    // ---- load commands -------------------------------------------------------

    /// LC_SEGMENT_64 command (no sections yet, caller appends sections)
    function segcmd(uint32 cmdsize, uint32 nsects)
        internal pure returns (bytes memory cmd)
    {
        cmd = new bytes(cmdsize);
        bytes memory c = u32(LC_SEGMENT_64);
        bytes memory cs = u32(cmdsize);
        for (uint i = 0; i < 4; i++) {
            cmd[i] = c[i];
            cmd[4 + i] = cs[i];
        }
        // segname[16] zero, vmaddr/vmsize/fileoff/filesize zero,
        // maxprot/initprot/nsects/flags filled below by caller via set32
        // We return raw buffer; caller patches fields.
        bytes memory ns = u32(nsects);
        for (uint i = 0; i < 4; i++) cmd[64 + i] = ns[i]; // nsects at offset 64
        return cmd;
    }

    /// section_64 record (80 bytes)
    function sect(
        string memory sectname,
        string memory segname,
        uint64 addr,
        uint64 size,
        uint32 offset,
        uint32 align,
        uint32 flags
    ) internal pure returns (bytes memory s) {
        s = new bytes(80);
        bytes memory sn = cstr(sectname);
        bytes memory sg = cstr(segname);
        bytes memory a = u64(addr);
        bytes memory si = u64(size);
        bytes memory o = u32(offset);
        bytes memory al = u32(align);
        bytes memory fl = u32(flags);
        for (uint i = 0; i < 16 && i < sn.length; i++) s[i] = sn[i];
        for (uint i = 0; i < 16 && i < sg.length; i++) s[16 + i] = sg[i];
        for (uint i = 0; i < 8; i++) s[32 + i] = a[i];
        for (uint i = 0; i < 8; i++) s[40 + i] = si[i];
        for (uint i = 0; i < 4; i++) s[48 + i] = o[i];
        for (uint i = 0; i < 4; i++) s[52 + i] = al[i];
        for (uint i = 0; i < 4; i++) s[56 + i] = 0; // reloff
        for (uint i = 0; i < 4; i++) s[60 + i] = 0; // nreloc
        for (uint i = 0; i < 4; i++) s[64 + i] = fl[i];
        for (uint i = 0; i < 4; i++) s[68 + i] = 0;
        for (uint i = 0; i < 4; i++) s[72 + i] = 0;
        for (uint i = 0; i < 4; i++) s[76 + i] = 0;
    }

    /// LC_MAIN entry point command (24 bytes)
    function maincmd(uint64 entryoff, uint64 stacksize)
        internal pure returns (bytes memory cmd)
    {
        cmd = new bytes(24);
        bytes memory c = u32(LC_MAIN);
        bytes memory cs = u32(24);
        bytes memory eo = u64(entryoff);
        bytes memory ss = u64(stacksize);
        for (uint i = 0; i < 4; i++) {
            cmd[i] = c[i];
            cmd[4 + i] = cs[i];
        }
        for (uint i = 0; i < 8; i++) {
            cmd[8 + i] = eo[i];
            cmd[16 + i] = ss[i];
        }
    }

    /// LC_LOAD_DYLINKER command with "/usr/lib/dyld".
    /// The `name` field is an lc_str: a uint32 offset from the command start.
    function dylinkercmd() internal pure returns (bytes memory cmd) {
        bytes memory padded = pad4(cstr("/usr/lib/dyld"));
        cmd = new bytes(12 + padded.length);
        bytes memory c = u32(LC_LOAD_DYLINKER);
        bytes memory cs = u32(uint32(12 + padded.length));
        bytes memory no = u32(12);
        for (uint i = 0; i < 4; i++) {
            cmd[i] = c[i];
            cmd[4 + i] = cs[i];
            cmd[8 + i] = no[i];
        }
        for (uint i = 0; i < padded.length; i++) cmd[12 + i] = padded[i];
    }

    /// LC_BUILD_VERSION for macOS 13.0, no tools.
    function buildversioncmd() internal pure returns (bytes memory cmd) {
        cmd = new bytes(24);
        bytes memory c = u32(0x32);        // LC_BUILD_VERSION
        bytes memory cs = u32(24);
        bytes memory pf = u32(1);          // PLATFORM_MACOS
        bytes memory mo = u32(0x000d0000); // 13.0
        bytes memory sd = u32(0x000d0000);
        for (uint i = 0; i < 4; i++) {
            cmd[i] = c[i];
            cmd[4 + i] = cs[i];
            cmd[8 + i] = pf[i];
            cmd[12 + i] = mo[i];
            cmd[16 + i] = sd[i];
            cmd[20 + i] = 0;               // ntools
        }
    }

    /// LC_SYMTAB with no symbols (all offsets/sizes zero).
    function symtabcmd() internal pure returns (bytes memory cmd) {
        cmd = new bytes(24);
        bytes memory c = u32(LC_SYMTAB);
        bytes memory cs = u32(24);
        for (uint i = 0; i < 4; i++) {
            cmd[i] = c[i];
            cmd[4 + i] = cs[i];
        }
    }

    /// LC_DYSYMTAB with no symbols (all offsets/sizes zero).
    function dysymtabcmd() internal pure returns (bytes memory cmd) {
        cmd = new bytes(80);
        bytes memory c = u32(LC_DYSYMTAB);
        bytes memory cs = u32(80);
        for (uint i = 0; i < 4; i++) {
            cmd[i] = c[i];
            cmd[4 + i] = cs[i];
        }
    }

    /// Patch a uint32 at absolute offset inside a bytes buffer
    function put32(bytes memory b, uint off, uint32 v) internal pure {
        bytes memory x = u32(v);
        for (uint i = 0; i < 4; i++) b[off + i] = x[i];
    }

    /// Patch a uint64 at absolute offset inside a bytes buffer
    function put64(bytes memory b, uint off, uint64 v) internal pure {
        bytes memory x = u64(v);
        for (uint i = 0; i < 8; i++) b[off + i] = x[i];
    }
}
