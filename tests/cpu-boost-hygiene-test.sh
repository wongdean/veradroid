#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# CPU boost hygiene (PR: cpu_boost_unwedge, ktch_boost_sync/restore, _gw_boost_khz)
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL: $*"; exit 1; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT

# 1. Syntax & parity across pw6, k49, legacy
for h in pw6 k49 legacy; do
    for f in boot/veradroid.sh boot/stop.sh boot/lib/memory.sh boot/lib/settings.sh boot/lib/sleep.sh boot/lib/watchdog.sh; do
        sh -n "host/$h/$f" || fail "syntax: host/$h/$f"
    done
    grep -q 'cpu_boost_unwedge' "host/$h/boot/lib/memory.sh" || fail "$h memory.sh missing cpu_boost_unwedge"
    grep -q 'ktch_boost_sync' "host/$h/boot/lib/memory.sh" || fail "$h memory.sh missing ktch_boost_sync"
    grep -q 'ktch_boost_restore' "host/$h/boot/lib/memory.sh" || fail "$h memory.sh missing ktch_boost_restore"
    grep -q 'cpu_boost_unwedge' "host/$h/boot/veradroid.sh" || fail "$h veradroid.sh missing cpu_boost_unwedge"
    grep -q 'cpu_boost_unwedge' "host/$h/boot/lib/sleep.sh" || fail "$h sleep.sh missing cpu_boost_unwedge"
    grep -q 'ktch_boost_restore' "host/$h/boot/lib/watchdog.sh" || fail "$h watchdog.sh missing ktch_boost_restore"
    grep -q 'cpu_boost_unwedge' "host/$h/boot/lib/watchdog.sh" || fail "$h watchdog.sh missing cpu_boost_unwedge"
    grep -q 'ktch_boost_restore' "host/$h/boot/stop.sh" || fail "$h stop.sh missing ktch_boost_restore"
    grep -q '_gw_boost_khz' "host/$h/boot/lib/settings.sh" || fail "$h settings.sh missing _gw_boost_khz"
done

