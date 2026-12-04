## Pull request description

**What broke.** In native mode 3, Bun's `pidfd_open` got EPERM, reaping a child from another thread got ECHILD, and `mkdir("/proc/self/fd/N/<name>")` got EPERM.

**Why.** Only pidfd_open flags 0 were admitted, while Bun passes PIDFD_NONBLOCK. The wait4 path compared the child's parent with the caller's task id, not its tgid. The `/proc/self/fd/N/<name>` path was treated as a write into the read-only virtual /proc.

**Fix.** Admit PIDFD_NONBLOCK, match children by thread group, and rewrite the path to the descriptor's instance path. The decision logic is in unit-tested library crates, the tracee string is read in aligned words, and ENOENT, ENOTDIR and ENAMETOOLONG match Linux.

**Testing.**
- Unit tests in each crate's `mod tests` in `src/lib.rs`: pidfd flags (ginux-core), `is_child_of_group` (ginux-process), path parsing and joining (ginux-fs-policy).
- `make check test-unit test-release-overflow test-process-native` passes.
- Guest probe (spawnwait) matches the host: pidfd, wait4, mkdir through `/proc/self/fd/N/<name>`, ENOENT for a closed descriptor, ENOTDIR for a regular-file descriptor.

🤖 Generated with [Claude Code](https://claude.com/claude-code)
