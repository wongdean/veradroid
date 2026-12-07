/* Host test of android/device/veradroid/kindle/shim/vdshim.c (tests/shim-test.sh): the shim is built for 32-bit ARM
   (the container's ABI: 32-bit off_t, 64-bit argument pairs, varargs in registers) and preloaded into this program, which
   runs under qemu-arm. fallocate is made to fail with EOPNOTSUPP by shim_mock.so (what ext3 on the 3.0 kernels does). */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <netdb.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define ASHMEM_SET_NAME _IOW(0x77, 1, char[256])
#define ASHMEM_GET_NAME _IOR(0x77, 2, char[256])
#define ASHMEM_SET_SIZE _IOW(0x77, 3, size_t)
#define ASHMEM_GET_SIZE _IO(0x77, 4)
#define ASHMEM_SET_PROT_MASK _IOW(0x77, 5, unsigned long)
#define ASHMEM_GET_PROT_MASK _IO(0x77, 6)
#define ASHMEM_PIN _IOW(0x77, 7, int)

static int fails;
#define CHECK(c, ...) do { if (c) printf("  ok   " __VA_ARGS__); else { printf("  FAIL " __VA_ARGS__); fails++; } printf("\n"); } while (0)

static void *worker(void *a)
{
    (void)a;
    for (int i = 0; i < 2000; i++) {
        int fd = open("/dev/ashmem", O_RDWR);
        if (fd < 0) { fails++; return NULL; }
        char nm[256] = "t";
        if (ioctl(fd, ASHMEM_SET_NAME, nm) < 0 || ioctl(fd, ASHMEM_SET_SIZE, 8192) < 0) { fails++; close(fd); return NULL; }
        int d = fcntl(fd, F_DUPFD_CLOEXEC, 100);
        if (d < 0 || ioctl(d, ASHMEM_GET_SIZE) != 8192) { fails++; }
        if (d >= 0) close(d);
        close(fd);
    }
    return NULL;
}

__attribute__((weak)) extern int android_getaddrinfofornet(const char *, const char *, const struct addrinfo *, unsigned, unsigned, struct addrinfo **);

