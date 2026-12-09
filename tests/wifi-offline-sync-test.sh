#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Wi-Fi offline sync & exit status fixes across pw6, k49, legacy
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL: $*"; exit 1; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT

# 1. Syntax & parity checks
for h in pw6 k49 legacy; do
    for f in boot/stop.sh boot/lib/common.sh boot/lib/memkeep.sh boot/lib/cmd.sh boot/lib/network.sh boot/lib/freeze.sh boot/lib/sleep.sh boot/lib/settings.sh; do
        sh -n "host/$h/$f" || fail "syntax: host/$h/$f"
    done
    grep -q 'NET_OFFLINE_SYNC=1' "host/$h/boot/lib/settings.sh" || fail "$h settings.sh missing NET_OFFLINE_SYNC"
    grep -q 'sleep\.wake_up' "host/$h/boot/lib/sleep.sh" || fail "$h sleep.sh missing sleep.wake_up"
    grep -q '\[ -f \$W/net\.offline \] || net_resume' "host/$h/boot/lib/freeze.sh" || fail "$h freeze.sh missing net.offline guard"
    grep -q '\$W/net\.offline' "host/$h/boot/stop.sh" || fail "$h stop.sh missing net.offline cleanup"
    grep -q 'wifi\.idleoff' "host/$h/boot/lib/cmd.sh" || fail "$h cmd.sh missing wifi.idleoff cleanup"
done
for h in pw6 k49; do
    sh -n "host/$h/boot/lib/idle.sh" || fail "syntax: host/$h/boot/lib/idle.sh"
    [ "$(grep -c '\[ -f \$W/net\.offline \] || net_resume' "host/$h/boot/lib/idle.sh")" = 3 ] || fail "$h idle.sh missing 3 net.offline guards"
done
cmp -s host/pw6/boot/lib/memkeep.sh host/k49/boot/lib/memkeep.sh || fail "pw6 vs k49 memkeep.sh diverged"
cmp -s host/pw6/boot/lib/memkeep.sh host/legacy/boot/lib/memkeep.sh || fail "pw6 vs legacy memkeep.sh diverged"
cmp -s host/pw6/boot/lib/network.sh host/k49/boot/lib/network.sh || fail "pw6 vs k49 network.sh diverged"

# 2. Functional tests across pw6, k49, legacy
for h in pw6 k49 legacy; do
    rm -rf "$T/s"; mkdir -p "$T/s/w" "$T/s/x/ctl" "$T/s/sys" "$T/s/net/wlan0/statistics" "$T/s/proc" "$T/s/bin"
    echo 0 > "$T/s/hash.rc"
    cat <<'EOF' > "$T/s/bin/lipc-hash-prop"
#!/bin/sh
cat > "$SROOT/last.hash"
echo "hash:$*" >> "$SROOT/lipc.log"
rc=$(cat "$SROOT/hash.rc" 2>/dev/null)
exit "${rc:-0}"
EOF
    cat <<'EOF' > "$T/s/bin/lipc-set-prop"
#!/bin/sh
echo "set:$*" >> "$SROOT/lipc.log"
EOF
    cat <<'EOF' > "$T/s/bin/lipc-get-prop"
#!/bin/sh
echo 1
EOF
    chmod +x "$T/s/bin/lipc-hash-prop" "$T/s/bin/lipc-set-prop" "$T/s/bin/lipc-get-prop"
    echo "$h" > "$T/s/sys/model"
    [ "$h" = legacy ] && echo pw4 > "$T/s/sys/model"
    : > "$T/s/sys/settings.conf"
    echo 1000 > "$T/s/net/wlan0/statistics/rx_bytes"
    echo 1000 > "$T/s/net/wlan0/statistics/tx_bytes"
    echo 5 > "$T/s/net/wlan0/ifindex"
    echo up > "$T/s/net/wlan0/operstate"
    echo "100.00 0.00" > "$T/s/uptime"
    : > "$T/s/x/lasttouch"
    touch -t 202001010000 "$T/s/x/lasttouch"

    cat <<'EOF' > "$T/s/proc/tcp_idle"
  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
   0: 00000000:08AE 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 100
   1: 0100007F:08AE 0100007F:9999 01 00000000:00000000 00:00000000 00000000     0        0 101
EOF
    cat <<'EOF' > "$T/s/proc/tcp_ssh"
  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
   0: 0101A8C0:08AE 0A01A8C0:9999 01 00000000:00000000 00:00000000 00000000     0        0 102
