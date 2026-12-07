/*
 * VeraDroid shim: makes /dev/ashmem work on a kernel that has no ashmem driver.
 *
 * Many apps carry their own native code (their own sqlite CursorWindow, media code, ...) that opens /dev/ashmem
 * directly. The Kindle kernel has no such device, but memfd_create gives the same thing: an anonymous,
 * mmap-able, fd-passable memory region. This library is preloaded into every process (LD_PRELOAD exported by init);
 * it turns open("/dev/ashmem") into a memfd and answers the ashmem ioctls on those fds itself.
 * Everything else goes straight to the kernel untouched.
 *
 * Regions received from another process (binder fd passing) are recognised by their memfd name.
 * Pin/unpin (purgeable memory) always succeed with "not purged". Written for VeraDroid; Apache-2.0.
 *
 * The protection mask (ASHMEM_SET/GET_PROT_MASK) belongs to the region, not to the fd: Chromium makes a region
 * read-only (ReadOnlySharedMemoryRegion) and the process that receives it checks GET_PROT_MASK has no PROT_WRITE,
 * else CHECK-fails ("...has a wrong protection mask: it is not read-only but it should be", SIGTRAP). 番茄小说's own
 * WebView (libwebviewbytedance.so) died that way on every start, and the app then showed its own safe mode.
 * The mask is kept in the region's file mode, which every process holding the fd sees: S_ISVTX marks "mask set",
 * the "other" rwx bits are PROT_READ / PROT_WRITE / PROT_EXEC (memfd's default 0777 without S_ISVTX = rwx, as before).
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>

#ifndef __NR_memfd_create
#define __NR_memfd_create 385   /* ARM EABI */
#endif
#ifndef __NR_getdents64
#define __NR_getdents64 217     /* ARM EABI */
#endif
#ifndef __NR_gettid
#define __NR_gettid 224         /* ARM EABI */
#endif
#ifndef O_DIRECTORY
#define O_DIRECTORY 040000
#endif
#define VD_MFD_CLOEXEC 1U
#define VD_O_LARGEFILE 0400000

#define ASHMEM_TYPE 0x77
#define MAXFD 8192
#define VD_PROT_ALL 7          /* PROT_READ | PROT_WRITE | PROT_EXEC */
#define VD_MASK_SET 01000      /* S_ISVTX on the region's file: the low 3 mode bits hold its prot mask */
/* version tag the host tests look for in the shipped binary */
__attribute__((used)) static const char vd_shim_tag[] = "vdshim: ashmem prot masks in the file mode";

/* one byte per fd: this fd is one of our fake ashmem regions (byte-per-fd avoids bit-sharing races across threads) */
static volatile unsigned char fakefd[MAXFD];
/* prot mask per fd, only for regions whose file mode we may not change (owned by another uid): 0 = not recorded */
static volatile unsigned char fdprot[MAXFD];
static inline int is_fake(int fd) { return fd >= 0 && fd < MAXFD && fakefd[fd]; }
static inline void set_fake(int fd, int on)
{
    if (fd < 0 || fd >= MAXFD) return;
    fakefd[fd] = on ? 1 : 0;
}

/*
 * The zygote must not hold any fd it does not know about when it forks (it checks /proc/self/fd and aborts on a
 * memfd), so inside the zygote itself /dev/ashmem stays "not found" like before. Apps are forked from it and renamed
 * (setArgV0) before any of their own code runs, so they get the working version.
 */
static int read_self_cmdline(char *buf, size_t cap)
{
    if (!buf || cap < 2) return 0;
    int fd = (int)syscall(__NR_openat, AT_FDCWD, "/proc/self/cmdline", O_RDONLY | VD_O_LARGEFILE, 0);
    if (fd < 0) return 0;
    ssize_t n = (ssize_t)syscall(__NR_read, fd, buf, cap - 1);
    syscall(__NR_close, fd);
    if (n <= 0) return 0;
    buf[n] = 0;
    return 1;
}

static int is_zygote_cmd(const char *buf)
{
    return !buf || !buf[0] || buf[0] == '<' || !strcmp(buf, "main") ||
           !strncmp(buf, "zygote", 6) ||
           !strncmp(buf, "/system/bin/app_process", 23) ||
           !strncmp(buf, "-Xzygote", 8);
}

static int in_zygote(void)
{
    char buf[48];
    return read_self_cmdline(buf, sizeof(buf)) && is_zygote_cmd(buf);
}

static int open_ashmem(int flags)
{
    if (in_zygote()) { errno = ENOENT; return -1; }
    int fd = (int)syscall(__NR_memfd_create, "ashmem", VD_MFD_CLOEXEC);
    if (fd < 0 && errno == ENOSYS) {
        /* kernel < 3.17 (Kindle 3.0.35): unlinked file on the host-prepared tmpfs /dev/vdshm */
        static unsigned int seq;
        char path[64];
        for (int i = 0; i < 16 && fd < 0; i++) {
            snprintf(path, sizeof(path), "/dev/vdshm/s%d-%u-%d", getpid(), __sync_fetch_and_add(&seq, 1), i);
            fd = (int)syscall(__NR_openat, AT_FDCWD, path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW | VD_O_LARGEFILE, 0600);
            if (fd >= 0) syscall(__NR_unlinkat, AT_FDCWD, path, 0);
            else if (errno != EEXIST) break;
        }
    }
    if (fd >= 0) {
        if (flags & O_CLOEXEC) { /* memfd is already close-on-exec; callers that did not ask for it keep it anyway */ }
        set_fake(fd, 1);
    }
    return fd;
}

