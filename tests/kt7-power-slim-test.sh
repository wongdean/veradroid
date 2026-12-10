#!/bin/sh
# Power, offline network, KSM, wake grace, and 60-min unnetworked Wi-Fi auto-off tests for feat/kt7-power-slim.
set -u
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL: $*"; exit 1; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT

# ---- 1. Cross-bundle parity & Decision 3a checks ----
cmp -s host/pw6/boot/lib/network.sh host/k49/boot/lib/network.sh || fail "pw6/k49 network.sh differ"
cmp -s host/pw6/boot/lib/afterboot.sh host/k49/boot/lib/afterboot.sh || fail "pw6/k49 afterboot.sh differ"
cmp -s host/pw6/boot/lib/sleep.sh host/k49/boot/lib/sleep.sh || fail "pw6/k49 sleep.sh differ"
cmp -s host/pw6/boot/lib/freeze.sh host/k49/boot/lib/freeze.sh || fail "pw6/k49 freeze.sh differ"
for h in k49 legacy; do
    cmp -s host/pw6/boot/lib/memkeep.sh host/$h/boot/lib/memkeep.sh || fail "pw6/$h memkeep.sh differ"
    cmp -s host/pw6/boot/lib/slim.sh host/$h/boot/lib/slim.sh || fail "pw6/$h slim.sh differ"
    cmp -s host/pw6/boot/lib/webadmin.sh host/$h/boot/lib/webadmin.sh || fail "pw6/$h webadmin.sh differ"
    cmp -s host/pw6/boot/lib/appprof.sh host/$h/boot/lib/appprof.sh || fail "pw6/$h appprof.sh differ"
done
for h in pw6 k49 legacy; do
    b=host/$h/boot
    for f in $b/lib/memory.sh $b/lib/network.sh $b/lib/memkeep.sh $b/lib/slim.sh $b/lib/webadmin.sh $b/lib/freeze.sh $b/lib/sleep.sh $b/lib/settings.sh $b/lib/watchdog.sh $b/lib/afterboot.sh $b/lib/appprof.sh $b/lib/container.sh host/$h/boot/veradroid.sh $b/stop.sh; do
        sh -n "$f" || fail "syntax $f"
    done
    grep -q 'weread_cache_guard' "host/$h/boot/veradroid.sh" || fail "$h veradroid.sh missing weread_cache_guard"
    grep -q 'code_cache:2m' "$b/lib/afterboot.sh" || fail "$h afterboot.sh missing 6-dir weread tmpfs"
    grep -q 'index(\$2, wr) == 1' "$b/stop.sh" || fail "$h stop.sh missing weread tmpfs unmount"
    grep -q 'usleep 800000' "$b/lib/sleep.sh" && fail "$h sleep.sh still has upstream 800ms second FULL flash (Decision 3a)"
    grep -q 'sleep\.wake_up' "$b/lib/sleep.sh" || fail "$h sleep.sh does not record sleep.wake_up"
    for k in WIFI_NONET_OFF_MIN WIFI_IDLE_OFF_MIN WIFI_IDLE_BPS KSM NET_OFFLINE_SYNC NET_CHECK_S LOGD_IDLE_STOP WIFI_SAVER_OFF KINDLE_SLIM KFB_TELBLOCK; do
        grep -q "^    $k=" "$b/lib/settings.sh" || fail "$h settings.sh missing default $k"
    done
    [ "$(grep -c "WIFI_PS WIFI_IDLE_OFF_MIN WIFI_IDLE_BPS WIFI_NONET_OFF_MIN KSM NET_OFFLINE_SYNC" "$b/lib/settings.sh")" = 2 ] || fail "$h settings.sh missing publish/apply wiring for WIFI/KSM/NET"
    [ "$(grep -c "APP_COMPILE NET_CHECK_S LOGD_IDLE_STOP WIFI_SAVER_OFF KINDLE_SLIM" "$b/lib/settings.sh")" = 2 ] || fail "$h settings.sh missing publish/apply wiring for NET_CHECK_S/LOGD/WIFI_SAVER_OFF/KINDLE_SLIM"
    [ "$(grep -c "KFB_TELBLOCK" "$b/lib/settings.sh")" -ge 4 ] || fail "$h settings.sh missing full KFB_TELBLOCK wiring"
    grep -q 'notelblock' "$b/lib/settings.sh" || fail "$h settings.sh missing notelblock toggle"
    grep -q 'notelblock' "$b/lib/container.sh" || fail "$h container.sh missing vdshim notelblock wiring"
    grep -q '^    NET_CHECK_S=0 ' "$b/lib/settings.sh" || fail "$h settings.sh: NET_CHECK_S should default to 0"
    grep -q '^    LOGD_IDLE_STOP=1 ' "$b/lib/settings.sh" || fail "$h settings.sh: LOGD_IDLE_STOP should default to 1"
    grep -q '^    WIFI_SAVER_OFF=1 ' "$b/lib/settings.sh" || fail "$h settings.sh: WIFI_SAVER_OFF should default to 1"
    grep -q '^    KINDLE_SLIM=1 ' "$b/lib/settings.sh" || fail "$h settings.sh: KINDLE_SLIM should default to 1"
    grep -q '^    KFB_TELBLOCK=1 ' "$b/lib/settings.sh" || fail "$h settings.sh: KFB_TELBLOCK should default to 1"
    grep -q 'tel_queue_prune' "$b/lib/sleep.sh" || fail "$h sleep.sh missing tel_queue_prune hook"
    grep -q 'wifi\.idleoff' "$b/lib/cmd.sh" && grep -q 'wifi\.saveroff' "$b/lib/cmd.sh" || fail "$h cmd.sh missing manual wifi state cleanup"
    grep -q 'wifi\.nonet' "$b/stop.sh" && grep -q 'net\.offline' "$b/stop.sh" && grep -q 'memkeep\.t' "$b/stop.sh" && grep -q 'logd\.stopped' "$b/stop.sh" && grep -q 'wifi\.saveroff' "$b/stop.sh" || fail "$h stop.sh missing new cleanup files"
    grep -q 'wifi_saver_off' "$b/lib/sleep.sh" && grep -q 'wifi_saver_wake' "$b/lib/sleep.sh" || fail "$h sleep.sh missing wifi_saver hooks"
    grep -q 'FW_SLIM_SERVICES=' "$b/lib/framework.sh" && grep -q 'KINDLE_SLIM' "$b/lib/framework.sh" || fail "$h framework.sh missing KINDLE_SLIM"
    grep -q 'dirty_writeback_centisecs' "$b/lib/memory.sh" && grep -q 'dirty_expire_centisecs' "$b/lib/memory.sh" || fail "$h memory.sh missing dirty writeback tuning"
    grep -q 'logd_idle_sync' "$b/lib/watchdog.sh" && grep -q 'diag\.busy' "$b/lib/watchdog.sh" || fail "$h watchdog.sh missing logd_idle_sync/diag.busy hooks"
    grep -q '^_sup_budget_ok()' "$b/lib/watchdog.sh" && grep -q '_sup_budget_ok epd' "$b/lib/watchdog.sh" && grep -q '_sup_budget_ok input' "$b/lib/watchdog.sh" || fail "$h watchdog.sh missing sliding-window supervision"
    grep -q 'epd\.last_t \$W/input\.last_t' "host/$h/boot/veradroid.sh" && grep -q 'epd\.last_t' "$b/stop.sh" && grep -q 'input\.last_t' "$b/stop.sh" || fail "$h missing last_t cleanup"
    grep -q '\.hostnet\.tmp\.\$\$' "$b/lib/network.sh" || fail "$h network.sh missing atomic hostnet write"
    grep -q '_ab_once_cmd=' "$b/lib/afterboot.sh" || fail "$h afterboot.sh missing batched AB_ONCE"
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

# ---- 5. wifi_idle_tick SSH/ADB/wifi_state guards & settings wiring ----
MI=$T/mi; mkdir -p "$MI/net/wlan0/statistics"
echo "100" > "$MI/net/wlan0/statistics/rx_bytes"
echo "100" > "$MI/net/wlan0/statistics/tx_bytes"
echo "1000.00 0" > "$T/iup"
cat > "$T/itcp" <<'TCP'
  sl  local_address rem_address   st
   0: 00000000:08AE 00000000:0000 0A
   1: 0100007F:08AE 0100007F:C001 01
