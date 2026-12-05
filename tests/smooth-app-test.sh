#!/bin/sh
# Per-app smoothness level (settings_load in host/*/boot/lib/settings.sh). Since 1.5x the global KFB_SMOOTH is expanded first
# (so the panel shows the effective global values) and the app's level a second time on top. Keys the global level sets and
# the app level does not then leaked into the app: global 3 (高清) + 番茄 (KFB_SMOOTH=2) ran with KFB_SETTLE=100, global 4 gave
# it GCN 15 instead of 20. An app with its own level must get exactly what that level gives on the raw settings (as in 1.43);
# the published global values stay expanded.
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL: $*"; exit 1; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
run() { # host global_level app_lines -> "KEY=v ..." of the effective app values, then the published globals
    rm -rf $T/s; mkdir -p $T/s/sys $T/s/x $T/s/w
    echo pw5 > $T/s/sys/model
    [ -n "$2" ] && echo "KFB_SMOOTH=$2" > $T/s/sys/settings.conf || : > $T/s/sys/settings.conf
    printf '%b' "$3" > $T/s/sys/settings.app
    SYS=$T/s/sys X=$T/s/x W=$T/s/w VD=$T/s sh -c '
        t() { :; }; lowmem_ram() { return 0; }; lowmem() { return 0; }; kindle_ui_mode() { echo keep; }; rot_deg() { echo 0; }
        . host/'$1'/boot/lib/settings.sh 2>/dev/null; settings_load 2>/dev/null
        for k in KFB_MODE KFB_SETTLE KFB_HOLD KFB_PACE KFB_CLEAN KFB_REAGL_MIN KFB_SCROLLDU KFB_GCN; do eval "printf \"%s=%s \" $k \"\$$k\""; done
        printf "| GS=%s GSET=%s" "$GLOB_KFB_SMOOTH" "$GLOB_KFB_SETTLE"'
}
FQ='KFB_SMOOTH=2\nKFB_FLASH=6\nKFB_SCROLLDU=300\n'
for h in pw6 k49; do
    base=$(run $h 0 "$FQ" | sed 's/ |.*//')
    for g in 2 3 4; do
        r=$(run $h $g "$FQ")
        [ "${r%% |*}" = "$base" ] || fail "$h: global $g leaks into an app with its own level: [${r%% |*}] want [$base]"
    done
    r=$(run $h 3 "$FQ"); case "$r" in *"GS=3 GSET=50"*) ;; *) fail "$h: published global for level 3 not expanded ($r)" ;; esac
    # an app without its own level still follows the expanded global level
    r=$(run $h 3 'KFB_FLASH=6\n'); case "$r" in *"KFB_SETTLE=50"*) ;; *) fail "$h: app without a level does not inherit global 3 ($r)" ;; esac
done
sh -n host/legacy/boot/lib/settings.sh || fail "syntax legacy settings.sh"
grep -q 'for k in $SMOOTH_KEYS; do eval "$k=\\$RAW_$k"; done' host/legacy/boot/lib/settings.sh || fail "legacy settings_load does not restore raw values for an app level"
echo "smooth-app-test: ok"
