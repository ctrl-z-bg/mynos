# The graphical session's programs (doc/decisions/gui.md): gui (the
# command), welcome, clock, services, terminal, agent_window, wifi_window. Built in the dev container
# (tools/build-all.sh), on the system RAM disk.
OCAMLC = ocamlc -use-prims ../mynos-runtime/primitives -I ../mynos-lib/ocaml
MYNOS = ../mynos-lib/ocaml/mynos.cmi ../mynos-lib/ocaml/mynos.cma ../mynos-lib/ocaml/caps.cmo ../mynos-lib/ocaml/display_buffers.cmo \
	../mynos-runtime/primitives

PROGRAMS = gui.byte welcome.byte clock.byte services.byte terminal.byte recordings.byte files.byte \
	tour.byte log_window.byte \
	system.byte \
	agent_window.byte ask.byte text.byte wifi_window.byte approvals.byte agents.byte \
	screensaver.byte copied.byte settings.byte turnoff.byte talo.byte

all: $(PROGRAMS)

gui.byte: gui_main.ml $(MYNOS)
	$(OCAMLC) mynos.cma caps.cmo display_buffers.cmo -o $@ gui_main.ml

lesson.cmo: lesson.ml
	$(OCAMLC) -c lesson.ml

system.byte: system.ml lesson.cmo $(MYNOS)
	$(OCAMLC) mynos.cma caps.cmo display_buffers.cmo lesson.cmo -o $@ system.ml

tour.byte: tour.ml lesson.cmo $(MYNOS)
	$(OCAMLC) mynos.cma caps.cmo display_buffers.cmo lesson.cmo -o $@ tour.ml

# the screensaver and its picture (mynos-o31g)
screensaver.byte: labyrinth.ml screensaver.ml $(MYNOS)
	$(OCAMLC) mynos.cma caps.cmo display_buffers.cmo -o $@ labyrinth.ml screensaver.ml

# Files: what a file is, the work on files (tests/clipboard tests it)
# its Network place: services/smb's client (smb.cma) and Netbrowse (mynos-iydl.7)
files.byte: kinds.ml fileops.ml netplace.ml files.ml ../services/smb/smb.cma $(MYNOS)
	$(OCAMLC) -I +unix -I ../services/smb -noautolink mynos.cma unix.cma ../services/smb/smb.cma caps.cmo display_buffers.cmo -o $@ kinds.ml fileops.ml netplace.ml files.ml

# the Terminal, its terminal emulator apart (tests/vt tests it)
terminal.byte: vt.ml termfont.ml terminal.ml $(MYNOS)
	$(OCAMLC) mynos.cma caps.cmo display_buffers.cmo -o $@ vt.ml termfont.ml terminal.ml

# Settings, with the Terminal's font size (termfont.ml: mynos-qmih)
settings.byte: termfont.ml settings.ml $(MYNOS)
	$(OCAMLC) mynos.cma caps.cmo display_buffers.cmo -o $@ termfont.ml settings.ml

# the Approvals window (mynos-hhmr.7)
approvals.byte: approvals_window.ml $(MYNOS)
	$(OCAMLC) mynos.cma caps.cmo display_buffers.cmo -o $@ approvals_window.ml

# the Agents window (mynos-hhmr.13)
agents.byte: agents_window.ml $(MYNOS)
	$(OCAMLC) mynos.cma caps.cmo display_buffers.cmo -o $@ agents_window.ml

# Ask MyNOS: the agent window, which knows itself by its name
ask.byte: agent_window.byte
	cp agent_window.byte $@

# Talo, the open hood (mynos-mnd8), with Studio's protocol (ide/1)
talo.byte: bytefile.ml ../packages/studio/ide_proto.ml talo.ml $(MYNOS)
	cp ../packages/studio/ide_proto.ml ide_proto.ml
	$(OCAMLC) mynos.cma caps.cmo display_buffers.cmo -o $@ bytefile.ml ide_proto.ml talo.ml
	rm -f ide_proto.ml

# the programs whose source is in /share/src (talo.txt): built with -g, whose
# code is Talo's own build's, then without the debug information
strip_debug: bytefile.ml strip_debug.ml
	ocamlc -o $@ bytefile.ml strip_debug.ml

HOODS = clock.byte welcome.byte
$(HOODS): %.byte: %.ml strip_debug $(MYNOS)
	$(OCAMLC) -g mynos.cma caps.cmo display_buffers.cmo -o $*.debug $<
	./strip_debug $*.debug $@
	rm -f $*.debug

%.byte: %.ml $(MYNOS)
	$(OCAMLC) mynos.cma caps.cmo display_buffers.cmo -o $@ $<

clean:
	rm -f strip_debug *.debug *.cm[io] *.byte
