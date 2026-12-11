# fresco.py: the bull-leaping fresco of Knossos (mynos-4zav.21), painted on
# a back wall: 48 x 24, three blocks' faces across, two courses (the
# engine paints each 16 x 12 on its ashlar: blocks.txt's block NAME face
# ashlar left). After the palace's own: the bull charging in a flying
# gallop, an acrobat gripping his horns, one upside down in a handspring
# on his back, one behind him, arms raised, to catch: the hint that he is
# to be leapt over (the duel's SPACE with the step toward him, as he
# charges). Dark figures on the lit plaster, a dark frame.
#   python3 art/fresco.py            (prints it)
W, H = 48, 24
DARK, LIT = '-', 'X'

def picture():
    g = [[LIT] * W for _ in range(H)]
    def dot(x, y):
        if 0 <= x < W and 0 <= y < H: g[y][x] = DARK
    def line(a, b):
        (x0, y0), (x1, y1) = a, b
        n = max(abs(x1 - x0), abs(y1 - y0), 1)
        for i in range(n + 1):
            dot(round(x0 + (x1 - x0) * i / n), round(y0 + (y1 - y0) * i / n))
    def ell(cx, cy, rx, ry):
        for y in range(H):
            for x in range(W):
                if ((x - cx) / rx) ** 2 + ((y - cy) / ry) ** 2 <= 1: dot(x, y)
    # the frame
    for x in range(W): dot(x, 0); dot(x, H - 1)
    for y in range(H): dot(0, y); dot(W - 1, y)
    # the bull, charging right: his body, his head low, the horns forward
    # and up; the flying gallop: forelegs stretched forward, hind legs back
    ell(24, 15, 9.5, 3.2)
    ell(32, 14.5, 3, 3.2)                  # the shoulders' hump
    line((34, 14), (38, 17)); line((34, 15), (38, 18)); line((35, 13), (39, 16))   # the neck down
    ell(39.5, 17.5, 2, 1.6)                # the head
    line((39, 15), (41, 12)); line((41, 12), (43, 11))                             # the horns
    line((38, 15), (39, 12)); line((39, 12), (40, 10))
    line((31, 17), (37, 21)); line((30, 17), (35, 21))                             # the forelegs
    line((17, 17), (11, 21)); line((16, 17), (9, 20))                              # the hind legs
    line((15, 14), (12, 12)); line((12, 12), (11, 15))                             # the tail
    # the acrobat at the horns, gripping them, thrown up
    line((43, 11), (44, 8)); dot(44, 7); dot(45, 7)                                # his arms, his head
    line((44, 8), (44, 4)); line((44, 4), (42, 2)); line((44, 5), (46, 3))         # body, legs
    # the acrobat on his back, upside down: hands on the back, legs arched over
    line((23, 11), (24, 9)); line((26, 11), (25, 9))                               # the arms
    dot(24, 9); dot(25, 9); dot(24, 10); dot(25, 10)                               # the head
    line((24, 8), (25, 4)); line((25, 8), (26, 4))                                 # the body
    line((25, 4), (22, 2)); line((26, 4), (29, 2))                                 # the legs, apart
    # the catcher behind him, arms raised
    dot(6, 9); dot(7, 9); dot(6, 10); dot(7, 10)                                   # the head
    line((6, 11), (6, 17)); line((7, 11), (7, 17))                                 # the body
    line((6, 12), (4, 8)); line((7, 12), (9, 8))                                   # the arms
    line((6, 17), (5, 21)); line((7, 17), (8, 21))                                 # the legs
    return [''.join(r) for r in g]

if __name__ == '__main__':
    print('\n'.join(picture()))
