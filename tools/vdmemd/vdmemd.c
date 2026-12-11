/* SPDX-License-Identifier: GPL-3.0-or-later
 *
 * vdmemd - VeraDroid lightweight cross-kernel C memory & process guardian
 *
 * Zero-fork 250ms loop directly reading /proc/meminfo, /proc/vmstat and /proc/<pid> entries:
 *   1. Foreground boost: setpriority(PRIO_PROCESS, tid, -5) for main thread & RenderThread
 *      of foreground Android app when original nice is in [0, 2], restoring original nice on bg
 *   2. Background freeze: SIGSTOP eligible cached (oom_score_adj >= 900) background 3rd-party
 *      apps after grace period (0% CPU), instant SIGCONT thaw on fg/protected or SIGTERM/SIGINT
 *   3. Thrashing deadlock guard: when available RAM < emergency threshold and pgmajfault
 *      spikes, SIGKILL the single highest oom_score_adj (>= 500) cached background app
 *
 * Strictly scoped to Android container processes (uid >= 10000 + container ns/root match).
 * Compatible with Linux 2.6.32 / 3.0.35 / 4.1.15 / 4.9 / 5.x as a static ARM32 binary.
 */

#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <sched.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>
#ifdef __linux__
#include <poll.h>
#include <sys/inotify.h>
#endif

#define MAX_PROCS           256
#define MAX_EXCLUDES        64
#define MAX_PKG_LEN         128
#define MAX_BOOSTED_TIDS    8
#define PROC_BUF_SZ         4096
#define FREEZE_MIN_ADJ      900    /* CACHED_APP_MIN_ADJ: never freeze perceptible/service apps */
#define IDLE_SCHED_MIN_ADJ  900    /* CACHED_APP_MIN_ADJ: demote only cached bg 3rd-party to SCHED_IDLE + IOPRIO_CLASS_IDLE. 700-899 (previous app, service B) has binder threads system_server calls synchronously: starved by SCHED_IDLE they end in ANR / Watchdog (audit r108 #9) */
#define PARASITE_MIN_ADJ    900    /* only cached subprocesses are hunted: visible / perceptible / foreground-service ones (adj 100-899) carry real work such as a download in a ":channel" process (audit r108 #8) */
#define PARASITE_MAX_KILLS  2      /* the same subprocess killed this often came back each time (START_STICKY): stop, the respawn costs more than it saves */
#define TOUCH_SPRINT_MS     600    /* 600ms zero-interference page-turn sprint window */
#define COMPACT_IDLE_MS     5000   /* reading-idle gap before async compact_memory */
#define COMPACT_COOLDOWN_MS 180000 /* at most once every 180s */

#ifndef SCHED_OTHER
#define SCHED_OTHER 0
#endif
#ifndef SCHED_IDLE
#define SCHED_IDLE 5
#endif

#ifndef IOPRIO_WHO_PROCESS
#define IOPRIO_WHO_PROCESS 1
#endif
#ifndef IOPRIO_CLASS_SHIFT
#define IOPRIO_CLASS_SHIFT 13
#endif
#ifndef IOPRIO_CLASS_BE
#define IOPRIO_CLASS_BE 2
#endif
#ifndef IOPRIO_CLASS_IDLE
#define IOPRIO_CLASS_IDLE 3
#endif
#ifndef IOPRIO_PRIO_VALUE
#define IOPRIO_PRIO_VALUE(cl, data) (((cl) << IOPRIO_CLASS_SHIFT) | (data))
#endif

#ifndef SYS_ioprio_set
# ifdef __NR_ioprio_set
#  define SYS_ioprio_set __NR_ioprio_set
# elif defined(__arm__)
#  define SYS_ioprio_set 314
# endif
#endif

#ifndef vd_kill
#define vd_kill kill
#endif
#ifndef vd_getpriority
#define vd_getpriority getpriority
#endif
#ifndef vd_setpriority
#define vd_setpriority setpriority
#endif
#ifndef vd_sched_setscheduler
#define vd_sched_setscheduler sched_setscheduler
#endif
#ifndef vd_ioprio_set
static int vd_ioprio_set_sys(int which, int who, int ioprio)
{
#ifdef SYS_ioprio_set
    return (int)syscall(SYS_ioprio_set, which, who, ioprio);
#else
    (void)which; (void)who; (void)ioprio;
    errno = ENOSYS;
    return -1;
#endif
}
#define vd_ioprio_set vd_ioprio_set_sys
#endif
#ifndef vd_fadvise
#ifdef POSIX_FADV_DONTNEED
#define vd_fadvise(fd) posix_fadvise((fd), 0, 0, POSIX_FADV_DONTNEED)
#else
#define vd_fadvise(fd) ((void)(fd), 0)
#endif
#endif
#ifndef vd_fadvise_willneed
#ifdef POSIX_FADV_WILLNEED
#define vd_fadvise_willneed(fd) posix_fadvise((fd), 0, 0, POSIX_FADV_WILLNEED)
#else
#define vd_fadvise_willneed(fd) ((void)(fd), 0)
#endif
#endif

typedef struct {
    pid_t tid;
    int orig_nice;
} BoostedTid;

typedef struct {
    pid_t pid;
    uint32_t seen_gen;
    int64_t first_seen_ms;
    int64_t bg_since_ms;
    int frozen;
    int idle_demoted;
    int boosted;
    int boosted_count;
    int64_t last_boost_ms;
    BoostedTid boosted_tids[MAX_BOOSTED_TIDS];
    int last_adj;
    int is_parasite;
    int kill_sent;
    char pkg[MAX_PKG_LEN];
    char cmdline[MAX_PKG_LEN];
} ProcEntry;

static const char *g_proc_root = "/proc";

static volatile sig_atomic_t g_stop = 0;

static ProcEntry g_procs[MAX_PROCS];
static int g_proc_count = 0;

static char g_excludes[MAX_EXCLUDES][MAX_PKG_LEN];
static int g_exclude_count = 0;

/* Configuration */
static char g_work_dir[256] = "/dev/shm/vd";
static char g_ctl_dir[256]  = "";
static int g_interval_ms    = 250;
static int g_grace_ms       = 10000;
static int g_freeze_enabled = 1;
static int g_parasite_enabled = 1;
static int g_parasite_min_age_ms = 15000;
static int g_parasite_cooldown_ms = 2000;
static int g_fadvise_interval_ms = 60000;
static const char *g_fadvise_dir = "/mnt/base-us/veradroid/logs";
static const char *g_touch_ts_path = "/dev/shm/veradroid/kfb/touch_ts";
static const char *g_compact_path = "/proc/sys/vm/compact_memory";
static int g_compact_disabled = 0;
static int g_last_tick_frozen = 0;
/* Battery (#134 / PR #72): adaptive tick & /proc scan backoff + Linux inotify sleep.
   Main loop only (unit tests call vdmemd_tick directly with g_adaptive = 0). */
#define ACTIVE_WINDOW_MS     3000
#define DEEP_IDLE_WINDOW_MS  15000
#define IDLE_TICK_MS         1500
#define DEEP_IDLE_TICK_MS    5000
#define DEEP_IDLE_HI_TICK_MS 8000
#define ACTIVE_SCAN_MS       2000
#define IDLE_SCAN_MS         8000
#define FROZEN_TICK_MS       5000
static int g_adaptive = 0;
static int g_adaptive_cli = -1;
static int64_t g_last_scan_ms = 0;
static int64_t g_last_pgmaj_ms = 0;
static int g_last_tick_active = 1;
static int g_last_tick_deep_idle = 0;
static int g_last_avail_mb = -1;
static char g_last_scan_fg[MAX_PKG_LEN];
static const volatile uint64_t *g_touch_ts_map = NULL;
static int64_t g_touch_ts_retry_ms = -10000;
static int64_t g_last_parasite_kill_ms = 0;