TCP
echo "0: 00000000000000000000000000000000:08AE 00000000000000000000000000000000:0000 0A" > "$T/itcp6"
out_idle=$(W="$MI" T="$T" WIFI_UPTIME="$T/iup" WIFI_SYS_NET="$MI/net" WIFI_PROC_NET_TCP="$T/itcp" WIFI_PROC_NET_TCP6="$T/itcp6" sh -c '
    t() { echo "$*" >> $W/log; }
    wifi_dev() { echo wlan0; }
    wifi_state() { cat $W/wstate 2>/dev/null || echo 1; }
    wifi_set() { echo "SET $1" >> $W/wset; echo "$1" > $W/wstate; return 0; }
    echo 1 > $W/wstate; : > $W/wset
    . host/pw6/boot/lib/memkeep.sh
    WIFI_NONET_OFF_MIN=0; WIFI_IDLE_OFF_MIN=5; WIFI_IDLE_BPS=512
    # LISTEN (0A) and loopback ESTABLISHED (0100007F) must NOT block idle off
    wifi_idle_tick
    echo "1301.00 0" > "$T/iup"; wifi_idle_tick
    echo "IDLE_OFF=$(tr "\n" ";" < $W/wset) MARK=$([ -f $W/wifi.idleoff ] && echo 1 || echo 0)"
    # App switch wakes Wi-Fi back up
    mem_fg com.tencent.weread.eink
    echo "WAKE=$(tail -n 1 $W/wset) MARK2=$([ -f $W/wifi.idleoff ] && echo 1 || echo 0)"
    # Active non-loopback SSH session on 2222 (08AE, st=01) blocks idle off & resets countdown
    wifi_idle_tick
    echo "   2: 2C1FA8C0:08AE 201FA8C0:C5C1 01" >> "$T/itcp"
    echo "1700.00 0" > "$T/iup"; : > $W/wset; wifi_idle_tick
    echo "SSH_HOLD=$(wc -l < $W/wset | tr -d " ") FILE_SSH=$([ -f $W/wifi.idle ] && echo 1 || echo 0)"
    # Remove SSH session + set adbfwd.id -> adbfwd.id also holds Wi-Fi
    sed -i.bak "/2C1FA8C0:08AE/d" "$T/itcp" 2>/dev/null || grep -v "2C1FA8C0:08AE" "$T/itcp" > "$T/itcp.n" && mv -f "$T/itcp.n" "$T/itcp"
    : > $W/adbfwd.id; wifi_idle_tick
    echo "2100.00 0" > "$T/iup"; wifi_idle_tick
    echo "ADB_HOLD=$(wc -l < $W/wset | tr -d " ")"
    rm -f $W/adbfwd.id
    # If wifi_state is already 0 manually, idle tick must NOT create wifi.idleoff
    echo 0 > $W/wstate
    echo "2200.00 0" > "$T/iup"; wifi_idle_tick
    echo "2600.00 0" > "$T/iup"; wifi_idle_tick
    echo "MAN_OFF=$(wc -l < $W/wset | tr -d " ") MAN_MARK=$([ -f $W/wifi.idleoff ] && echo 1 || echo 0)"
' 2>&1) || fail "wifi_idle_tick test crashed: $out_idle"
echo "$out_idle" | grep -q '^IDLE_OFF=SET 0; MARK=1$' || fail "wifi_idle_tick did not turn off after 5m idle: $out_idle"
echo "$out_idle" | grep -q '^WAKE=SET 1 MARK2=0$' || fail "mem_fg did not wake wifi after idle off: $out_idle"
echo "$out_idle" | grep -q '^SSH_HOLD=0 FILE_SSH=0$' || fail "active SSH session did not protect Wi-Fi from idle off: $out_idle"
echo "$out_idle" | grep -q '^ADB_HOLD=0$' || fail "adbfwd.id did not protect Wi-Fi from idle off: $out_idle"
echo "$out_idle" | grep -q '^MAN_OFF=0 MAN_MARK=0$' || fail "wifi_idle_tick created wifi.idleoff while wifi_state=0: $out_idle"

mkdir -p "$T/set/sys" "$T/set/w/kfb/ctl" "$T/set/w/kfb/home"
out_ws=$(SYS="$T/set/sys" W="$T/set/w" X="$T/set/w/kfb" sh -c '
    t() { echo "$*"; }; epd_send() { :; }; rot_deg() { echo 0; }
    . host/pw6/boot/lib/settings.sh
    settings_load
    printf "WIFI_IDLE_OFF_MIN=5\nWIFI_NONET_OFF_MIN=15\nWIFI_IDLE_BPS=bad!\n" > "$X/ctl/settings.new"
    settings_apply >/dev/null 2>&1
    printf "WIFI_NONET_OFF_MIN=bad!\n" > "$X/ctl/settings.new"
    settings_apply >/dev/null 2>&1
    echo "CONF=$(tr "\n" ";" < $SYS/settings.conf)"
    echo "PUB=$(grep -E "^WIFI_(IDLE|NONET)" $X/settings | tr "\n" ";")"
' 2>&1) || fail "settings wifi wiring test crashed: $out_ws"
echo "$out_ws" | grep -q 'WIFI_IDLE_OFF_MIN=5;' && echo "$out_ws" | grep -q 'WIFI_NONET_OFF_MIN=15;' || fail "settings_apply did not save numeric WIFI_* values: $out_ws"
echo "$out_ws" | grep -q 'bad!' && fail "settings_apply accepted invalid WIFI_* value: $out_ws"
echo "$out_ws" | grep -q 'PUB=.*WIFI_IDLE_OFF_MIN=5;.*WIFI_IDLE_BPS=512;.*WIFI_NONET_OFF_MIN=15;' || fail "settings_publish missing WIFI_IDLE values: $out_ws"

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
    printf "system boot ref cnt = -1\n" > "$SYS_BOOST_NODE"
    cpu_boost_unwedge
    echo "NEG1=$(cat $SYS_BOOST_NODE)"
    printf "system boot ref cnt = -377\n" > "$SYS_BOOST_NODE"
    cpu_boost_unwedge
    echo "NEG377=$(cat $SYS_BOOST_NODE)"
    BOOST_MS=150; ktch_boost_sync
    echo "TB1=$(cat $KTCH_DIR/tb_enable) ORIG=$(cat $W/ktch_tb.orig 2>/dev/null)"
    ktch_boost_restore
    echo "RESTORE=$(cat $KTCH_DIR/tb_enable) LEFT=$([ -f $W/ktch_tb.orig ] && echo 1 || echo 0)"
' 2>&1) || fail "boost test crashed: $out_bst"
echo "$out_bst" | grep -q '^SYS1=disable$' || fail "cpu_boost_unwedge did not write disable: $out_bst"
echo "$out_bst" | grep -q '^NEG1=system boot ref cnt = -1$' || fail "cpu_boost_unwedge touched negative refcnt -1: $out_bst"
echo "$out_bst" | grep -q '^NEG377=system boot ref cnt = -377$' || fail "cpu_boost_unwedge touched negative refcnt -377: $out_bst"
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
grep -q 'int eb = EDGE_BACK && G_EDGE_BACK && !excl' input/vinput.c || grep -q 'excl && !strcmp(G_EB\[t\], "back")' input/vinput.c || fail "vinput.c missing 2.0.22/2.0.78 back-exclude fix"
grep -q 'H > 1800 && EDGE > 0 && EDGE < 160' input/vinput.c || fail "vinput.c missing 2.0.22 tall-panel EDGE scaling"
grep -q 'sensor_sync();' input/vinput.c || fail "vinput.c lost KT7 sensor_sync gating"
for h in pw6 k49 legacy; do
    grep -q 'KFB_REAGL_MIN' "host/$h/boot/lib/appprof.sh" || fail "$h appprof.sh missing 2.0.23 8-key protection"
    grep -q 'home' "host/$h/boot/lib/settings.sh" && grep -q 'ANIM 0' "host/$h/boot/lib/settings.sh" || fail "$h settings.sh missing home ANIM 0"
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

echo "$out_ap7" | grep -q '^WRAP=$' || fail "appprof global protection test crashed: $out_ap7"

# ---- 4. Tier-1 optimizations: parity, BG_RESTRICT, CPU_GOV/BOOST_KHZ, cpuctl, sleep/watchdog polling ----
for h in k49 legacy; do
    cmp -s host/pw6/boot/lib/appslim.sh host/$h/boot/lib/appslim.sh || fail "pw6/$h appslim.sh differ"
    cmp -s host/pw6/boot/lib/appprof.sh host/$h/boot/lib/appprof.sh || fail "pw6/$h appprof.sh differ"
done
for h in pw6 k49 legacy; do
    b=host/$h/boot
    for f in $b/lib/appslim.sh $b/lib/appprof.sh $b/lib/cmd.sh; do
        sh -n "$f" || fail "syntax $f"
    done
    for k in BG_RESTRICT CPU_GOV; do
        grep -q "^    $k=" "$b/lib/settings.sh" || fail "$h settings.sh missing default $k"
        [ "$(grep -c "WIFI_PS WIFI_IDLE_OFF_MIN WIFI_IDLE_BPS WIFI_NONET_OFF_MIN KSM NET_OFFLINE_SYNC BG_RESTRICT CPU_GOV APP_COMPILE" "$b/lib/settings.sh")" = 2 ] || fail "$h settings.sh missing publish/apply wiring for $k"
    done
    grep -q '^    BOOST_KHZ=auto ' "$b/lib/settings.sh" || fail "$h settings.sh BOOST_KHZ default not auto"
    grep -q 'bg_restrict_apply' "$b/lib/afterboot.sh" || fail "$h afterboot.sh missing bg_restrict_apply"
    grep -q 'bg_restrict_apply' "$b/lib/cmd.sh" || fail "$h cmd.sh missing bg_restrict_apply"
    grep -q 'cpu_gov_run_apply' "$b/lib/memory.sh" && grep -q 'cpu_gov_run_restore' "$b/lib/memory.sh" || fail "$h memory.sh missing cpu_gov_run hooks"
    grep -q 'cpu_gov_run_restore' "$b/stop.sh" && grep -q 'cpuctl_cleanup' "$b/stop.sh" || fail "$h stop.sh missing --stale cpu/cpuctl cleanup"
    grep -q 'bg_cpu_tick' "$b/lib/watchdog.sh" && grep -q 'wd_sleep_for' "$b/lib/watchdog.sh" || fail "$h watchdog.sh missing wd_sleep_for/bg_cpu_tick"
    grep -q 'SLEEP_RESUB:-300' "$b/lib/sleep.sh" && grep -q 'SLEEP_POLL_FAST_N:-15' "$b/lib/sleep.sh" && grep -q 'SLEEP_POLL_MAX_S:-30' "$b/lib/sleep.sh" && grep -q 'sp_fast=1' "$b/lib/sleep.sh" || fail "$h sleep.sh missing tiered poll backoff or fast wake re-poll"
done

# 4a. BG_RESTRICT with real outer `sh -c "export ...; $*"` wrapper + stateful mock `cmd` binary
BR=$T/br; mkdir -p "$BR/bin" "$BR/sys/data/system" "$BR/w" "$BR/x" "$BR/appops" "$BR/np"
cat > "$BR/sys/data/system/packages.list" <<'PKGL'
com.veradroid.home 10001 0 /data/data/com.veradroid.home default
com.veradroid.ime 10002 0 /data/data/com.veradroid.ime default
com.tencent.weread.eink 10010 0 /data/data/com.tencent.weread.eink default
com.dragon.read 10011 0 /data/data/com.dragon.read default
com.keep.app 10012 0 /data/data/com.keep.app default
com.preignored.app 10013 0 /data/data/com.preignored.app default
com.ichi2.anki 10014 0 /data/data/com.ichi2.anki default
PKGL
echo "ignore" > "$BR/appops/com.preignored.app"
echo "disabled" > "$BR/np/rb"
printf 'com.keep.app u KEEPALIVE=1\n' > "$BR/x/appprof"
cat > "$BR/bin/cmd" <<EOF
#!/bin/sh
sub=\$1; shift
case "\$sub" in
    appops)
        op=\$1; pkg=\$2
        case "\$op" in
            get)
                v=\$(cat "$BR/appops/\$pkg" 2>/dev/null)
                if [ -n "\$v" ]; then echo "RUN_IN_BACKGROUND: \$v"; else echo "No operations."; fi ;;
            set)
                echo "\$4" > "$BR/appops/\$pkg" ;;
        esac ;;
    netpolicy)
        op=\$1; shift
        case "\$op:\$1" in
            get:restrict-background) echo "Restrict background status is \$(cat "$BR/np/rb")" ;;
            set:restrict-background) [ "\$2" = true ] && echo enabled > "$BR/np/rb" || echo disabled > "$BR/np/rb" ;;
            add:restrict-background-whitelist) : > "$BR/np/wl.\$2" ;;
            remove:restrict-background-whitelist) rm -f "$BR/np/wl.\$2" ;;
        esac ;;
esac
EOF
chmod +x "$BR/bin/cmd"
out_br=$(PATH="$BR/bin:$PATH" W="$BR/w" X="$BR/x" SYS="$BR/sys" BR_DB="$BR" sh -c '
    t() { echo "$*"; }
    appprof_valid_pkg() { case "$1" in ""|*[!A-Za-z0-9._]*) return 1 ;; esac; }
    adb_sh() {
        case "$1" in
            "pm list packages -3")
                printf "package:%s\n" com.tencent.weread.eink com.dragon.read com.keep.app com.preignored.app com.ichi2.anki ;;
            *) /bin/sh -c "export PATH=\"$PATH\"; $*" ;;
        esac
    }
    . host/pw6/boot/lib/memkeep.sh
    BG_RESTRICT=1; bg_restrict_apply >/dev/null
    echo "PASS1_WR=$(cat $BR_DB/appops/com.tencent.weread.eink 2>/dev/null) DR=$(cat $BR_DB/appops/com.dragon.read 2>/dev/null) KP=$(cat $BR_DB/appops/com.keep.app 2>/dev/null) PRE=$(cat $BR_DB/appops/com.preignored.app 2>/dev/null) NP=$(cat $BR_DB/np/rb)"
    echo "LIST1=$(sort $SYS/bgrun.list | tr "\n" ",")"
    echo "WL1=$(ls $BR_DB/np/wl.* 2>/dev/null | sed "s#.*/wl\.##" | sort | tr "\n" ",")"
    printf "com.keep.app u KEEPALIVE=1\ncom.dragon.read u KEEPALIVE=1\n" > $X/appprof
    bg_restrict_apply >/dev/null
    echo "PASS2_DR=$(cat $BR_DB/appops/com.dragon.read 2>/dev/null) LIST2=$(sort $SYS/bgrun.list | tr "\n" ",") WL10011=$([ -f $BR_DB/np/wl.10011 ] && echo 1 || echo 0)"
    BG_RESTRICT=0; bg_restrict_apply >/dev/null
    echo "RESTORE_WR=$(cat $BR_DB/appops/com.tencent.weread.eink 2>/dev/null) PRE=$(cat $BR_DB/appops/com.preignored.app 2>/dev/null) NP=$(cat $BR_DB/np/rb) LIST_GONE=$([ -f $SYS/bgrun.list ] && echo 0 || echo 1)"
' 2>&1) || fail "BG_RESTRICT test crashed: $out_br"
echo "$out_br" | grep -q '^PASS1_WR=ignore DR=ignore KP= PRE=ignore NP=enabled$' || fail "BG_RESTRICT pass1 wrong: $out_br"
echo "$out_br" | grep -q '^LIST1=com.dragon.read,com.tencent.weread.eink,$' || fail "BG_RESTRICT pass1 list wrong: $out_br"
echo "$out_br" | grep -q '^WL1=10001,10002,10012,10014,$' || fail "BG_RESTRICT pass1 whitelist wrong: $out_br"
echo "$out_br" | grep -q '^PASS2_DR=allow LIST2=com.tencent.weread.eink, WL10011=1$' || fail "BG_RESTRICT KEEPALIVE exempt failed: $out_br"
echo "$out_br" | grep -q '^RESTORE_WR=allow PRE=ignore NP=disabled LIST_GONE=1$' || fail "BG_RESTRICT restore failed: $out_br"

# 4b. CPU_GOV (5.x tuned ondemand + schedutil fallback + freeze/thaw/stop lifecycle) and BOOST_KHZ=auto
CGV=$T/cgv; mkdir -p "$CGV/sys/cpu0/cpufreq" "$CGV/sys/cpu1/cpufreq" "$CGV/sys/cpufreq/policy0/ondemand" "$CGV/sys/cpufreq/policy0/schedutil" "$CGV/w"
for c in 0 1; do
    echo "ondemand userspace powersave schedutil" > "$CGV/sys/cpu$c/cpufreq/scaling_available_governors"
    echo "600000 1000000 1400000 1800000 2000000" > "$CGV/sys/cpu$c/cpufreq/scaling_available_frequencies"
    echo 2000000 > "$CGV/sys/cpu$c/cpufreq/cpuinfo_max_freq"
    echo ondemand > "$CGV/sys/cpu$c/cpufreq/scaling_governor"
