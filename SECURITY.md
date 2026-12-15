# Security review

## Scope

Compiler contracts in `src/`, AOT/Mach-O pipeline, and the browser tooling that consumes compiler output. Review date: 2026-12-16.

## Findings fixed

### Lexer mis-tokenized hexadecimal subtraction (correctness, medium)

`SolidifyLexer.scanNumber` consumed a `+` or `-` after any `e`, `E`, `p`, or `P`, even when the character was a hex digit. `0x1e-2` became a single token instead of `0x1e` and `2`, so a program could compile to the wrong executable. The sign is now consumed only for a genuine exponent marker (`p`/`P` in hex mode, `e`/`E` in decimal) followed by a digit. Verified with `foundry`-style regressions in `src/AOT.t.sol`.

### Silent fixed-table overflow in macro expansion and checking (validation bypass, high)

Macro expansion capped diagnostics at 48 entries and the checker capped its symbol/type/binding tables, silently dropping any excess. Crafted source could push real errors past the cap and still produce an executable from a partially validated AST. Both paths now set an overflow flag and emit an explicit diagnostic so the build fails. Verified by an EVM harness with 60 failing macros: output is `macro: error list truncated` and `macho` is empty.

## Hardening applied elsewhere

- `SolidifyAOT.build` and `stats`/`output` are `pure`/view-friendly; no state mutation from untrusted callers.
- No `delegatecall`, `selfdestruct`, `tx.origin`, inline assembly, or unchecked arithmetic blocks in the Solidity sources.
- Pragma is pinned to `^0.8.24` across all sources.

## Remaining observations

- The compiler contracts are large (about 144 KB runtime code) and exceed EIP-170, so they are intended for local/off-chain `eth_call` use rather than mainnet deployment. This is documented, not a vulnerability.
- `SolidifyCompiler.compile` increments a public `runs` counter. Anyone can call it; callers pay gas for the write. If the counter is used for authorization anywhere, that integration must add its own access control.
- Solidity's checked arithmetic reverts on oversized literals; a very long numeric literal can therefore revert instead of returning a diagnostic. Callers should treat a compiler revert as a failed build.

## C tooling (turboQS)

The C compiler and VM used fixed-size arrays for tokens, IR instructions, strings, locals, frames, and iterators. Writes are now bounds-checked and fail closed with a diagnostic instead of corrupting adjacent memory. No `strcpy`/`sprintf`/`system`/`popen` is used in the final sources.
