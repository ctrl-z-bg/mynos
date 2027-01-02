# The Mynos OCaml library (bytecode). Needs ocamlc 5.x and the primitive
# list of the MyNOS runtime (mynos-runtime/primitives). Where there is a
# cross ocamlopt (MYNOS_OCAMLOPT, the dev-aarch64 container), also native:
# mynos.cmxa (its C stubs: mynos-runtime/libmynosrt.a).
OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives

all: mynos.cma caps.cmo display_buffers.cmo $(if $(MYNOS_OCAMLOPT),mynos.cmxa)

mynos.cmi: mynos.mli
	$(OCAMLC) -c mynos.mli

mynos.cmo: mynos.ml mynos.cmi
	$(OCAMLC) -c mynos.ml

wire.cmi: wire.mli
	$(OCAMLC) -c wire.mli

wire.cmo: wire.ml wire.cmi
	$(OCAMLC) -c wire.ml

ipc.cmi: ipc.mli wire.cmi mynos.cmi
	$(OCAMLC) -c ipc.mli

ipc.cmo: ipc.ml ipc.cmi
	$(OCAMLC) -c ipc.ml

block.cmi: block.mli ipc.cmi
	$(OCAMLC) -c block.mli

block.cmo: block.ml block.cmi
	$(OCAMLC) -c block.ml

parttab.cmi: parttab.mli
	$(OCAMLC) -c parttab.mli

parttab.cmo: parttab.ml parttab.cmi
	$(OCAMLC) -c parttab.ml

sectors.cmi: sectors.mli block.cmi
	$(OCAMLC) -c sectors.mli

sectors.cmo: sectors.ml sectors.cmi block.cmi mynos.cmi
	$(OCAMLC) -c sectors.ml

fs.cmi: fs.mli ipc.cmi
	$(OCAMLC) -c fs.mli

fs.cmo: fs.ml fs.cmi
	$(OCAMLC) -c fs.ml

console.cmi: console.mli ipc.cmi
	$(OCAMLC) -c console.mli

console.cmo: console.ml console.cmi
	$(OCAMLC) -c console.ml

registry.cmi: registry.mli ipc.cmi
	$(OCAMLC) -c registry.mli

registry.cmo: registry.ml registry.cmi
	$(OCAMLC) -c registry.ml
mount.cmi: mount.mli ipc.cmi
	$(OCAMLC) -c mount.mli
mount.cmo: mount.ml mount.cmi
	$(OCAMLC) -c mount.ml
person.cmi: person.mli
	$(OCAMLC) -c person.mli
person.cmo: person.ml person.cmi
	$(OCAMLC) -c person.ml
fslock.cmi: fslock.mli fs.cmi
	$(OCAMLC) -c fslock.mli
fslock.cmo: fslock.ml fslock.cmi
	$(OCAMLC) -c fslock.ml

save.cmi: save.mli
	$(OCAMLC) -c save.mli

save.cmo: save.ml save.cmi mount.cmi fs.cmi ipc.cmi
	$(OCAMLC) -c save.ml

identity.cmi: identity.mli
	$(OCAMLC) -c identity.mli
identity.cmo: identity.ml identity.cmi
	$(OCAMLC) -c identity.ml
users.cmi: users.mli ipc.cmi
	$(OCAMLC) -c users.mli
users.cmo: users.ml users.cmi wire.cmi
	$(OCAMLC) -c users.ml
homes.cmi: homes.mli identity.cmi fs.cmi ipc.cmi
	$(OCAMLC) -c homes.mli
homes.cmo: homes.ml homes.cmi identity.cmi users.cmi mount.cmi
	$(OCAMLC) -c homes.ml
fsguard.cmi: fsguard.mli mount.cmi fs.cmi ipc.cmi
	$(OCAMLC) -c fsguard.mli
fsguard.cmo: fsguard.ml fsguard.cmi identity.cmi registry.cmi
	$(OCAMLC) -c fsguard.ml

