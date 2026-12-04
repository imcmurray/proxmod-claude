# Try the tested Ginux guest on the Proxmox cluster

This reproduces the workstation result, then attempts the Claude Code installer that `agentic.sh` runs. It does not replace the LXC. The verdict in [`FINDINGS.md`](FINDINGS.md) still stands. The point of this trial is to see how far that installer gets on a kernel other than the workstation's.

## Do not install Ginux on pmve1, pmve2, or pmve3

Those nodes run Ceph and HA fencing. Ginux is a root process that ptraces its guest. Run it inside a normal VM. The VM's own kernel is what matters. The PVE host kernel is not involved once the VM has booted.

Use a new VM, not an existing guest:

- Debian 13, x86_64, systemd
- 2 cores, 4 GiB RAM, 20 GiB disk on `CephStorage`
- `vmbr0`, DHCP is enough
- tag `homelab`
- not HA, `onboot` off

On a cluster node, as root. The image belongs on `QNAP-NFS`, which this cluster already uses for ISOs. The guest disk and the cloud-init drive belong on `CephStorage`, the same place VM 100 keeps its cloud-init drive. `local:cloudinit` is the wrong storage here.

```bash
VMID=$(pvesh get /cluster/nextid)
curl -fL -o /mnt/pve/QNAP-NFS/template/iso/debian-13-generic-amd64.qcow2 \
  https://cloud.debian.org/images/cloud/trixie/latest/debian-13-generic-amd64.qcow2
qm create "$VMID" --name ginux-trial --memory 4096 --cores 2 --cpu host \
  --net0 virtio,bridge=vmbr0,firewall=0 --scsihw virtio-scsi-single --ostype l26 \
  --agent enabled=1 --tags homelab --onboot 0 --serial0 socket --vga serial0 \
  --description "Experimental Ginux trial. Not production. Safe to destroy."
qm importdisk "$VMID" /mnt/pve/QNAP-NFS/template/iso/debian-13-generic-amd64.qcow2 CephStorage
qm set "$VMID" --scsi0 "CephStorage:vm-${VMID}-disk-0,discard=on,ssd=1" \
  --boot order=scsi0 --ide2 CephStorage:cloudinit --ciuser ianm \
  --ipconfig0 ip=dhcp --nameserver 192.168.1.1 --sshkeys /root/ginux-trial.pub
qm resize "$VMID" scsi0 20G
qm start "$VMID"
```

Put the SSH public key you will use at `/root/ginux-trial.pub` on the node before `qm set`. `qm importdisk` prints the volume id. If it is not `vm-${VMID}-disk-0`, use the printed id in `--scsi0`.

The generic Debian image does not contain `qemu-guest-agent`, so `qm guest cmd` never answers. Cloud-init on this image uses netplan and systemd-networkd, not `/etc/network/interfaces`. DHCP comes up a few seconds after boot. The 2026-11-13 run was VM 117 and got `192.168.1.146`. That address is a dynamic lease. SSH as `ianm` with the key from `ginux-trial.pub`. The user is in the `sudo` group with `NOPASSWD`.

Do not map the Ceph volume and mount it while the VM is running. If you stop the VM and map the disk to read the journal, unmount it and `rbd unmap` before `qm start`.

## On the VM

```bash
sudo apt-get update
sudo apt-get install -y curl ca-certificates jq gzip tar git bash
cat /proc/sys/kernel/yama/ptrace_scope   # 0 or 1. Both work. 3 does not.
```

`trial-host.sh` installs the helper, then rewrites its shebang to bash when `/bin/sh` cannot open file descriptor 10. Debian's `/bin/sh` is dash, and dash fails that open with `exec: 10: not found`. The supervisor then exits before the guest boots. The 2026-11-13 VM hit that on the first start.

Clone both trees:

```bash
git clone --branch ginux-experiment https://github.com/imcmurray/proxmod-claude.git
git clone https://github.com/gmkurtzer/ginux.git
cd ginux
git checkout 49b4230
```

The runtime we tested is a static x86-64 binary. Copy it from the workstation and skip the Rust build:

```bash
scp ian@ian-hpprodesk600g3mt:/home/ianm/Development/ginux/target/x86_64-unknown-linux-gnu/release/ginux /tmp/ginux-runtime
```

To rebuild instead, apply the patch and build. The patch is the whole difference between upstream `49b4230` and the runtime that ran Node:

