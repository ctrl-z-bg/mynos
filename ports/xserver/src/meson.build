# MyNOS's display part (ports/xserver)
xmynos_server = executable(
    'Xmynos',
    ['mynos.c', 'windows.c', 'wm.c', '../../mi/miinitext.c', '../../mi/miinitext.h'],
    include_directories: inc,
    dependencies: [common_dep, dependency('xcb', static: true), dependency('xcb-xfixes', static: true)],
    link_with: [
        libxserver_main,
        libxserver_fb,
        libxserver,
        libxserver_xkb_stubs,
        libxserver_xi_stubs,
        libxserver_glx,
        libglxvnd,
    ],
    install: true,
)
