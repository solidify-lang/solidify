use "std/assert";
use "std/io";
use "std/math";
use "std/sort";

export func main() -> int {
    let mut xs = [3, 1, 4, 1, 5];
    sort(xs);
    require(xs[0] == 1);
    require(xs[4] == 5);

    let g = gcd(42, 30);
    require(g == 6);
    require(parse_int("-123") == -123);

    let wbuf = $alloc(16);
    $poke8(wbuf, 115);
    $poke8(wbuf + 1, 111);
    $poke8(wbuf + 2, 108);
    $poke8(wbuf + 3, 105);
    $poke8(wbuf + 4, 100);
    require(write_file("out/stdlib_io.tmp", wbuf, 5) == 5);
    let rbuf = $alloc(16);
    require(read_file("out/stdlib_io.tmp", rbuf, 16) == 5);
    require($peek8(rbuf) == 115 and $peek8(rbuf + 4) == 100);

    print("stdlib ");
    print_int(g * 7);
    println("");
    return 42;
}
