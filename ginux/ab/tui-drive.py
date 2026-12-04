#!/usr/bin/env python3
"""Drive p-tui in a guest through a host pty and print rendered screens.

usage: tui-drive.py RUNTIME STEPS
  STEPS: comma list of WAIT or WAIT:KEYS, seconds then keys to send.
         KEYS escapes: \\r enter, \\e escape, \\x03 ctrl-c, \\x1b[B down.
  e.g.  '12,0:\\r,6,0:/exit\\r,5'
Needs pyte (pip install pyte). Prints the screen after each step.
"""
import os, pty, sys, time, select, struct, fcntl, termios
import pyte
here = os.path.dirname(os.path.abspath(__file__))
rt, steps = sys.argv[1], sys.argv[2]
COLS, ROWS = 120, 40
screen = pyte.Screen(COLS, ROWS); stream = pyte.ByteStream(screen)
pid, fd = pty.fork()
if pid == 0:
    os.environ['GINUX_STDIN'] = '/dev/stdin'
    os.environ.setdefault('GINUX_TIMEOUT', '300')
    os.execvp('bash', ['bash', f'{here}/run-ab.sh', rt, os.environ.get('TUI_PROBE', 'p-tui')])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack('HHHH', ROWS, COLS, 0, 0))
raw = open(os.environ.get('TUI_RAW', '/dev/null'), 'wb')
def pump(sec):
    end = time.time() + sec
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.2)
        if r:
            try: b = os.read(fd, 65536)
            except OSError: return False
            if not b: return False
            raw.write(b); stream.feed(b)
    return True
def show(label):
    print(f'===== {label}')
    lines = [l.rstrip() for l in screen.display]
    while lines and not lines[-1]: lines.pop()
    print('\n'.join(lines))
alive = True
for i, st in enumerate(steps.split(',')):
    wait, _, keys = st.partition(':')
    if keys and alive:
        os.write(fd, keys.encode().decode('unicode_escape').encode('latin-1'))
    alive = pump(float(wait)) and alive
    show(f'step {i} {st!r}' + ('' if alive else ' (pty closed)'))
    if not alive: break
try: os.kill(pid, 15)
except ProcessLookupError: pass
pump(2)
_, status = os.waitpid(pid, 0)
print('===== driver exit status', status)