#define MAX_PARASITE_KEYS 48
static struct { char key[MAX_PKG_LEN]; int kills; } g_parasite_kills[MAX_PARASITE_KEYS];
static int g_parasite_key_count = 0;
static int parasite_kills_of(const char *key)
{
    for (int i = 0; i < g_parasite_key_count; i++)
        if (strcmp(g_parasite_kills[i].key, key) == 0)
            return g_parasite_kills[i].kills;
    return 0;
}
static void parasite_note_kill(const char *key)
{
    for (int i = 0; i < g_parasite_key_count; i++) {
        if (strcmp(g_parasite_kills[i].key, key) == 0) {
            g_parasite_kills[i].kills++;
            return;
        }
    }
    if (g_parasite_key_count >= MAX_PARASITE_KEYS)
        return;
    snprintf(g_parasite_kills[g_parasite_key_count].key, MAX_PKG_LEN, "%s", key);
    g_parasite_kills[g_parasite_key_count].kills = 1;
    g_parasite_key_count++;
}

/* State letter of /proc/<pid>/stat ('T' = stopped), 0 when it cannot be read */
static char proc_state_char(pid_t pid)
{
    char path[128], buf[512];
    snprintf(path, sizeof(path), "%s/%d/stat", g_proc_root, (int)pid);
    FILE *f = fopen(path, "r");
    if (!f)
        return 0;
    size_t n = fread(buf, 1, sizeof(buf) - 1, f);
    fclose(f);
    buf[n] = '\0';
    const char *rp = strrchr(buf, ')');
    if (!rp || rp[1] != ' ')
        return 0;
    return rp[2];
}
static int64_t g_last_fadvise_ms = 0;
static int64_t g_last_compact_ms = 0;
static int g_emer_mb        = 0;   /* 0 = auto (40MB for <=640MB, 64MB for >640MB) */
static int g_pgmaj_burst    = 32;
static int g_kill_cooldown_ms = 1500;
static int g_once           = 0;
static int g_verbose        = 0;

/* Container identification cache */
static pid_t g_init_pid = 0;
static int g_has_pidns  = 0;
static char g_init_pidns[64] = "";
static dev_t g_init_root_dev = 0;
static ino_t g_init_root_ino = 0;
static int g_has_root_id = 0;
static int g_core_libs_warmed = 0;

static void on_signal(int sig)
{
    (void)sig;
    g_stop = 1;
}

static int64_t mono_ms(void)
{
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0)
        return 0;
    return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000LL);
}

static ssize_t read_file_buf(const char *path, char *buf, size_t cap)
{
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0)
        return -1;
    ssize_t total = 0;
    while ((size_t)total < cap - 1) {
        ssize_t n = read(fd, buf + total, cap - 1 - (size_t)total);
        if (n < 0) {
            if (errno == EINTR)
                continue;
            close(fd);
            return -1;
        }
        if (n == 0)
            break;
        total += n;
    }
    close(fd);
    buf[total] = '\0';
    return total;
}

static void add_exclude_list(const char *csv)
{
    if (!csv || !*csv)
        return;
    const char *p = csv;
    while (*p && g_exclude_count < MAX_EXCLUDES) {
        while (*p == ',' || isspace((unsigned char)*p))
            p++;
        if (!*p)
            break;
        const char *q = p;
        while (*q && *q != ',' && !isspace((unsigned char)*q))
            q++;
        size_t len = (size_t)(q - p);
        if (len > 0 && len < MAX_PKG_LEN) {
            memcpy(g_excludes[g_exclude_count], p, len);
            g_excludes[g_exclude_count][len] = '\0';
            g_exclude_count++;
        }
        p = q;
    }
}

static int is_system_or_vd_pkg(const char *pkg)
{
    if (!pkg || !*pkg)
        return 1;
    if (strcmp(pkg, "com.veradroid.home") == 0 ||
        strcmp(pkg, "com.veradroid.ime") == 0 ||
        strncmp(pkg, "com.veradroid.", 14) == 0 ||
        strcmp(pkg, "android") == 0 ||
        strncmp(pkg, "com.android.", 12) == 0)
        return 1;
    return 0;
}

static int is_whitelisted_pkg(const char *pkg)
{
    if (is_system_or_vd_pkg(pkg))
        return 1;
    for (int i = 0; i < g_exclude_count; i++) {
        if (strcmp(pkg, g_excludes[i]) == 0)
            return 1;
    }
    return 0;
}

static int is_parasite_proc(const char *cmdline)
{
    static const char *const k_parasite_suffixes[] = {
        ":push",
        ":pushcore",
        ":pushservice",
        ":channel",
        ":ad",
        ":beacon",
        ":bugly",
        ":stat",
        ":wns",
        ":xg_vip",
        ":mipush",
        ":hms",
        ":tinker",
        ":report",
        ":daemon"
    };
    if (!cmdline || !*cmdline)
        return 0;
    const char *colon = strchr(cmdline, ':');
    if (!colon || colon == cmdline)
        return 0; /* strictly never kill main processes without ':' */

    char pkg[MAX_PKG_LEN];
    size_t plen = (size_t)(colon - cmdline);
    if (plen < 3 || plen >= sizeof(pkg))
        return 0;
    memcpy(pkg, cmdline, plen);
    pkg[plen] = '\0';

    if (is_whitelisted_pkg(pkg))
        return 0; /* strictly never kill com.veradroid.*, system, or excluded pkgs */

    for (size_t i = 0; i < sizeof(k_parasite_suffixes) / sizeof(k_parasite_suffixes[0]); i++) {
        if (strcasecmp(colon, k_parasite_suffixes[i]) == 0)
            return 1;
    }
    return 0;
}

static int evict_cold_log_cache(const char *dir_path)
{
    if (!dir_path || !*dir_path)
        return 0;
    DIR *d = opendir(dir_path);
    if (!d)
        return 0;
    int count = 0;
    struct dirent *de;
    while ((de = readdir(d)) != NULL) {
        if (de->d_name[0] == '.')
            continue;
        char fpath[512];
        int n = snprintf(fpath, sizeof(fpath), "%s/%s", dir_path, de->d_name);
        if (n <= 0 || (size_t)n >= sizeof(fpath))
            continue;
        int fd = open(fpath, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
        if (fd < 0)
            continue;
        struct stat st;
        if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 0) {
            (void)vd_fadvise(fd);
            count++;
        }
        close(fd);
    }
    closedir(d);
    return count;
}

static int warm_core_libs_once(int cur_total_mb)
{
    static const char *const k_core_libs[] = {
        "system/lib/libart.so",
        "system/lib/libskia.so",
        "system/lib/libhwui.so",
        "system/lib/libandroid_runtime.so"
    };
    if (g_core_libs_warmed)
        return 0;
    if (g_init_pid <= 1 || (!g_has_pidns && !g_has_root_id))
        return 0;
    if (cur_total_mb < 400) {
        if (cur_total_mb > 0)
            g_core_libs_warmed = 1; /* 256MB device: skip permanently to avoid RAM pressure */
        return 0;
    }
    g_core_libs_warmed = 1;
    int warmed = 0;
    for (size_t i = 0; i < sizeof(k_core_libs) / sizeof(k_core_libs[0]); i++) {
        char fpath[512];
        int n = snprintf(fpath, sizeof(fpath), "%s/%d/root/%s",
                         g_proc_root, (int)g_init_pid, k_core_libs[i]);
        if (n <= 0 || (size_t)n >= sizeof(fpath))
            continue;
        int fd = open(fpath, O_RDONLY | O_CLOEXEC);
        if (fd < 0)
            continue;
        (void)vd_fadvise_willneed(fd);
        close(fd);
        warmed++;
    }
    if (g_verbose && warmed > 0)
        fprintf(stderr, "vdmemd: warmed %d core libs (total=%dMB)\n", warmed, cur_total_mb);
    return warmed;
}

static void touch_ts_unmap(void)
{
    if (g_touch_ts_map) {
        (void)munmap((void *)g_touch_ts_map, sizeof(uint64_t));
        g_touch_ts_map = NULL;
    }
    g_touch_ts_retry_ms = -10000;
}

