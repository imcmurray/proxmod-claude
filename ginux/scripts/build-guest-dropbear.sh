#!/bin/sh
# Build the static Dropbear that can accept a pubkey login inside a Ginux guest.
# Run this on the Debian trial VM. Do not run it on a Proxmox host.
#
# Recovery listener. Stock OpenSSH finishes a pubkey login once
# patches/49b4230-openssh.patch is in the runtime, and that server owns
# port 2222. Dropbear stays in the login process when DROPBEAR_REEXEC
# is 0, so it never calls fexecve. The guest script binds port 2201.
set -eu

if [ -d /etc/pve ]; then
    echo "build-guest-dropbear: refusing to build on a Proxmox host" >&2
    exit 1
fi

version=2026.94
url="https://matt.ucc.asn.au/dropbear/releases/dropbear-${version}.tar.bz2"
workdir=${1:-/tmp/dropbear-build}
dest=${2:-/var/lib/ginux/instances/claude/root/opt/dropbear}
script_dir=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
patch_file=${DROPBEAR_PATCH:-$script_dir/../patches/dropbear-${version}-ginux.patch}

if [ ! -f "$patch_file" ]; then
    echo "build-guest-dropbear: patch not found: $patch_file" >&2
    exit 1
fi

mkdir -p "$workdir"
cd "$workdir"
if [ ! -f "dropbear-${version}.tar.bz2" ]; then
    wget -O "dropbear-${version}.tar.bz2" "$url"
fi
rm -rf "dropbear-${version}"
tar -xjf "dropbear-${version}.tar.bz2"
cd "dropbear-${version}"
patch -p1 < "$patch_file"
printf '%s\n' '#define DROPBEAR_REEXEC 0' > localoptions.h
./configure \
    --disable-zlib \
    --disable-syslog \
    --disable-lastlog \
    --disable-utmp \
    --disable-utmpx \
    --disable-wtmp \
    --disable-wtmpx \
    --disable-pututline \
    --disable-pututxline
# configure writes a PIE link line. PIE plus -static fails on this toolchain.
sed -i 's/^LDFLAGS=.*/LDFLAGS=-static -no-pie/' Makefile
make STATIC=1 PROGRAMS="dropbear dropbearkey"
if strings dropbear | grep -q 'fexecve failed'; then
    echo "build-guest-dropbear: re-exec string is still present" >&2
    exit 1
fi

install -d -m 755 "$dest"
install -m 755 dropbear dropbearkey "$dest/"
if [ -d /var/lib/ginux/instances/claude/root ]; then
    chown 65534:65534 "$dest" "$dest/dropbear" "$dest/dropbearkey" || true
fi
echo "built $dest/dropbear"
echo "start it inside the guest with: sh /root/start-dropbear.sh"