done
echo 20000 > "$CGV/sys/cpufreq/policy0/ondemand/sampling_rate"
echo 95 > "$CGV/sys/cpufreq/policy0/ondemand/up_threshold"
echo 1 > "$CGV/sys/cpufreq/policy0/ondemand/sampling_down_factor"
echo 0 > "$CGV/sys/cpufreq/policy0/ondemand/ignore_nice_load"
echo 1000 > "$CGV/sys/cpufreq/policy0/schedutil/rate_limit_us"
out_cgv=$(W="$CGV/w" X="$CGV/w" SYS="$CGV/w" CPUFREQ_ROOT="$CGV/sys" CPUFREQ_SYS="$CGV/sys/cpu0/cpufreq" sh -c '
    t() { :; }; lowmem_ram() { return 1; }
    . host/pw6/boot/lib/memory.sh
    . host/pw6/boot/lib/settings.sh
    CPU_UNAME_R=4.9.77-lab126; CPU_GOV=auto; cpu_gov_run_apply
    echo "K49=$(cat $CPUFREQ_ROOT/cpu0/cpufreq/scaling_governor) sr49=$(cat $CPUFREQ_ROOT/cpufreq/policy0/ondemand/sampling_rate)"
    CPU_UNAME_R=5.15.41-lab126; CPU_GOV=auto; cpu_gov_run_apply
    echo "K515=$(cat $CPUFREQ_ROOT/cpu0/cpufreq/scaling_governor),$(cat $CPUFREQ_ROOT/cpu1/cpufreq/scaling_governor) sr=$(cat $CPUFREQ_ROOT/cpufreq/policy0/ondemand/sampling_rate) up=$(cat $CPUFREQ_ROOT/cpufreq/policy0/ondemand/up_threshold) df=$(cat $CPUFREQ_ROOT/cpufreq/policy0/ondemand/sampling_down_factor) ign=$(cat $CPUFREQ_ROOT/cpufreq/policy0/ondemand/ignore_nice_load)"
    cpu_gov_set powersave
    echo "FZ=$(cat $CPUFREQ_ROOT/cpu0/cpufreq/scaling_governor)"
    # Simulate kernel resetting ondemand defaults when leaving ondemand for powersave
    echo 20000 > "$CPUFREQ_ROOT/cpufreq/policy0/ondemand/sampling_rate"
    echo 95 > "$CPUFREQ_ROOT/cpufreq/policy0/ondemand/up_threshold"
    cpu_gov_restore
    echo "THAW=$(cat $CPUFREQ_ROOT/cpu0/cpufreq/scaling_governor) sr=$(cat $CPUFREQ_ROOT/cpufreq/policy0/ondemand/sampling_rate) up=$(cat $CPUFREQ_ROOT/cpufreq/policy0/ondemand/up_threshold)"
    cpu_gov_run_restore
    echo "STOP=$(cat $CPUFREQ_ROOT/cpu0/cpufreq/scaling_governor) sr=$(cat $CPUFREQ_ROOT/cpufreq/policy0/ondemand/sampling_rate) up=$(cat $CPUFREQ_ROOT/cpufreq/policy0/ondemand/up_threshold) LEFT=$([ -f $W/cpu_gov_run.state ] || [ -f $W/cpu_gov.state ] || ls $W/cpu_gov_tune.* >/dev/null 2>&1 && echo 1 || echo 0)"
    # Fallback to tuned schedutil when ondemand unavailable
    echo "powersave schedutil" > "$CPUFREQ_ROOT/cpu0/cpufreq/scaling_available_governors"
    echo "powersave schedutil" > "$CPUFREQ_ROOT/cpu1/cpufreq/scaling_available_governors"
    CPU_GOV=auto; cpu_gov_run_apply
    echo "FB_SC=$(cat $CPUFREQ_ROOT/cpu0/cpufreq/scaling_governor) rl=$(cat $CPUFREQ_ROOT/cpufreq/policy0/schedutil/rate_limit_us)"
    cpu_gov_run_restore
    echo "FB_RST=$(cat $CPUFREQ_ROOT/cpu0/cpufreq/scaling_governor) rl=$(cat $CPUFREQ_ROOT/cpufreq/policy0/schedutil/rate_limit_us)"
    BOOST_KHZ=auto; echo "B_AUTO=$(_gw_boost_khz)"
    BOOST_KHZ=0; echo "B_ZERO=$(_gw_boost_khz)"
    BOOST_KHZ=1000000; echo "B_EXACT=$(_gw_boost_khz)"
    echo 1000000 > "$CPUFREQ_SYS/cpuinfo_max_freq"; echo "600000 800000 1000000" > "$CPUFREQ_SYS/scaling_available_frequencies"
    BOOST_KHZ=auto; echo "B_SMALL=$(_gw_boost_khz)"
' 2>&1) || fail "CPU_GOV/BOOST_KHZ test crashed: $out_cgv"
echo "$out_cgv" | grep -q '^K49=ondemand sr49=20000$' || fail "CPU_GOV=auto touched 4.9 governor/params: $out_cgv"
echo "$out_cgv" | grep -q '^K515=ondemand,ondemand sr=80000 up=80 df=3 ign=1$' || fail "CPU_GOV=auto did not apply tuned ondemand on 5.15: $out_cgv"
echo "$out_cgv" | grep -q '^FZ=powersave$' || fail "cpu_gov_set powersave failed: $out_cgv"
echo "$out_cgv" | grep -q '^THAW=ondemand sr=80000 up=80$' || fail "cpu_gov_restore did not re-tune ondemand after powersave: $out_cgv"
echo "$out_cgv" | grep -q '^STOP=ondemand sr=20000 up=95 LEFT=0$' || fail "cpu_gov_run_restore failed to restore ondemand params or clean state: $out_cgv"
echo "$out_cgv" | grep -q '^FB_SC=schedutil rl=20000$' || fail "5.15 fallback to tuned schedutil failed: $out_cgv"
echo "$out_cgv" | grep -q '^FB_RST=ondemand rl=1000$' || fail "fallback schedutil restore failed: $out_cgv"
echo "$out_cgv" | grep -q '^B_AUTO=1400000$' || fail "BOOST_KHZ=auto did not pick 75pct OPP 1400000: $out_cgv"
echo "$out_cgv" | grep -q '^B_ZERO=0$' || fail "BOOST_KHZ=0 broken: $out_cgv"
echo "$out_cgv" | grep -q '^B_EXACT=1000000$' || fail "BOOST_KHZ=1000000 broken: $out_cgv"
echo "$out_cgv" | grep -q '^B_SMALL=0$' || fail "BOOST_KHZ=auto throttled small <=1.2GHz SoC: $out_cgv"

# 4c. cpuctl (cpu.shares) cgroup throttle / promote / cleanup
CP=$T/cp; mkdir -p "$CP/cg" "$CP/w" "$CP/sys"
: > "$CP/cg/cgroup.procs"; : > "$CP/cg/tasks"
# mkdir hook not needed for vd_bg files if pre-populated, or create pre-populated vd_bg dir + shares file!
mkdir -p "$CP/cg/vd_bg"
: > "$CP/cg/vd_bg/cpu.shares"; : > "$CP/cg/vd_bg/cgroup.procs"; : > "$CP/cg/vd_bg/tasks"
printf 'cgroup %s cgroup rw,cpu,cpuacct 0 0\n' "$CP/cg" > "$CP/mounts"
printf '100.00 0\n' > "$CP/up"
out_cp=$(CP="$CP" W="$CP/w" SYS="$CP/sys" CPU_PROC_MOUNTS="$CP/mounts" WIFI_UPTIME="$CP/up" sh -c '
    t() { :; }
    appprof_valid_pkg() { case "$1" in ""|*[!A-Za-z0-9._]*) return 1 ;; esac; }
    . host/pw6/boot/lib/memkeep.sh
    bg_pkg_pids() { case "$1" in com.read.app) echo 701 ;; com.prot.app) echo 703 ;; esac; }
    bg_pids_protected() { [ "$1" = "703" ]; }
    date() { echo 1000; }
    mem_fg com.read.app; mem_fg com.prot.app; mem_fg home
    bg_cpu_tick
    echo "SHARES=$(cat $CP/cg/vd_bg/cpu.shares) BG=$(tr "\n" "," < $CP/cg/vd_bg/cgroup.procs)"
    echo 701 > "$CP/cg/vd_bg/tasks"
    mem_fg com.read.app
    echo "PROMOTE=$(tr "\n" "," < $CP/cg/cgroup.procs)"
    mem_keep_off
    echo "CLEAN=$([ -f $W/cpuctl.bg ] && echo 1 || echo 0) RMTASKS=$(tr "\n" "," < $CP/cg/tasks)"
' 2>&1) || fail "cpuctl test crashed: $out_cp"
echo "$out_cp" | grep -q '^SHARES=128 BG=701,$' || fail "bg_cpu_tick wrong shares or pids: $out_cp"
echo "$out_cp" | grep -q '^PROMOTE=701,$' || fail "bg_cpu_promote did not promote fg pids: $out_cp"
echo "$out_cp" | grep -q '^CLEAN=0 RMTASKS=701,$' || fail "mem_keep_off did not clean cpuctl state: $out_cp"

# 4d. watchdog calm-reading adaptive sleep
WD=$T/wd; mkdir -p "$WD/w" "$WD/x/ctl" "$WD/x/home"
: > "$WD/w/booted"
out_wd=$(W="$WD/w" X="$WD/x" sh -c '
    alive() { return 0; }
    . host/pw6/boot/lib/watchdog.sh
    echo "NO_TOUCH=$(wd_sleep_for)"
    touch "$X/lasttouch"
    echo "ACTIVE=$(wd_sleep_for)"
    stat() { case "$*" in *lasttouch*) echo 100 ;; *) echo 190 ;; esac; }
    date() { echo 200; }
    echo "CALM=$(wd_sleep_for)"
    alive() { return 1; }
    echo "NOCMD=$(wd_sleep_for)"
    alive() { return 0; }
    : > "$W/fwd.id"
    echo "FWD=$(wd_sleep_for)"
    rm -f "$W/fwd.id"; : > "$W/saver_frozen"
    echo "SAVER=$(wd_sleep_for)"
' 2>&1) || fail "watchdog wd_sleep_for test crashed: $out_wd"
echo "$out_wd" | grep -q '^NO_TOUCH=20$' || fail "wd_sleep_for missing lasttouch should stay 20: $out_wd"
echo "$out_wd" | grep -q '^ACTIVE=20$' || fail "wd_sleep_for active touch should be 20: $out_wd"
echo "$out_wd" | grep -q '^CALM=45$' || fail "wd_sleep_for calm idle did not back off to 45: $out_wd"
echo "$out_wd" | grep -q '^NOCMD=20$' || fail "wd_sleep_for dead cmd.pid should stay 20: $out_wd"
echo "$out_wd" | grep -q '^FWD=20$' || fail "wd_sleep_for fwd.id should be 20: $out_wd"
echo "$out_wd" | grep -q '^SAVER=120$' || fail "wd_sleep_for saver_frozen should be 120: $out_wd"

# 4e. net_sig zero-fork cache hit/invalidation + netpolicy System ready: false NP_UNAVAIL cache
NS=$T/ns; mkdir -p "$NS/bin" "$NS/w" "$NS/sys/wlan0"
cat > "$NS/route" <<'REOF'
Iface	Destination	Gateway	Flags	RefCnt	Use	Metric	Mask	MTU	Window	IRTT
wlan0	00000000	011FA8C0	0003	0	0	0	00000000	0	0	0
REOF
cat > "$NS/fib" <<'FEOF'
Main:
  +-- 0.0.0.0/0 3 0 5
Local:
  +-- 192.168.31.0/24 2 1 2
     +-- 192.168.31.0/26 2 0 2
        |-- 192.168.31.0
           /24 link UNICAST
        |-- 192.168.31.44
           /32 host LOCAL
FEOF
echo 11 > "$NS/sys/wlan0/ifindex"; echo up > "$NS/sys/wlan0/operstate"
echo "nameserver 192.168.31.1" > "$NS/resolv.conf"
cat > "$NS/bin/ip" <<EOF
#!/bin/sh
echo "call \$*" >> "$NS/ip.calls"
case "\$*" in
    route)
        _d=\$(awk '\$2 == "00000000" { print \$1; exit }' "$NS/route")
        [ -n "\$_d" ] && echo "default via 192.168.31.1 dev \$_d" ;;
    "-4 addr show dev wlan0") echo "    inet \$(cat "$NS/ipval")/24 brd 192.168.31.255 scope global wlan0" ;;
esac
EOF
chmod +x "$NS/bin/ip"
echo "192.168.31.44" > "$NS/ipval"
: > "$NS/ip.calls"
out_ns=$(PATH="$NS/bin:$PATH" W="$NS/w" NET_ROUTE_PROC="$NS/route" NET_FIB_PROC="$NS/fib" NET_SYS="$NS/sys" NET_RESOLV="$NS/resolv.conf" NS="$NS" sh -c '
    t() { :; }
    . host/pw6/boot/lib/network.sh
    echo "S1=$(net_sig) CALLS=$(wc -l < $NS/ip.calls | tr -d " ")"
    echo "S2=$(net_sig) CALLS=$(wc -l < $NS/ip.calls | tr -d " ")"
    echo "192.168.31.99" > "$NS/ipval"
    sed "s/192.168.31.44/192.168.31.99/" "$NS/fib" > "$NS/fib.tmp" && mv "$NS/fib.tmp" "$NS/fib"
    echo "S3=$(net_sig) CALLS=$(wc -l < $NS/ip.calls | tr -d " ")"
    echo 12 > "$NS/sys/wlan0/ifindex"
    echo "S4=$(net_sig) CALLS=$(wc -l < $NS/ip.calls | tr -d " ")"
    printf "nameserver 8.8.8.8\n" > "$NS/resolv.conf"
    echo "S5=$(net_sig) CALLS=$(wc -l < $NS/ip.calls | tr -d " ")"
    printf "Iface\tDestination\tGateway\tFlags\n" > "$NS/route"
    echo "S6=$(net_sig) CALLS=$(wc -l < $NS/ip.calls | tr -d " ")"
    echo "S7=$(net_sig) CALLS=$(wc -l < $NS/ip.calls | tr -d " ")"
' 2>&1) || fail "net_sig cache test crashed: $out_ns"
echo "$out_ns" | grep -q '^S1=wlan0 11 192.168.31.44/24 192.168.31.1 192.168.31.1, CALLS=2$' || fail "net_sig pass1 wrong: $out_ns"
echo "$out_ns" | grep -q '^S2=wlan0 11 192.168.31.44/24 192.168.31.1 192.168.31.1, CALLS=2$' || fail "net_sig did not hit cache on pass2: $out_ns"
echo "$out_ns" | grep -q '^S3=wlan0 11 192.168.31.99/24 192.168.31.1 192.168.31.1, CALLS=4$' || fail "net_sig did not invalidate on fib_trie IP change: $out_ns"
echo "$out_ns" | grep -q '^S4=wlan0 12 192.168.31.99/24 192.168.31.1 192.168.31.1, CALLS=6$' || fail "net_sig did not invalidate on ifindex change: $out_ns"
echo "$out_ns" | grep -q '^S5=wlan0 12 192.168.31.99/24 192.168.31.1 8.8.8.8, CALLS=8$' || fail "net_sig did not invalidate on DNS change: $out_ns"
echo "$out_ns" | grep -q '^S6=none CALLS=9$' || fail "net_sig offline route change wrong: $out_ns"
echo "$out_ns" | grep -q '^S7=none CALLS=9$' || fail "net_sig offline cache hit failed: $out_ns"

# NP_UNAVAIL test when netpolicy set restrict-background true stays disabled
BRN=$T/brn; mkdir -p "$BRN/bin" "$BRN/sys/data/system" "$BRN/w" "$BRN/x" "$BRN/appops"
printf 'com.tencent.weread.eink 10010 0 /data/data/com.tencent.weread.eink default\n' > "$BRN/sys/data/system/packages.list"
cat > "$BRN/bin/cmd" <<EOF
#!/bin/sh
sub=\$1; shift
case "\$sub" in
    appops) [ "\$1" = get ] && echo "No operations." || echo "\$4" > "$BRN/appops/\$2" ;;
    netpolicy) echo "NP \$*" >> "$BRN/np.calls"; [ "\$1:\$2" = "get:restrict-background" ] && echo "Restrict background status: disabled"; exit 0 ;;
