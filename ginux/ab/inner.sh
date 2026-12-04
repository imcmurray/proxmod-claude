#!/bin/bash
# Runs inside `unshare -Urm --map-auto --pid`. Do not run directly; see run-ab.sh.
# usage: inner.sh WORK RUNTIME PROBE
# env: GINUX_ROOTFS_TAR, NODE_BIN, CLAUDE_BIN, GINUX_TIMEOUT (seconds, default 60),
#      GINUX_STDIN (default /dev/null; tui-drive.py sets /dev/stdin, a host pty)
# Files in WORK/extra/ are copied to /opt/extra in the guest. The host's
# resolv.conf is copied in, since the guest shares the host network.
set -u; W=$1; bin=$2; probe=$3; here=$(cd "$(dirname "$0")" && pwd); R=$W/rootfs
if [ ! -e $R/.ready ]; then
 mkdir -p $R
 tar xpf "$GINUX_ROOTFS_TAR" -C $R --exclude='dev/*' || true
 mkdir -p $R/opt/n/lib $R/work $R/tmp $R/run/systemd
 cp -L "$NODE_BIN" $R/opt/n/node; cp -L /lib64/ld-linux-x86-64.so.2 $R/opt/n/ld
 for l in $(ldd "$NODE_BIN" | grep -oE '/[^ ]+\.so[^ ]*'); do cp -Ln $l $R/opt/n/lib/; done
 cp -L "$CLAUDE_BIN" $R/opt/claude; chmod 755 $R/opt/claude
 rm -rf $R/proc/* $R/sys/*
 for d in console null zero random urandom tty; do : > $R/dev/$d; done
 # Host uid 65534 is what the guest sees as its own uid 0.
 chown -R 65534:65534 $R; mkdir $R/rootowned; touch $R/.ready
fi
cp $here/probes/$probe.sh $R/probe.sh; cp $W/docker.bin $R/opt/docker; cp $W/int80 $R/opt/int80
rm -rf $R/opt/extra; [ -d $W/extra ] && cp -r $W/extra $R/opt/extra && chown -R 65534:65534 $R/opt/extra
cp -L /etc/resolv.conf $R/etc/resolv.conf
chmod 755 $R/probe.sh $R/opt/docker $R/opt/int80; chown 65534:65534 $R/probe.sh; chmod 1777 $R/tmp
for d in null zero random urandom; do mount --bind /dev/$d $R/dev/$d; done
fg=; [ "${GINUX_STDIN:-/dev/null}" != /dev/null ] && fg=--foreground  # stay in the pty foreground group
cd /; timeout $fg -k 5 ${GINUX_TIMEOUT:-60} $bin native $here/probe.toml $R configured 2>$W/audit.$(basename $bin).$probe <${GINUX_STDIN:-/dev/null}
echo "EXIT=$?"
