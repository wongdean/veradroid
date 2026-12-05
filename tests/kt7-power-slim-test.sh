#!/bin/sh
# Power, offline network, KSM, wake grace, and 60-min unnetworked Wi-Fi auto-off tests for feat/kt7-power-slim.
set -u
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL: $*"; exit 1; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT

# ---- 1. Cross-bundle parity & Decision 3a checks ----
cmp -s host/pw6/boot/lib/network.sh host/k49/boot/lib/network.sh || fail "pw6/k49 network.sh differ"
cmp -s host/pw6/boot/lib/sleep.sh host/k49/boot/lib/sleep.sh || fail "pw6/k49 sleep.sh differ"
cmp -s host/pw6/boot/lib/freeze.sh host/k49/boot/lib/freeze.sh || fail "pw6/k49 freeze.sh differ"
for h in k49 legacy; do
    cmp -s host/pw6/boot/lib/memkeep.sh host/$h/boot/lib/memkeep.sh || fail "pw6/$h memkeep.sh differ"
done
for h in pw6 k49 legacy; do
    b=host/$h/boot
    for f in $b/lib/memory.sh $b/lib/network.sh $b/lib/memkeep.sh $b/lib/freeze.sh $b/lib/sleep.sh $b/lib/settings.sh $b/lib/watchdog.sh $b/lib/afterboot.sh host/$h/boot/veradroid.sh $b/stop.sh; do
        sh -n "$f" || fail "syntax $f"
    done
    grep -q 'weread_cache_guard' "host/$h/boot/veradroid.sh" || fail "$h veradroid.sh missing weread_cache_guard"
    grep -q 'code_cache:2m' "$b/lib/afterboot.sh" || fail "$h afterboot.sh missing 6-dir weread tmpfs"
    grep -q 'index(\$2, wr) == 1' "$b/stop.sh" || fail "$h stop.sh missing weread tmpfs unmount"
    grep -q 'usleep 800000' "$b/lib/sleep.sh" && fail "$h sleep.sh still has upstream 800ms second FULL flash (Decision 3a)"
    grep -q 'sleep\.wake_up' "$b/lib/sleep.sh" || fail "$h sleep.sh does not record sleep.wake_up"
    for k in WIFI_NONET_OFF_MIN KSM NET_OFFLINE_SYNC; do
        grep -q "^    $k=" "$b/lib/settings.sh" || fail "$h settings.sh missing default $k"
    done
    grep -q 'wifi\.nonet' "$b/stop.sh" && grep -q 'net\.offline' "$b/stop.sh" && grep -q 'memkeep\.t' "$b/stop.sh" || fail "$h stop.sh missing new cleanup files"
done