```bash
git apply /path/to/proxmod-claude/ginux/patches/49b4230-systemd-node.patch
# rustup: rustup default stable && rustup target add x86_64-unknown-linux-gnu
cargo build -p ginux-init --target x86_64-unknown-linux-gnu --release
```

The changes in that patch:

- `sysinfo` reports the recipe RAM, so systemd 257 boots
- `pidfd_open` returning `ENOENT` for a non-leader thread does not kill the guest (kernel 6.9+, including 6.12 and 7.x)
- systemd mode allows `mmap` and `mprotect`, including writable-and-executable mappings, so Node's V8 can start
- the console file-descriptor table is 4096 entries instead of 512, so Claude's loader can dup the console without killing the guest

Install and import:

```bash
cd ~/proxmod-claude
sudo GINUX_SRC="$HOME/ginux" GINUX_RUNTIME=/tmp/ginux-runtime \
  ginux/scripts/trial-host.sh install
sudo ginux/scripts/trial-host.sh import
sudo ginux start claude
sudo ginux attach claude
```

Log in as `root` / `ginux`. Detach with Ctrl-].

## Inside the guest

```bash
sh /root/bootstrap-closer.sh
```

That script does four things:

1. Unpacks Node.js v26.13.1 into `/opt`, the same tarball that already ran.
2. Pulls Rocky's `libatomic` RPM into `/opt/lib`, because the image does not ship it. That path still works when `/usr` is denied. The workbench contract can write `/usr`.
3. Downloads the Claude Code native binary from `downloads.claude.ai` and runs `claude install`, which is the installer `agentic.sh` pipes into bash. `chmod` is denied here, so the binary is executed through `/lib64/ld-linux-x86-64.so.2`.
4. Writes `/root/.claude/settings.json` with the same auto-approve list as `agentic.sh`, and a `/project` directory. Plugin installs are left out. Those need `npx`, which this guest has not run.

`BOOTSTRAP_DONE` means the script finished. `CLAUDE_INSTALL_FAILED` means Node is fine and the Claude installer is the thing to read in the console above that line. A new login picks up shell functions named `node` and `claude`.

If a binary exists but will not exec, the guest `chmod` was denied and the file is still mode `0644`. The VM host can set the mode from outside the contract, because the overlay is an ordinary directory:

```bash
sudo chmod -R a+rX \
  /var/lib/ginux/instances/claude/root/opt \
  /var/lib/ginux/instances/claude/root/root/.local \
  /var/lib/ginux/instances/claude/root/root/.claude
```

Then retry inside the guest. The dynamic linker path only works for a dynamically linked ELF. A static Claude binary needs this mode bit. Node on the workstation was dynamic, which is why the linker was enough there.

## What matches the LXC, and what does not

| LXC from `agentic.sh` | This trial |
|---|---|
| Ubuntu 24.04, apt | Rocky 10. `dnf` installs. `apt` is not in the image or the enabled repos. |
| `claude` on `/usr/local/bin` | Installer target is `/root/.local`. `/usr` is writable on the workbench contract. |
| Node 22 from apt | Node v26.13.1 from the tarball. Proven to print a version and to reach HTTPS. |
| Auto-approve `settings.json` | Same permission list, written by the bootstrap. |
| `/project` | Created by the bootstrap. |
| SSH, `pct enter` | OpenSSH on port 2222, pubkey only. The login shell is the shell field in `/etc/passwd`. Dropbear on 2201 is recovery and is not a boot service. Port 22 does not open. `ginux attach` is still the console. SSH to the Debian VM is the host login. |
| Browser IDE (`https://<ip>:8443`) | code-server 4.145.2 from the standalone tarball, bound to `0.0.0.0:8443` on the VM. See below. |
| Docker | No engine inside the guest. The trial VM's dockerd is bind-mounted at `/run/docker.sock`. hello-world ran through that API. The official client kills the guest. |
| Go, Rust, plugins | Not installed. |

## What the 2026-11-13 run did

VM 117, Debian 13, Ginux only inside the VM. The recipe's inbound list is `tcp:*` and `udp:*`. Ginux shares the VM's network namespace.

