# 087 - open, read, and close a file.
export func main() -> int {
    let buf = $alloc(256);
    let fd = $open("tests/fixtures/lexer_input.sld", 0, 0);
    if fd < 0 {
        return 1;
    }
    let n = $read(fd, buf, 256);
    $close(fd);
    if n > 0 and $peek8(buf) == 'f' {
        return 42;
    }
    return n;
}
