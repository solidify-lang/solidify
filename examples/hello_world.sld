# Smallest runnable hello world: $write is fd, buffer, byte count.
export func main() -> int {
    $write(1, "Hello, world!\n", 14);
    return 0;
}
