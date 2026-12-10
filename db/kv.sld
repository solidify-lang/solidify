# Key-value store. Open addressing; grows at 70% load.
use "../std/buf";

export type Kv = {
    keys: WVec,
    vals: WVec,
    klens: WVec,
    vlens: WVec,
    state: WVec,
    cap: int,
    count: int,
    seed: int,
};

func kv_hash(k: *u8, n: int, seed: int) -> int {
    let mut h = 5381 ^ seed;
    let mut i = 0;
    while i < n {
        h = (h * 33) ^ $peek8(k + i);
        h = h & 2147483647;
        i += 1;
    }
    h = (h ^ (h >> 16)) * 2246822519;
    h = h & 2147483647;
    return h;
}

func bytes_eq(a: *u8, b: *u8, n: int) -> int {
    let mut i = 0;
    while i < n {
        if $peek8(a + i) != $peek8(b + i) {
            return 0;
        }
        i += 1;
    }
    return 1;
}

func blank_vec(cap: int) -> WVec {
    return WVec { data: $alloc(cap * 8), len: cap, cap: cap };
}

export func kv_new(cap: int) -> Kv {
    return kv_new_seed(cap, 0);
}

export func kv_new_seed(cap: int, seed: int) -> Kv {
    let mut c = 1024;
    while c < cap {
        c *= 2;
    }
    return Kv {
        keys: blank_vec(c),
        vals: blank_vec(c),
        klens: blank_vec(c),
        vlens: blank_vec(c),
        state: blank_vec(c),
        cap: c,
        count: 0,
        seed: seed & 2147483647,
    };
}

func kv_grow(kv: Kv) -> int {
    let nc = kv.cap * 2;
    let old = kv.state;
    let nkv = Kv {
        keys: blank_vec(nc),
        vals: blank_vec(nc),
        klens: blank_vec(nc),
        vlens: blank_vec(nc),
        state: blank_vec(nc),
        cap: nc,
        count: kv.count,
        seed: kv.seed,
    };
    let mut i = 0;
    while i < kv.cap {
        if $peek64(old.data + i * 8) == 1 {
            kv_put_slot(nkv, $peek64(kv.keys.data + i * 8), $peek64(kv.klens.data + i * 8),
                $peek64(kv.vals.data + i * 8), $peek64(kv.vlens.data + i * 8));
        }
        i += 1;
    }
    kv.keys = nkv.keys;
    kv.vals = nkv.vals;
    kv.klens = nkv.klens;
    kv.vlens = nkv.vlens;
    kv.state = nkv.state;
    kv.cap = nc;
    return 0;
}

func kv_put_slot(kv: Kv, key: *u8, klen: int, val: *u8, vlen: int) -> int {
    let mut pos = kv_hash(key, klen, kv.seed) & (kv.cap - 1);
    while $peek64(kv.state.data + pos * 8) == 1 {
        pos = (pos + 1) & (kv.cap - 1);
    }
    $poke64(kv.keys.data + pos * 8, key);
    $poke64(kv.vals.data + pos * 8, val);
    $poke64(kv.klens.data + pos * 8, klen);
    $poke64(kv.vlens.data + pos * 8, vlen);
    $poke64(kv.state.data + pos * 8, 1);
    return pos;
}

# Slot of key, or -1. First tombstone is reused on insert via kv_insert_at.
export func kv_find(kv: Kv, key: *u8, klen: int) -> int {
    let mut pos = kv_hash(key, klen, kv.seed) & (kv.cap - 1);
    while true {
        let st = $peek64(kv.state.data + pos * 8);
        if st == 0 {
            return -1;
        }
        if st == 1 && $peek64(kv.klens.data + pos * 8) == klen &&
            bytes_eq($peek64(kv.keys.data + pos * 8), key, klen) != 0 {
            return pos;
        }
        pos = (pos + 1) & (kv.cap - 1);
    }
    return -1;
}

export func kv_set(kv: Kv, key: *u8, klen: int, val: *u8, vlen: int) -> int {
    let slot = kv_find(kv, key, klen);
    if slot >= 0 {
        $poke64(kv.vals.data + slot * 8, val);
        $poke64(kv.vlens.data + slot * 8, vlen);
        return 0;
    }
    if (kv.count + 1) * 10 > kv.cap * 7 {
        kv_grow(kv);
    }
    let pos = kv_put_slot(kv, key, klen, val, vlen);
    kv.count += 1;
    return pos;
}

export func kv_del(kv: Kv, key: *u8, klen: int) -> int {
    let slot = kv_find(kv, key, klen);
    if slot < 0 {
        return 0;
    }
    $poke64(kv.state.data + slot * 8, 2);
    kv.count -= 1;
    return 1;
}
