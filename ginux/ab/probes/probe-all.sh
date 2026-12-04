#!/bin/bash
t(){ n=$1; shift; out=$(timeout 60 "$@" 2>&1 </dev/null | tr '\n' ' ' | cut -c1-160); rc=${PIPESTATUS[0]}; echo "PROBE $n :: $out"; }
echo PROBE start :: alive
t free sh -c 'free -b | sed -n 2p'
t threads sh -c 'getent hosts localhost; echo rc=$?'
t chmod sh -c 'cd /tmp; rm -f cm; echo x>cm; chmod 755 cm; echo rc=$?; stat -c %a cm'
t tar sh -c 'cd /tmp; rm -rf tt; mkdir tt; echo "#!/bin/sh">tt/a; tar cf t.tar --mode=0755 tt/a; rm -rf tt; tar xf t.tar; echo rc=$?; stat -c %a tt/a; tt/a; echo exec=$?'
t owner sh -c 'echo x>/tmp/own; stat -c "%n %u" /tmp/own /usr /rootowned'
t useradd sh -c 'useradd -M probe$$; echo rc=$?'
t listx sh -c 'cp -a /etc/hostname /tmp/cpa; echo rc=$?'
t pipes bash -c 'for i in $(seq 20 60); do eval "exec $i< <(sleep 2)"; done; echo pipes-ok'
t fds bash -c 'ulimit -n; exec 600>&1; echo hi >&600; echo highfd=$?'
t node sh -c '/opt/n/ld --library-path /opt/n/lib /opt/n/node -p "process.version+\" \"+(1+1)"; echo rc=$?'
t nodejitless sh -c '/opt/n/ld --library-path /opt/n/lib /opt/n/node --jitless -p "process.version"; echo rc=$?'
t claude sh -c 'HOME=/tmp /lib64/ld-linux-x86-64.so.2 /opt/claude --version; echo rc=$?'
t claudeexec sh -c 'HOME=/tmp /opt/claude --version; echo rc=$?'
echo PROBE end :: alive
