# Mach-O linker in Solidify. Same layout as src/Link.sol.
use "../std/buf";

export type MachoInput = {
    code: *u8,
    code_len: int,
    strs: []int,
    str_lens: []int,
    nvars: int,
    entry_off: int,
    fix_offs: []int,
    fix_targets: []int,
    fix_var: []int,
};

func align16(v: int) -> int {
    return (v + 15) / 16 * 16;
}

func align8(v: int) -> int {
    return (v + 7) / 8 * 8;
}

func name16(b: Buf, s: []const byte) -> int {
    let n = buf_put_cstr(b, s);
    buf_put_zeros(b, 16 - n);
    return 0;
}

func str_off(inp: MachoInput, idx: int) -> int {
    let mut off = 0;
    let mut i = 0;
    while i < idx : (i += 1) {
        off += inp.str_lens[i] + 1;
    }
    return off;
}

export func macho_link(inp: MachoInput) -> Buf {
    let seg_size = 232;
    let sizeofcmds = seg_size + 24 + 28 + 24 + 24 + 80;
    let text_off = align16(32 + sizeofcmds);
    let mut str_bytes = 0;
    let mut i = 0;
    while i < inp.strs.len : (i += 1) {
        str_bytes += inp.str_lens[i] + 1;
    }
    let var_base = align8(str_bytes);
    let data_size = var_base + 8 * inp.nvars;
    let data_off = align16(text_off + inp.code_len);
    let file_size = data_off + align16(data_size);
    let vmaddr = 1 << 32;

    let b = buf_new(file_size);

    # Header. 32 bytes.
    buf_put32(b, (254 << 24) + (237 << 16) + (250 << 8) + 207);
    buf_put32(b, 16777223);
    buf_put32(b, 3);
    buf_put32(b, 2);
    buf_put32(b, 6);
    buf_put32(b, sizeofcmds);
    buf_put32(b, 131205);
    buf_put32(b, 0);

    # Segment command.
    buf_put32(b, 0x19);
    buf_put32(b, seg_size);
    name16(b, "__TEXT");
    buf_put64(b, vmaddr);
    buf_put64(b, file_size);
    buf_put64(b, 0);
    buf_put64(b, file_size);
    buf_put32(b, 7);
    buf_put32(b, 7);
    buf_put32(b, 2);
    buf_put32(b, 0);

    # __text section.
    name16(b, "__text");
    name16(b, "__TEXT");
    buf_put64(b, vmaddr + text_off);
    buf_put64(b, inp.code_len);
    buf_put32(b, text_off);
    buf_put32(b, 4);
    buf_put32(b, 0);
    buf_put32(b, 0);
    buf_put32(b, 1 << 31);
    buf_put32(b, 0);
    buf_put32(b, 0);
    buf_put32(b, 0);

    # __data section.
    name16(b, "__data");
    name16(b, "__TEXT");
    buf_put64(b, vmaddr + data_off);
    buf_put64(b, align16(data_size));
    buf_put32(b, data_off);
    buf_put32(b, 4);
    buf_put32(b, 0);
    buf_put32(b, 0);
    buf_put32(b, 0);
    buf_put32(b, 0);
    buf_put32(b, 0);
    buf_put32(b, 0);

    # LC_MAIN.
    buf_put32(b, 40);
    buf_put32(b, 24);
    buf_put64(b, text_off + inp.entry_off);
    buf_put64(b, 1048576);

    # LC_LOAD_DYLINKER.
    buf_put32(b, 15);
    buf_put32(b, 28);
    buf_put32(b, 12);
    buf_put_cstr(b, "/usr/lib/dyld");
    buf_put8(b, 0);
    buf_put_zeros(b, 2);

    # LC_BUILD_VERSION.
    buf_put32(b, 50);
    buf_put32(b, 24);
    buf_put32(b, 1);
    buf_put32(b, 851968);
    buf_put32(b, 851968);
    buf_put32(b, 0);

    # LC_SYMTAB, LC_DYSYMTAB. Empty.
    buf_put32(b, 2);
    buf_put32(b, 24);
    buf_put_zeros(b, 16);
    buf_put32(b, 11);
    buf_put32(b, 80);
    buf_put_zeros(b, 72);

    buf_put_zeros(b, text_off - b.len);
    buf_put_bytes(b, inp.code, inp.code_len);
    buf_put_zeros(b, data_off - b.len);

    i = 0;
    while i < inp.strs.len : (i += 1) {
        buf_put_bytes(b, inp.strs[i], inp.str_lens[i]);
        buf_put8(b, 0);
    }
    buf_put_zeros(b, var_base - str_bytes);
    buf_put_zeros(b, 8 * inp.nvars);
    buf_put_zeros(b, file_size - b.len);

    i = 0;
    while i < inp.fix_offs.len : (i += 1) {
        let off = inp.fix_offs[i];
        let mut addr = data_off + str_off(inp, inp.fix_targets[i]);
        if inp.fix_var[i] != 0 {
            addr = data_off + var_base + 8 * inp.fix_targets[i];
        }
        buf_patch32(b, text_off + off, addr - (text_off + off + 4));
    }
    return b;
}
