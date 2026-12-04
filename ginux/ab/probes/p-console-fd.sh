#!/bin/bash
# Does Ginux keep treating a descriptor number as the console after the
# program closes it and reuses the number for a file? Run with a tty console.
echo PROBE start
echo '{"theme":"dark"}' > /tmp/f.json
python3 - <<'P'
import os
def rl(p):
    try: return os.readlink(p)
    except OSError as e: return "ERR " + e.strerror
print("PROBE getcwd", os.getcwd(), "proc-cwd", rl("/proc/self/cwd"), "fd0", rl("/proc/self/fd/0"))
for n in (20, 300):
    os.dup2(1, n); os.close(n)                     # n was a console copy
    f = os.open("/tmp/f.json", os.O_RDONLY); os.dup2(f, n); os.close(f)
    try: r = os.pread(n, 8, 0)
    except OSError as e: r = e.strerror
    print("PROBE reused", n, "->", rl(f"/proc/self/fd/{n}"), "pread:", r)
    os.close(n)
f = os.open("/tmp/f.json", os.O_RDONLY)
try: r = os.pread(f, 8, 0)
except OSError as e: r = e.strerror
print("PROBE fresh", f, "->", rl(f"/proc/self/fd/{f}"), "pread:", r)
P
echo PROBE end