static int is_ashmem_path(const char *p) { return p && !strcmp(p, "/dev/ashmem"); }

/*
 * Kindle 4.9 / 5.15 kernels expose /proc/net/xt_qtaguid/ctrl, causing Android's NetworkManagementService
 * to enable cellular quota bandwidth control (mBandwidthControlEnabled = true). Kindle kernels lack Android's
 * netfilter xt_owner / xt_quota2 / ip6tables chains, so every NetworkPolicyManagerService whitelist update
 * ("bandwidth addniceapps <uid>") fails with "400 Bandwidth command failed", spamming 70+ system_server_wtf
 * dropbox dumps per session. Hiding /proc/net/xt_qtaguid/ctrl makes NetworkManagementService cleanly skip
 * bandwidth control ("not enabling bandwidth control") with zero WTFs and zero wasted iptables forks.
 */
static int is_qtaguid_ctrl(const char *p)
{
    return p && p[0] == '/' && p[1] == 'p' && !strcmp(p, "/proc/net/xt_qtaguid/ctrl");
}

static void vd_weread_tick(void);
static int vd_proc_role(void);
static int telblock_enabled(void);

static int do_openat(int dirfd, const char *path, int flags, mode_t mode)
{
    if (is_ashmem_path(path)) return open_ashmem(flags);
    if (is_qtaguid_ctrl(path)) { errno = ENOENT; return -1; }
    if (vd_proc_role() > 0 && telblock_enabled()) vd_weread_tick();
    return (int)syscall(__NR_openat, dirfd, path, flags | VD_O_LARGEFILE, mode);
}

int access(const char *path, int mode)
{
    if (is_qtaguid_ctrl(path)) { errno = ENOENT; return -1; }
    static int (*real_fn)(const char *, int);
    if (!real_fn) real_fn = (int (*)(const char *, int))dlsym(RTLD_NEXT, "access");
    if (real_fn) return real_fn(path, mode);
    return (int)syscall(__NR_faccessat, AT_FDCWD, path, mode, 0);
}

int faccessat(int dirfd, const char *path, int mode, int flags)
{
    if (is_qtaguid_ctrl(path)) { errno = ENOENT; return -1; }
    static int (*real_fn)(int, const char *, int, int);
    if (!real_fn) real_fn = (int (*)(int, const char *, int, int))dlsym(RTLD_NEXT, "faccessat");
    if (real_fn) return real_fn(dirfd, path, mode, flags);
    return (int)syscall(__NR_faccessat, dirfd, path, mode, flags);
}

int open(const char *path, int flags, ...)
{
    mode_t mode = 0;
    if (flags & (O_CREAT | 020000000 /* O_TMPFILE */)) { va_list ap; va_start(ap, flags); mode = (mode_t)va_arg(ap, int); va_end(ap); }
    return do_openat(AT_FDCWD, path, flags, mode);
}

int open64(const char *path, int flags, ...)
{
    mode_t mode = 0;
    if (flags & (O_CREAT | 020000000)) { va_list ap; va_start(ap, flags); mode = (mode_t)va_arg(ap, int); va_end(ap); }
    return do_openat(AT_FDCWD, path, flags, mode);
}

int openat(int dirfd, const char *path, int flags, ...)
{
    mode_t mode = 0;
    if (flags & (O_CREAT | 020000000)) { va_list ap; va_start(ap, flags); mode = (mode_t)va_arg(ap, int); va_end(ap); }
    return do_openat(dirfd, path, flags, mode);
}

/* with _FORTIFY_SOURCE the compiler calls these instead of open()/openat() */
int __open_2(const char *path, int flags) { return do_openat(AT_FDCWD, path, flags, 0); }
int __openat_2(int dirfd, const char *path, int flags) { return do_openat(dirfd, path, flags, 0); }

int close(int fd)
{
    set_fake(fd, 0);
    if (fd >= 0 && fd < MAXFD) fdprot[fd] = 0;
    return (int)syscall(__NR_close, fd);
}

static void copy_prot(int from, int to)
{
    if (to >= 0 && to < MAXFD) fdprot[to] = (from >= 0 && from < MAXFD) ? fdprot[from] : 0;
}

int dup(int fd)
{
    int n = (int)syscall(__NR_dup, fd);
    if (n >= 0) { set_fake(n, is_fake(fd)); copy_prot(fd, n); }
    return n;
}

int dup2(int fd, int fd2)
{
    int n = (int)syscall(__NR_dup2, fd, fd2);
    if (n >= 0 && n != fd) { set_fake(n, is_fake(fd)); copy_prot(fd, n); }
    return n;
}

int dup3(int fd, int fd2, int flags)
{
    int n = (int)syscall(__NR_dup3, fd, fd2, flags);
    if (n >= 0) { set_fake(n, is_fake(fd)); copy_prot(fd, n); }
    return n;
}

int fcntl(int fd, int cmd, ...)
{
    va_list ap;
    va_start(ap, cmd);
    void *arg = va_arg(ap, void *);
    va_end(ap);
    static int (*real_fn)(int, int, ...);
    if (!real_fn) real_fn = (int (*)(int, int, ...))dlsym(RTLD_NEXT, "fcntl");
    int n;
    if (real_fn) n = real_fn(fd, cmd, arg);
    else {
#ifdef __NR_fcntl64
        n = (int)syscall(__NR_fcntl64, fd, cmd, arg);
#else
        n = (int)syscall(__NR_fcntl, fd, cmd, arg);
#endif
    }
    if ((cmd == F_DUPFD
#ifdef F_DUPFD_CLOEXEC
         || cmd == F_DUPFD_CLOEXEC
#endif
        ) && n >= 0) {
        set_fake(n, is_fake(fd));
        copy_prot(fd, n);
    }
    return n;
}

