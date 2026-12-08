# 062 - a class holding an array; $push grows the array.
class Bag {
    xs: []int;
    n: int;

    func new() -> Bag {
        return Bag { xs: [], n: 0 };
    }

    func add(self: *Bag, v: int) {
        self.xs = $push(self.xs, v);
        self.n += 1;
    }

    func total(self: *Bag) -> int {
        let mut s = 0;
        for x in self.xs {
            s += x;
        }
        return s;
    }
}

export func main() -> int {
    let mut b: Bag = Bag.new();
    b.add(20);
    b.add(22);
    return b.total();
}