static int64_t read_touch_ts_ms(int64_t now)
{
    if (!g_touch_ts_path || !g_touch_ts_path[0])
        return 0;
    if (!g_touch_ts_map) {
        if (now - g_touch_ts_retry_ms < 2000)
            return 0;
        g_touch_ts_retry_ms = now;
        int fd = open(g_touch_ts_path, O_RDONLY | O_CLOEXEC);
        if (fd < 0)
            return 0;
        struct stat st;
        if (fstat(fd, &st) == 0 && st.st_size >= (off_t)sizeof(uint64_t)) {
            void *p = mmap(NULL, sizeof(uint64_t), PROT_READ, MAP_SHARED, fd, 0);
            if (p != MAP_FAILED)
                g_touch_ts_map = (const volatile uint64_t *)p;
        }
        close(fd);
        if (!g_touch_ts_map)
            return 0;
    }
    uint64_t a = *g_touch_ts_map;
    uint64_t b = *g_touch_ts_map;
    if (a != b)
        a = *g_touch_ts_map;
    return (int64_t)a;
}

static int trigger_compact_memory(void)
{
    if (g_compact_disabled || !g_compact_path || !g_compact_path[0])
        return -1;
    int fd = open(g_compact_path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) {
        if (errno == ENOENT || errno == EACCES || errno == EROFS)
            g_compact_disabled = 1;
        return -1;
    }
    ssize_t n = write(fd, "1\n", 2);
    close(fd);
    return (n == 2) ? 0 : -1;
}

static int read_meminfo(int *total_mb, int *avail_mb)
{
    char path[128];
    char buf[PROC_BUF_SZ];
    snprintf(path, sizeof(path), "%s/meminfo", g_proc_root);
    if (read_file_buf(path, buf, sizeof(buf)) <= 0)
        return -1;

    long mem_total = -1, mem_avail = -1, mem_free = 0, cached = 0, buffers = 0;
    char *p = buf;
    while (*p) {
        char *eol = strchr(p, '\n');
        if (eol)
            *eol = '\0';
        if (strncmp(p, "MemTotal:", 9) == 0) {
            mem_total = strtol(p + 9, NULL, 10);
        } else if (strncmp(p, "MemAvailable:", 13) == 0) {
            mem_avail = strtol(p + 13, NULL, 10);
        } else if (strncmp(p, "MemFree:", 8) == 0) {
            mem_free = strtol(p + 8, NULL, 10);
        } else if (strncmp(p, "Cached:", 7) == 0) {
            cached = strtol(p + 7, NULL, 10);
        } else if (strncmp(p, "Buffers:", 8) == 0) {
            buffers = strtol(p + 8, NULL, 10);
        }
        if (!eol)
            break;
        p = eol + 1;
    }

    if (mem_total <= 0)
        return -1;
    if (mem_avail < 0)
        mem_avail = mem_free + cached + buffers; /* Linux 3.0.35 fallback */

    *total_mb = (int)(mem_total / 1024);
    *avail_mb = (int)(mem_avail / 1024);
    return 0;
}

static int read_pgmajfault(uint64_t *out_val)
{
    char path[128];
    char buf[PROC_BUF_SZ * 2];
    snprintf(path, sizeof(path), "%s/vmstat", g_proc_root);
    ssize_t n = read_file_buf(path, buf, sizeof(buf));
    if (n <= 0)
        return -1;
    char *p = strstr(buf, "pgmajfault ");
    if (!p)
        return -1;
    *out_val = strtoull(p + 11, NULL, 10);
    return 0;
}

static int read_trim_line(const char *path, char *out, size_t cap)
{
    char buf[256];
    ssize_t n = read_file_buf(path, buf, sizeof(buf));
    if (n <= 0)
        return -1;
    char *s = buf;
    while (*s && isspace((unsigned char)*s))
        s++;
    char *e = s;
    while (*e && *e != '\n' && *e != '\r' && !isspace((unsigned char)*e))
        e++;
    size_t len = (size_t)(e - s);
    if (len == 0 || len >= cap)
        return -1;
    memcpy(out, s, len);
    out[len] = '\0';
    return 0;
}

static void stat_mtime_parts(const struct stat *st, time_t *sec, long *nsec)
{
    *sec = st->st_mtime;
#ifdef __APPLE__
    *nsec = st->st_mtimespec.tv_nsec;
#else
    *nsec = st->st_mtim.tv_nsec;
#endif
}

static void read_fg_pkg(char *out, size_t cap)
{
    char paths[4][320];
    int npaths = 0;

    out[0] = '\0';
    if (g_ctl_dir[0]) {
        snprintf(paths[npaths++], sizeof(paths[0]), "%s/fg", g_ctl_dir);
    }
    snprintf(paths[npaths++], sizeof(paths[0]), "%s/appprof.pkg", g_work_dir);
    if (g_ctl_dir[0]) {
        snprintf(paths[npaths++], sizeof(paths[0]), "%s/ctl/fg.pkg", g_ctl_dir);
        snprintf(paths[npaths++], sizeof(paths[0]), "%s/fg.pkg", g_ctl_dir);
    }

    int found = 0;
    time_t best_sec = 0;
    long best_nsec = -1;
    char best[MAX_PKG_LEN];
    best[0] = '\0';

    for (int i = 0; i < npaths; i++) {
        struct stat st;
        char tmp[MAX_PKG_LEN];
        if (stat(paths[i], &st) != 0)
            continue;
        if (read_trim_line(paths[i], tmp, sizeof(tmp)) != 0)
            continue;
        time_t sec = 0;
        long nsec = 0;
        stat_mtime_parts(&st, &sec, &nsec);
        if (!found || sec > best_sec || (sec == best_sec && nsec > best_nsec)) {
            found = 1;
            best_sec = sec;
            best_nsec = nsec;
            snprintf(best, sizeof(best), "%s", tmp);
        }
    }

    if (found) {
        if (strcmp(best, "home") == 0)
            snprintf(out, cap, "com.veradroid.home");
        else
            snprintf(out, cap, "%s", best);
    }
}

static int has_freeze_marker(void)
{
    char path[320];
    snprintf(path, sizeof(path), "%s/frozen", g_work_dir);
    if (access(path, F_OK) == 0)
        return 1;
    snprintf(path, sizeof(path), "%s/saver_frozen", g_work_dir);
    if (access(path, F_OK) == 0)
        return 1;
    snprintf(path, sizeof(path), "%s/idlefz", g_work_dir);
    if (access(path, F_OK) == 0)
        return 1;
    return 0;
}

static int android_is_frozen(void)
{
    if (has_freeze_marker()) return 1;
    char path[320];
    char buf[64];
    snprintf(path, sizeof(path), "%s/freezer/vd/freezer.state", g_work_dir);
    if (read_trim_line(path, buf, sizeof(buf)) == 0 && strcmp(buf, "FROZEN") == 0)
        return 1;
    snprintf(path, sizeof(path), "%s/freezer/vd/state", g_work_dir);
    if (read_trim_line(path, buf, sizeof(buf)) == 0 && strcmp(buf, "FROZEN") == 0)
        return 1;
    return 0;
}

static void refresh_container_id(void)
{
    char path[320];
    char buf[64];
    snprintf(path, sizeof(path), "%s/pid", g_work_dir);
    if (read_trim_line(path, buf, sizeof(buf)) != 0) {
        g_init_pid = 0;
        g_has_pidns = 0;
        g_has_root_id = 0;
        return;
    }
    pid_t ip = (pid_t)strtol(buf, NULL, 10);
    if (ip <= 1) {
        g_init_pid = 0;
        g_has_pidns = 0;
        g_has_root_id = 0;
        return;
    }
    if (ip == g_init_pid && (g_has_pidns || g_has_root_id)) {
        if (vd_kill(ip, 0) == 0)
            return;
    }

    g_init_pid = ip;
    g_has_pidns = 0;
    g_has_root_id = 0;

    snprintf(path, sizeof(path), "%s/%d/ns/pid", g_proc_root, (int)ip);
    ssize_t ln = readlink(path, g_init_pidns, sizeof(g_init_pidns) - 1);
    if (ln > 0) {
        g_init_pidns[ln] = '\0';
        g_has_pidns = 1;
        return;
    }

    struct stat st;
    snprintf(path, sizeof(path), "%s/%d/root", g_proc_root, (int)ip);
    if (stat(path, &st) == 0) {
        g_init_root_dev = st.st_dev;
        g_init_root_ino = st.st_ino;
        g_has_root_id = 1;
    }
}