# ---- 2. KSM gating & WeRead fg OOM protect cache (memory.sh) ----
M1=$T/ksm
mkdir -p "$T/w" "$M1"
echo 1 > "$M1/run"; echo 100 > "$M1/pages_to_scan"; echo 50 > "$M1/sleep_millisecs"
out=$(W="$T/w" KSM_SYS="$M1" sh -c '
    t() { echo "$*"; }
    lowmem_ram() { return 1; }
    . host/pw6/boot/lib/memory.sh
    KSM=auto; ksm_on; echo "AUTO_1G=$(cat $KSM_SYS/run) saved=$(cat $W/ksm.state 2>/dev/null)"
    ksm_restore; echo "RESTORE_1G=$(cat $KSM_SYS/run)"
    KSM=on; ksm_on; echo "FORCE_ON=$(cat $KSM_SYS/run)"
    KSM=auto; lowmem_ram() { return 0; }; echo 0 > "$KSM_SYS/run"; rm -f "$W/ksm.state"
    ksm_on; echo "LOWMEM=$(cat $KSM_SYS/run)"
' 2>&1) || fail "ksm test crashed: $out"
echo "$out" | grep -q 'AUTO_1G=0 saved=1' || fail "KSM auto did not disable pre-enabled KSM on >=700MB: $out"
echo "$out" | grep -q 'RESTORE_1G=1' || fail "ksm_restore failed: $out"
echo "$out" | grep -q 'FORCE_ON=1' || fail "KSM=on override failed: $out"
echo "$out" | grep -q 'LOWMEM=1' || fail "KSM=auto on lowmem failed: $out"

mkdir -p "$T/zram"
out_zr=$(T="$T" sh -c '
    lowmem_ram() { return 1; }
    . host/pw6/boot/lib/memory.sh
    echo "lzo zstd lz4" > "$T/zram/comp_algorithm"
    zram_algo_lz4 "$T/zram"; echo "HIGH=$(cat $T/zram/comp_algorithm)"
    lowmem_ram() { return 0; }
    echo "lzo zstd lz4" > "$T/zram/comp_algorithm"
    zram_algo_lz4 "$T/zram"; echo "LOW=$(cat $T/zram/comp_algorithm)"
' 2>&1) || fail "zram_algo_lz4 test crashed: $out_zr"
echo "$out_zr" | grep -q '^HIGH=lz4$' || fail "zram >=700MB did not prefer lz4: $out_zr"
echo "$out_zr" | grep -q '^LOW=zstd$' || fail "zram lowmem did not prefer zstd: $out_zr"

mkdir -p "$T/proc/101" "$T/proc/202" "$T/wfp"
echo 0 > "$T/proc/101/oom_score_adj"
echo 0 > "$T/proc/202/oom_score_adj"
awk '/^_wfp_alive_adj\(\)/,/^}/; /^weread_fg_protect\(\)/,/^}/' host/pw6/boot/lib/memory.sh | sed "s#/proc/#$T/proc/#g" > "$T/wfp.sh"
out_wfp=$(W="$T/wfp" T="$T" sh -c '
    . "$T/wfp.sh"
    pidof() { echo "$1" >> "$W/pidof.calls"; case "$1" in com.veradroid.home) echo 101 ;; com.tencent.weread.eink) echo 202 ;; esac; }
    weread_fg_protect
    echo "ADJ1=$(cat $T/proc/101/oom_score_adj),$(cat $T/proc/202/oom_score_adj) calls=$(wc -l < $W/pidof.calls | tr -d " ")"
    weread_fg_protect
    echo "CALLS2=$(wc -l < $W/pidof.calls | tr -d " ")"
    echo 300 > "$T/proc/202/oom_score_adj"
    weread_fg_protect
    echo "CALLS3=$(wc -l < $W/pidof.calls | tr -d " ")"
' 2>&1) || fail "wfp test crashed: $out_wfp"
echo "$out_wfp" | grep -q '^ADJ1=-700,-500 calls=2$' || fail "weread_fg_protect initial adj/calls wrong: $out_wfp"
echo "$out_wfp" | grep -q '^CALLS2=2$' || fail "weread_fg_protect repeated pidof despite unchanged cache: $out_wfp"
echo "$out_wfp" | grep -q '^CALLS3=3$' || fail "weread_fg_protect did not re-resolve weread after adj changed: $out_wfp"

# ---- 3. Network offline sync, resume fast-bail, and freeze.sh net.offline guard ----
NW=$T/nw; NX=$NW/kfb; mkdir -p "$NX"
echo "12345" > "$NW/slirp.pid"
echo "500.00 0" > "$T/up"
out_net=$(W="$NW" X="$NX" NET_UPTIME="$T/up" sh -c '
    LOG=$W/log; : > $LOG
    t() { echo "$*" >> $LOG; }
    vd_timeout() { shift; "$@"; }
    vd_in() { echo fake_nsenter; }
    fake_nsenter() { echo "NS $*" >> $W/ns; return 0; }
    kill() { echo "KILL $*" >> $W/kill; return 0; }
    hostns() { return 1; }
    sleep() { echo S >> $W/sleeps; }
    . host/pw6/boot/lib/freeze.sh
    . host/pw6/boot/lib/network.sh
    : > $W/booted
    : > $W/sleeps; : > $W/wset
    wifi_state() { echo 0; }
    net_host_up() { return 1; }
    net_heal resume
    echo "FAST_SLEEPS=$(wc -l < $W/sleeps | tr -d " ") OFFLINE=$([ -f $W/net.offline ] && echo 1 || echo 0)"
    rm -f $W/net.offline $W/ns $W/kill; : > $W/sleeps
    wifi_state() { echo 1; }
    net_heal resume
    echo "WAIT_SLEEPS=$(wc -l < $W/sleeps 2>/dev/null | tr -d " ") OFFLINE2=$([ -f $W/net.offline ] && echo 1 || echo 0)"
    : > $W/kill
    [ -f $W/net.offline ] || net_resume
    echo "THAW_OFFLINE_KILLS=$(wc -l < $W/kill | tr -d " ")"
    net_offline_sync "wlan0 1 10.0.0.2/24 10.0.0.1 10.0.0.1,"
    echo "ONLINE_OFFLINE=$([ -f $W/net.offline ] && echo 1 || echo 0) NS_LAST=$(tail -n 1 $W/ns)"
' 2>&1) || fail "network test crashed: $out_net"
echo "$out_net" | grep -q '^FAST_SLEEPS=0 OFFLINE=1$' || fail "net_heal resume did not fast-bail with wifi off: $out_net"
echo "$out_net" | grep -q '^WAIT_SLEEPS=12 OFFLINE2=1$' || fail "net_heal resume offline cap != 12: $out_net"
echo "$out_net" | grep -q '^THAW_OFFLINE_KILLS=0$' || fail "android_thaw resumed slirp while net.offline was set: $out_net"
echo "$out_net" | grep -q 'ONLINE_OFFLINE=0 NS_LAST=NS /system/bin/ip link set dev eth0 up' || fail "net_offline_sync did not restore eth0 up: $out_net"

grep -q '\[ -f \$W/net.offline \] || net_resume' host/pw6/boot/lib/freeze.sh || fail "freeze.sh missing net.offline guard"
grep -q '\[ -f \$W/net.offline \] || net_resume' host/pw6/boot/lib/idle.sh || fail "idle.sh missing net.offline guard"

# ---- 4. 60-minute continuous unnetworked Wi-Fi auto-off (wifi_nonet_tick) ----
MW=$T/mw; mkdir -p "$MW"
echo "1000.00 0" > "$T/wup"
echo "1000" > "$T/epoch"
out_wifi=$(W="$MW" T="$T" WIFI_UPTIME="$T/wup" sh -c '
    t() { echo "$*" >> $W/log; }
    date() { cat "$T/epoch"; }
    wifi_set() { echo "SET $1" >> $W/wset; return 0; }
    : > $W/wset
    . host/pw6/boot/lib/memkeep.sh
    WIFI_NONET_OFF_MIN=60
    # Connected home Wi-Fi: never turns off even after days
    echo "wlan0 5 192.168.31.44/24 192.168.31.1 192.168.31.1," > "$W/net.sig"
    wifi_state() { echo 1; }
    net_sig() { cat "$W/net.sig"; }
    wifi_nonet_tick; echo "100000" > "$T/epoch"; wifi_nonet_tick
    echo "HOME=$(wc -l < $W/wset 2>/dev/null | tr -d " ") FILE=$([ -f $W/wifi.nonet ] && echo 1 || echo 0)"
    # Leave home (none), but within 90s wake grace -> wait
    echo "none" > "$W/net.sig"
    echo 950 > "$W/sleep.wake_up"
    echo "2000" > "$T/epoch"
    wifi_nonet_tick
    echo "GRACE=$([ -f $W/wifi.nonet ] && echo 1 || echo 0)"
    # Past wake grace -> countdown starts at t=2000
    echo "1100.00 0" > "$T/wup"
    wifi_nonet_tick
    # At +59 min (t=5540), still ON
    echo "5540" > "$T/epoch"; echo "1300.00 0" > "$T/wup"
    wifi_nonet_tick
    echo "MIN59=$(wc -l < $W/wset 2>/dev/null | tr -d " ")"
    # Brief reconnect resets countdown
    echo "wlan0 6 10.0.0.2/24 10.0.0.1 10.0.0.1," > "$W/net.sig"
    wifi_nonet_tick
    echo "RECONN_CLR=$([ -f $W/wifi.nonet ] && echo 1 || echo 0)"
    # Disconnect again at t=6000 -> off only once >= 60 min continuous (t=9600)
    echo "none" > "$W/net.sig"; echo "6000" > "$T/epoch"; echo "1500.00 0" > "$T/wup"
    wifi_nonet_tick
    echo "9599" > "$T/epoch"; echo "1700.00 0" > "$T/wup"; wifi_nonet_tick
    echo "BEFORE60=$(wc -l < $W/wset 2>/dev/null | tr -d " ")"
    echo "9600" > "$T/epoch"; echo "1900.00 0" > "$T/wup"; wifi_nonet_tick
    echo "AFTER60=$(tr "\n" ";" < $W/wset 2>/dev/null)"
' 2>&1) || fail "wifi_nonet_tick crashed: $out_wifi"
echo "$out_wifi" | grep -q '^HOME=0 FILE=0$' || fail "connected home Wi-Fi touched: $out_wifi"
echo "$out_wifi" | grep -q '^GRACE=0$' || fail "wake grace did not hold off nonet countdown: $out_wifi"
echo "$out_wifi" | grep -q '^MIN59=0$' || fail "wifi turned off before 60 min: $out_wifi"
echo "$out_wifi" | grep -q '^RECONN_CLR=0$' || fail "reconnect did not reset wifi.nonet: $out_wifi"
echo "$out_wifi" | grep -q '^BEFORE60=0$' || fail "wifi turned off at 3599s after reconnect: $out_wifi"
echo "$out_wifi" | grep -q '^AFTER60=SET 0;$' || fail "wifi did not turn off at 3600s continuous none: $out_wifi"

# ---- 6. WeRead cache guard (>60MB -> <=40MB, never touches DBs/books) ----
WCG=$T/wcg
mkdir -p "$WCG/sys/data/data/com.tencent.weread.eink/cache/dataImage" \
         "$WCG/sys/data/data/com.tencent.weread.eink/cache/downloader" \
         "$WCG/sys/data/data/com.tencent.weread.eink/databases" "$WCG/w"
awk '/^weread_cache_guard\(\)/,/^}/' host/pw6/boot/veradroid.sh > "$T/wcg.sh"
dd if=/dev/zero of="$WCG/sys/data/data/com.tencent.weread.eink/cache/dataImage/old.bin" bs=1048576 count=32 2>/dev/null
dd if=/dev/zero of="$WCG/sys/data/data/com.tencent.weread.eink/cache/dataImage/mid.bin" bs=1048576 count=20 2>/dev/null
touch -t 202601010000 "$WCG/sys/data/data/com.tencent.weread.eink/cache/dataImage/old.bin"
touch -t 202601020000 "$WCG/sys/data/data/com.tencent.weread.eink/cache/dataImage/mid.bin"
dd if=/dev/zero of="$WCG/sys/data/data/com.tencent.weread.eink/cache/dataImage/new.bin" bs=1048576 count=16 2>/dev/null
echo keep > "$WCG/sys/data/data/com.tencent.weread.eink/cache/downloader/book.bin"
echo db > "$WCG/sys/data/data/com.tencent.weread.eink/databases/wr.db"
out_wcg=$(SYS="$WCG/sys" W="$WCG/w" T="$T" WCG="$WCG" sh -c '
    t() { echo "$*"; }
    if ! stat -c "%Y %s" "$WCG/sys" >/dev/null 2>&1; then
        stat() { [ "$1" = "-c" ] && shift && shift; /usr/bin/stat -f "%m %z" "$1"; }
    fi
    . "$T/wcg.sh"
    weread_cache_guard
    echo "OLD=$([ -f $WCG/sys/data/data/com.tencent.weread.eink/cache/dataImage/old.bin ] && echo 1 || echo 0)"
    echo "NEW=$([ -f $WCG/sys/data/data/com.tencent.weread.eink/cache/dataImage/new.bin ] && echo 1 || echo 0)"
    echo "DL=$(cat $WCG/sys/data/data/com.tencent.weread.eink/cache/downloader/book.bin)"
    echo "DB=$(cat $WCG/sys/data/data/com.tencent.weread.eink/databases/wr.db)"
' 2>&1) || fail "weread_cache_guard test crashed: $out_wcg"
echo "$out_wcg" | grep -q 'pruned ' || fail "weread_cache_guard did not prune >60MB cache: $out_wcg"
echo "$out_wcg" | grep -q '^OLD=0$' || fail "oldest cache file not pruned first: $out_wcg"
echo "$out_wcg" | grep -q '^NEW=1$' || fail "newest cache file wrongly pruned: $out_wcg"
echo "$out_wcg" | grep -q '^DL=keep$' || fail "downloader dir touched by cache guard: $out_wcg"
echo "$out_wcg" | grep -q '^DB=db$' || fail "databases touched by cache guard: $out_wcg"

# ---- 7. KT7 CPU/ktch boost fixes, lzo-rle, net.sig/wake grace, and 2.0.22-2.0.25 ports ----
out_zr2=$(T="$T" sh -c '
    lowmem_ram() { return 1; }
    . host/pw6/boot/lib/memory.sh
    echo "lzo lzo-rle" > "$T/zram/comp_algorithm"
    zram_algo_lz4 "$T/zram"; echo "RLE_H=$(cat $T/zram/comp_algorithm)"
    lowmem_ram() { return 0; }
    echo "lzo lzo-rle" > "$T/zram/comp_algorithm"
    zram_algo_lz4 "$T/zram"; echo "RLE_L=$(cat $T/zram/comp_algorithm)"
' 2>&1) || fail "zram lzo-rle test crashed: $out_zr2"
echo "$out_zr2" | grep -q '^RLE_H=lzo-rle$' || fail "zram did not prefer lzo-rle over lzo (high): $out_zr2"
echo "$out_zr2" | grep -q '^RLE_L=lzo-rle$' || fail "zram did not prefer lzo-rle over lzo (low): $out_zr2"

mkdir -p "$T/boost/ktch" "$T/boost/pol" "$T/boost/w"
printf 'system boot ref cnt = 1\n' > "$T/boost/sysboost"
printf '1\n' > "$T/boost/ktch/tb_enable"
: > "$T/boost/pol/scaling_min_freq"
out_bst=$(W="$T/boost/w" SYS_BOOST_NODE="$T/boost/sysboost" KTCH_DIR="$T/boost/ktch" KTCH_CPUPOLICY="$T/boost/pol" sh -c '
    t() { echo "$*"; }
    lowmem_ram() { return 1; }
    . host/pw6/boot/lib/memory.sh
    cpu_boost_unwedge
    echo "SYS1=$(cat $SYS_BOOST_NODE)"
    printf "system boot ref cnt = 0\n" > "$SYS_BOOST_NODE"
    cpu_boost_unwedge
    BOOST_MS=150; ktch_boost_sync
    echo "TB1=$(cat $KTCH_DIR/tb_enable) ORIG=$(cat $W/ktch_tb.orig 2>/dev/null)"
    ktch_boost_restore
    echo "RESTORE=$(cat $KTCH_DIR/tb_enable) LEFT=$([ -f $W/ktch_tb.orig ] && echo 1 || echo 0)"
' 2>&1) || fail "boost test crashed: $out_bst"
echo "$out_bst" | grep -q '^SYS1=disable$' || fail "cpu_boost_unwedge did not write disable: $out_bst"
echo "$out_bst" | grep -q '^TB1=0 ORIG=1$' || fail "ktch_boost_sync did not disable tb_enable and save orig: $out_bst"
echo "$out_bst" | grep -q '^RESTORE=1 LEFT=0$' || fail "ktch_boost_restore did not restore tb_enable: $out_bst"
for h in pw6 k49 legacy; do
    grep -q 'ktch_boost_restore' "host/$h/boot/lib/watchdog.sh" || fail "$h watchdog.sh missing ktch_boost_restore on do_exit"
    grep -q 'cpu_boost_unwedge' "host/$h/boot/lib/watchdog.sh" || fail "$h watchdog.sh missing cpu_boost_unwedge"
    grep -q 'cpu_boost_unwedge' "host/$h/boot/lib/sleep.sh" || fail "$h sleep.sh missing cpu_boost_unwedge on active"
    grep -q 'cpu_boost_unwedge' "host/$h/boot/veradroid.sh" || fail "$h veradroid.sh missing cpu_boost_unwedge on thaw"
done

# Double net_heal + wake eth0 grace tests
NW2=$T/nw2; NX2=$NW2/kfb; mkdir -p "$NX2"
echo "500.00 0" > "$T/up2"
out_nw2=$(W="$NW2" X="$NX2" NET_UPTIME="$T/up2" sh -c '
    LOG=$W/log; : > $LOG; : > $W/kicks
    t() { echo "$*" >> $LOG; }
    vd_timeout() { shift; "$@"; }
    vd_in() { echo fake_nsenter; }
    fake_nsenter() { echo "NS $*" >> $W/ns; return 0; }
    kill() { echo "KILL $*" >> $W/kill; return 0; }
    hostns() { return 1; }
    sleep() { :; }
    . host/pw6/boot/lib/network.sh
    : > $W/booted
    echo "12345" > $W/slirp.pid
    echo "wlan0 10 10.0.0.2/24 10.0.0.1 10.0.0.1," > $W/net.sig
    echo "wlan0 11 10.0.0.2/24 10.0.0.1 10.0.0.1," > $W/sig
    net_sig() { cat $W/sig; }
    net_host_up() { return 0; }
    net_slirp_dns() { :; }
    net_probe() { NP_OK=ok; return 0; }
    net_heal resume
    echo "SYNC_SIG=$(cat $W/net.sig)"
    net_heal_kick() { echo "$1" >> $W/kicks; }
    net_watch_tick
    echo "DUP_KICKS=$(wc -l < $W/kicks | tr -d " ")"
    # Transient none within 25s wake_up grace must NOT tear down eth0
    echo 490 > $W/sleep.wake_up
    echo "none" > $W/sig
    net_host_up() { return 1; }
    net_watch_tick
    echo "GRACE_OFF=$([ -f $W/net.offline ] && echo 1 || echo 0)"
    # Past 25s wake grace -> tears down eth0 cleanly
    echo "530.00 0" > $NET_UPTIME
    net_watch_tick
    echo "LATE_OFF=$([ -f $W/net.offline ] && echo 1 || echo 0)"
' 2>&1) || fail "net double-heal/grace test crashed: $out_nw2"
echo "$out_nw2" | grep -q '^SYNC_SIG=wlan0 11 10.0.0.2/24 10.0.0.1 10.0.0.1,$' || fail "net_heal resume did not sync net.sig: $out_nw2"
echo "$out_nw2" | grep -q '^DUP_KICKS=0$' || fail "net_watch_tick re-kicked change after net_heal resume: $out_nw2"
echo "$out_nw2" | grep -q '^GRACE_OFF=0$' || fail "net_watch_tick tore down eth0 within 25s wake grace: $out_nw2"
echo "$out_nw2" | grep -q '^LATE_OFF=1$' || fail "net_watch_tick did not sync offline after wake grace expired: $out_nw2"

# Upstream 2.0.22-2.0.25 ports: thirds/exclude fix, appprof 8-key global protect, home ANIM 0, mlan0 DNS
grep -q 'excl && !strcmp(G_EB\[t\], "back")' input/vinput.c || fail "vinput.c missing 2.0.22 thirds back-exclude fix"
grep -q 'H > 1800 && EDGE > 0 && EDGE < 160' input/vinput.c || fail "vinput.c missing 2.0.22 tall-panel EDGE scaling"
grep -q 'sensor_sync();' input/vinput.c || fail "vinput.c lost KT7 sensor_sync gating"
for h in pw6 k49 legacy; do
    grep -q 'KFB_REAGL_MIN' "host/$h/boot/lib/appprof.sh" || fail "$h appprof.sh missing 2.0.23 8-key protection"
    grep -q 'home' "host/$h/boot/lib/settings.sh" && grep -q 'epd_send ANIM 0' "host/$h/boot/lib/settings.sh" || fail "$h settings.sh missing home ANIM 0"
    grep -q 'eth0|wlan0|mlan0' "host/$h/boot/lib/settings.sh" || fail "$h settings.sh missing mlan0 DNS case"
done

AP7=$T/ap7; mkdir -p "$AP7/vd/boot" "$AP7/sys" "$AP7/w/kfb"
cp host/pw6/boot/appprofiles.conf "$AP7/vd/boot/"
printf 'KFB_SMOOTH=3\nKFB_FLASH=0\n' > "$AP7/sys/settings.conf"
out_ap7=$(VD="$AP7/vd" SYS="$AP7/sys" W="$AP7/w" X="$AP7/w/kfb" sh -c '
    t() { :; }; settings_load() { :; }; epd_send() { :; }
    . host/pw6/boot/lib/appprof.sh
    appprof_init
    appprof_fg com.tencent.weread.eink
    echo "WRAP=$(tr "\n" ";" < $SYS/settings.app 2>/dev/null)"
' 2>&1) || fail "appprof global protection test crashed: $out_ap7"
echo "$out_ap7" | grep -q '^WRAP=$' || fail "appprof built-in rule overwrote global KFB_SMOOTH/KFB_FLASH: $out_ap7"

echo "PASS kt7-power-slim"
