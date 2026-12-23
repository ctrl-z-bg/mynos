#!/usr/bin/env python3
# MyNOS: what of POSIX is missing (doc/decisions/posix.md, mynos-otuj.1).
#
# Usage: tools/posix-gaps.py [-a]
#
# musl's functions whose Linux calls MyNOS's kernel does not translate
# (mynos-core/kernel/arch/x86_64/calls.c) and libmynos does not replace: a
# program that calls one gets -ENOSYS. One line for each of musl's objects:
# its functions, the calls. -a: those libmynos replaces too, marked *.
#
# Read from the x86-64 container's libc.a, disassembled: the number put in
# rax before `syscall`, or in rdi before __syscall_cp. A number computed
# otherwise is not seen, and a call that is only a fallback is listed as
# the others: a list to read, not a verdict.
import os, re, subprocess, sys

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
script = r'''
mkdir /tmp/o; cd /tmp/o
for f in /src/mynos-lib/src/*.c; do
  musl-gcc -DMYNOS -O2 -w -I/src/mynos-lib/include -I/src/mynos-lib/src -c $f -o $(basename $f .c).o &
done; wait
A=$(find /usr /opt -name libc.a -path '*musl*' | head -1)
echo "@ours"; nm --defined-only -g *.o | awk 'NF == 3 {print $3}'
echo "@names"; cat $(find /usr/include -name unistd_64.h | head -1)
echo "@nm"; nm -A --defined-only -g $A 2>/dev/null
echo "@dis"; objdump -dr --no-show-raw-insn $A
'''
out = subprocess.run(['podman', 'run', '--rm', '-v', root + ':/src:ro',
                      'mynos-dev-x86_64', 'sh', '-euc', script],
                     check=True, stdout=subprocess.PIPE, text=True).stdout
part = {}
for piece in re.split(r'^@(?=(?:ours|names|nm|dis)$)', out, flags=re.M)[1:]:
    name, _, text = piece.partition('\n')
    part[name] = text

table = open(root + '/mynos-core/kernel/arch/x86_64/calls.c').read()
table = table[table.index('linux_calls[NCALLS] = {'):]
table = re.sub(r'/\*.*?\*/', '', table[:table.index('\n};')], flags=re.S)
kernel = {int(n) for n in re.findall(r'\[(\d+)\]\s*=', table)}
ours = set(part['ours'].split())
names = {int(n): s for s, n in re.findall(r'#define __NR_(\w+) (\d+)', part['names'])}

defs = {}
for line in part['nm'].splitlines():
    m = re.match(r'.*:([^:]+\.l?o):\S*\s+\w\s+(\S+)$', line)
    if m: defs.setdefault(m.group(1), set()).add(m.group(2))

def reg(r):                               # eax, rax -> ax; r8d -> r8
    return re.sub(r'd$', '', r) if re.match(r'r\d', r) else r[1:]

calls, obj, regs = {}, None, {}
for line in part['dis'].splitlines():
    m = re.match(r'(\S+\.l?o):\s+file format', line)
    if m: obj = m.group(1); continue
    if re.match(r'[0-9a-f]+ <.+>:$', line): regs = {}; continue
    m = re.search(r'\tmov\s+\$0x([0-9a-f]+),%([er]\w+)$', line)
    if m: regs[reg(m.group(2))] = int(m.group(1), 16); continue
    m = re.search(r'\tmov\s+%([er]\w+),%([er]\w+)$', line)
    if m: regs[reg(m.group(2))] = regs.get(reg(m.group(1))); continue
    m = re.search(r'\txor\s+%([er]\w+),%([er]\w+)$', line)
    if m and m.group(1) == m.group(2): regs[reg(m.group(1))] = 0; continue
    if re.search(r'\tsyscall\s*$', line): n = regs.get('ax')
    elif re.search(r'R_X86_64_\w+\s+(__syscall_cp|syscall)\b', line): n = regs.get('di')
    else: continue
    if n in names: calls.setdefault(obj, set()).add(n)

everything = '-a' in sys.argv[1:]
missing = replaced = 0
for o in sorted(calls):
    gaps = sorted(n for n in calls[o] if n not in kernel)
    if not gaps: continue
    globals_ = defs.get(o, set())
    mark = bool(globals_ & ours)
    missing += not mark; replaced += mark
    if mark and not everything: continue
    shown = sorted(n for n in globals_ if not n.startswith('_')) or sorted(globals_)
    print('%s%-44s %s' % ('* ' if mark else '', ','.join(shown),
                          ','.join(names[n] for n in gaps)))
print('%d of musl\'s objects make calls MyNOS does not have; %d more are replaced '
      'by libmynos; the kernel translates %d calls' % (missing, replaced, len(kernel)),
      file=sys.stderr)
