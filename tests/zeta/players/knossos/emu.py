"""An emulator served a command a line (run_zx SERVE=1: tests/zeta/run_zx.ml),
driven through a pipe: a game player's hands and eyes. Its commands:
frames N KEYS, peek A [N], poke A V (A an address or a symbol, SYMBOL+N),
png, text, save / load (states), rec start / rec save FILE."""
import subprocess

class Emu:
    def __init__(self, cmd, env=None, cwd=None):
        self.p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1,
                                  env=env, cwd=cwd)
        first = self.p.stdout.readline()
        if not first.startswith('loaded'):
            raise RuntimeError('emulator: ' + first)
        self.keys = '-'
        self.frame = 0

    def cmd(self, line):
        self.p.stdin.write(line + '\n')
        self.p.stdin.flush()
        r = self.p.stdout.readline().rstrip('\n')
        if r.startswith('error') or r == '':
            raise RuntimeError(f'{line}: {r or "the emulator stopped"}')
        return r

    def log(self):
        """the game's log (the debug port's) since the last asked, its lines joined by |; empty: none"""
        self.p.stdin.write('log\n')
        self.p.stdin.flush()
        r = self.p.stdout.readline()
        if r == '':
            raise RuntimeError('log: the emulator stopped')
        return r.rstrip('\n')

    def many(self, lines):
        """several commands at once (one round trip)"""
        self.p.stdin.write(''.join(l + '\n' for l in lines))
        self.p.stdin.flush()
        out = [self.p.stdout.readline().rstrip('\n') for _ in lines]
        for l, r in zip(lines, out):
            if r.startswith('error') or r == '':
                raise RuntimeError(f'{l}: {r or "the emulator stopped"}')
        return out

    def run(self, n, keys=None):
        """n frames, keys held ("SPACE+8"; "-" none; None: as before)"""
        if keys is not None:
            self.keys = keys or '-'
        self.frame = int(self.cmd(f'frames {n} {self.keys}').split()[1])
        return self.frame

    def peek(self, a, n=None):
        if n is None:
            return int(self.cmd(f'peek {a}'))
        return [int(x) for x in self.cmd(f'peek {a} {n}').split()]

    def peeks(self, names):
        """several single bytes in one round trip: {name: value}"""
        return dict(zip(names, (int(x) for x in self.many([f'peek {n}' for n in names]))))

    def poke(self, a, v):
        self.cmd(f'poke {a} {v}')

    def close(self):
        try:
            self.cmd('quit')
        except Exception:
            pass
        self.p.wait(timeout=30)
