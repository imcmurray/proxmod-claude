# Ginux is not a replacement for the Claude Code LXC

**Keep `agentic.sh`.** A Ginux Rocky instance can boot, and Node can be forced to start inside it. That is not a Claude Code workbench, and it is not a stronger boundary than the LXC we already run.

Tested 2026-11-12 through 2026-11-13 on `ian-hpprodesk600g3mt` (EndeavourOS, kernel 7.2.11-arch1-1, x86_64), against Ginux commit `49b4230` (`https://github.com/gmkurtzer/ginux`). The Ginux tree was a separate clone at `/home/ianm/Development/ginux`. The supervisor changes below are local to that clone. They are not upstream. The Node and systemd diff is [`patches/49b4230-systemd-node.patch`](patches/49b4230-systemd-node.patch). The later `sigaltstack` diff is [`patches/49b4230-sigaltstack.patch`](patches/49b4230-sigaltstack.patch).

## What the LXC already is

`agentic.sh` builds a privileged Ubuntu 24.04 container on Proxmox: Claude Code, Node 22, Python 3.12, Go, Rust, Docker, optional code-server, SSH, `pct enter`, snapshots, and Proxmox backups. A first deploy is about 10–15 minutes, then a browser login to Anthropic.

The container is a workbench. It is privileged and AppArmor-unconfined so Docker can run. `docker compose build` does not work inside it. Host files are not the container root, and a privileged LXC is a known escape class. The thing it does provide is a normal Linux userspace: `apt`, `chmod`, a TTY, a LAN address, and a project disk that survives reboot.

That is the bar Ginux had to clear.

## What Ginux actually did

We did not use the documented QEMU path. `make doctor` fails on this host on purpose (it wants Darwin arm64, `hdiutil`, and a pinned qcow2). `make host-run` forces QEMU TCG even when KVM is present. The native backend builds and runs here:

```bash
cargo build -p ginux-init --target x86_64-unknown-linux-gnu --release
```

The release binary is the runtime (`launch`, `native`, `instance-validate`). `create`, `start`, and `attach` live in `scripts/ginux-host-controller.sh`, installed as `/usr/local/bin/ginux`, which calls `/usr/local/libexec/ginux-instance-helper` through sudo. Starting an instance needs real root for `mknod`, `chown 65534`, and `chroot`. `ginux start NAME --audit` does not attach. The console is a FIFO; `authorize-attach` chowns it to the operator. Detach is Ctrl-]. The recipe's development root password is `ginux`.

Two instances:

| Instance | Recipe | Result |
|---|---|---|
| `rocky` | Upstream wide Rocky systemd image | Did not boot until virtual `sysinfo` reported the recipe RAM. After that patch, login worked and a guest `/tmp` write stayed inside the instance overlay. |
| `claude` | [`contracts/claude-node.toml`](contracts/claude-node.toml) | Booted to multi-user. Host path probe returned `ENOENT`. Port 443 worked and port 80 was denied. Node ran only after two more supervisor patches and a loader workaround. |