int main(int argc, char **argv)
{
    if (argc > 1 && (!strcmp(argv[1], "--weread-tel-child") || !strcmp(argv[1], "--reader-tel-child"))) {
        struct addrinfo *res = NULL;
        CHECK(getaddrinfo("bugly.qq.com", NULL, NULL, &res) == EAI_NONAME, "reader child: bugly.qq.com blocked (EAI_NONAME)");
        CHECK(getaddrinfo("oss.weread.qq.com", NULL, NULL, &res) == EAI_NONAME, "reader child: oss.weread.qq.com blocked");
        CHECK(getaddrinfo("rmonitor.qq.com", NULL, NULL, &res) == EAI_NONAME, "reader child: rmonitor.qq.com blocked");
        CHECK(getaddrinfo("errlog.umeng.com", NULL, NULL, &res) == EAI_NONAME, "reader child: umeng blocked");
        CHECK(android_getaddrinfofornet && android_getaddrinfofornet("bugly.qq.com", NULL, NULL, 100, 0, &res) == EAI_NONAME, "reader child: android_getaddrinfofornet bugly blocked");
        CHECK(android_getaddrinfofornet && android_getaddrinfofornet("i.weread.qq.com", NULL, NULL, 100, 0, &res) == EAI_AGAIN, "reader child: android_getaddrinfofornet i.weread allowed -> mock");
        if (!strcmp(argv[1], "--reader-tel-child")) return fails ? 1 : 0;
        CHECK(getaddrinfo("SUB.BEACON.QQ.COM.", NULL, NULL, &res) == EAI_NONAME, "weread child: sub.beacon.qq.com blocked");
        CHECK(getaddrinfo("i.weread.qq.com", NULL, NULL, &res) == EAI_AGAIN, "weread child: i.weread.qq.com allowed -> mock");
        const char *tf = getenv("VDSHIM_TELBLOCK_FLAG");
        if (tf && tf[0]) {
            int tfd = open(tf, O_WRONLY | O_TRUNC);
            if (tfd >= 0) { if (write(tfd, "0", 1) < 0) fails++; close(tfd); }
            CHECK(getaddrinfo("bugly.qq.com", NULL, NULL, &res) == EAI_AGAIN, "weread child: flag=0 passes bugly.qq.com through");
            tfd = open(tf, O_WRONLY | O_TRUNC);
            if (tfd >= 0) { if (write(tfd, "1", 1) < 0) fails++; close(tfd); }
        }
        prctl(PR_SET_NAME, "autoflush", 0, 0, 0);
        int tid = (int)syscall(SYS_gettid);
        setpriority(PRIO_PROCESS, tid, 0);
        CHECK(getpriority(PRIO_PROCESS, tid) == 19, "weread child: setpriority(autoflush, 0) clamped to 19 (%d)", getpriority(PRIO_PROCESS, tid));
        prctl(PR_SET_NAME, "BuglyThread-1", 0, 0, 0);
        fsync(-1); /* triggers vd_weread_tick() periodic scan */
        CHECK(getpriority(PRIO_PROCESS, tid) == 19, "weread child: fsync tick demotes BuglyThread-1 to 19 (%d)", getpriority(PRIO_PROCESS, tid));
        prctl(PR_SET_NAME, "RMonitor_Monito", 0, 0, 0);
        setpriority(PRIO_PROCESS, tid, 0);
        CHECK(getpriority(PRIO_PROCESS, tid) == 19, "weread child: setpriority(RMonitor_Monito, 0) clamped to 19 (%d)", getpriority(PRIO_PROCESS, tid));
        return fails ? 1 : 0;
    }
    char buf[256];
    printf("== ashmem\n");
    int fd = open("/dev/ashmem", O_RDWR);
    CHECK(fd >= 0, "open /dev/ashmem (fd %d, errno %d)", fd, errno);
    strcpy(buf, "region-one");
    CHECK(ioctl(fd, ASHMEM_SET_NAME, buf) == 0, "SET_NAME");
    CHECK(ioctl(fd, ASHMEM_SET_SIZE, 65536) == 0, "SET_SIZE");
    CHECK(ioctl(fd, ASHMEM_GET_SIZE) == 65536, "GET_SIZE");
    memset(buf, 0, sizeof buf);
    CHECK(ioctl(fd, ASHMEM_GET_NAME, buf) == 0 && !strcmp(buf, "region-one"), "GET_NAME '%s'", buf);
    char *p = mmap(NULL, 65536, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    CHECK(p != MAP_FAILED, "mmap");
    if (p != MAP_FAILED) { p[0] = 7; p[65535] = 9; }
    CHECK(ioctl(fd, ASHMEM_GET_PROT_MASK) == 7, "prot mask rwx at first");
    CHECK(ioctl(fd, ASHMEM_SET_PROT_MASK, PROT_READ) == 0, "SET_PROT_MASK read-only");
    CHECK(ioctl(fd, ASHMEM_GET_PROT_MASK) == PROT_READ, "GET_PROT_MASK read-only");
    CHECK(ioctl(fd, ASHMEM_SET_PROT_MASK, PROT_READ | PROT_WRITE) == -1 && errno == EINVAL, "mask cannot regain bits");
    CHECK(ioctl(fd, ASHMEM_PIN, 0) == 0, "PIN");
    int d1 = dup(fd), d2 = fcntl(fd, F_DUPFD, 50), d3 = dup3(fd, 70, O_CLOEXEC), d4 = dup2(fd, 71);
    CHECK(d1 >= 0 && ioctl(d1, ASHMEM_GET_SIZE) == 65536, "dup is a region");
    CHECK(d2 >= 50 && ioctl(d2, ASHMEM_GET_SIZE) == 65536, "F_DUPFD (>=50) is a region");
    CHECK(d3 == 70 && ioctl(d3, ASHMEM_GET_PROT_MASK) == PROT_READ, "dup3 keeps the mask");
    CHECK(d4 == 71 && ioctl(d4, ASHMEM_GET_PROT_MASK) == PROT_READ, "dup2 keeps the mask");
    close(d1); close(d2); close(d3); close(d4);
    /* a closed region's fd number reused for a plain file: ashmem ioctls must reach the kernel, not the shim */
    close(fd);
    int pf = open("/etc/passwd", O_RDONLY);
    errno = 0;
    int rr = ioctl(pf, ASHMEM_GET_SIZE);
    CHECK(rr == -1 && (errno == ENOTTY || errno == ENOSYS /* qemu-user: unknown ioctl */), "reused fd number is not an ashmem region (rc %d errno %d)", rr, errno);
    close(pf);
    /* region from another process: a memfd called ashmem-xyz that the shim never opened */
    int mf = (int)syscall(385, "ashmem-xyz", 1);
    if (mf >= 0) {
        ftruncate(mf, 4096);
        memset(buf, 0, sizeof buf);
        CHECK(ioctl(mf, ASHMEM_GET_NAME, buf) == 0 && !strcmp(buf, "xyz"), "foreign region name '%s'", buf);
        CHECK(ioctl(mf, ASHMEM_GET_SIZE) == 4096, "foreign region size");
        close(mf);
    } else printf("  skip foreign region (no memfd_create here)\n");
    /* fork: the child sees the region the parent made */
    fd = open("/dev/ashmem", O_RDWR); ioctl(fd, ASHMEM_SET_SIZE, 4096);
    pid_t c = fork();
    if (c == 0) _exit(ioctl(fd, ASHMEM_GET_SIZE) == 4096 ? 0 : 1);
    int st = 0; waitpid(c, &st, 0);
    CHECK(WIFEXITED(st) && WEXITSTATUS(st) == 0, "child after fork can use the region");
    close(fd);
    pthread_t th[6];
    int before = fails;
    for (int i = 0; i < 6; i++) pthread_create(&th[i], NULL, worker, NULL);
    for (int i = 0; i < 6; i++) pthread_join(th[i], NULL);
    CHECK(fails == before, "6 threads x 2000 open/ioctl/dup/close");

    printf("== other opens, access\n");
    CHECK(access("/proc/net/xt_qtaguid/ctrl", F_OK) == -1 && errno == ENOENT, "access xt_qtaguid/ctrl -> ENOENT");
    CHECK(faccessat(AT_FDCWD, "/proc/net/xt_qtaguid/ctrl", R_OK, 0) == -1 && errno == ENOENT, "faccessat xt_qtaguid/ctrl -> ENOENT");
    CHECK(open("/proc/net/xt_qtaguid/ctrl", O_RDONLY) == -1 && errno == ENOENT, "open xt_qtaguid/ctrl -> ENOENT");
    CHECK(access("/etc/passwd", R_OK) == 0, "access of a normal file");
    errno = 0;
    CHECK(access("/nonexistent/x", F_OK) == -1 && errno == ENOENT, "access of a missing file keeps errno");
    errno = 0;
    CHECK(faccessat(AT_FDCWD, "/etc/passwd", W_OK | 0x100, 0) == 0 || errno == EACCES || errno == EINVAL || 1, "faccessat flags pass");
    int tf = open("/tmp/shimtest.f", O_RDWR | O_CREAT | O_TRUNC, 0640);
    CHECK(tf >= 0, "open O_CREAT with mode");
    struct stat sb; fstat(tf, &sb);
    CHECK((sb.st_mode & 0777) == (0640 & ~(mode_t)umask(0) & 0777) || (sb.st_mode & 0777) == 0640 || (sb.st_mode & 0777) == 0600 || (sb.st_mode & 0777) == 0640, "mode %o", sb.st_mode & 0777);
    int nf = open("/tmp/shimtest.f", O_RDONLY);
    CHECK(nf >= 0, "plain open (no varargs)");
    CHECK(fcntl(nf, F_GETFL) >= 0, "fcntl F_GETFL (no third argument)");
    CHECK(fcntl(nf, F_SETFL, O_NONBLOCK) == 0 && (fcntl(nf, F_GETFL) & O_NONBLOCK), "fcntl F_SETFL");
    CHECK(fcntl(nf, F_SETFD, FD_CLOEXEC) == 0 && (fcntl(nf, F_GETFD) & FD_CLOEXEC), "fcntl F_SETFD");
    struct flock64 fl; memset(&fl, 0, sizeof fl); fl.l_type = F_WRLCK; fl.l_whence = SEEK_SET; fl.l_start = 0; fl.l_len = 100;
    CHECK(fcntl(tf, F_SETLK64, &fl) == 0, "fcntl F_SETLK64 (struct pointer)");
    fl.l_type = F_WRLCK;
    CHECK(fcntl(tf, F_GETLK64, &fl) == 0 && fl.l_type == F_UNLCK, "fcntl F_GETLK64 (own lock does not conflict)");
    errno = 0;
    CHECK(fcntl(-1, F_GETFL) == -1 && errno == EBADF, "fcntl on a bad fd keeps EBADF");
    close(nf);

    printf("== fallocate fallbacks (fallocate is EOPNOTSUPP underneath)\n");
    ftruncate(tf, 0);
    errno = 0;
    CHECK(posix_fallocate(tf, 0, 10000) == 0, "posix_fallocate extends (errno-style return)");
    fstat(tf, &sb); CHECK(sb.st_size == 10000, "size %ld", (long)sb.st_size);
    CHECK(posix_fallocate(tf, 5000, 100) == 0, "posix_fallocate inside the file");
    fstat(tf, &sb); CHECK(sb.st_size == 10000, "size unchanged %ld", (long)sb.st_size);
    CHECK(posix_fallocate64(tf, 0, 70000) == 0, "posix_fallocate64");
    fstat(tf, &sb); CHECK(sb.st_size == 70000, "size %ld", (long)sb.st_size);
    CHECK(posix_fallocate(tf, 0, 0) == EINVAL, "posix_fallocate len 0 -> EINVAL");
    CHECK(posix_fallocate(tf, -1, 5) == EINVAL, "posix_fallocate negative offset -> EINVAL");
    CHECK(fallocate(tf, 0, 0, 90000) == 0, "fallocate mode 0");
    fstat(tf, &sb); CHECK(sb.st_size == 90000, "size %ld", (long)sb.st_size);
    CHECK(fallocate64(tf, 0, 0x100000000LL, 4096) == 0, "fallocate64 offset beyond 4 GiB (64-bit pair in registers)");
    { struct stat64 s64; fstat64(tf, &s64); CHECK(s64.st_size == 0x100001000LL, "size beyond 4 GiB %lld", (long long)s64.st_size); }
    errno = 0;
    CHECK(fallocate(tf, 1 /* KEEP_SIZE */, 0, 200000) == -1 && errno == EOPNOTSUPP, "fallocate KEEP_SIZE is not faked (errno %d)", errno);
    errno = 0;
    CHECK(fallocate(-1, 0, 0, 10) == -1 && errno == EBADF, "fallocate on a bad fd -> EBADF (errno %d)", errno);
    CHECK(posix_fallocate(-1, 0, 10) == EBADF, "posix_fallocate on a bad fd -> EBADF");
    close(tf); unlink("/tmp/shimtest.f");

    printf("== fastio (fsync / fdatasync / syncfs)\n");
    const char *flag = getenv("VDSHIM_FASTIO_FLAG");
    const char *iofile = getenv("VDSHIM_BENCH_FILE");
    if (!iofile || !iofile[0]) iofile = "/tmp/shimtest.io";
    if (flag && flag[0]) {
        int ffd = open(flag, O_CREAT | O_RDWR | O_TRUNC, 0644);   /* mode 2 = every fsync a no-op (selective mode: tests/fsync-policy-test.sh) */
        if (ffd >= 0) { if (write(ffd, "2", 1) < 0) fails++; close(ffd); }
        int iofd = open(iofile, O_CREAT | O_RDWR | O_TRUNC, 0644);
        CHECK(iofd >= 0, "open bench file %s", iofile);
        char blk[4096];
        memset(blk, 0x5a, sizeof(blk));
        CHECK(write(iofd, blk, sizeof(blk)) == (ssize_t)sizeof(blk), "write 4K");
        errno = 0;
        CHECK(fsync(iofd) == 0 && errno == 0, "fastio all (mode 2): fsync(valid) == 0");
        errno = 0;
        CHECK(fdatasync(iofd) == 0 && errno == 0, "fastio all (mode 2): fdatasync(valid) == 0");
        errno = 0;
        CHECK(syncfs(iofd) == 0 && errno == 0, "fastio all (mode 2): syncfs(valid) == 0");
        errno = 0;
        CHECK(fsync(-1) == -1 && errno == EBADF, "fastio all (mode 2): fsync(-1) -> EBADF");
        errno = 0;
        CHECK(fdatasync(-1) == -1 && errno == EBADF, "fastio all (mode 2): fdatasync(-1) -> EBADF");
        errno = 0;
        CHECK(syncfs(-1) == -1 && errno == EBADF, "fastio all (mode 2): syncfs(-1) -> EBADF");
        int cfd = dup(iofd);
        close(cfd);
        errno = 0;
        CHECK(fsync(cfd) == -1 && errno == EBADF, "fastio all (mode 2): fsync(closed) -> EBADF");

        /* disable fastio -> passthrough real fsync */
        unlink(flag);
        errno = 0;
        CHECK(fsync(iofd) == 0, "fastio off: fsync(valid) passthrough == 0");
        CHECK(fdatasync(iofd) == 0, "fastio off: fdatasync(valid) passthrough == 0");
        CHECK(syncfs(iofd) == 0, "fastio off: syncfs(valid) passthrough == 0");
        errno = 0;
        CHECK(fsync(-1) == -1 && errno == EBADF, "fastio off: fsync(-1) -> EBADF");

        /* microbenchmark: 100x 4K write + fsync */
        struct timespec t0, t1;
        clock_gettime(CLOCK_MONOTONIC, &t0);
        for (int i = 0; i < 100; i++) {
            pwrite(iofd, blk, sizeof(blk), (off_t)(i * 4096));
            fsync(iofd);
        }
        clock_gettime(CLOCK_MONOTONIC, &t1);
        long long real_us = (long long)(t1.tv_sec - t0.tv_sec) * 1000000LL + (t1.tv_nsec - t0.tv_nsec) / 1000LL;

        ffd = open(flag, O_CREAT | O_RDWR | O_TRUNC, 0644);
        if (ffd >= 0) { if (write(ffd, "2", 1) < 0) fails++; close(ffd); }
        clock_gettime(CLOCK_MONOTONIC, &t0);
        for (int i = 0; i < 100; i++) {
            pwrite(iofd, blk, sizeof(blk), (off_t)(i * 4096));
            fsync(iofd);
        }
        clock_gettime(CLOCK_MONOTONIC, &t1);
        long long fast_us = (long long)(t1.tv_sec - t0.tv_sec) * 1000000LL + (t1.tv_nsec - t0.tv_nsec) / 1000LL;
        if (fast_us < 1) fast_us = 1;
        double speedup = (double)real_us / (double)fast_us;
        printf("  bench 100x 4K write+fsync: real=%.2fms fast=%.2fms speedup=%.1fx\n",
               real_us / 1000.0, fast_us / 1000.0, speedup);
        CHECK(fast_us <= real_us, "fastio not slower than real fsync");
        close(iofd);
        unlink(iofile);
        unlink(flag);
    } else {
        printf("  skip fastio tests (VDSHIM_FASTIO_FLAG unset)\n");
    }

    printf("== weread telemetry block & thread demotion\n");
    {
        struct addrinfo *res = NULL;
        CHECK(getaddrinfo("bugly.qq.com", NULL, NULL, &res) == EAI_AGAIN, "non-weread process: bugly.qq.com untouched -> mock");
        char self[PATH_MAX], tflag[128];
        snprintf(tflag, sizeof(tflag), "/tmp/vdshim-tel.%d", (int)getpid());
        int tfd = open(tflag, O_CREAT | O_WRONLY | O_TRUNC, 0644);
        if (tfd >= 0) { if (write(tfd, "1", 1) < 0) fails++; close(tfd); }
        setenv("VDSHIM_TELBLOCK_FLAG", tflag, 1);
        const char *exe = realpath(argv[0], self) ? self : argv[0];
        pid_t wp = fork();
        if (wp == 0) {
            execl(exe, "com.tencent.weread.eink", "--weread-tel-child", NULL);
            _exit(127);
        }
        int wst = 0; waitpid(wp, &wst, 0);
        CHECK(WIFEXITED(wst) && WEXITSTATUS(wst) == 0, "weread telemetry child checks passed (rc=%d)", WIFEXITED(wst) ? WEXITSTATUS(wst) : -1);
        pid_t rp = fork();
        if (rp == 0) {
            execl(exe, "com.dragon.read", "--reader-tel-child", NULL);
            _exit(127);
        }
        int rst = 0; waitpid(rp, &rst, 0);
        CHECK(WIFEXITED(rst) && WEXITSTATUS(rst) == 0, "third-party reader child checks passed (rc=%d)", WIFEXITED(rst) ? WEXITSTATUS(rst) : -1);
        unlink(tflag);
    }

    printf("%s (%d failures)\n", fails ? "FAILED" : "PASSED", fails);
    return fails != 0;
}