static int pid_in_container(pid_t pid)
{
    char path[128];
    if (g_has_pidns) {
        char ns[64];
        snprintf(path, sizeof(path), "%s/%d/ns/pid", g_proc_root, (int)pid);
        ssize_t ln = readlink(path, ns, sizeof(ns) - 1);
        if (ln <= 0)
            return 0;
        ns[ln] = '\0';
        return strcmp(ns, g_init_pidns) == 0;
    }
    if (g_has_root_id) {
        struct stat st;
        snprintf(path, sizeof(path), "%s/%d/root", g_proc_root, (int)pid);
        if (stat(path, &st) != 0)
            return 0;
        return st.st_dev == g_init_root_dev && st.st_ino == g_init_root_ino;
    }
    return 0; /* fail-closed when container boundary cannot be verified */
}

static int read_proc_uid(pid_t pid, uid_t *out_uid)
{
    char path[128];
    char buf[1024];
    snprintf(path, sizeof(path), "%s/%d/status", g_proc_root, (int)pid);
    if (read_file_buf(path, buf, sizeof(buf)) <= 0)
        return -1;
    char *p = strstr(buf, "\nUid:");
    if (!p && strncmp(buf, "Uid:", 4) == 0)
        p = buf;
    else if (p)
        p++;
    else
        return -1;
    *out_uid = (uid_t)strtoul(p + 4, NULL, 10);
    return 0;
}

static int read_proc_oom_adj(pid_t pid, int *out_adj)
{
    char path[128];
    char buf[32];
    snprintf(path, sizeof(path), "%s/%d/oom_score_adj", g_proc_root, (int)pid);
    if (read_file_buf(path, buf, sizeof(buf)) <= 0)
        return -1;
    *out_adj = (int)strtol(buf, NULL, 10);
    return 0;
}

static int read_proc_cmdline_and_pkg(pid_t pid, char *cmdline, size_t cmd_cap,
                                     char *pkg, size_t pkg_cap)
{
    char path[128];
    char buf[256];
    snprintf(path, sizeof(path), "%s/%d/cmdline", g_proc_root, (int)pid);
    ssize_t n = read_file_buf(path, buf, sizeof(buf));
    if (n <= 0 || !buf[0])
        return -1;
    /* Read argv[0] for cmdline and strip ":subprocess" suffix for pkg */
    size_t ci = 0, pi = 0;
    int seen_colon = 0;
    int has_dot = 0;
    while (ci < (size_t)n && buf[ci] != '\0') {
        char c = buf[ci];
        if (c == '/' || isspace((unsigned char)c))
            return -1;
        if (ci < cmd_cap - 1)
            cmdline[ci] = c;
        if (c == ':') {
            seen_colon = 1;
        } else if (!seen_colon) {
            if (c == '.')
                has_dot = 1;
            if (pi < pkg_cap - 1)
                pkg[pi++] = c;
        }
        ci++;
    }
    cmdline[ci < cmd_cap ? ci : cmd_cap - 1] = '\0';
    pkg[pi] = '\0';
    return (pi >= 3 && has_dot) ? 0 : -1;
}

static int read_thread_comm(pid_t pid, pid_t tid, char *out, size_t cap)
{
    char path[128];
    char buf[64];
    snprintf(path, sizeof(path), "%s/%d/task/%d/comm", g_proc_root, (int)pid, (int)tid);
    ssize_t n = read_file_buf(path, buf, sizeof(buf));
    if (n <= 0)
        return -1;
    while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r'))
        buf[--n] = '\0';
    if (n == 0 || (size_t)n >= cap)
        return -1;
    memcpy(out, buf, (size_t)n + 1);
    return 0;
}

static void prune_dead_boosted_tids(ProcEntry *e)
{
    int w = 0;
    for (int i = 0; i < e->boosted_count; i++) {
        pid_t tid = e->boosted_tids[i].tid;
        char tpath[128];
        snprintf(tpath, sizeof(tpath), "%s/%d/task/%d", g_proc_root, (int)e->pid, (int)tid);
        if (tid == e->pid || access(tpath, F_OK) == 0) {
            if (w != i)
                e->boosted_tids[w] = e->boosted_tids[i];
            w++;
        }
    }
    e->boosted_count = w;
}

static void boost_single_tid(ProcEntry *e, pid_t tid)
{
    if (tid <= 0)
        return;
    for (int i = 0; i < e->boosted_count; i++) {
        if (e->boosted_tids[i].tid == tid) {
            errno = 0;
            int cur = vd_getpriority(PRIO_PROCESS, (id_t)tid);
            if (!(cur == -1 && errno != 0) && cur >= 0 && cur <= 2)
                (void)vd_setpriority(PRIO_PROCESS, (id_t)tid, -5);
            (void)vd_ioprio_set(IOPRIO_WHO_PROCESS, (int)tid,
                                IOPRIO_PRIO_VALUE(IOPRIO_CLASS_BE, 0));
            return;
        }
    }
    if (e->boosted_count >= MAX_BOOSTED_TIDS)
        prune_dead_boosted_tids(e);
    if (e->boosted_count >= MAX_BOOSTED_TIDS)
        return;
    errno = 0;
    int cur = vd_getpriority(PRIO_PROCESS, (id_t)tid);
    if (cur == -1 && errno != 0)
        return;
    if (cur >= 0 && cur <= 2) {
        if (vd_setpriority(PRIO_PROCESS, (id_t)tid, -5) == 0) {
            (void)vd_ioprio_set(IOPRIO_WHO_PROCESS, (int)tid,
                                IOPRIO_PRIO_VALUE(IOPRIO_CLASS_BE, 0));
            e->boosted_tids[e->boosted_count].tid = tid;
            e->boosted_tids[e->boosted_count].orig_nice = cur;
            e->boosted_count++;
        }
    }
}

static void set_proc_sched_io(pid_t pid, int policy, int ioprio)
{
    struct sched_param sp;
    memset(&sp, 0, sizeof(sp));
    sp.sched_priority = 0;

    int seen_self = 0;
    char tpath[128];
    snprintf(tpath, sizeof(tpath), "%s/%d/task", g_proc_root, (int)pid);
    DIR *td = opendir(tpath);
    if (td) {
        struct dirent *de;
        while ((de = readdir(td)) != NULL) {
            if (!isdigit((unsigned char)de->d_name[0]))
                continue;
            pid_t tid = (pid_t)strtol(de->d_name, NULL, 10);
            if (tid <= 0)
                continue;
            if (tid == pid)
                seen_self = 1;
            (void)vd_sched_setscheduler(tid, policy, &sp);
            (void)vd_ioprio_set(IOPRIO_WHO_PROCESS, (int)tid, ioprio);
        }
        closedir(td);
    }
    if (!seen_self) {
        (void)vd_sched_setscheduler(pid, policy, &sp);
        (void)vd_ioprio_set(IOPRIO_WHO_PROCESS, (int)pid, ioprio);
    }
}

static void demote_proc_idle(ProcEntry *e)
{
    if (e->idle_demoted)
        return;
    set_proc_sched_io(e->pid, SCHED_IDLE, IOPRIO_PRIO_VALUE(IOPRIO_CLASS_IDLE, 0));
    e->idle_demoted = 1;
    if (g_verbose)
        fprintf(stderr, "vdmemd: idle sched+io pid=%d pkg=%s adj=%d\n",
                (int)e->pid, e->pkg, e->last_adj);
}

