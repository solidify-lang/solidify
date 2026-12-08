# Solidify example tour

100 small programs, numbered by topic. Every one is self-checking: `main` returns
42 when its assertions hold, and a diagnostic value otherwise.

They use only the lowered native subset, so each file builds to a Mach-O x86-64
executable and runs on macOS directly (or under `tools/run-macho.py` elsewhere).

```powershell
powershell -File tools/test-tour.ps1
```

Or one at a time:

```powershell
powershell -File tools/build-aot.ps1 -NoCache -Files examples/tour/001_hello.sld
python tools/run-macho.py out/001_hello.out --expect 42
```

## Basics

| File | Demonstrates |
|---|---|
| `001_hello` | the smallest program: main's return value is the exit status. |
| `002_arithmetic` | integer arithmetic and precedence. |
| `003_variables` | bindings, mutation, and copying a value. |
| `004_compound` | every compound assignment operator. |
| `005_comparisons` | comparison operators produce booleans. |
| `006_logic` | boolean logic: and, or, not. |
| `007_bitwise` | bitwise operators on 64-bit words. |
| `008_chars` | character literals are integer byte values. |
| `009_strings` | string literals and the write syscall. |
| `010_negative` | unary minus, remainder, and signed words. |

## Control flow

| File | Demonstrates |
|---|---|
| `011_if_else` | if/else selects one branch. |
| `012_else_if` | else-if chains. |
| `013_while_sum` | while loop with an explicit counter. |
| `014_while_step` | while with a continuation step: (i += 1). |
| `015_loop_break` | loop runs until break fires. |
| `016_continue` | continue skips the rest of the loop body. |
| `017_for_range` | for over a half-open range. |
| `018_for_bounds` | range bounds are expressions evaluated once. |
| `019_for_slice` | for over every element of an array. |
| `020_nested_loops` | nested for loops. |
| `021_fizzbuzz_sum` | FizzBuzz condition without printing. |
| `022_collatz` | Collatz stopping time for 27. |
| `023_gcd` | Euclid's algorithm. |
| `024_lcm` | least common multiple built on gcd. |
| `025_prime_count` | count primes below 30. |

## Functions and recursion

| File | Demonstrates |
|---|---|
| `026_function_basic` | a function with a return value. |
| `027_many_params` | six parameters, pushed right to left. |
| `028_recursion` | factorial by recursion. |
| `029_fib` | Fibonacci by double recursion. |
| `030_mutual_recursion` | mutually recursive functions. |
| `031_ackermann` | nested recursion: Ackermann(2, 3) = 9. |
| `032_power` | fast exponentiation by squaring. |
| `033_sum_to` | a helper with a loop. |
| `034_min_max` | two small helpers. |
| `035_clamp` | clamp a value into a range. |
| `036_abs` | absolute value. |
| `037_sign` | three-way sign function. |
| `038_digit_sum` | sum the decimal digits of a number. |
| `039_reverse_digits` | reverse the decimal digits. |
| `040_palindrome` | a number is a palindrome if it equals its reverse. |

## Structs

| File | Demonstrates |
|---|---|
| `041_struct_basic` | declare a struct and use a struct literal. |
| `042_struct_write` | write struct fields after construction. |
| `043_struct_nested` | nested struct values and nested field writes. |
| `044_struct_ptr` | pass a struct pointer and mutate the object. |
| `045_struct_return` | a function that returns a struct. |
| `046_struct_array` | an array of struct values. |
| `047_struct_compound` | compound assignment to struct fields. |
| `048_struct_swap` | swap two fields with a temporary. |
| `049_struct_midpoint` | return a struct built from two arguments. |
| `050_struct_area` | struct passed by value (the pointer word) to a function. |
| `051_struct_scale` | scale a rectangle through a pointer parameter. |
| `052_struct_dot` | compute a dot product with two structs. |

## Classes

| File | Demonstrates |
|---|---|
| `053_class_basic` | a class is a record with methods; self is explicit. |
| `054_class_method_args` | methods take ordinary arguments after self. |
| `055_class_mutate` | methods can mutate fields through *Class. |
| `056_class_new` | class-level functions, the Solidify spelling of a constructor. |
| `057_class_counter` | call a method repeatedly from a loop. |
| `058_class_account` | a tiny bank account with deposit and withdraw. |
| `059_class_point` | a method that calls another method on self. |
| `060_class_temperature` | a class with two representations. |
| `061_class_ratio` | a rational number class. |
| `062_class_array_field` | a class holding an array; $push grows the array. |
| `063_class_two` | two classes can have methods with the same name. |
| `064_class_static` | class-level functions need no instance. |
| `065_class_composition` | composition: a class field holding another class instance. |

## Arrays

| File | Demonstrates |
|---|---|
| `066_array_literal` | array literals and indexing. |
| `067_array_write` | assign into an array element. |
| `068_array_len` | .len reads the length word. |
| `069_array_sum` | sum an array with for. |
| `070_array_max` | find the largest element. |
| `071_array_min` | find the smallest element. |
| `072_array_count` | count the even elements. |
| `073_array_push` | $push returns a new, one-element-longer array. |
| `074_array_push_loop` | grow an array in a loop. |
| `075_array_reverse` | reverse an array in place. |
| `076_array_bubble` | bubble sort an array in place. |
| `077_array_search` | linear search returns an index or -1. |
| `078_array_binary` | binary search a sorted array. |
| `079_array_struct_sum` | sum fields across an array of structs. |
| `080_array_push_struct` | $push struct pointers into an initially empty array. |

## Pointers, memory, and I/O

| File | Demonstrates |
|---|---|
| `081_alloc_peek` | allocate bytes and read them back. |
| `082_pointer_bytes` | store character bytes in a raw buffer. |
| `083_copy_bytes` | copy bytes with the $copy intrinsic. |
| `084_pointer_stride` | pointer arithmetic with a byte stride. |
| `085_write_stdout` | write a line to standard output. |
| `086_byte_string` | build a byte string in memory, then write it. |
| `087_file_read` | open, read, and close a file. |
| `088_file_size` | read a file and inspect its length and last byte. |
| `089_copy_string` | copy a string literal into a buffer and write it. |
| `090_memory_fill` | fill memory in a loop, then checksum it. |
| `091_checksum` | byte checksum of a string literal. |
| `092_file_write_read` | write a file, close it, reopen it, and read it back. |

## Algorithms and small programs

| File | Demonstrates |
|---|---|
| `093_array_insertion` | insertion sort an array in place. |
| `094_sieve` | count primes below 50 with a sieve. |
| `095_matrix` | 2x2 matrix determinant with a struct. |
| `096_catalan` | the fifth Catalan number: C(10,5) / 6 = 42. |
| `097_class_stack` | a stack class with an array field. |
| `098_token_count` | a tiny token counter over a string literal. |
| `099_rpn` | a single-digit RPN calculator: "9 8 - 7 * 6 *" = 42. |
| `100_ledger` | capstone: a ledger class processing an array of transactions. |
