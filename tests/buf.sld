use "std/buf";

export func main() -> int {
    let b = buf_new(4);
    buf_put8(b, 65);
    buf_put32(b, 0x12345678);
    buf_put64(b, -2);
    buf_put_cstr(b, "hi");
    buf_put_bytes(b, b.data, 2);

    if b.len != 17 {
        return 1;
    }
    if $peek8(b.data) != 65 {
        return 2;
    }
    if $peek32(b.data + 1) != 0x12345678 {
        return 3;
    }
    if $peek64(b.data + 5) != -2 {
        return 4;
    }
    if $peek8(b.data + 13) != 104 {
        return 5;
    }
    if $peek8(b.data + 14) != 105 {
        return 6;
    }

    buf_patch32(b, 0, 0x11223344);
    if $peek32(b.data) != 0x11223344 {
        return 7;
    }
    buf_patch64(b, 0, 9);
    if $peek64(b.data) != 9 {
        return 8;
    }

    let z = buf_new(0);
    buf_put_zeros(z, 3);
    if z.len != 3 {
        return 9;
    }
    if $peek8(z.data + 2) != 0 {
        return 10;
    }

    return 42;
}
