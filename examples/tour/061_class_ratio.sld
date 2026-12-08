# 061 - a rational number class.
class Ratio {
    num: int;
    den: int;

    func make(num: int, den: int) -> Ratio {
        return Ratio { num: num, den: den };
    }

    func value(self: *Ratio) -> int {
        return self.num / self.den;
    }

    func scale(self: *Ratio, k: int) {
        self.num *= k;
    }
}

export func main() -> int {
    let mut r: Ratio = Ratio.make(21, 1);
    r.scale(2);
    return r.value();   # 42 / 1
}