net.cmi: net.mli ipc.cmi
	$(OCAMLC) -c net.mli

net.cmo: net.ml net.cmi
	$(OCAMLC) -c net.ml

netbrowse.cmi: netbrowse.mli
	$(OCAMLC) -c netbrowse.mli

netbrowse.cmo: netbrowse.ml netbrowse.cmi net.cmi
	$(OCAMLC) -c netbrowse.ml

wifi.cmi: wifi.mli ipc.cmi
	$(OCAMLC) -c wifi.mli

wifi.cmo: wifi.ml wifi.cmi
	$(OCAMLC) -c wifi.ml

usb.cmi: usb.mli ipc.cmi
	$(OCAMLC) -c usb.mli

usb.cmo: usb.ml usb.cmi
	$(OCAMLC) -c usb.ml

gamepad.cmi: gamepad.mli ipc.cmi wire.cmi
	$(OCAMLC) -c gamepad.mli

gamepad.cmo: gamepad.ml gamepad.cmi
	$(OCAMLC) -c gamepad.ml

pistat.cmi: pistat.mli ipc.cmi wire.cmi
	$(OCAMLC) -c pistat.mli

pistat.cmo: pistat.ml pistat.cmi
	$(OCAMLC) -c pistat.ml

json.cmi: json.mli
	$(OCAMLC) -c json.mli

json.cmo: json.ml json.cmi
	$(OCAMLC) -c json.ml

hpack.cmi: hpack.mli
	$(OCAMLC) -c hpack.mli

hpack.cmo: hpack.ml hpack.cmi
	$(OCAMLC) -c hpack.ml

http2.cmo: http2.ml hpack.cmi net.cmi
	$(OCAMLC) -c http2.ml

http.cmi: http.mli net.cmi
	$(OCAMLC) -c http.mli

http.cmo: http.ml http.cmi http2.cmo
	$(OCAMLC) -c http.ml

llm.cmi: llm.mli ipc.cmi
	$(OCAMLC) -c llm.mli

llm.cmo: llm.ml llm.cmi
	$(OCAMLC) -c llm.ml

tools.cmi: tools.mli llm.cmi json.cmi ipc.cmi
	$(OCAMLC) -c tools.mli

tools.cmo: tools.ml tools.cmi
	$(OCAMLC) -c tools.ml

agent.cmi: agent.mli llm.cmi tools.cmi
	$(OCAMLC) -c agent.mli

agent.cmo: agent.ml agent.cmi users.cmi tracer.cmi display.cmi images.cmi
	$(OCAMLC) -c agent.ml

agents.cmi: agents.mli ipc.cmi agent.cmi
	$(OCAMLC) -c agents.mli

agents.cmo: agents.ml agents.cmi
	$(OCAMLC) -c agents.ml

board.cmi: board.mli ipc.cmi agent.cmi
	$(OCAMLC) -c board.mli

board.cmo: board.ml board.cmi json.cmi
	$(OCAMLC) -c board.ml

approvals.cmi: approvals.mli ipc.cmi
	$(OCAMLC) -c approvals.mli

approvals.cmo: approvals.ml approvals.cmi
	$(OCAMLC) -c approvals.ml

voice.cmi: voice.mli agent.cmi
	$(OCAMLC) -c voice.mli

voice.cmo: voice.ml voice.cmi tracer.cmi
	$(OCAMLC) -c voice.ml

gfx.cmi: gfx.mli
	$(OCAMLC) -c gfx.mli

gfx.cmo: gfx.ml gfx.cmi
	$(OCAMLC) -c gfx.ml

picture.cmi: picture.mli gfx.cmi
	$(OCAMLC) -c picture.mli

picture.cmo: picture.ml picture.cmi
	$(OCAMLC) -c picture.ml

display.cmi: display.mli gfx.cmi ipc.cmi
	$(OCAMLC) -c display.mli

display.cmo: display.ml display.cmi
	$(OCAMLC) -c display.ml

pager.cmi: pager.mli ipc.cmi
	$(OCAMLC) -c pager.mli

