# Ginux Experiment

This branch tested Ginux (userspace kernel) as an isolation boundary for Claude Code. It does not replace the Proxmox LXC.

## Goals
- Run Claude Code (or a minimal Node workload) inside a Ginux-managed Rocky Linux instance
- Confirm the instance cannot see or modify the host filesystem
- Compare practical isolation and usability against the existing Proxmox LXC approach

## Status

Closed as a replacement for the LXC. The writeup is [`FINDINGS.md`](FINDINGS.md). The recipe that was booted is [`contracts/claude-node.toml`](contracts/claude-node.toml). The cluster VM trial, including port reachability, the Claude installer, and the code-server page on `:8443`, is [`PROXMOX.md`](PROXMOX.md). Where the trial was left, and what the next pass should change, is [Left off](FINDINGS.md#left-off-2026-11-14).

## Notes

- Official `make doctor` / `make host-run` target macOS arm64 and QEMU TCG. On Linux the runtime is `cargo build -p ginux-init --target x86_64-unknown-linux-gnu --release`. That binary does not implement `create` or `start`; those commands are the host controller script.
- Isolation is contract-mediated (ptrace/seccomp), not VM-grade.
- Node v26.13.1 ran on the workstation. On VM 117, Claude Code 2.1.323 installed and `--version` printed. code-server 4.145.2 answers `https://<vm-address>:8443` with the same browser IDE the LXC uses. `dnf` installs packages. `apt` does not. SSH into the guest is OpenSSH on port 2222, pubkey only. The login shell is the shell field in `/etc/passwd`. Dropbear on port 2201 is the recovery listener and is not a boot service. Docker is the VM daemon through `/run/docker.sock`. The official client kills the guest. The contract ledger is [`contracts/features.html`](contracts/features.html), served by [`contracts/ledger.py`](contracts/ledger.py). It reads the running guest. An admin applies a known switch by stopping the guest, and a user can read the same boundaries and the denied-versus-approved log. The supervisor diffs are [`patches/49b4230-systemd-node.patch`](patches/49b4230-systemd-node.patch), [`patches/49b4230-sigaltstack.patch`](patches/49b4230-sigaltstack.patch), [`patches/49b4230-openssh.patch`](patches/49b4230-openssh.patch), and [`patches/49b4230-jobcontrol.patch`](patches/49b4230-jobcontrol.patch). An interactive bash on port 2222 has job control. That did not make Ginux a replacement for the LXC.
