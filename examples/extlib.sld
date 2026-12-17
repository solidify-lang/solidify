use "std/io";
use "extsub.sld";
export func lib_add(a: int, b: int) -> int { return sub_add(a, b) + 1; }
export func shout(s: []const byte) -> int {
    print(s);
    $println("!");
    return 0;
}
