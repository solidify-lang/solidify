# Translator in Solidify: subset source -> Mach-O, byte-identical.
use "../native/codegen";
use "../native/macho";
use "../std/io";
use "../std/str";

type P = {
    src: *u8,
    len: int,
    pos: int,
    err: int,
};

func is_word_char(c: int) -> bool {
    if c >= 65 and c <= 90 {
        return true;
    }
    if c >= 97 and c <= 122 {
        return true;
    }
    if c == 95 {
        return true;
    }
    if c >= 48 and c <= 57 {
        return true;
    }
    return false;
}

func p_skip(p: P) -> int {
    while p.pos < p.len {
        let c = $peek8(p.src + p.pos);
        if c == 32 or c == 9 or c == 10 or c == 13 {
            p.pos += 1;
        } else if c == 35 {
            while p.pos < p.len and $peek8(p.src + p.pos) != 10 : (p.pos += 1) {
            }
        } else {
            return 0;
        }
    }
    return 0;
}

func p_cur(p: P) -> int {
    p_skip(p);
    if p.pos >= p.len {
        return 0;
    }
    return $peek8(p.src + p.pos);
}

func p_word(p: P, w: []const byte) -> int {
    p_skip(p);
    let start = p.pos;
    while p.pos < p.len and is_word_char($peek8(p.src + p.pos)) : (p.pos += 1) {
    }
    let n = p.pos - start;
    if n != str_len(w) {
        p.err = 1;
        return 0;
    }
    let mut i = 0;
    while i < n : (i += 1) {
        if $peek8(p.src + start + i) != $peek8(w + i) {
            p.err = 1;
            return 0;
        }
    }
    return 1;
}

func p_char(p: P, c: int) -> int {
    if p_cur(p) != c {
        p.err = 1;
        return 0;
    }
    p.pos += 1;
    return 1;
}

func p_int(p: P) -> int {
    p_skip(p);
    let mut neg = 0;
    if p.pos < p.len and $peek8(p.src + p.pos) == 45 {
        neg = 1;
        p.pos += 1;
    }
    let mut v = 0;
    let mut has = 0;
    while p.pos < p.len {
        let c = $peek8(p.src + p.pos);
        if c < 48 or c > 57 {
            break;
        }
        v = v * 10 + (c - 48);
        has = 1;
        p.pos += 1;
    }
    if has == 0 {
        p.err = 1;
    }
    if neg != 0 {
        return -v;
    }
    return v;
}

func p_string(p: P) -> *u8 {
    let dst = $alloc(8192);
    if p_cur(p) != 34 {
        p.err = 1;
        return dst;
    }
    p.pos += 1;
    let mut k = 0;
    while p.pos < p.len {
        let mut c = $peek8(p.src + p.pos);
        p.pos += 1;
        if c == 34 {
            $poke8(dst + k, 0);
            return dst;
        }
        if c == 92 {
            if p.pos >= p.len {
                break;
            }
            c = $peek8(p.src + p.pos);
            p.pos += 1;
            if c == 110 {
                c = 10;
            } else if c == 116 {
                c = 9;
            } else if c == 114 {
                c = 13;
            } else if c == 48 {
                c = 0;
            }
        }
        $poke8(dst + k, c);
        k += 1;
    }
    p.err = 1;
    $poke8(dst + k, 0);
    return dst;
}

export func main() -> int {
    let src = $alloc(65536);
    let n = read_file("examples/hello_world.sld", src, 65536);
    if n < 0 {
        return 1;
    }
    let p = P { src: src, len: n, pos: 0, err: 0 };
    if p_word(p, "export") == 0 {
        return 2;
    }
    if p_word(p, "func") == 0 {
        return 2;
    }
    if p_word(p, "main") == 0 {
        return 2;
    }
    if p_char(p, 40) == 0 {
        return 2;
    }
    if p_char(p, 41) == 0 {
        return 2;
    }
    if p_char(p, 45) == 0 {
        return 2;
    }
    if p_char(p, 62) == 0 {
        return 2;
    }
    if p_word(p, "int") == 0 {
        return 2;
    }
    if p_char(p, 123) == 0 {
        return 2;
    }

    let cg = cg_new();
    cg_start(cg);
    cg_allocator(cg);
    cg_main_open(cg);

    let mut done = 0;
    while done == 0 {
        if p_cur(p) == 125 {
            p.pos += 1;
            done = 1;
        } else if p_cur(p) == 36 {
            p.pos += 1;
            if p_word(p, "write") == 0 {
                return 3;
            }
            if p_char(p, 40) == 0 {
                return 3;
            }
            let fd = p_int(p);
            if p_char(p, 44) == 0 {
                return 3;
            }
            let sp = p_string(p);
            if p_char(p, 44) == 0 {
                return 3;
            }
            let ln = p_int(p);
            if p_char(p, 41) == 0 {
                return 3;
            }
            if p_char(p, 59) == 0 {
                return 3;
            }
            let idx = cg_add_string(cg, sp, str_len(sp));
            cg_write(cg, fd, idx, ln);
        } else if p_word(p, "return") != 0 {
            let v = p_int(p);
            if p_char(p, 59) == 0 {
                return 3;
            }
            cg_return(cg, v);
        } else {
            return 3;
        }
        if p.err != 0 {
            return 3;
        }
    }
    cg_main_close(cg);
    cg_call_main(cg);

    let inp = MachoInput {
        code: cg.code.data,
        code_len: cg.code.len,
        strs: cg.strs,
        str_lens: cg.str_lens,
        nvars: 3,
        entry_off: 0,
        fix_offs: cg.fix_offs,
        fix_targets: cg.fix_targets,
        fix_var: cg.fix_var,
    };
    let out = macho_link(inp);

    if out.len != 704 {
        return 4;
    }
    if $peek8(out.data) != 207 {
        return 5;
    }
    if $peek8(out.data + 1) != 250 {
        return 6;
    }
    if $peek8(out.data + 2) != 237 {
        return 7;
    }
    if $peek8(out.data + 3) != 254 {
        return 8;
    }
    if $peek32(out.data + 16) != 6 {
        return 9;
    }
    if $peek32(out.data + 20) != 412 {
        return 10;
    }
    if $peek32(out.data + 272) != 448 {
        return 11;
    }
    if $peek32(out.data + 144) != 194 {
        return 12;
    }
    if cg.code.len != 194 {
        return 13;
    }
    if write_file("out/self_hello.out", out.data, out.len) != out.len {
        return 14;
    }
    return 42;
}
