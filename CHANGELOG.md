# Changelog

## 0.3.2-aot-macho / 0.2.2-aot-macho

- Fixed hex integer literals containing an `e`/`E` digit (for example `0x1e`) being classified as float tokens. Number classification now requires a fraction or a genuine exponent (`e`/`E` in decimal, `p`/`P` in hex), so hex integers emit integer code.
- The checker now diagnoses access to an unknown field on a struct/class value instead of silently accepting it.
- The checker now diagnoses duplicate top-level definitions (functions, methods, and macros share one namespace) instead of silently keeping the first.
- The checker now diagnoses indexing a scalar value (int, bool, float, void). Indexing arrays, slices, strings, and pointers is unchanged.
- Added Foundry regressions for all four fixes.


## 0.3.1-aot-macho / 0.2.1-aot-macho

- Fixed the lexer treating a sign after `e` as part of a hexadecimal literal. `0x1e-2` now tokenizes as `0x1e`, `-`, `2`; decimal exponents such as `1e2` and hexadecimal exponents such as `0x1ep+2` are unchanged.
- Macro expansion and checking now surface internal table overflow instead of silently dropping entries. A program that exceeds the macro error list or checker tables now fails the build with an explicit diagnostic, so malformed input cannot pass validation by exhausting a fixed-size table.
- `SolidifyAOT.build` is now `pure`.
- Added Foundry regressions for the hex-minus lexing bug and macro error overflow reporting.
