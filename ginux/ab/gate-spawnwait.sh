#!/bin/bash
# Guest-versus-host gate for a Ginux checkout, used as devteam's --ui-cmd.
# Run from the checkout after `make build`. It compiles spawnwait.c, runs it
# on the host and in a guest on the checkout's supervisor, and requires the
# same output once pids, fds, path lengths and padding are normalised. With
# GATE_CLAUDE=1 it also boots Claude Code (`--version`) in the guest, which
# needs the console fd table raised (55de288-console-fd-4096.patch).
#
#   gate-spawnwait.sh [SUPERVISOR]   default: ./target/x86_64-unknown-linux-gnu/release/ginux
#   GATE_WORK   harness work dir (default ~/.devteam/gates/ginux-work; rootfs built on first run)
set -u
here=$(cd "$(dirname "$0")" && pwd)
bin=$(readlink -f "${1:-$PWD/target/x86_64-unknown-linux-gnu/release/ginux}")
W=${GATE_WORK:-$HOME/.devteam/gates/ginux-work}
[ -x "$bin" ] || { echo "GATE FAIL: no supervisor at $bin (run make build first)"; exit 1; }
mkdir -p "$W"
t=$(mktemp -d -p "$W" gate.XXXXXX)
trap 'rm -rf "$t"' EXIT

norm() {
  sed -E -e "s#$t/#/tmp/#g" -e '/^uid=/d' -e 's/uid=[0-9]+/uid=U/g' \
    -e 's/= [1-9][0-9]*/= +/g' -e 's/fd=[0-9]+/fd=F/g' -e 's/readlink=[0-9]+/readlink=L/g' -e 's/ +=/ =/g'
}

sed "s#/tmp/#$t/#g" "$here/spawnwait.c" > "$t/host.c"
gcc -static -O1 -pthread -o "$t/host" "$t/host.c" || { echo "GATE FAIL: host build"; exit 1; }
(cd "$t" && ./host) | norm > "$t/host.out"

cp "$bin" "$t/gate"
GINUX_WORK=$W "$here/run-ab.sh" "$t/gate" p-spawnwait > "$t/guest.raw" 2>&1
sed -n '/^uid=/,/^PROBE spawnwait/p' "$t/guest.raw" | grep -v '^PROBE' | norm > "$t/guest.out"

rc=0
if [ ! -s "$t/guest.out" ]; then
  echo "GATE FAIL: spawnwait produced no guest output"; tail -20 "$t/guest.raw"; rc=1
elif ! diff -u --label host --label guest "$t/host.out" "$t/guest.out"; then
  echo "GATE FAIL: guest differs from host (lines above: - host, + guest)"; rc=1
else
  echo "GATE PASS: spawnwait guest matches host ($(wc -l < "$t/host.out") lines)"
fi

if [ "${GATE_CLAUDE:-0}" != 1 ]; then
  :
elif GINUX_WORK=$W "$here/run-ab.sh" "$t/gate" p-claude 2>&1 | grep -q 'Claude Code'; then
  echo "GATE PASS: claude --version runs in the guest"
else
  echo "GATE FAIL: claude --version did not run in the guest"; rc=1
fi
exit $rc
