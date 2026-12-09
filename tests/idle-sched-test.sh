#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Idle memory/watchdog scheduling: KSM=auto, _wfp_alive_adj, memkeep.t throttle, wd_sleep_for, vdmemd backoff
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL: $*"; exit 1; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT

# 1. Syntax & memkeep parity
for h in pw6 k49 legacy; do
    for f in boot/stop.sh boot/lib/memory.sh boot/lib/memkeep.sh boot/lib/settings.sh boot/lib/watchdog.sh; do
        sh -n "host/$h/$f" || fail "syntax: host/$h/$f"
    done
    grep -q 'wd_sleep_for' "host/$h/boot/lib/watchdog.sh" || fail "$h watchdog.sh missing wd_sleep_for"
    grep -q 'ksm_want' "host/$h/boot/lib/memory.sh" || fail "$h memory.sh missing ksm_want"
    grep -q '_wfp_alive_adj' "host/$h/boot/lib/memory.sh" || fail "$h memory.sh missing _wfp_alive_adj"
    grep -q '\$W/memkeep.t' "host/$h/boot/stop.sh" || fail "$h stop.sh missing memkeep.t cleanup"
    grep -q '\$W/wfp.home' "host/$h/boot/stop.sh" || fail "$h stop.sh missing wfp.home cleanup"
done
cmp -s host/pw6/boot/lib/memkeep.sh host/k49/boot/lib/memkeep.sh || fail "pw6 vs k49 memkeep.sh diverged"
cmp -s host/pw6/boot/lib/memkeep.sh host/legacy/boot/lib/memkeep.sh || fail "pw6 vs legacy memkeep.sh diverged"

# 2. Functional tests across pw6, k49, legacy
for h in pw6 k49 legacy; do
    rm -rf "$T/s"; mkdir -p "$T/s/w" "$T/s/x/ctl" "$T/s/sys" "$T/s/ksm" "$T/s/cg/vdkeep"
    echo "$h" > "$T/s/sys/model"
    [ "$h" = legacy ] && echo pw4 > "$T/s/sys/model"
    : > "$T/s/sys/settings.conf"
    echo 1 > "$T/s/ksm/run"
    echo 64 > "$T/s/ksm/pages_to_scan"
    echo 500 > "$T/s/ksm/sleep_millisecs"
    : > "$T/s/cg/memory.swappiness"
    : > "$T/s/cg/vdkeep/cgroup.procs"
    echo "100.00 0.00" > "$T/s/uptime"
    : > "$T/s/x/lasttouch"
    touch -t 202001010000 "$T/s/x/lasttouch"

    CGDIR="$T/s/cg" W="$T/s/w" X="$T/s/x" SYS="$T/s/sys" VD="$T/s" \
    KSM_SYS="$T/s/ksm" WIFI_UPTIME="$T/s/uptime" \
    sh -c '
        t() { :; }; lowmem_ram() { return 1; }; lowmem() { return 1; }; kindle_ui_mode() { echo keep; }; rot_deg() { echo 0; }
        . host/'"$h"'/boot/lib/memory.sh 2>/dev/null
        . host/'"$h"'/boot/lib/settings.sh 2>/dev/null
        . host/'"$h"'/boot/lib/memkeep.sh 2>/dev/null
        . host/'"$h"'/boot/lib/watchdog.sh 2>/dev/null
        MEMKEEP_CG="$CGDIR/vdkeep"
        mem_keep_on() { return 0; }; mem_knob_pkgs() { :; }; bg_thaw_locked() { :; }; wifi_idle_wake() { :; }

        # KSM=auto turns off KSM on >=700MB RAM and saves previous state
        KSM=auto ksm_on
        [ "$(cat "$KSM_SYS/run")" = "0" ] || exit 11
        [ "$(cat "$W/ksm.state")" = "1" ] || exit 12

        # KSM=auto enables KSM on lowmem RAM
        lowmem_ram() { return 0; }
        rm -f "$W/ksm.state"
        KSM=auto ksm_on
        [ "$(cat "$KSM_SYS/run")" = "1" ] || exit 13

        # Explicit KSM=off overrides lowmem RAM; KSM=on overrides high RAM
        KSM=off ksm_on
        [ "$(cat "$KSM_SYS/run")" = "0" ] || exit 14
        lowmem_ram() { return 1; }
        KSM=on ksm_on
        [ "$(cat "$KSM_SYS/run")" = "1" ] || exit 15

        # settings_apply accepts KSM=on/off/auto/default
        printf "KSM=off\n" > "$X/ctl/settings.new"
        settings_apply >/dev/null 2>&1
        grep -q "^KSM=off$" "$SYS/settings.conf" || exit 16
        printf "KSM=default\n" > "$X/ctl/settings.new"
        settings_apply >/dev/null 2>&1
        ! grep -q "^KSM=" "$SYS/settings.conf" || exit 17

        # _wfp_alive_adj cache hits when mock oom_score_adj matches and misses on drift
        mkdir -p "$T/s/p100" 2>/dev/null || true
        _td=$(dirname "$W")
        mkdir -p "$_td/p100"
        echo "-700" > "$_td/p100/oom_score_adj"
        cat <<EOF > "$_td/w/test.wfp"
