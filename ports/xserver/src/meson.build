# MyNOS's display part (ports/xserver)
xmynos_server = executable(
    'Xmynos',
    ['mynos.c', '../../mi/miinitext.c', '../../mi/miinitext.h'],
    include_directories: inc,
    dependencies: common_dep,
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