/* the fd's target as /proc shows it, e.g. "/memfd:ashmem-1294 (deleted)"; "" on error */
static void fd_link(int fd, char *buf, size_t len)
{
    char p[32];
    snprintf(p, sizeof(p), "/proc/self/fd/%d", fd);
    ssize_t n = (ssize_t)syscall(__NR_readlinkat, AT_FDCWD, p, buf, len - 1);
    buf[n > 0 ? n : 0] = 0;
}

#define MEMFD_PFX "/memfd:ashmem"
#define DELETED_SFX " (deleted)"

/*
 * Is fd one of "our" ashmem regions? Those we opened ourselves are in the bitmap. Regions created in another process
 * (by this shim or by libcutils' ashmem_create_region, both memfds named "ashmem…") and received over binder, or
 * inherited / dup'd behind our back, are recognised by their /proc name and cached. Only called for ashmem-type ioctls.
 */
static int is_ashmem_fd(int fd)
{
    if (is_fake(fd)) return 1;
    if (fd < 0 || fd >= MAXFD) return 0;
    char l[300];
    fd_link(fd, l, sizeof(l));
    if (strncmp(l, MEMFD_PFX, sizeof(MEMFD_PFX) - 1) && strncmp(l, "/dev/vdshm/", 11)) return 0;
    set_fake(fd, 1);
    return 1;
}

/*
 * ASHMEM_SET_NAME: a memfd's name is fixed at creation, so while the region is still empty swap in a fresh memfd
 * called "ashmem-<name>" under the same fd number. Then every process the fd reaches reads the name back from /proc
 * (MMKV checks it against its mmapID). Best effort: on any problem the old unnamed region stays, as before.
 */
static int get_prot(int fd);
static int set_prot(int fd, unsigned long prot);

static int set_name(int fd, const char *name)
{
    char l[300], nm[256];
    struct stat st;
    if (!name) return 0;
    fd_link(fd, l, sizeof(l));
    int is_memfd = !strncmp(l, "/memfd:", 7);
    int is_vdshm = !is_memfd && !strncmp(l, "/dev/vdshm/", 11);
    if (!is_memfd && !is_vdshm) return 0;
    if (fstat(fd, &st) < 0 || st.st_size != 0) return 0;         /* real ashmem: EINVAL once mapped; keep data */
    int cur_prot = get_prot(fd);
    int n;
    if (is_memfd) {
        snprintf(nm, sizeof(nm), "ashmem-%.200s", name);
        n = (int)syscall(__NR_memfd_create, nm, VD_MFD_CLOEXEC);
    } else {
        static unsigned int nseq;
        char path[272];
        int plen = snprintf(path, sizeof(path), "/dev/vdshm/a%d-%u-", (int)getpid(), __sync_fetch_and_add(&nseq, 1));
        size_t limit = 11 + 239;                                 /* filename < 240 bytes (well within NAME_MAX=255) */
        if (plen < 0 || (size_t)plen >= limit) return 0;
        size_t pos = (size_t)plen;
        for (const char *s = name; *s; s++) {
            if (*s == '%' || *s == '/') {
                if (pos + 3 > limit) break;
                path[pos++] = '%';
                path[pos++] = '2';
                path[pos++] = (*s == '/') ? 'F' : '5';
            } else {
                if (pos + 1 > limit) break;
                path[pos++] = *s;
            }
        }
        path[pos] = 0;
        n = (int)syscall(__NR_openat, AT_FDCWD, path,
                         O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW | VD_O_LARGEFILE, 0600);
        if (n >= 0) syscall(__NR_unlinkat, AT_FDCWD, path, 0);
    }
    if (n < 0) return 0;
    int fl = (int)syscall(__NR_fcntl, fd, F_GETFD);
    int replaced = (fl >= 0 && (int)syscall(__NR_dup3, n, fd, (fl & FD_CLOEXEC) ? O_CLOEXEC : 0) >= 0);
    syscall(__NR_close, n);
    if (replaced && cur_prot >= 0 && cur_prot != VD_PROT_ALL) {
        if (fd >= 0 && fd < MAXFD) fdprot[fd] = 0;
        set_prot(fd, (unsigned long)cur_prot);
    }
    return 0;
}

/* ASHMEM_GET_NAME: name from /proc (memfd "ashmem-<name>" or /dev/vdshm/a<pid>-<seq>-<escaped>);
 * unnamed regions read "dev/ashmem" like the real driver */
static void get_name(int fd, char *out)
{
    char l[300];
    fd_link(fd, l, sizeof(l));
    size_t n = strlen(l), sl = sizeof(DELETED_SFX) - 1;
    if (n >= sl && !strcmp(l + n - sl, DELETED_SFX)) l[n -= sl] = 0;
    if (!strncmp(l, MEMFD_PFX "-", sizeof(MEMFD_PFX)) && l[sizeof(MEMFD_PFX)]) {
        snprintf(out, 256, "%s", l + sizeof(MEMFD_PFX));
        return;
    }
    if (!strncmp(l, "/dev/vdshm/a", 12)) {
        const char *p = strchr(l + 12, '-');
        if (p) p = strchr(p + 1, '-');
        if (p && p[1]) {
            p++;
            size_t o = 0;
            while (*p && o < 255) {
                if (p[0] == '%' && p[1] == '2' && (p[2] == 'F' || p[2] == '5')) {
                    out[o++] = (p[2] == 'F') ? '/' : '%';
                    p += 3;
                } else {
                    out[o++] = *p++;
                }
            }
            out[o] = 0;
            return;
        }
    }
    strcpy(out, "dev/ashmem");
}

