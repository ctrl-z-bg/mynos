# 2. Your first programs

## Lines with numbers

A line that starts with a number does not run at once: the machine
keeps it, as a line of a program.

```session
> 10 PRINT "What is your name";
> 20 INPUT name$
> 30 PRINT "Hello, "; name$; "!"
> RUN
What is your name? ⟨type Ada⟩
Hello, Ada!
Ready.
```

`RUN` runs the program from its first line. `INPUT` waits for a line
from you, and puts it in the variable; a `;` at the end of a `PRINT`
keeps the cursor on the same row, so the question mark of `INPUT` comes
right after the question.

The numbers put the lines in order, whatever order you type them in.
Leave gaps (10, 20, 30) so that you can put lines between them later:

```session
> 10 PRINT "one"
> 30 PRINT "three"
> 20 PRINT "two"
> LIST
10 PRINT "one"
20 PRINT "two"
30 PRINT "three"
Ready.
```

`LIST` shows the program. Keywords come out in capitals, whatever you
typed; the rest is as you wrote it.

## Changing a program

- Type a line with a number that is already there, and it replaces the
  old one. Or list the program, move the cursor onto a line, change it
  and press Enter: the screen editor of chapter 1 works on programs
  too.
- Type a number alone, and its line is deleted.
- `LIST 20` shows one line, `LIST 10-50` a part, `LIST -50` and
  `LIST 50-` the beginning and the end.
- `RENUM` numbers the lines again 10, 20, 30…, and changes the `GOTO`s
  and `GOSUB`s to follow them; `RENUM 100, 5` starts at 100 in steps of
  5.
- `NEW` forgets the program and the variables.

```session
> 10 PRINT "A"
> 20 PRINT "B"
> 10
> LIST
20 PRINT "B"
Ready.
> RENUM
Ready.
> LIST
10 PRINT "B"
Ready.
```

## Running and stopping

`RUN` starts from a clean state: no variables, and a clear screen. When
the program ends, its variables are still there, and you can look at
them:

```session
> 10 total = 0
> 20 FOR i = 1 TO 10 : total = total + i : NEXT
> RUN
Ready.
> PRINT total
55
Ready.
```

Esc stops a running program and tells you where it was. `CONT` goes on
from there, if you have not changed the program meanwhile:

```session
> 10 n = 0
> 20 n = n + 1 : GOTO 20
> RUN
⟨Esc⟩
Break in 20
Ready.
> PRINT n > 0
TRUE
Ready.
> CONT
⟨Esc⟩
Break in 20
Ready.
```

`STOP` in a program stops it in the same way, where you put it, so that
you can look at the variables; `END` ends it.

## Errors in programs

When a program stops on an error, the machine names the line:

```session
> 10 x = 5
> 20 PRINT x / (x - 5)
> RUN
Division by zero in 20
Ready.
```

Before it runs anything, `RUN` reads the whole program: a line that is
not BASIC, or a `GOTO` to a line that is not there, is found at once.

## Finding mistakes: STEP, BREAK, STEP BACK

The machine can run a program a statement at a time. `STEP` runs one
and stops before the next, writing it; at `Ready.` you look at the
variables, or change them, and `STEP` again, or `CONT` to go on.
`STEP` with no program stopped starts it and stops before its first
statement; `STEP 2` runs two.

```session
> 10 total = 0
> 20 FOR i = 1 TO 3
> 30   total = total + i
> 40 NEXT
> 50 PRINT total
> STEP
In 10: total = 0
Ready.
> STEP 2
In 30: total = total + i
Ready.
> PRINT i; " "; total
1 0
Ready.
> STEP
In 40: NEXT
Ready.
> PRINT total
1
Ready.
> CONT
6
Ready.
> STEP BACK
In 50: PRINT total
Ready.
> STEP BACK 2
In 30: total = total + i
Ready.
> PRINT i; " "; total
3 3
Ready.
```

`BREAK 50` stops the program each time it comes to line 50, as if you
had pressed Esc there. `BREAK` alone lists the lines, `BREAK OFF 50`
forgets one, `BREAK OFF` all of them.

And the machine can go back, as the end of the example shows. `STEP
BACK` undoes the last statement: the variables, the loops, the screen
are as they were before it. `STEP BACK 5` undoes five. It works after
the program ended, and after an error too, where `CONT` cannot: go
back, look, change what was wrong, and go on.

To go back, the machine runs the program again from its start, without
showing it, to the statement you asked for; what came from outside the
first time (what you typed for `INPUT`, the keys, the time, the model's
and the network's answers) is taken from what it kept of the run. What
has left the machine is not undone: a question to the model was asked,
a page was fetched. The machine says so: `Not undone: the ASK$ of 10`.

## Keeping programs

`SAVE "name"` writes the program to the disk, `LOAD "name"` reads it
back, `DIR` lists what is there. They work in the folder
`/home/user/basic` (the machine makes it the first time), and add `.bas` to
the name. `RUN "name"` loads a program and runs it.

A program on the disk is plain text, as `LIST` shows it: you can read
it, change it and send it with anything else in MyNOS, and type
`basic name.bas` in a Terminal to start the machine with it running.

## Programs without numbers: EDIT

Line numbers are useful at `Ready.`, but a longer program reads better
without them. `EDIT` turns the screen into a page of the program:

```
 EDIT guess.bas          line 3
secret = RND(100)
PRINT "I thought of a number."
INPUT "Your guess"; g
…

 Esc Ready.  F5 RUN
```

Here typing inserts, Enter splits a line in two (keeping its
indentation), and Backspace at the start of a line joins it to the one
above; the arrows, Home, End, Page Up and Page Down move. Esc goes back
to `Ready.` with the program changed; F5 (or Ctrl-R) runs it.

A program without numbers cannot be changed line by line at `Ready.`,
but it can do everything else. When an error happens in it, the machine
names the line by its place in the text, as `EDIT` shows it at the top:

```basic
x = 5
y = 0
PRINT x / y
```
```output
Division by zero at line 3
```

To jump to a place in a program without numbers, give the place a
name, a label: a name and a colon at the start of a line. Chapter 5
shows them at work.