# 2. Functional tests on all 3 hosts' memory.sh & settings.sh
for h in pw6 k49 legacy; do
    rm -rf "$T/s"; mkdir -p "$T/s/w" "$T/s/x/ctl" "$T/s/sys" "$T/s/ktch" "$T/s/cpu" "$T/s/policy" "$T/s/cpus/cpu0" "$T/s/cpus/cpu1" "$T/s/cpus1/cpu0"
    echo pw6 > "$T/s/sys/model"
    : > "$T/s/sys/settings.conf"
    echo 1 > "$T/s/ktch/tb_enable"
    echo "refcnt = 2" > "$T/s/boost"
    touch "$T/s/policy/scaling_min_freq"
    echo "2000000" > "$T/s/cpu/cpuinfo_max_freq"
    echo "500000 1000000 1500000 1800000 2000000" > "$T/s/cpu/scaling_available_frequencies"

    W="$T/s/w" X="$T/s/x" SYS="$T/s/sys" VD="$T/s" \
    SYS_BOOST_NODE="$T/s/boost" KTCH_DIR="$T/s/ktch" KTCH_CPUPOLICY="$T/s/policy" CPUFREQ_SYS="$T/s/cpu" \
    CPU_SYS_DIR="$T/s/cpus" CPU_SYS_1="$T/s/cpus1" \
    sh -c '
        t() { :; }; lowmem_ram() { return 1; }; lowmem() { return 1; }; kindle_ui_mode() { echo keep; }; rot_deg() { echo 0; }
        . host/'"$h"'/boot/lib/memory.sh 2>/dev/null
        . host/'"$h"'/boot/lib/settings.sh 2>/dev/null

        # cpu_boost_unwedge clears positive refcnt
        cpu_boost_unwedge
        [ "$(cat "$SYS_BOOST_NODE")" = "disable" ] || exit 11

        # cpu_boost_unwedge ignores 0 and -1
        printf "0\n" > "$SYS_BOOST_NODE"
        cpu_boost_unwedge
        [ "$(cat "$SYS_BOOST_NODE")" = "0" ] || exit 12
        printf "%s\n" -1 > "$SYS_BOOST_NODE"
        cpu_boost_unwedge
        [ "$(cat "$SYS_BOOST_NODE")" = "-1" ] || exit 13

        # ktch_boost_sync disables kernel touch boost when BOOST_MS=0
        BOOST_MS=0 ktch_boost_sync
        [ "$(cat "$KTCH_DIR/tb_enable")" = "0" ] || exit 14
        [ "$(cat "$W/ktch_tb.orig")" = "1" ] || exit 15

        # ktch_boost_sync disables when userspace KTCH_CPUPOLICY is active
        BOOST_MS=150 ktch_boost_sync
        [ "$(cat "$KTCH_DIR/tb_enable")" = "0" ] || exit 16

        # ktch_boost_sync disables when input_cpufreq_arg is non-empty even without KTCH_CPUPOLICY
        input_cpufreq_arg() { echo "--cpufreq foo"; }
        KTCH_CPUPOLICY="" BOOST_MS=150 ktch_boost_sync
        [ "$(cat "$KTCH_DIR/tb_enable")" = "0" ] || exit 17

        # ktch_boost_sync restores when neither BOOST_MS=0 nor userspace boost is active
        unset -f input_cpufreq_arg
        KTCH_CPUPOLICY="" BOOST_MS=150 ktch_boost_sync
        [ "$(cat "$KTCH_DIR/tb_enable")" = "1" ] || exit 18
        [ ! -e "$W/ktch_tb.orig" ] || exit 19

        # ktch_boost_restore restores after manual enable
        BOOST_MS=0 ktch_boost_sync
        [ "$(cat "$KTCH_DIR/tb_enable")" = "0" ] || exit 20
        ktch_boost_restore
        [ "$(cat "$KTCH_DIR/tb_enable")" = "1" ] || exit 21
        [ ! -e "$W/ktch_tb.orig" ] || exit 22

        # _gw_boost_khz auto -> 75% quantized on >=2-core >1.5GHz (2000000 -> 1500000)
        r=$(BOOST_KHZ=auto _gw_boost_khz)
        [ "$r" = "1500000" ] || exit 23

        # _gw_boost_khz auto on single-core 2.0GHz -> 0 (keep full boost on 1-core SoCs)
        [ "$(CPU_SYS_DIR="$CPU_SYS_1" BOOST_KHZ=auto _gw_boost_khz)" = "0" ] || exit 34

        # _gw_boost_khz default -> 0; explicit -> passthrough
        [ "$(BOOST_KHZ=default _gw_boost_khz)" = "0" ] || exit 24
        [ "$(BOOST_KHZ=1200000 _gw_boost_khz)" = "1200000" ] || exit 25

        # _gw_boost_khz auto on <= 1.5GHz multi-core SoC -> 0
        echo "1500000" > "$CPUFREQ_SYS/cpuinfo_max_freq"
        [ "$(BOOST_KHZ=auto _gw_boost_khz)" = "0" ] || exit 35
        echo "1000000" > "$CPUFREQ_SYS/cpuinfo_max_freq"
        [ "$(BOOST_KHZ=auto _gw_boost_khz)" = "0" ] || exit 26

        # settings_apply preserves auto/numeric and resets on default for BOOST_KHZ, calling ktch_boost_sync
        echo "1800000" > "$CPUFREQ_SYS/cpuinfo_max_freq"
        echo "500000 1000000 1350000 1800000" > "$CPUFREQ_SYS/scaling_available_frequencies"
        printf "BOOST_KHZ=auto\n" > "$X/ctl/settings.new"
        settings_apply >/dev/null 2>&1
        grep -q "^BOOST_KHZ=auto$" "$SYS/settings.conf" || exit 27
        grep -q "^BOOST_KHZ=1350000$" "$W/gestures" || exit 28
        printf "BOOST_KHZ=0\n" > "$X/ctl/settings.new"
        settings_apply >/dev/null 2>&1
        grep -q "^BOOST_KHZ=0$" "$SYS/settings.conf" || exit 29
        grep -q "^BOOST_KHZ=0$" "$W/gestures" || exit 30
        printf "BOOST_KHZ=default\n" > "$X/ctl/settings.new"
        settings_apply >/dev/null 2>&1
        ! grep -q "^BOOST_KHZ=" "$SYS/settings.conf" || exit 31
        grep -q "^BOOST_KHZ=1350000$" "$W/gestures" || exit 32
        printf "BOOST_MS=0\n" > "$X/ctl/settings.new"
        settings_apply >/dev/null 2>&1
        [ "$(cat "$KTCH_DIR/tb_enable")" = "0" ] || exit 33
    ' || fail "$h functional test exited $?"
done

echo "cpu-boost-hygiene-test: ok"
