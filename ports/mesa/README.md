# mesa: OpenGL on MyNOS

Mesa 26.3.3, unmodified, as shared libraries: OpenGL, OpenGL ES 3.1 and
EGL. On a Raspberry Pi 5 or 500 the graphics chip draws, through gpud's
`render/1` (`doc/decisions/gpu.md`); elsewhere the processor does, slowly
(Mesa's softpipe).

| Library | For |
|---|---|
| `libEGL.so.1`, `libGLESv2.so.2` | MyNOS's own programs: no X |
| `libOpenGL.so.0` | the desktop's OpenGL functions, without a window system |
| `libGL.so.1` | X programs (GLX), on Xmynos: VirtualGL 3.1.5 over the three above |
| `libgallium-26.3.3.so`, `libdrm.so.2` | Mesa's drivers, and MyNOS's way to gpud (`mynos_drm.c`) |

**X is a layer on top**, never needed: only `libGL` knows it. It gives a
program the GLX that Xmynos has not, draws through Mesa, and puts each
picture in the X window as an image. VirtualGL is changed in one line (it
opens the GPU by EGL without being told), and has no JPEG (its own network
client's). Programs of other machines, by `ssh -X`, ask the X server for
GLX: not there yet (mynos-rawl.16).

    ports/mesa/build.sh aarch64      (or x86_64)
    ports/mesa/check.sh              in QEMU, x86-64: without X, then glxgears

A program links the libraries of `build/mesa-ARCH/stage/lib` with an rpath,
`-Wl,-rpath,/usr/local/pkg/mesa/lib` (`inside.sh`, 6); an X program names
`libGL.so.1` before `libX11.so.6`: it takes some of X's calls too.

Not a package yet, and no EGL window of MyNOS's (mynos-rawl.13): a program
draws in a framebuffer object (`EGL_PLATFORM_SURFACELESS_MESA`) and copies
the picture into its window, as `tests/render/window.c`.

On a Pi 5 or 500, with `/etc/drivers/gpuv3d` on and after `gpud again`,
`tests/render`:

- `rendertest`: requests and jobs that must be refused or contained.
- `triangle OUT.ppm [SIZE [FRAMES]]`: at size 256 the picture's MD5 is
  `375210d79c38bb2a0f827386d7f55e3c`, as Mesa's under Linux on a Pi 4.
- `more`: a texture and its smaller copies, a compute shader, 2 million
  triangles, each result checked (softpipe gets the last wrong, on Linux
  too).
- `window SECONDS [SIZE]`: the triangle turning in a window.
