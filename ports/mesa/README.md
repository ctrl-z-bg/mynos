# mesa: OpenGL ES on MyNOS

Mesa 26.3.3, unmodified: its driver for the Raspberry Pis' V3D, OpenGL ES
3.1 and EGL, over gpud's `render/1` (`doc/decisions/gpu.md`).

- `build.sh`: fetches, builds, links `tests/render`'s programs with it.
- `link.sh OUT OBJECT...`: a program with Mesa in it.
- `mynos_drm.c`: the calls Mesa makes to Linux's libdrm, over `render/1`.

Not a package yet (mynos-rawl.13): a program carries its own copy, 20 MB.
There is no EGL window: a program draws in a framebuffer object
(`EGL_PLATFORM_SURFACELESS_MESA`) and copies the picture into its window,
as `tests/render/window.c` does (without the copy: mynos-rawl.12).

`tests/render`, on a Pi 5 or 500 with `/etc/drivers/gpuv3d` on, after
`gpud again`:

- `rendertest`: requests and jobs that must be refused or contained.
- `triangle OUT.ppm [SIZE [FRAMES]]`: at size 256 the picture's MD5 is
  `375210d79c38bb2a0f827386d7f55e3c`, as Mesa's under Linux on a Pi 4.
- `more`: a texture and its smaller copies, a compute shader, 2 million
  triangles, each result checked.
- `window SECONDS [SIZE]`: the triangle turning in a window.
