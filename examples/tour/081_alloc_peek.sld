# 081 - allocate bytes and read them back.
export func main() -> int {
    let p = $alloc(8);
    $poke8(p, 20);
    $poke8(p + 1, 22);
    if $peek8(p) + $peek8(p + 1) == 42 {
        return 42;
    }
    return 0;
}