/* ASHMEM_GET_PROT_MASK: from the region's file mode (see the top), else what this process recorded, else rwx */
static int get_prot(int fd)
{
    struct stat st;
    if (fd >= 0 && fd < MAXFD && fdprot[fd]) return fdprot[fd] & VD_PROT_ALL;
    if (fstat(fd, &st) < 0) return -1;
    if (st.st_mode & VD_MASK_SET) return (int)(st.st_mode & VD_PROT_ALL);
    return VD_PROT_ALL;
}

/* ASHMEM_SET_PROT_MASK: like the driver, a mask can only lose bits (EINVAL otherwise). Kept in the file mode so the
 * processes the fd is sent to see it; if this process may not chmod the region, only this process remembers it. */
static int set_prot(int fd, unsigned long prot)
{
    struct stat st;
    int cur = get_prot(fd);
    if (cur < 0) return -1;
    if ((prot & ~(unsigned long)VD_PROT_ALL) || (prot & ~(unsigned long)cur)) { errno = EINVAL; return -1; }
    if (fstat(fd, &st) < 0) return -1;
    mode_t m = (st.st_mode & 0770) | VD_MASK_SET | (mode_t)prot;
    if ((int)syscall(__NR_fchmod, fd, m) == 0) {
        if (fd < MAXFD) fdprot[fd] = 0;
        return 0;
    }
    if (fd < MAXFD) { fdprot[fd] = (unsigned char)(0x80 | prot); return 0; }
    return -1;
}

int ioctl(int fd, int req, ...)
{
    va_list ap;
    va_start(ap, req);
    void *arg = va_arg(ap, void *);
    va_end(ap);
    if ((((unsigned)req >> 8) & 0xff) == ASHMEM_TYPE && is_ashmem_fd(fd)) {
        switch ((unsigned)req & 0xff) {
        case 1: return set_name(fd, (const char *)arg);       /* SET_NAME */
        case 2: if (arg) get_name(fd, (char *)arg); return 0; /* GET_NAME */
        case 3: return (int)syscall(__NR_ftruncate, fd, (long)(size_t)arg) < 0 ? -1 : 0;   /* SET_SIZE */
        case 4: { struct stat st; if (fstat(fd, &st) < 0) return -1; return (int)st.st_size; }   /* GET_SIZE */
        case 5: return set_prot(fd, (unsigned long)(size_t)arg);   /* SET_PROT_MASK */
        case 6: return get_prot(fd);                        /* GET_PROT_MASK */
        case 7: return 0;                                   /* PIN */
        case 8: return 0;                                   /* UNPIN */
        case 9: return 0;                                   /* GET_PIN_STATUS: ASHMEM_IS_PINNED */
        case 10: return 0;                                  /* PURGE_ALL_CACHES */
        default: errno = ENOTTY; return -1;
        }
    }
    return (int)syscall(__NR_ioctl, fd, req, arg);
}

/*
 * Linux 3.0.35 ext3 (PW2 / PW3) has no fallocate() support (returns EOPNOTSUPP / ENOTSUP).
 * Android 7.1's PackageInstallerSession calls Os.posix_fallocate() for every APK install
 * (pm install / cmd package install -S), failing with "posix_fallocate failed: ENOTSUP".
 * Fall back to ftruncate64() when extending the file so APK installs work seamlessly on ext3.
 */
static int vd_falloc_fallback(int fd, int64_t offset, int64_t len)
{
    if (offset < 0 || len <= 0) return EINVAL;
    int64_t end = offset + len;
    if (end < offset) return EFBIG;
    struct stat64 st;
    if (fstat64(fd, &st) < 0) return errno;
    if (end > st.st_size) {
        if (ftruncate64(fd, (off64_t)end) < 0) return errno;
    }
    return 0;
}

int posix_fallocate(int fd, off_t offset, off_t len)
{
    static int (*real_fn)(int, off_t, off_t);
    if (!real_fn) real_fn = (int (*)(int, off_t, off_t))dlsym(RTLD_NEXT, "posix_fallocate");
    int rc = real_fn ? real_fn(fd, offset, len) : ENOSYS;
    if (rc == EOPNOTSUPP || rc == ENOTSUP || rc == ENOSYS)
        return vd_falloc_fallback(fd, (int64_t)offset, (int64_t)len);
    return rc;
}

int posix_fallocate64(int fd, off64_t offset, off64_t len)
{
    static int (*real_fn)(int, off64_t, off64_t);
    if (!real_fn) real_fn = (int (*)(int, off64_t, off64_t))dlsym(RTLD_NEXT, "posix_fallocate64");
    int rc = real_fn ? real_fn(fd, offset, len) : ENOSYS;
    if (rc == EOPNOTSUPP || rc == ENOTSUP || rc == ENOSYS)
        return vd_falloc_fallback(fd, (int64_t)offset, (int64_t)len);
    return rc;
}