esac
EOF
chmod +x "$BRN/bin/cmd"
out_np=$(PATH="$BRN/bin:$PATH" W="$BRN/w" X="$BRN/x" SYS="$BRN/sys" BRN="$BRN" sh -c '
    t() { :; }
    appprof_valid_pkg() { case "$1" in ""|*[!A-Za-z0-9._]*) return 1 ;; esac; }
    adb_sh() { case "$1" in "pm list packages -3") echo "package:com.tencent.weread.eink" ;; *) /bin/sh -c "export PATH=\"$PATH\"; $*" ;; esac; }
    . host/pw6/boot/lib/memkeep.sh
    BG_RESTRICT=1
    bg_restrict_apply >/dev/null
    C1=$(wc -l < "$BRN/np.calls" | tr -d " ")
    bg_restrict_apply >/dev/null
    C2=$(wc -l < "$BRN/np.calls" | tr -d " ")
    echo "NP_FILE=$([ -f $SYS/bgrun.netpolicy ] && echo 1 || echo 0) NP_NA=$([ -f $W/bgrun.np_na ] && echo 1 || echo 0) C1=$C1 C2=$C2 APPOPS=$(cat $BRN/appops/com.tencent.weread.eink 2>/dev/null)"
' 2>&1) || fail "NP_UNAVAIL test crashed: $out_np"
echo "$out_np" | grep -q '^NP_FILE=0 NP_NA=1 C1=3 C2=3 APPOPS=ignore$' || fail "NP_UNAVAIL did not cache-skip netpolicy cleanly: $out_np"

# ---- 4f. NET_CHECK_S configurability + idle logd stop/restore ----
NL=$T/nl; mkdir -p "$NL/sys" "$NL/w" "$NL/x/ctl" "$NL/vd/boot"
NET_TEST_SIG="wlan0 11 192.168.31.44/24 192.168.31.1 192.168.31.1,"
out_nl=$(SYS="$NL/sys" W="$NL/w" X="$NL/x" VD="$NL/vd" LOG="$NL/log" NET_UPTIME="$NL/uptime" VD_DEBUGBOOT="$NL/debugboot" NL="$NL" sh -c '
    : > "$LOG"
    echo "5000.00 0.00" > "$NL/uptime"
    . host/pw6/boot/lib/settings.sh
    . host/pw6/boot/lib/network.sh
    . host/pw6/boot/lib/slim.sh

    t() { echo "$*" >> "$LOG"; }
    lowmem_ram() { return 1; }
    ram_kb() { echo 1024000; }
    epd_send() { :; }
    rot_deg() { echo 0; }
    rotate_apply() { :; }
    gestures_write() { :; }
    net_offline_sync() { :; }
    net_sig() { cat "$NL/sig"; }
    net_heal_kick() { echo "$1" >> "$NL/kicks"; }
    alive() {
        case "$1" in
            */pid) [ -f "$NL/alive.c" ] ;;
            */diagboot.pid) [ -f "$NL/alive.db" ] ;;
            *) return 1 ;;
        esac
    }
    adb_sh_t() {
        _to=$1; shift
        echo "ADB $_to $*" >> "$NL/adb.calls"
        return 0
    }
    adb_sh() { echo "ADB - $*" >> "$NL/adb.calls"; return 0; }

    settings_load
    echo "DEF_NC=$NET_CHECK_S DEF_LD=$LOGD_IDLE_STOP"

    # Reject invalid values, accept valid ones, publish cleanly
    printf "NET_CHECK_S=bad!\nLOGD_IDLE_STOP=2\n" > "$X/ctl/settings.new"
    settings_apply >/dev/null 2>&1
    echo "BAD_NC=$NET_CHECK_S BAD_LD=$LOGD_IDLE_STOP"

    printf "NET_CHECK_S=1800\nLOGD_IDLE_STOP=0\n" > "$X/ctl/settings.new"
    settings_apply >/dev/null 2>&1
    echo "SET_NC=$NET_CHECK_S SET_LD=$LOGD_IDLE_STOP"
    grep -q "^NET_CHECK_S=1800$" "$X/settings" && grep -q "^LOGD_IDLE_STOP=0$" "$X/settings" && echo "PUB_SET=ok"

    printf "NET_CHECK_S=default\nLOGD_IDLE_STOP=default\n" > "$X/ctl/settings.new"
    settings_apply >/dev/null 2>&1
    echo "RST_NC=$NET_CHECK_S RST_LD=$LOGD_IDLE_STOP"

    # network.sh: NET_CHECK_S=0 skips periodic probes even after 5000s, but change still triggers
    : > "$NL/kicks"
    echo "wlan0 11 192.168.31.44/24 192.168.31.1 192.168.31.1," > "$NL/sig"
    touch "$W/booted"
    echo "wlan0 11 192.168.31.44/24 192.168.31.1 192.168.31.1," > "$W/net.sig"
    echo "0 ok" > "$W/net.last"
    NET_CHECK_S=0 net_watch_tick
    echo "NC0_KICKS=$(wc -l < "$NL/kicks" | tr -d " ")"
    echo "wlan0 12 192.168.31.44/24 192.168.31.1 192.168.31.1," > "$NL/sig"
    NET_CHECK_S=0 net_watch_tick
    echo "CHG_KICK=$(tr "\n" "," < "$NL/kicks")"
    : > "$NL/kicks"
    echo "0 ok" > "$W/net.last"
    NET_CHECK_S=1800 net_watch_tick
    echo "NC1800_KICK=$(tr "\n" "," < "$NL/kicks")"

    # logd_idle_sync: guarded by booted/debugboot/diagboot/adb/diag/frozen, single stop, restore on 0/default
    rm -f "$W/booted" "$W/logd.stopped" "$NL/adb.calls" "$NL/alive.c" "$NL/alive.db" "$NL/debugboot"
    : > "$NL/adb.calls"
    logd_idle_sync; echo "NO_PID=$(wc -l < "$NL/adb.calls" | tr -d " ")"
    touch "$NL/alive.c"
    logd_idle_sync; echo "PRE_BOOT=$(wc -l < "$NL/adb.calls" | tr -d " ")"
    touch "$W/booted"
    touch "$NL/debugboot"; logd_idle_sync; rm -f "$NL/debugboot"
    touch "$NL/alive.db"; logd_idle_sync; rm -f "$NL/alive.db"
    touch "$W/adbfwd.id"; logd_idle_sync; rm -f "$W/adbfwd.id"
    touch "$W/adb.until"; logd_idle_sync; rm -f "$W/adb.until"
    touch "$W/diag.busy"; logd_idle_sync; rm -f "$W/diag.busy"
    echo "GUARDS=$(wc -l < "$NL/adb.calls" | tr -d " ")"

    touch "$W/frozen"; logd_idle_sync; rm -f "$W/frozen"
    touch "$W/idlefz"; logd_idle_sync; rm -f "$W/idlefz"
    echo "FROZEN_GUARDS=$(wc -l < "$NL/adb.calls" | tr -d " ")"

    logd_idle_sync
    logd_idle_sync
    echo "STOP_CALLS=$(wc -l < "$NL/adb.calls" | tr -d " ") STOPPED=$([ -f $W/logd.stopped ] && echo 1 || echo 0)"
    grep -q "setprop ctl.stop logd" "$NL/adb.calls" && echo "STOP_CMD=ok"

    # settings_apply toggling LOGD_IDLE_STOP=0 starts logd back up immediately
    printf "LOGD_IDLE_STOP=0\n" > "$X/ctl/settings.new"
    settings_apply >/dev/null 2>&1
    echo "APPLY0_CALLS=$(wc -l < "$NL/adb.calls" | tr -d " ") STOPPED_AFTER_0=$([ -f $W/logd.stopped ] && echo 1 || echo 0)"
    grep -q "setprop ctl.start logd" "$NL/adb.calls" && echo "START_CMD=ok"

    # toggling back to default re-stops logd
    printf "LOGD_IDLE_STOP=default\n" > "$X/ctl/settings.new"
    settings_apply >/dev/null 2>&1
    echo "APPLYDEF_CALLS=$(wc -l < "$NL/adb.calls" | tr -d " ") STOPPED_AFTER_DEF=$([ -f $W/logd.stopped ] && echo 1 || echo 0)"
' 2>&1) || fail "NET_CHECK_S / LOGD_IDLE_STOP test crashed: $out_nl"
for pat in \
    "DEF_NC=0 DEF_LD=1" \
    "BAD_NC=0 BAD_LD=1" \
    "SET_NC=1800 SET_LD=0" \
    "PUB_SET=ok" \
    "RST_NC=0 RST_LD=1" \
    "NC0_KICKS=0" \
    "CHG_KICK=change," \
    "NC1800_KICK=periodic," \
    "NO_PID=0" \
    "PRE_BOOT=0" \
    "GUARDS=0" \
    "FROZEN_GUARDS=0" \
    "STOP_CALLS=1 STOPPED=1" \
    "STOP_CMD=ok" \
    "APPLY0_CALLS=2 STOPPED_AFTER_0=0" \
    "START_CMD=ok" \
    "APPLYDEF_CALLS=3 STOPPED_AFTER_DEF=1"; do
    echo "$out_nl" | grep -q "^$pat\$" || fail "NET_CHECK_S/logd assertion '$pat' failed: $out_nl"
done

# Verify wa_adbstart and diag_save restore logd cleanly when logd.stopped was set
WA_T=$T/wa_logd; mkdir -p "$WA_T/w" "$WA_T/x/ctl" "$WA_T/sys/data/misc/adb" "$WA_T/vd" "$WA_T/sys/data/media/0/Diagnostics"
out_wl=$(SYS="$WA_T/sys" W="$WA_T/w" X="$WA_T/x" VD="$WA_T/vd" LOG="$WA_T/log" WA_ADBB="$WA_T/adb" WAT="$WA_T" sh -c '
    : > "$LOG"
    mkdir -p "$WA_ADBB"
    . host/pw6/boot/lib/webadmin.sh
    t() { echo "$*" >> "$LOG"; }
    touch "$W/booted" "$W/logd.stopped"
    wa_adb_ipv6() { return 0; }
    wa_adb_validkeys() { echo "1 QAAAAtest"; }
    wa_adb_fwd_on() { touch "$W/adbfwd.id"; return 0; }
    wa_adb_on() { return 0; }
    chown() { return 0; }
    cut() { case "$*" in */proc/uptime*) echo 5000 ;; *) command cut "$@" ;; esac; }
    adb_sh_t() {
        shift
        echo "ADB_T $*" >> "$WAT/calls"
        case "$*" in *"ro.adb.secure"*) echo 1 ;; esac
        return 0
    }
    adb_sh() { echo "ADB_S $*" >> "$WAT/calls"; return 0; }
    wa_adbstart 10 >/dev/null 2>&1
    echo "WA_STOPPED=$([ -f $W/logd.stopped ] && echo 1 || echo 0)"
    grep -q "setprop ctl.start logd" "$WAT/calls" && echo "WA_START=ok"

    # diag_save restores stopped logd and cleans diag.busy
    . host/pw6/boot/lib/slim.sh
    . host/pw6/boot/lib/watchdog.sh
    kill() { return 0; }   # stub kill -0 "$P" alive
    adb_sh_t() { shift; echo "ADB_T $*" >> "$WAT/calls"; return 0; }
    adb_sh() { echo "ADB_S $*" >> "$WAT/calls"; return 0; }
    echo 999999 > "$W/pid"
    touch "$W/logd.stopped"
    : > "$WAT/calls"
    diag_save >/dev/null 2>&1
    echo "DIAG_BUSY=$([ -f $W/diag.busy ] && echo 1 || echo 0) DIAG_STOPPED=$([ -f $W/logd.stopped ] && echo 1 || echo 0)"
    grep -q "ADB_T setprop ctl.start logd" "$WAT/calls" && echo "DIAG_START=ok"
