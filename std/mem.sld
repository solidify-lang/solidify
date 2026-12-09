export func mem_zero(ptr: *byte, n: int) -> int {
    let mut i = 0;
    while i < n : (i += 1) {
        $poke8(ptr + i, 0);
    }
    return n;
}

export func mem_copy(dst: *byte, src: *byte, n: int) -> int {
    $copy(dst, src, n);
    return n;
}

export func words_copy(dst: *byte, src: *byte, count: int) -> int {
    $copy(dst, src, count * 8);
    return count;
}
