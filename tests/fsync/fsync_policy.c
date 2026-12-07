/* Host test of the selective fsync policy (tests/fsync-policy-test.sh). Part 1 (-DPOLICY): the pure classifier extracted from
   vdshim.c. Part 2: the real libvdshim.so preloaded, with fake paths under a temp "data root"; fsync_mock.so counts how many
   calls reach the real fsync family. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef POLICY
#include "policy.inc"
static int fails;
#define CHECK(c, ...) do { if (c) printf("  ok   " __VA_ARGS__); else { printf("  FAIL " __VA_ARGS__); fails++; } printf("\n"); } while (0)
static void t(const char *p, int want) { CHECK(vd_fsync_lowvalue(p, "/data") == want, "%-70s -> %s", p, want ? "no-op" : "REAL"); }
int main(void)
{
    printf("== classifier\n");
    /* must be REAL: databases and critical state */
    t("/data/data/com.x/databases/main.db", 0);
    t("/data/data/com.x/databases/main.db-journal", 0);
    t("/data/data/com.x/databases/main.db-wal", 0);
    t("/data/data/com.x/databases/main.db-shm", 0);
    t("/data/user/0/com.x/databases/cache/x.tmp", 0);          /* databases/ dir wins over a cache component */
    t("/data/data/com.x/cache/webview.db", 0);                 /* db suffix wins over cache dir */
    t("/data/data/com.x/cache/index.sqlite", 0);
    t("/data/data/com.x/shared_prefs/p.xml", 0);
    t("/data/data/com.x/files/progress.json", 0);
    t("/data/data/com.x/files/leveldb/000003.log", 0);
    t("/data/data/com.x/files/leveldb/MANIFEST-000002", 0);
    t("/data/data/com.x/files/leveldb/CURRENT", 0);
    t("/data/system/packages.xml", 0);
    t("/data/system/packages.xml.bak", 0);
    t("/data/system/users/0/settings_secure.xml", 0);
    t("/data/system/cache/foo", 0);                            /* system state is never downgraded by a cache component */
    t("/data/system_ce/0/accounts_ce.db", 0);
    t("/data/misc/keystore/user_0/1000_x", 0);
    t("/data/misc/wifi/wpa_supplicant.conf", 0);
    t("/data/app/com.x-1/base.apk", 0);
    t("/data/property/persist.sys.x", 0);
    t("/data/media/0/Books/a.epub", 0);
    t("/data/media/0/Books/a.epub (deleted)", 0);
    t("/data/unknown/file", 0);
    t("", 0);
    t("relative/path", 0);                                      /* not an absolute path: pass through to real fsync */
    t("/dev/block/mmcblk0p1", 0);
    t("/dev/ashmem", 0);
    t("pipe:[1234]", 0);
    t("socket:[99]", 0);
    t("anon_inode:[eventfd]", 0);
    /* may be no-op: caches, temp, logs, regenerable */
    t("/data/data/com.x/cache/img/a.jpg", 1);
    t("/data/user/0/com.x/code_cache/x.dex", 1);
    t("/data/data/com.x/files/tmp/part1", 1);
    t("/data/data/com.x/app_x/temp/blob", 1);
    t("/data/media/0/Android/data/com.x/cache/a", 1);
    t("/data/dalvik-cache/arm/system_app_X.apk_classes.dex", 1);
    t("/data/app/com.x-1/oat/arm/base.odex", 1);
    t("/data/app/com.x-1/oat/arm/base.art", 1);
    t("/data/app/com.x-1/oat/arm/base.vdex", 1);
    t("/data/local/tmp/x", 1);
    t("/data/anr/traces.txt", 1);
    t("/data/tombstones/tombstone_01", 1);
    t("/data/system/dropbox/system_app_crash_1.txt", 1);
    t("/data/misc/logd/x", 1);
    t("/data/log/x.log", 1);
    t("/data/data/com.x/files/logs/run.log", 1);
    t("/cache/recovery/log", 1);
    t("/tmp/x", 1);
    t("/memfd:ashmem-x (deleted)", 1);
    CHECK(vd_fsync_lowvalue("/data/data/com.x/cache/a", "/data") == 1 && vd_fsync_lowvalue("/tmp/t/data/data/a/cache/b", "/tmp/t/data") == 1, "custom root accepted");
    CHECK(vd_fsync_lowvalue("/tmp/t/data/system/packages.xml", "/tmp/t/data") == 0, "custom root: system state real");
    CHECK(vd_is_blocked_tel_host("bugly.qq.com") == 1 && vd_is_blocked_tel_host("BUGLY.QQ.COM.") == 1 && vd_is_blocked_tel_host("otheve.beacon.qq.com") == 1 && vd_is_blocked_tel_host("tpns.tencent.com") == 1 && vd_is_blocked_tel_host("oss.weread.qq.com") == 1 && vd_is_blocked_tel_host("rmonitor.qq.com") == 1 && vd_is_blocked_tel_host("astat.bugly.qcloud.com") == 1 && vd_is_blocked_tel_host("alog.umeng.com") == 1 && vd_is_blocked_tel_host("applog.snssdk.com") == 1, "telemetry domains blocked (case/trailing-dot/subdomain)");
    CHECK(vd_is_blocked_tel_host("i.weread.qq.com") == 0 && vd_is_blocked_tel_host("weread.qq.com") == 0 && vd_is_blocked_tel_host("cdn.weread.qq.com") == 0 && vd_is_blocked_tel_host("notbugly.qq.com") == 0 && vd_is_blocked_tel_host("snssdk.com") == 0 && vd_is_blocked_tel_host("") == 0, "reader/content/suffix-collision domains allowed");
    CHECK(vd_proc_role_for_cmd("com.tencent.weread.eink") == 2 && vd_proc_role_for_cmd("com.dragon.read") == 1 && vd_proc_role_for_cmd("com.duokan.einkreader") == 1 && vd_proc_role_for_cmd("./shim_test") == 0 && vd_proc_role_for_cmd("/system/bin/netd") == 0 && vd_proc_role_for_cmd("system_server") == 0 && vd_proc_role_for_cmd("com.android.systemui") == 0 && vd_proc_role_for_cmd("com.veradroid.home") == 0, "process role classifies readers vs system/test binaries");
    CHECK(vd_match_demote_nice("autoflush") == 19 && vd_match_demote_nice("BuglyThread-1") == 19 && vd_match_demote_nice("Bugly-ThreadMon") == 19 && vd_match_demote_nice("WRTimeReport #1") == 19 && vd_match_demote_nice("RMonitor_Monito") == 19 && vd_match_demote_nice("Profile Saver") == 15, "telemetry/saver threads demoted");
    CHECK(vd_match_demote_nice("WRCommonPool #1") == 999 && vd_match_demote_nice("RenderThread") == 999, "worker/UI threads untouched");
    printf("%s (%d failures)\n", fails ? "FAILED" : "PASSED", fails);
    return fails != 0;
}
#else
static int fails;
#define CHECK(c, ...) do { if (c) printf("  ok   " __VA_ARGS__); else { printf("  FAIL " __VA_ARGS__); fails++; } printf("\n"); } while (0)
static void (*mock_reset)(void);
static void (*mock_get)(int *);
static int file_at(const char *root, const char *rel)
{
    char p[1024], d[1024];
    snprintf(p, sizeof p, "%s%s", root, rel);
    snprintf(d, sizeof d, "%s", p);
    for (char *s = d + strlen(root) + 1; *s; s++) if (*s == '/') { *s = 0; mkdir(d, 0755); *s = '/'; }
    return open(p, O_CREAT | O_RDWR | O_TRUNC, 0644);
}
static void setmode(const char *flag, const char *m)
{
    if (!m) { unlink(flag); return; }
    int fd = open(flag, O_CREAT | O_WRONLY | O_TRUNC, 0644);
    if (*m) write(fd, m, 1);
    close(fd);
}
static void run(const char *name, const char *root, const char *rel, int want_real_calls)
{
    int fd = file_at(root, rel), c[3];
    mock_reset();
    int a = fsync(fd), b = fdatasync(fd);
    mock_get(c);
    CHECK(fd >= 0 && a == 0 && b == 0 && c[0] + c[1] == want_real_calls, "%s %-40s real fsync+fdatasync calls=%d (want %d)", name, rel, c[0] + c[1], want_real_calls);
    close(fd);
}
int main(int argc, char **argv)
{
    const char *root = getenv("VDSHIM_DATA_ROOT"), *flag = getenv("VDSHIM_FASTIO_FLAG");
    (void)argc; (void)argv;
    mock_reset = (void (*)(void))dlsym(RTLD_DEFAULT, "mock_reset");
    mock_get = (void (*)(int *))dlsym(RTLD_DEFAULT, "mock_get");
    if (!root || !flag || !mock_reset || !mock_get) { puts("setup error"); return 2; }
    static const char *const real[] = { "/com.x/databases/main.db", "/com.x/databases/main.db-journal", "/com.x/databases/main.db-wal",
        "/system/packages.xml", "/system/users/0/settings_system.xml", "/system_ce/0/accounts_ce.db", "/com.x/shared_prefs/p.xml",
        "/com.x/files/progress.json", "/media/0/Books/a.epub", "/com.x/cache/webview.db" };
    static const char *const lowv[] = { "/com.x/cache/a.jpg", "/com.x/code_cache/x.dex", "/local/tmp/x", "/dalvik-cache/arm/a.dex",
        "/app/com.x-1/oat/arm/base.odex", "/system/dropbox/crash.txt", "/anr/traces.txt", "/com.x/files/logs/run.log" };
    printf("== mode 1 (selective, default)\n");
    setmode(flag, "1");
    for (unsigned i = 0; i < sizeof real / sizeof *real; i++) run("sel", root, real[i], 2);
    for (unsigned i = 0; i < sizeof lowv / sizeof *lowv; i++) run("sel", root, lowv[i], 0);
    setmode(flag, "");
    run("sel(empty flag)", root, "/com.x/databases/a.db", 2);
    run("sel(empty flag)", root, "/com.x/cache/a", 0);
    printf("== mode 2 (everything no-op)\n");
    setmode(flag, "2");
    run("all", root, "/com.x/databases/main.db", 0);
    run("all", root, "/system/packages.xml", 0);
    printf("== mode 0 (flag absent: everything real)\n");
    setmode(flag, NULL);
    run("off", root, "/com.x/cache/a", 2);
    run("off", root, "/com.x/databases/main.db", 2);
    printf("== errors and syncfs\n");
    setmode(flag, "1");
    errno = 0; CHECK(fsync(-1) == -1 && errno == EBADF, "sel: fsync(-1) -> EBADF");
    { int fd = file_at(root, "/com.x/cache/b"), c[3]; close(fd); mock_reset(); errno = 0; int r = fsync(fd); mock_get(c); CHECK(r == -1 && errno == EBADF, "sel: fsync(closed fd) -> EBADF (real call reached=%d)", c[0]); }
    { int fd = file_at(root, "/com.x/cache/b"), c[3]; mock_reset(); CHECK(syncfs(fd) == 0, "sel: syncfs ok"); mock_get(c); CHECK(c[2] == 1, "sel: syncfs stays real (%d)", c[2]); close(fd); }
    setmode(flag, "2");
    { int fd = file_at(root, "/com.x/cache/b"), c[3]; mock_reset(); CHECK(syncfs(fd) == 0, "all: syncfs ok"); mock_get(c); CHECK(c[2] == 0, "all: syncfs no-op (%d)", c[2]); close(fd); }
    { int p[2], c[3]; pipe(p); setmode(flag, "1"); mock_reset(); fsync(p[0]); mock_get(c); CHECK(c[0] == 1, "sel: fsync on a pipe passes through"); close(p[0]); close(p[1]); }
    setmode(flag, NULL);
    printf("%s (%d failures)\n", fails ? "FAILED" : "PASSED", fails);
    return fails != 0;
}
#endif
