# Appendix A. Error messages

An error stops the program and is written in orange, with where it
happened: `in 30` for a line with a number, `at line 3` for one
without (its place in the text, as `EDIT` counts), nothing for a line
typed at `Ready.`; in a task, its number after: `in 30 (task 2)`. The program's variables stay, to be looked at.

| Message | What happened |
|---|---|
| `A block cannot begin or end in a one-line IF` | a `FOR`, `WHILE` or `IF … THEN` block opened (or closed) in the statements of a one-line `IF` |
| `A name of letters, digits, - and _` | `SHARE`'s name has other characters |
| `A sprite: up to 16 rows of up to 16 of . # 0-9 A-F` | `SPRITE`'s list is not a pattern |
| `ASC of an empty text` | `ASC("")` |
| `Bad music: … at n` | `PLAY`'s music has a mistake at its n-th character |
| `Break` | Esc, or `STOP`: not an error, but said the same way; `CONT` goes on |
| `Can't continue` | `CONT` after an end, an error, or a change to the program |
| `Can't go back: the program started a task` | `STEP BACK` over a run with `SPAWN`: the order of the tasks' messages cannot be had again |
| `Can't go back: the program was changed` | `STEP BACK` after a line was typed into the program, or it was loaded |
| `Cannot assign to NAME` | `NAME` is a procedure |
| `Cannot go back: the program went another way` | `STEP BACK` ran the program again, and it read something the machine had not kept |
| `Cannot link with 10.0.9.10` | `LINK(address$)` found no machine waiting there |
| `Cannot share: …` | `SHARE` could not write into `/var/www/basic` |
| `Cannot wait for a link: …` | `LINK` could not wait on port 6502 (another program waits there) |
| `DIM of -1 elements` | `DIM` with a size below 0 |
| `Division by zero` | `/`, `\` or `MOD` by 0 |
| `ELSE without IF`, `ELSEIF without IF`, `ELSEIF after ELSE`, `Two ELSEs`, `Two CATCHes`, `END TRY without TRY` | a block's parts in the wrong place |
| `END IF without IF`, `NEXT without FOR`, `END WHILE without WHILE` | a block closed that was not open |
| `FOR needs a name without $` | `FOR a$ = …`: a loop counts numbers |
| `FOR without NEXT`, `WHILE without END WHILE`, `IF without END IF` | a block still open at the end |
| `GLOBAL is for SUBs and FUNCTIONs` | `GLOBAL` in the main program, where every name is already the program's |
| `GOSUB too deep (1000)` | 1000 `GOSUB`s waiting for their `RETURN` |
| `GOTO into a FOR block` (`WHILE`, `IF`) | a jump into the middle of a block, from outside it |
| `GOTO into a SUB`, `GOTO out of a SUB` (`FUNCTION`) | a jump across a procedure's edge |
| `HTTP 404 Not Found` (and others) | `HTTP$`'s answer was not a success |
| `Index 1.5 is not an integer` | a position that is not a whole number |
| `Index 5 out of 1 to 3` | an element that is not there |
| `Link lost` | `SEND` or `RECEIVE` with a `LINK` whose other end ended, or whose network went |
| `Model limit reached (100 questions)`, `(200000 tokens)` | the session's model limits (`LIMIT`) |
| `NAME ended without RETURN` | a `FUNCTION` reached its end, or `EXIT FUNCTION`, without a value |
| `NAME takes 2 arguments` | a procedure called with another number of values |
| `Network error: …` | the host was not found, the connection failed… |
| `No answer from the model (60 s)` (the network, a service) | nothing came in time |
| `No break point at 50` | `BREAK OFF 50` with no `BREAK 50` |
| `No character 1114112` | `CHR$` of a number that is no character |
| `No error to explain` | `EXPLAIN` with no error since the last `RUN` |
| `No file /home/user/basic/x.bas` | `LOAD` or `RUN "x"` found nothing |
| `No help for NAME`, `No manual here` | `HELP` of a word the reference does not have; a machine without the package's manual |
| `No key "x"` | a dictionary without that key |
| `No language model (llm.env)` | MyNOS has no model configured |
| `No line 100`, `No label again` | a jump to a line that is not there |
| `No more steps back` | `STEP BACK` past the program's start |
| `No network` | `LINK` on a MyNOS whose network service is not running |
| `No program to go back in` | `STEP BACK` with no program run since `NEW` or `LOAD` |
| `No program to share` | `SHARE` with no program in memory |
| `No request x/y`, `No service x` | `CALL` or `DESCRIBE` of something not there |
| `No sprite 7 (SPRITE 7, ...)` | `PUT SPRITE` of a pattern never made |
| `No SUB name`, `No FUNCTION name` | a call to a procedure that is not there |
| `No SUB or FUNCTION name` | `SPAWN` of a procedure that is not there |
| `No task 9` | `SEND` to a task that never was |
| `Not a list of programs` | `DIR "http://…"` of a machine that shares no programs (no `/basic/index.json`) |
| `Not a number: "x"` | `VAL` or `READ` of a text that is not a number |
| `Not a URL: "…"` | `HTTP$` or `LOAD` of a text that is not an address |
| `Not allowed: a link` | N to "Allow another machine to link with this one?" |
| `Not allowed: example.test` | you answered N (or nobody could answer: `basic -p` without `--allow`) |
| `Not in the record: "…"` | `REPLAY` met a question the last run did not ask there |
| `Not JSON at character n` | `JSON` of a text that is not JSON |
| `Not run` | N to `Run it?`, after `RUN "http://…"` |
| `Not shared`, `Not shared: name` | N to `SHARE`'s question; `SHARE OFF` of a program not shared |
| `Number too large (use APPROX)` | an exact number past 10 000 digits |
| `Only the program reads the keys` | `INPUT` or `INKEY$` in a task: the keys are task 0's |
| `Out of DATA` | `READ` after the last `DATA` |
| `Out of domain in SQR` (and others) | a value the function does not accept: `SQR(-1)`, `LOG(0)`, `COLOR 16` |
| `Overflow`, `Overflow in EXP` | an approximate number past what a double holds |
| `RETURN with a value outside a FUNCTION` | |
| `RETURN without GOSUB` | `RETURN` with no `GOSUB` waiting |
| `SEND task, value`, `STEP n, STEP BACK n`, `LIMIT questions, tokens`, `RENUM start, step`, `LIST 10, LIST 10-50` | the statement or command written otherwise: the message says how |
| `Syntax error: …` | a line that is not BASIC; the rest says what was expected |
| `Text without its closing quote` | a quote opened and not closed |
| `The recorder is busy` | another program records |
| `Too deep (10000 calls)` | procedures calling each other 10 000 deep |
| `Too large (1000000 elements)`, `Too large (16000000 characters)` | a list, a dictionary or a text past the machine's limits |
| `Too many tasks (16)` | a 17th task while 16 run |
| `TRY without CATCH`, `TRY without END TRY`, `CATCH without TRY` | a `TRY` block not whole |
| `Two lines 10`, `Two labels again`, `Two procedures called X` | the same name twice |
| `Type mismatch` | a value of the wrong kind: text where a number goes, text into a name without `$`, a list as a condition |
| `x has no value` | a variable read before it was given one |

```basic
PRINT "five" * 2
```
```output
Type mismatch at line 1
```