EOF
    cat <<'EOF' > "$T/s/proc/route"
Iface	Destination	Gateway 	Flags	RefCnt	Use	Metric	Mask		MTU	Window	IRTT
wlan0	00000000	0101A8C0	0003	0	0	0	00000000	0	0	0
EOF
    cat <<'EOF' > "$T/s/proc/fib_trie"
Main:
  +-- 0.0.0.0/0 2 0 2
Local:
  +-- 192.168.1.0/24 2 0 2
     |-- 192.168.1.50
        /32 host LOCAL
EOF
    printf "nameserver 223.5.5.5\n" > "$T/s/proc/resolv.conf"

    PATH="$T/s/bin:$PATH" W="$T/s/w" X="$T/s/x" SYS="$T/s/sys" VD="$T/s" SROOT="$T/s" \
    WIFI_SYS_NET="$T/s/net" WIFI_UPTIME="$T/s/uptime" NET_UPTIME="$T/s/uptime" \
    NET_SYS="$T/s/net" NET_ROUTE_PROC="$T/s/proc/route" NET_FIB_PROC="$T/s/proc/fib_trie" NET_RESOLV="$T/s/proc/resolv.conf" \
    WIFI_PROC_NET_TCP="$T/s/proc/tcp_idle" \
    sh -c '
        _TW=$W; _TX=$X; _TSYS=$SYS; _TVD=$VD
        t() { :; }; lowmem_ram() { return 1; }; lowmem() { return 1; }; kindle_ui_mode() { echo keep; }; rot_deg() { echo 0; }
        . host/'"$h"'/boot/lib/common.sh 2>/dev/null
        . host/'"$h"'/boot/lib/memkeep.sh 2>/dev/null
        . host/'"$h"'/boot/lib/network.sh 2>/dev/null
        . host/'"$h"'/boot/lib/settings.sh 2>/dev/null
        W=$_TW; X=$_TX; SYS=$_TSYS; VD=$_TVD

        : > "$W/booted"
        : > "$SROOT/lipc.log"
        : > "$SROOT/status.calls"
        _FAKE_WIFI=1
        wifi_dis() { [ "$1" = wifi ] && echo $((1 - _FAKE_WIFI)) || echo 0; }
        vd_timeout() { shift; "$@"; }
        wifi_dev() { echo wlan0; }
        wifi_state() { echo "$_FAKE_WIFI"; }
        status_write() { echo "sync" >> "$SROOT/status.calls"; }

        # A. wifi_set 0 on disableInterfaces exits 0 and writes wifid enable 0
        wifi_set 0 || exit 11
        grep -q "wifi = (1)" "$SROOT/last.hash" || exit 12
        grep -q "enable 0" "$SROOT/lipc.log" || exit 13
        echo 5 > "$SROOT/hash.rc"
        ! wifi_set 0 || exit 14
        echo 0 > "$SROOT/hash.rc"

        # B. wifi_ssh_busy ignores LISTEN/loopback and detects remote ESTABLISHED :2222/:22
        ! wifi_ssh_busy || exit 15
        WIFI_PROC_NET_TCP="$SROOT/proc/tcp_ssh"
        wifi_ssh_busy || exit 16
        WIFI_PROC_NET_TCP="$SROOT/proc/tcp_idle"

        # C. wifi_idle_tick respects wifi_ssh_busy, wifi_state=0, and syncs status on toggle
        WIFI_IDLE_OFF_MIN=1
        _FAKE_WIFI=1
        echo "100.00 0.00" > "$WIFI_UPTIME"
        wifi_idle_tick
        echo "200.00 0.00" > "$WIFI_UPTIME"
        WIFI_PROC_NET_TCP="$SROOT/proc/tcp_ssh"
        wifi_idle_tick
        WIFI_PROC_NET_TCP="$SROOT/proc/tcp_idle"
        [ ! -e "$W/wifi.idleoff" ] || exit 17

        _FAKE_WIFI=0
        wifi_idle_tick
        echo "300.00 0.00" > "$WIFI_UPTIME"
        wifi_idle_tick
        [ ! -e "$W/wifi.idleoff" ] || exit 18

        _FAKE_WIFI=1
        echo "100.00 0.00" > "$WIFI_UPTIME"
        wifi_idle_tick
        echo "200.00 0.00" > "$WIFI_UPTIME"
        wifi_idle_tick
        [ -f "$W/wifi.idleoff" ] || exit 19
        [ "$(awk "END{print NR+0}" "$SROOT/status.calls")" -ge 1 ] || exit 20

        # D. wifi_idle_wake clears wifi.idleoff and syncs status
        _prev_sc=$(awk "END{print NR+0}" "$SROOT/status.calls")
        wifi_idle_wake
        [ ! -e "$W/wifi.idleoff" ] || exit 21
        [ "$(awk "END{print NR+0}" "$SROOT/status.calls")" -gt "$_prev_sc" ] || exit 22

        # E. _net_sig_fp cache hits on repeat and invalidates on network change
        : > "$SROOT/ip.calls"
        _FAKE_IP=192.168.1.50/24
        ip() {
            echo "ip:$*" >> "$SROOT/ip.calls"
            if [ "$1" = route ]; then
                [ -n "$_FAKE_IP" ] && echo "default via 192.168.1.1 dev wlan0"
            elif [ "$1" = -4 ]; then
                [ -n "$_FAKE_IP" ] && echo "    inet $_FAKE_IP brd 192.168.1.255 scope global wlan0"
            fi
        }
        s1=$(net_sig)
        [ -f "$W/net.sig.cache" ] || exit 23
        _ipc1=$(awk "END{print NR+0}" "$SROOT/ip.calls")
        s2=$(net_sig)
        [ "$s1" = "$s2" ] || exit 24
        _ipc2=$(awk "END{print NR+0}" "$SROOT/ip.calls")
        [ "$_ipc2" = "$_ipc1" ] || exit 25
        printf "Main:\n  +-- 0.0.0.0/0 2 0 2\nLocal:\n  +-- 192.168.1.0/24 2 0 2\n     |-- 192.168.1.99\n        /32 host LOCAL\n" > "$SROOT/proc/fib_trie"
        _FAKE_IP=192.168.1.99/24
        s3=$(net_sig)
        case "$s3" in *192.168.1.99*) ;; *) exit 26 ;; esac
        [ "$(awk "END{print NR+0}" "$SROOT/ip.calls")" -gt "$_ipc2" ] || exit 27

        # F. net_offline_sync, net_heal fast-bail when Wi-Fi off, and 25s wake grace in net_watch_tick
        echo "999999" > "$W/slirp.pid"
        echo "ns" > "$W/mode"
        hostns() { return 1; }
        net_frozen() { return 1; }
        : > "$SROOT/vdin.log"
        : > "$SROOT/kill.log"
        vd_in() { echo fake_in; }
        fake_in() { echo "in:$*" >> "$SROOT/vdin.log"; }
        kill() { echo "kill:$*" >> "$SROOT/kill.log"; return 0; }

        _FAKE_WIFI=0; _FAKE_IP=""
        cat <<EOF2 > "$SROOT/proc/route"
