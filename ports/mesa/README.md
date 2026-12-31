# mesa: OpenGL on MyNOS

Mesa 26.3.3 as shared libraries: OpenGL, OpenGL ES 3.1 and
EGL. On a Raspberry Pi 4, 400, 5 or 500, and on a PC with an Ivy Bridge
(Intel HD Graphics 2500, 4000; OpenGL ES 3.0 there), the graphics chip
draws, through gpud's `render/1` (`doc/decisions/gpu.md`); elsewhere the
processor does, slowly (Mesa's softpipe).

| Library | For |
|---|---|
| `libEGL.so.1`, `libGLESv2.so.2` | MyNOS's own programs: no X |
| `libOpenGL.so.0` | the desktop's OpenGL functions, without a window system |
| `libGL.so.1` | X programs (GLX), on Xmynos: VirtualGL 3.1.5 over the three above |
| `libgallium-26.3.3.so`, `libdrm.so.2` | Mesa's drivers, and MyNOS's way to gpud (`mynos_drm.c`; `mynos_drm_i915.h`, Linux's i915's calls for Intel's driver) |

**X is a layer on top**, never needed: only `libGL` knows it. It gives a
program the GLX that Xmynos has not, draws through Mesa, and puts each
picture in the X window as an image. VirtualGL is changed
(`patches/virtualgl.patch`): it opens the GPU by EGL without being told;
it says that GLX is there though Xmynos has none; and it takes a display
that the program opened without it, as SDL does (libX11 by `dlopen`: an X
program of SDL's needs nothing special). It has no JPEG (its own network
client's). Programs of other machines, by `ssh -X`, ask the X server for
GLX: not there yet (mynos-rawl.16).

    ports/mesa/build.sh aarch64      (or x86_64)
    ports/mesa/check.sh              in QEMU, x86-64: without X, then glxgears

A program links the libraries of `build/mesa-ARCH/stage/lib` with an rpath,
`-Wl,-rpath,/usr/local/pkg/mesa/lib` (`inside.sh`, 6); an X program names
`libGL.so.1` before `libX11.so.6`: it takes some of X's calls too.

**A window without X**: `mynos_egl.h`. The program makes its window with
display/1, and gives EGL its size, its pixels and a call that shows them;
`eglSwapBuffers` does the rest (`tests/render/window.c`). Without a window,
`EGL_PLATFORM_SURFACELESS_MESA` and a framebuffer object
(`tests/render/triangle.c`). It is Mesa's one patch
(`patches/mesa.patch`).

The package is `mesa` (`package`): these libraries, their headers and
`glxgears`; it needs `xlibs` (libGL's), and `xserver` only for X programs.

`tests/render`, on such a machine (the word `off` in `/etc/drivers/gpuv3d`,
on Intel in `/etc/drivers/gpu3d`, turns the chip off: then the processor
draws):

- `rendertest`: requests and jobs that must be refused or contained.
- `triangle OUT.ppm [SIZE [FRAMES]]`: at size 256 the picture's MD5 is
  `375210d79c38bb2a0f827386d7f55e3c` on a Pi, as Mesa's under Linux on a
  Pi 4 (Intel rounds otherwise: by 1 of 255 at most).
- `more`: a texture and its smaller copies, a compute shader (where there is
  OpenGL ES 3.1), 2 million triangles, depth, each result checked (softpipe gets the last wrong, on Linux
  too).
- `window SECONDS [SIZE]`: the triangle turning in a window, resized half
  way, the new size's corners checked.
- `hang [N]`: a shader that never ends: the chip taken back from it.
