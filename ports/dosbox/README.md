# DOSBox

(Since 2026-12-28 not among MyNOS 2.1's packages: pkgsrc's `dosbox-x` is there in its
place. Those of 1.0 and 2.0 still have it, and the port is kept.)

DOSBox 0.74-3 on MyNOS: a PC of the eighties and nineties (a 386 or 486,
VGA, a Sound Blaster) with DOS, in a window of the graphical session.

## Use

1. Put the DOS programs and games in `~/dos`, the folder `dos` of your home: it is
   drive C:. Each user has their own, made the first time they start DOSBox.
2. In a Terminal of the graphical session, type `dosbox`: the DOS prompt
   opens in its own window, at `C:\>`.
3. Type the program's name. `exit` closes DOSBox.

Its settings are in `~/.dosbox/dosbox-0.74-3.conf` (put there when the
package is installed, for the other users when they first start it, and left
there when it is removed): the window's
scaler, the processor's speed (`cycles`), the sound card, and, in
`[autoexec]`, the commands run at the start (`mount c ~/dos`).

The keys are the PC's: F1-F12, Alt, Ctrl and Shift alone reach DOS
programs.

## Where it comes from

DOSBox (GPL 2 or later) on SDL 1.2.15 (LGPL 2.1) with MyNOS's drivers:
`ports/dosbox` and `ports/sdl` in MyNOS's sources, which say where the
sources come from; `SOURCES.txt` in this package lists them.
