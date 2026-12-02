# 6. Lists and dictionaries

## Lists

A list keeps several values in order. Write it between square brackets;
take an element by its position, from 1:

```basic
planets = ["Mercury", "Venus", "Earth"]
PRINT planets
PRINT planets[3]
PRINT LEN(planets)
APPEND planets, "Mars"
PRINT planets[LEN(planets)]
REMOVE planets, 1
PRINT planets
```
```output
["Mercury", "Venus", "Earth"]
Earth
3
Mars
["Venus", "Earth", "Mars"]
```

`APPEND` adds at the end, `REMOVE l, i` takes the i-th out. `+` joins two
lists. A list can hold anything, other lists too; `l(i)`, with round
brackets, is the old way to write `l[i]`.

A position outside the list is an error, which says what it could have
been:

```basic
l = [5, 6]
PRINT l[3]
```
```output
Index 3 out of 1 to 2 at line 2
```

## Arrays: DIM

`DIM` makes a list of zeros (or of empty texts, for a `$` name), as the
arrays of the old BASICs; two sizes make a table, a list of lists:

```basic
DIM score(5)
score(2) = 10
PRINT score
DIM board(3, 3)
board(2, 2) = 1
PRINT board
DIM names$(2)
names$(1) = "Ada"
PRINT names$
```
```output
[0, 10, 0, 0, 0]
[[0, 0, 0], [0, 1, 0], [0, 0, 0]]
["Ada", ""]
```

`board(2, 2)` is the same as `board[2][2]`.

## Going through a list: FOR EACH

```basic
total = 0
FOR EACH n IN [3, 4, 5]
  total = total + n
NEXT
PRINT total
FOR EACH c$ IN "abc"
  PRINT UPPER$(c$);
NEXT
PRINT
```
```output
12
ABC
```

`FOR EACH` goes through a list's elements, or a text's characters.

## Dictionaries

A dictionary keeps values under names, its keys. Write it between
braces; the keys are texts, and keep the order you gave them in.

```basic
game = {"title": "Elite", "year": 1984}
PRINT game["title"]
PRINT game.year
game.price = 15
PRINT game
PRINT HAS(game, "author")
PRINT KEYS(game)
FOR EACH k$ IN KEYS(game)
  PRINT k$; " = "; game[k$]
NEXT
```
```output
Elite
1984
{"title": "Elite", "year": 1984, "price": 15}
FALSE
["title", "year", "price"]
title = Elite
year = 1984
price = 15
```

`d.key` is the same as `d["key"]`, the key exactly as written (keys
depend on case). Giving a value to a key that is not there adds it;
reading one that is not there is an error; `HAS` asks first, and
`REMOVE d, key$` takes a key out.

A text taken out of a structure goes into a `$` name; the other values
into names without it:

```basic
game = {"title": "Space invaders", "year": 1978}
title$ = game.title
year = game.year
PRINT title$; ", "; year
```
```output
Space invaders, 1978
```

## Values, not shared

Lists and dictionaries behave as numbers do: giving one to another
variable gives it a copy, and changing one does not change the other.

```basic
a = [1, 2, 3]
b = a
APPEND b, 4
PRINT a
PRINT b
```
```output
[1, 2, 3]
[1, 2, 3, 4]
```

(Inside, the machine shares them until one changes: copying a long list
costs nothing until then.)

## JSON

JSON is how the network and the language models write their data.
`JSON(a$)` reads it into lists and dictionaries; `JSON$(x)` writes it.
Numbers stay exact both ways:

```basic
j = JSON("{""name"": ""Ada"", ""langs"": [""BASIC"", ""OCaml""], ""score"": 0.1}")
PRINT j.langs[2]
PRINT j.score + 0.2 = 0.3
PRINT JSON$({"ok": TRUE, "list": [1, 2.5]})
```
```output
OCaml
TRUE
{"ok":true,"list":[1,2.5]}
```

A fraction that has no exact decimal, such as 1/3, cannot be written in
JSON: `JSON$` asks you to `ROUND` it first. JSON's `null` has no value
in BASIC, and is an error for now.