`claude` reached multi-user with three failed units that the tighter contract causes and then ignores: `systemd-sysusers` (`/etc/.pwd.lock`), `ldconfig` (`/etc/ld.so.cache~`), and `systemd-update-done`. Root login still works. `dnf` cannot open its rpmdb under `/usr` on that contract. The workbench contract on the VM opened those paths. See [Dev parity](#dev-parity).

## The Node result

Node.js v26.13.1 was unpacked from the official linux-x64 tarball into `/opt`. `tar` exited non-zero because `chmod` of mode `0755` returned `EPERM`. The files were on disk. The `node` binary was not executable. The image was also missing `libatomic.so.1`. `dnf` could not install it (`/usr` is on the write deny list, and this image has no `dnf download` command). The library was taken from the Rocky 10 BaseOS RPM and unpacked with `rpm2cpio` and a small Python cpio reader into `/opt/lib`.

The process that actually ran:

```bash
LD_LIBRARY_PATH=/opt/lib /lib64/ld-linux-x86-64.so.2 \
  /opt/node-v26.13.1-linux-x64/bin/node /tmp/node-check.js
```

On 2026-11-13 it printed `NODE_RESULT_END` and the instance stayed up:

```text
version v26.13.1
host ENOENT
tmp ok
etc EPERM
usr EPERM
root ok
http EPERM
https 200
```

`host` is a `stat` of this repo's README via its host path. `https` is `https://example.com/`. `http` is port 80 to the same site. Claude Code was not installed in that workstation run. The cluster VM below got the installer further.

## Why this cannot host the workbench

1. **Local supervisor patches were required before Node would stay up, and one more before Claude's loader would.** None of them are upstream.
   - systemd 257 asserts that physical memory is non-zero. Ginux's virtual `sysinfo` was all zeros, so the first `rocky` boot died in that assertion (`exit 255`, signal 11). `/proc/meminfo` already showed the recipe size. The patch reports `totalram`, `freeram`, and `mem_unit` from `memory_mib`.
   - On kernel 7.2, `pidfd_open` of a non-leader thread returns `ENOENT`, not `EINVAL`. Ginux treated that as a fatal lifetime-pin failure. Curl's threaded DNS resolver killed `claude` (`native child lifetime pin failed`). The patch accepts `ENOENT` for `PTRACE_EVENT_CLONE` and leaves that thread on the existing lifetime lane.
   - V8's `OS::SetPermissions` maps a JIT region writable and executable in one call, and it aborts unless a failed `mprotect` sets `errno` to `ENOMEM`. The balanced argument check returns `EPERM` for that mapping, which killed Node (`unexpected native trace stop`). The patch allows syscall 9 (`mmap`) and syscall 10 (`mprotect`) for every systemd-mode guest, before that check. The balanced function itself is unchanged and still rejects `PROT_WRITE|PROT_EXEC`. `rocky` and `claude` both run in systemd mode, so the check no longer applies to them.
   - The supervisor tracks console descriptors in a fixed bitmap. At 512 entries, a dup of the console onto a higher fd kills the whole guest (`native console descriptor table full`) instead of returning an error to the process. Claude's loader did that on the trial VM. The patch raises the table to 4096. It is still fixed.
2. **A normal install does not produce a runnable tree.** `chmod` during `tar` failed, the first contract stopped `dnf` from writing `/usr`, and the dynamic linker had to stand in for `exec`. The workbench contract on the VM opens `/etc` and `/usr` except `/boot`, and `dnf` installed OpenSSH there. `apt` is still absent. Claude Code's installer, npm, git, and Python remain the same class of problem when the deny list covers their paths.
3. **The filesystem contract does not mean what the recipe table suggests.** On this build the `write` and `create` lists grant writes as a class. The enforced path rule is the deny list: `/boot`, `/etc`, and `/usr` after boot. `/root` is writable. Pre-boot hooks run with the write denies skipped, which is how the recipe still seeds `/etc`. Guest root's overlay writes show up on the host as uid 65534.
4. **There is no workbench console.** The lab console was a root-owned FIFO, usable after `authorize-attach`. That is enough to type a command. It is not SSH, not a LAN address, and not a terminal Claude Code's TUI was shown to survive. Snapshots and Proxmox backups have no equivalent here.
5. **The boundary is the supervisor.** Ginux's own security note says the native backend is not a VM or microVM. The host kernel still loads the ELF, handles page faults, and schedules the guest. The supervisor keeps ptrace and an open descriptor for the instance root; a defect in either one crosses the boundary. Allowing every `mmap` and `mprotect` so V8 can run spends the memory policy that was supposed to make this profile stricter than an ordinary container.

Network policy did what the recipe asked. Outbound TCP 443 and UDP 53 are allowed. Port 80 was denied from both curl and Node. Allowed connects are not logged. The guest did not see the host README, and a file written to `/tmp` inside `rocky` existed only under `/var/lib/ginux/instances/rocky/root/tmp`, as `nobody:nobody`.

## Recommendation

Stay on the Proxmox LXC for Claude Code. Ginux, as of `49b4230` plus the local patches, can boot a cut-down Rocky, run Node, and get `claude install` to return 0 once inside a Debian VM. The workbench contract can install packages with `dnf`, serve code-server, and finish an OpenSSH pubkey login. It still does not provide apt, snapshots, or an in-guest Docker engine. A second install hung on denied `/usr` writes under the first contract. The patch required for V8 removes the W^X argument check from every systemd guest, and the console fd table is still a fixed bitmap.

Look at Ginux again only if upstream ships all of the following, and only for a workload that is a single binary with an explicit network contract:

- `sysinfo` reports the configured memory, so systemd 257 boots without a local patch.
- Thread `pidfd_open` returning `ENOENT` does not kill the instance.
- JIT mappings have a scoped exception. "Allow every `mmap` and `mprotect` in systemd mode" is not that exception.
- A prebuilt tree can be installed without a guest `chmod` and without writes under `/usr`.
- The console is a real pty.

That would still be a different product from this LXC. Upstream `55de288` meets the first two. See [Upstream check](#upstream-check-2026-12-03).

## Cluster VM trial

[`PROXMOX.md`](PROXMOX.md) is the reproduction. Ginux ran inside Debian 13 VM 117, `ginux-trial`, on 2026-11-13. It was not installed on pmve1, pmve2, or pmve3. The VM is not in HA, `onboot` is off, and the description says it is safe to destroy. The guest disk and the cloud-init drive are on `CephStorage`. The image file is on `QNAP-NFS`. DHCP gave `192.168.1.146` for this boot. That lease can change. The generic Debian image has no qemu-guest-agent, so `qm guest cmd` does not answer. SSH as `ianm` did, after cloud-init.

The VM kernel is `6.12.116+deb13-amd64`. Inside the guest, `uname` is still `6.12.0-ginux-abi1`. Debian's `/bin/sh` is dash. The instance helper opens file descriptor 10, and dash exits with `exec: 10: not found` before the guest boots. `trial-host.sh` rewrites the installed helper to `#!/bin/bash`. After that, `claude` reached a login prompt (`root` / `ginux`).

### Ports

Ginux has no network namespace. A bind inside the guest is a bind on the VM. `127.0.0.1` is the VM's localhost. `0.0.0.0` is the VM's LAN address.

On `49b4230`, an empty inbound allow list allows every port, and `default = "deny"` does not turn that into deny-all. Upstream has since changed this: an empty list denies everything. The explicit wildcards below work on both. The recipe sets `inbound = ["tcp:*", "udp:*"]` so a reader can see that a process may bind a port when it wants to. Both the empty list and the wildcards allowed a high-port bind. Those first probes used outbound TCP 443 and UDP 53. The workbench contract later opened outbound to `tcp:*` and `udp:*`. See [Dev parity](#dev-parity).

Checked from the workstation, with the wildcard contract:

| Bind inside the guest | From the workstation |
|---|---|
| `0.0.0.0:8877` | `http://192.168.1.146:8877/` returned HTTP 200, a directory listing |
| `127.0.0.1:8878` | The LAN address refused the connection. `ssh -L` to the VM's localhost returned HTTP 200 |

Port 80 failed with `EACCES`. The guest process is host uid 65534 and has no `CAP_NET_BIND_SERVICE`, so ports below 1024 stay closed no matter what the contract says. With the first outbound list, `https://example.com/` returned 200 and plain HTTP was denied. The audit also shows some TCP 443 denies for sockets the supervisor is not tracking as TCP. The request that was tracked still completed. After the workbench contract, both HTTP and HTTPS returned 200.

A user reaches a page in one of two ways. If the process listens on all interfaces, they open the VM's LAN address and that port. The VM nic was created with `firewall=0`. If the process listens on localhost, they SSH to the Debian VM and forward the port. The guest has no address of its own. SSH is under [Dev parity](#dev-parity). OpenSSH listens on port 2222. Dropbear on 2201 is the recovery listener.

### Node and Claude Code

Node v26.13.1 printed `node v26.13.1` after `LD_LIBRARY_PATH=/opt/lib`. The tarball created `node` mode `0755` already. `chmod` of other paths was denied, 1085 times, and the script keeps that noise out of the console. `libatomic.so.1` still comes from the Rocky RPM, because `/usr` is not writable.

Claude Code 2.1.323's linux-x64 binary is a 346 MiB dynamic ELF (`/lib64/ld-linux-x86-64.so.2`). One `read()` of the whole file returns `EPERM`. Hashing it in 1 MiB chunks matched the published checksum. `chmod +x` on that download was denied. The dynamic linker ran it.

The first `claude install` returned 0. `~/.local/bin/claude --version` printed `2.1.323 (Claude Code)`, and the guest stayed up. The launcher is a symlink to a mode `0755` copy under `~/.local/share/claude/versions/`.

That launch killed the guest until the console fd table was raised. With the 512-entry table, the message was `native console descriptor table full` and the instance stopped. The runtime that completed the install uses 4096.

A second `claude install`, started by the full bootstrap script, printed the success screen and then sat for more than five minutes on denied writes to `/usr/lib/sysimage/rpm`. Stopping that process let the script continue. It recorded `CLAUDE_INSTALL_FAILED` for that invocation, printed `2.1.323 (Claude Code)` again, wrote `/root/.claude/settings.json` and `/project/CLAUDE.md`, and printed `BOOTSTRAP_DONE`.

### Browser IDE

`agentic.sh` serves code-server at `https://<container-ip>:8443`. The same port works from this VM. code-server 4.145.2 was unpacked from the standalone tarball into `/opt` because the official installer writes `/usr`, and the first contract denied that write. The process is started by `sh /root/code-server.sh`. It is not a systemd service, and it does not survive an instance restart by itself.

From the workstation, `https://192.168.1.146:8443/login` returned the code-server login page (HTTP 200 after the redirect). Password auth is on. The certificate is self-signed. The browser warning is the same one-time click-through as the LXC. The Anthropic Claude Code extension installed at v2.1.323. The IDE opens `/project`.

Two supervisor facts showed up while starting it:

- Eight pipe slots per task killed the guest (`native pipe descriptor table full`) as soon as Node opened its pipes. The patch raises that table to 256. It is still a fixed table.
- `cert: true` runs `openssl`. The Rocky image has no `openssl` binary. The VM writes the cert and key into the overlay, owned by uid 65534.

A curl inside the guest to port 8443 is an outbound connect to the VM's own address. Under the first outbound list that probe was denied. The workbench contract allows it. The listening socket is a bind, which the inbound wildcard allows. Check the page from the LAN. That is how a user opens it.

Node logs `pthread_getschedparam failed: 1` and continues. That did not stop the HTTPS server.

Signing in is a separate step. code-server hashes the password with argon2, and the bundled default asks for 4 threads. That filled the 128-slot virtual task table and killed the guest (`native virtual child failed`). A one-lane hash completed and printed a normal argon2id string. The launch script changes the default from 4 to 1 so login does not spawn those threads. With that default, posting the password returned HTTP 302 and a session cookie, and `/?folder=/project` returned the workbench page.

This is still not the LXC. There is no apt inside the guest, no browser login to Anthropic was attempted, the console is a FIFO, code-server is not a service that comes back on boot, and the boundary is the supervisor. Keep `agentic.sh`.

### Dev parity

Same VM, later the same day. During the probes in this section the stored contract stayed locked, the filesystem deny list was only `/boot`, and outbound was `tcp:*` and `udp:*`. A later ledger Apply cleared that deny list. See [Left off](#left-off-2026-11-14). `ginux set` requires the instance stopped. Adding a syscall to the catalog changes the contract digest. A stale `digest` line has to be deleted before `ginux set` will accept the file. The digest line was left in place for the Apply below, because that Apply only changed keys the catalog already had.

What was proven:

- `dnf` installed `openssh-server` and `openssh-clients`. Writes under `/etc` and `/usr` succeed. A write under `/boot` is still denied. `systemd-sysusers`, `ldconfig`, and `systemd-update-done` finished. They had failed while `/etc` and `/usr` were denied.
- `useradd` and `groupadd` still fail looking for `/etc/passwd.lock` and `/etc/group.lock`. A plain `touch` of those files works, and appending a passwd or group line works. Shadow-utils was left alone.
- `apt-get` is not on this Rocky 10 image. `dnf repoquery apt` returned no package. There is no apt wrapper.
- With the workbench outbound list, both `http://example.com` and `https://example.com` returned HTTP 200.
- OpenSSH 9.9 is the guest SSH server. A pubkey login as `root` on port 2222 reaches a shell, and the same unit came back after `ginux start` without the console driver. The login shell is the shell field in `/etc/passwd`. `root` is `/bin/bash`. `zsh` 5.9 was installed with `dnf`, `chsh -s /bin/zsh` made the next login zsh, and `chsh -s /bin/bash` put it back. Both are in `/etc/shells`. Port 22 stays `EACCES`. The runtime diff is [`patches/49b4230-openssh.patch`](patches/49b4230-openssh.patch), applied after the sigaltstack patch. `chroot` returns 0 and does not change the process root. `getgroups` returns the virtual group list. Rocky's sshd fatals if the audit netlink send returns `EPERM` while the monitor's virtual uid is 0, so that socket is refused with `EPROTONOSUPPORT` ("no audit support"). No kernel audit record is written. A stat of a host-uid-65534 file is shown as the caller's virtual uid. `chmod` through `fchmodat` still returns "Function not implemented". Interactive SSH needs a real devpts mounted on the VM by [`scripts/guest-devpts.sh`](scripts/guest-devpts.sh). Without `/dev/ptmx` the client prints `PTY allocation request failed`. With that mount, an interactive bash has job control. The login no longer prints `cannot set terminal process group`, `$-` includes `m`, `jobs` lists a background sleep, and Ctrl-C interrupts a foreground sleep. [`patches/49b4230-jobcontrol.patch`](patches/49b4230-jobcontrol.patch) runs kernel `setsid`, leaves `/dev/tty` on that pty, and translates process-group ioctls. The guest still sees virtual pids. Apply it after the OpenSSH patch.
- Dropbear 2026.94, built static with `DROPBEAR_REEXEC` off, listens on `0.0.0.0:2201` after `sh /root/start-dropbear.sh`. It is the recovery listener, not a boot service. `id` prints root. The kernel process stays uid 65534, because `setuid` is emulated. The source changes are [`patches/dropbear-2026.94-ginux.patch`](patches/dropbear-2026.94-ginux.patch): accept uid 65534 on the key path, and skip `initgroups` (static glibc NSS raised SIGFPE). The build script is [`scripts/build-guest-dropbear.sh`](scripts/build-guest-dropbear.sh).
- code-server was started again with `sh /root/code-server.sh` after the last instance start. From the workstation, `https://192.168.1.146:8443/healthz` returned HTTP 200. DHCP can change that address.
- `unshare -m` returns "Function not implemented". `chroot /usr/share/empty.sshd /bin/sh` returns 0 and still sees `/bin/sh`. `mount -t overlay` returns permission denied. Opening `namespace_create` does not change that. `unshare` is still refused before the contract is read. The chroot acknowledgement is not a jail.
- Docker is Debian's `dockerd` on VM 117 only, bind-mounted onto the overlay at `/run/docker.sock`, mode 666. From inside the guest, the API pulled and ran hello-world, the wait status was 0, the logs contained "Hello from Docker!", and the container was removed. That API is open to every user on this VM, and the container runs outside the Ginux supervisor. Do not install Docker on the Proxmox hosts. Do not run `/opt/docker/docker`. The static client prints a version, then a syscall denial kills the whole guest (`native syscall denial failed`). Allowing `sigaltstack` (syscall 131) stopped the earlier SIGSEGV at address `0xf1`. It did not make the client safe. The runtime diff is [`patches/49b4230-sigaltstack.patch`](patches/49b4230-sigaltstack.patch). Apply it after the systemd-node patch.
- The ledger is [`contracts/features.html`](contracts/features.html), served by [`contracts/ledger.py`](contracts/ledger.py) at `http://192.168.1.117:8765/contracts/features.html`. It reads the running contract on VM 117 and groups what this boot's audit log denied and approved. Allowed connects are not in that log. Ordinary syscalls are not in it either. The audit-socket refusals are expected: OpenSSH asks for a kernel audit socket and the supervisor answers "protocol not supported" so sshd continues. Apply stops the guest, writes the filesystem deny list and the outbound list, or unlocks for the exact Maintenance preset, then starts the guest and code-server. `ginux set` still requires the instance stopped, so Apply is one restart. An admin used that path to open `/boot`. The control is a button that names the next change (`Shut /boot` while the path is open, `Open /boot` while it is shut), not a checkbox labeled with the current state. A user sees the same boundaries and the decision log, and does not get the buttons.

Keep `agentic.sh`. The LXC still has apt, `pct enter`, snapshots, and a Docker engine that `docker compose up` can use. This guest has dnf, an OpenSSH pubkey login, and a socket that leaves the supervisor.

## Left off, 2026-11-14

On 2026-12-03 Proxmox reported VM 117 stopped, on pmve1. The rest of this section is the state on 2026-11-14.

VM 117 (`ginux-trial`, Debian 13, DHCP `192.168.1.146`) was left running. It is not in HA and `onboot` is off. The Ginux `claude` guest was left running inside it: contract locked, filesystem deny list empty, inbound and outbound `tcp:*` and `udp:*`. The recipe file still denies `/boot`. Do not copy [`contracts/claude-node.toml`](contracts/claude-node.toml) over the guest and expect that empty list to remain. A write under `/boot` was not repeated after the list was cleared.

OpenSSH on port 2222 answered. `https://192.168.1.146:8443/healthz` returned 200 after `sh /root/code-server.sh`. The ledger on the workstation returned 200. Dropbear was not started.

Coming back is three steps, and that is the clunk. `ginux start claude` on the VM brings sshd back, because sshd is a guest unit. code-server is not a unit, so it stays down. The ledger is `python3 contracts/ledger.py` on the workstation (`192.168.1.117`), so it stays down too. The VM login is `ssh ianm@192.168.1.146` (port 22). `192.168.1.117` is the workstation. The guest login, after the start, is `ssh -p 2222 -i ~/.ssh/id_ed25519 root@192.168.1.146`.

The next pass should make that resume one action and keep the features page as the place a person looks. It should not try to become `agentic.sh`.

- Show guest, SSH, and code-server as up or down on the same page, for a user and for an admin.
- Give the admin one "bring the guest back" action that starts a stopped guest and then code-server, without changing the contract. Apply already restarts code-server when the contract changes. A plain `ginux start` from the VM does not.
- Keep the boundary buttons. `Shut /boot` and `Open /boot` (and the same for `/etc`, `/usr`, and outbound) stay pending until an explicit Apply, and the page keeps saying that Apply drops SSH until the start returns.
- Put the two commands a user needs on that page: the guest SSH command, and the IDE URL. The LXC gives a dev those endpoints without a second document.
- Leave apt, snapshots, `pct enter`, and an in-guest Docker engine as LXC advantages. Do not chase `getxattr`, `fchmodat`, or the official docker client. Do not install Ginux on pmve1, pmve2, or pmve3. Do not copy the VM 117 runtime onto the workstation `rocky` or `claude` instances. Do not commit `/home/ianm/Development/ginux`. The code-server password and the hook shadow hash stay out of git, the page, and the API.

## Upstream check, 2026-12-03

Ginux `main` is now `55de288`, 469 commits after `49b4230`. The verdict does not change: keep `agentic.sh`. The local clone was fast-forwarded. The local edits are in its stash, and the four `49b4230-*.patch` files, applied in order, reproduce them byte for byte.

None of the four patches applies to `55de288`. `trial-host.sh` and the build command in `PROXMOX.md` do not work there either. They remain correct for `49b4230`.

What was run on `55de288`: the runtime built, `instance-validate` accepted `contracts/claude-node.toml`, and the `ginux-core`, `ginux-contract`, `ginux-instance`, and `ginux-process` unit tests passed. No guest was booted. Everything else in this section comes from reading the source. The guests booted later are covered in "Upstream A/B, 2026-12-03" below, which updates the console table and writable-and-executable rows.

| Condition | `55de288` |
|---|---|
| `sysinfo` reports the configured memory | Met. `freeram` stays zero. Our patch set it too. |
| Thread `pidfd_open` returning `ENOENT` is not fatal | Met |
| Scoped JIT exception | Not met. Writable-and-executable `mmap` and `mprotect` are still refused. |
| Install without guest `chmod` or `/usr` writes | No fix found. The operation inventory still lists `fchmodat` as `errno 38`. |
| Real pty console | Not met |

### The local changes

| Change | Against `55de288` |
|---|---|
| `sysinfo`, `pidfd_open`, `getpgid`/`getsid` docs | Drop. Upstream has them. |
| Pipe table of 256 | Drop. Upstream tracks pipes in a 512-descriptor bitmap. |
| `fstatat`/`statx` owner rewrite | Drop. Upstream rewrites the whole stat family. |
| Writable-and-executable `mmap`/`mprotect` | Still needed for V8 |
| `sigaltstack` | Still needed |
| `setitimer`, `getgroups`, `chroot`, `listxattr`, `llistxattr` | Still needed for OpenSSH |
| Audit netlink refusal | Still needed |
| Non-x86-64 syscall entry returns an error instead of killing the guest | Still needed |
| Kernel `setsid`, `/dev/tty`, and process-group translation | Still needed for job control |
| Console table of 4096 | Still needed. The same constant now sizes the console, pipe, close-on-exec, and cgroup bitmaps as well as scratch bitmaps. Check memory and stack use before raising it. |

The task table is still 128, so the one-lane argon2 default stays.

The stat change is likely to break sshd. Upstream reports every owner other than the guest's own host uid as 65534, including root. Our rewrite left uid 0 alone, and sshd requires `/usr/share/empty.sshd` to be owned by root. Chown that directory to host uid 65534 in the overlay first. The guest should then see it as its own. This was not tested.

### The trial tooling

- Build with the flags `make build` passes: `RUSTFLAGS='-C linker=rust-lld -C link-arg=-nostdlib -C link-arg=-static -C link-arg=-no-pie -C relocation-model=static'`. The plain `cargo build` command fails with a duplicate `_start`.
- `scripts/ginux-host-controller.sh` and `config/instance-rocky-systemd.toml` are gone. `ginux` is a compiled CLI (`crates/ginux-cli`), and the recipe is `config/examples/rocky10-systemd.toml`. The CLI builds for `x86_64-unknown-linux-musl`, and that Rust target is not installed on the workstation.
- The helper takes `--protocol 1`. The supported install is a Rocky 10 RPM under `/usr/bin` and `/usr/libexec/ginux`.
- `ledger.py` calls `/usr/local/bin/ginux`. Check that path and the output it parses.
- The helper is still `#!/bin/sh` and still opens descriptor 10, so the bash rewrite for Debian stays.
- Recheck a stored `digest` line before the first start.

### If this is picked up again

Port the "still needed" rows as one series against a pinned commit. `sigaltstack` and `getgroups` are small enough to offer upstream. Do not offer the `chroot` acknowledgement or the blanket `mmap`/`mprotect` allowance. Both weaken the boundary.

## Upstream A/B, 2026-12-03

Guests were booted on the workstation (kernel 7.2) in a user namespace with `ab/run-ab.sh`: Rocky rootfs, bash as init, no systemd, no sshd, no sudo. Node 26.13.1 and Claude 2.1.336 were copied from the host. Every test is `--version`-sized. Nothing logged in or opened a TUI. VM 117 was not touched. It was found stopped.

Builds: `old-stock` is `49b4230`. `old-patched` is `49b4230` with the four patches. `new-stock` is `55de288`. On `55de288`, `fd` raises `NATIVE_PROC_FD_LIMIT` from 512 to 4096, `wx` allows `mmap` and `mprotect` in `native_arguments_allowed`, and `wx-fd` has both. `ab/build-variants.sh` makes them.

| Probe | old-stock | old-patched | new-stock | new + change |
|---|---|---|---|---|
| Node with JIT | guest dies (`native child lifetime pin failed`) | 20/20 | guest dies (`unexpected native trace stop`) | `wx`: 20/20 |
| `node --jitless` | | runs | runs | |
| Node spawning 30 children, crypto threadpool | | runs | guest dies | `wx`: runs |
| `claude --version` | | 23/25 | guest dies (`native console descriptor table full`) | `fd`: 25/25. `wx-fd`: 6/25 |
| Docker client `--version` | | runs | segfaults, rc 139, guest survives | |
| `int 0x80` | | error returned | guest dies | |
| file `chmod`, `useradd`, `cp -a`, `free` | fail | fail | fail | fail |

Claude failures, every one after the version had printed:

- `old-patched`: 2 `native clone interrupted during private setup`
- `wx-fd`: 9 `native register read failed`, 6 `native requires the x86-64 syscall ABI`, 3 `native child clone cleanup failed`, 1 `native clone interrupted during private setup`

This looks like a race at exit between the supervisor and a multithreaded guest that JIT threads make more likely. The cause is not proven. A title search of upstream issues found no match. #316 and #184 are related and closed.

Ownership was run, not inferred: on `55de288` a file owned by host uid 65534 shows as guest uid 0, and a root-owned file shows as 65534. Chowning `empty.sshd` to host 65534 should therefore satisfy sshd. sshd itself was not run.

### What this changes

- Claude needs only the console table raised. It does not need the writable-and-executable allowance, and is more stable without it. Our old build's successes were partly luck: it failed 2 of 25.
- Node with JIT still needs the allowance. Use `--jitless` where that is acceptable. code-server is untested.
- The order for a port against `55de288`: console table first, preferably as `EMFILE` to the guest instead of a guest-fatal error, then `sigaltstack` and the `int 0x80` error, then the OpenSSH set. Leave the allowance out unless Node with JIT is required.
- The verdict stands: keep `agentic.sh`. chmod, useradd, the pty console, and a Docker engine are still missing.

## Install tests, 2026-12-03

These tests used the same harness, with `p-chmod`, `p-npm`, and `p-installer`, a fresh guest tree for each run, and the network live. Node v26.14.0 came from the official tarball, checked against `SHASUMS256.txt`. The installer was a reviewed copy of `https://claude.ai/install.sh`. Claude 2.1.336 was installed both ways.

### Permissions

| Route | `old-patched` and `new-stock` alike |
|---|---|
| `chmod` command (`fchmodat`) | `ENOSYS` |
| `fchmodat` with a directory descriptor | `ENOSYS` |
| Path-form `chmod(2)` (Python `os.chmod`, Node `fs.chmod`) | works |
| `fchmod` | `EPERM` |
| `install -m` | fails |
| `cp` of an executable | works and runs |
| `tar` extract | exit 2 with one "Cannot change mode" per entry, but files are created with their modes |

Rocky ships `/usr/bin`, `/usr/lib64`, and others as 555. Guest root is an unprivileged host uid without a DAC override, so it cannot write there. Path-form `chmod` can add the owner write bit (14 directories). `dnf install` still fails with "Error unpacking rpm package", even after that. Downloading the package with `dnf install --downloadonly` and unpacking it with `rpm2archive | tar` works. The image has no `xz` or `cpio`.

### Results

| Route | `old-patched` | `new-fd` | `new-wx-fd` |
|---|---|---|---|
| Node tarball, `node`, `npm` | works | works (`--jitless`) | works |
| `npm install -g` with postinstall | SIGSEGV in postinstall | same | same |
| `npm install -g --ignore-scripts`, binary linked by hand | `claude --version` runs, then once `native clone interrupted` at exit | runs | runs |
| Official installer as shipped | | fails at `chmod +x` (`ENOSYS`) | |
| Official installer with a Python `chmod` shim | runs | runs, 5/5 | installs, then `native register read failed` at exit |

`new-stock` dies with "native console descriptor table full" during the installer.

The postinstall crash is `process.report.getReport()`, which `install.cjs` calls to detect musl. It segfaults Node on every build. On `55de288`, `os.networkInterfaces()` also fails, with errno 97 (`EAFNOSUPPORT`). The old build returned interfaces. On the new builds `npm prefix -g` is `/`, not `/usr/local`, so global packages go under `/usr`. `process.execPath` reads as the bare `node` on every build.

### What this changes

On `55de288` with only the console table raised, the supported install works: `curl https://claude.ai/install.sh | bash` succeeds if `chmod` is a shim around path-form `chmod(2)`. It needs no W+X allowance, no Node, and no writes under `/usr`. The npm route needs four workarounds and is not worth carrying.

The revisit condition "install without guest `chmod` or `/usr` writes" is half met. The installer works as long as `chmod` is shimmed. Packages still cannot be installed with `dnf`.

Keep the shim rather than patching `fchmodat`: the earlier decision not to chase `fchmodat` stands, and the shim makes it unnecessary. The `getReport` segfault and the `networkInterfaces` errno are worth one upstream issue each, after a search of the tracker, if the npm route is ever needed.

## Login and TUI, 2026-12-04

The guest got a host pty as its console. Claude 2.1.336 ran from the host copy. You logged in through your own terminal, and `ab/tui-drive.py` drove the later runs. Builds were `new-fd` and `new-fd-send`, which is `new-fd` plus `patches/55de288-send-clamp.patch`.

| Step | `new-fd` | `new-fd-send` |
|---|---|---|
| TUI renders at the pty size, keys work (theme picker, arrows, Enter) | yes | yes |
| OAuth login (URL shown, code pasted, token exchanged) | yes | yes |
| Authenticated request (`claude -p`, TUI prompt) | `ECONNRESET`: 693 to 1386 sends failed with `E2BIG` | works |
| Bash tool | not reached | fails: `ECHILD` from `waitpid` on the shell snapshot, then `EPERM` on `mkdir /tmp/claude-0/-tmp` (fixed below) |

`claude --version`, rerun 10 times per build on the fixed harness: `new-stock` 0/10, `new-fd` 10/10, `new-wx-fd` 2/10, `new-fd-send` 10/10. The installer with the `chmod` shim still works on `new-fd-send`.

### The send limit

Upstream copies every outgoing send into a 16 KiB snapshot before replaying it (`native_network.rs`, `SNAPSHOT_SIZE`). A larger send gets `E2BIG`. A full TLS record is 16 KiB of payload plus about 29 bytes, so any large HTTPS request fails. The login exchange is small and fits. The patch turns an oversized send with no destination address into a short write, which TCP callers handle. It cannot tell a connected UDP socket from TCP, because Ginux does not record the socket type, so a connected datagram over 16 KiB would be truncated. Fix that before offering it upstream. Raising `SNAPSHOT_SIZE` instead costs stack: there are 128 buffers on the supervisor's stack.

### Harness faults found and fixed

- `timeout` puts the runtime in a background process group. When Claude set raw mode, SIGTTOU stopped the supervisor. With a pty, `inner.sh` now uses `timeout --foreground`.
- `unshare --pid` without `--mount-proc` made every `/proc/self/fd/N` link read as `/dev/console`. That caused the `ESPIPE` on `settings.json` and the `/dev/console` working directory you saw. With `--mount-proc`, the links resolve and both errors are gone. `run-ab.sh` now mounts `/proc`.

### Bash tool, fixed

A host `strace -f` of one Bash tool call, then a C probe (`ab/spawnwait.c`, `p-spawnwait`) and a debug build of the supervisor, found three Ginux faults. `patches/55de288-bun-spawn-procfd.patch` (applies after the other two) fixes all three:

1. `pidfd_open(pid, PIDFD_NONBLOCK)` returned `EPERM`. `native_arguments_allowed` admitted `pidfd_open` only with flags 0. Bun spawns every child with `vfork`, then always opens its pidfd with `PIDFD_NONBLOCK`. The patch also allows `O_NONBLOCK`.
2. `wait4(pid)` from a thread other than the one that forked the child returned `ECHILD`. The native `wait4` path matched the child's parent against the caller's own thread id, not its thread group. Linux lets any thread in the group wait. Bun reaps children on a different thread from the one that forks, which caused the shell snapshot's `ECHILD`.
3. `mkdir("/proc/self/fd/19/<uuid>")` returned `EPERM`. When it runs as root, Claude creates its per-session temp folder through a held directory fd, and Linux follows the fd link. Ginux treated the path as a write into its read-only virtual `/proc`. The patch rewrites `/proc/self/fd/N/<rest>` to the descriptor's instance path plus `<rest>` for single-path calls (`open`, `openat`, `mkdir`, `mkdirat`, `stat` family, `statx`, `unlink`, `unlinkat`, `rmdir`, `access`, `chmod`, `mknod`), during the path-snapshot replay. That runs before the virtual `/proc` check. On the host, as uid 1000, Claude uses plain paths, so a host trace does not show this. No Ginux denial was logged because the refusal comes from the virtual-kernel path.

On `new-fix` (all three patches): the Bash tool runs (`bash-tool-ok`, `/tmp`), `claude -p` replies, `claude --version` works 10/10, and `p-spawnwait` matches the host line for line. That was the draft. A devteam run (`8e56`, approved in round 2) made it upstream-ready, and the patch file now holds that version, one commit on `55de288`. The rules are pure helpers with unit tests (`ginux_core::pidfd_open_flags_allowed`, `ProcessTable::is_child_of_group`, `ginux_fs_policy::parse_proc_self_fd_child` and `join_proc_fd_child_path`). The tracee's path is read in aligned words, so no read passes the page holding the NUL. Errors match Linux: `ENOENT` for a closed descriptor, `ENOTDIR` for a non-directory, `ENAMETOOLONG` for an overlong joined path. Verified by hand afterwards: `make check test-unit test-release-overflow test-process-native` passes (297 unit tests), `ab/gate-spawnwait.sh` matches the host on 47 lines, and with the other two patches on top `claude --version` runs 10/10. The draft returned `EPERM` for a closed descriptor and could read past a short string. `55de288-bun-spawn-procfd.PR.md` is the pull request text. The Bash tool was not rerun on the final version, because the guest login was deleted.

`ab/gate-spawnwait.sh` is the guest gate: run it from a Ginux checkout after `make build`. It compiles `spawnwait.c`, runs it on the host and in a guest on the checkout's supervisor, and requires the same output. `GATE_CLAUDE=1` also boots `claude --version`, which needs the console fd patch.

`BUN_FEATURE_FLAG_FORCE_WAITER_THREAD=1` did not help: the `ECHILD` stayed. `p-bashtool` still sources `/opt/extra/bun-env` if present, for experiments like that.

### Still open

- `/proc/self/cwd` returns `EINVAL`. Ginux's virtual `/proc` has no `cwd` entry.
- `readlink("/proc/self/exe")` returns `EINVAL`. Claude did not need it in these runs.
- The full TUI session with Bash tool use has not been driven end to end on `new-fix`.

With the three patches, the guest can chat and run Bash tool commands. That closes the gap this section opened, but not the earlier revisit conditions (real pty, `useradd`, JIT without W+X, `dnf`, Docker). The verdict stands.
