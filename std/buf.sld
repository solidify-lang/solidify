# Growable byte buffer.
type Buf = {
    data: *u8,
    len: int,
    cap: int,
};

export func buf_new(cap: int) -> Buf {
    let c = cap;
    if c < 16 {
        c = 16;
    }
    return Buf { data: $alloc(c), len: 0, cap: c };
}

export func buf_reserve(b: Buf, extra: int) -> int {
    if b.len + extra <= b.cap {
        return 0;
    }
    let mut nc = b.cap * 2;
    if nc < b.len + extra {
        nc = b.len + extra;
    }
    let nd = $alloc(nc);
    $copy(nd, b.data, b.len);
    b.data = nd;
    b.cap = nc;
    return 0;
}

export func buf_put8(b: Buf, v: int) -> int {
    buf_reserve(b, 1);
    $poke8(b.data + b.len, v & 255);
    b.len += 1;
    return 1;
}

export func buf_put_bytes(b: Buf, src: *u8, n: int) -> int {
    buf_reserve(b, n);
    $copy(b.data + b.len, src, n);
    b.len += n;
    return n;
}

export func buf_put_cstr(b: Buf, s: []const byte) -> int {
    let mut n = 0;
    while $peek8(s + n) != 0 : (n += 1) {
    }
    buf_put_bytes(b, s, n);
    return n;
}

export func buf_put32(b: Buf, v: int) -> int {
    buf_reserve(b, 4);
    $poke32(b.data + b.len, v);
    b.len += 4;
    return 4;
}

export func buf_put64(b: Buf, v: int) -> int {
    buf_reserve(b, 8);
    $poke64(b.data + b.len, v);
    b.len += 8;
    return 8;
}

static zero_block: *u8 = 0;

export func buf_put_zeros(b: Buf, n: int) -> int {
    if zero_block == 0 {
        zero_block = $alloc(8192);
    }
    buf_reserve(b, n);
    let mut left = n;
    while left > 0 {
        let mut chunk = left;
        if chunk > 8192 {
            chunk = 8192;
        }
        $copy(b.data + b.len, zero_block, chunk);
        b.len += chunk;
        left -= chunk;
    }
    return n;
}

export func buf_patch32(b: Buf, off: int, v: int) -> int {
    $poke8(b.data + off, v & 255);
    $poke8(b.data + off + 1, (v >> 8) & 255);
    $poke8(b.data + off + 2, (v >> 16) & 255);
    $poke8(b.data + off + 3, (v >> 24) & 255);
    return 4;
}

export func buf_patch64(b: Buf, off: int, v: int) -> int {
    buf_patch32(b, off, v);
    buf_patch32(b, off + 4, v >> 32);
    return 8;
}

# Growable word vector. Push is amortized O(1).
export type WVec = {
    data: *u8,
    len: int,
    cap: int,
};

export func wvec_new(cap: int) -> WVec {
    let mut c = cap;
    if c < 16 {
        c = 16;
    }
    return WVec { data: $alloc(c * 8), len: 0, cap: c };
}

export func wvec_push(v: WVec, x: int) -> int {
    if v.len >= v.cap {
        let nc = v.cap * 2;
        let nd = $alloc(nc * 8);
        $copy(nd, v.data, v.len * 8);
        v.data = nd;
        v.cap = nc;
    }
    $poke64(v.data + v.len * 8, x);
    v.len += 1;
    return v.len;
}

export func wvec_get(v: WVec, i: int) -> int {
    return $peek64(v.data + i * 8);
}

export func wvec_set(v: WVec, i: int, x: int) -> int {
    $poke64(v.data + i * 8, x);
    return x;
}