int fallocate(int fd, int mode, off_t offset, off_t len)
{
    static int (*real_fn)(int, int, off_t, off_t);
    if (!real_fn) real_fn = (int (*)(int, int, off_t, off_t))dlsym(RTLD_NEXT, "fallocate");
    int rc = real_fn ? real_fn(fd, mode, offset, len) : (errno = ENOSYS, -1);
    if (rc < 0 && mode == 0 && (errno == EOPNOTSUPP || errno == ENOTSUP || errno == ENOSYS)) {
        int e = vd_falloc_fallback(fd, (int64_t)offset, (int64_t)len);
        if (e == 0) return 0;
        errno = e;
        return -1;
    }
    return rc;
}

int fallocate64(int fd, int mode, off64_t offset, off64_t len)
{
    static int (*real_fn)(int, int, off64_t, off64_t);
    if (!real_fn) real_fn = (int (*)(int, int, off64_t, off64_t))dlsym(RTLD_NEXT, "fallocate64");
    int rc = real_fn ? real_fn(fd, mode, offset, len) : (errno = ENOSYS, -1);
    if (rc < 0 && mode == 0 && (errno == EOPNOTSUPP || errno == ENOTSUP || errno == ENOSYS)) {
        int e = vd_falloc_fallback(fd, (int64_t)offset, (int64_t)len);
        if (e == 0) return 0;
        errno = e;
        return -1;
    }
    return rc;
}
/*
 * Selective async fsync (inspired by libeatmydata).
 * Mode file /dev/kfb/fastio (host KFB_FASTIO):
 *   absent  (KFB_FASTIO=0) every fsync / fdatasync / syncfs is real.
 *   "1"/empty (KFB_FASTIO=1, default, the compromise) fsync / fdatasync return 0 at once ONLY for files that are cheap to
 *           lose (caches, temp, logs, dex/oat output, crash dumps; see vd_fsync_lowvalue). Databases (sqlite / leveldb
 *           files, -journal / -wal / -shm), settings and package state (/data/system*, /data/misc, /data/app), shared_prefs
 *           and everything not on the list keep the real fsync. syncfs() stays real. A path that cannot be resolved
 *           is treated as important.
 *   "2"     (KFB_FASTIO=2, old behaviour) everything is a no-op, the host syncs before sleep/stop/shutdown.
 * The host mounts with commit=60 either way. VDSHIM_FASTIO_FLAG overrides the flag path (tests, no 10 s cache);
 * VDSHIM_DATA_ROOT overrides "/data" for the root-relative rules (tests only).
 */
static const char *g_fastio_flag_path = NULL;
static const char *g_telblock_flag_path = NULL;
static const char *g_data_root = "/data";

/* VDSHIM-POLICY-BEGIN (pure functions, extracted by tests/fsync-policy-test.sh) */
static int vd_endswith(const char *s, size_t n, const char *suf)
{
    size_t m = strlen(suf);
    return n >= m && memcmp(s + n - m, suf, m) == 0;
}

static int vd_startswith(const char *s, const char *pfx)
{
    return strncmp(s, pfx, strlen(pfx)) == 0;
}

static int vd_ci_eq(const char *a, const char *b, size_t n)
{
    for (size_t i = 0; i < n; i++) {
        unsigned char ca = (unsigned char)a[i], cb = (unsigned char)b[i];
        if (ca >= 'A' && ca <= 'Z') ca += 32;
        if (cb >= 'A' && cb <= 'Z') cb += 32;
        if (ca != cb) return 0;
    }
    return 1;
}

/* Process role for non-transient cmdlines: 2 = WeRead, 1 = other user/reader app, 0 = system/native/test. */
static int vd_proc_role_for_cmd(const char *buf)
{
    if (!buf || !buf[0]) return 0;
    if (!strncmp(buf, "com.tencent.weread", 18)) return 2;
    if (buf[0] == '/' || buf[0] == '.' || !strchr(buf, '.')) return 0;
    if (!strncmp(buf, "com.android.", 12) || !strncmp(buf, "com.veradroid.", 14) ||
        !strncmp(buf, "android.", 8) || !strncmp(buf, "com.google.android.", 19))
        return 0;
    return 1;
}

/* 1 = telemetry / crash-report domain to block for reader apps, 0 = allow. */
static int vd_is_blocked_tel_host(const char *node)
{
    static const char *const blocked[] = {
        /* WeRead / Tencent telemetry, BusReport, RMonitor, RDelivery (never content/auth/dict) */
        "bugly.qq.com", "bugly.qcloud.com", "astat.bugly.cros.wr.pvp.net",
        "android.rqd.qq.com", "tpns.tencent.com", "beacon.qq.com",
        "monitor.uu.qq.com", "rmonitor.qq.com", "h.trace.qq.com",
        "oss.weread.qq.com", "rdelivery.qq.com", "rconfig.qq.com",
        /* Third-party reader SDK telemetry / analytics / crash reporting */
        "umeng.com", "umengcloud.com", "tenddata.com", "cpatrk.net",
        "sensorsdata.cn", "applog.snssdk.com", "log.snssdk.com",
        "mon.snssdk.com", "monsetting.toutiao.com",
        "toblog.ctobsnssdk.com", "tobapplog.ctobsnssdk.com",
        "tracking.miui.com", "app-measurement.com",
        "firebase-settings.crashlytics.com", "crashlyticsreports-pa.googleapis.com"
    };
    if (!node || !node[0]) return 0;
    size_t nlen = strlen(node);
    while (nlen > 0 && node[nlen - 1] == '.') nlen--;
    for (size_t i = 0; i < sizeof(blocked) / sizeof(blocked[0]); i++) {
        size_t blen = strlen(blocked[i]);
        if (nlen == blen && vd_ci_eq(node, blocked[i], blen)) return 1;
        if (nlen > blen && node[nlen - blen - 1] == '.' &&
            vd_ci_eq(node + nlen - blen, blocked[i], blen)) return 1;
    }
    return 0;
}

