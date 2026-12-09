#!/bin/sh
# PW4 5.16.2.1 field report (2026-11-28, VeraDroid 1.80 / host 0.8.91): "press the power key, the LED flashes, the screen never wakes, stays on the
# lock-screen saver" (before: woke after about a minute). The diagnostics show that more than half of the wakes were NOT seen by sleep_watch:
# it subscribes to powerd with a single-shot lipc-wait-event and needs one to two seconds on a PW4 to subscribe again, powerd sends
# wakeupFromSuspend and outOfScreenSaver almost back to back, so the second event falls between two subscriptions; and each wake that was
# handled was followed by a synchronous test report (vfat scan of the whole pre-install library + sync) that kept sleep_watch busy.
# Checks (real host/*/boot/lib/sleep.sh sourced with fake powerd / lipc tools; needs perl for the timeout and sub-second helpers):
#  1. in the saver sleep_watch polls powerd's state: a wake is handled within a couple of seconds although no event ever arrives
#  2. a lipc-get-prop that hangs (powerd busy after the wake) does not block sleep_watch: sleep_state gives up and the next poll handles the wake
#  3. legacy: the test-result bookkeeping (tset / test_report) is not run inside sleep_apply any more, it is detached
cd "$(dirname "$0")/.." || exit 2
fail=0; bad() { echo "FAIL $1"; fail=1; }
command -v perl >/dev/null 2>&1 || { echo "sleep-wake-poll: skipped (no perl)"; exit 0; }
T=${TMPDIR:-/tmp}/vd-sleepwake.$$; mkdir -p "$T/bin"; trap 'kill $(cat "$T"/*.pid 2>/dev/null) 2>/dev/null; pkill -f "$T/bin/" 2>/dev/null; rm -rf "$T"' EXIT

# ---- fake tools ----
cat > "$T/bin/lipc-get-prop" <<EOF
#!/bin/sh
# lipc-get-prop -s com.lab126.powerd state / isScreenSaver
case "\$*" in
    *isScreenSaver*) [ -s "$T/ss.val" ] && { cat "$T/ss.val"; exit 0; }; exit 1 ;;
esac
if [ -f "$T/hang.once" ]; then rm -f "$T/hang.once"; exec sleep 40; fi
cat "$T/powerd.state" 2>/dev/null
EOF
cat > "$T/bin/lipc-wait-event" <<EOF
#!/bin/sh
# single-shot: print the first event named in $T/events (one per line, consumed), else block until killed
while :; do
    if [ -s "$T/events" ]; then ev=\$(sed -n 1p "$T/events"); sed 1d "$T/events" > "$T/events.n"; mv "$T/events.n" "$T/events"; echo "\$ev"; exit 0; fi
    sleep 0.2
done
EOF
cat > "$T/bin/usleep" <<'EOF'
#!/bin/sh
perl -e 'select(undef,undef,undef,$ARGV[0]/1000000)' "${1:-0}"
EOF
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH"
now() { perl -MTime::HiRes=time -e 'printf "%.2f\n", time'; }
# 1 second granularity is enough, but keep sub-second for the log
vd_timeout() { vt_s=$1; shift; perl -e 'alarm shift; exec @ARGV' "$vt_s" "$@"; }

run_watch() { # which sleep.sh
    W=$T/w; X=$T/x; VD=$T/vd; SYS=$T/sys; LOG=$T/log; rm -rf "$W" "$X" "$T/applied"; mkdir -p "$W" "$X/ctl" "$VD" "$SYS"
    export W X VD SYS LOG
    echo screenSaver > "$T/powerd.state"; : > "$T/events"; : > "$T/applied"
    t() { echo "$(now) $*" >> "$T/log"; }
    alive() { [ -f "$1" ] && kill -0 "$(cat "$1" 2>/dev/null)" 2>/dev/null; }
    freezer_state() { echo THAWED; }
    kindle_ui_mode() { echo stop; }
    sleep_apply() { echo "$(now) $1" >> "$T/applied"; echo "$1" > "$W/sleep.cur"; case "$1" in saver) : > "$W/saver_frozen" ;; active) rm -f "$W/saver_frozen" ;; esac; }
    . "$1"
    # the sourced file redefines sleep_apply: put the fake back
    sleep_apply() { echo "$(now) $1" >> "$T/applied"; echo "$1" > "$W/sleep.cur"; case "$1" in saver) : > "$W/saver_frozen" ;; active) rm -f "$W/saver_frozen" ;; esac; }
    ( sleep_watch ) </dev/null >/dev/null 2>&1 &
    echo $! > "$W/sleep.pid"; cp "$W/sleep.pid" "$T/watch.pid"
}
applied_at() { awk -v w="$1" '$2 == w { print $1; exit }' "$T/applied"; }
wait_applied() { # what timeout_s -> 0 when seen
    i=0; while [ $i -lt $(( $2 * 5 )) ]; do [ -n "$(applied_at "$1")" ] && return 0; usleep 200000; i=$((i + 1)); done; return 1
}
stop_watch() { { rm -f "$W/sleep.pid"; kill $(cat "$T/watch.pid"); pkill -f "$T/bin/lipc-wait-event"; wait; sleep 0.3; } 2>/dev/null; }

