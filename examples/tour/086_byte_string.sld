# 086 - build a byte string in memory, then write it.
export func main() -> int {
    let buf = $alloc(4);
    $poke8(buf, '4');
    $poke8(buf + 1, '2');
    $poke8(buf + 2, 10);
    $write(1, buf, 3);
    if $peek8(buf) == '4' and $peek8(buf + 1) == '2' {
        return 42;
    }
    return 0;
}
