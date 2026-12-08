export func main() -> int {
    let fd = $open("tests/io.sld", 0, 0);
    if fd < 0 {
        return 1;
    }
    let buf = $alloc(4096);
    let n = $read(fd, buf, 4096);
    $close(fd);
    if n < 10 {
        return 2;
    }
    if $peek8(buf) != 101 {
        return 3;
    }
    return 42;
}
