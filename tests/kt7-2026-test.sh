#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Regression tests for Kindle Basic 2026 (KT7 / MT8113 Prosecco / FW 5.20.2.0.1) fixes.
set -eu

cd "$(dirname "$0")/.."
fail=0
bad() { echo "FAIL: $*"; fail=1; }

P=patches/fbink-kt7-2026.patch
[ -f "$P" ] || bad "missing $P"
for pat in '0x1A36u' '0x14DAu' '0x17C5u' 'Prosecco' 'Platpo8' '300U'; do
    grep -q "$pat" "$P" || bad "$P missing $pat"
done
grep -q 'a/fbink\.c' "$P" && bad "$P duplicates fbink.c hunk from fbink-state-dump-args.patch"
grep -q 'fbink-kt7-2026.patch' README.md || bad "README.md does not list fbink-kt7-2026.patch"
grep -q 'fbink-kt7-2026.patch' THIRD_PARTY.md || bad "THIRD_PARTY.md does not list fbink-kt7-2026.patch"

C7=host/pw6/models/kt7.conf
grep -q '^RES_OK="1072x1448"$' "$C7" || bad "$C7: RES_OK not 1072x1448"
grep -q '^HAS_WARMTH=0$' "$C7" || bad "$C7: HAS_WARMTH=0 missing"

T=${TMPDIR:-/tmp}/kt7-2026-test.$$
rm -rf "$T"
mkdir -p "$T/bin" "$T/ps/battery_info" "$T/ps/bd71827_bat" "$T/sys" "$T/vd/models" "$T/w/kfb/ctl"
trap 'rm -rf "$T"' EXIT

printf 'Battery\n' > "$T/ps/battery_info/type"
printf '1040\n' > "$T/ps/battery_info/capacity"
: > "$T/ps/battery_info/uevent"

printf 'Battery\n' > "$T/ps/bd71827_bat/type"
printf '49\n' > "$T/ps/bd71827_bat/capacity"
printf 'Discharging\n' > "$T/ps/bd71827_bat/status"
: > "$T/ps/bd71827_bat/uevent"

cat > "$T/bin/lipc-get-prop" <<'EOF'
#!/bin/sh
exit 1
EOF
cat > "$T/bin/lipc-set-prop" <<EOF
#!/bin/sh
echo "\$*" >> "$T/lipc.set"
EOF
chmod 755 "$T/bin/lipc-get-prop" "$T/bin/lipc-set-prop"
cp "$C7" "$T/vd/models/kt7.conf"
printf 'kt7\n' > "$T/sys/model"