/* Target nice for background telemetry / log-flush threads inside WeRead; 999 = leave untouched. */
static int vd_match_demote_nice(const char *comm)
{
    if (!comm || !comm[0]) return 999;
    if (!strcmp(comm, "Profile Saver")) return 15;
    if (!strcmp(comm, "autoflush") || vd_startswith(comm, "Bugly") ||
        vd_startswith(comm, "WRTimeReport") || vd_startswith(comm, "RMonitor"))
        return 19;
    return 999;
}

/* 1 = the fsync may be skipped (cache / temp / log / regenerable file), 0 = keep it real.
   path is a resolved absolute path (a trailing " (deleted)" is ignored); root is the Android data root ("/data").
   Order: not-a-file -> data files -> app/system state -> known scratch locations -> default real. */
static int vd_fsync_lowvalue(const char *path, const char *root)
{
    char p[512];
    size_t n, k, rl;
    const char *rel = NULL, *base;
    if (!path || !path[0]) return 0;
    if (path[0] != '/' || vd_startswith(path, "/dev/")) return 0;   /* pipe, socket, anon inode, /dev devices: keep real */
    if (vd_startswith(path, "/memfd:") || vd_startswith(path, "/proc/") || vd_startswith(path, "/sys/")) return 1;
    n = strlen(path);
    if (n > 10 && memcmp(path + n - 10, " (deleted)", 10) == 0) n -= 10;
    k = n < sizeof(p) - 1 ? n : sizeof(p) - 1;
    memcpy(p, path, k); p[k] = 0;
    /* database style files: always real, wherever they live (sqlite, leveldb, realm) */
    {
        static const char *const sfx[] = { ".db", "-journal", "-wal", "-shm", ".sqlite", ".sqlite3", ".ldb", ".realm", ".bak", NULL };
        for (int i = 0; sfx[i]; i++) if (vd_endswith(p, k, sfx[i])) return 0;
        base = p + k;
        while (base > p && base[-1] != '/') base--;
        if (vd_startswith(base, "MANIFEST-") || strcmp(base, "CURRENT") == 0) return 0;
        /* ".log" may be a leveldb / rocksdb write-ahead log: only plain log directories are skipped */
        if (vd_endswith(p, k, ".log") && !strstr(p, "/log/") && !strstr(p, "/logs/")) return 0;
    }
    if (strstr(p, "/databases/") || strstr(p, "/shared_prefs/") || strstr(p, "/no_backup/") || strstr(p, "/app_webview/")) return 0;
    rl = strlen(root);
    if (strncmp(p, root, rl) == 0 && p[rl] == '/') rel = p + rl;
    if (rel) {
        static const char *const keep[] = { "/system/", "/system_ce/", "/system_de/", "/misc/", "/app/", "/property/",
                                            "/backup/", "/app-private/", "/vendor/", NULL };
        static const char *const low[] = { "/dalvik-cache/", "/local/tmp/", "/anr/", "/tombstones/", "/tmp/", "/log/",
                                           "/system/dropbox/", "/misc/logd/", NULL };
        for (int i = 0; low[i]; i++) if (vd_startswith(rel, low[i])) return 1;
        if (vd_startswith(rel, "/app/") && strstr(rel, "/oat/")) return 1;
        for (int i = 0; keep[i]; i++) if (vd_startswith(rel, keep[i])) return 0;
    } else if (vd_startswith(p, "/cache/") || vd_startswith(p, "/tmp/") || vd_startswith(p, "/mnt/shm/")) {
        return 1;
    }
    /* scratch directories inside app private dirs and the emulated storage */
    {
        const char *c = rel ? rel : p;   /* below the data root only, so a root that itself lives in /tmp does not match */
        if (strstr(c, "/cache/") || strstr(c, "/code_cache/") || strstr(c, "/tmp/") || strstr(c, "/temp/") ||
            strstr(c, "/logs/") || strstr(c, "/log/")) return 1;
    }
    return 0;
}
/* VDSHIM-POLICY-END */

#ifndef VDSHIM_POLICY_ONLY
#define FASTIO_OFF 0
#define FASTIO_SELECTIVE 1
#define FASTIO_ALL 2

struct vd_dirent64 {
    uint64_t d_ino;
    int64_t  d_off;
    unsigned short d_reclen;
    unsigned char d_type;
    char d_name[256];
};

static volatile int g_wr_checked = 0;
static volatile int g_wr_proc = 0;
static volatile long g_thr_last_sec = -100;

__attribute__((constructor))
static void vdshim_init(void)
{
    const char *env = getenv("VDSHIM_FASTIO_FLAG");
    g_fastio_flag_path = (env && env[0]) ? env : NULL;
    env = getenv("VDSHIM_TELBLOCK_FLAG");
    g_telblock_flag_path = (env && env[0]) ? env : NULL;
    env = getenv("VDSHIM_DATA_ROOT");
    if (env && env[0] == '/') g_data_root = env;
}

static long vd_mono_sec(void)
{
    struct timespec ts;
    return (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) ? (long)ts.tv_sec : 0;
}

