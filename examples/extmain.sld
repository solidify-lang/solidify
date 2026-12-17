use "std/io";
use "extlib.sld";
export func main() -> int {
    print_int(lib_add(20, 21));
    $println("");
    shout("ext");
    return 0;
}
