# Mach-O linker in Solidify. Single pass; output can stream to file.
use "../std/buf";

export type MachoInput = {
    code: Buf,
    strs: WVec,
    str_lens: WVec,
    nvars: int,
    entry_off: int,
    fixups: WVec,
};

type Layout = {
    text_off: int,
    data_off: int,
    var_base: int,
    file_size: int,
    sizeofcmds: int,
    str_bytes: int,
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
        str_bytes += $peek64(inp.str_lens.data + i * 8) + 1;
    }
    let var_base = round_up(str_bytes, 8);
    let data_off = round_up(text_off + inp.code.len, 16);
    let data_size = var_base + 8 * inp.nvars;
    return Layout {
        text_off: text_off,
        data_off: data_off,
        var_base: var_base,
        file_size: data_off + round_up(data_size, 16),
        sizeofcmds: cmds,
        str_bytes: str_bytes,
    };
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

# Header and commands into a zeroed buffer of 32 + sizeofcmds bytes.
func write_commands(b: Buf, inp: MachoInput, l: Layout) -> int {
    let vmaddr = 1 << 32;
    buf_patch32(b, 0, (254 << 24) + (237 << 16) + (250 << 8) + 207);
    buf_patch32(b, 4, 16777223);
    buf_patch32(b, 8, 3);
    buf_patch32(b, 12, 2);
    buf_patch32(b, 16, 6);
    buf_patch32(b, 20, l.sizeofcmds);
    buf_patch32(b, 24, 1 | 4 | 128 | 131072);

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
    section_at(b, seg + 72, "__text", vmaddr + l.text_off, inp.code.len, l.text_off, 1 << 31);
    section_at(b, seg + 152, "__data", vmaddr + l.data_off, round_up(l.file_size - l.data_off, 16), l.data_off, 0);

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
    return 0;
}

func string_offsets(inp: MachoInput) -> WVec {
    let offs = wvec_new(inp.strs.len + 16);
    let mut running = 0;
    let mut i = 0;
    while i < inp.strs.len : (i += 1) {
        wvec_push(offs, running);
        running += $peek64(inp.str_lens.data + i * 8) + 1;
    }
    return offs;
}

export func macho_link(inp: MachoInput) -> Buf {
    let l = layout(inp);

    let b = buf_new(l.file_size);
    b.len = l.file_size;
    write_commands(b, inp, l);
    $copy(b.data + l.text_off, inp.code.data, inp.code.len);

    let offs = string_offsets(inp);
    let mut off = l.data_off;
    let mut i = 0;
    while i < inp.strs.len : (i += 1) {
        $copy(b.data + off, $peek64(inp.strs.data + i * 8), $peek64(inp.str_lens.data + i * 8));
        off += $peek64(inp.str_lens.data + i * 8) + 1;
    }
    apply_fixups(inp, l, offs, b.data + l.text_off);
    return b;
}

# Packed fixups: offset | index<<32. Sign bit of index = variable.
func apply_fixups(inp: MachoInput, l: Layout, offs: WVec, base: *u8) -> int {
    let mut fp = inp.fixups.data;
    let fend = fp + inp.fixups.len * 8;
    while fp < fend {
        let word = $peek64(fp);
        let hi = word >> 32;
        let fo = word ^ (hi << 32);
        let mut addr = 0;
        if hi < 0 {
            addr = l.data_off + l.var_base + 8 * (hi & 2147483647);
        } else {
            addr = l.data_off + $peek64(offs.data + hi * 8);
        }
        $poke32(base + fo, addr - (l.text_off + fo + 4));
        fp += 8;
    }
    return 0;
}

func write_zeros(fd: int, staging: Buf, n: int) -> int {
    let mut left = n;
    while left > 0 {
        let mut chunk = left;
        if chunk > staging.len {
            chunk = staging.len;
        }
        $write(fd, staging.data, chunk);
        left -= chunk;
    }
    return n;
}

# Streams the image to a file. Patches code fixups in place first.
export func macho_write_file(inp: MachoInput, path: []const byte) -> int {
    let l = layout(inp);
    let offs = string_offsets(inp);

    let mut i = 0;
    apply_fixups(inp, l, offs, inp.code.data);

    let fd = $open(path, 1537, 420);
    if fd < 0 {
        return -1;
    }
    let hdr = buf_new(32 + l.sizeofcmds);
    hdr.len = 32 + l.sizeofcmds;
    write_commands(hdr, inp, l);
    $write(fd, hdr.data, hdr.len);

    let staging = buf_new(8192);
    buf_put_zeros(staging, 8192);
    write_zeros(fd, staging, l.text_off - (32 + l.sizeofcmds));

    let mut off = 0;
    while off < inp.code.len {
        let mut chunk = inp.code.len - off;
        if chunk > 262144 {
            chunk = 262144;
        }
        $write(fd, inp.code.data + off, chunk);
        off += chunk;
    }
    write_zeros(fd, staging, l.data_off - (l.text_off + inp.code.len));

    let stage = buf_new(65536);
    i = 0;
    while i < inp.strs.len : (i += 1) {
        let slen = $peek64(inp.str_lens.data + i * 8);
        if stage.len + slen + 1 > 65536 {
            $write(fd, stage.data, stage.len);
            stage.len = 0;
        }
        buf_put_bytes(stage, $peek64(inp.strs.data + i * 8), slen);
        buf_put8(stage, 0);
    }
    if stage.len > 0 {
        $write(fd, stage.data, stage.len);
    }
    write_zeros(fd, staging, l.file_size - (l.data_off + l.str_bytes));
    $close(fd);
    return l.file_size;
}
