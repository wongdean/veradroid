# SPDX-License-Identifier: GPL-3.0-or-later
# 状态：桌面和面板要显示的东西（电量、前光、色温、Wi-Fi、反色），写进 $X/ctl/status。只在被问时写，不定时轮询（省电）。
# 电量：桌面 / 面板显示的是 Android 的电量（HostLink.status 用 ACTION_BATTERY_CHANGED，盖掉这里的 battery=），而 Android 的电量
# 只在电池 uevent 时更新，平时靠看门狗每 3 分钟写一次 change（bat_poke_tick）。看门狗不在时（Scribe 诊断 2026-11-25：SAVER_EXIT_H
# 的自杀 bug 把看门狗杀了，Android 留着，电量停在 83 %，Kindle 已经 62 %）就一直不动。桌面 / 面板每次要状态时这里也写一次
# change：healthd 马上重读，面板 700 ms / 2.5 s 的复查就拿到新值。冻结时不写；uevent 属性太多的驱动（max77796，见 watchdog.sh）不写。
status_bat_poke() {
    { [ -f "$W/saver_frozen" ] || [ -f "$W/frozen" ]; } && return 0
    _sbp_st=
    for sbp_d in ${BAT_PS_DIR:-/sys/class/power_supply}/*; do
        _sbp_tp=; [ -r "$sbp_d/type" ] && read -r _sbp_tp < "$sbp_d/type" 2>/dev/null
        [ "$_sbp_tp" = Battery ] && [ -r "$sbp_d/status" ] && { _sbp_st=1; break; }
    done
    for sbp_d in ${BAT_PS_DIR:-/sys/class/power_supply}/*; do
        _sbp_tp=; [ -r "$sbp_d/type" ] && read -r _sbp_tp < "$sbp_d/type" 2>/dev/null
        [ "$_sbp_tp" = Battery ] && [ -w "$sbp_d/uevent" ] || continue
        [ "$(wc -l < "$sbp_d/uevent" 2>/dev/null | tr -d " ")" -ge 28 ] 2>/dev/null && continue
        _sbp_c=; [ -r "$sbp_d/capacity" ] && read -r _sbp_c < "$sbp_d/capacity" 2>/dev/null
        case "$_sbp_c" in ''|*[!0-9]*) _sbp_c= ;; esac
        [ -n "$_sbp_c" ] && [ "$_sbp_c" -gt 100 ] 2>/dev/null && continue
        [ -n "$_sbp_st" ] && [ ! -r "$sbp_d/status" ] && continue
        echo change > "$sbp_d/uevent" 2>/dev/null
    done
    return 0
}
_st_ip() {
    _si_out=$(ifconfig "$1" 2>/dev/null) || return 1
    case "$_si_out" in
        *"inet addr:"*) _si_t=${_si_out#*inet addr:}; _si_t=${_si_t%%[!0-9.]*} ;;
        *"inet "*) _si_t=${_si_out#*inet }; _si_t=${_si_t%%[!0-9.]*} ;;
        *) return 1 ;;
    esac
    case "$_si_t" in *.*.*.*) printf '%s\n' "$_si_t" ;; *) return 1 ;; esac
}
status_batt_write() {
    case "$1" in ''|*[!0-9]*) return 0 ;; esac
    [ "$1" -ge 0 ] && [ "$1" -le 100 ] 2>/dev/null || return 0
    _sb_chg=0; [ "$2" = 1 ] && _sb_chg=1
    _sb_p=$$; [ -r /proc/self/stat ] && read -r _sb_p _ < /proc/self/stat 2>/dev/null || true
    { echo "battery=$1"; echo "charging=$_sb_chg"; } > "$X/ctl/batt.tmp.$_sb_p" 2>/dev/null \
        && chmod 0644 "$X/ctl/batt.tmp.$_sb_p" 2>/dev/null \
        && mv -f "$X/ctl/batt.tmp.$_sb_p" "$X/ctl/batt" 2>/dev/null \
        || rm -f "$X/ctl/batt.tmp.$_sb_p" 2>/dev/null
}
status_write() {
    status_bat_poke
    p=com.lab126.powerd
    bat=$(lipc-get-prop $p battLevel 2>/dev/null)
    chg=$(lipc-get-prop $p isCharging 2>/dev/null)
    _vt=; type vd_timeout >/dev/null 2>&1 && _vt="vd_timeout 5"
    fl=$($_vt lipc-get-prop $p flIntensity 2>/dev/null)
    flmax=
    if [ -n "${W:-}" ] && [ -r "$W/fl.max" ]; then
        read -r flmax < "$W/fl.max" 2>/dev/null
        case "$flmax" in ''|*[!0-9]*|0) flmax= ;; esac
    fi
    if [ -z "$flmax" ]; then
        flmax=$($_vt lipc-get-prop $p flMaxIntensity 2>/dev/null)
        case "${W:-}:$flmax" in *:[1-9]*) [ -d "$W" ] && echo "$flmax" > "$W/fl.max" 2>/dev/null || true ;; esac
    fi
    if [ "${HAS_WARMTH:-1}" = 0 ]; then
        warm=
    else
        warm=$($_vt lipc-get-prop $p currentAmberLevel 2>/dev/null)
    fi
    _st_mod=; [ -r "$SYS/model" ] && read -r _st_mod < "$SYS/model" 2>/dev/null
    _has_fl=0
    if [ -n "$fl" ]; then
        _has_fl=1
    elif [ -r /sys/class/backlight/fp9967-bl0/brightness ]; then
        _has_fl=1
        _fb=$(cat /sys/class/backlight/fp9967-bl0/brightness 2>/dev/null)
        _fm=$(cat /sys/class/backlight/fp9967-bl0/max_brightness 2>/dev/null)
        case "$_fb:$_fm" in [0-9]*:[1-9]*) fl=$(( (_fb * ${flmax:-24} + _fm / 2) / _fm )) ;; esac
    else
        case "$_st_mod" in
        ks3) ;;
        *)
            for _bld in /sys/class/backlight/*; do
                [ -r "$_bld/brightness" ] || continue
                _fb=$(cat "$_bld/brightness" 2>/dev/null)
                case "$_fb" in [0-9]*)
                    _has_fl=1
                    _fm=$(cat "$_bld/max_brightness" 2>/dev/null)
                    case "$_fm" in [1-9]*) fl=$(( (_fb * ${flmax:-24} + _fm / 2) / _fm )) ;; esac
                    break ;;
                esac
            done ;;
        esac
    fi
    _has_warm=0
    if [ "${HAS_WARMTH:-1}" = 0 ]; then
        warm=
    elif [ -n "$warm" ]; then
        _has_warm=1
    elif [ -r /sys/class/backlight/fp9967-bl1/brightness ]; then
        _has_warm=1
        _wb=$(cat /sys/class/backlight/fp9967-bl1/brightness 2>/dev/null)
        _wm=$(cat /sys/class/backlight/fp9967-bl1/max_brightness 2>/dev/null)
        case "$_wb:$_wm" in [0-9]*:[1-9]*) warm=$(( (_wb * 24 + _wm / 2) / _wm )) ;; esac
    fi
    wifi=$(wifi_state)
    slp=$(lipc-get-prop $p screenSaverTimeout 2>/dev/null)
    lan=$(_st_ip wlan0)
    # QEMU/USB-net and some jailbreaks expose eth0 instead of wlan0.
    [ -n "$lan" ] || lan=$(_st_ip eth0)
    inv=
    if [ -r "$X/settings" ]; then
        while IFS='=' read -r _sk _sv || [ -n "$_sk" ]; do
            [ "$_sk" = KFB_INVERT ] && inv=$_sv
        done < "$X/settings" 2>/dev/null
    fi
    _sw_v=; [ -r "$VD/version" ] && read -r _sw_v < "$VD/version" 2>/dev/null
    case "$_sw_v" in ''|*[!0-9.]*) [ -r "$VD/version" ] && _sw_v=$(head -1 "$VD/version" 2>/dev/null | tr -cd '0-9.') || _sw_v= ;; esac
    _sw_ic=; [ -r "$VD/image-class" ] && read -r _sw_ic < "$VD/image-class" 2>/dev/null
    case "$_sw_ic" in ''|*[!A-Za-z0-9_-]*) [ -r "$VD/image-class" ] && _sw_ic=$(head -1 "$VD/image-class" 2>/dev/null | tr -cd 'A-Za-z0-9_-') || _sw_ic= ;; esac
    _sw_au=; [ -r "$VD/autoupdate" ] && read -r _sw_au < "$VD/autoupdate" 2>/dev/null
    _sw_ua=; [ -r "$VD/update.available" ] && _sw_ua=$(sed -n 's/^version=//p' "$VD/update.available" 2>/dev/null | head -1 | tr -cd '0-9.')
    _sm_t=0; _sm_a=0
    if [ -r /proc/meminfo ]; then
        while read -r _mk _mv _; do
            case "$_mk" in
                MemTotal:) _sm_t=${_mv:-0} ;;
                MemAvailable:) _sm_a=${_mv:-0} ;;
            esac
            [ "$_sm_t" -gt 0 ] && [ "$_sm_a" -gt 0 ] 2>/dev/null && break
        done < /proc/meminfo 2>/dev/null
    fi
    _fb_bpp=; [ -r /sys/class/graphics/fb0/bits_per_pixel ] && read -r _fb_bpp < /sys/class/graphics/fb0/bits_per_pixel 2>/dev/null
    _sp=$$; read -r _sp _ < /proc/self/stat 2>/dev/null || true
    {
        echo "battery=${bat:-0}"; echo "charging=${chg:-0}"
        echo "light=${fl:-0}"; echo "lightmax=${flmax:-24}"; echo "warmth=${warm:-0}"
        echo "wifi=${wifi:-1}"; echo "invert=${inv:-0}"; echo "sleep=${slp:-600}"; echo "lanip=$lan"
        # 机型 / 固件能力（vd-fwcheck 实测）：只有 PW6 有暖光（currentAmberLevel）；5.16 及更老的固件没有
        # screenSaverTimeout，自动休眠时间改不了。桌面据此隐藏色温、自动休眠设置。
        # 低内存模式（lib/settings.sh）：lowmem = 现在是否生效，lowmem_setting = 用户的选择（auto / on / off），
        # kindleui = Android 在前台时 Kindle 界面的处置（keep 只暂停 / freeze 后台进程冻住 / stop 框架停掉：返回 Kindle 要约一分钟）
        lowmem && echo "lowmem=1" || echo "lowmem=0"
        echo "lowmem_setting=${LOWMEM:-auto}"; echo "kindleui=$(kindle_ui_mode)"
        # 系统更新（桌面的“检查系统更新”和“自动更新”设置用；容器里看不到 $VD）：装的版本、按类别编的系统、
        # 自动更新方式（1 自动安装 / notify 只提醒 / 0 关闭）、只提醒时宿主发现的新版本
        echo "sysversion=$_sw_v"; echo "imageclass=$_sw_ic"
        case "$_sw_au" in 0) echo "autoupdate=0" ;; notify) echo "autoupdate=notify" ;; *) echo "autoupdate=1" ;; esac
        echo "update_available=$_sw_ua"
        echo "memtotal_mb=$((_sm_t / 1024))"; echo "memavail_mb=$((_sm_a / 1024))"
        echo "haswarmth=$_has_warm"
        [ -n "$slp" ] && echo "hassleeptime=1" || echo "hassleeptime=0"
        echo "haslight=$_has_fl"
        if [ "$_st_mod" = cs ] || [ "$_st_mod" = ksc ] || [ "$_fb_bpp" = 32 ]; then echo "hascolor=1"; else echo "hascolor=0"; fi
        # 自动亮度：powerd 有 flAuto，而且机器上真有光线传感器才显示这个开关。
        # 传感器的判断：iio 设备里有 in_illuminance*，或者输入设备 / sensors 类里有名字带 als / lux / light 的。
        # （PW6 普通版实测没有传感器：flAuto 属性在，但没有任何这类设备。签名版 / Scribe 没有真机验证过。）
        if [ -n "${W:-}" ] && [ -f "$W/status.noals" ]; then
            echo "haslightauto=0"
        else
            fla=$(lipc-get-prop $p flAuto 2>/dev/null); als=
            [ "$fla" = 1 ] && [ -n "${W:-}" ] && rm -f "$W/fl.auto_off"
            for _al_p in /sys/bus/iio/devices/*/in_illuminance*; do [ -e "$_al_p" ] && { als=1; break; }; done
            # powerd 自己的读数：alsLux >= 0 = 有传感器（没有传感器时是 -1，PW5 5.16.2 模拟器实测）
            [ -z "$als" ] && ls_l=$(lipc-get-prop $p alsLux 2>/dev/null) && [ "$ls_l" -ge 0 ] 2>/dev/null && als=1
            [ -z "$als" ] && cat /sys/class/input/*/device/name /sys/class/sensors/*/name /sys/bus/iio/devices/*/name 2>/dev/null | grep -qiE "(^|[^a-z])(als|lux|light)" && als=1
            if [ -n "$fla" ] && [ -n "$als" ]; then
                echo "haslightauto=1"; echo "lightauto=$fla"
            else
                echo "haslightauto=0"
                # 只在 powerd 答了 flAuto 和 alsLux 时记“没有传感器”：开机时 powerd 忙 / lipc 超时不能把自动亮度开关整个会话藏掉
                [ -z "$als" ] && [ -n "$fla" ] && [ -n "$ls_l" ] && [ -n "${W:-}" ] && [ -d "$W" ] && : > "$W/status.noals" 2>/dev/null || true
            fi
        fi
        # 蓝牙翻页器桥（bt.sh）：bt=1 桥在跑，btdev=当前接管的设备
        type bt_status_lines >/dev/null 2>&1 && bt_status_lines
        # 电量统计（energy.sh）：batstart=Android 启动时 / 上次充电后的电量，batmins=过了几分钟，batdrain=每小时掉几 %
        type bat_status_lines >/dev/null 2>&1 && bat_status_lines
        # Wi-Fi 省电现在的状态（on / off，读不到就不写）和设置
        ps=$(type wifi_ps_state >/dev/null 2>&1 && wifi_ps_state); [ -n "$ps" ] && echo "wifips=$ps"
        echo "wifipsmode=${WIFI_PS:-auto}"
    } > "$X/ctl/status.tmp.$_sp" && mv -f "$X/ctl/status.tmp.$_sp" $X/ctl/status
    status_batt_write "$bat" "$chg"
}
