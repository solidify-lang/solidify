use "std/str";

export func print(s: []const byte) -> int {
    let n = str_len(s);
    $write(1, s, n);
    return n;
}

export func println(s: []const byte) -> int {
    print(s);
    $write(1, "\n", 1);
    return 0;
}

export func print_int(value: int) -> int {
    let mut v = value;
    if v < 0 {
        $write(1, "-", 1);
        v = -v;
    }
    if v == 0 {
        $write(1, "0", 1);
        return 1;
    }

    let buf = $alloc(32);
    let mut i = 32;
    while v > 0 {
        i -= 1;
        let digit = v % 10;
        $poke8(buf + i, 48 + digit);
        v /= 10;
    }
    let n = 32 - i;
    $write(1, buf + i, n);
    return n;
}

export func eprint(s: []const byte) -> int {
    let n = str_len(s);
    $write(2, s, n);
    return n;
}

export func eprintln(s: []const byte) -> int {
    eprint(s);
    $write(2, "\n", 1);
    return 0;
}

export func write_file(path: []const byte, data: *u8, n: int) -> int {
    let fd = $open(path, 1537, 420);
    if fd < 0 {
        return -1;
    }
    let w = $write(fd, data, n);
    $close(fd);
    return w;
}

export func read_file(path: []const byte, buf: *u8, cap: int) -> int {
    let fd = $open(path, 0, 0);
    if fd < 0 {
        return -1;
    }
    let n = $read(fd, buf, cap);
    $close(fd);
    return n;
}
