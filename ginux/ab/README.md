# Rootless Ginux A/B harness

Boots a Rocky rootfs under a given Ginux runtime build, runs one probe as
init, and records whether the guest survives. Results from 2026-12-03 are in
`../FINDINGS.md` under "Upstream A/B, 2026-12-03".

It runs on the workstation in a user namespace (`unshare -Urm --map-auto
--pid`): no sudo, no systemd, no sshd, no Proxmox. Do not run it on pmve1-3.

## Use

    ./build-variants.sh ~/src/ginux-55de288 out/      # stock, fd, wx, wx-fd
    ./run-ab.sh out/fd p-claude                        # one boot, full output
    ./run-ab.sh out/fd p-claude 25                     # 25 boots, tallied

Needs: a cached Ginux rootfs tarball (`/var/lib/ginux/images/*/rootfs.tar`, or
set `GINUX_ROOTFS_TAR`), subuid/subgid ranges for `--map-auto`, host `node`,
`claude`, `docker`, and `gcc` with static libc. `GINUX_WORK` (default `./work`,
git-ignored) holds the guest tree, the copied test binaries, and the stderr of
each run as `audit.<runtime>.<probe>`.

Node and Claude run from host copies (`/opt/n`, `/opt/claude`) so no install
happens inside the guest. Every probe is `--version`-sized: nothing logs in,
opens a TUI, or touches the network.

## Probes

| Probe | Checks |
|---|---|
| `p-claude` | `claude --version` (Bun binary, many threads) |
| `p-node` | Node with JIT |
| `p-jitless` | `node --jitless` |
| `p-nodekids` | Node spawning 30 children |
| `p-pthread` | Node crypto threadpool |
| `p-docker` | Docker client `--version` (Go, needs `sigaltstack`) |
| `p-int80` | a 32-bit `int 0x80` syscall from `int80.c` |
| `probe-all` | free, chmod, tar, ownership, useradd, `cp -a`, high fds, Node, Claude in one boot |

In `probe-all`, the `pipes` line fails because `/dev/fd` is missing, and the
`tar` line fails at creation, not extraction. Neither tests its subject.
