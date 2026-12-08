use "std/io";

export func main() -> int {
    let mut i = 1;
    while i <= 100 : (i = i + 1) {
        if i % 15 == 0 { io.puts("FizzBuzz"); }
        else if i % 3 == 0 { io.puts("Fizz"); }
        else if i % 5 == 0 { io.puts("Buzz"); }
        else { io.puts("42"); }
    }
    return 0;
}
