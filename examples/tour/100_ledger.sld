# 100 - capstone: a ledger class processing an array of transactions.
class Ledger {
    balance: int;
    ops: int;

    func new() -> Ledger {
        return Ledger { balance: 0, ops: 0 };
    }

    func apply(self: *Ledger, amount: int) -> bool {
        self.ops += 1;
        if amount < 0 {
            if self.balance + amount < 0 {
                return false;
            }
        }
        self.balance += amount;
        return true;
    }
}

export func main() -> int {
    let mut ledger: Ledger = Ledger.new();
    let tx = [50, -8, 100, -100];

    for t in tx {
        if not ledger.apply(t) {
            return 1;
        }
    }

    if ledger.balance != 42 {
        return ledger.balance;
    }
    if ledger.ops != 4 {
        return 2;
    }
    return 42;
}
