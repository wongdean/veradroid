#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Live Wi-Fi / status synchronization fixes:
# - VeraHome Panel & BlocksPanel listen to CtlWatch "status", guard lastWifiSetAt, and re-check after guard windows expire.
# - sleep_wifi_off / sleep_wifi_restore invoke status_write when Wi-Fi state flips during screensaver / wake.
# - status_write caches fl.max / status.noals and avoids repeated proc/sysfs/ifconfig forks (cleaned on stop.sh).
set -u
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL: $*"; exit 1; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT

S=android/packages/VeraHome/src/com/veradroid/home

# 1. VeraHome panel live status sync & guard fixes
grep -q 'lastWifiSetAt <= 3000L' "$S/Panel.java" || fail "Panel.java missing lastWifiSetAt <= 3000L in guarded"
awk '/private final Runnable recheck =/,/};/' "$S/Panel.java" | grep -q 'if (showing) readStatus()' \
    || fail "Panel.java recheck does not check showing"

for f in BlocksPanel.java Panel.java; do
    F="$S/$f"
    grep -q 'CtlWatch.add(statusWatch)' "$F" || fail "$f does not register statusWatch on open"
    grep -q 'CtlWatch.remove(statusWatch)' "$F" || fail "$f does not unregister statusWatch"
    grep -q '"status".equals(name)' "$F" || fail "$f statusWatch does not filter on status"
    grep -q 'handler.post(liveSync)' "$F" || fail "$f statusWatch does not post liveSync"
    grep -q 'handler.postDelayed(statusReq, 3200L)' "$F" || fail "$f Wi-Fi toggle missing 3.2s status refresh"
    grep -q 'handler.postDelayed(statusReqLate, 6000L)' "$F" || fail "$f Wi-Fi toggle missing 6s status refresh"
    grep -q 'handler.postDelayed(guardRecheck,' "$F" || fail "$f readStatus missing deferred post-guard recheck"
    grep -q 'handler.removeCallbacks(statusReq)' "$F" || fail "$f finish does not clear statusReq"
done

# 2. Host scripts syntax & cleanup checks
for h in pw6 k49 legacy; do
    sh -n "host/$h/boot/lib/status.sh" || fail "$h/status.sh syntax"
    sh -n "host/$h/boot/lib/sleep.sh" || fail "$h/sleep.sh syntax"
    sh -n "host/$h/boot/stop.sh" || fail "$h/stop.sh syntax"
    awk '/^status_write\(\) \{/{getline; print; exit}' "host/$h/boot/lib/status.sh" | grep -q 'status_bat_poke' \
        || fail "$h/status.sh: status_write must still invoke status_bat_poke first"
    grep -q '\$W/fl\.max' "host/$h/boot/stop.sh" || fail "$h/stop.sh does not clean fl.max"
    grep -q '\$W/status\.noals' "host/$h/boot/stop.sh" || fail "$h/stop.sh does not clean status.noals"
done

# 3. Functional check: status_write caches fl.max & status.noals and parses wlan0/mlan0/eth0 via _st_ip
mkdir -p "$T/bin"
cat > "$T/bin/lipc-get-prop" <<'EOF'
#!/bin/sh
[ "$1" = -s ] && shift
echo "$1 $2" >> "$MOCK_DIR/lipc.log"
case "$2" in
    battLevel) echo 78 ;;
    isCharging) echo 0 ;;
    flIntensity) echo 10 ;;
    flMaxIntensity) echo 24 ;;
    currentAmberLevel) echo 6 ;;
    screenSaverTimeout) echo 600 ;;
    flAuto) echo 0 ;;
    alsLux) echo -1 ;;
    *) exit 1 ;;
esac
EOF
cat > "$T/bin/ifconfig" <<'EOF'
#!/bin/sh
case "$1:${MOCK_IF:-wlan0}" in
    wlan0:wlan0) echo "wlan0     Link encap:Ethernet  inet addr:192.168.1.42  Bcast:192.168.1.255" ;;
    mlan0:mlan0) echo "mlan0: flags=4163<UP>  inet 10.0.0.7  netmask 255.255.255.0" ;;
    *) return 1 ;;
esac
EOF
cat > "$T/bin/lipc-set-prop" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$T/bin/lipc-get-prop" "$T/bin/lipc-set-prop" "$T/bin/ifconfig"

