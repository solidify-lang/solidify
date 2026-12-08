# 074 - grow an array in a loop.
export func main() -> int {
    let mut squares = [];
    for i in 0..6 {
        squares = $push(squares, i * i);
    }
    let mut total = 0;
    for x in squares {
        total += x;
    }
    # 0+1+4+9+16+25 = 55
    return total - 13;
}
