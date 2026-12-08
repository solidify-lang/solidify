export func main() -> int {
    let s = "solidify";
    let buf = $alloc(8);
    $poke8(buf, 10);

    let mut i = 0;
    let mut count = 0;
    while i < 8 : (i += 1) {
        if $peek8(s + i) == 105 {
            count += 1;
        }
    }
    if $peek8(buf) == 10 {
        count += 40;
    }
    return count;
}
