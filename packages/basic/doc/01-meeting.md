# 1. Meeting the machine

## Switching on

In MyNOS's graphical session, open a Terminal and type `basic`, or
choose MyNOS BASIC in the Packages window. A window opens, night blue
inside a border, and the machine greets you:

```
MyNOS BASIC 1.0
▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀

143 MB free, numbers exact
Model: none   Network: up

Ready.
█
```

The stripe shows the sixteen colours the machine can draw with (the
one that matches the background cannot be seen). The next lines say how
much memory MyNOS has free, and whether a language model and the
network are there. `Ready.` means the machine waits for you, and the
blinking block is the cursor: what you type appears there.

MyNOS can also start the machine on the whole screen, as a home
computer was: `basic --full` from the shell, or at every boot after
`basic --boot on` (the end of this chapter, and appendix E). There is
no window then, and no close box: the greeting has one line more, the
way back to MyNOS.

```
MyNOS BASIC 1.0
▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀

143 MB free, numbers exact
Model: none   Network: up
SYSTEM returns to MyNOS's shell

Ready.
█
```

The screen holds 24 rows of 32 characters, and 256 × 192 dots for
drawing. You can make the window larger: the picture grows in whole
steps (twice, three times), with the border around it.

## Your first statement

Type this, and press Enter:

```session
> PRINT "HELLO"
HELLO
Ready.
```

`PRINT` writes what follows it. Text goes between quotes. Numbers do
not need them, and the machine works them out first:

```session
> PRINT 6 * 7
42
Ready.
> PRINT 2 ^ 100
1267650600228229401496703205376
Ready.
```

`^` raises to a power. The answer is exact, all thirty-one digits of it:
this machine does not round numbers off to fit them in a few bytes, as
the old ones had to.

You can type in small letters too: `print`, `Print` and `PRINT` are the
same word. And `?` is a short way to write `PRINT`:

```session
> ? 1 / 4
0.25
Ready.
```

## When the machine does not understand

Type something it does not know, and it says so in orange:

```session
> PRINT 1 / 0
Division by zero
Ready.
> PRNT "HELLO"
Syntax error: = expected, not "HELLO"
Ready.
```

The second error needs a word of explanation: `PRNT` is not a word of
BASIC, so the machine took it for the name of a variable, and expected
`=` after it. Nothing is broken: correct the line and go on.

## The screen editor

The machine reads the line the cursor is on when you press Enter,
wherever that line is. So to correct a line you do not type it again:

1. move the cursor onto it with the arrow keys;
2. write over the wrong letters (what you type replaces what is under
   the cursor), or use Backspace and Delete; Insert puts the machine in
   insert mode, as on the MSX: the cursor shrinks to the lower half of
   its square, and what you type pushes the rest of the line right
   (Insert again, Enter or an arrow ends it);
3. press Enter, anywhere on the line.

Try it: move up onto the `PRNT "HELLO"` line, put the cursor on the
`N`, press Insert, type `I`, and press Enter. The machine now reads
`PRINT "HELLO"`, and answers.

A line can be longer than a row: it goes on in the row below, and the
two rows are one line for Enter. Home takes the cursor to the top left
corner, and Ctrl-L clears the screen (as does `CLS`).

## Variables

A variable is a name that keeps a value:

```session
> apples = 3
Ready.
> pears = 4
Ready.
> PRINT apples + pears
7
Ready.
```

Names are as long as you like, and every letter counts (the C64 looked
only at the first two). A name that ends in `$` keeps text:

```session
> name$ = "Ada"
Ready.
> PRINT "Hello, " + name$
Hello, Ada
Ready.
```

A variable is born the first time you give it a value. Reading one that
never had a value is an error, so that a slip of the fingers does not
quietly become a zero:

```session
> PRINT apple
apple has no value
Ready.
```

## Stopping

Esc stops whatever the machine is doing. Try a statement that would
take a long time:

```session
> FOR i = 1 TO 1E9 : NEXT
⟨Esc⟩
Break
Ready.
```

`FOR … NEXT` counts, here to a thousand million; chapter 5 explains it.
Esc is always the way out: from a program that loops forever, from a
long computation, from a question the machine is waiting for you to
answer.

## Asking the machine: HELP

The machine knows its own manual: `HELP` and the name of a statement,
a command or a function writes what this manual's reference says of it
(chapters 14 and 15), on the lines of the screen.

```session
> HELP WAIT
WAIT
WAIT s — waits s seconds; Esc stops it. In a task, it sleeps without looking at the keys.
Ready.
> HELP LEN
LEN(x): the characters of a text, the elements of a list, the keys of a dictionary
Ready.
> HELP ZORK
No help for ZORK
Ready.
```

## Leaving

Close the window with its close box, or type `SYSTEM`. What is in the
machine is lost when you leave it, unless you saved it (chapter 2).

## The whole screen

`basic --full` gives the machine the whole screen: no desktop, no
window around it, the picture as large as the screen allows, the border
all around. It starts the graphical session if it is not on, and ends it
again at `SYSTEM`. `basic --boot on` makes MyNOS start that way every
time, straight to `Ready.`, as a home computer did; `basic --boot off`
goes back to MyNOS's own start (appendix E). On the whole screen the
first screen says so too: `SYSTEM returns to MyNOS's shell`.
