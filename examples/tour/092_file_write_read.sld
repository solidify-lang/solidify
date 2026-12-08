# 092 - write a file, close it, reopen it, and read it back.
export func main() -> int {
    let path = "out/tour_tmp.txt";
    let wfd = $open(path, 0x601, 0);
    if wfd < 0 {
        return 1;
    }
    $write(wfd, "data", 4);
    $close(wfd);

    let rfd = $open(path, 0, 0);
    if rfd < 0 {
        return 2;
    }
    let buf = $alloc(16);
    let n = $read(rfd, buf, 16);
    $close(rfd);

    if n == 4 and $peek8(buf) == 'd' {
        return 42;
    }
    return 3;
}
