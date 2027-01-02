# The system RAM disk: init, its configuration, the services started from
# the disk, the shell with the interfaces it needs, and a few programs.
# The registry and memrofs (which serves this disk) are GRUB modules.
# Built in the dev container (tools/build-all.sh).

STDLIB = $(shell ocamlc -where)
# the build host's strip, or the target's (AArch64: aarch64-linux-gnu-strip)
STRIP ?= strip

# the disk image (tools/make-iso.sh makes a clean one elsewhere with
# DISK=...)
DISK ?= disk.img

all: ramdisk.dsk $(DISK)

# the runtime and consoled without their debugging information
ocamlrun: ../mynos-runtime/ocamlrun
	$(STRIP) -o $@ $<
consoled: ../services/console/consoled
	$(STRIP) -o $@ $<
kilo: ../third_party/kilo/kilo
	$(STRIP) -o $@ $<
netd: ../services/net/netd
	$(STRIP) -o $@ $<
displayd: ../services/display/displayd
	$(STRIP) -o $@ $<
gpud: ../services/gpud/gpud
	$(STRIP) -o $@ $<
soundd: ../services/sound/soundd
	$(STRIP) -o $@ $<
imaged: ../services/image/imaged
	$(STRIP) -o $@ $<
mediad: ../services/media/mediad
	$(STRIP) -o $@ $<
rtcd: ../services/rtc/rtcd
	$(STRIP) -o $@ $<
compd: ../services/comp/compd
	$(STRIP) -o $@ $<
fontd: ../services/font/fontd
	$(STRIP) -o $@ $<
jsd: ../services/js/jsd
	$(STRIP) -o $@ $<
vblkd: ../services/virtio/vblkd
	$(STRIP) -o $@ $<
mountd: ../services/mount/mountd
	$(STRIP) -o $@ $<
sdhcid: ../services/sd/sdhcid
	$(STRIP) -o $@ $<
usbd: ../services/usb/usbd
	$(STRIP) -o $@ $<
uaudiod: ../services/uaudio/uaudiod
	$(STRIP) -o $@ $<
uvcd: ../services/uvc/uvcd
	$(STRIP) -o $@ $<
umsd: ../services/umsd/umsd
	$(STRIP) -o $@ $<
hidpadd: ../services/hidpad/hidpadd
	$(STRIP) -o $@ $<
pistatd: ../services/pistat/pistatd
	$(STRIP) -o $@ $<
hwinfo: ../services/hwinfo/hwinfo
	$(STRIP) -o $@ $<
i2chid: ../services/i2chid/i2chid
	$(STRIP) -o $@ $<
acpid: ../services/acpi/acpid
	$(STRIP) -o $@ $<
ahcid: ../services/ahci/ahcid
	$(STRIP) -o $@ $<
ucdcd: ../services/ucdc/ucdcd
	$(STRIP) -o $@ $<
iwmd: ../services/iwm/iwmd
	$(STRIP) -o $@ $<
athd: ../services/ath/athd
	$(STRIP) -o $@ $<
ath5kd: ../services/ath5k/ath5kd
	$(STRIP) -o $@ $<
rt2860d: ../services/rt2860/rt2860d
	$(STRIP) -o $@ $<
brcmsd: ../services/brcms/brcmsd
	$(STRIP) -o $@ $<
wifid: ../services/wifi/wifid
	$(STRIP) -o $@ $<
vchiqd: ../services/vc/vchiqd
	$(STRIP) -o $@ $<
hevcd: ../services/vc/hevcd
	$(STRIP) -o $@ $<

# the bytecode compiler, to compile programs inside MyNOS
ocamlc.byte: $(shell command -v ocamlc.byte 2>/dev/null || echo /opt/ocaml-5.5.2/bin/ocamlc.byte)
	cp $< $@

# the Num library (mynos-yux): its interfaces
NUM_CMI = $(addprefix ../third_party/num/, num.cmi big_int.cmi nat.cmi ratio.cmi \
	arith_status.cmi arith_flags.cmi int_misc.cmi)