static void restore_proc_idle(ProcEntry *e)
{
    if (!e->idle_demoted)
        return;
    set_proc_sched_io(e->pid, SCHED_OTHER, IOPRIO_PRIO_VALUE(IOPRIO_CLASS_BE, 4));
    e->idle_demoted = 0;
    if (g_verbose)
        fprintf(stderr, "vdmemd: restore sched+io pid=%d pkg=%s\n",
                (int)e->pid, e->pkg);
}

static void boost_proc_fg(ProcEntry *e)
{
    boost_single_tid(e, e->pid);

    char tpath[128];
    snprintf(tpath, sizeof(tpath), "%s/%d/task", g_proc_root, (int)e->pid);
    DIR *td = opendir(tpath);
    if (!td)
        return;
    struct dirent *de;
    while ((de = readdir(td)) != NULL) {
        if (!isdigit((unsigned char)de->d_name[0]))
            continue;
        pid_t tid = (pid_t)strtol(de->d_name, NULL, 10);
        if (tid <= 0 || tid == e->pid)
            continue;
        char comm[64];
        if (read_thread_comm(e->pid, tid, comm, sizeof(comm)) == 0 &&
            strcmp(comm, "RenderThread") == 0) {
            boost_single_tid(e, tid);
        }
    }
    closedir(td);
}

static void restore_proc_prio(ProcEntry *e)
{
    for (int i = 0; i < e->boosted_count; i++) {
        pid_t tid = e->boosted_tids[i].tid;
        char tpath[128];
        snprintf(tpath, sizeof(tpath), "%s/%d/task/%d", g_proc_root, (int)e->pid, (int)tid);
        if (tid == e->pid || access(tpath, F_OK) == 0) {
            (void)vd_setpriority(PRIO_PROCESS, (id_t)tid, e->boosted_tids[i].orig_nice);
            (void)vd_ioprio_set(IOPRIO_WHO_PROCESS, (int)tid,
                                IOPRIO_PRIO_VALUE(IOPRIO_CLASS_BE, 4));
        }
    }
    e->boosted_count = 0;
    e->boosted = 0;
}

static ProcEntry *find_or_add_proc(pid_t pid, const char *pkg, const char *cmdline,
                                   int64_t now, uint32_t gen)
{
    for (int i = 0; i < g_proc_count; i++) {
        if (g_procs[i].pid == pid) {
            if (strcmp(g_procs[i].cmdline, cmdline) != 0) {
                /* PID reused by a different package or subprocess */
                g_procs[i].first_seen_ms = now;
                g_procs[i].bg_since_ms = 0;
                g_procs[i].frozen = 0;
                g_procs[i].idle_demoted = 0;
                g_procs[i].boosted = 0;
                g_procs[i].boosted_count = 0;
                g_procs[i].last_boost_ms = 0;
                g_procs[i].is_parasite = 0;
                g_procs[i].kill_sent = 0;
                snprintf(g_procs[i].pkg, sizeof(g_procs[i].pkg), "%s", pkg);
                snprintf(g_procs[i].cmdline, sizeof(g_procs[i].cmdline), "%s", cmdline);
            } else if (g_procs[i].first_seen_ms == 0) {
                g_procs[i].first_seen_ms = now;
            }
            g_procs[i].seen_gen = gen;
            return &g_procs[i];
        }
    }
    if (g_proc_count >= MAX_PROCS)
        return NULL;
    ProcEntry *e = &g_procs[g_proc_count++];
    memset(e, 0, sizeof(*e));
    e->pid = pid;
    e->seen_gen = gen;
    e->first_seen_ms = now;
    snprintf(e->pkg, sizeof(e->pkg), "%s", pkg);
    snprintf(e->cmdline, sizeof(e->cmdline), "%s", cmdline);
    return e;
}

static void prune_dead_procs(uint32_t gen)
{
    int w = 0;
    for (int i = 0; i < g_proc_count; i++) {
        if (g_procs[i].seen_gen == gen) {
            if (w != i)
                g_procs[w] = g_procs[i];
            w++;
        }
    }
    g_proc_count = w;
}

static void thaw_all_frozen(void)
{
    int n = 0;
    for (int i = 0; i < g_proc_count; i++) {
        if (g_procs[i].frozen) {
            if (vd_kill(g_procs[i].pid, SIGCONT) == 0)
                n++;
            g_procs[i].frozen = 0;
        }
        if (g_procs[i].idle_demoted) {
            restore_proc_idle(&g_procs[i]);
        }
        if (g_procs[i].boosted || g_procs[i].boosted_count > 0) {
            restore_proc_prio(&g_procs[i]);
        }
    }
    if (g_verbose && n > 0)
        fprintf(stderr, "vdmemd: thawed %d frozen processes on exit\n", n);
}

static void usage(const char *prog)
{
    printf("Usage: %s [options]\n"
           "  -w, --work-dir <dir>    Work dir (default: $W or /dev/shm/vd)\n"
           "  -x, --ctl-dir <dir>     Ctl base dir for fg.pkg (default: $X)\n"
           "  -i, --interval <ms>     Loop interval in ms (default: 250)\n"
           "  -g, --grace <sec>       Background freeze grace seconds (default: 10)\n"
           "  -f, --freeze <0|1>      Enable background SIGSTOP freeze (default: 1)\n"
           "      --parasite <0|1>    Enable parasite subprocess hunter (default: 1)\n"
           "      --adaptive <0|1>    Enable adaptive tick backoff & inotify sleep (default: 1)\n"
           "      --touch-ts <path>   Shared touch timestamp file (default: /dev/shm/veradroid/kfb/touch_ts)\n"
           "  -m, --emer-mb <mb>      Emergency MemAvailable MB (default: auto 40/64)\n"
           "  -p, --pgmaj-burst <n>   pgmajfault delta trigger (default: 32)\n"
           "  -e, --exclude <pkgs>    Comma-separated extra whitelist packages\n"
           "  -1, --once              Run one iteration and exit\n"
           "  -v, --verbose           Verbose stderr logging\n"
           "  -h, --help              Show this help\n",
           prog);
}