for S in host/legacy/boot/lib/sleep.sh host/k49/boot/lib/sleep.sh host/pw6/boot/lib/sleep.sh; do
    echo "== $S"
    # ---- 1. wake without any event ----
    run_watch "$S"
    wait_applied saver 8 || bad "$S: powerd already in the saver at start, sleep_watch did not apply it"
    usleep 1500000
    t0=$(now); echo active > "$T/powerd.state"            # the user wakes the Kindle; powerd sends nothing we can see
    if wait_applied active 10; then
        d=$(perl -e "printf '%.1f', $(applied_at active) - $t0")
        perl -e "exit($d <= 2.8 ? 0 : 1)" || bad "$S: wake without events handled after ${d}s (want <= 2.8)"
    else bad "$S: wake without events never handled"; fi
    stop_watch

    # ---- 2. lipc-get-prop hangs once right when the wake happens ----
    run_watch "$S"
    wait_applied saver 8 || bad "$S: (2) saver not applied"
    usleep 1500000
    : > "$T/hang.once"; echo active > "$T/powerd.state"; t0=$(now)
    if wait_applied active 25; then
        d=$(perl -e "printf '%.1f', $(applied_at active) - $t0")
        perl -e "exit($d <= 14 ? 0 : 1)" || bad "$S: wake after a hung lipc-get-prop handled after ${d}s (want <= 14)"
    else bad "$S: wake after a hung lipc-get-prop never handled (sleep_watch blocked in lipc-get-prop)"; fi
    stop_watch

    # ---- 2b. normal readyToSuspend must NOT auto-wake ----
    (
        W=$T/w_rts; X=$T/x_rts; VD=$T/vd_rts; SYS=$T/sys_rts; LOG=$T/log_rts
        rm -rf "$W" "$X" "$T/rts.applied"; mkdir -p "$W" "$X/ctl" "$VD" "$SYS"
        export W X VD SYS LOG
        t() { :; }; sleep_plog() { :; }; alive() { return 0; }; freezer_state() { echo THAWED; }; kindle_ui_mode() { echo stop; }
        . "$S"
        sleep_apply() { echo "$1" >> "$T/rts.applied"; echo "$1" > "$W/sleep.cur"; [ "$1" = active ] && rm -f "$W/saver_frozen"; }
        sleep_raw_state() { echo readyToSuspend; }
        sleep() { :; }
        me=$$
        echo $$ > "$W/sleep.pid"
        echo saver > "$W/sleep.cur"
        : > "$W/saver_frozen"
        SLEEP_POLL_FAST_N=35
        ( usleep 400000; rm -f "$W/sleep.pid" ) &
        sleep_poll_saver
        [ ! -s "$T/rts.applied" ] || echo "FAIL $S: readyToSuspend triggered auto-wake" > "$T/rts.fail"
        [ ! -f "$W/sleep.powerd_stuck" ] || echo "FAIL $S: readyToSuspend set powerd_stuck" > "$T/rts.fail"
    )
    [ -f "$T/rts.fail" ] && { cat "$T/rts.fail"; fail=1; rm -f "$T/rts.fail"; }

    # ---- 2c. __TIMEOUT__ handling: quiescent CPU stays in saver, awake CPU checks isScreenSaver / stuck recovery ----
    (
        W=$T/w_to; X=$T/x_to; VD=$T/vd_to; SYS=$T/sys_to; LOG=$T/log_to
        export W X VD SYS LOG
        t() { :; }; sleep_plog() { :; }; alive() { return 0; }; freezer_state() { echo THAWED; }; kindle_ui_mode() { echo stop; }
        sleep_apply() { echo "$1" >> "$T/to.applied"; echo "$1" > "$W/sleep.cur"; [ "$1" = active ] && rm -f "$W/saver_frozen"; }
        sleep_raw_state() { echo __TIMEOUT__; }
        sleep() { _slp_n=$((_slp_n + 1)); [ "$_slp_n" -ge 8 ] && rm -f "$W/sleep.pid"; return 0; }
        prep_to() {
            rm -rf "$W" "$X" "$T/to.applied"; mkdir -p "$W" "$X/ctl" "$VD" "$SYS"
            me=$$; echo $$ > "$W/sleep.pid"; echo saver > "$W/sleep.cur"; : > "$W/saver_frozen"
            _slp_n=0; _tk=0
        }

        . "$S"
        # Re-bind mocks after sourcing sleep.sh
        sleep_apply() { echo "$1" >> "$T/to.applied"; echo "$1" > "$W/sleep.cur"; [ "$1" = active ] && rm -f "$W/saver_frozen"; }
        sleep_raw_state() { echo __TIMEOUT__; }

        # 2c-1: Quiescent CPU (tick delta 0 < SLEEP_STUCK_MIN_TICK=50) stays in saver even with isScreenSaver unavailable
        prep_to
        rm -f "$T/ss.val"
        sleep_cpu_tick() { sct_t=100; }
        sleep_poll_saver
        [ ! -s "$T/to.applied" ] && [ ! -f "$W/sleep.powerd_stuck" ] \
            || { echo "FAIL $S: __TIMEOUT__ woke with quiescent CPU" > "$T/to.fail"; exit 1; }

        # 2c-2: Awake CPU (+100 ticks/call) + isScreenSaver=1 stays in saver
        prep_to
        echo 1 > "$T/ss.val"
        sleep_cpu_tick() { _tk=$((_tk + 100)); sct_t=$_tk; }
        sleep_poll_saver
        [ ! -s "$T/to.applied" ] && [ ! -f "$W/sleep.powerd_stuck" ] \
            || { echo "FAIL $S: __TIMEOUT__ with isScreenSaver=1 falsely woke" > "$T/to.fail"; exit 1; }

        # 2c-3: Awake CPU (+100 ticks/call) + isScreenSaver=0 wakes cleanly
        prep_to
        echo 0 > "$T/ss.val"
        sleep_poll_saver
        grep -qx active "$T/to.applied" 2>/dev/null && [ ! -f "$W/sleep.powerd_stuck" ] \
            || { echo "FAIL $S: 2x __TIMEOUT__ + isScreenSaver=0 did not wake active" > "$T/to.fail"; exit 1; }

        # 2c-4: Awake CPU (+100 ticks/call) + isScreenSaver unavailable forces wake & sets sleep.powerd_stuck
        prep_to
        rm -f "$T/ss.val"
        sleep_poll_saver
        grep -qx active "$T/to.applied" 2>/dev/null && [ -f "$W/sleep.powerd_stuck" ] \
            || { echo "FAIL $S: unresponsive powerd did not force wake with sleep.powerd_stuck" > "$T/to.fail"; exit 1; }
    )
    [ -f "$T/to.fail" ] && { cat "$T/to.fail"; fail=1; rm -f "$T/to.fail"; }
