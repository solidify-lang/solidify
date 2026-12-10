use "../db/kv";

func put_dec(b: *u8, at: int, v: int) -> int {
    let tmp = $alloc(16);
    let mut n = 0;
    let mut x = v;
    if x == 0 {
        $poke8(tmp, 48);
        n = 1;
    }
    while x > 0 {
        $poke8(tmp + n, 48 + x % 10);
        n += 1;
        x /= 10;
    }
    let mut k = 0;
    while k < n : (k += 1) {
        $poke8(b + at + k, $peek8(tmp + n - 1 - k));
    }
    return n;
}

export func main() -> int {
    let kv = kv_new(16);
    let mut i = 0;
    while i < 800 {
        let key = $alloc(32);
        let kn = 3 + put_dec(key, 3, i);
        $poke8(key, 107);
        $poke8(key + 1, 101);
        $poke8(key + 2, 121);
        let val = $alloc(32);
        $poke8(val, 118);
        $poke8(val + 1, 61);
        let vn = 2 + put_dec(val, 2, i);
        kv_set(kv, key, kn, val, vn);
        i += 1;
    }
    if kv.count != 800 {
        return 1;
    }
    if kv.cap < 2048 {
        return 2;
    }

    i = 0;
    while i < 800 {
        let key = $alloc(32);
        let kn = 3 + put_dec(key, 3, i);
        $poke8(key, 107);
        $poke8(key + 1, 101);
        $poke8(key + 2, 121);
        let slot = kv_find(kv, key, kn);
        if slot < 0 {
            return 3;
        }
        if $peek64(kv.vlens.data + slot * 8) < 3 {
            return 4;
        }
        if $peek8($peek64(kv.vals.data + slot * 8)) != 118 {
            return 5;
        }
        i += 1;
    }

    # Overwrite and delete.
    let key = $alloc(32);
    let kn = 3 + put_dec(key, 3, 42);
    $poke8(key, 107);
    $poke8(key + 1, 101);
    $poke8(key + 2, 121);
    kv_set(kv, key, kn, "new!", 4);
    let slot = kv_find(kv, key, kn);
    if $peek64(kv.vlens.data + slot * 8) != 4 {
        return 6;
    }
    if kv_del(kv, key, kn) != 1 {
        return 7;
    }
    if kv_find(kv, key, kn) >= 0 {
        return 8;
    }
    if kv_del(kv, key, kn) != 0 {
        return 9;
    }
    if kv.count != 799 {
        return 10;
    }
    return 42;
}