' 2>&1) || fail "wa_adbstart/diag_save logd restore test crashed: $out_wl"
for pat in "WA_STOPPED=0" "WA_START=ok" "DIAG_BUSY=0 DIAG_STOPPED=0" "DIAG_START=ok"; do
    echo "$out_wl" | grep -q "^$pat\$" || fail "wa_adbstart/diag_save assertion '$pat' failed: $out_wl"
done

# ---- 8. WIFI_SAVER_OFF, KINDLE_SLIM, and vm_tune dirty writeback ----
SW=$T/sw; mkdir -p "$SW/w" "$SW/x/ctl" "$SW/upstart" "$SW/bin"
: > "$SW/upstart/audiomgrd.conf"; : > "$SW/upstart/phd.conf"; : > "$SW/upstart/platformmetricsd.conf"
cat > "$SW/bin/lipc-hash-prop" <<'EOF'
#!/bin/sh
echo " wifi = (1)"
EOF
cat > "$SW/bin/lipc-get-prop" <<'EOF'
#!/bin/sh
echo 0
EOF
cat > "$SW/bin/lipc-set-prop" <<'EOF'
#!/bin/sh
echo "LIPC_SET $*" >> "$W/lipc.calls"
exit 0
EOF
chmod +x "$SW/bin/lipc-"*
cat > "$SW/tcp" <<'TCP'
  sl  local_address rem_address   st tx_queue rx_queue
TCP
out_sw=$(W="$SW/w" X="$SW/x" VD="$SW" SYS="$SW" SWT="$SW" PATH="$SW/bin:$PATH" FW_UPSTART_DIR="$SW/upstart" WIFI_PROC_NET_TCP="$SW/tcp" sh -c '
    LOG=$W/log; : > "$LOG"
    . host/pw6/boot/lib/common.sh
    W="$SWT/w"; X="$SWT/x"; VD="$SWT"; SYS="$SWT"
    . host/pw6/boot/lib/memkeep.sh
    . host/pw6/boot/lib/framework.sh
    . host/pw6/boot/lib/settings.sh
    lowmem() { return 1; }
    lowmem_ram() { return 1; }
    t() { echo "$*" >> "$LOG"; }
    pkg_busy() { [ -f "$W/pkg.busy" ]; }
    wifi_state() { cat "$W/wstate" 2>/dev/null || echo 1; }
    wifi_set() { echo "SET $1" >> "$W/wset"; echo "$1" > "$W/wstate"; return 0; }

    echo 1 > "$W/wstate"; : > "$W/wset"; echo saver > "$W/sleep.cur"
    WIFI_SAVER_OFF=0; wifi_saver_off
    echo "OFF0=$([ -f $W/wifi.saveroff ] && echo 1 || echo 0)"
    WIFI_SAVER_OFF=1
    # Guarded by SSH only when WIFI_SAVER_SSH_GUARD=1 (default ignores zombie/idle SSH)
    echo "   2: 2C1FA8C0:08AE 201FA8C0:C5C1 01" >> "$SWT/tcp"
    WIFI_SAVER_SSH_GUARD=1 wifi_saver_off; echo "SSH_GUARD=$([ -f $W/wifi.saveroff ] && echo 1 || echo 0)"
    WIFI_SAVER_SSH_GUARD=0 wifi_saver_off; echo "SSH_DEF=$([ -f $W/wifi.saveroff ] && echo 1 || echo 0)"
    rm -f "$W/wifi.saveroff"; echo 1 > "$W/wstate"; : > "$W/wset"
    grep -v "2C1FA8C0:08AE" "$SWT/tcp" > "$SWT/tcp.n" && mv -f "$SWT/tcp.n" "$SWT/tcp"
    touch "$W/adb.until"; wifi_saver_off; rm -f "$W/adb.until"
    touch "$W/pkg.busy"; wifi_saver_off; rm -f "$W/pkg.busy"
    echo "GUARDS=$(wc -l < $W/wset | tr -d " ")"
    # Manual off does not set wifi.saveroff
    echo 0 > "$W/wstate"; wifi_saver_off
    echo "MAN0=$([ -f $W/wifi.saveroff ] && echo 1 || echo 0)"
    # Turns off when connected & unguarded, wakes only when active
    echo 1 > "$W/wstate"; wifi_saver_off
    echo "SAVER=$(cat $W/wstate),$([ -f $W/wifi.saveroff ] && echo 1 || echo 0)"
    wifi_saver_wake
    echo "STILL_SAVER=$(cat $W/wstate),$([ -f $W/wifi.saveroff ] && echo 1 || echo 0)"
    echo active > "$W/sleep.cur"; wifi_saver_wake
    echo "WAKE=$(cat $W/wstate),$([ -f $W/wifi.saveroff ] && echo 1 || echo 0)"

    # KINDLE_SLIM gating in fw_services (must never stop minerva_service / minervad / platformmetricsd)
    kindle_ui_mode() { echo freeze; }
    KINDLE_SLIM=1; fw_services
    case " $FW_SERVICES " in *" audiomgrd "*) echo "HAS_AUD" ;; *) echo "NO_AUD" ;; esac
    case " $FW_SERVICES " in *" phd "*) echo "HAS_PHD" ;; *) echo "NO_PHD" ;; esac
    case " $FW_SERVICES " in *" platformmetricsd "*) echo "BAD_PM" ;; *) echo "OK_PM" ;; esac
    case " $FW_SERVICES " in *" minervad "*) echo "BAD_MV" ;; *) echo "OK_MV" ;; esac
    case " $FW_SERVICES " in *" minerva_service "*) echo "BAD_MS" ;; *) echo "OK_MS" ;; esac
    KINDLE_SLIM=0; fw_services
    case " $FW_SERVICES " in *" audiomgrd "*) echo "BAD_KS0" ;; *) echo "OK_KS0" ;; esac

    # settings_apply + settings_publish round-trip for WIFI_SAVER_OFF & KINDLE_SLIM
    mkdir -p "$X/home"
    settings_defaults; settings_publish
    echo "PUB_DEF=$(grep -E "^(WIFI_SAVER_OFF|KINDLE_SLIM)=" $X/settings | tr "\n" ",")"
    printf "WIFI_SAVER_OFF=0\nKINDLE_SLIM=0\n" > "$X/ctl/settings.new"
    settings_apply >/dev/null 2>&1
    echo "APPLY0=$(grep -E "^(WIFI_SAVER_OFF|KINDLE_SLIM)=" $X/settings | tr "\n" ",")"
    printf "WIFI_SAVER_OFF=bogus\n" > "$X/ctl/settings.new"
    settings_apply >/dev/null 2>&1
    echo "APPLYB=$(grep -E "^(WIFI_SAVER_OFF|KINDLE_SLIM)=" $X/settings | tr "\n" ",")"
    printf "WIFI_SAVER_OFF=default\nKINDLE_SLIM=default\n" > "$X/ctl/settings.new"
    settings_apply >/dev/null 2>&1
    echo "APPLYD=$(grep -E "^(WIFI_SAVER_OFF|KINDLE_SLIM)=" $X/settings | tr "\n" ",")"

    # wifi_restore_iface clears wifi.saveroff and restores wirelessEnable
    vd_timeout() { shift; "$@"; }
    touch "$W/wifi.saveroff"
    wifi_restore_iface
    echo "RST_SAVEOFF=$([ -f $W/wifi.saveroff ] && echo 1 || echo 0)"
    grep -q "wirelessEnable 1" "$W/lipc.calls" && echo "RST_WE=ok"
' 2>&1) || fail "WIFI_SAVER_OFF/KINDLE_SLIM test crashed: $out_sw"
for pat in \
    "OFF0=0" \
    "SSH_GUARD=0" \
    "SSH_DEF=1" \
    "GUARDS=0" \
    "MAN0=0" \
    "SAVER=0,1" \
    "STILL_SAVER=0,1" \
    "WAKE=1,0" \
    "HAS_AUD" \
    "HAS_PHD" \
    "OK_PM" \
    "OK_MV" \
    "OK_MS" \
    "OK_KS0" \
    "PUB_DEF=WIFI_SAVER_OFF=1,KINDLE_SLIM=1," \
    "APPLY0=WIFI_SAVER_OFF=0,KINDLE_SLIM=0," \
    "APPLYB=WIFI_SAVER_OFF=0,KINDLE_SLIM=0," \
    "APPLYD=WIFI_SAVER_OFF=1,KINDLE_SLIM=1," \
    "RST_SAVEOFF=0" \
    "RST_WE=ok"; do
    echo "$out_sw" | grep -q "^$pat\$" || fail "WIFI_SAVER_OFF/KINDLE_SLIM assertion '$pat' failed: $out_sw"
done
echo "$out_sw" | grep -qE "NO_AUD|NO_PHD|NO_PM|BAD_MS|BAD_KS0" && fail "KINDLE_SLIM service gating mismatch: $out_sw"

