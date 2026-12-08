# 082 - store character bytes in a raw buffer.
export func main() -> int {
    let p = $alloc(4);
    $poke8(p, 'O');
    $poke8(p + 1, 'K');
    if $peek8(p) == 'O' and $peek8(p + 1) == 'K' {
        return 42;
    }
    return 0;
}
