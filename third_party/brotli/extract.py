#!/usr/bin/env python3
"""Brotli's data (RFC 7932: the static dictionary, its 121 word
transforms, the context lookup tables), taken from the reference
library as installed (libbrotlicommon, MIT): dictionary.bin (122,784
bytes), transforms.txt (one line each: prefix, type, suffix as hex),
context.bin (the 4 context modes' lookup tables, 512 bytes each)."""
import ctypes, os, sys
lib = ctypes.CDLL(sys.argv[1] if len(sys.argv) > 1 else "libbrotlicommon.so.1")
here = os.path.dirname(os.path.abspath(__file__))

class Dictionary(ctypes.Structure):
    _fields_ = [("size_bits_by_length", ctypes.c_uint8 * 32), ("offsets_by_length", ctypes.c_uint32 * 32),
                ("data_size", ctypes.c_size_t), ("data", ctypes.POINTER(ctypes.c_uint8))]
lib.BrotliGetDictionary.restype = ctypes.POINTER(Dictionary)
d = lib.BrotliGetDictionary().contents
open(os.path.join(here, "dictionary.bin"), "wb").write(bytes(d.data[:d.data_size]))
print("dictionary", d.data_size, "bytes; size bits", list(d.size_bits_by_length)[:25])

class Transforms(ctypes.Structure):
    _fields_ = [("prefix_suffix_size", ctypes.c_uint16), ("prefix_suffix", ctypes.POINTER(ctypes.c_uint8)),
                ("prefix_suffix_map", ctypes.POINTER(ctypes.c_uint16)), ("num_transforms", ctypes.c_uint32),
                ("triplets", ctypes.POINTER(ctypes.c_uint8))]
lib.BrotliGetTransforms.restype = ctypes.POINTER(Transforms)
t = lib.BrotliGetTransforms().contents
ps = bytes(t.prefix_suffix[:t.prefix_suffix_size])
def piece(i):
    off = t.prefix_suffix_map[i]
    n = ps[off]
    return ps[off + 1: off + 1 + n]
with open(os.path.join(here, "transforms.txt"), "w") as f:
    for k in range(t.num_transforms):
        p, ty, s = t.triplets[3 * k], t.triplets[3 * k + 1], t.triplets[3 * k + 2]
        f.write("%s %d %s\n" % (piece(p).hex() or "-", ty, piece(s).hex() or "-"))
print("transforms", t.num_transforms)
ctx = (ctypes.c_uint8 * 2048).in_dll(lib, "_kBrotliContextLookupTable")
open(os.path.join(here, "context.bin"), "wb").write(bytes(ctx))
print("context tables 2048 bytes")