# ---- 11. KFB_TELBLOCK, tel_queue_prune, and live wifi_saver_off ----
AD="$T/adapt"
mkdir -p "$AD/w" "$AD/x/ctl" "$AD/x/home" "$AD/r/system/lib" "$AD/bin" "$AD/data/data/com.tencent.weread.eink/files/BusReport/backup/BusReport"
out_ad=$(W="$AD/w" X="$AD/x" VD="$AD" SYS="$AD" R="$AD/r" ADT="$AD" PATH="$SW/bin:$PATH" WIFI_PROC_NET_TCP="$SW/tcp" sh -c '
    LOG=$W/log; : > "$LOG"
    . host/pw6/boot/lib/common.sh
    W="$ADT/w"; X="$ADT/x"; VD="$ADT"; SYS="$ADT"; R="$ADT/r"
    . host/pw6/boot/lib/memkeep.sh
    . host/pw6/boot/lib/container.sh
    . host/pw6/boot/lib/settings.sh
    t() { echo "$*" >> "$LOG"; }
    lowmem() { return 1; }
    lowmem_ram() { return 1; }
    wifi_state() { cat "$W/wstate" 2>/dev/null || echo 1; }
    wifi_set() { echo "SET $1" >> "$W/wset"; echo "$1" > "$W/wstate"; return 0; }
    epd_send() { echo "EPD $*" >> "$W/epd.calls"; }

    settings_defaults; settings_publish
    echo "DEF=$(grep "^KFB_TELBLOCK=" $X/settings)"
    echo "NOTEL_DEF=$([ -f $X/notelblock ] && echo 1 || echo 0)"
    printf "KFB_TELBLOCK=0\n" > "$X/ctl/settings.new"
    settings_apply >/dev/null 2>&1
    echo "APP0=$(grep "^KFB_TELBLOCK=" $X/settings)"
    echo "NOTEL0=$([ -f $X/notelblock ] && echo 1 || echo 0)"
    printf "KFB_TELBLOCK=bogus\n" > "$X/ctl/settings.new"
    settings_apply >/dev/null 2>&1
    echo "APPB=$(grep "^KFB_TELBLOCK=" $X/settings)"
    printf "KFB_TELBLOCK=default\n" > "$X/ctl/settings.new"
    settings_apply >/dev/null 2>&1
    echo "APPD=$(grep "^KFB_TELBLOCK=" $X/settings)"
    echo "NOTELD=$([ -f $X/notelblock ] && echo 1 || echo 0)"

    KFB_TELBLOCK=0; vdshim_prepare; echo "PREP0=$([ -f $X/notelblock ] && echo 1 || echo 0)"
    KFB_TELBLOCK=1; vdshim_prepare; echo "PREP1=$([ -f $X/notelblock ] && echo 1 || echo 0)"

    # tel_queue_prune clears stale wr-BusReport-*.log ONLY while frozen AND telblock enabled
    BQ="$SYS/data/data/com.tencent.weread.eink/files/BusReport/backup/BusReport"
    touch "$BQ/wr-BusReport-1.log" "$BQ/keep.txt"
    tel_queue_prune
    echo "TQ_UNFROZEN=$([ -f "$BQ/wr-BusReport-1.log" ] && echo 1 || echo 0)"
    touch "$W/saver_frozen" "$X/notelblock"
    tel_queue_prune
    echo "TQ_OFF=$([ -f "$BQ/wr-BusReport-1.log" ] && echo 1 || echo 0)"
    rm -f "$X/notelblock"
    tel_queue_prune
    echo "TQ_PRUNED=$([ -f "$BQ/wr-BusReport-1.log" ] && echo 1 || echo 0),$([ -f "$BQ/keep.txt" ] && echo 1 || echo 0)"

    # wifi_saver_off honors live $X/settings override even if startup env still holds 1
    echo 1 > "$W/wstate"; : > "$W/wset"; echo saver > "$W/sleep.cur"
    WIFI_SAVER_OFF=1
    printf "WIFI_SAVER_OFF=0\n" > "$X/settings"
    wifi_saver_off
    echo "LIVE_WS0=$(wc -l < $W/wset | tr -d " "),$([ -f $W/wifi.saveroff ] && echo 1 || echo 0)"
    printf "WIFI_SAVER_OFF=1\n" > "$X/settings"
    wifi_saver_off
    echo "LIVE_WS1=$(cat $W/wstate),$([ -f $W/wifi.saveroff ] && echo 1 || echo 0)"
' 2>&1) || fail "telblock/tel_queue_prune/live-ws test crashed: $out_ad"
for pat in \
    "DEF=KFB_TELBLOCK=1" \
    "NOTEL_DEF=0" \
    "APP0=KFB_TELBLOCK=0" \
    "NOTEL0=1" \
    "APPB=KFB_TELBLOCK=0" \
    "APPD=KFB_TELBLOCK=1" \
    "NOTELD=0" \
    "PREP0=1" \
    "PREP1=0" \
    "TQ_UNFROZEN=1" \
    "TQ_OFF=1" \
    "TQ_PRUNED=0,1" \
    "LIVE_WS0=0,0" \
    "LIVE_WS1=0,1"; do
    echo "$out_ad" | grep -q "^$pat\$" || fail "telblock assertion '$pat' failed: $out_ad"
done

# ---- 12. Sliding-window supervision, atomic hostnet_write, and batched AB_ONCE ----
SB=$T/sup
mkdir -p "$SB/w" "$SB/vd/bin" "$SB/r/etc" "$SB/x"
printf '#!/bin/sh\nexit 0\n' > "$SB/vd/bin/veradroid-epd"
chmod +x "$SB/vd/bin/veradroid-epd"
out_sb=$(W="$SB/w" VD="$SB/vd" X="$SB/x" SB="$SB" sh -c '
    LOG=$W/log; : > "$LOG"
    t() { echo "$*" >> "$LOG"; }
    alive() { [ -f "$1" ] && kill -0 "$(cat "$1" 2>/dev/null)" 2>/dev/null; }
    display_start() { echo "DISP" >> "$SB/calls"; sleep 5 >/dev/null 2>&1 & echo $! > "$W/epd.pid"; }
    epd_send() { echo "EPD $*" >> "$SB/calls"; }
    . host/pw6/boot/lib/watchdog.sh

    WD_UPTIME=$SB/up
    # Burst of 3 crashes within <30s -> restarted 3 times, 4th blocked by 30s cooldown
    echo "10.00 1" > "$WD_UPTIME"; echo 999999 > "$W/epd.pid"
    helpers_supervise; p1=$(cat "$W/epd.pid"); kill "$p1" 2>/dev/null; wait "$p1" 2>/dev/null || true
    echo "15.00 1" > "$WD_UPTIME"
    helpers_supervise; p2=$(cat "$W/epd.pid"); kill "$p2" 2>/dev/null; wait "$p2" 2>/dev/null || true
    echo "20.00 1" > "$WD_UPTIME"
    helpers_supervise; p3=$(cat "$W/epd.pid"); kill "$p3" 2>/dev/null; wait "$p3" 2>/dev/null || true
    echo "25.00 1" > "$WD_UPTIME"
    helpers_supervise
    echo "COOLDOWN=$(grep -c "^DISP$" "$SB/calls"),$(cat "$W/epd.restarts")"

    # After 30s cooldown (<120s), retry recovers without giving up forever
    echo "55.00 1" > "$WD_UPTIME"
    helpers_supervise; p4=$(cat "$W/epd.pid"); kill "$p4" 2>/dev/null; wait "$p4" 2>/dev/null || true
    echo "RECOVER=$(grep -c "^DISP$" "$SB/calls"),$(cat "$W/epd.restarts"),$(grep -c "^EPD REDRAW$" "$SB/calls")"

    # >=120s healthy runtime resets window counter back to #1
    echo "200.00 1" > "$WD_UPTIME"
    helpers_supervise; p5=$(cat "$W/epd.pid"); kill "$p5" 2>/dev/null; wait "$p5" 2>/dev/null || true
    echo "RESET=$(cat "$W/epd.restarts")"

    # Corrupt/clock-regressed budget files recover cleanly without wedge
    echo "garbage" > "$W/input.restarts"; echo "99999" > "$W/input.last_t"
    _sup_budget_ok input
    echo "SANITY=$?,$(cat "$W/input.restarts"),$(cat "$W/input.last_t")"

    # Atomic hostnet_write: writes 0644, filters IPv6, leaves zero tmp files, handles missing resolv.conf
    . host/pw6/boot/lib/network.sh
    ip() {
        case "$*" in
            route) printf "default via 192.168.1.1 dev wlan0\n" ;;
            "-4 addr show dev wlan0") printf "    inet 192.168.1.42/24 brd 192.168.1.255 scope global wlan0\n" ;;
        esac
    }
    mkdir -p "$SB/etc"
    printf "nameserver 240c::6666\nnameserver 1.1.1.1\n" > "$SB/etc/resolv.conf"
    readlink() { [ "$2" = /etc/resolv.conf ] && { echo "$SB/etc/resolv.conf"; return 0; }; command readlink "$@"; }
    ANDROID_DNS="223.5.5.5"
    hostnet_write
    echo "HN_RC=$?"
    echo "HN_DNS=$(grep "^dns=" "$X/hostnet" | tr "\n" ",")"
    echo "HN_TMP=$(ls -A "$X" | grep -c "\.hostnet\.tmp" || true)"
    echo "HN_PERM=$(ls -l "$X/hostnet" | cut -c1-10)"
    rm -f "$SB/etc/resolv.conf"
    hostnet_write
    echo "HN_NORES=$?"
' 2>&1) || fail "watchdog/hostnet test crashed: $out_sb"
for pat in \
    "COOLDOWN=3,3" \
    "RECOVER=4,4,4" \
    "RESET=1" \
    "SANITY=0,1,200" \
    "HN_RC=0" \
    "HN_DNS=dns=223.5.5.5,dns=1.1.1.1," \
    "HN_TMP=0" \
    "HN_PERM=-rw-r--r--" \
    "HN_NORES=0"; do
    echo "$out_sb" | grep -q "^$pat\$" || fail "watchdog/hostnet assertion '$pat' failed: $out_sb"
done

# Batched AB_ONCE round-trip count across pw6 and legacy after_boot
for h_ab in pw6 legacy; do
    for lm_flag in 1 0; do
        AB=$T/ab_${h_ab}_${lm_flag}
        mkdir -p "$AB/w" "$AB/x/ctl" "$AB/sys/data/system/users/0" "$AB/sys/data/media/0" "$AB/vd/state"
        echo "v-test" > "$AB/sys/version"
        printf '%s\n' '<setting name="show_ime_with_hard_keyboard" value="1" />' > "$AB/sys/data/system/users/0/settings_secure.xml"
        printf '[1] epd: 1072x1448+0+0 mode=1 wfm=2 full=1 anim=0 -> 0 (1 ms)\n' > "$AB/w/epd.log"
        : > "$AB/sys/data/system/packages.list"
        out_ab=$(W="$AB/w" X="$AB/x" SYS="$AB/sys" VD="$AB/vd" LOG="$AB/log" AB="$AB" LM="$lm_flag" HAB="$h_ab" sh -c '
            : > "$LOG"; touch "$AB/x/ctl/booted"
            t() { echo "$*" >> "$LOG"; }
            cut() { case "$*" in */proc/uptime*) echo 100 ;; *) command cut "$@" ;; esac; }
            awk() { case "$*" in */proc/meminfo*) echo 1048576 ;; *) command awk "$@" ;; esac; }
            binder_repair() { return 0; }
            boot_data_check() { return 0; }
            docs_verify() { return 0; }
            klib_rw() { return 0; }
            media_rw() { return 0; }
            media_verify() { return 0; }
            epd_send() { return 0; }
            slim_after_boot() { return 0; }
            weread_xlog_tmpfs() { return 0; }
            unknown_sources_allow() { return 0; }
            proc_limit_apply() { return 0; }
            lmk_tune() { return 0; }
            trust_unlock() { return 0; }
            upload_dir_fix() { return 0; }
            appdata_owner_fix() { return 0; }
            saver_dir_fix() { return 0; }
            home_aot() { return 0; }
            dns_apply() { return 0; }
            pkg_installed() { return 1; }
            lowmem() { return "$LM"; }
            lowmem_ram() { return 1; }
            heap_values() { echo "128m 256m"; }
            touch "$AB/sys/data/.vd-anim-zero"
            sleep 10 >/dev/null 2>&1 & P=$!; echo "$P" > "$AB/w/pid"
            . "host/$HAB/boot/lib/afterboot.sh"
            adb_sh() {
                echo "$*" >> "$AB/adb.calls"
                case "$*" in
                    *__BOOT__*) echo "__BOOT__ __MC_STOP__" ;;
                    *boot_completed*) echo 1 ;;
                esac
                return 0
            }
            ab_stopping() { return 0; }
            after_boot
            ab_cnt=$(grep -c "hide_error_dialogs" "$AB/adb.calls" || true)
            has_low=$(grep -c "com.android.printspooler" "$AB/adb.calls" || true)
            grep "hide_error_dialogs" "$AB/adb.calls" | sh -n && syn_ok=1 || syn_ok=0
            : > "$AB/adb.calls"
            after_boot
            ab_cnt2=$(grep -c "hide_error_dialogs" "$AB/adb.calls" || true)
            kill "$P" 2>/dev/null; wait "$P" 2>/dev/null || true
            echo "AB_CALLS=$ab_cnt LOW=$has_low SYN=$syn_ok AB2=$ab_cnt2 MARK=$(cat "$AB/sys/data/.vd-afterboot" 2>/dev/null) MS=${MEDIA_STOPPED:-0}"
        ' 2>&1) || fail "after_boot ($h_ab lm=$lm_flag) test crashed: $out_ab"
        want_low=$([ "$lm_flag" = 0 ] && echo 1 || echo 0)
        want_ms=$([ "$h_ab" = legacy ] && echo 1 || echo 0)
        echo "$out_ab" | grep -q "^AB_CALLS=1 LOW=$want_low SYN=1 AB2=0 MARK=v-test MS=$want_ms\$" || fail "after_boot ($h_ab lm=$lm_flag) assertion failed: $out_ab"
    done
done

# Wi-Fi exit code 0 fix, memkeep status sync, status.sh cache/no-fork optimization, and fast deep-sleep wake re-poll
for h_fx in pw6 k49 legacy; do
    FX=$T/fx_${h_fx}
    mkdir -p "$FX/bin" "$FX/w" "$FX/x/ctl" "$FX/vd" "$FX/sys/data/data/com.tencent.weread.eink"
    echo "2.0.40" > "$FX/vd/version"
    echo "${h_fx}-test" > "$FX/vd/image-class"
    echo "notify" > "$FX/vd/autoupdate"
    echo "version=2.0.41" > "$FX/vd/update.available"
    printf 'KFB_INVERT=1\nWIFI_SAVER_OFF=1\n' > "$FX/x/settings"

    cat > "$FX/bin/lipc-hash-prop" <<'EOF'
#!/bin/sh
echo "H $* :: $(cat)" >> "$FX_LOG"
printf '\twan = (0)\n\twifi = (0)\n'
exit 0
EOF
    cat > "$FX/bin/lipc-set-prop" <<'EOF'
#!/bin/sh
echo "S $*" >> "$FX_LOG"
exit 0
EOF
    cat > "$FX/bin/lipc-get-prop" <<'EOF'
#!/bin/sh
[ "$1" = -s ] && shift
echo "G $1 $2" >> "$FX_LOG"
case "$2" in
    battLevel) echo 85 ;;
    isCharging) echo 0 ;;
    flIntensity) echo 5 ;;
    flMaxIntensity) echo 24 ;;
    currentAmberLevel) echo 3 ;;
    screenSaverTimeout) echo 600 ;;
    flAuto) echo 0 ;;
    alsLux) echo -1 ;;
    wirelessEnable) echo 1 ;;
    *) exit 1 ;;
esac
EOF
    cat > "$FX/bin/ifconfig" <<'EOF'
#!/bin/sh
case "$1" in
    wlan0) printf 'wlan0     Link encap:Ethernet\n          inet addr:192.168.31.44  Bcast:192.168.31.255  Mask:255.255.255.0\n' ;;
    eth0) printf 'eth0: flags=4163<UP>\n        inet 10.0.2.15  netmask 255.255.255.0\n' ;;
    *) exit 1 ;;
