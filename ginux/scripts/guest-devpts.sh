#!/bin/sh
# Mount a private devpts on the Ginux guest so OpenSSH can allocate a pty.
# Run on the Debian trial VM, as root. The guest mount() acknowledgement
# does not create a real devpts, and /dev/ptmx is absent until this runs.
# The device nodes survive a guest restart. The mount does not survive a
# VM reboot, so the VM unit ginux-guest-devpts.service runs this at boot.
set -eu
root=${1:-/var/lib/ginux/instances/claude/root}
pts=$root/dev/pts
if [ ! -d "$pts" ]; then
    exit 0
fi
fstype=$(findmnt -n -o FSTYPE --target "$pts" || true)
if [ "$fstype" != devpts ]; then
    mount -t devpts -o newinstance,ptmxmode=0666,mode=620,gid=65534 devpts "$pts"
fi
if [ ! -e "$root/dev/ptmx" ]; then
    ln -s pts/ptmx "$root/dev/ptmx"
fi
if [ ! -e "$root/dev/tty" ]; then
    mknod -m 666 "$root/dev/tty" c 5 0
    chown 65534:65534 "$root/dev/tty"
fi
