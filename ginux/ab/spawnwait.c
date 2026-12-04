/* Bun's child-process and mkdir calls, as seen in a host strace of Claude's
   Bash tool: vfork + execve, pidfd_open(PIDFD_NONBLOCK), poll, wait4(WNOHANG);
   folders via mkdir(2) (syscall 83). Each line prints the raw result. */
#define _GNU_SOURCE
#include <errno.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdlib.h>
#include <limits.h>
#include <sys/stat.h>

static void show(const char *what, long r) {
  printf("%-34s = %ld%s%s\n", what, r, r < 0 ? " " : "", r < 0 ? strerror(errno) : "");
}

static void spawn(int use_vfork) {
  char *argv[] = {"/bin/true", 0};
  long pid = use_vfork ? (long)vfork() : (long)fork();
  if (pid == 0) { execve(argv[0], argv, 0); _exit(127); }
  show(use_vfork ? "vfork" : "fork", pid);
  if (pid < 0) return;
  show("pidfd_open(child, 0)", syscall(SYS_pidfd_open, pid, 0));
  long pfd = syscall(SYS_pidfd_open, pid, O_NONBLOCK);
  show("pidfd_open(child, NONBLOCK)", pfd);
  if (pfd >= 0) {
    struct pollfd p = {(int)pfd, POLLIN, 0};
    show("poll(pidfd, 5s)", poll(&p, 1, 5000));
    printf("%-34s = 0x%x\n", "poll revents", p.revents);
  }
  int st = 0; struct rusage ru;
  long w = wait4(pid, &st, WNOHANG, &ru);
  show("wait4(child, WNOHANG)", w);
  if (w == 0) { w = wait4(pid, &st, 0, &ru); show("wait4(child, blocking)", w); }
  if (w > 0) printf("%-34s = %d\n", "exit status", WEXITSTATUS(st));
  if (pfd >= 0) close(pfd);
}

static void *thread_mkdir(void *arg) {
  show("thread mkdir(83) .../-tmp/t1", syscall(SYS_mkdir, "/tmp/claude-0/-tmp/t1", 0700));
  show("thread mkdirat(258) .../-tmp/t2", syscall(SYS_mkdirat, AT_FDCWD, "/tmp/claude-0/-tmp/t2", 0700));
  return arg;
}

static long waited_pid;
static void *thread_wait(void *arg) {
  int st = 0;
  show("thread wait4(child, blocking)", wait4((pid_t)waited_pid, &st, 0, 0));
  show("thread wait4(-1, WNOHANG)", wait4(-1, &st, WNOHANG, 0));
  return arg;
}

static void cross_thread_wait(void) {
  char *argv[] = {"/bin/sleep", "0.2", 0};
  long pid = (long)vfork();
  if (pid == 0) { execve(argv[0], argv, 0); _exit(127); }
  show("vfork for cross-thread wait", pid);
  waited_pid = pid;
  pthread_t t; pthread_create(&t, 0, thread_wait, 0); pthread_join(t, 0);
}

static void bun_realpath(const char *who) {
  long fd = syscall(SYS_openat, AT_FDCWD, "/tmp/claude-0/-tmp", O_RDONLY | O_LARGEFILE | O_CLOEXEC | O_PATH);
  char link[64], target[4096] = {0};
  snprintf(link, sizeof link, "/proc/self/fd/%ld", fd);
  long n = syscall(SYS_readlink, link, target, 4096);
  printf("%s bun realpath: fd=%ld readlink=%ld %s%s\n", who, fd, n, n >= 0 ? target : "", n < 0 ? strerror(errno) : "");
  close(fd);
}
static void *thread_realpath(void *arg) { bun_realpath("thread"); return arg; }

static void tmproot_check(void) {
  struct stat st; long r = stat("/tmp/claude-0", &st);
  printf("newfstatat(/tmp/claude-0) = %ld uid=%u mode=%o\n", r, st.st_uid, st.st_mode & 07777);
  long fd = open("/tmp/claude-0", O_RDONLY | O_LARGEFILE | O_NOFOLLOW | O_CLOEXEC | O_DIRECTORY);
  struct statx sx; memset(&sx, 0, sizeof sx);
  r = statx((int)fd, "", AT_STATX_SYNC_AS_STAT | AT_EMPTY_PATH, STATX_ALL, &sx);
  printf("statx(fd, \"\", EMPTY_PATH) = %ld%s%s uid=%u mode=%o mask=0x%x\n", r, r < 0 ? " " : "", r < 0 ? strerror(errno) : "", sx.stx_uid, sx.stx_mode & 07777, sx.stx_mask);
  r = statx(AT_FDCWD, "/tmp/claude-0", AT_STATX_SYNC_AS_STAT | AT_SYMLINK_NOFOLLOW, STATX_ALL, &sx);
  printf("statx(path) = %ld uid=%u mode=%o\n", r, sx.stx_uid, sx.stx_mode & 07777);
  struct stat fs; r = fstat((int)fd, &fs);
  printf("fstat(fd) = %ld uid=%u mode=%o\n", r, fs.st_uid, fs.st_mode & 07777);
  close(fd);
}