done

# ---- 3. legacy: test bookkeeping detached ----
L=host/legacy/boot/lib/sleep.sh
awk '/^sleep_apply\(\)/ {p=1} p {print} p && /^}$/ {exit}' $L > "$T/apply.txt"
grep -q 'test_report' "$T/apply.txt" && bad "legacy sleep_apply still runs test_report inline"
grep -q 'tset ' "$T/apply.txt" && bad "legacy sleep_apply still runs tset inline"
(
    W=$T/w3; VD=$T/vd3; mkdir -p "$W" "$VD"; export W VD
    . $L
    test_on() { return 0; }
    tget() { echo 12:00:00; }
    tset() { sleep 6; }
    test_report() { echo report >> "$T/report.ran"; }
    : > "$W/saver_frozen"
    t0=$(now); sleep_test_note wake.ok; sleep_test_note sleep.ok; t1=$(now)
    perl -e "exit($t1 - $t0 < 1.5 ? 0 : 1)" || echo "FAIL sleep_test_note blocks the caller for $(perl -e "printf '%.1f', $t1 - $t0") s" > "$T/notefail"
    sleep 0.3; kill $(pgrep -f "sleep 6") 2>/dev/null
)
[ -f "$T/notefail" ] && { cat "$T/notefail"; fail=1; }
[ -n "$(grep -c 'sleep_test_note' $L)" ] && [ "$(grep -c 'sleep_test_note' $L)" -ge 3 ] || bad "legacy: sleep_test_note not used from sleep_apply"

[ $fail = 0 ] && echo "sleep-wake-poll: ok"; exit $fail