Iface	Destination	Gateway 	Flags	RefCnt	Use	Metric	Mask		MTU	Window	IRTT
EOF2
        rm -f "$W/net.sig.cache"
        net_heal manual
        [ -f "$W/net.offline" ] || exit 28
        grep -q "link set dev eth0 down" "$SROOT/vdin.log" || exit 29
        grep -q -- "-STOP 999999" "$SROOT/kill.log" || exit 30

        # Online recovery clears net.offline, resumes slirp, and brings eth0 up
        net_offline_sync "wlan0 5 192.168.1.99/24 192.168.1.1 223.5.5.5,"
        [ ! -e "$W/net.offline" ] || exit 31
        grep -q -- "-CONT 999999" "$SROOT/kill.log" || exit 32
        grep -q "link set dev eth0 up" "$SROOT/vdin.log" || exit 33

        # Wake grace (<25s since sleep.wake_up) suppresses transient offline sync in net_watch_tick
        echo "100" > "$W/sleep.wake_up"
        echo "wlan0 5 192.168.1.99/24 192.168.1.1 223.5.5.5," > "$W/net.sig"
        echo "110.00 0.00" > "$NET_UPTIME"
        net_watch_tick
        [ ! -e "$W/net.offline" ] || exit 34

        # G. settings_apply accepts NET_OFFLINE_SYNC
        printf "NET_OFFLINE_SYNC=0\n" > "$X/ctl/settings.new"
        settings_apply >/dev/null 2>&1
        grep -q "^NET_OFFLINE_SYNC=0$" "$SYS/settings.conf" || exit 35
    ' || fail "$h functional test exited $?"
done

echo "wifi-offline-sync-test: ok"
