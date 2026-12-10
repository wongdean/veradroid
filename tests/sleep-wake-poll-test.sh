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
case "\$*" in *isScreenSaver*) cat "$T/ss.val" 2>/dev/null || echo 1; exit 0 ;; esac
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
    ( SLEEP_POLL_FAST_N=${2:-15}; SLEEP_POLL_BACKOFF=0; SLEEP_POLL_SAVER_S=30; sleep_watch ) </dev/null >/dev/null 2>&1 &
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

    # A definitive wake event must interrupt a 30s polling interval even while the state RPC still says saver.
    run_watch "$S" 0
    wait_applied saver 8 || bad "$S: saver not applied before event test"
    echo outOfScreenSaver > "$T/events"
    wait_applied active 4 || bad "$S: wake event did not interrupt the 30s polling interval"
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

    # ---- 2c. __TIMEOUT__ stays in saver unless isScreenSaver=0 ----
    (
        W=$T/w_to; X=$T/x_to; VD=$T/vd_to; SYS=$T/sys_to; LOG=$T/log_to
        rm -rf "$W" "$X" "$T/to.applied"; mkdir -p "$W" "$X/ctl" "$VD" "$SYS"
        export W X VD SYS LOG
        t() { :; }; sleep_plog() { :; }; alive() { return 0; }; freezer_state() { echo THAWED; }; kindle_ui_mode() { echo stop; }
        echo 1 > "$T/ss.val"
        . "$S"
        sleep_apply() { echo "$1" >> "$T/to.applied"; echo "$1" > "$W/sleep.cur"; [ "$1" = active ] && rm -f "$W/saver_frozen"; }
        sleep_raw_state() { echo __TIMEOUT__; }
        sleep() { usleep 50000; }
        me=$$
        echo $$ > "$W/sleep.pid"
        echo saver > "$W/sleep.cur"
        : > "$W/saver_frozen"
        ( usleep 400000; rm -f "$W/sleep.pid" ) &
        sleep_poll_saver
        [ ! -s "$T/to.applied" ] || echo "FAIL $S: __TIMEOUT__ with isScreenSaver=1 falsely woke" > "$T/to.fail"
        echo 0 > "$T/ss.val"
        : > "$T/to.applied"
        echo $$ > "$W/sleep.pid"
        sleep_poll_saver
        grep -qx active "$T/to.applied" 2>/dev/null || echo "FAIL $S: 2x __TIMEOUT__ + isScreenSaver=0 did not wake active" > "$T/to.fail"
        rm -f "$T/ss.val"
    )
    [ -f "$T/to.fail" ] && { cat "$T/to.fail"; fail=1; rm -f "$T/to.fail"; }

    # ---- 2d. GitHub #55: suspend gap / quiescent CPU skips spurious isScreenSaver probe ----
    (
        W=$T/w_s55; X=$T/x_s55; VD=$T/vd_s55; SYS=$T/sys_s55; LOG=$T/log_s55
        rm -rf "$W" "$X" "$T/s55.applied" "$T/s55.ss" "$T/s55.n" "$T/s55_bin"
        mkdir -p "$W" "$X/ctl" "$VD" "$SYS" "$T/s55_bin"
        export W X VD SYS LOG
        echo 100 > "$T/s55.wt"; echo "100.00 0" > "$T/s55.up"
        printf 'cpu  1000 0 500 50000 0 0 0 0 0 0\n' > "$T/s55.stat"
        : > "$T/s55.ss"; echo 0 > "$T/s55.ss.calls"; echo 0 > "$T/s55.n"
        cat > "$T/s55_bin/lipc-get-prop" <<EOF
#!/bin/sh
case "\$*" in *isScreenSaver*) c=\$(cat "$T/s55.ss.calls"); echo \$((c + 1)) > "$T/s55.ss.calls"; echo 1; exit 0 ;; esac
echo __TIMEOUT__
EOF
        chmod +x "$T/s55_bin/lipc-get-prop"
        PATH="$T/s55_bin:$PATH"
        t() { echo "$*" >> "$T/s55.log"; }; sleep_plog() { :; }; alive() { return 0; }; freezer_state() { echo THAWED; }; kindle_ui_mode() { echo stop; }
        . "$S"
        sleep_apply() { echo "$1" >> "$T/s55.applied"; echo "$1" > "$W/sleep.cur"; [ "$1" = active ] && rm -f "$W/saver_frozen"; }
        SLEEP_STAT="$T/s55.stat"; SLEEP_UPTIME="$T/s55.up"; SLEEP_NOW_FILE="$T/s55.wt"
        SLEEP_POLL_FAST_N=0; SLEEP_POLL_SAVER_S=0
        sleep() { :; }
        sleep_raw_state() {
            n=$(cat "$T/s55.n"); n=$((n + 1)); echo "$n" > "$T/s55.n"
            # Each poll advances wall clock by 300s (S3 suspend) while uptime advances only 1s & CPU only 2 jiffies
            echo $((100 + n * 300)) > "$T/s55.wt"
            echo "$((100 + n)).00 0" > "$T/s55.up"
            printf 'cpu  %d 0 500 50000 0 0 0 0 0 0\n' $((1000 + n * 2)) > "$T/s55.stat"
            [ "$n" -ge 4 ] && rm -f "$W/sleep.pid"
            echo __TIMEOUT__
        }
        me=$$
        echo $$ > "$W/sleep.pid"; echo saver > "$W/sleep.cur"; : > "$W/saver_frozen"
        sleep_poll_saver
        [ ! -s "$T/s55.applied" ] || echo "FAIL $S: suspend-gap timeouts woke active" > "$T/s55.fail"
        [ "$(cat "$T/s55.ss.calls")" = 0 ] || echo "FAIL $S: suspend-gap timeouts still called isScreenSaver ($(cat "$T/s55.ss.calls")x)" > "$T/s55.fail"
        # Quiescent awake blip (<10 jiffies over >=3s wall with no suspend gap) defers 2x probe
        echo 0 > "$T/s55.n"; echo 0 > "$T/s55.ss.calls"
        echo 100 > "$T/s55.wt"; echo "100.00 0" > "$T/s55.up"
        printf 'cpu  1000 0 500 50000 0 0 0 0 0 0\n' > "$T/s55.stat"
        sleep_raw_state() {
            n=$(cat "$T/s55.n"); n=$((n + 1)); echo "$n" > "$T/s55.n"
            echo $((100 + n * 5)) > "$T/s55.wt"
            echo "$((100 + n * 5)).00 0" > "$T/s55.up"
            printf 'cpu  %d 0 500 50000 0 0 0 0 0 0\n' $((1000 + n * 3)) > "$T/s55.stat"
            [ "$n" -ge 3 ] && rm -f "$W/sleep.pid"
            echo __TIMEOUT__
        }
        echo $$ > "$W/sleep.pid"; echo saver > "$W/sleep.cur"; : > "$W/saver_frozen"
        sleep_poll_saver
        [ "$(cat "$T/s55.ss.calls")" = 0 ] || echo "FAIL $S: quiescent 2x/3x timeout probed isScreenSaver ($(cat "$T/s55.ss.calls")x)" > "$T/s55.fail"
    )
    [ -f "$T/s55.fail" ] && { cat "$T/s55.fail"; fail=1; rm -f "$T/s55.fail"; }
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
