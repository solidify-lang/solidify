# 097 - a stack class with an array field.
class Stack {
    xs: []int;
    n: int;

    func new() -> Stack {
        return Stack { xs: [], n: 0 };
    }

    func push(self: *Stack, v: int) {
        self.xs = $push(self.xs, v);
        self.n += 1;
    }

    func pop(self: *Stack) -> int {
        if self.n == 0 {
            return -1;
        }
        self.n -= 1;
        return self.xs[self.n];
    }
}

export func main() -> int {
    let mut s: Stack = Stack.new();
    s.push(20);
    s.push(22);
    let a = s.pop();
    let b = s.pop();
    if a == 22 and b == 20 {
        return 42;
    }
    return 0;
}
