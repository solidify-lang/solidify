# 089 - copy a string literal into a buffer and write it.
export func main() -> int {
    let src = "solidify";
    let dst = $alloc(16);
    $copy(dst, src, 8);
    $write(1, dst, 8);
    $write(1, "\n", 1);
    if $peek8(dst) == 's' and $peek8(dst + 7) == 'y' {
        return 42;
    }
    return 0;
}