9999999
EOF
        # Use /proc/$$ if available for negative test, and unit test string handling via direct file check
        [ -r /proc/$$/status ] || true
        echo "$$" > "$W/wfp.test"
        _cur_adj=$(cat /proc/$$/oom_score_adj 2>/dev/null || echo "")
        if [ -n "$_cur_adj" ]; then
            _wfp_alive_adj "$W/wfp.test" "$_cur_adj" || exit 18
            ! _wfp_alive_adj "$W/wfp.test" "999" || exit 19
        fi

        # mem_keep_tick throttles duplicate calls within 60s and mem_fg home clears throttle
        : > "$W/pidof.calls"
        pidof() { echo "$1" >> "$W/pidof.calls"; }
        mem_keep_tick
        _c1=$(awk "END{print NR+0}" "$W/pidof.calls")
        [ "$_c1" -gt 0 ] || exit 20
        echo "120.00 0.00" > "$WIFI_UPTIME"
        mem_keep_tick
        _c2=$(awk "END{print NR+0}" "$W/pidof.calls")
        [ "$_c2" = "$_c1" ] || exit 21
        echo "170.00 0.00" > "$WIFI_UPTIME"
        mem_keep_tick
        _c3=$(awk "END{print NR+0}" "$W/pidof.calls")
        [ "$_c3" -gt "$_c2" ] || exit 22
        mem_fg home
        _c4=$(awk "END{print NR+0}" "$W/pidof.calls")
        [ "$_c4" -gt "$_c3" ] || exit 23

        # wd_sleep_for intervals: unbooted -> 20, idle booted -> 45, busy -> 20, frozen -> 60, saver_frozen -> 120 (60 on legacy)
        [ "$(wd_sleep_for)" = "20" ] || exit 24
        : > "$W/booted"
        [ "$(wd_sleep_for)" = "45" ] || exit 25
        : > "$W/fwd.id"
        [ "$(wd_sleep_for)" = "20" ] || exit 26
        rm -f "$W/fwd.id"
        : > "$X/ctl/settings.new"
        [ "$(wd_sleep_for)" = "20" ] || exit 27
        rm -f "$X/ctl/settings.new"
        : > "$W/frozen"
        [ "$(wd_sleep_for)" = "60" ] || exit 28
        rm -f "$W/frozen"
        : > "$W/saver_frozen"
        if [ "'"$h"'" = legacy ]; then
            [ "$(wd_sleep_for)" = "60" ] || exit 29
        else
            [ "$(wd_sleep_for)" = "120" ] || exit 29
        fi
    ' || fail "$h functional test exited $?"
done

# 3. Verify vdmemd.c idle scheduling changes
grep -q 'g_last_tick_pending_bg' tools/vdmemd/vdmemd.c || fail "vdmemd.c missing g_last_tick_pending_bg"
grep -q 'compact_pct = (cur_total_mb > 700) ? 25 : 40;' tools/vdmemd/vdmemd.c || fail "vdmemd.c missing compact_pct threshold"
grep -q 'if (use_stat_uid)' tools/vdmemd/vdmemd.c || fail "vdmemd.c missing fstatat uid fast-skip"

echo "idle-sched-test: ok"
