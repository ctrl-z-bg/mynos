# Guitarix's LV2 plugins

Guitarix (Hermann Meyer, Andreas Degert and others; GPL) is a guitar
amplifier and effects simulator. Besides its own application it gives
DAWs a set of LV2 plugins: amps, a cabinet, pedals, delays, reverbs,
modulation. This package is that set, built for MyNOS, for Euterpe.

- **Their sound only:** each plugin's window is an X11 program, left
  out; Euterpe shows their parameters as knobs.
- **Where:** /usr/local/pkg/guitarix-lv2/lv2, a bundle a plugin.
  Euterpe finds them when it starts (lv2host, in Euterpe's package, runs
  them, each in a process of its own).
- **Not yet:** the amps' and cabinet's impulse responses are the ones
  built into the plugins; playing a guitar through them live needs
  Euterpe to record, which it does not yet.

Built from guitarix's sources (commit c1847964, 2026-12-04) with
musl's g++; FFTW 3.3.11 inside the convolver's plugins; libstdc++ and
libgcc_s beside the bundles.
