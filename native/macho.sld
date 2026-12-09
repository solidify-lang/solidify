# Mach-O linker in Solidify.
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

type Layout = {
    text_off: int,
    data_off: int,
    var_base: int,
    file_size: int,
    sizeofcmds: int,
};

func round_up(v: int, unit: int) -> int {
    return (v + unit - 1) / unit * unit;
}

func layout(inp: MachoInput) -> Layout {
    let seg = 72 + 80 * 2;
    let cmds = seg + 24 + 28 + 24 + 24 + 80;
    let text_off = round_up(32 + cmds, 16);
    let mut str_bytes = 0;
    let mut i = 0;
    while i < inp.strs.len : (i += 1) {
        str_bytes += inp.str_lens[i] + 1;
    }
    let var_base = round_up(str_bytes, 8);
    let data_off = round_up(text_off + inp.code_len, 16);
    let data_size = var_base + 8 * inp.nvars;
    return Layout {
        text_off: text_off,
        data_off: data_off,
        var_base: var_base,
        file_size: data_off + round_up(data_size, 16),
        sizeofcmds: cmds,
    };
}

func put_at(b: Buf, off: int, src: *u8, n: int) -> int {
    $copy(b.data + off, src, n);
    return n;
}

func name_at(b: Buf, off: int, s: []const byte) -> int {
    let mut i = 0;
    while $peek8(s + i) != 0 : (i += 1) {
        $poke8(b.data + off + i, $peek8(s + i));
    }
    return i;
}

func section_at(b: Buf, off: int, name: []const byte, addr: int, size: int, fileoff: int, flags: int) -> int {
    name_at(b, off, name);
    name_at(b, off + 16, "__TEXT");
    buf_patch64(b, off + 32, addr);
    buf_patch64(b, off + 40, size);
    buf_patch32(b, off + 48, fileoff);
    buf_patch32(b, off + 52, 4);
    buf_patch32(b, off + 64, flags);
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
    let l = layout(inp);
    let vmaddr = 1 << 32;

    let b = buf_new(l.file_size);
    buf_put_zeros(b, l.file_size);

    # Header at 0.
    buf_patch32(b, 0, (254 << 24) + (237 << 16) + (250 << 8) + 207);
    buf_patch32(b, 4, 16777223);
    buf_patch32(b, 8, 3);
    buf_patch32(b, 12, 2);
    buf_patch32(b, 16, 6);
    buf_patch32(b, 20, l.sizeofcmds);
    buf_patch32(b, 24, 1 | 4 | 128 | 131072);

    # Segment command at 32.
    let seg = 32;
    buf_patch32(b, seg, 25);
    buf_patch32(b, seg + 4, 232);
    name_at(b, seg + 8, "__TEXT");
    buf_patch64(b, seg + 24, vmaddr);
    buf_patch64(b, seg + 32, l.file_size);
    buf_patch64(b, seg + 48, l.file_size);
    buf_patch32(b, seg + 56, 7);
    buf_patch32(b, seg + 60, 7);
    buf_patch32(b, seg + 64, 2);
    section_at(b, seg + 72, "__text", vmaddr + l.text_off, inp.code_len, l.text_off, 1 << 31);
    section_at(b, seg + 152, "__data", vmaddr + l.data_off, round_up(l.file_size - l.data_off, 16), l.data_off, 0);

    # Remaining commands follow the segment.
    let mut cur = seg + 232;
    buf_patch32(b, cur, 40);
    buf_patch32(b, cur + 4, 24);
    buf_patch64(b, cur + 8, l.text_off + inp.entry_off);
    buf_patch64(b, cur + 16, 1048576);
    cur += 24;

    buf_patch32(b, cur, 15);
    buf_patch32(b, cur + 4, 28);
    buf_patch32(b, cur + 8, 12);
    name_at(b, cur + 12, "/usr/lib/dyld");
    cur += 28;

    buf_patch32(b, cur, 50);
    buf_patch32(b, cur + 4, 24);
    buf_patch32(b, cur + 8, 1);
    buf_patch32(b, cur + 12, 851968);
    buf_patch32(b, cur + 16, 851968);
    cur += 24;

    buf_patch32(b, cur, 2);
    buf_patch32(b, cur + 4, 24);
    cur += 24;

    buf_patch32(b, cur, 11);
    buf_patch32(b, cur + 4, 80);

    put_at(b, l.text_off, inp.code, inp.code_len);

    let mut off = l.data_off;
    let mut i = 0;
    while i < inp.strs.len : (i += 1) {
        put_at(b, off, inp.strs[i], inp.str_lens[i]);
        off += inp.str_lens[i] + 1;
    }

    i = 0;
    while i < inp.fix_offs.len : (i += 1) {
        let fo = inp.fix_offs[i];
        let mut addr = l.data_off + str_off(inp, inp.fix_targets[i]);
        if inp.fix_var[i] != 0 {
            addr = l.data_off + l.var_base + 8 * inp.fix_targets[i];
        }
        buf_patch32(b, l.text_off + fo, addr - (l.text_off + fo + 4));
    }
    return b;
}