static int vd_read_flag_char(const char *path, char *out)
{
    char c = 0;
    int fd = (int)syscall(__NR_openat, AT_FDCWD, path, O_RDONLY | 02000000 /* O_CLOEXEC */, 0);
    if (fd < 0) return -1;
    if ((int)syscall(__NR_read, fd, &c, 1) <= 0) c = 0;
    syscall(__NR_close, fd);
    if (out) *out = c;
    return 0;
}

static int fastio_read_mode(const char *path)
{
    char c = 0;
    if (vd_read_flag_char(path, &c) < 0) return FASTIO_OFF;
    return c == '2' ? FASTIO_ALL : FASTIO_SELECTIVE;
}

static int telblock_read_flag(const char *path)
{
    char c = 0;
    if (vd_read_flag_char(path, &c) < 0) return 0;
    return c != '0';
}

struct vd_flag_cache {
    volatile long last_sec;
    volatile int value;
};

static int vd_cached_eval(struct vd_flag_cache *fc, int (*fn)(const char *), const char *arg)
{
    long now = vd_mono_sec();
    if (fc->last_sec == -100 || now - fc->last_sec >= 10 || now < fc->last_sec) {
        fc->value = fn(arg);
        fc->last_sec = now;
    }
    return fc->value;
}

static int telblock_default_probe(const char *path)
{
    return ((int)syscall(__NR_faccessat, AT_FDCWD, path, F_OK, 0) == 0) ? 0 : 1;
}

static int fastio_mode(void)
{
    static struct vd_flag_cache cache = { -100, 0 };
    int saved = errno;
    int m = g_fastio_flag_path ? fastio_read_mode(g_fastio_flag_path)
                               : vd_cached_eval(&cache, fastio_read_mode, "/dev/kfb/fastio");
    errno = saved;
    return m;
}

/* Telemetry block + thread demotion: default ON unless /dev/kfb/notelblock exists (or VDSHIM_TELBLOCK_FLAG is '0'/absent). */
static int telblock_enabled(void)
{
    static struct vd_flag_cache cache = { -100, 1 };
    int saved = errno;
    int on = g_telblock_flag_path ? telblock_read_flag(g_telblock_flag_path)
                                  : vd_cached_eval(&cache, telblock_default_probe, "/dev/kfb/notelblock");
    errno = saved;
    return on;
}

static int vd_proc_role(void)
{
    if (__atomic_load_n(&g_wr_checked, __ATOMIC_ACQUIRE))
        return __atomic_load_n(&g_wr_proc, __ATOMIC_RELAXED);
    int saved = errno;
    char buf[64];
    int role = 0;
    if (read_self_cmdline(buf, sizeof(buf))) {
        if (is_zygote_cmd(buf)) {
            errno = saved;
            return 0;
        }
        role = vd_proc_role_for_cmd(buf);
        __atomic_store_n(&g_wr_proc, role, __ATOMIC_RELAXED);
        __atomic_store_n(&g_wr_checked, 1, __ATOMIC_RELEASE);
    }
    errno = saved;
    return role;
}

static int vd_parse_tid(const char *name)
{
    if (!name || !name[0]) return -1;
    int v = 0, len = 0;
    for (int i = 0; name[i]; i++) {
        if (++len > 9 || name[i] < '0' || name[i] > '9') return -1;
        v = v * 10 + (name[i] - '0');
    }
    return v > 0 ? v : -1;
}

static int vd_read_tid_comm(int tid, char *comm, size_t cap)
{
    if (tid <= 0 || !comm || cap < 2) return 0;
    char path[48];
    snprintf(path, sizeof(path), "/proc/self/task/%d/comm", tid);
    int cfd = (int)syscall(__NR_openat, AT_FDCWD, path, O_RDONLY | VD_O_LARGEFILE, 0);
    if (cfd < 0) return 0;
    ssize_t r = (ssize_t)syscall(__NR_read, cfd, comm, cap - 1);
    syscall(__NR_close, cfd);
    if (r <= 0) return 0;
    comm[r] = 0;
    if (comm[r - 1] == '\n') comm[r - 1] = 0;
    return 1;
}

static int vd_real_setpriority(int which, int who, int prio)
{
    static int (*real_fn)(int, int, int);
    if (!real_fn) real_fn = (int (*)(int, int, int))dlsym(RTLD_NEXT, "setpriority");
    if (real_fn) return real_fn(which, who, prio);
    errno = ENOSYS;
    return -1;
}

#ifdef __GLIBC__
int setpriority(__priority_which_t which, id_t who, int prio)
#else
int setpriority(int which, int who, int prio)
#endif
{
    if ((int)which == PRIO_PROCESS && vd_proc_role() > 0 && telblock_enabled()) {
        int saved = errno;
        vd_weread_tick();
        int tid = (who == 0) ? (int)syscall(__NR_gettid) : (int)who;
        char comm[32];
        if (vd_read_tid_comm(tid, comm, sizeof(comm))) {
            int target = vd_match_demote_nice(comm);
            if (target != 999 && prio < target) prio = target;
        }
        errno = saved;
    }
    return vd_real_setpriority((int)which, (int)who, prio);
}