static void vdmemd_tick(int64_t now, uint32_t gen, int total_mb,
                        uint64_t *prev_pgmaj, int *have_pgmaj, int64_t *last_kill_ms)
{
    (void)gen;
    if (android_is_frozen()) {
        g_last_tick_frozen = 1;
        return;
    }
    g_last_tick_frozen = 0;

    int cur_total_mb = total_mb, cur_avail_mb = 9999;
    (void)read_meminfo(&cur_total_mb, &cur_avail_mb);

    uint64_t cur_pgmaj = *prev_pgmaj;
    uint64_t pgmaj_delta = 0;
    if (read_pgmajfault(&cur_pgmaj) == 0) {
        if (*have_pgmaj && cur_pgmaj >= *prev_pgmaj)
            pgmaj_delta = cur_pgmaj - *prev_pgmaj;
        /* adaptive ticks: the burst threshold is per g_interval_ms, scale a longer gap down to it */
        if (g_adaptive && g_last_pgmaj_ms > 0 && now - g_last_pgmaj_ms > g_interval_ms && g_interval_ms > 0)
            pgmaj_delta = pgmaj_delta * (uint64_t)g_interval_ms / (uint64_t)(now - g_last_pgmaj_ms);
        g_last_pgmaj_ms = now;
        *prev_pgmaj = cur_pgmaj;
        *have_pgmaj = 1;
    }

    int64_t touch_ts = read_touch_ts_ms(now);
    int64_t touch_age = (touch_ts > 0 && now >= touch_ts) ? (now - touch_ts) : -1;
    int in_touch_sprint = (touch_age >= 0 && touch_age < TOUCH_SPRINT_MS);
    g_last_tick_active = (touch_age >= 0 && touch_age < ACTIVE_WINDOW_MS) || (cur_avail_mb < g_emer_mb + 16);
    int avail_delta = (g_last_avail_mb >= 0) ? abs(cur_avail_mb - g_last_avail_mb) : 0;
    g_last_avail_mb = cur_avail_mb;
    g_last_tick_deep_idle = (!g_last_tick_active &&
                             (touch_age < 0 || touch_age >= DEEP_IDLE_WINDOW_MS) &&
                             cur_avail_mb >= g_emer_mb + 32 && avail_delta < 8);

    char fg_pkg[MAX_PKG_LEN];
    fg_pkg[0] = '\0';
    int fg_is_third_party = 0;
    read_fg_pkg(fg_pkg, sizeof(fg_pkg));

    /* #134: avoid redundant /proc walks when fg is unchanged and RAM is healthy:
       cap active reading taps to ACTIVE_SCAN_MS (2s) when avail >= 2*emer, and idle to IDLE_SCAN_MS (8s).
       App switch (fg change) or low RAM scans immediately. */
    int skip_scan = 0;
    if (g_adaptive && !in_touch_sprint && g_last_scan_ms > 0 &&
        strcmp(fg_pkg, g_last_scan_fg) == 0 && cur_avail_mb >= g_emer_mb) {
        if (!g_last_tick_active) {
            if (now - g_last_scan_ms < IDLE_SCAN_MS)
                skip_scan = 1;
        } else if (cur_avail_mb >= g_emer_mb * 2 && now - g_last_scan_ms < ACTIVE_SCAN_MS) {
            skip_scan = 1;
        }
    }

    if (skip_scan) {
        /* nothing: the tracked list from the last scan stays; the thrashing guard below still runs */
    } else if (in_touch_sprint) {
        /* Even during touch sprint, immediately thaw/restore any tracked process matching fg_pkg
         * so rapid taps switching to a previously SIGSTOP'd app cannot leave it stuck in T state. */
        if (fg_pkg[0]) {
            for (int i = 0; i < g_proc_count; i++) {
                ProcEntry *e = &g_procs[i];
                if (strcmp(e->pkg, fg_pkg) != 0)
                    continue;
                e->bg_since_ms = 0;
                if (e->frozen) {
                    (void)vd_kill(e->pid, SIGCONT);
                    e->frozen = 0;
                    if (g_verbose)
                        fprintf(stderr, "vdmemd: thaw fg (sprint) pid=%d pkg=%s\n", (int)e->pid, e->pkg);
                }
                if (e->idle_demoted)
                    restore_proc_idle(e);
            }
        }
    } else {
        g_last_scan_ms = now;
        snprintf(g_last_scan_fg, sizeof(g_last_scan_fg), "%s", fg_pkg);
        refresh_container_id();
        (void)warm_core_libs_once(cur_total_mb);

        DIR *pd = opendir(g_proc_root);
        if (pd) {
            int pd_fd = dirfd(pd);
            int use_stat_uid = (pd_fd >= 0 && strcmp(g_proc_root, "/proc") == 0);
            struct dirent *de;
            while ((de = readdir(pd)) != NULL) {
                if (!isdigit((unsigned char)de->d_name[0]))
                    continue;
                /* Fast-skip host/kernel/system PIDs without opening /proc/<pid>/status + ns/pid on real /proc */
                if (use_stat_uid) {
                    struct stat st;
                    if (fstatat(pd_fd, de->d_name, &st, 0) != 0 || st.st_uid < 10000)
                        continue;
                }
                pid_t pid = (pid_t)strtol(de->d_name, NULL, 10);
                if (pid <= 1 || pid == getpid())
                    continue;

                uid_t uid = 0;
                if (read_proc_uid(pid, &uid) != 0 || uid < 10000)
                    continue;
                if (!pid_in_container(pid))
                    continue;

                char cmdline[MAX_PKG_LEN];
                char pkg[MAX_PKG_LEN];
                if (read_proc_cmdline_and_pkg(pid, cmdline, sizeof(cmdline), pkg, sizeof(pkg)) != 0)
                    continue;

                int adj = 0;
                if (read_proc_oom_adj(pid, &adj) != 0)
                    adj = 0;

                int parasite = is_parasite_proc(cmdline);

                ProcEntry *e = find_or_add_proc(pid, pkg, cmdline, now, gen);
                if (!e)
                    continue;
                e->last_adj = adj;
                e->is_parasite = parasite;
                /* signal-mode thaw (host: kill -CONT for the whole namespace) wakes what we froze: believe /proc, not our flag (audit r108 #9B) */
                if (e->frozen) {
                    char st = proc_state_char(pid);
                    if (st && st != 'T' && st != 't')
                        e->frozen = 0;
                }

                if (!parasite && fg_pkg[0] && strcmp(pkg, fg_pkg) == 0 && !is_system_or_vd_pkg(pkg))
                    fg_is_third_party = 1;

                /* A. Parasite subprocess hunter (strict suffix match, adj > 0, survived >= 15s, never fg pkg) */
                if (g_parasite_enabled && parasite && adj >= PARASITE_MIN_ADJ &&
                    parasite_kills_of(cmdline) < PARASITE_MAX_KILLS &&
                    !(fg_pkg[0] && strcmp(pkg, fg_pkg) == 0)) {
                    if (e->boosted || e->boosted_count > 0)
                        restore_proc_prio(e);
                    if (!e->kill_sent &&
                        e->first_seen_ms > 0 &&
                        (now - e->first_seen_ms) >= g_parasite_min_age_ms &&
                        (g_last_parasite_kill_ms == 0 ||
                         (now - g_last_parasite_kill_ms) >= g_parasite_cooldown_ms)) {
                        if (g_verbose)
                            fprintf(stderr, "vdmemd: parasite kill pid=%d cmd=%s adj=%d\n",
                                    (int)pid, cmdline, adj);
                        (void)vd_kill(pid, SIGKILL);
                        e->frozen = 0;
                        e->idle_demoted = 0;
                        e->kill_sent = 1;
                        g_last_parasite_kill_ms = now;
                        parasite_note_kill(cmdline);
                    }
                    continue;
                }

                int is_fg = (fg_pkg[0] && strcmp(pkg, fg_pkg) == 0) || (adj == 0);
                int is_whitelisted = is_whitelisted_pkg(pkg);
                int is_protected = is_fg || is_whitelisted || (adj < FREEZE_MIN_ADJ);

                if (is_fg) {
                    e->bg_since_ms = 0;
                    if (e->frozen) {
                        (void)vd_kill(pid, SIGCONT);
                        e->frozen = 0;
                        if (g_verbose)
                            fprintf(stderr, "vdmemd: thaw fg pid=%d pkg=%s\n", (int)pid, pkg);
                    }
                    if (e->idle_demoted)
                        restore_proc_idle(e);
                    if (!e->boosted ||
                        (e->boosted_count < 2 &&
                         (now - e->first_seen_ms) < 20000 &&
                         (now - e->last_boost_ms) >= 3000)) {
                        boost_proc_fg(e);
                        e->boosted = 1;
                        e->last_boost_ms = now;
                    }
                } else {
                    if (e->boosted || e->boosted_count > 0) {
                        restore_proc_prio(e);
                    }
                    if (!is_whitelisted && adj >= IDLE_SCHED_MIN_ADJ) {
                        if (!e->idle_demoted)
                            demote_proc_idle(e);
                    } else if (e->idle_demoted) {
                        restore_proc_idle(e);
                    }
                    if (is_protected) {
                        e->bg_since_ms = 0;
                        if (e->frozen) {
                            (void)vd_kill(pid, SIGCONT);
                            e->frozen = 0;
                            if (g_verbose)
                                fprintf(stderr, "vdmemd: thaw protected pid=%d pkg=%s adj=%d\n", (int)pid, pkg, adj);
                        }
                    } else if (g_freeze_enabled) {
                        if (e->bg_since_ms == 0) {
                            e->bg_since_ms = now;
                        } else if (!e->frozen && (now - e->bg_since_ms) >= g_grace_ms) {
                            if (vd_kill(pid, SIGSTOP) == 0) {
                                e->frozen = 1;
                                if (g_verbose)
                                    fprintf(stderr, "vdmemd: freeze bg pid=%d pkg=%s adj=%d\n", (int)pid, pkg, adj);
                            }
                        }
                    }
                }
            }
            closedir(pd);
        }
        prune_dead_procs(gen);

        /* B. 256MB (MemTotal < 400MB) single-task exclusive escort:
         * when foreground is a 3rd-party reading app, SIGKILL other cached (adj >= 900) 3rd-party bg apps. */
        if (cur_total_mb > 0 && cur_total_mb < 400 && fg_is_third_party) {
            for (int i = 0; i < g_proc_count; i++) {
                ProcEntry *e = &g_procs[i];
                if (e->kill_sent)
                    continue;
                if (e->last_adj < FREEZE_MIN_ADJ)
                    continue;
                if (fg_pkg[0] && strcmp(e->pkg, fg_pkg) == 0)
                    continue;
                if (is_whitelisted_pkg(e->pkg))
                    continue;
                if (g_verbose)
                    fprintf(stderr, "vdmemd: 256MB single-task kill pid=%d pkg=%s adj=%d fg=%s\n",
                            (int)e->pid, e->pkg, e->last_adj, fg_pkg);
                (void)vd_kill(e->pid, SIGKILL);
                e->frozen = 0;
                e->idle_demoted = 0;
                e->kill_sent = 1;
            }
        }

        /* C. Cold log page cache eviction (vmtouch / posix_fadvise), at most once per 60s */
        int fadvise_thresh_mb = (cur_total_mb > 0 && cur_total_mb < 400) ? 50 : 90;
        if (cur_avail_mb < fadvise_thresh_mb &&
            (g_last_fadvise_ms == 0 || (now - g_last_fadvise_ms) >= g_fadvise_interval_ms)) {
            int n1 = evict_cold_log_cache(g_fadvise_dir);
            char vd_logs[320];
            snprintf(vd_logs, sizeof(vd_logs), "%s/logs", g_work_dir);
            int n2 = evict_cold_log_cache(vd_logs);
            g_last_fadvise_ms = now;
            if (g_verbose && (n1 + n2) > 0)
                fprintf(stderr, "vdmemd: fadvise evicted %d log files (avail=%dMB < %dMB)\n",
                        n1 + n2, cur_avail_mb, fadvise_thresh_mb);
        }

        /* D. Reading-idle async memory compaction (avoid Direct Compaction stall on page turn);
         * on >700MB devices only compact when avail drops below 25% to avoid waking every 3 min while reading. */
        int compact_pct = (cur_total_mb > 700) ? 25 : 40;
        if (touch_ts > 0 && now >= touch_ts && (now - touch_ts) >= COMPACT_IDLE_MS &&
            (g_last_compact_ms == 0 || (now - g_last_compact_ms) >= COMPACT_COOLDOWN_MS) &&
            cur_total_mb > 0 && cur_avail_mb * 100 < cur_total_mb * compact_pct) {
            if (trigger_compact_memory() == 0) {
                g_last_compact_ms = now;
                if (g_verbose)
                    fprintf(stderr, "vdmemd: compact_memory triggered (idle=%lldms avail=%d/%dMB)\n",
                            (long long)(now - touch_ts), cur_avail_mb, cur_total_mb);
            }
        }
    }

    /* Thrashing deadlock guard: kill single highest oom_score_adj (>= 500) bg process
     * Always active even during 600ms touch sprint window to prevent OOM deadlock. */
    if (cur_avail_mb < g_emer_mb && pgmaj_delta >= (uint64_t)g_pgmaj_burst &&
        (now - *last_kill_ms) >= g_kill_cooldown_ms) {
        if (in_touch_sprint && !fg_pkg[0])
            read_fg_pkg(fg_pkg, sizeof(fg_pkg));
        int best_idx = -1;
        for (int i = 0; i < g_proc_count; i++) {
            ProcEntry *e = &g_procs[i];
            if (e->kill_sent)
                continue;
            if (e->last_adj < 500)
                continue;
            if (fg_pkg[0] && strcmp(e->pkg, fg_pkg) == 0)
                continue;
            if (is_whitelisted_pkg(e->pkg))
                continue;
            if (best_idx < 0 ||
                e->last_adj > g_procs[best_idx].last_adj ||
                (e->last_adj == g_procs[best_idx].last_adj &&
                 e->bg_since_ms > 0 &&
                 (g_procs[best_idx].bg_since_ms == 0 || e->bg_since_ms < g_procs[best_idx].bg_since_ms))) {
                best_idx = i;
            }
        }
        if (best_idx >= 0) {
            pid_t vpid = g_procs[best_idx].pid;
            int live_adj = -1000;
            if (!pid_in_container(vpid) || read_proc_oom_adj(vpid, &live_adj) != 0 || live_adj < 500) {
                g_procs[best_idx].last_adj = live_adj;
            } else {
                g_procs[best_idx].last_adj = live_adj;
                fprintf(stderr, "vdmemd: emergency kill pid=%d pkg=%s adj=%d avail=%dMB pgmaj+=%llu\n",
                        (int)vpid, g_procs[best_idx].pkg, live_adj,
                        cur_avail_mb, (unsigned long long)pgmaj_delta);
                (void)vd_kill(vpid, SIGKILL);
                g_procs[best_idx].frozen = 0;
                g_procs[best_idx].kill_sent = 1;
                *last_kill_ms = now;
            }
        }
    }
}

