use "std/io";

export func main() -> int {
    for i in 1..101 {
        if i % 15 == 0 {
            println("FizzBuzz");
        } else if i % 3 == 0 {
            println("Fizz");
        } else if i % 5 == 0 {
            println("Buzz");
        } else {
            print_int(i);
            println("");
        }
    }
    return 0;
}
