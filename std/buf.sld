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
    buf_put8(b, v & 255);
    buf_put8(b, (v >> 8) & 255);
    buf_put8(b, (v >> 16) & 255);
    buf_put8(b, (v >> 24) & 255);
    return 4;
}

export func buf_put64(b: Buf, v: int) -> int {
    buf_put32(b, v);
    buf_put32(b, v >> 32);
    return 8;
}

export func buf_put_zeros(b: Buf, n: int) -> int {
    buf_reserve(b, n);
    let mut i = 0;
    while i < n : (i += 1) {
        $poke8(b.data + b.len + i, 0);
    }
    b.len += n;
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
