# Rootless Ginux A/B harness

Boots a Rocky rootfs under a given Ginux runtime build, runs one probe as
init, and records whether the guest survives. Results from 2026-12-03 are in
`../FINDINGS.md` under "Upstream A/B, 2026-12-03".

It runs on the workstation in a user namespace (`unshare -Urm --map-auto
--pid --mount-proc`): no sudo, no systemd, no sshd, no Proxmox. Do not run it
on pmve1-3. Without `--mount-proc` the supervisor reads the outer `/proc`, and
every `/proc/self/fd/N` link in the guest reads as `/dev/console`.

## Use

    ./build-variants.sh ~/src/ginux-55de288 out/      # stock, fd, wx, wx-fd
    ./run-ab.sh out/fd p-claude                        # one boot, full output
    ./run-ab.sh out/fd p-claude 25                     # 25 boots, tallied

Needs: a cached Ginux rootfs tarball (`/var/lib/ginux/images/*/rootfs.tar`, or
set `GINUX_ROOTFS_TAR`), subuid/subgid ranges for `--map-auto`, host `node`,
`claude`, `docker`, and `gcc` with static libc. `GINUX_WORK` (default `./work`,
git-ignored) holds the guest tree, the copied test binaries, and the stderr of
each run as `audit.<runtime>.<probe>`.

Node and Claude run from host copies (`/opt/n`, `/opt/claude`), except in
the install probes. Every probe ends at `--version`: nothing logs in or opens
a TUI. `GINUX_TIMEOUT` (seconds, default 60) bounds each boot; the install
probes need about 900. A single run prints the guest's stderr after its stdout.

The guest tree persists between runs, and the install probes change it. Reset
it between builds:

    unshare -Ur --map-auto rm -rf "$GINUX_WORK/rootfs"

## Install probes

They read `$GINUX_WORK/extra/`, copied to `/opt/extra` in the guest, and use
the network, which the guest shares with the host.

- `p-npm` needs `extra/node.tar.gz`: the official `node-vX-linux-x64.tar.gz`,
  checked against its `SHASUMS256.txt`. The image has no `xz`. Touch
  `extra/jitless` for builds without the W+X allowance.
- `p-installer` needs `extra/install.sh`: a copy of `https://claude.ai/install.sh`
  that you have read. Touch `extra/chmod-shim` to put a Python `chmod` first on
  PATH.

## Interactive runs

`tui-drive.py RUNTIME STEPS` gives the guest a host pty as its console (120x40)
and prints the screen, rendered with `pyte`, after each step. `TUI_PROBE` picks
the probe (default `p-tui`); `TUI_RAW` saves the raw bytes. Steps are split on
commas, so typed text cannot contain one.

    ./tui-drive.py out/fd '30,4:\x1b[B,6:\r,15'      # theme picker, then login screen

To log in yourself, attach your own terminal:

    GINUX_STDIN=/dev/stdin GINUX_TIMEOUT=1800 ./run-ab.sh out/fd p-tui

The login lands in the guest at `/tmp/htui/.claude`. `p-prompt` and
`p-bashtool` reuse it. Delete the guest tree when you are done with it.

## Probes

| Probe | Checks |
|---|---|
| `p-claude` | `claude --version` (Bun binary, many threads) |
| `p-node` | Node with JIT |
| `p-jitless` | `node --jitless` |
| `p-nodekids` | Node spawning 30 children |
| `p-pthread` | Node crypto threadpool |
| `p-docker` | Docker client `--version` (Go, needs `sigaltstack`) |
| `p-chmod` | coreutils `chmod`, Python `chmod`/`fchmod`/`fchmodat`, `install -m`, copying an executable |
| `p-npm` | Node from tarball, `libatomic`, `npm install -g @anthropic-ai/claude-code`, then `claude --version` |
| `p-installer` | the official installer, then `~/.local/bin/claude --version` |
| `p-tui` | interactive `claude` on the console (through `tui-drive.py` or your terminal) |
| `p-prompt` | `claude -p` with the stored login |
| `p-bashtool` | `claude -p` that must use the Bash tool, with a debug log |
| `p-console-fd` | `/proc/self/fd` and `/proc/self/cwd` links, and descriptor reuse |
| `p-mkdir` | `mkdir` shapes, including Claude's `/tmp/claude-0` |
| `p-spawnwait` | Bun's spawn, wait, pidfd, realpath and temp-root calls in C (`spawnwait.c`); compare with a host run |
| `p-int80` | a 32-bit `int 0x80` syscall from `int80.c` |
| `probe-all` | free, chmod, tar, ownership, useradd, `cp -a`, high fds, Node, Claude in one boot |

In `probe-all`, the `pipes` line fails because `/dev/fd` is missing, and the
`tar` line fails at creation, not extraction. Neither tests its subject.
