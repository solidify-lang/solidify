# Stress: assembler + linker at program scale. Not in test-aot (cap).
use "../native/codegen";
use "../native/macho";
use "../std/buf";
use "../std/io";

func put_dec(b: *u8, at: int, v: int) -> int {
    let tmp = $alloc(16);
    let mut n = 0;
    let mut x = v;
    if x == 0 {
        $poke8(tmp, 48);
        n = 1;
    }
    while x > 0 {
        $poke8(tmp + n, 48 + x % 10);
        n += 1;
        x /= 10;
    }
    let mut k = 0;
    while k < n : (k += 1) {
        $poke8(b + at + k, $peek8(tmp + n - 1 - k));
    }
    return n;
}

func make_name(i: int) -> *u8 {
    let b = $alloc(24);
    $poke8(b, 102);
    $poke8(b + 1, 110);
    let n = put_dec(b, 2, i);
    $poke8(b + 2 + n, 0);
    return b;
}

export func main() -> int {
    let nfuncs = 2000;
    let nstmts = 120000;
    let nstrs = 4096;

    let strs = wvec_new(nstrs);
    let slens = wvec_new(nstrs);
    let mut i = 0;
    while i < nstrs : (i += 1) {
        let b = $alloc(32);
        $poke8(b, 115);
        let n = put_dec(b, 1, i);
        let mut len = 1 + n;
        let mut k = 0;
        while k < i % 13 : (k += 1) {
            $poke8(b + len, 120);
            len += 1;
        }
        $poke8(b + len, 0);
        wvec_push(strs, b);
        wvec_push(slens, len);
    }

    let cg = cg_new();
    cg_start(cg);
    cg_allocator(cg);

    # Many small functions: hashed labels, branches, fixups.
    let mut last_name = make_name(0);
    i = 0;
    while i < nfuncs : (i += 1) {
        let nm = make_name(i);
        cg_func_open(cg, nm, 8);
        cg_write(cg, 1, i % nstrs, wvec_get(slens, i % nstrs));
        cg_return(cg, i);
        cg_func_close(cg, 8);
        last_name = nm;
    }

    # One big main: 120k statements.
    cg_func_open(cg, "main", 8);
    i = 0;
    let mut idx = 0;
    while i < nstmts : (i += 1) {
        cg_write(cg, 1, idx, $peek64(slens.data + idx * 8));
        idx += 1;
        if idx >= nstrs {
            idx = 0;
        }
    }
    cg_return(cg, 42);
    cg_func_close(cg, 8);

    let call_site = cg.code.len + 1;
    cg_call(cg, last_name);
    cg_finish(cg);

    let expect_code = 165 + nfuncs * 55 + (11 + nstmts * 30 + 10 + 4) + 5;
    if cg.code.len != expect_code {
        print("len ");
        print_int(cg.code.len);
        print(" want ");
        print_int(expect_code);
        println("");
        return 1;
    }
    let expect_disp = (165 + 55 * (nfuncs - 1)) - (call_site + 4);
    if ($peek32(cg.code.data + call_site) as i32) != expect_disp {
        return 2;
    }

    let inp = MachoInput {
        code: cg.code,
        strs: strs,
        str_lens: slens,
        nvars: 3,
        entry_off: 0,
        fixups: cg.fixups,
    };
    let fsize = macho_write_file(inp, "out/stress_program.out");
    if fsize < 0 {
        return 8;
    }
    let head = $alloc(512);
    if read_file("out/stress_program.out", head, 512) != 512 {
        return 9;
    }
    if $peek8(head) != 207 {
        return 3;
    }
    if $peek32(head + 20) != 412 {
        return 4;
    }
    if $peek32(head + 144) != cg.code.len {
        return 5;
    }
    let data_off = (448 + cg.code.len + 15) / 16 * 16;
    if $peek32(head + 232) != data_off {
        return 6;
    }
    print("code ");
    print_int(cg.code.len);
    print(" file ");
    print_int(fsize);
    println("");
    return 42;
}
