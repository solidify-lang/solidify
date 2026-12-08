# 094 - count primes below 50 with a sieve.
export func main() -> int {
    let mut flags = [];
    for i in 0..50 {
        flags = $push(flags, 1);
    }
    flags[0] = 0;
    flags[1] = 0;

    let mut p = 2;
    while p * p < 50 {
        if flags[p] == 1 {
            let mut m = p * p;
            while m < 50 {
                flags[m] = 0;
                m += p;
            }
        }
        p += 1;
    }

    let mut count = 0;
    for i in 0..50 {
        if flags[i] == 1 {
            count += 1;
        }
    }
    # 15 primes below 50
    return count * 3 - 3;
}