pager.cmo: pager.ml pager.cmi
	$(OCAMLC) -c pager.ml

clipboard.cmi: clipboard.mli ipc.cmi
	$(OCAMLC) -c clipboard.mli

clipboard.cmo: clipboard.ml clipboard.cmi
	$(OCAMLC) -c clipboard.ml

sound.cmi: sound.mli ipc.cmi
	$(OCAMLC) -c sound.mli

sound.cmo: sound.ml sound.cmi
	$(OCAMLC) -c sound.ml

media.cmi: media.mli ipc.cmi gfx.cmi display.cmi
	$(OCAMLC) -c media.mli

media.cmo: media.ml media.cmi gfx.cmi display.cmi wire.cmi ipc.cmi sound.cmi
	$(OCAMLC) -c media.ml

images.cmi: images.mli ipc.cmi gfx.cmi
	$(OCAMLC) -c images.mli

images.cmo: images.ml images.cmi
	$(OCAMLC) -c images.ml

comp.cmi: comp.mli ipc.cmi
	$(OCAMLC) -c comp.mli

comp.cmo: comp.ml comp.cmi
	$(OCAMLC) -c comp.ml

fontd.cmi: fontd.mli ipc.cmi
	$(OCAMLC) -c fontd.mli

fontd.cmo: fontd.ml fontd.cmi
	$(OCAMLC) -c fontd.ml

guiscale.cmi: guiscale.mli display.cmi
	$(OCAMLC) -c guiscale.mli

guiscale.cmo: guiscale.ml guiscale.cmi display.cmi users.cmi save.cmi
	$(OCAMLC) -c guiscale.ml

uifont.cmi: uifont.mli gfx.cmi
	$(OCAMLC) -c uifont.mli

uifont.cmo: uifont.ml uifont.cmi fontd.cmi gfx.cmi
	$(OCAMLC) -c uifont.ml

js.cmi: js.mli ipc.cmi
	$(OCAMLC) -c js.mli

js.cmo: js.ml js.cmi
	$(OCAMLC) -c js.ml

textarea.cmi: textarea.mli gui.cmi
	$(OCAMLC) -c textarea.mli

textarea.cmo: textarea.ml textarea.cmi
	$(OCAMLC) -c textarea.ml

gui.cmi: gui.mli display.cmi clipboard.cmi
	$(OCAMLC) -c gui.mli

gui.cmo: gui.ml gui.cmi uifont.cmi guiscale.cmi users.cmi frame_rects.cmi
	$(OCAMLC) -c gui.ml

frame_rects.cmi: frame_rects.mli
	$(OCAMLC) -c frame_rects.mli

frame_rects.cmo: frame_rects.ml frame_rects.cmi
	$(OCAMLC) -c frame_rects.ml

# (not in mynos.cma: linked by the system's programs only, its primitive
# not in 2.0's runtime: mynos-vpe1)
caps.cmo: caps.ml
	$(OCAMLC) -c caps.ml

display_buffers.cmo: display_buffers.ml caps.cmo gui.cmi display.cmi gfx.cmi frame_rects.cmi
	$(OCAMLC) -c display_buffers.ml

power.cmi: power.mli ipc.cmi
	$(OCAMLC) -c power.mli

power.cmo: power.ml power.cmi
	$(OCAMLC) -c power.ml

acpi.cmi: acpi.mli ipc.cmi
	$(OCAMLC) -c acpi.mli

acpi.cmo: acpi.ml acpi.cmi
	$(OCAMLC) -c acpi.ml

supervisor.cmi: supervisor.mli ipc.cmi
	$(OCAMLC) -c supervisor.mli

supervisor.cmo: supervisor.ml supervisor.cmi
	$(OCAMLC) -c supervisor.ml

# the disks service's protocol (mynos-onhm.2), no interface of its own
diskctl.cmi diskctl.cmo: diskctl.ml parttab.cmi wire.cmi ipc.cmi supervisor.cmi mynos.cmi
	$(OCAMLC) -c diskctl.ml

