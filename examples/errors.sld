# Errors are values. No exceptions, no unwinding, no hidden errno.

use "std/io";

errors ParseError = { Empty, BadDigit, Overflow };

func parse_byte(s: []const byte) -> ParseError !! u8 {
    if s.len == 0 { raise error.Empty; }

    let mut n: u32 = 0;
    for c in s {
        if c < '0' or c > '9' { raise error.BadDigit; }
        n = n * 10 + (c - '0');
        if n > 255 { raise error.Overflow; }
    }
    return n as u8;
}

export func main() -> int {
    let value = parse_byte("42") rescue |e| {
        io.puts("bad byte");
        return 1;
    };
    return 0;
}
