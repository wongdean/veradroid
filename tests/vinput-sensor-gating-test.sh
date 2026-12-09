#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# vinput sensor gating: verify tap/accel/ptkeys poll gating, idle accel fd close/open, and upstream boost preservation
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL: $*"; exit 1; }

V=input/vinput.c
grep -q 'static void sensor_sync(void)' "$V" || fail "missing sensor_sync forward decl/def"
grep -q 'static void fd_drain_ev(int fd)' "$V" || fail "missing fd_drain_ev helper"
grep -q 'fd_drain_ev(tapfd)' "$V" || fail "sensor_sync does not drain stale tap events on re-enable"
grep -q 'fd_drain_ev(accelfd)' "$V" || fail "sensor_sync does not drain stale accel events on re-enable"
grep -q 'fd_drain_ev(ptfd)' "$V" || fail "grab handler does not drain stale ptkeys events"
grep -q '!strncmp(ACCELDEV, "/dev/", 5)' "$V" || fail "sensor_sync missing /dev/ guard when closing idle accel fd"
grep -q 'strncmp(ACCELDEV, "/dev/", 5) != 0' "$V" || fail "main still opens /dev/ accel fd eagerly when AUTO_ROTATE may be 0"
grep -q 'int tap_poll = (tapfd >= 0 && !paused && G_TAP) ? tapfd : -1;' "$V" || fail "missing tap_poll gating"
grep -q 'int accel_poll = (accelfd >= 0 && !paused && G_AUTO_ROTATE) ? accelfd : -1;' "$V" || fail "missing accel_poll gating"
grep -q 'int pt_poll = !paused ? ptfd : -1;' "$V" || fail "missing pt_poll gating"
grep -q '{ tap_poll, POLLIN, 0 }, { accel_poll, POLLIN, 0 }, { pt_poll, POLLIN, 0 }' "$V" || fail "pollfd array does not use gated fds"
grep -q 'sensor_sync();' "$V" || fail "sensor_sync never invoked"

# Preserve upstream boost_begin() in both tap_read() and ptkeys_read()
awk '/^static void tap_read/,/^static void fd_drain_ev/' "$V" | grep -q 'boost_begin();' || fail "tap_read dropped boost_begin"
awk '/^static void ptkeys_read/,/^int main/' "$V" | grep -q 'boost_begin();' || fail "ptkeys_read dropped boost_begin"

if [ -f /usr/include/linux/input.h ] && command -v gcc >/dev/null 2>&1; then
    T=$(mktemp -d) || exit 2
    trap 'rm -rf "$T"' EXIT
    gcc -O2 -Wall -Werror -c "$V" -o "$T/vinput.o" || fail "gcc compile failed"
fi

echo "vinput-sensor-gating-test: ok"
