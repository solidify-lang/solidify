# 090 - fill memory in a loop, then checksum it.
export func main() -> int {
    let buf = $alloc(8);
    let mut i = 0;
    while i < 8 {
        $poke8(buf + i, 5);
        i += 1;
    }

    let mut total = 0;
    i = 0;
    while i < 8 {
        total += $peek8(buf + i);
        i += 1;
    }
    return total + 2;   # 40 + 2
}