static void vd_weread_tick(void)
{
    if (vd_proc_role() <= 0 || !telblock_enabled()) return;
    int saved = errno;
    long now = vd_mono_sec();
    long prev = __atomic_load_n(&g_thr_last_sec, __ATOMIC_RELAXED);
    if (prev == -100 || now - prev >= 5 || now < prev) {
        if (__sync_bool_compare_and_swap(&g_thr_last_sec, prev, now)) {
            int dfd = (int)syscall(__NR_openat, AT_FDCWD, "/proc/self/task", O_RDONLY | O_DIRECTORY | O_CLOEXEC, 0);
            if (dfd >= 0) {
                char dbuf[1024] __attribute__((aligned(8)));
                for (;;) {
                    int nread = (int)syscall(__NR_getdents64, dfd, dbuf, sizeof(dbuf));
                    if (nread <= 0) break;
                    int pos = 0;
                    while (pos + 19 <= nread) {
                        struct vd_dirent64 *d = (struct vd_dirent64 *)(dbuf + pos);
                        if (d->d_reclen < 19 || pos + (int)d->d_reclen > nread) break;
                        int tid = vd_parse_tid(d->d_name);
                        if (tid > 0) {
                            char comm[32];
                            if (vd_read_tid_comm(tid, comm, sizeof(comm))) {
                                int target = vd_match_demote_nice(comm);
                                if (target != 999) vd_real_setpriority(PRIO_PROCESS, tid, target);
                            }
                        }
                        pos += d->d_reclen;
                    }
                }
                syscall(__NR_close, dfd);
            }
        }
    }
    errno = saved;
}

static int vd_tel_dns_block(const char *node)
{
    if (vd_proc_role() <= 0 || !telblock_enabled()) return 0;
    vd_weread_tick();
    return vd_is_blocked_tel_host(node);
}

int getaddrinfo(const char *node, const char *service, const struct addrinfo *hints, struct addrinfo **res)
{
    if (vd_tel_dns_block(node)) return EAI_NONAME;
    static int (*real_fn)(const char *, const char *, const struct addrinfo *, struct addrinfo **);
    if (!real_fn) real_fn = (int (*)(const char *, const char *, const struct addrinfo *, struct addrinfo **))dlsym(RTLD_NEXT, "getaddrinfo");
    if (real_fn) return real_fn(node, service, hints, res);
    return EAI_NONAME;
}

int android_getaddrinfofornet(const char *hostname, const char *servname, const struct addrinfo *hints,
                              unsigned netid, unsigned mark, struct addrinfo **res)
{
    if (vd_tel_dns_block(hostname)) return EAI_NONAME;
    static int (*real_fn)(const char *, const char *, const struct addrinfo *, unsigned, unsigned, struct addrinfo **);
    if (!real_fn) real_fn = (int (*)(const char *, const char *, const struct addrinfo *, unsigned, unsigned, struct addrinfo **))dlsym(RTLD_NEXT, "android_getaddrinfofornet");
    if (real_fn) return real_fn(hostname, servname, hints, netid, mark, res);
    return EAI_NONAME;
}

static int fastio_check_fd(int fd)
{
    int saved = errno;
    if (fd < 0 || (int)syscall(__NR_fcntl, fd, F_GETFD) < 0) {
        errno = EBADF;
        return -1;
    }
    errno = saved;
    return 0;
}

/* selective mode: 1 = skip (valid fd on a low-value file), 0 = do the real call; bad fds fall through to the real call
   so it reports EBADF itself. A path that cannot be read counts as important. */
static int fastio_skip_fd(int fd)
{
    char link[32], path[512];
    int saved = errno, i = 0, v, r, skip = 0;
    static const char pfx[] = "/proc/self/fd/";
    if (fd < 0) return 0;
    for (; pfx[i]; i++) link[i] = pfx[i];
    { char d[12]; int nd = 0; v = fd; do { d[nd++] = (char)('0' + v % 10); v /= 10; } while (v); while (nd) link[i++] = d[--nd]; }
    link[i] = 0;
    r = (int)syscall(__NR_readlinkat, AT_FDCWD, link, path, sizeof(path) - 1);
    if (r > 0) { path[r] = 0; skip = vd_fsync_lowvalue(path, g_data_root); }
    errno = saved;
    return skip;
}

int fsync(int fd)
{
    vd_weread_tick();
    int m = fastio_mode();
    if (m == FASTIO_ALL) return fastio_check_fd(fd);
    if (m == FASTIO_SELECTIVE && fastio_skip_fd(fd)) return fastio_check_fd(fd);
    static int (*real_fn)(int);
    if (!real_fn) real_fn = (int (*)(int))dlsym(RTLD_NEXT, "fsync");
    if (real_fn) return real_fn(fd);
    return (int)syscall(__NR_fsync, fd);
}

int fdatasync(int fd)
{
    vd_weread_tick();
    int m = fastio_mode();
    if (m == FASTIO_ALL) return fastio_check_fd(fd);
    if (m == FASTIO_SELECTIVE && fastio_skip_fd(fd)) return fastio_check_fd(fd);
    static int (*real_fn)(int);
    if (!real_fn) real_fn = (int (*)(int))dlsym(RTLD_NEXT, "fdatasync");
    if (real_fn) return real_fn(fd);
    return (int)syscall(__NR_fdatasync, fd);
}

int syncfs(int fd)
{
    if (fastio_mode() == FASTIO_ALL) return fastio_check_fd(fd);   /* selective mode: syncfs is rare and stays real */
    static int (*real_fn)(int);
    if (!real_fn) real_fn = (int (*)(int))dlsym(RTLD_NEXT, "syncfs");
    if (real_fn) return real_fn(fd);
#ifdef __NR_syncfs
    return (int)syscall(__NR_syncfs, fd);
#else
    errno = ENOSYS;
    return -1;
#endif
}
#endif /* VDSHIM_POLICY_ONLY */
