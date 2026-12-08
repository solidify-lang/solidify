# 029 - Fibonacci by double recursion.
func fib(n: int) -> int {
    if n < 2 {
        return n;
    }
    return fib(n - 1) + fib(n - 2);
}

export func main() -> int {
    return fib(10) - 13;   # 55 - 13
}