for h in pw6 k49 legacy; do
    MT="$T/st-$h"
    mkdir -p "$MT/w" "$MT/x/ctl" "$MT/sys" "$MT/vd" "$MT/ps"
    echo pw6 > "$MT/sys/model"
    echo 2.0.78 > "$MT/vd/version"
    echo release > "$MT/vd/image-class"
    echo notify > "$MT/vd/autoupdate"
    echo KFB_INVERT=1 > "$MT/x/settings"

    MOCK_DIR="$MT" MOCK_IF=wlan0 W="$MT/w" X="$MT/x" SYS="$MT/sys" VD="$MT/vd" BAT_PS_DIR="$MT/ps" \
        PATH="$T/bin:$PATH" sh -c '
            vd_timeout() { shift; "$@"; }
            wifi_state() { echo 1; }
            iwgetid() { echo "MyNet"; }
            lowmem() { return 1; }
            kindle_ui_mode() { echo keep; }
            . "host/'"$h"'/boot/lib/status.sh"
            status_write
            # Run a second time: fl.max and status.noals caches should skip flMaxIntensity / flAuto / alsLux
            echo "---SECOND---" >> "$MOCK_DIR/lipc.log"
            MOCK_IF=mlan0 status_write
        ' || fail "$h: status_write failed"

    [ -f "$MT/w/fl.max" ] && [ "$(cat "$MT/w/fl.max")" = 24 ] || fail "$h: fl.max cache missing or wrong"
    [ -f "$MT/w/status.noals" ] || fail "$h: status.noals cache not created"
    grep -q '^lightmax=24$' "$MT/x/ctl/status" || fail "$h: lightmax missing in ctl/status"
    grep -q '^invert=1$' "$MT/x/ctl/status" || fail "$h: invert missing in ctl/status"
    grep -q '^lanip=10\.0\.0\.7$' "$MT/x/ctl/status" || fail "$h: _st_ip failed to parse mlan0 inet"
    grep -q '^sysversion=2\.0\.78$' "$MT/x/ctl/status" || fail "$h: sysversion parse mismatch"
    grep -q '^autoupdate=notify$' "$MT/x/ctl/status" || fail "$h: autoupdate parse mismatch"
    awk '/^---SECOND---$/{s=1;next} s{print}' "$MT/lipc.log" | grep -qE 'flMaxIntensity|flAuto|alsLux' \
        && fail "$h: second status_write still probed cached flMaxIntensity/als"

    # 4. Functional check: sleep_wifi_off and sleep_wifi_restore call status_write on transition
    MW="$T/slp-$h"
    mkdir -p "$MW/w" "$MW/x/ctl"
    echo 1 > "$MW/w/wifi.hw"
    touch "$MW/w/saver_frozen"
    SL_LOG="$MW/slp.log" W="$MW/w" X="$MW/x" LOG="$MW/host.log" SLEEP_WIFI_OFF=1 PATH="$T/bin:$PATH" sh -c '
        t() { echo "$*" >> "$SL_LOG"; }
        vd_timeout() { shift; "$@"; }
        bat_charging() { return 1; }
        wifi_state() { cat "$W/wifi.hw"; }
        wifi_set() { echo "$1" > "$W/wifi.hw"; echo "wifi_set:$1" >> "$SL_LOG"; }
        status_write() { echo "status:$(cat "$W/wifi.hw")" >> "$SL_LOG"; }
        . "host/'"$h"'/boot/lib/sleep.sh"
        sleep_wifi_off
        [ -f "$W/wifi.sleepoff" ] || exit 11
        sleep_wifi_restore
        i=0; while [ $i -lt 4 ] && [ -f "$W/wifi.sleepoff" ]; do sleep 1; i=$((i + 1)); done
        [ ! -f "$W/wifi.sleepoff" ] || exit 12
    ' || fail "$h: sleep_wifi_off/restore status sync failed ($?)"

    grep -qx 'status:0' "$MW/slp.log" || fail "$h: sleep_wifi_off did not sync status (expected wifi=0): $(cat "$MW/slp.log")"
    grep -qx 'status:1' "$MW/slp.log" || fail "$h: sleep_wifi_restore did not sync status (expected wifi=1): $(cat "$MW/slp.log")"
done

echo "wifi-status-sync-test: ok"
