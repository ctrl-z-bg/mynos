Brotli's data tables (RFC 7932): the static dictionary (`dictionary.bin`),
its 121 word transforms (`transforms.txt`: prefix, transform type, suffix;
hex, `-` empty), the context modes' lookup tables (`context.bin`, 4 x 512
bytes: a table for the last byte, one for the byte before it). Taken from
the reference implementation, google/brotli 1.2.0 (MIT, see COPYRIGHT), as
installed (libbrotlicommon), by `extract.py`. Ariadne's own decoder
(`ariadne/brotli.ml`, written from the RFC) uses them for WOFF2 fonts and
`Content-Encoding: br`.

`c/` is the reference implementation's decoder: google/brotli 1.1.0
(https://github.com/google/brotli, tag v1.1.0; tarball sha256
e720a6ca29428b803f4ad165371771f5398faba397edf6778837a18599ea13ff), its
`c/common`, `c/dec` and `c/include` unchanged (MIT, LICENSE). compd
(services/comp: Content-Encoding: br) and fontd (services/font: WOFF2)
decode with it.
