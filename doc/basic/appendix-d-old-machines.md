# Appendix D. For those who knew the old machines

MyNOS BASIC looks like the BASICs of the C64, the MSX and the Spectrum,
and most of what you remember works. What does not, and why:

| On the old machines | Here | Why |
|---|---|---|
| numbers in five bytes, rounded: `0.1 + 0.2 = 0.3` false | exact numbers, fractions; approximate only where they must be, marked `~` | the answers are right |
| a space before positive numbers in `PRINT` | no space | what you print is what you get |
| true is -1 | `TRUE` and `FALSE` are values of their own | conditions are not numbers |
| a variable never set is 0 | an error: `x has no value` | a typing slip is found |
| two letters of a name count | every letter | |
| arrays from 0 (`DIM A(10)` has 11) | from 1, everywhere: lists, texts, `DIM` | one rule |
| `FOR` runs once even when the start is past the end | does not run | |
| `GOTO` anywhere | not into a block or a procedure, checked before `RUN` | a jump that cannot work is found at once |
| tokens in memory, keywords crunched | the program is text | it can be read, sent, compared |
| `SCREEN`, `SPRITE`, `VPOKE`, `POKE`, `PEEK` | not there | no memory map to poke; the screen has its own statements |
| `MID$(A$, 1, 1)` on bytes | on characters, Unicode | `è` is one character |
| `RUN` keeps the screen | `RUN` clears it | a clean start |
| a quote cannot be in a text | written twice: `""` | |

What is new: lists and dictionaries (and JSON), `SUB` and `FUNCTION`
with variables of their own, `WHILE` and block `IF`, labels, `EDIT` for
programs without numbers, `FOR EACH`, `CLOSE`, exact `TIMER`. What
phase 3 will bring: the language models (`ASK$`), the network
(`HTTP$`), MyNOS's services (`CALL`), and the recorder (`TRACE ON`).

```basic
PRINT 0.1 + 0.2 = 0.3; " "; 1 / 3 * 3 = 1
```
```output
TRUE TRUE
```
