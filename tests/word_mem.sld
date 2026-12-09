export func main() -> int {
    let p = $alloc(32);

    $poke32(p, 0x12345678);
    if $peek32(p) != 0x12345678 {
        return 1;
    }
    if $peek8(p) != 0x78 {
        return 2;
    }
    if $peek8(p + 1) != 0x56 {
        return 3;
    }
    if $peek8(p + 3) != 0x12 {
        return 4;
    }

    $poke32(p + 4, -1);
    if ($peek32(p + 4) as i32) != -1 {
        return 5;
    }
    if $peek32(p + 4) != $peek64(p + 4) {
        return 6;
    }

    $poke64(p + 8, 42);
    if $peek64(p + 8) != 42 {
        return 7;
    }
    if $peek32(p + 8) != 42 {
        return 8;
    }
    if $peek32(p + 12) != 0 {
        return 9;
    }

    $poke64(p + 16, -123456789);
    if $peek64(p + 16) != -123456789 {
        return 10;
    }
    if ($peek32(p + 16) as i32) != -123456789 {
        return 11;
    }

    # $poke64 of a $peek64 round-trips a full word.
    $poke64(p + 24, $peek64(p + 16));
    if $peek64(p + 24) != -123456789 {
        return 12;
    }

    return 42;
}
