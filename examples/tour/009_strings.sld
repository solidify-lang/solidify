# 009 - string literals and the write syscall.
export func main() -> int {
    $write(1, "solidify: strings\n", 18);
    return 42;
}
