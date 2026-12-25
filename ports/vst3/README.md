# VST3 for MyNOS: vst3host and mda's plugins

Euterpe runs VST3 plugins in `vst3host`, a process for each plugin, as it
runs CLAP plugins in claphost and LV2 ones in lv2host; the three speak the
same messages. Built on Steinberg's VST3 SDK 3.8.1, MIT since 3.8.

VST3 plugins made for Linux are glibc programs and do not load on MyNOS:
plugins are built from their source with musl's g++
(`ports/vst3/build.sh`). This package, **mda-vst3**, is the SDK's port of
Paul Kellett's mda plug-ins (MIT): some thirty effects, from Ambience and
Overdrive to Leslie, Multiband and the Thru-Zero Flanger.

- **Where:** /usr/local/pkg/mda-vst3/vst3/mda-vst3.vst3, one bundle for
  them all; yours in /home/user/.euterpe/vst3. Euterpe finds them when it
  starts (its effect picker: Format, VST3).
- **Not yet:** their instruments (DX10, JX10, Piano, EPiano), which wait
  for Euterpe's instruments; windows of their own (mda's have none:
  Euterpe shows their parameters as knobs).