esac
EOF
    chmod +x "$FX/bin/"*

    # 1) wifi_set 0 must return 0 even when disableInterfaces is used; memkeep must sync status_write
    awk '/^wifi_dis\(\)/{f=1} /^wifi_restore_iface\(\)/{exit} f' "host/$h_fx/boot/lib/common.sh" > "$FX/wifi.sh"
    out_wf=$(PATH="$FX/bin:$PATH" W="$FX/w" X="$FX/x" SYS="$FX/sys" VD="$FX/vd" FX="$FX" FX_LOG="$FX/lipc.log" HFX="$h_fx" sh -c '
        : > "$FX_LOG"
        t() { echo "LOG $*" >> "$W/t.log"; }
        type vd_timeout >/dev/null 2>&1 || vd_timeout() { shift; "$@"; }
        . "$FX/wifi.sh"
        . "host/$HFX/boot/lib/memkeep.sh"
        sw_cnt=0
        status_write() { sw_cnt=$((sw_cnt + 1)); }
        wifi_state() { echo 1; }
        echo saver > "$W/sleep.cur"
        wifi_set 0; rc0=$?
        wifi_set 1; rc1=$?
        wifi_saver_off; has_so=0; [ -f "$W/wifi.saveroff" ] && has_so=1
        rm -f "$W/sleep.cur"
        wifi_saver_wake; has_so_after=0; [ -f "$W/wifi.saveroff" ] && has_so_after=1
        touch "$W/wifi.idleoff"
        wifi_idle_wake; has_io_after=0; [ -f "$W/wifi.idleoff" ] && has_io_after=1
        WIFI_IDLE_OFF_MIN=1; WIFI_NONET_OFF_MIN=1
        echo none > "$W/net.sig"
        echo 100 > "$W/wifi.nonet"
        wifi_nonet_tick
        echo 1000 100000 100 > "$W/wifi.idle"
        mkdir -p "$W/sysnet/wlan0/statistics"
        echo 50000 > "$W/sysnet/wlan0/statistics/rx_bytes"
        echo 50000 > "$W/sysnet/wlan0/statistics/tx_bytes"
        echo "2000 10" > "$W/up"
        wifi_dev() { echo wlan0; }
        WIFI_SYS_NET="$W/sysnet"; WIFI_UPTIME="$W/up"
        wifi_idle_tick
        echo "RC0=$rc0 RC1=$rc1 SO=$has_so SOA=$has_so_after IOA=$has_io_after SW=$sw_cnt"
    ' 2>&1) || fail "$h_fx wifi_set/memkeep test crashed: $out_wf"
    echo "$out_wf" | grep -q '^RC0=0 RC1=0 SO=1 SOA=0 IOA=0 SW=5$' || fail "$h_fx wifi_set/memkeep assertion failed: $out_wf"
    grep -q 'wifi = (1)' "$FX/lipc.log" || fail "$h_fx wifi_set 0 did not write disableInterfaces wifi=(1)"

    # 2) status_write caching (fl.max, status.noals), HAS_WARMTH=0 skip, _st_ip parsing, pure-shell reads
    : > "$FX/lipc.log"
    out_st=$(PATH="$FX/bin:$PATH" W="$FX/w" X="$FX/x" SYS="$FX/sys" VD="$FX/vd" FX_LOG="$FX/lipc.log" HAS_WARMTH=0 LOWMEM=off HFX="$h_fx" sh -c '
        t() { :; }
        lowmem() { return 1; }
        kindle_ui_mode() { echo keep; }
        wifi_state() { echo 0; }
        wifi_ps_state() { echo on; }
        . "host/$HFX/boot/lib/status.sh"
        BAT_PS_DIR="$W/empty_ps"; mkdir -p "$BAT_PS_DIR"
        status_write
        ip_eth=$(_st_ip eth0)
        status_write
        cat "$X/ctl/status"
        echo "ETH_IP=$ip_eth"
    ' 2>&1) || fail "$h_fx status_write test crashed: $out_st"
    for pat in \
        "battery=85" \
        "light=5" \
        "lightmax=24" \
        "warmth=0" \
        "wifi=0" \
        "invert=1" \
        "lanip=192.168.31.44" \
        "sysversion=2.0.40" \
        "imageclass=${h_fx}-test" \
        "autoupdate=notify" \
        "update_available=2.0.41" \
        "haswarmth=0" \
        "haslightauto=0" \
        "wifips=on" \
        "ETH_IP=10.0.2.15"; do
        echo "$out_st" | grep -q "^$pat\$" || fail "$h_fx status_write missing '$pat': $out_st"
    done
    grep -q 'currentAmberLevel' "$FX/lipc.log" && fail "$h_fx status_write queried currentAmberLevel with HAS_WARMTH=0"
    [ "$(grep -c 'flMaxIntensity' "$FX/lipc.log")" -eq 1 ] || fail "$h_fx status_write did not cache fl.max"
    [ "$(grep -c 'alsLux' "$FX/lipc.log")" -eq 1 ] || fail "$h_fx status_write did not cache status.noals"

    # 3) sleep_poll_saver fast 300ms re-poll after suspend gap (sp_wdt - sp_udt >= 3)
    out_sp=$(W="$FX/w" X="$FX/x" SYS="$FX/sys" VD="$FX/vd" FX="$FX" HFX="$h_fx" sh -c '
        sleep_plog() { :; }
        t() { :; }
        . "host/$HFX/boot/lib/sleep.sh"
        echo saver > "$W/sleep.cur"
        touch "$W/sleep.pid"
        me=$$
        echo 0 > "$FX/sp.step"
        sleep_raw_state() {
            s=0; [ -r "$FX/sp.step" ] && read -r s < "$FX/sp.step"
            s=$((s + 1))
            echo "$s" > "$FX/sp.step"
            case "$s" in
                1|2) echo "__TIMEOUT__" ;;
                *) echo "active" ;;
            esac
        }
        date() {
            s=0; [ -r "$FX/sp.step" ] && read -r s < "$FX/sp.step"
            case "$s" in
                1) echo 100 ;;
                2) echo 110 ;;
                *) echo 111 ;;
            esac
        }
        echo "50.00 50.00" > "$FX/up"
        printf "cpu  10 0 10 100 0 0 0\n" > "$FX/stat"
        SLEEP_UPTIME="$FX/up"; SLEEP_STAT="$FX/stat"
        SLEEP_POLL_FAST_N=0; SLEEP_POLL_MED_N=0; SLEEP_POLL_SLOW_S=9
        sleep() { echo "S:$1" >> "$FX/slp.log"; }
        usleep() { echo "U:$1" >> "$FX/slp.log"; }
        sleep_apply() { echo "APPLY:$1" >> "$FX/slp.log"; echo "$1" > "$W/sleep.cur"; }
        sleep_poll_saver
        echo "STEPS=$(cat "$FX/sp.step")"
        tr "\n" " " < "$FX/slp.log"
        echo
    ' 2>&1) || fail "$h_fx sleep_poll_saver fast re-poll crashed: $out_sp"
    echo "$out_sp" | grep -q 'STEPS=3' || fail "$h_fx sleep_poll_saver did not wake on fast re-poll: $out_sp"
    echo "$out_sp" | grep -q 'S:9 S:9 U:300000 APPLY:active' || fail "$h_fx sleep_poll_saver sequence wrong: $out_sp"

    # 4) stop.sh cleans up fl.max and status.noals
    grep -q 'W/fl.max' "host/$h_fx/boot/stop.sh" && grep -q 'W/status.noals' "host/$h_fx/boot/stop.sh" || fail "$h_fx stop.sh missing fl.max/status.noals cleanup"
done

# ---- Upstream v2.0.72 Group 1 & Group 2 merge checks ----
for h_up in pw6 k49 legacy; do
    b_up="host/$h_up/boot"
    U="$T/up-$h_up"
    mkdir -p "$U/bin" "$U/w/kfb/ctl" "$U/sys/data/app/vmdl123.tmp" "$U/sys/data/local/tmp" "$U/sys/data/system" "$U/sys/data/data" "$U/sys/data/user/0" "$U/vd/state" "$U/vd/tmp/sub"
    echo kt7 > "$U/sys/model"
    : > "$U/sys/data/local/tmp/foo.apk"
    : > "$U/sys/data/local/tmp/fresh.apk"
    : > "$U/sys/data/local/tmp/aot-bar.tar.gz"
    : > "$U/sys/data/local/tmp/keep.txt"
    : > "$U/vd/state/ota-2.0.72.tar.gz"
    : > "$U/vd/state/keep.state"
    : > "$U/vd/tmp/sub/junk"
    touch -t 202001010000 "$U/sys/data/app/vmdl123.tmp" "$U/sys/data/local/tmp/foo.apk" "$U/sys/data/local/tmp/aot-bar.tar.gz"

    # A) Group 1 wiring across host scripts
    grep -q 'hostsvc_kick' "$b_up/../boot/action.sh" 2>/dev/null || grep -q 'hostsvc_kick' "$b_up/action.sh" || fail "$h_up action.sh missing hostsvc_kick"
    grep -q 'HostService' "$b_up/lib/cmd.sh" && grep -q 'hostsvc_kick)' "$b_up/lib/cmd.sh" || fail "$h_up cmd.sh missing hostsvc_kick handler"
    grep -q 'touch "\$W/wifi\.useroff"' "$b_up/lib/cmd.sh" || fail "$h_up cmd.sh missing wifi.useroff on wifi 0"
    grep -q 'wifi_wifid_heal' "$b_up/veradroid.sh" || fail "$h_up veradroid.sh missing wifi_wifid_heal"
    grep -q 'wifi\.useroff' "$b_up/lib/memkeep.sh" || fail "$h_up memkeep.sh missing wifi.useroff clear in wifi_saver_off"
    grep -q 'wifi\.wason' "$b_up/lib/sleep.sh" && grep -q 'HostService' "$b_up/lib/sleep.sh" || fail "$h_up sleep.sh missing wifi.wason / HostService wake keepalive"
    grep -q 'wifi_wake_heal' "$b_up/lib/network.sh" && grep -q 'wifi\.wason' "$b_up/lib/network.sh" || fail "$h_up network.sh missing wifi_wake_heal / wifi.wason"
    for f_cl in 'wifi\.useroff' 'wifi\.wason' 'compile\.settle' 'st\.online_fail'; do
        grep -q "$f_cl" "$b_up/stop.sh" || fail "$h_up stop.sh missing cleanup for $f_cl"
    done

    # B) wifi_restore_iface preserves wifi.useroff as airplane mode and clears disableInterfaces + saveroff/idleoff
    touch "$U/w/wifi.useroff" "$U/w/wifi.saveroff" "$U/w/wifi.idleoff"
    cat > "$U/bin/lipc-set-prop" <<'EOF'
#!/bin/sh
echo "LIPC:$*" >> "$U_WRI"
EOF
    cat > "$U/bin/lipc-hash-prop" <<'EOF'
