# x86-64 assembler in Solidify.
use "../std/buf";

export type Codegen = {
    code: Buf,
    strs: []int,
    str_lens: []int,
    fix_offs: []int,
    fix_targets: []int,
    fix_var: []int,
    labels: []int,
    label_offs: []int,
    br_offs: []int,
    br_labels: []int,
    frame_site: int,
};

export func cg_new() -> Codegen {
    return Codegen {
        code: buf_new(1024), strs: [], str_lens: [],
        fix_offs: [], fix_targets: [], fix_var: [],
        labels: [], label_offs: [], br_offs: [], br_labels: [],
        frame_site: 0,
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

# rex byte, emitted only when nonzero. r = reg bit, b = rm bit.
func rex(c: Codegen, w: int, r: int, b: int) -> int {
    let v = 64 + w * 8 + r * 4 + b;
    if v != 64 {
        e8(c, v);
    }
    return 0;
}

func modrm(reg: int, rm: int) -> int {
    return 192 + (reg & 7) * 8 + (rm & 7);
}

func mov_rr(c: Codegen, dst: int, src: int) -> int {
    rex(c, 1, src >= 8, dst >= 8);
    e8(c, 137);
    e8(c, modrm(src, dst));
    return 0;
}

func mov_r32_rr(c: Codegen, dst: int, src: int) -> int {
    rex(c, 0, src >= 8, dst >= 8);
    e8(c, 137);
    e8(c, modrm(src, dst));
    return 0;
}

func xor_r32(c: Codegen, dst: int, src: int) -> int {
    rex(c, 0, src >= 8, dst >= 8);
    e8(c, 49);
    e8(c, modrm(src, dst));
    return 0;
}

func add_rr(c: Codegen, dst: int, src: int) -> int {
    rex(c, 1, src >= 8, dst >= 8);
    e8(c, 1);
    e8(c, modrm(src, dst));
    return 0;
}

func cmp_rr(c: Codegen, a: int, b: int) -> int {
    rex(c, 1, b >= 8, a >= 8);
    e8(c, 57);
    e8(c, modrm(b, a));
    return 0;
}

func mov_imm32(c: Codegen, reg: int, v: int) -> int {
    if reg >= 8 {
        e8(c, 65);
    }
    e8(c, 184 + (reg & 7));
    e32(c, v);
    return 0;
}

func mov_se_imm32(c: Codegen, reg: int, v: int) -> int {
    e8(c, 72 + (reg >= 8));
    e8(c, 199);
    e8(c, 192 + (reg & 7));
    e32(c, v);
    return 0;
}

func push_reg(c: Codegen, reg: int) -> int {
    e8(c, 80 + reg);
    return 0;
}

func pop_reg(c: Codegen, reg: int) -> int {
    e8(c, 88 + reg);
    return 0;
}

func push_imm32(c: Codegen, v: int) -> int {
    e8(c, 104);
    e32(c, v);
    return 0;
}

func syscall(c: Codegen) -> int {
    e8(c, 15);
    e8(c, 5);
    return 0;
}

func lea_rip(c: Codegen, reg: int) -> int {
    rex(c, 1, reg >= 8, 0);
    e8(c, 141);
    e8(c, (reg & 7) * 8 + 5);
    return 0;
}

func lea_disp32(c: Codegen, reg: int, base: int, v: int) -> int {
    rex(c, 1, reg >= 8, base >= 8);
    e8(c, 141);
    e8(c, 128 + (reg & 7) * 8 + (base & 7));
    e32(c, v);
    return 0;
}

func load_rip_var(c: Codegen, reg: int, var: int) -> int {
    rex(c, 1, reg >= 8, 0);
    e8(c, 139);
    e8(c, (reg & 7) * 8 + 5);
    add_fix(c, var, 1);
    e32(c, 0);
    return 0;
}

func store_rip_var(c: Codegen, reg: int, var: int) -> int {
    rex(c, 1, reg >= 8, 0);
    e8(c, 137);
    e8(c, (reg & 7) * 8 + 5);
    add_fix(c, var, 1);
    e32(c, 0);
    return 0;
}

# Labels: names kept as C strings, compared by content.
func name_eq(a: int, b: int) -> int {
    let mut i = 0;
    while $peek8(a + i) != 0 : (i += 1) {
        if $peek8(a + i) != $peek8(b + i) {
            return 0;
        }
    }
    return $peek8(b + i) == 0;
}

func label_get(c: Codegen, name: int) -> int {
    let mut i = 0;
    while i < c.labels.len : (i += 1) {
        if name_eq(c.labels[i], name) != 0 {
            return i;
        }
    }
    c.labels = $push(c.labels, name);
    c.label_offs = $push(c.label_offs, -1);
    return c.labels.len - 1;
}

func def_label(c: Codegen, name: int) -> int {
    let idx = label_get(c, name);
    c.label_offs[idx] = c.code.len;
    return idx;
}

func add_branch(c: Codegen, label: int) -> int {
    c.br_offs = $push(c.br_offs, c.code.len);
    c.br_labels = $push(c.br_labels, label);
    e32(c, 0);
    return 0;
}

func call_label(c: Codegen, name: int) -> int {
    e8(c, 232);
    add_branch(c, label_get(c, name));
    return 0;
}

func jbe_label(c: Codegen, name: int) -> int {
    e8(c, 15);
    e8(c, 134);
    add_branch(c, label_get(c, name));
    return 0;
}

export func cg_finish(c: Codegen) -> int {
    let mut i = 0;
    while i < c.br_offs.len : (i += 1) {
        let off = c.br_offs[i];
        buf_patch32(c.code, off, c.label_offs[c.br_labels[i]] - (off + 4));
    }
    return 0;
}

export func cg_start(c: Codegen) -> int {
    xor_r32(c, 5, 5);
    call_label(c, "main");
    mov_r32_rr(c, 7, 0);
    mov_imm32(c, 0, 33554433);
    syscall(c);
    return 0;
}

# Bump allocator. Vars: 1 = cursor, 2 = end.
export func cg_allocator(c: Codegen) -> int {
    push_reg(c, 5);
    mov_rr(c, 5, 4);
    e8(c, 72); e8(c, 131); e8(c, 192); e8(c, 15);
    e8(c, 72); e8(c, 131); e8(c, 224); e8(c, 240);
    load_rip_var(c, 3, 1);
    load_rip_var(c, 1, 2);
    mov_rr(c, 2, 3);
    add_rr(c, 2, 0);
    cmp_rr(c, 2, 1);
    jbe_label(c, "alloc.have");
    push_reg(c, 0);
    mov_imm32(c, 7, 0);
    mov_imm32(c, 6, 1048576);
    mov_imm32(c, 2, 3);
    mov_imm32(c, 10, 4098);
    mov_se_imm32(c, 8, -1);
    xor_r32(c, 9, 9);
    mov_imm32(c, 0, 33554629);
    syscall(c);
    pop_reg(c, 6);
    mov_rr(c, 3, 0);
    lea_disp32(c, 1, 0, 1048576);
    store_rip_var(c, 3, 1);
    store_rip_var(c, 1, 2);
    mov_rr(c, 2, 3);
    add_rr(c, 2, 6);
    def_label(c, "alloc.have");
    store_rip_var(c, 2, 1);
    mov_rr(c, 0, 3);
    e8(c, 201);
    e8(c, 195);
    return 0;
}

export func cg_main_open(c: Codegen) -> int {
    def_label(c, "main");
    push_reg(c, 5);
    mov_rr(c, 5, 4);
    e8(c, 72); e8(c, 129); e8(c, 236);
    c.frame_site = c.code.len;
    e32(c, 0);
    return 0;
}

export func cg_call_main(c: Codegen) -> int {
    return cg_finish(c);
}

export func cg_write(c: Codegen, fd: int, str_idx: int, n: int) -> int {
    push_imm32(c, n);
    lea_rip(c, 0);
    add_fix(c, str_idx, 0);
    e32(c, 0);
    push_reg(c, 0);
    push_imm32(c, fd);
    pop_reg(c, 7);
    pop_reg(c, 6);
    pop_reg(c, 2);
    mov_imm32(c, 0, 33554436);
    syscall(c);
    push_reg(c, 0);
    pop_reg(c, 0);
    return 0;
}

export func cg_return(c: Codegen, v: int) -> int {
    push_imm32(c, v);
    pop_reg(c, 0);
    push_reg(c, 0);
    pop_reg(c, 0);
    e8(c, 201);
    e8(c, 195);
    return 0;
}

export func cg_main_close(c: Codegen) -> int {
    xor_r32(c, 0, 0);
    e8(c, 201);
    e8(c, 195);
    buf_patch32(c.code, c.frame_site, 8);
    return 0;
}