/* Claude Code as root makes its temp folder through a held directory fd:
   mkdir("/proc/self/fd/N/<name>"). Linux follows the fd link. */
static void procfd_child_paths(void) {
  long dfd = open("/tmp/claude-0/-tmp", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
  char p[128];
  snprintf(p, sizeof p, "/proc/self/fd/%ld/pfd", dfd);
  show("procfd mkdir(83) N/pfd", syscall(SYS_mkdir, p, 0700));
  struct stat st;
  show("procfd stat N/pfd", stat(p, &st));
  snprintf(p, sizeof p, "/proc/self/fd/%ld/pfd/f", dfd);
  long f = syscall(SYS_openat, AT_FDCWD, p, O_CREAT | O_WRONLY | O_CLOEXEC, 0600);
  show("procfd openat(O_CREAT) N/pfd/f", f < 0 ? f : 0);
  if (f >= 0) close(f);
  show("procfd unlink N/pfd/f", syscall(SYS_unlink, p));
  snprintf(p, sizeof p, "/proc/self/fd/%ld/pfd", dfd);
  show("procfd rmdir N/pfd", syscall(SYS_rmdir, p));
  snprintf(p, sizeof p, "/proc/self/fd/%ld/pfd2", dfd);
  show("procfd mkdirat(258) N/pfd2", syscall(SYS_mkdirat, AT_FDCWD, p, 0700));
  show("procfd rmdir N/pfd2", syscall(SYS_rmdir, p));
  show("procfd mkdir bad fd 999/x", syscall(SYS_mkdir, "/proc/self/fd/999/x", 0700));
  long ffd = open("/tmp/claude-0/-tmp/file", O_CREAT | O_RDWR | O_CLOEXEC, 0600);
  snprintf(p, sizeof p, "/proc/self/fd/%ld/x", ffd);
  show("procfd mkdir via file fd N/x", syscall(SYS_mkdir, p, 0700));
  close(ffd);
  close(dfd);
}

int main(void) {
  printf("uid=%d euid=%d\n", getuid(), geteuid());
  show("pidfd_open(self, 0)", syscall(SYS_pidfd_open, getpid(), 0));
  show("pidfd_open(self, NONBLOCK)", syscall(SYS_pidfd_open, getpid(), O_NONBLOCK));
  spawn(0);
  spawn(1);
  show("mkdir(83) /tmp/claude-0", syscall(SYS_mkdir, "/tmp/claude-0", 0700));
  show("mkdir(83) /tmp/claude-0/-tmp", syscall(SYS_mkdir, "/tmp/claude-0/-tmp", 0700));
  show("mkdirat(258) /tmp/sw-at", syscall(SYS_mkdirat, AT_FDCWD, "/tmp/sw-at", 0700));
  show("mkdir(83) /tmp/sw-plain", syscall(SYS_mkdir, "/tmp/sw-plain", 0700));
  show("mkdir(83) .../-tmp/m1", syscall(SYS_mkdir, "/tmp/claude-0/-tmp/m1", 0700));
  long dfd = open("/tmp/claude-0/-tmp", O_RDONLY | O_DIRECTORY);
  show("open(.../-tmp, O_DIRECTORY)", dfd);
  if (dfd >= 0) show("mkdirat(dirfd, \"d1\")", syscall(SYS_mkdirat, dfd, "d1", 0700));
  pthread_t t; pthread_create(&t, 0, thread_mkdir, 0); pthread_join(t, 0);
  cross_thread_wait();
  const int oflags[] = {O_RDONLY | O_DIRECTORY, O_PATH | O_DIRECTORY, O_PATH};
  const char *onames[] = {"O_RDONLY|O_DIRECTORY", "O_PATH|O_DIRECTORY", "O_PATH"};
  for (int i = 0; i < 3; i++) {
    long fd = open("/tmp/claude-0/-tmp", oflags[i] | O_CLOEXEC);
    char link[64], target[PATH_MAX] = {0};
    snprintf(link, sizeof link, "/proc/self/fd/%ld", fd);
    long n = readlink(link, target, sizeof target - 1);
    printf("readlink(%s fd) = %ld %s%s\n", onames[i], n, n >= 0 ? target : "", n < 0 ? strerror(errno) : "");
    close(fd);
  }
  tmproot_check();
  procfd_child_paths();
  bun_realpath("main");
  { pthread_t t2; pthread_create(&t2, 0, thread_realpath, 0); pthread_join(t2, 0); }
  char *rp = realpath("/tmp/claude-0/-tmp", 0);
  printf("realpath(3) = %s\n", rp ? rp : strerror(errno));
  return 0;
}
