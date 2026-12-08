# 088 - read a file and inspect its length and last byte.
export func main() -> int {
    let buf = $alloc(256);
    let fd = $open("tests/fixtures/lexer_input.sld", 0, 0);
    if fd < 0 {
        return 1;
    }
    let n = $read(fd, buf, 256);
    $close(fd);
    if n > 10 and $peek8(buf + n - 1) == 10 {
        return 42;
    }
    return n;
}
