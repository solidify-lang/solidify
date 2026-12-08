# 058 - a tiny bank account with deposit and withdraw.
class Account {
    balance: int;

    func open() -> Account {
        return Account { balance: 0 };
    }

    func deposit(self: *Account, n: int) {
        self.balance += n;
    }

    func withdraw(self: *Account, n: int) -> bool {
        if self.balance < n {
            return false;
        }
        self.balance -= n;
        return true;
    }

    func get(self: *Account) -> int {
        return self.balance;
    }
}

export func main() -> int {
    let mut a: Account = Account.open();
    a.deposit(50);
    if not a.withdraw(8) {
        return 0;
    }
    if a.withdraw(1000) {
        return 1;
    }
    return a.get();   # 42
}
