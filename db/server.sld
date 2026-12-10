# TCP key-value server in Solidify. One event loop, many connections.
use "kv";
use "../std/buf";
use "../std/io";

# Tunables.
static max_conns: int = 128;
static max_line: int = 8192;
static rate_per_sec: int = 20000;
static burst: int = 40000;
static idle_us: int = 10000000;

static g_kv: Kv = 0;
static g_reqs: int = 0;
static g_tv: *u8 = 0;
static pool: *u8 = 0;
static nconns: int = 0;
static listener: int = 0;

type Conn = {
    fd: int,
    inb: Buf,
    outb: Buf,
    pos: int,
    opos: int,
    tokens: int,
    last: int,
    reqs: int,
    dead: int,
};

func now_us() -> int {
    $gettimeofday(g_tv, 0);
    return $peek64(g_tv) * 1000000 + $peek64(g_tv + 8);
}

func dup_bytes(src: *u8, n: int) -> *u8 {
    let b = $alloc(n + 1);
    $copy(b, src, n);
    $poke8(b + n, 0);
    return b;
}

func tok_eq(p: *u8, n: int, s: []const byte) -> int {
    let mut i = 0;
    while i < n {
        if $peek8(p + i) != $peek8(s + i) {
            return 0;
        }
        i += 1;
    }
    return $peek8(s + n) == 0;
}

func append_int(b: Buf, v: int) -> int {
    if v < 0 {
        buf_put8(b, 45);
        v = -v;
    }
    if v == 0 {
        return buf_put8(b, 48);
    }
    let tmp = $alloc(24);
    let mut n = 0;
    let mut x = v;
    while x > 0 {
        $poke8(tmp + n, 48 + x % 10);
        n += 1;
        x /= 10;
    }
    let mut k = 0;
    while k < n : (k += 1) {
        buf_put8(b, $peek8(tmp + n - 1 - k));
    }
    return n;
}

func reply_err(c: Conn, msg: []const byte) -> int {
    buf_put_cstr(c.outb, "-ERR ");
    buf_put_cstr(c.outb, msg);
    buf_put8(c.outb, 10);
    return 0;
}

func find_byte(p: *u8, n: int, from: int, ch: int) -> int {
    let mut i = from;
    while i < n {
        if $peek8(p + i) == ch {
            return i;
        }
        i += 1;
    }
    return -1;
}

func exec_cmd(c: Conn, line: *u8, n: int) -> int {
    let sp1 = find_byte(line, n, 0, 32);
    let mut cmdlen = n;
    if sp1 >= 0 {
        cmdlen = sp1;
    }
    if tok_eq(line, cmdlen, "PING") != 0 {
        buf_put_cstr(c.outb, "+PONG\n");
        return 0;
    }
    if tok_eq(line, cmdlen, "STATS") != 0 {
        buf_put_cstr(c.outb, "keys ");
        append_int(c.outb, g_kv.count);
        buf_put_cstr(c.outb, " requests ");
        append_int(c.outb, g_reqs);
        buf_put8(c.outb, 10);
        return 0;
    }
    if tok_eq(line, cmdlen, "SET") != 0 {
        if sp1 < 0 {
            return reply_err(c, "usage SET k v");
        }
        let sp2 = find_byte(line, n, sp1 + 1, 32);
        if sp2 < 0 {
            return reply_err(c, "usage SET k v");
        }
        let key = dup_bytes(line + sp1 + 1, sp2 - sp1 - 1);
        let val = dup_bytes(line + sp2 + 1, n - sp2 - 1);
        if kv_find(g_kv, key, sp2 - sp1 - 1) < 0 && g_kv.count >= 1000000 {
            return reply_err(c, "store full");
        }
        kv_set(g_kv, key, sp2 - sp1 - 1, val, n - sp2 - 1);
        buf_put_cstr(c.outb, "+OK\n");
        return 0;
    }
    if tok_eq(line, cmdlen, "GET") != 0 {
        if sp1 < 0 {
            return reply_err(c, "usage GET k");
        }
        let sp2 = find_byte(line, n, sp1 + 1, 32);
        let mut kend = n;
        if sp2 >= 0 {
            kend = sp2;
        }
        let slot = kv_find(g_kv, line + sp1 + 1, kend - sp1 - 1);
        if slot < 0 {
            return reply_err(c, "not found");
        }
        buf_put_bytes(c.outb, $peek64(g_kv.vals.data + slot * 8), $peek64(g_kv.vlens.data + slot * 8));
        buf_put8(c.outb, 10);
        return 0;
    }
    if tok_eq(line, cmdlen, "DEL") != 0 {
        if sp1 < 0 {
            return reply_err(c, "usage DEL k");
        }
        let sp2 = find_byte(line, n, sp1 + 1, 32);
        let mut kend = n;
        if sp2 >= 0 {
            kend = sp2;
        }
        if kv_del(g_kv, line + sp1 + 1, kend - sp1 - 1) != 0 {
            buf_put_cstr(c.outb, "+OK\n");
        } else {
            reply_err(c, "not found");
        }
        return 0;
    }
    return reply_err(c, "unknown command");
}

func take_token(c: Conn, now: int) -> int {
    let mut el = now - c.last;
    if el < 0 {
        el = 0;
    }
    c.last = now;
    c.tokens += el / (1000000 / rate_per_sec);
    if c.tokens > burst {
        c.tokens = burst;
    }
    if c.tokens < 1 {
        return 0;
    }
    c.tokens -= 1;
    return 1;
}