# The RAM disk, in Unix's folders (mynos-ewyy.9, the owner: "ls /" showed
# some 250 files): /sbin init and the services and drivers it starts, /bin
# the commands, /lib/ocaml the OCaml interfaces and libraries (OCAMLLIB),
# /share the fonts, pictures and texts. A bare program name is looked up
# in /sbin, then /bin (libmynos's spawn, init).
SBIN = ../init/init.byte init.rc devices.rc ../services/dev/devd.byte mountd consoled netd displayd gpud soundd imaged mediad rtcd compd fontd jsd vblkd sdhcid usbd uaudiod uvcd umsd hidpadd pistatd hwinfo i2chid acpid ahcid ucdcd iwmd athd ath5kd rt2860d brcmsd wifid vchiqd hevcd \
	../httpd/httpd.byte ../trace/traced.byte ../vncd/vncd.byte \
	../services/llm/llmd.byte ../services/approvals/approvalsd.byte ../services/telegram/telegramd.byte ../services/time/timed.byte ../services/agentd/agentd.byte ../services/board/boardd.byte \
	../services/tmpfs/tmpfs.byte ../services/clipboard/clipboard.byte ../services/pager/pagerd.byte ../services/ata/ata.byte \
	../services/fatfs/fatfs.byte ../services/ext2/ext2fs.byte ../services/exfat/exfatfs.byte ../services/ntfs/ntfsfs.byte ../services/ext4/ext4fs.byte ../services/secrets/secretsd.byte ../services/disks/disksd.byte ../services/users/userd.byte ../services/svcfs/svcfs.byte ../services/procfs/procfs.byte ../services/logd/logd.byte

BIN = ocamlrun kilo ../services/users/login ../services/users/su ../services/users/sudo ../services/users/user.byte ../init/shutdown.byte ../init/reboot ../init/probation.byte \
	../gui/gui.byte ../gui/welcome.byte ../gui/clock.byte ../gui/services.byte ../gui/terminal.byte \
	../gui/agent_window.byte ../gui/ask.byte ../gui/approvals.byte ../gui/agents.byte ../gui/text.byte ../gui/wifi_window.byte ../gui/timezone.byte ../gui/recordings.byte ../gui/system.byte ../gui/files.byte \
	../gui/tour.byte ../gui/screensaver.byte ../gui/copied.byte ../gui/settings.byte ../gui/turnoff.byte \
	../trace/trace.byte ../fetch/fetch.byte ../llm/llm.byte ../agent/agent.byte \
	../log/log.byte ../gui/log_window.byte ../play/play.byte ../record/record.byte ../encode/encode.byte ../usb/usb.byte ../mounts/mount.byte ../mounts/umount ../mounts/bind ../mounts/ns ../mounts/df ../mounts/eject ../services/disks/disk.byte ../screenshot/screenshot.byte ../displayinfo/displayinfo.byte ../hwsupport/hwsupport.byte ../hwsupport/hardware.byte \
	../services/approvals/approve.byte ../services/smb/smbfs.byte ../services/agentd/agentbench.byte ../services/board/board.byte \
	../services/pager/mapcat.byte ../editor/edit.byte ../sh/sh.byte ../shell/shell.byte \
	../pkg/pkg.byte ../pkg/packages.byte ../pkg/apps.byte ocamlc.byte \
	../tests/hello/hello.byte ../tests/spawn/child.byte