for h in pw6 k49 legacy; do
    sh -n "host/$h/boot/action.sh" || bad "$h action.sh syntax"
    sh -n "host/$h/boot/stop.sh" || bad "$h stop.sh syntax"
    sh -n "host/$h/boot/lib/container.sh" || bad "$h container.sh syntax"
    sh -n "host/$h/boot/lib/input.sh" || bad "$h input.sh syntax"
    sh -n "host/$h/boot/lib/settings.sh" || bad "$h settings.sh syntax"
    sh -n "host/$h/boot/lib/status.sh" || bad "$h status.sh syntax"
    sh -n "host/$h/boot/lib/watchdog.sh" || bad "$h watchdog.sh syntax"
    sh -n "host/$h/boot/lib/energy.sh" || bad "$h energy.sh syntax"
    sh -n "host/$h/boot/lib/memory.sh" || bad "$h memory.sh syntax"
    sh -n "host/$h/VeraDroid-Launch.sh" || bad "$h VeraDroid-Launch.sh syntax"

    grep -q 'kt7) mp_name="Kindle 2026" ;;' "host/$h/boot/lib/memory.sh" || bad "$h memory.sh: kt7 model name"
    grep -q '^    HAS_WARMTH=1 ' "host/$h/boot/lib/settings.sh" || bad "$h settings.sh: HAS_WARMTH default"
    grep -q 'pgrep -P' "host/$h/boot/lib/container.sh" || bad "$h container.sh: pgrep -P fallback"
    grep -q 'mount -o remount,ro,bind \$R/data/media/0/KindleFonts' "host/$h/boot/lib/container.sh" || bad "$h container.sh: KindleFonts ro,bind"
    grep -q 'settings_publish' "host/$h/boot/lib/container.sh" || bad "$h container.sh: settings_publish after sysfont_prepare"
    grep -q 'mount -t tmpfs -o ro,size=4k tmpfs "\$_bp"' "host/$h/boot/lib/container.sh" || bad "$h container.sh: bogus battery mask"
    grep -q 'pgrep -P' "host/$h/boot/stop.sh" || bad "$h stop.sh: pgrep -P fallback"
    grep -q 'ln -s /dev/input/uinput /dev/uinput' "host/$h/boot/lib/input.sh" || bad "$h input.sh: /dev/uinput symlink"
    grep -q '^# DontUseFBInk' "host/$h/VeraDroid-Launch.sh" || bad "$h VeraDroid-Launch.sh: DontUseFBInk"
    grep -q 'VD_LAUNCH_SU=1' "host/$h/VeraDroid-Launch.sh" || bad "$h VeraDroid-Launch.sh: su elevation"

    # Warmth guard in action.sh when kt7.conf sets HAS_WARMTH=0
    sed -e "s|^VD=.*|VD=$T/vd|" -e "s|^W=.*|W=$T/w|" -e "s|^SYS=.*|SYS=$T/sys|" -e "s|^AL=.*|AL=$T/al.log|" \
        "host/$h/boot/action.sh" > "$T/$h.action.sh"
    : > "$T/lipc.set"
    PATH="$T/bin:$PATH" sh "$T/$h.action.sh" warmth +
    [ ! -s "$T/lipc.set" ] || bad "$h action.sh: warmth touched lipc when HAS_WARMTH=0"

    # Battery poke filter in status.sh & watchdog.sh
    : > "$T/ps/battery_info/uevent"
    : > "$T/ps/bd71827_bat/uevent"
    W="$T/w" BAT_PS_DIR="$T/ps" sh -c "$(awk '/^status_bat_poke\(\)/,/^}/' "host/$h/boot/lib/status.sh"); status_bat_poke"
    [ ! -s "$T/ps/battery_info/uevent" ] || bad "$h status_bat_poke poked bogus battery_info"
    [ "$(cat "$T/ps/bd71827_bat/uevent")" = change ] || bad "$h status_bat_poke skipped real bd71827_bat"

    : > "$T/ps/battery_info/uevent"
    : > "$T/ps/bd71827_bat/uevent"
    printf '1000.0 1.0\n' > "$T/up"
    BAT_UPTIME="$T/up" BAT_PS_DIR="$T/ps" sh -c "$(awk '/^bat_poke_tick\(\)/,/^}/' "host/$h/boot/lib/watchdog.sh"); bat_poke_tick"
    [ ! -s "$T/ps/battery_info/uevent" ] || bad "$h bat_poke_tick poked bogus battery_info"
    [ "$(cat "$T/ps/bd71827_bat/uevent")" = change ] || bad "$h bat_poke_tick skipped real bd71827_bat"

    # Energy fallback skips >100% / statusless battery_info and picks 49
    sed "s#/sys/class/power_supply#$T/ps#g" "host/$h/boot/lib/energy.sh" > "$T/$h.energy.sh"
    got=$(PATH="$T/bin:$PATH" sh -c ". $T/$h.energy.sh; bat_level")
    [ "$got" = 49 ] || bad "$h energy.sh bat_level returned '$got' (want 49)"

    # status_write hides warmth when HAS_WARMTH=0 even if powerd returns a value
    cat > "$T/bin/lipc-warmth" <<'EOF'
#!/bin/sh
case "$2" in
    currentAmberLevel) echo 12 ;;
    battLevel) echo 49 ;;
    flIntensity) echo 8 ;;
    flMaxIntensity) echo 24 ;;
    screenSaverTimeout) echo 600 ;;
    isCharging|flAuto|flAlsEnable|alsLux) echo 0 ;;
esac
EOF
    chmod 755 "$T/bin/lipc-warmth"
    cp "$T/bin/lipc-warmth" "$T/bin/lipc-get-prop"
    PATH="$T/bin:$PATH" W="$T/w" X="$T/w/kfb" SYS="$T/sys" VD="$T/vd" BAT_PS_DIR="$T/ps" HAS_WARMTH=0 \
        sh -c "wifi_state() { echo 1; }; lowmem() { return 1; }; kindle_ui_mode() { echo freeze; }; ifconfig() { :; }; . host/$h/boot/lib/status.sh; status_write"
    grep -q '^haswarmth=0$' "$T/w/kfb/ctl/status" || bad "$h status_write did not emit haswarmth=0 when HAS_WARMTH=0"
    PATH="$T/bin:$PATH" W="$T/w" X="$T/w/kfb" SYS="$T/sys" VD="$T/vd" BAT_PS_DIR="$T/ps" HAS_WARMTH=1 \
        sh -c "wifi_state() { echo 1; }; lowmem() { return 1; }; kindle_ui_mode() { echo freeze; }; ifconfig() { :; }; . host/$h/boot/lib/status.sh; status_write"
    grep -q '^haswarmth=1$' "$T/w/kfb/ctl/status" || bad "$h status_write broke haswarmth=1 default"
    printf '#!/bin/sh\nexit 1\n' > "$T/bin/lipc-get-prop"; chmod 755 "$T/bin/lipc-get-prop"
done

sh -n cloud/static/VeraDroid-Launch.sh || bad "cloud/static/VeraDroid-Launch.sh syntax"
grep -q '^# DontUseFBInk' cloud/static/VeraDroid-Launch.sh || bad "cloud/static/VeraDroid-Launch.sh: DontUseFBInk"
grep -q 'VD_LAUNCH_SU=1' cloud/static/VeraDroid-Launch.sh || bad "cloud/static/VeraDroid-Launch.sh: su elevation"

[ "$fail" = 0 ] && echo "kt7-2026: ok"
exit "$fail"
