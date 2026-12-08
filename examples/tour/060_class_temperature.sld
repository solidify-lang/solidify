# 060 - a class with two representations.
class Temperature {
    celsius: int;

    func from_celsius(c: int) -> Temperature {
        return Temperature { celsius: c };
    }

    func fahrenheit(self: *Temperature) -> int {
        return self.celsius * 9 / 5 + 32;
    }

    func bump(self: *Temperature, d: int) {
        self.celsius += d;
    }
}

export func main() -> int {
    let mut t: Temperature = Temperature.from_celsius(10);
    t.bump(-5);
    if t.fahrenheit() == 41 {
        return 42;
    }
    return 0;
}
