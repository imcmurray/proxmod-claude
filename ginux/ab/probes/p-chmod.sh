#!/bin/bash
# Which permission-change routes work. coreutils chmod uses fchmodat (268).
echo PROBE start
cd /tmp; rm -f a e f
echo x>a; chmod 755 a; echo "PROBE chmod-cmd rc=$? mode=$(stat -c %a a)"
python3 - <<'P'
import os
def t(name, fn):
    p='/tmp/'+name; open(p,'w').write('x')
    try: fn(p); r='ok'
    except OSError as e: r=e.strerror
    print('PROBE', name, r, oct(os.stat(p).st_mode & 0o777))
t('py-chmod',   lambda p: os.chmod(p, 0o755))
t('py-fchmod',  lambda p: os.fchmod(os.open(p, os.O_RDONLY), 0o755))
t('py-fchmodat-dirfd', lambda p: os.chmod(os.path.basename(p), 0o755, dir_fd=os.open('/tmp', os.O_RDONLY)))
P
echo x>d; install -m 755 d e; echo "PROBE install rc=$? mode=$(stat -c %a e 2>&1)"
cp /bin/true f; echo "PROBE cp-exec mode=$(stat -c %a f)"; ./f; echo "PROBE cp-exec run=$?"
echo PROBE end