svclog.cmi: svclog.mli ipc.cmi
	$(OCAMLC) -c svclog.mli

svclog.cmo: svclog.ml svclog.cmi
	$(OCAMLC) -c svclog.ml

zone.cmi: zone.mli
	$(OCAMLC) -c zone.mli

zone.cmo: zone.ml zone.cmi
	$(OCAMLC) -c zone.ml

timed.cmi: timed.mli ipc.cmi
	$(OCAMLC) -c timed.mli

timed.cmo: timed.ml timed.cmi
	$(OCAMLC) -c timed.ml

machine.cmi: machine.mli
	$(OCAMLC) -c machine.mli

machine.cmo: machine.ml machine.cmi
	$(OCAMLC) -c machine.ml

cpus.cmi: cpus.mli
	$(OCAMLC) -c cpus.mli

cpus.cmo: cpus.ml cpus.cmi
	$(OCAMLC) -c cpus.ml

jobs.cmi: jobs.mli mynos.cmi
	$(OCAMLC) -c jobs.mli

jobs.cmo: jobs.ml jobs.cmi
	$(OCAMLC) -c jobs.ml

thread_info.cmi: thread_info.mli
	$(OCAMLC) -c thread_info.mli

thread_info.cmo: thread_info.ml thread_info.cmi
	$(OCAMLC) -c thread_info.ml

gzip.cmi: gzip.mli
	$(OCAMLC) -c gzip.mli

gzip.cmo: gzip.ml gzip.cmi
	$(OCAMLC) -c gzip.ml

tracer.cmi: tracer.mli
	$(OCAMLC) -c tracer.mli

tracer.cmo: tracer.ml tracer.cmi
	$(OCAMLC) -c tracer.ml

tracing.cmi: tracing.mli ipc.cmi tracer.cmi
	$(OCAMLC) -c tracing.mli

tracing.cmo: tracing.ml tracing.cmi wire.cmi
	$(OCAMLC) -c tracing.ml

keysym.cmi: keysym.mli
	$(OCAMLC) -c keysym.mli

keysym.cmo: keysym.ml keysym.cmi
	$(OCAMLC) -c keysym.ml

MODULES = mynos.cmo person.cmo machine.cmo cpus.cmo thread_info.cmo jobs.cmo gzip.cmo wire.cmo ipc.cmo block.cmo parttab.cmo sectors.cmo fs.cmo console.cmo registry.cmo mount.cmo save.cmo identity.cmo users.cmo fsguard.cmo homes.cmo fslock.cmo net.cmo netbrowse.cmo wifi.cmo usb.cmo gamepad.cmo pistat.cmo json.cmo hpack.cmo http2.cmo http.cmo llm.cmo tools.cmo tracer.cmo gfx.cmo picture.cmo display.cmo keysym.cmo clipboard.cmo fontd.cmo uifont.cmo guiscale.cmo frame_rects.cmo gui.cmo textarea.cmo power.cmo acpi.cmo supervisor.cmo diskctl.cmo svclog.cmo zone.cmo timed.cmo sound.cmo media.cmo images.cmo agent.cmo voice.cmo comp.cmo js.cmo pager.cmo approvals.cmo agents.cmo board.cmo tracing.cmo

# every module but Mynos uses Mynos: a change in mynos.mli recompiles them
$(filter-out mynos.cmo,$(MODULES)) $(filter-out mynos.cmi,$(MODULES:.cmo=.cmi)): mynos.cmi

mynos.cma: $(MODULES)
	$(OCAMLC) -a -o $@ $(MODULES)

# native: the same modules in the same order, compiled at once against the
# interfaces ocamlc made (the same compiler's version)
mynos.cmxa: $(MODULES:.cmo=.cmi) $(MODULES:.cmo=.ml)
	$(MYNOS_OCAMLOPT) -a -o $@ $(MODULES:.cmo=.ml)

clean:
	rm -f *~ *.cm[ioax] *.cmxa *.o *.a