- `0.0.0.0:8877` inside the guest answered HTTP 200 at `http://192.168.1.146:8877/` from the workstation.
- `127.0.0.1:8878` did not answer on the LAN. `ssh -L` to the VM's localhost did. That is the path for a process bound to localhost.
- Port 80 was `EACCES`. The guest is host uid 65534 with no capabilities, so ports below 1024 do not open.
- Outbound HTTPS returned 200. Outbound port 80 was denied under that first list (`tcp:443` and `udp:53`).
- Node v26.13.1 printed its version once `LD_LIBRARY_PATH=/opt/lib` was set. `chmod` during `tar` was denied 1085 times. The `node` binary was already mode `0755`.
- Claude Code 2.1.323's linux-x64 binary is 346 MiB. A single `read()` of it returns `EPERM`. Hashing in 1 MiB chunks matched the manifest. `chmod +x` on the download was denied, and the dynamic linker ran it.
- The first `claude install` returned 0. `~/.local/bin/claude --version` printed `2.1.323 (Claude Code)`.
- Launching that binary killed the guest until the console fd table was raised from 512 to 4096 (`native console descriptor table full`).
- A second `claude install` printed the success screen and then sat for more than five minutes on denied writes under `/usr/lib/sysimage/rpm`. Stopping it let the bootstrap finish: `CLAUDE_INSTALL_FAILED` for that invocation, the version printed again, settings and `/project/CLAUDE.md` were written, `BOOTSTRAP_DONE`.
- code-server 4.145.2 is listening on `https://<vm-address>:8443/` with password auth and a self-signed cert. From the workstation, `/login` returned the code-server login page. The Anthropic Claude Code extension installed. It is not a systemd unit. It stops when the Ginux instance stops.

## Browser IDE

This is the same product `agentic.sh` serves, not Microsoft's Remote-SSH server. Open `https://<vm-lan-address>:8443`, accept the self-signed warning once, and use the password. The IDE's files are the Ginux guest's files. The folder it opens is `/project`.

The official installer writes under `/usr`, which the first contract denied, so the trial uses Coder's standalone tarball under `/opt/code-server-4.145.2-linux-amd64`. `sh /root/code-server.sh` writes the config, installs `anthropic.claude-code` when it can, and starts the process in the background. There is no `code-server@root` unit.

`cert: true` makes code-server shell out to `openssl`. The Rocky image does not include that binary. `trial-host.sh import` mints `/root/.config/code-server/code-server.crt` and `code-server.key` on the VM and chowns them to uid 65534, which is the guest's root. For a VM that was imported before that step:

```bash
sudo openssl req -x509 -newkey rsa:2048 \
  -keyout /var/lib/ginux/instances/claude/root/root/.config/code-server/code-server.key \
  -out /var/lib/ginux/instances/claude/root/root/.config/code-server/code-server.crt \
  -days 3650 -nodes -subj /CN=ginux-claude \
  -addext 'subjectAltName=DNS:ginux-claude,DNS:localhost'
sudo chown 65534:65534 /var/lib/ginux/instances/claude/root/root/.config/code-server/code-server.*
sudo chmod 600 /var/lib/ginux/instances/claude/root/root/.config/code-server/code-server.*
```

The password is the `password:` line in `/root/.config/code-server/config.yaml` inside the guest. On the VM that file is under the instance overlay. It is not in git.

A curl from inside the guest to port 8443 is an outbound connect to the VM's own address. The first recipe allowed outbound TCP 443 only, so that probe was denied. The workbench contract allows any outbound TCP or UDP port. The bind itself is allowed. Check the page from another machine on the LAN.

The first start killed the guest: `native pipe descriptor table full`. The supervisor kept eight pipe slots per task. Node opens more than four pipes. The patch raises that table to 256. It is still fixed. Node also logs `pthread_getschedparam failed: 1` and keeps running.

Login hashes the password with argon2. The bundled default is 4 lanes. Creating those threads filled the 128-slot virtual task table and killed the guest (`native virtual child failed`). A one-lane hash returned a normal `$argon2id$` string and did not spawn a thread. `code-server.sh` changes that default from 4 to 1 before the server starts. After that, posting the password returned HTTP 302 with a session cookie, and `/?folder=/project` returned the workbench page.

On this boot the page was `https://192.168.1.146:8443`. DHCP can change the address.

## Dev parity

