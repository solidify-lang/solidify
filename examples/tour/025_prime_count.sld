# 025 - count primes below 30.
func is_prime(n: int) -> bool {
    if n < 2 {
        return false;
    }
    let mut d = 2;
    while d * d <= n {
        if n % d == 0 {
            return false;
        }
        d += 1;
    }
    return true;
}

export func main() -> int {
    let mut count = 0;
    for i in 2..30 {
        if is_prime(i) {
            count += 1;
        }
    }
    # 2,3,5,7,11,13,17,19,23,29 = 10 primes
    return count * 4 + 2;
}
