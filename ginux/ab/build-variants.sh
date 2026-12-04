#!/bin/bash
# Build the runtime variants used in the 2026-12-03 A/B from a Ginux checkout.
# usage: build-variants.sh GINUX_SRC OUTDIR      (checkout should be 55de288)
#   stock   unchanged
#   fd      NATIVE_PROC_FD_LIMIT 512 -> 4096
#   wx      allow mmap/mprotect (9, 10) in native_arguments_allowed
#   wx-fd   both
# The source file is restored afterwards. Builds go to OUTDIR/target so the
# checkout's own target/ is not overwritten.
set -eu
src=$(readlink -f "$1"); out=$(mkdir -p "$2" && readlink -f "$2")
M=$src/crates/ginux-init/src/main.rs; cp $M $out/main.rs.orig; trap 'cp $out/main.rs.orig $M' EXIT
export RUSTFLAGS='-C linker=rust-lld -C link-arg=-nostdlib -C link-arg=-static -C link-arg=-no-pie -C relocation-model=static'
b() { (cd $src && CARGO_TARGET_DIR=$out/target cargo build -q -p ginux-init --target x86_64-unknown-linux-gnu --release)
      cp $out/target/x86_64-unknown-linux-gnu/release/ginux $out/$1; }
fd()  { sed -i 's/^const NATIVE_PROC_FD_LIMIT: usize = 512;/const NATIVE_PROC_FD_LIMIT: usize = 4096;/' $M; }
wx()  { sed -i 's/^            299 => registers.rdx <= 16,/            9 | 10 => true,\n&/' $M; }
chk() { cmp -s $out/main.rs.orig $M && { echo "edit did not apply: $1" >&2; exit 1; } || true; }
b stock
fd; chk fd; b fd; cp $out/main.rs.orig $M
wx; chk wx; b wx
fd; b wx-fd