func process_conn(c: Conn, now: int) -> int {
    while true {
        let idx = find_byte(c.inb.data, c.inb.len, c.pos, 10);
        if idx < 0 {
            if c.inb.len - c.pos > max_line {
                reply_err(c, "too large");
                c.dead = 1;
            }
            break;
        }
        let linelen = idx - c.pos;
        if linelen > max_line {
            reply_err(c, "too large");
            c.dead = 1;
            break;
        }
        if take_token(c, now) == 0 {
            reply_err(c, "rate limited");
            c.dead = 1;
            break;
        }
        let lp = c.inb.data + c.pos;
        let mut n = linelen;
        if n > 0 && $peek8(lp + n - 1) == 13 {
            n -= 1;
        }
        exec_cmd(c, lp, n);
        c.reqs += 1;
        g_reqs += 1;
        c.pos = idx + 1;
        if c.outb.len - c.opos > 262144 {
            reply_err(c, "slow reader");
            c.dead = 1;
            break;
        }
    }
    if c.pos > 0 {
        let rest = c.inb.len - c.pos;
        $copy(c.inb.data, c.inb.data + c.pos, rest);
        c.inb.len = rest;
        c.pos = 0;
    }
    return 0;
}

func flush_out(c: Conn) -> int {
    while c.opos < c.outb.len {
        let n = $write(c.fd, c.outb.data + c.opos, c.outb.len - c.opos);
        if n <= 0 {
            return 0;
        }
        c.opos += n;
    }
    c.outb.len = 0;
    c.opos = 0;
    return 0;
}

func conn_at(i: int) -> Conn {
    return $peek64(pool + i * 8);
}

func close_conn(i: int) -> int {
    let c = conn_at(i);
    $close(c.fd);
    nconns -= 1;
    $poke64(pool + i * 8, $peek64(pool + nconns * 8));
    return 0;
}

func add_conn(fd: int, now: int) -> int {
    let c = Conn {
        fd: fd,
        inb: buf_new(8192),
        outb: buf_new(4096),
        pos: 0,
        opos: 0,
        tokens: burst,
        last: now,
        reqs: 0,
        dead: 0,
    };
    $poke64(pool + nconns * 8, c);
    nconns += 1;
    return 0;
}

func set_bit(set: *u8, fd: int) -> int {
    $poke8(set + (fd >> 3), $peek8(set + (fd >> 3)) | (1 << (fd & 7)));
    return 0;
}

func get_bit(set: *u8, fd: int) -> int {
    return ($peek8(set + (fd >> 3)) >> (fd & 7)) & 1;
}

export func main() -> int {
    g_tv = $alloc(16);
    g_kv = kv_new_seed(4096, now_us() & 2147483647);
    pool = $alloc(max_conns * 8);
    let rfds = $alloc(128);
    let tv = $alloc(16);
    let tmp = $alloc(16384);

    listener = $socket(2, 1, 0);
    if listener < 0 {
        return 1;
    }
    let addr = $alloc(16);
    $poke8(addr, 16);
    $poke8(addr + 1, 2);
    $poke8(addr + 2, 67);
    $poke8(addr + 3, 225);
    $poke8(addr + 4, 127);
    $poke8(addr + 7, 1);
    if $bind(listener, addr, 16) < 0 {
        return 2;
    }
    if $listen(listener, 128) < 0 {
        return 3;
    }
    $fcntl(listener, 4, 4);
    println("listening 17377");

    while true {
        let mut i = 0;
        while i < 16 {
            $poke64(rfds + i * 8, 0);
            i += 1;
        }
        set_bit(rfds, listener);
        let mut maxfd = listener;
        i = 0;
        while i < nconns {
            let fd = conn_at(i).fd;
            set_bit(rfds, fd);
            if fd > maxfd {
                maxfd = fd;
            }
            i += 1;
        }
        $poke64(tv, 0);
        $poke64(tv + 8, 100000);
        let ready = $select(maxfd + 1, rfds, 0, tv);
        let now = now_us();

        i = 0;
        while i < nconns {
            let c = conn_at(i);
            if now - c.last > idle_us {
                close_conn(i);
            } else {
                i += 1;
            }
        }

        if ready > 0 and get_bit(rfds, listener) != 0 {
            let nfd = $accept(listener, 0, 0);
            if nfd >= 0 {
                # fd_set holds 1024 bits; refuse anything past it.
                if nfd >= 1000 || nconns >= max_conns {
                    $close(nfd);
                } else {
                    $fcntl(nfd, 4, 4);
                    add_conn(nfd, now);
                }
            }
        }

        i = 0;
        while i < nconns {
            let c = conn_at(i);
            if get_bit(rfds, c.fd) != 0 {
                let n = $read(c.fd, tmp, 16384);
                if n == 0 {
                    close_conn(i);
                    continue;
                }
                if n > 0 {
                    c.last = now;
                    buf_put_bytes(c.inb, tmp, n);
                    process_conn(c, now);
                    if c.dead != 0 {
                        flush_out(c);
                        close_conn(i);
                        continue;
                    }
                }
            }
            i += 1;
        }

        i = 0;
        while i < nconns {
            flush_out(conn_at(i));
            i += 1;
        }
    }
    return 0;
}
