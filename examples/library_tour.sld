use "std/assert";
use "std/io";
use "std/math";
use "std/sort";
use "std/str";

export func main() -> int {
    let mut xs = [9, 2, 7, 1, 8, 3];
    sort(xs);

    require(xs[0] == 1 and xs[5] == 9);
    require(sum(xs) == 30);
    require(gcd(84, 36) == 12);
    require(parse_int("2026") == 2026);
    require(str_eq("solid", "solid"));

    print("sorted: ");
    for i, v in xs {
        if i > 0 { print(", "); }
        print_int(v);
    }
    println("");
    return 42;
}
