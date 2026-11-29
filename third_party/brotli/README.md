Brotli's data tables (RFC 7932): the static dictionary (`dictionary.bin`),
its 121 word transforms (`transforms.txt`: prefix, transform type, suffix;
hex, `-` empty), the context modes' lookup tables (`context.bin`, 4 x 512
bytes: a table for the last byte, one for the byte before it). Taken from
the reference implementation, google/brotli 1.2.0 (MIT, see COPYRIGHT), as
installed (libbrotlicommon), by `extract.py`. Ariadne's own decoder
(`ariadne/brotli.ml`, written from the RFC) uses them for WOFF2 fonts and
`Content-Encoding: br`.
