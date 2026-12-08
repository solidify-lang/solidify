# 091 - byte checksum of a string literal.
func bytes_sum(p: *u8, n: int) -> int {
    let mut i = 0;
    let mut total = 0;
    while i < n {
        total += $peek8(p + i);
        i += 1;
    }
    return total;
}

export func main() -> int {
    # 'a'+'b'+'c' = 294; 294 % 63 = 42
    return bytes_sum("abc", 3) % 63;
}
