# Run by ports/guitarix-lv2/build.sh in the mynos-dosbox container, in
# build/guitarix-lv2-ARCH: fftw3f, then each of guitarix's default LV2
# plugins (its LV2/wscript's subdirs), into stage/lv2.
set -eu
arch=$1; simd=$2
tri=$arch; [ $arch = i386 ] && tri=i686        # (the musl cross compilers' names)
top=$(pwd)
cc=$tri-linux-musl-gcc; cxx=$tri-linux-musl-g++; strip=$tri-linux-musl-strip
# fftw3f: static, position-independent (it goes inside the plugins' .so)
( cd fftw-3.3.11 && ./configure --host=$tri-linux-musl CC=$cc --enable-float --enable-static --disable-shared \
    --with-pic --disable-fortran --disable-doc $simd --prefix=$top/fftw > ../fftw-configure.log 2>&1 &&
  make -j8 > ../fftw-make.log 2>&1 && make install > /dev/null 2>&1 ) || { echo "fftw failed"; tail -20 fftw-make.log fftw-configure.log; exit 1; }
lv2=$top/lv2/include
cd guitarix/trunk/src/LV2
# (the default list: wscript's subdirs, its lines not commented out)
plugins=$(sed -n '/^subdirs = \[/,/^\]/p' wscript | grep -E "^ *'" | sed "s/^ *'\([^']*\)'.*/\1/")
zr=../zita-resampler-1.1.0; zc=../zita-convolver
# (not yet: the looper needs libsndfile, the tuner sources of guitarix's
# own outside its folder)
plugins=$(echo $plugins | tr ' ' '\n' | grep -v -E '^(gx_livelooper|gxtuner)\.lv2$')
for d in $plugins; do
  [ -d "$d" ] || { echo "FAIL $d: not there"; continue; }
  # its sources and what it links, as its wscript says (the first block:
  # the DSP's; the second is the UI's)
  srcs=$(grep -m1 -E "^ *source *=" $d/wscript | sed "s/.*\[//; s/\].*//; s/[',]/ /g")
  uses=$(grep -m1 -E "^ *use *=" $d/wscript | sed "s/.*\[//; s/\].*//; s/[',\"]/ /g")
  files=""; for f in $srcs; do files="$files $d/$f"; done
  extra=""; libs=""
  for u in $uses; do
    case $u in
      LV2CORE) ;;
      GX_CONVOLVER) extra="$extra DSP/gx_convolver.cc $zc/zita-convolver.cc DSP/gx_resampler.cc $zr/resampler.cc $zr/resampler-table.cc"
                    libs="-L$top/fftw/lib -lfftw3f -lpthread" ;;
      ZITA_CONVOLVER) extra="$extra $zc/zita-convolver.cc"; libs="-L$top/fftw/lib -lfftw3f -lpthread" ;;
      GX_RESAMPLER) extra="$extra DSP/gx_resampler.cc $zr/resampler.cc $zr/resampler-table.cc" ;;
      ZITA_RESAMPLER) extra="$extra $zr/resampler.cc $zr/resampler-table.cc" ;;
      FFTW3) libs="-L$top/fftw/lib -lfftw3f -lpthread" ;;
      EIGEN3) ;;                                   # (headers: -I eigen)
      *) echo "note $d: uses $u" ;;
    esac
  done
  extra=$(echo $extra | tr ' ' '\n' | awk 'NF && !seen[$0]++' | tr '\n' ' ')
  # (its library's name: the wscript's lv2_base, as its manifest says it)
  b=$(grep -m1 -E "^ *lv2_base *=" $d/wscript | sed "s/.*= *'\([^']*\)'.*/\1/")
  [ -n "$b" ] || b=$(basename $d .lv2)
  out=$top/stage/lv2/$d
  mkdir -p $out
  if $cxx -O2 -fPIC -shared -fvisibility=hidden -I$d -IDSP -IDSP/tube_tables -IDSP/circuit_tables -Ifaust-generated -Ifaust \
       -I$zr -I$zc -I$top/fftw/include -I$lv2 -I$lv2/lv2/core -I$top/lv2compat -I$top/eigen -Wl,-rpath,'$ORIGIN/..' \
       -Wl,--exclude-libs,ALL -Wl,--no-undefined -o $out/$b.so $files $extra $libs -lstdc++ -lm 2> $top/$d.err; then
    $strip --strip-unneeded $out/$b.so
    # (the manifest: its library's name; no modgui.ttl, as guitarix's build without MOD's)
    sed -e 's/@LIB_EXT@/.so/' -e 's/, *<modgui\.ttl>/ /' -e 's/, *<modguis\.ttl>/ /' $d/manifest.ttl.in |
      awk 'BEGIN{RS="";ORS="\n\n"} {gsub(/,\n *<modgui\.ttl> /," "); print}' > $out/manifest.ttl
    for t in $d/*.ttl; do case $(basename $t) in modgui.ttl|modguis.ttl) ;; *) cp $t $out/ ;; esac; done
    # every binary its manifest names, there
    missing=""
    for so in $(grep -o 'lv2:binary *<[^>]*>' $out/manifest.ttl | sed 's/.*<\(.*\)>/\1/'); do [ -f $out/$so ] || missing="$missing $so"; done
    if [ -n "$missing" ]; then echo "FAIL $d: its manifest names$missing, not built"; rm -rf $out; continue; fi
    echo "ok   $d $(stat -c %s $out/$b.so)"
  else
    rm -rf $out
    echo "FAIL $d: $(grep -m1 -E 'error|undefined' $top/$d.err)"
  fi
done
# ---- their windows (each plugin's UI, an X11UI library, xputty's: cairo on
# Xlib), when X's libraries for MyNOS are built (ports/xlibs) ----
xl=/mynos/build/xlibs-$arch/deps
if [ -f $xl/lib/libcairo.so ]; then
  cd $top/guitarix/trunk/src/LV2/xputty
  # its pictures, objects of their own (ld -r -b binary), and their list
  ( cd resources && rm -f xresources.h && for p in *.png; do
      n=${p%.png}; $tri-linux-musl-ld -r -b binary -z noexecstack -o $n.o $p && echo "EXTLD(${n}_png)" >> xresources.h
    done ) || { echo "FAIL xputty's pictures"; exit 1; }
  rm -rf $top/xputty-obj; mkdir -p $top/xputty-obj
  xinc="-I. -Iheader -Iheader/widgets -Iheader/dialogs -Iresources -Ixdgmime -I$xl/include -I$xl/include/cairo"
  ok=1
  for f in $(ls *.cpp widgets/*.cpp dialogs/*.cpp 2>/dev/null | grep -v mswin); do
    $cxx -O2 -fPIC -fvisibility=hidden $xinc -c $f -o $top/xputty-obj/$(echo $f | tr / _).o 2>> $top/xputty.err || { ok=0; echo "FAIL xputty $f: $(grep -m1 error $top/xputty.err)"; }
  done
  for f in xdgmime/*.c; do
    $cc -O2 -fPIC -fvisibility=hidden $xinc -c $f -o $top/xputty-obj/$(basename $f .c).o 2>> $top/xputty.err || { ok=0; echo "FAIL xputty $f"; }
  done
  cp resources/*.o $top/xputty-obj/
  rm -f $top/libxcairo.a; $tri-linux-musl-ar rcs $top/libxcairo.a $top/xputty-obj/*.o
  cd $top/guitarix/trunk/src/LV2
  for d in $plugins; do
    [ -d $top/stage/lv2/$d ] || continue
    b=$(grep -m1 -E "^ *lv2_base *=" $d/wscript | sed "s/.*= *'\([^']*\)'.*/\1/")
    [ -n "$b" ] || b=$(basename $d .lv2)
    # (the UI's sources: the wscript's second source line, lv2_gui's)
    usrc=$(grep -E "^ *source *=" $d/wscript | sed -n 2p | sed "s/.*= *//; s/[][',]/ /g")
    [ -n "$usrc" ] || { echo "noui $d"; continue; }
    files=""; for f in $usrc; do files="$files $d/$f"; done
    if $cxx -O2 -fPIC -shared -fvisibility=hidden -I$d -Ixputty/header -Ixputty/header/widgets -Ixputty/header/dialogs -Ixputty/resources \
         -Ixputty/lv2_plugin -Ixputty -IDSP -I$lv2 -I$lv2/lv2/core -I$top/lv2compat -I$xl/include -I$xl/include/cairo \
         -Wl,-rpath,/usr/local/pkg/xlibs/lib -Wl,-rpath,'$ORIGIN/..' -Wl,-rpath-link,$xl/lib -Wl,--exclude-libs,ALL -Wl,--no-undefined \
         -o $top/stage/lv2/$d/${b}_gui.so $files $top/libxcairo.a -L$xl/lib -lcairo -lX11 -lstdc++ -lm 2> $top/$d.ui.err; then
      $strip --strip-unneeded $top/stage/lv2/$d/${b}_gui.so
      echo "ui   $d $(stat -c %s $top/stage/lv2/$d/${b}_gui.so)"
    else
      rm -f $top/stage/lv2/$d/${b}_gui.so
      echo "FAILUI $d: $(grep -m1 -E 'error|undefined' $top/$d.ui.err)"
    fi
  done
  cd $top
else
  echo "note: no X libraries (ports/xlibs): the plugins without their windows"
fi
cp /opt/cross/$tri-linux-musl/lib/libstdc++.so.6 /opt/cross/$tri-linux-musl/lib/libgcc_s.so.1 $top/stage/lv2/
$strip --strip-unneeded $top/stage/lv2/libstdc++.so.6 $top/stage/lv2/libgcc_s.so.1
