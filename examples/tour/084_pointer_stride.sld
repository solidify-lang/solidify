# 084 - pointer arithmetic with a byte stride.
export func main() -> int {
    let p = $alloc(16);
    $poke8(p, 10);
    $poke8(p + 4, 20);
    $poke8(p + 8, 12);
    return $peek8(p) + $peek8(p + 4) + $peek8(p + 8);
}