Same VM, later the same day. During these probes the stored contract stayed locked, the filesystem deny list was only `/boot`, and outbound was `tcp:*` and `udp:*`. The ledger is [`contracts/features.html`](contracts/features.html), served by [`contracts/ledger.py`](contracts/ledger.py). It reads the running contract and groups the audit log into denied and approved. Apply stops the guest, writes the known switches, and starts it again. `ginux set` and `ginux unlock` both require the instance stopped. An admin later used Apply to clear the filesystem deny list. The recipe file still denies `/boot`. The control names the next change (`Shut /boot` or `Open /boot`), and a user can read the boundaries without that button. See [Left off](FINDINGS.md#left-off-2026-11-14).

- `dnf` installed `openssh-server` and `openssh-clients`. Writes under `/etc` and `/usr` succeed. `/boot` stays denied. `systemd-sysusers`, `ldconfig`, and `systemd-update-done` finished after that change. `useradd` and `groupadd` still fail on missing lock files. Appending a passwd or group line works.
- `apt-get` is not on Rocky 10, and `dnf repoquery apt` returned no package.
- `http://example.com` and `https://example.com` both returned HTTP 200.
- OpenSSH 9.9 is the guest SSH server. Pubkey login as `root` on port 2222 reaches a shell. The shell is the field in `/etc/passwd`. `root` is `/bin/bash`. `dnf install zsh` and `chsh -s /bin/zsh` were proven, then `root` was set back to bash. Both shells are in `/etc/shells`. The unit is `sshd.service` with `/etc/systemd/system/sshd.service.d/ginux.conf`, and it came back on `ginux start`. Port 22 stays `EACCES`. The runtime diff is [`patches/49b4230-openssh.patch`](patches/49b4230-openssh.patch), applied after the sigaltstack patch. `chroot` returns 0 and does not change the process root. `getgroups` uses the virtual group list. The audit netlink socket returns `EPROTONOSUPPORT`, which is the "no audit support" path in Rocky's sshd. A stat of a file whose host uid is 65534 is shown as the caller's virtual uid. An interactive session needs a real devpts: the guest has no `/dev/ptmx` until [`scripts/guest-devpts.sh`](scripts/guest-devpts.sh) mounts one on the VM. Without that mount the client prints `PTY allocation request failed`. With the mount, an interactive bash has job control: the login no longer prints `cannot set terminal process group`, `jobs` lists a background sleep, and Ctrl-C interrupts a foreground sleep. That needs the kernel session from [`patches/49b4230-jobcontrol.patch`](patches/49b4230-jobcontrol.patch), applied after the OpenSSH patch. `setsid` still returns the virtual session id.
- Dropbear 2026.94 listens on `0.0.0.0:2201` when `sh /root/start-dropbear.sh` has been run. It is not a boot service. Build it with [`scripts/build-guest-dropbear.sh`](scripts/build-guest-dropbear.sh) and [`patches/dropbear-2026.94-ginux.patch`](patches/dropbear-2026.94-ginux.patch). `id` over that login prints root. The kernel uid stays 65534.
- After the last start, `sh /root/code-server.sh` brought the IDE back. From the workstation, `https://192.168.1.146:8443/healthz` returned HTTP 200.
- `unshare -m` returns "Function not implemented" even over the working SSH session. `chroot /usr/share/empty.sshd /bin/sh` returns 0 and still sees `/bin/sh`. An overlay mount returns permission denied. Opening `namespace_create` does not enable a real mount namespace or a real chroot. `chmod` through `fchmodat` still returns "Function not implemented".
- Docker is the Debian VM's `dockerd` (`docker.io` 26.1.5), not an engine inside Ginux. The socket is bind-mounted at the overlay path `/run/docker.sock` and is mode 666, so the API is open to every user on this VM. From inside the guest, the API pulled and ran hello-world, the wait status was 0, the logs contained "Hello from Docker!", and the container was removed. The container runs outside the supervisor. Do not install Docker on pmve1, pmve2, or pmve3. Do not run `/opt/docker/docker`. The static client prints a version and then kills the guest (`native syscall denial failed`). Allowing syscall 131 (`sigaltstack`) stopped the earlier SIGSEGV at address `0xf1`. The diff is [`patches/49b4230-sigaltstack.patch`](patches/49b4230-sigaltstack.patch), applied after the systemd-node patch.

Keep `agentic.sh`. The LXC still has apt, `pct enter`, snapshots, and a Docker engine that `docker compose up` can use.

Logs on the VM if it dies: `/var/lib/ginux/instances/claude/console.log` and `audit.log`. `exit.status` appears only after the instance stops. As of 2026-11-14, VM 117 was left running and the Ginux `claude` guest was left running inside it. The contract was locked, the filesystem deny list was empty, and outbound was `tcp:*` and `udp:*`. OpenSSH on 2222 answered. code-server answered `https://192.168.1.146:8443/healthz` only after `sh /root/code-server.sh`. The ledger answered on the workstation at port 8765. Neither the VM nor the guest is in HA. The host key on port 2222 is OpenSSH's, not Dropbear's. The workstation address `192.168.1.117` is not the VM. The VM login is `ssh ianm@192.168.1.146`.
