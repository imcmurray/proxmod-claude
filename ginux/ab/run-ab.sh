#!/bin/bash
# Rootless A/B of Ginux runtime builds on the workstation. No sudo, no systemd.
# usage: run-ab.sh RUNTIME PROBE [COUNT]
#   RUNTIME  path to a built `ginux` runtime (see build-variants.sh)
#   PROBE    a name from probes/ without .sh: p-claude p-node p-jitless p-nodekids
#            p-pthread p-docker p-int80 probe-all
#   COUNT    repeat boots and tally outcomes (default 1)
# env: GINUX_WORK (scratch dir, default ./work), GINUX_ROOTFS_TAR (cached Rocky
#      rootfs, default /var/lib/ginux/images/*/rootfs.tar), NODE_BIN, CLAUDE_BIN
# Do not run on pmve1-3. Delete $GINUX_WORK/rootfs to rebuild the guest tree;
# it is owned by a subuid, so remove it with `unshare -Ur --map-auto rm -rf`.
set -eu
here=$(cd "$(dirname "$0")" && pwd); bin=$(readlink -f "$1"); probe=$2; n=${3:-1}
export GINUX_WORK=${GINUX_WORK:-$here/work}
export GINUX_ROOTFS_TAR=${GINUX_ROOTFS_TAR:-$(ls /var/lib/ginux/images/*/rootfs.tar | head -1)}
export NODE_BIN=${NODE_BIN:-$(command -v node)}
export CLAUDE_BIN=${CLAUDE_BIN:-$(readlink -f "$(command -v claude)")}
mkdir -p $GINUX_WORK
[ -e $GINUX_WORK/docker.bin ] || cp -L "$(command -v docker)" $GINUX_WORK/docker.bin
[ -e $GINUX_WORK/int80 ] || gcc -static -o $GINUX_WORK/int80 $here/int80.c
mkdir -p $GINUX_WORK/extra
[ $GINUX_WORK/extra/spawnwait -nt $here/spawnwait.c ] || gcc -static -O1 -pthread -o $GINUX_WORK/extra/spawnwait $here/spawnwait.c
boot() {
  unshare -Urm --map-auto --propagation private --pid --fork --mount-proc --kill-child \
    bash $here/inner.sh $GINUX_WORK $bin $probe 2>&1
}
one() { boot | grep -aE 'PROBE|EXIT|failed reason|Claude Code|^v[0-9]' | tr '\n' '|'; echo; }
if [ "$n" = 1 ]; then boot; echo "--- guest stderr ($GINUX_WORK/audit.$(basename $bin).$probe)"; cat $GINUX_WORK/audit.$(basename $bin).$probe; else
  for i in $(seq $n); do one; done | sort | uniq -c | sed "s|^|$(basename $bin) $probe |"
fi
