#!/bin/bash
# Run the official installer (reviewed copy in WORK/extra/install.sh). If
# WORK/extra/chmod-shim exists, a chmod that uses path-form chmod(2) via
# Python is put first on PATH, since coreutils chmod uses fchmodat.
echo PROBE start
export HOME=/tmp/hinst; rm -rf $HOME; mkdir -p $HOME
if [ -e /opt/extra/chmod-shim ]; then
  mkdir -p /tmp/shim; printf '%s\n' '#!/usr/bin/python3' 'import os,sys,stat' \
   'm,ps=sys.argv[1],sys.argv[2:]' \
   'for p in ps:' \
   ' c=os.stat(p).st_mode&0o7777' \
   ' n=c|0o111 if m=="+x" else int(m,8)' \
   ' os.chmod(p,n)' > /tmp/shim/chmod
  python3 -c 'import os; os.chmod("/tmp/shim/chmod",0o755)'
  export PATH=/tmp/shim:$PATH; echo "PROBE shim $(stat -c %a /tmp/shim/chmod)"
fi
bash /opt/extra/install.sh 2>&1 | tail -8
echo "PROBE installer rc=${PIPESTATUS[0]}"
ls -l $HOME/.local/bin/claude 2>&1
$HOME/.local/bin/claude --version; echo "PROBE claude rc=$?"
echo PROBE end
