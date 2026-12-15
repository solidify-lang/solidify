# Changelog

## 0.3.1-aot-macho / 0.2.1-aot-macho

- Fixed the lexer treating a sign after `e` as part of a hexadecimal literal. `0x1e-2` now tokenizes as `0x1e`, `-`, `2`; decimal exponents such as `1e2` and hexadecimal exponents such as `0x1ep+2` are unchanged.
- Macro expansion and checking now surface internal table overflow instead of silently dropping entries. A program that exceeds the macro error list or checker tables now fails the build with an explicit diagnostic, so malformed input cannot pass validation by exhausting a fixed-size table.
- `SolidifyAOT.build` is now `pure`.
- Added Foundry regressions for the hex-minus lexing bug and macro error overflow reporting.