#!/bin/sh
read -r body
echo "HASH:$*|$body" >> "$U_WRI"
EOF
    chmod +x "$U/bin/lipc-set-prop" "$U/bin/lipc-hash-prop"
    : > "$U/wri.log"
    sed -n '/^wifi_restore_iface() {/,/^}/p' "$b_up/lib/common.sh" > "$U/fn-wri.sh"
    out_wri=$(PATH="$U/bin:$PATH" U="$U" U_WRI="$U/wri.log" sh -c '
        W="$U/w"; t() { echo "T:$*" >> "$U/wri.log"; }; vd_timeout() { shift; "$@"; }
        wifi_dis() { case "$1" in wifi) echo 1 ;; wan) echo 0 ;; esac; }
        wifi_set() { echo "WSET:$*" >> "$U/wri.log"; return 0; }
        . "$U/fn-wri.sh"
        wifi_restore_iface
    ' 2>&1) || fail "$h_up wifi_restore_iface crashed: $out_wri"
    [ -f "$U/w/wifi.useroff" ] && [ ! -f "$U/w/wifi.saveroff" ] && [ ! -f "$U/w/wifi.idleoff" ] || fail "$h_up wifi_restore_iface wrong flag cleanup"
    grep -q 'HASH:com.lab126.cmd disableInterfaces|{ wan = (0), wifi = (0) }' "$U/wri.log" || fail "$h_up wifi_restore_iface did not clear disableInterfaces: $(cat "$U/wri.log")"
    grep -q 'LIPC:-i com.lab126.cmd wirelessEnable 0' "$U/wri.log" || fail "$h_up wifi_restore_iface did not set wirelessEnable 0 on useroff: $(cat "$U/wri.log")"

    # C) Battery /dev/kfb/ctl/batt sync (status_batt_write + bat_poke_tick)
    sed -n '/^status_batt_write() {/,/^}/p' "$b_up/lib/status.sh" > "$U/fn-bat.sh"
    out_bat=$(U="$U" sh -c '
        X="$U/w/kfb"; W="$U/w"; SYS="$U/sys"
        t() { :; }
        . "$U/fn-bat.sh"
        status_batt_write 73 1
        cat "$X/ctl/batt"
    ' 2>&1) || fail "$h_up status_batt_write crashed: $out_bat"
    printf '%s\n' "$out_bat" | grep -q '^battery=73$' && printf '%s\n' "$out_bat" | grep -q '^charging=1$' || fail "$h_up status_batt_write output wrong: $out_bat"
    grep -q 'status_batt_write' "$b_up/lib/status.sh" && grep -q 'status_batt_write' "$b_up/lib/watchdog.sh" || fail "$h_up missing status_batt_write wiring"

    # D) KFB_QPASS=0 & KFB_IMG smooth preset wiring (pw6 / k49)
    case "$h_up" in
        pw6|k49)
            grep -q '^    KFB_QPASS=0 ' "$b_up/lib/settings.sh" || fail "$h_up settings.sh missing KFB_QPASS=0 default"
            grep -q 'KFB_QPASS' "$b_up/lib/container.sh" || fail "$h_up container.sh missing --qpass KFB_QPASS"
            grep -q 'KFB_IMG' "$b_up/lib/settings.sh" && grep -q 'QPASS' "$b_up/lib/settings.sh" || fail "$h_up settings.sh missing KFB_IMG/QPASS wiring"
            ;;
    esac

    # E) splash.on freeze guard in sleep.sh
    touch "$U/w/splash.on"
    echo active > "$U/w/sleep.cur"
    out_spl=$(U="$U" sh -c '
        W="$U/w"; X="$U/w/kfb"; VD="$U/vd"; SYS="$U/sys"; SLEEP_WIFI_OFF=0; IDLE_FREEZE=0
        . "'"$b_up"'/lib/sleep.sh"
        t() { :; }; usleep() { :; }; saver_trans_on() { return 1; }; screensaver_show() { :; }
        pkg_busy() { return 1; }; freezer_state() { echo FROZEN; }
        android_thaw() { echo "THAW" >> "$U/spl.log"; }
        sleep_state() { echo saver; }; sleep_plog() { :; }; sleep_wifi_off() { :; }
        wifi_state() { echo 0; }; tel_queue_prune() { :; }; lock_request() { :; }
        sleep_apply_body saver
    ' 2>&1) || fail "$h_up sleep_apply_body splash.on guard crashed: $out_spl"
    [ -f "$U/w/saver_nofreeze" ] && [ ! -f "$U/w/saver_frozen" ] || fail "$h_up splash.on froze android despite splash.on"
    grep -q '^THAW$' "$U/spl.log" || fail "$h_up splash.on did not thaw FROZEN android"

    # F) ota_temp_cleanup & afterboot wiring
    sed -n '/^ota_temp_cleanup() {/,/^}/p' "$b_up/lib/afterboot.sh" > "$U/fn-ota.sh"
    U="$U" sh -c '
        SYS="$U/sys"; VD="$U/vd"
        . "$U/fn-ota.sh"
        ota_temp_cleanup
    ' || fail "$h_up ota_temp_cleanup failed"
    [ ! -e "$U/sys/data/app/vmdl123.tmp" ] && [ ! -e "$U/sys/data/local/tmp/foo.apk" ] && [ -f "$U/sys/data/local/tmp/fresh.apk" ] && [ ! -e "$U/sys/data/local/tmp/aot-bar.tar.gz" ] && [ -f "$U/sys/data/local/tmp/keep.txt" ] || fail "$h_up ota_temp_cleanup wrong SYS cleanup"
    [ ! -e "$U/vd/state/ota-2.0.72.tar.gz" ] && [ -f "$U/vd/state/keep.state" ] && [ ! -e "$U/vd/tmp/sub/junk" ] || fail "$h_up ota_temp_cleanup wrong VD cleanup"
    grep -q 'ota_temp_cleanup' "$b_up/lib/afterboot.sh" || fail "$h_up afterboot.sh missing ota_temp_cleanup call"

    # G) app_files_dir_fix & cmd.sh wiring
    printf 'com.demo.app 10042 0 /data/data/com.demo.app default 3003\n' > "$U/sys/data/system/packages.list"
    cat > "$U/bin/chown" <<'EOF'
#!/bin/sh
echo "chown $*" >> "$U_CHOWN"
EOF
    cat > "$U/bin/chmod" <<'EOF'
#!/bin/sh
echo "chmod $*" >> "$U_CHMOD"
EOF
    chmod +x "$U/bin/chown" "$U/bin/chmod"
    : > "$U/chown.log"; : > "$U/chmod.log"
    sed -n '/^app_files_dir_fix() {/,/^}/p' "$b_up/lib/cmd.sh" > "$U/fn-afd.sh"
    PATH="$U/bin:$PATH" SYS="$U/sys" U="$U" U_CHOWN="$U/chown.log" U_CHMOD="$U/chmod.log" sh -c '
        . "$U/fn-afd.sh"
        app_files_dir_fix com.demo.app
    ' || fail "$h_up app_files_dir_fix failed"
    [ -d "$U/sys/data/data/com.demo.app/files" ] && [ -d "$U/sys/data/user/0/com.demo.app/files" ] || fail "$h_up app_files_dir_fix did not create files dirs"
    grep -q 'chown 10042:10042' "$U/chown.log" && grep -q 'chmod 700' "$U/chmod.log" || fail "$h_up app_files_dir_fix missing chown/chmod"
    [ "$(grep -c 'app_files_dir_fix' "$b_up/lib/cmd.sh")" -ge 3 ] || fail "$h_up cmd.sh missing appdirs/install app_files_dir_fix calls"

    # H) compile_ss_settling (120s boot settle wait)
    cat > "$U/bin/pidof" <<'EOF'
#!/bin/sh
echo 4321
EOF
    cat > "$U/bin/awk" <<'EOF'
#!/bin/sh
echo 10000
EOF
    cat > "$U/bin/cut" <<'EOF'
#!/bin/sh
echo "$FAKE_UPTIME"
EOF
    chmod +x "$U/bin/pidof" "$U/bin/awk" "$U/bin/cut"
    sed -n '/^compile_ss_settling() {/,/^}/p' "$b_up/lib/compile.sh" > "$U/fn-css.sh"
    PATH="$U/bin:$PATH" U="$U" FAKE_UPTIME=150 sh -c '
        . "$U/fn-css.sh"
        compile_ss_settling
    ' || fail "$h_up compile_ss_settling should return 0 at 50s (<120s)"
    ! PATH="$U/bin:$PATH" U="$U" FAKE_UPTIME=250 sh -c '
        . "$U/fn-css.sh"
        compile_ss_settling
    ' || fail "$h_up compile_ss_settling should return 1 at 150s (>=120s)"
    grep -q 'compile_ss_settling' "$b_up/lib/compile.sh" && grep -q 'rm -f \$W/compile\.settle' "$b_up/lib/compile.sh" || fail "$h_up compile.sh missing compile_ss_settling / compile.settle clear"

    # I) st.online_fail guard & set on online grow failure
    grep -q '\[ -f \$W/st\.online_fail \] && return 0' "$b_up/lib/storage.sh" || fail "$h_up storage.sh missing st.online_fail check"
    grep -q 'touch "\$W/st\.online_fail"' "$b_up/lib/storage.sh" || fail "$h_up storage.sh missing st.online_fail latch"

    # J) Upstream 2.0.78 selective merge checks
    grep -q '^    THAW_HOME=0 ' "$b_up/lib/settings.sh" || fail "$h_up settings.sh missing THAW_HOME=0"
    grep -q 'THAW_HOME:-0' "$b_up/../boot/veradroid.sh" && grep -q 'appprof_fg "\$_thp"' "$b_up/../boot/veradroid.sh" || fail "$h_up veradroid.sh missing THAW_HOME stay logic"
    grep -q 'hostnet_eth_kick' "$b_up/lib/network.sh" || fail "$h_up network.sh missing hostnet_eth_kick"
    grep -q 'fonts/Kindle' "$b_up/lib/container.sh" && grep -q 'KindleUserFonts' "$b_up/lib/container.sh" || fail "$h_up container.sh missing KindleUserFonts / fonts/Kindle mount"
    grep -q 'WeRead\\/Fonts\\/' "$b_up/stop.sh" || fail "$h_up stop.sh missing WeRead/Fonts unmount"
    grep -q 'sr_stk=' "$b_up/lib/sleep.sh" || fail "$h_up sleep.sh missing sr_stk log fix"

    # J1) sleep_reconcile ignores active exiting lock even while not frozen
    mkdir -p "$U/w/exiting"
    echo $$ > "$U/w/exiting/pid"
    echo saver > "$U/w/sleep.cur"
    out_ex=$(U="$U" sh -c '
        W="$U/w"; X="$U/w/kfb"
        . "'"$b_up"'/lib/sleep.sh"
        sleep_raw_state() { echo active; }
        sleep_state() { echo active; }
        sleep_apply() { echo "CALLED" >> "$U/ex.log"; }
        freezer_state() { echo FREEZING; }
        sleep_reconcile
        [ ! -f "$U/ex.log" ] && echo OK
    ' 2>&1) || fail "$h_up sleep_reconcile exiting guard crashed: $out_ex"
    echo "$out_ex" | grep -q '^OK$' || fail "$h_up sleep_reconcile fired during active exiting lock: $out_ex"

    # J2) wifi_idle_tick wakes Wi-Fi when lasttouch is newer than wifi.idleoff
    touch -t 202612090100.00 "$U/w/wifi.idleoff"
    touch -t 202612090105.00 "$U/w/kfb/lasttouch"
    : > "$U/w/wset"
    out_tw=$(U="$U" sh -c '
        W="$U/w"; X="$U/w/kfb"
        t() { :; }; wifi_dev() { echo wlan0; }
        wifi_set() { echo "SET $1" >> "$U/w/wset"; return 0; }
        status_write() { echo "SYNC" >> "$U/w/wset"; }
        WIFI_IDLE_OFF_MIN=5; WIFI_NONET_OFF_MIN=0
        . "'"$b_up"'/lib/memkeep.sh"
        wifi_idle_tick
        echo "LEFT=$([ -f "$W/wifi.idleoff" ] && echo 1 || echo 0) $(tr "\n" ";" < "$U/w/wset")"
    ' 2>&1) || fail "$h_up wifi_idle_tick touch-wake crashed: $out_tw"
    echo "$out_tw" | grep -q 'LEFT=0 SET 1;SYNC;' || fail "$h_up wifi_idle_tick touch-wake failed: $out_tw"

    case "$h_up" in
        pw6|k49)
            : > "$U/w/kfb/ctl/settings.new"
            batch_sa=$(W="$U/w" X="$U/w/kfb" SYS="$U/sys" VD="$U/vd" sh -c '
                . "'"$b_up"'/lib/settings.sh"
                t() { :; }; settings_load() { KFB_CONTRAST=1.3; KFB_DITHER=3; KFB_FLASH=0; KFB_INVERT=0; KFB_MODE=0; KFB_SETTLE=120; KFB_SMOOTH=3; KFB_QPASS=0; KFB_IMG=0; KFB_SWIPE=1; KFB_ANIM_MODE=0; KFB_ANIM_DIR=2; KFB_ANIM_STEPS=12; KFB_ANIM_MIN=60; KFB_HOLD=70; KFB_COLOR=1; KFB_PWRDOWN=; DNS_MODE=auto; }
                epd_send_batch() { printf "%s\n" "$1"; }
                dns_apply() { :; }; gestures_write() { :; }; wd_settings_sync() { :; }; status_write() { :; }; wifi_ps_apply() { :; }; ksm_apply() { :; }; bg_restrict_apply() { :; }; cpu_gov_run_apply() { :; }
                settings_apply
            ' 2>/dev/null)
            printf '%s\n' "$batch_sa" | awk '/^IMG /{s=NR} /^QPASS /{q=NR} END{exit !(s && q && q > s)}' || fail "$h_up settings.sh: QPASS must appear after epd_smooth_lines (IMG) in settings_apply batch: $batch_sa"
            awk '/veradroid-epd run/{ if (!match($0, /--img-gray.*--qpass/)) exit 1; ok=1 } END{exit !ok}' "$b_up/lib/container.sh" || fail "$h_up container.sh: --qpass must appear after --img-gray"
            ;;
    esac

    # K) Option A1 regressions: saver Wi-Fi vs zombie SSH, net_watch_tick status_write, action.sh poke fast-path
    out_wssh=$(U="$U" sh -c '
        W="$U/w"; X="$U/w/kfb"
        . "'"$b_up"'/lib/memkeep.sh"
        t() { echo "T:$*"; }
        wifi_state() { echo 1; }
        wifi_set() { echo "WSET:$1"; return 0; }
        wifi_ssh_busy() { return 0; }
        wifi_web_busy() { return 1; }
        pkg_busy() { return 1; }
        WIFI_SAVER_OFF=1
        rm -f "$W/wifi.saveroff" "$W/wifi.idleoff" "$W/wifi.useroff" "$X/settings"
        echo saver > "$W/sleep.cur"
        WIFI_SAVER_SSH_GUARD=0; wifi_saver_off
        echo "DEF_OFF=$([ -f "$W/wifi.saveroff" ] && echo 1 || echo 0)"
        rm -f "$W/wifi.saveroff"
        WIFI_SAVER_SSH_GUARD=1; wifi_saver_off
        echo "GUARD_OFF=$([ -f "$W/wifi.saveroff" ] && echo 1 || echo 0)"
    ' 2>&1) || fail "$h_up wifi_saver_off SSH guard test crashed: $out_wssh"
    echo "$out_wssh" | grep -q '^DEF_OFF=1$' && echo "$out_wssh" | grep -q '^GUARD_OFF=0$' || fail "$h_up wifi_saver_off SSH guard wrong: $out_wssh"

    grep -q 'status_write' "$b_up/lib/network.sh" || fail "$h_up network.sh missing status_write sync"
    grep -q 'net_offline_sync none' "$b_up/lib/cmd.sh" && grep -q 'net_heal_kick resume' "$b_up/lib/cmd.sh" || fail "$h_up cmd.sh wifi 0/1 missing immediate net sync"
    grep -q '\[ -n "\$fla" \] && \[ -n "\$ls_l" \]' "$b_up/lib/status.sh" || fail "$h_up status.sh status.noals missing lipc success guard"
    grep -q 'compile.pss' "$b_up/stop.sh" || fail "$h_up stop.sh missing compile.pss restore"
    grep -q 'if \[ "\$1" = poke \]; then' "$b_up/action.sh" || fail "$h_up action.sh missing poke fast-path"
done
grep -q 'NOFLIP 1500' input/vinput.c && grep -q 'sensor_sync' input/vinput.c && grep -q 'epd_cmd_try' input/vinput.c || fail "vinput.c missing NOFLIP 1500, sensor_sync, or epd_cmd_try"
grep -q 'fstatat(pd_fd' tools/vdmemd/vdmemd.c && grep -q 'inotify_add_watch' tools/vdmemd/vdmemd.c && grep -q 'has_freeze_marker' tools/vdmemd/vdmemd.c || fail "vdmemd.c missing fstatat pre-filter or inotify/has_freeze_marker"
grep -q 'vswipe_block' display/epd.c && grep -q 'uint8_t blk\[16\]\[16\]' display/epd.c || fail "epd.c missing #141 vswipe_block or 16x16 tiled rotate"

echo "PASS kt7-power-slim"