#ifndef VDMEMD_TEST
#ifdef __linux__
/* Ignore unrelated tmpfs activity without restarting the scan deadline. */
static int wait_for_change(int fd, int work_wd, int ctl_wd, int timeout_ms)
{
    sigset_t blocked, original;
    sigemptyset(&blocked);
    sigaddset(&blocked, SIGTERM);
    sigaddset(&blocked, SIGINT);
    sigprocmask(SIG_BLOCK, &blocked, &original);
    int64_t until = mono_ms() + timeout_ms;
    int result = 0;
    while (!g_stop) {
        struct pollfd pfd = { fd, POLLIN, 0 };
        int64_t left = until - mono_ms();
        if (timeout_ms >= 0 && left <= 0) break;
        struct timespec delay = { left / 1000, (long)(left % 1000) * 1000000L };
        int ready = ppoll(&pfd, 1, timeout_ms < 0 ? NULL : &delay, &original);
        if (ready < 0 && errno == EINTR) break;
        if (ready < 0 || (pfd.revents & (POLLERR | POLLHUP | POLLNVAL))) { result = -1; break; }
        if (ready == 0) break;
        union { struct inotify_event align; char data[1024]; } events;
        ssize_t n = read(fd, events.data, sizeof(events.data));
        if (n < 0 && (errno == EAGAIN || errno == EINTR)) continue;
        if (n <= 0) { result = -1; break; }
        int changed = 0;
        for (size_t off = 0; off < (size_t)n;) {
            const struct inotify_event *ev = (const struct inotify_event *)(events.data + off);
            off += sizeof(*ev) + ev->len;
            if (ev->mask & (IN_IGNORED | IN_DELETE_SELF | IN_MOVE_SELF)) {
                result = -1;
                break;
            }
            if ((ev->mask & IN_Q_OVERFLOW) || (ev->len &&
                ((ev->wd == work_wd && (!strcmp(ev->name, "frozen") || !strcmp(ev->name, "saver_frozen") ||
                                        !strcmp(ev->name, "idlefz"))) ||
                 (timeout_ms >= 0 && ev->wd == ctl_wd && (!strcmp(ev->name, "fg") || !strcmp(ev->name, "lasttouch"))))))
                changed = 1;
        }
        if (changed || result < 0) break;
    }
    sigprocmask(SIG_SETMASK, &original, NULL);
    return result;
}
#endif

