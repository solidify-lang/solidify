# Code emitter in Solidify. Mirrors src/Asm.sol for the subset.
use "../std/buf";

export type Codegen = {
    code: Buf,
    strs: []int,
    str_lens: []int,
    fix_offs: []int,
    fix_targets: []int,
    fix_var: []int,
    start_disp: int,
    frame_site: int,
    main_off: int,
};

export func cg_new() -> Codegen {
    return Codegen {
        code: buf_new(1024), strs: [], str_lens: [],
        fix_offs: [], fix_targets: [], fix_var: [],
        start_disp: 0, frame_site: 0, main_off: 0,
    };
}

func e8(c: Codegen, v: int) -> int {
    return buf_put8(c.code, v);
}

func e32(c: Codegen, v: int) -> int {
    return buf_put32(c.code, v);
}

func add_fix(c: Codegen, target: int, is_var: int) -> int {
    c.fix_offs = $push(c.fix_offs, c.code.len);
    c.fix_targets = $push(c.fix_targets, target);
    c.fix_var = $push(c.fix_var, is_var);
    return 0;
}

export func cg_add_string(c: Codegen, ptr: int, len: int) -> int {
    let idx = c.strs.len;
    c.strs = $push(c.strs, ptr);
    c.str_lens = $push(c.str_lens, len);
    return idx;
}

export func cg_start(c: Codegen) -> int {
    e8(c, 49);
    e8(c, 237);
    e8(c, 232);
    c.start_disp = c.code.len;
    e32(c, 0);
    e8(c, 137);
    e8(c, 199);
    e8(c, 184);
    e32(c, 33554433);
    e8(c, 15);
    e8(c, 5);
    return 0;
}

export func cg_allocator(c: Codegen) -> int {
    e8(c, 85);
    e8(c, 72); e8(c, 137); e8(c, 229);
    e8(c, 72); e8(c, 131); e8(c, 192); e8(c, 15);
    e8(c, 72); e8(c, 131); e8(c, 224); e8(c, 240);

    e8(c, 72); e8(c, 139); e8(c, 29);
    add_fix(c, 1, 1);
    e32(c, 0);
    e8(c, 72); e8(c, 139); e8(c, 13);
    add_fix(c, 2, 1);
    e32(c, 0);

    e8(c, 72); e8(c, 137); e8(c, 218);
    e8(c, 72); e8(c, 1); e8(c, 194);
    e8(c, 72); e8(c, 57); e8(c, 202);
    e8(c, 15); e8(c, 134);
    let slow = c.code.len;
    e32(c, 0);

    e8(c, 80);
    e8(c, 191); e32(c, 0);
    e8(c, 190); e32(c, 1048576);
    e8(c, 186); e32(c, 3);
    e8(c, 65); e8(c, 186); e32(c, 4098);
    e8(c, 73); e8(c, 199); e8(c, 192); e32(c, -1);
    e8(c, 69); e8(c, 49); e8(c, 201);
    e8(c, 184); e32(c, 33554629);
    e8(c, 15); e8(c, 5);
    e8(c, 94);
    e8(c, 72); e8(c, 137); e8(c, 195);
    e8(c, 72); e8(c, 141); e8(c, 136); e32(c, 1048576);

    e8(c, 72); e8(c, 137); e8(c, 29);
    add_fix(c, 1, 1);
    e32(c, 0);
    e8(c, 72); e8(c, 137); e8(c, 13);
    add_fix(c, 2, 1);
    e32(c, 0);

    e8(c, 72); e8(c, 137); e8(c, 218);
    e8(c, 72); e8(c, 1); e8(c, 242);
    let have = c.code.len;
    buf_patch32(c.code, slow, have - (slow + 4));

    e8(c, 72); e8(c, 137); e8(c, 21);
    add_fix(c, 1, 1);
    e32(c, 0);
    e8(c, 72); e8(c, 137); e8(c, 216);
    e8(c, 201);
    e8(c, 195);
    return 0;
}

export func cg_main_open(c: Codegen) -> int {
    c.main_off = c.code.len;
    e8(c, 85);
    e8(c, 72); e8(c, 137); e8(c, 229);
    e8(c, 72); e8(c, 129); e8(c, 236);
    c.frame_site = c.code.len;
    e32(c, 0);
    return 0;
}

export func cg_call_main(c: Codegen) -> int {
    buf_patch32(c.code, c.start_disp, c.main_off - (c.start_disp + 4));
    return 0;
}

export func cg_write(c: Codegen, fd: int, str_idx: int, n: int) -> int {
    e8(c, 104);
    e32(c, n);
    e8(c, 72); e8(c, 141); e8(c, 5);
    add_fix(c, str_idx, 0);
    e32(c, 0);
    e8(c, 80);
    e8(c, 104);
    e32(c, fd);
    e8(c, 95); e8(c, 94); e8(c, 90);
    e8(c, 184); e32(c, 33554436);
    e8(c, 15); e8(c, 5);
    e8(c, 80);
    e8(c, 88);
    return 0;
}

export func cg_return(c: Codegen, v: int) -> int {
    e8(c, 104);
    e32(c, v);
    e8(c, 88);
    e8(c, 80);
    e8(c, 88);
    e8(c, 201);
    e8(c, 195);
    return 0;
}

export func cg_main_close(c: Codegen) -> int {
    e8(c, 49); e8(c, 192);
    e8(c, 201);
    e8(c, 195);
    buf_patch32(c.code, c.frame_site, 8);
    return 0;
}
