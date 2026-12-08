# 083 - copy bytes with the $copy intrinsic.
export func main() -> int {
    let src = $alloc(4);
    let dst = $alloc(4);
    $poke8(src, 20);
    $poke8(src + 1, 22);
    $copy(dst, src, 2);
    if $peek8(dst) == 20 and $peek8(dst + 1) == 22 {
        return 42;
    }
    return 0;
}
