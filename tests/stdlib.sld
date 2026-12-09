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

    print("stdlib ");
    print_int(g * 7);
    println("");
    return 42;
}
