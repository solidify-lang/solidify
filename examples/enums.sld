# Tagged unions and exhaustive matching.

use "std/io";

type Token = enum {
    Eof,
    Ident(text: []const byte),
    Number(value: i64),
};

func inspect(t: Token) -> void {
    match t {
        Eof => io.puts("end"),
        Ident(s) => io.puts(s),
        Number(n) => io.puts("number"),
        otherwise => io.puts("?"),
    }
}

export func main() -> int {
    let t = Token.Ident("abc");
    inspect(t);
    return 0;
}