int main(int argc, char **argv)
{
    const char *env_w = getenv("W");
    if (env_w && *env_w)
        snprintf(g_work_dir, sizeof(g_work_dir), "%s", env_w);
    const char *env_x = getenv("X");
    if (env_x && *env_x)
        snprintf(g_ctl_dir, sizeof(g_ctl_dir), "%s", env_x);
    const char *env_fz = getenv("VDMEMD_FREEZE");
    if (env_fz && strcmp(env_fz, "0") == 0)
        g_freeze_enabled = 0;
    const char *env_par = getenv("VDMEMD_PARASITE");
    if (env_par && strcmp(env_par, "0") == 0)
        g_parasite_enabled = 0;
    const char *env_ex = getenv("VDMEMD_EXCLUDE");
    if (env_ex && *env_ex)
        add_exclude_list(env_ex);
    const char *env_idle_ex = getenv("IDLE_FREEZE_EXCLUDE");
    if (env_idle_ex && *env_idle_ex)
        add_exclude_list(env_idle_ex);

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
            usage(argv[0]);
            return 0;
        } else if ((strcmp(argv[i], "-w") == 0 || strcmp(argv[i], "--work-dir") == 0) && i + 1 < argc) {
            snprintf(g_work_dir, sizeof(g_work_dir), "%s", argv[++i]);
        } else if ((strcmp(argv[i], "-x") == 0 || strcmp(argv[i], "--ctl-dir") == 0) && i + 1 < argc) {
            snprintf(g_ctl_dir, sizeof(g_ctl_dir), "%s", argv[++i]);
        } else if ((strcmp(argv[i], "-i") == 0 || strcmp(argv[i], "--interval") == 0) && i + 1 < argc) {
            g_interval_ms = atoi(argv[++i]);
            if (g_interval_ms < 50) g_interval_ms = 50;
            if (g_interval_ms > 5000) g_interval_ms = 5000;
        } else if ((strcmp(argv[i], "-g") == 0 || strcmp(argv[i], "--grace") == 0) && i + 1 < argc) {
            int sec = atoi(argv[++i]);
            if (sec < 1) sec = 1;
            g_grace_ms = sec * 1000;
        } else if ((strcmp(argv[i], "-f") == 0 || strcmp(argv[i], "--freeze") == 0) && i + 1 < argc) {
            g_freeze_enabled = atoi(argv[++i]) ? 1 : 0;
        } else if (strcmp(argv[i], "--parasite") == 0 && i + 1 < argc) {
            g_parasite_enabled = atoi(argv[++i]) ? 1 : 0;
        } else if (strcmp(argv[i], "--adaptive") == 0 && i + 1 < argc) {
            g_adaptive_cli = atoi(argv[++i]) ? 1 : 0;
        } else if (strcmp(argv[i], "--touch-ts") == 0 && i + 1 < argc) {
            g_touch_ts_path = argv[++i];
        } else if ((strcmp(argv[i], "-m") == 0 || strcmp(argv[i], "--emer-mb") == 0) && i + 1 < argc) {
            g_emer_mb = atoi(argv[++i]);
            if (g_emer_mb < 8) g_emer_mb = 8;
        } else if ((strcmp(argv[i], "-p") == 0 || strcmp(argv[i], "--pgmaj-burst") == 0) && i + 1 < argc) {
            g_pgmaj_burst = atoi(argv[++i]);
            if (g_pgmaj_burst < 1) g_pgmaj_burst = 1;
        } else if ((strcmp(argv[i], "-e") == 0 || strcmp(argv[i], "--exclude") == 0) && i + 1 < argc) {
            add_exclude_list(argv[++i]);
        } else if (strcmp(argv[i], "-1") == 0 || strcmp(argv[i], "--once") == 0) {
            g_once = 1;
        } else if (strcmp(argv[i], "-v") == 0 || strcmp(argv[i], "--verbose") == 0) {
            g_verbose = 1;
        } else {
            fprintf(stderr, "vdmemd: unknown option: %s\n", argv[i]);
            return 2;
        }
    }

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_signal;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    int total_mb = 512, avail_mb = 128;
    if (read_meminfo(&total_mb, &avail_mb) == 0 && g_emer_mb == 0) {
        g_emer_mb = (total_mb <= 640) ? 40 : 64;
    } else if (g_emer_mb == 0) {
        g_emer_mb = 40;
    }

    if (g_adaptive_cli >= 0) {
        g_adaptive = g_adaptive_cli;
    } else {
        const char *env_ad = getenv("VDMEMD_ADAPTIVE");
        g_adaptive = (env_ad == NULL || strcmp(env_ad, "0") != 0);
    }
    int inotify_fd = -1;
#ifdef __linux__
    int work_wd = -1, ctl_wd = -1;
    if (g_adaptive) {
        inotify_fd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
        if (inotify_fd < 0 && errno == ENOSYS) {
            inotify_fd = inotify_init();
            if (inotify_fd >= 0 && (fcntl(inotify_fd, F_SETFL, O_NONBLOCK) < 0 ||
                                   fcntl(inotify_fd, F_SETFD, FD_CLOEXEC) < 0)) {
                close(inotify_fd);
                inotify_fd = -1;
            }
        }
        if (inotify_fd >= 0) {
            work_wd = inotify_add_watch(inotify_fd, g_work_dir,
                                        IN_CREATE | IN_DELETE | IN_MOVED_TO | IN_MOVED_FROM |
                                        IN_DELETE_SELF | IN_MOVE_SELF);
            if (work_wd < 0) {
                close(inotify_fd);
                inotify_fd = -1;
            } else if (g_ctl_dir[0]) {
                ctl_wd = inotify_add_watch(inotify_fd, g_ctl_dir,
                                           IN_CLOSE_WRITE | IN_MOVED_TO | IN_CREATE | IN_DELETE | IN_ATTRIB);
            }
        }
    }
#endif
    uint64_t prev_pgmaj = 0;
    int have_pgmaj = (read_pgmajfault(&prev_pgmaj) == 0);
    g_last_pgmaj_ms = mono_ms();
    int64_t last_kill_ms = 0;
    uint32_t gen = 0;

    if (g_verbose) {
        fprintf(stderr, "vdmemd: start work=%s ctl=%s total=%dMB emer=%dMB freeze=%d grace=%ds interval=%dms adaptive=%d inotify=%d\n",
                g_work_dir, g_ctl_dir[0] ? g_ctl_dir : "-", total_mb, g_emer_mb,
                g_freeze_enabled, g_grace_ms / 1000, g_interval_ms, g_adaptive, inotify_fd >= 0 ? 1 : 0);
    }

    while (!g_stop) {
        int64_t now = mono_ms();
        gen++;

        vdmemd_tick(now, gen, total_mb, &prev_pgmaj, &have_pgmaj, &last_kill_ms);

        if (g_once || g_stop)
            break;

        int sleep_ms = g_last_tick_frozen ? FROZEN_TICK_MS : g_interval_ms;
        int deep_ms = (total_mb > 640) ? DEEP_IDLE_HI_TICK_MS : DEEP_IDLE_TICK_MS;
        if (g_adaptive && !g_last_tick_frozen) {
            if (g_last_tick_deep_idle && sleep_ms < deep_ms)
                sleep_ms = deep_ms;
            else if (!g_last_tick_active && sleep_ms < IDLE_TICK_MS)
                sleep_ms = IDLE_TICK_MS;
        }
#ifdef __linux__
        if (inotify_fd >= 0) {
            /* A bare freezer.state transition may not generate an inotify event in g_work_dir. */
            int timeout_ms = g_last_tick_frozen && has_freeze_marker() ? -1 : sleep_ms;
            if (wait_for_change(inotify_fd, work_wd, ctl_wd, timeout_ms) == 0) continue;
            close(inotify_fd);
            inotify_fd = -1;
        }
#endif
        struct timespec req;
        req.tv_sec = sleep_ms / 1000;
        req.tv_nsec = (long)(sleep_ms % 1000) * 1000000L;
        (void)nanosleep(&req, NULL);
    }

    if (inotify_fd >= 0)
        close(inotify_fd);

    thaw_all_frozen();
    touch_ts_unmap();
    return 0;
}
#endif
