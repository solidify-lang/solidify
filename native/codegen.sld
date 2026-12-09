# x86-64 assembler in Solidify. Linear-time storage and labels.
use "../std/buf";

export type Codegen = {
    code: Buf,
    strs: WVec,
    str_lens: WVec,
    fix_offs: WVec,
    fix_targets: WVec,
    fix_var: WVec,
    labels: WVec,
    label_offs: WVec,
    label_slots: WVec,
    label_count: int,
    br_offs: WVec,
    br_labels: WVec,
    frame_site: int,
};

export func cg_new() -> Codegen {
    return Codegen {
        code: buf_new(65536),
        strs: wvec_new(1024),
        str_lens: wvec_new(1024),
        fix_offs: wvec_new(1024),
        fix_targets: wvec_new(1024),
        fix_var: wvec_new(1024),
        labels: wvec_new(1024),
        label_offs: wvec_new(1024),
        label_slots: wvec_new(1024),
        label_count: 0,
        br_offs: wvec_new(256),
        br_labels: wvec_new(256),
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
    wvec_push(c.fix_offs, c.code.len);
    wvec_push(c.fix_targets, target);
    wvec_push(c.fix_var, is_var);
    return 0;
}

export func cg_add_string(c: Codegen, ptr: int, len: int) -> int {
    let idx = c.strs.len;
    wvec_push(c.strs, ptr);
    wvec_push(c.str_lens, len);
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

# Labels: open-addressing hash table, doubles at 70% load.
func name_eq(a: int, b: int) -> int {
    let mut i = 0;
    while $peek8(a + i) != 0 : (i += 1) {
        if $peek8(a + i) != $peek8(b + i) {
            return 0;
        }
    }
    return $peek8(b + i) == 0;
}

func label_hash(name: int) -> int {
    let mut h = 5381;
    let mut i = 0;
    while $peek8(name + i) != 0 {
        h = (h * 33) ^ $peek8(name + i);
        h = h & 2147483647;
        i += 1;
    }
    return h;
}

func label_grow(c: Codegen) -> int {
    let nc = c.label_slots.cap * 2;
    let ns = wvec_new(nc);
    let mut i = 0;
    while i < nc : (i += 1) {
        wvec_set(ns, i, 0);
    }
    i = 0;
    while i < c.label_count : (i += 1) {
        let mut pos = label_hash(wvec_get(c.labels, i)) % nc;
        while wvec_get(ns, pos) != 0 : (pos = (pos + 1) % nc) {
        }
        wvec_set(ns, pos, i + 1);
    }
    c.label_slots = ns;
    return 0;
}

func label_get(c: Codegen, name: int) -> int {
    let cap = c.label_slots.cap;
    let mut pos = label_hash(name) % cap;
    while wvec_get(c.label_slots, pos) != 0 {
        let li = wvec_get(c.label_slots, pos) - 1;
        if name_eq(wvec_get(c.labels, li), name) != 0 {
            return li;
        }
        pos = (pos + 1) % cap;
    }
    if (c.label_count + 1) * 10 > cap * 7 {
        label_grow(c);
        return label_get(c, name);
    }
    let idx = c.labels.len;
    wvec_push(c.labels, name);
    wvec_push(c.label_offs, -1);
    wvec_set(c.label_slots, pos, idx + 1);
    c.label_count += 1;
    return idx;
}

func def_label(c: Codegen, name: int) -> int {
    let idx = label_get(c, name);
    wvec_set(c.label_offs, idx, c.code.len);
    return idx;
}

func add_branch(c: Codegen, label: int) -> int {
    wvec_push(c.br_offs, c.code.len);
    wvec_push(c.br_labels, label);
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

func jae_label(c: Codegen, name: int) -> int {
    e8(c, 15);
    e8(c, 131);
    add_branch(c, label_get(c, name));
    return 0;
}

# alu reg, imm32. op: 0 add, 4 and, 7 cmp.
func alu_imm32(c: Codegen, reg: int, op: int, v: int) -> int {
    rex(c, 1, 0, reg >= 8);
    e8(c, 129);
    e8(c, 192 + op * 8 + (reg & 7));
    e32(c, v);
    return 0;
}

export func cg_call(c: Codegen, name: []const byte) -> int {
    return call_label(c, name);
}

export func cg_finish(c: Codegen) -> int {
    let mut i = 0;
    while i < c.br_offs.len : (i += 1) {
        let off = wvec_get(c.br_offs, i);
        let target = wvec_get(c.label_offs, wvec_get(c.br_labels, i));
        buf_patch32(c.code, off, target - (off + 4));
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
    mov_rr(c, 6, 0);
    alu_imm32(c, 6, 7, 1048576);
    jae_label(c, "alloc.mmapok");
    mov_imm32(c, 6, 1048576);
    def_label(c, "alloc.mmapok");
    alu_imm32(c, 6, 0, 4095);
    alu_imm32(c, 6, 4, -4096);
    mov_imm32(c, 7, 0);
    mov_imm32(c, 2, 3);
    mov_imm32(c, 10, 4098);
    mov_se_imm32(c, 8, -1);
    xor_r32(c, 9, 9);
    mov_imm32(c, 0, 33554629);
    syscall(c);
    pop_reg(c, 2);
    mov_rr(c, 3, 0);
    mov_rr(c, 1, 0);
    add_rr(c, 1, 6);
    store_rip_var(c, 3, 1);
    store_rip_var(c, 1, 2);
    add_rr(c, 2, 3);
    def_label(c, "alloc.have");
    store_rip_var(c, 2, 1);
    mov_rr(c, 0, 3);
    e8(c, 201);
    e8(c, 195);
    return 0;
}

export func cg_func_open(c: Codegen, name: []const byte, frame: int) -> int {
    def_label(c, name);
    push_reg(c, 5);
    mov_rr(c, 5, 4);
    e8(c, 72); e8(c, 129); e8(c, 236);
    c.frame_site = c.code.len;
    e32(c, frame);
    return 0;
}

export func cg_func_close(c: Codegen, frame: int) -> int {
    xor_r32(c, 0, 0);
    e8(c, 201);
    e8(c, 195);
    buf_patch32(c.code, c.frame_site, frame);
    return 0;
}

export func cg_main_open(c: Codegen) -> int {
    return cg_func_open(c, "main", 8);
}

export func cg_main_close(c: Codegen) -> int {
    return cg_func_close(c, 8);
}

export func cg_call_main(c: Codegen) -> int {
    return cg_finish(c);
}

export func cg_write(c: Codegen, fd: int, str_idx: int, n: int) -> int {
    # One reserve, direct pokes. Hot path.
    let base = c.code.len;
    buf_reserve(c.code, 30);
    let d = c.code.data + base;
    $poke8(d, 104);
    $poke32(d + 1, n);
    $poke8(d + 5, 72);
    $poke8(d + 6, 141);
    $poke8(d + 7, 5);
    wvec_push(c.fix_offs, base + 8);
    wvec_push(c.fix_targets, str_idx);
    wvec_push(c.fix_var, 0);
    $poke32(d + 8, 0);
    $poke8(d + 12, 80);
    $poke8(d + 13, 104);
    $poke32(d + 14, fd);
    $poke8(d + 18, 95);
    $poke8(d + 19, 94);
    $poke8(d + 20, 90);
    $poke8(d + 21, 184);
    $poke32(d + 22, 33554436);
    $poke8(d + 26, 15);
    $poke8(d + 27, 5);
    $poke8(d + 28, 80);
    $poke8(d + 29, 88);
    c.code.len = base + 30;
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