LIB = ../shell/shell.cmi ../mynos-lib/ocaml/mynos.cmi \
	$(wildcard $(STDLIB)/*.cmi) \
	$(STDLIB)/stdlib.cma $(STDLIB)/std_exit.cmo $(STDLIB)/runtime-launch-info \
	$(STDLIB)/unix/unix.cma $(STDLIB)/unix/unix.cmi $(STDLIB)/threads/threads.cma \
	$(STDLIB)/threads/thread.cmi $(STDLIB)/threads/event.cmi \
	$(STDLIB)/str/str.cma $(STDLIB)/str/str.cmi \
	../third_party/num/nums.cma $(NUM_CMI) \
	../graphics/graphics.cma ../graphics/graphics.cmi \
	../mynos-runtime/primitives \
	../mynos-lib/ocaml/mynos.cma ../mynos-lib/ocaml/block.cmi ../mynos-lib/ocaml/parttab.cmi ../mynos-lib/ocaml/diskctl.cmi ../mynos-lib/ocaml/fs.cmi \
	../mynos-lib/ocaml/console.cmi ../mynos-lib/ocaml/registry.cmi ../mynos-lib/ocaml/mount.cmi ../mynos-lib/ocaml/save.cmi ../mynos-lib/ocaml/identity.cmi ../mynos-lib/ocaml/users.cmi \
	../mynos-lib/ocaml/wire.cmi ../mynos-lib/ocaml/ipc.cmi ../mynos-lib/ocaml/net.cmi ../mynos-lib/ocaml/wifi.cmi ../mynos-lib/ocaml/usb.cmi \
	../mynos-lib/ocaml/tracer.cmi ../mynos-lib/ocaml/json.cmi ../mynos-lib/ocaml/http.cmi \
	../mynos-lib/ocaml/llm.cmi ../mynos-lib/ocaml/tools.cmi \
	../mynos-lib/ocaml/gfx.cmi ../mynos-lib/ocaml/display.cmi ../mynos-lib/ocaml/gui.cmi \
	../mynos-lib/ocaml/sound.cmi ../mynos-lib/ocaml/media.cmi ../mynos-lib/ocaml/machine.cmi ../mynos-lib/ocaml/cpus.cmi ../mynos-lib/ocaml/thread_info.cmi ../mynos-lib/ocaml/jobs.cmi ../mynos-lib/ocaml/images.cmi ../mynos-lib/ocaml/picture.cmi ../mynos-lib/ocaml/js.cmi ../mynos-lib/ocaml/textarea.cmi ../mynos-lib/ocaml/clipboard.cmi ../mynos-lib/ocaml/pager.cmi \
	../mynos-lib/ocaml/power.cmi ../mynos-lib/ocaml/supervisor.cmi ../mynos-lib/ocaml/svclog.cmi ../mynos-lib/ocaml/timed.cmi ../mynos-lib/ocaml/zone.cmi ../mynos-lib/ocaml/agent.cmi ../mynos-lib/ocaml/voice.cmi ../mynos-lib/ocaml/approvals.cmi ../mynos-lib/ocaml/agents.cmi ../mynos-lib/ocaml/board.cmi ../mynos-lib/ocaml/tracing.cmi \
	../mynos-lib/ocaml/comp.cmi ../mynos-lib/ocaml/fontd.cmi ../mynos-lib/ocaml/uifont.cmi ../mynos-lib/ocaml/netbrowse.cmi ../mynos-lib/ocaml/guiscale.cmi

SHARE = ../gui/tour.txt ../gui/mynos-logo.pgm ../gui/mynos-logo-2x.pgm ../httpd/screen.html \
	../third_party/ca-certificates/cacert.pem ../tests/ramdisk/AUTOEXEC.BAT hwsupport.txt

FONTS = ../third_party/fonts/terminus16.psf ../third_party/fonts/terminus16-bold.psf \
	$(wildcard ../third_party/liberation-fonts/*.ttf) ../third_party/dejavu-fonts/DejaVuSans.ttf ../third_party/noto-emoji/NotoEmoji.ttf

# the dynamic loader and the shared libc (doc/decisions/loader.md), in /lib
LOADER = ../loader/ld-mynos ../loader/out/libc.mynos.2.so

# The native Mynos library of this very system (mynos-m6di), in
# /lib/ocaml-native, where a build has a native compiler (MYNOS_OCAMLOPT):
# the Mynos, Num and Graphics libraries' .cmxa, .a, .cmx and .cmi, and the C
# libraries they link with (libmynosrt.a, libmynos.a). pkg optimize compiles
# against these, not the ocamlopt package's copies, which are as old as the
# package: a package built on this tree always finds the modules it uses
# (three times the package's were older: Keysym, Users, Fs.Wait).
NATIVE_LIB = $(if $(MYNOS_OCAMLOPT),\
	$(wildcard ../mynos-lib/ocaml/*.cmx ../mynos-lib/ocaml/*.cmi) \
	../mynos-lib/ocaml/mynos.cmxa ../mynos-lib/ocaml/mynos.a \
	$(wildcard ../third_party/num/*.cmx ../third_party/num/*.cmi) \
	../third_party/num/nums.cmxa ../third_party/num/nums.a \
	../graphics/graphics.cmx ../graphics/graphics.cmi ../graphics/graphics.cmxa ../graphics/graphics.a \
	../mynos-runtime/libmynosrt.a ../mynos-lib/lib/libmynos.a)

FILES = $(SBIN) $(BIN) $(LIB) $(LOADER) $(SHARE) $(FONTS) $(NATIVE_LIB)

# (/etc/fstab: a file in a folder, NAME=FILE: mynos-ewyy.1; each file in
# its folder the same way: mynos-ewyy.9)
# the time zones, compiled: /share/zoneinfo (doc/decisions/time-zone.md)
zoneinfo: ../third_party/tzdata/tzdata.zi
	rm -rf $@
	zic -b slim -d $@ $<
	touch $@

ramdisk.dsk: $(FILES) zoneinfo fstab profiles/task profiles/task-offline
	../services/fs/memrofs/tool/createDisk \
	  $(foreach f,$(SBIN),sbin/$(notdir $(f))=$(f)) \
	  $(foreach f,$(BIN),bin/$(notdir $(f))=$(f)) \
	  $(foreach f,$(LIB),lib/ocaml/$(notdir $(f))=$(f)) \
	  $(foreach f,$(LOADER),lib/$(notdir $(f))=$(f)) \
	  $(foreach f,$(NATIVE_LIB),lib/ocaml-native/$(notdir $(f))=$(f)) \
	  $(foreach f,$(SHARE),share/$(notdir $(f))=$(f)) \
	  $(foreach f,$(FONTS),share/fonts/$(notdir $(f))=$(f)) \
	  etc/fstab=fstab etc/profiles/task=profiles/task etc/profiles/task-offline=profiles/task-offline \
	  $$(find zoneinfo -type f | LC_ALL=C sort | sed 's,.*,share/&=&,') >/dev/null

# the disk of the demo, mounted at /mnt/disk0 (its folders: /etc, /home,
# /var, /usr/local; tools/disk-folders.sh): made once, and kept (it holds
# what you save); remove it to start again with an empty one, or make it
# larger keeping what it holds (tools/grow-disk.sh). DISK_MB: its size,
# 256 MB (the owner's, 2026-12-02: room for /usr/local/ocaml, the native
# compiler, 35 MB), a sparse file: on the host only what is written
DISK_MB = 256
$(DISK):
	mkfs.fat -C -F 32 -n MYNOS $@ $$(($(DISK_MB) * 1024)) >/dev/null
	../tools/disk-folders.sh $@
	printf 'This is the MyNOS disk, a FAT32 image, mounted at /mnt/disk0: its etc is /etc, home /home, var /var, local /usr/local (/etc/fstab).\n' > $@.readme
	mcopy -i $@ $@.readme ::/README.TXT
	rm -f $@.readme

clean:
	rm -f mountd ocamlrun consoled kilo netd displayd gpud soundd imaged mediad rtcd compd fontd jsd vblkd sdhcid usbd uaudiod uvcd umsd hidpadd pistatd hwinfo i2chid acpid ahcid ucdcd iwmd athd ath5kd rt2860d brcmsd wifid vchiqd hevcd ocamlc.byte ramdisk.dsk
