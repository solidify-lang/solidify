use "std/io";
type Point = { x: int, y: int };
class Counter {
    n: int;
    func bump(self: *Counter) -> int {
        self.n += 1;
        return self.n;
    }
}
type Token = enum {
    Eof,
    Number(value: int),
};
static base: int = 40;
export func main() -> int {
    let p = Point { x: 3, y: 4 };
    print_int(p.x + p.y);
    $println("");
    p.x = 10;
    print_int(p.x);
    $println("");
    let c = Counter { n: base };
    print_int(c.bump());
    $println("");
    print_int(c.bump());
    $println("");
    let t = Number(42);
    match t {
        Eof => { print_int(-1); },
        Number(n) => { print_int(n); },
        otherwise => { print_int(-2); },
    }
    $println("");
    let arr = [1, 2, 3];
    let ptr = &arr[1];
    print_int(*ptr);
    $println("");
    let mut v = 5;
    let pv = &v;
    *pv = 9;
    print_int(v);
    $println("");
    *pv += 1;
    print_int(v);
    $println("");
    return 0;
}
