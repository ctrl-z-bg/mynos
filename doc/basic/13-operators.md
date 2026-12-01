# 13. Operators

From the one that binds tightest to the loosest:

| Operators | | |
|---|---|---|
| `^` | power | from the right: `2^3^2` is `2^9`; tighter than a minus before it: `-3^2` is -9 |
| `-` | minus, before a number | |
| `*` `/` `\` `MOD` | times, divided by, whole division, remainder | from the left |
| `+` `-` | plus (and joining texts and lists), minus | from the left |
| `=` `<>` `<` `>` `<=` `>=` | comparisons | give `TRUE` or `FALSE` |
| `NOT` | not | |
| `AND` | and | stops at the first false |
| `OR` | or | stops at the first true |

Brackets change the order. `=` compares exact values; texts compare by
their characters' codes; `=` and `<>` also compare lists and
dictionaries, element by element. `<` and the others compare numbers or
texts, not one with the other.

```basic
PRINT 2 ^ 3 ^ 2; " "; -3 ^ 2; " "; (-3) ^ 2
PRINT 7 \ 2; " "; 7 MOD 2; " "; 7 / 2 MOD 1
PRINT 1 + 2 * 3; " "; (1 + 2) * 3
PRINT "ab" + "cd"; " "; [1] + [2, 3]
PRINT 1 < 2 AND "b" > "a"; " "; [1, 2] = [1, 2]
```
```output
512 -9 9
3 1 0.5
7 9
abcd [1, 2, 3]
TRUE TRUE
```

Comparing a number with a text, or adding them, is `Type mismatch`;
dividing by zero, with `/`, `\` or `MOD`, is `Division by zero`.
