# SPDX-License-Identifier: GPL-3.0-or-later
# 后台应用 / 内存管理。host/pw6、host/k49、host/legacy 三份完全相同（tests/memkeep-test.sh 核对）。
#
# 1. lmkd 杀进程的门槛（LMK_MINFREE）
#    Android 7.1 的 lmkd（Kindle 5.x 内核没有内核 LMK，lmkd 用 memcg 压力事件）：空闲内存和文件缓存都低于某一档就杀
#    oom_adj 不小于那一档的进程。ActivityManager 按“内存 + 屏幕尺寸”选表，Kindle 的大屏选了大屏手机那一档：
#    文件缓存 < 126 MB 就杀 adj >= 300、< 144 MB 杀缓存的应用。1 GB 的 PW6 测试机（2026-11-18）上打开豆瓣阅读 / 晋江，
#    多看、微信读书、豆瓣自己都被杀（桌面 adj 100、输入法 adj 200 也只差一档）。有了 zram，文件缓存常年在 120–150 MB，
#    这张表等于“一打开大应用就清后台”。
#    512 MB（2026-11-21 改）：前台 / 可见 / 可感知仍是 8 / 12 / 16 MB，备份 32 MB、缓存的应用 56 / 64 MB（以前 20 / 24 / 32 MB）。
#    PW5 用户诊断：番茄 + 它的编译把交换区占满、zram 分配失败，内核一直在换页（49 次 page allocation failure），
#    可文件页（应用的代码，正在被反复读回来）一直在 32 MB 以上，按旧表一个后台进程也不杀，机器卡死到只能强制重启。
#    auto：< 700 MB 用小内存表；1 GB 用 24/32/40/48/80/96 MB（前台 / 可见（桌面）/ 可感知（输入法）/
#    备份 / 缓存）。测试机实测同样三个大应用：lmkd 一次都没杀，多看回去 0.9 s（以前冷启动 2.1 s）。
#    stock = 不改（原厂表）；也可以直接写 "页数:adj ..."（最多 6 对，1 页 = 4 KB）。
# 2. 第二块 zram（zram_extra）：zram0 已经在用（Kindle 自己开的，或者上次运行留下的，只能空着时改大小）而且比 ZRAM_MB 小，
#    用 hot_add 再加一块补上差额，不用 swapoff。只在 >= 700 MB 的机型上做（512 MB 机型有 zram_grow，压缩数据也占内存）。
# 3. 桌面 / 输入法不换出（MEM_KEEP）：放进单独的 memory cgroup（vdkeep，swappiness 0），回桌面、弹键盘时不用从 zram
#    解压页面。只针对这两个（加上 MEM_KEEP_APPS），总共几十 MB。auto = >= 700 MB 的机型开。
# 4. 后台应用定时停止（BG_STOP_MIN / BG_STOP_APPS）：列出来的应用离开前台超过 N 分钟就
#    am force-stop（不停用包）。默认关（BG_STOP_MIN=0）；BG_STOP_APPS 逗号分隔的包名。
#    桌面 / 输入法 / 当前前台的应用永远不停。
#    每个应用也可以在桌面的“应用优化”页单独设（宿主在 $X/appknobs 声明选项，存进 settings.apps / 合并表 $X/appprof）：
#    KEEPALIVE=1 保持后台（也放进 vdkeep，不被定时停止）；BGSTOP=N 离开前台 N 分钟后停止（0 = 不停）。
# 5. 开机自启（BOOT_BLOCK）：第三方应用的开机广播接收器（BOOT_COMPLETED / LOCKED_BOOT_COMPLETED）
#    pm disable 掉，开机时不再自己起来、弹到桌面上面（稻壳阅读器的协议页盖住桌面，docs/TASKS.md）。闹钟 / 日历 / 待办类和
#    BOOT_ALLOW 里的包不动。关掉的记在 $SYS/bootblock.list，BOOT_BLOCK=0 时 pm enable 回来（本来就关着的不碰、不记）。默认开。
# 6. Wi-Fi 空闲关闭（WIFI_IDLE_OFF_MIN）：Android 在前台、Wi-Fi 收发低于 WIFI_IDLE_BPS 超过 N 分钟就关
#    Wi-Fi；之后前台一换应用 / 回桌面就重新打开。默认关（推送 / 同步会断）。
# 前台信号来自 appprof_fg（VeraHome 的 "fg <包名>"），这里只记时间：mem_fg。

lmk_targets() {
    case "${LMK_MINFREE:-auto}" in
        stock|off|0) return 1 ;;
        auto)
            if lowmem_ram 2>/dev/null; then echo "2048:0 3072:100 4096:200 8192:300 14336:900 16384:906"
            else echo "6144:0 8192:100 10240:200 12288:300 20480:900 24576:906"; fi ;;
        *)
            lt_n=0
            for lt_p in $LMK_MINFREE; do
                case "$lt_p" in *[!0-9:-]*|:*|*:|*:*:*|*-*-*) return 1 ;; *:*) ;; *) return 1 ;; esac
                lt_n=$((lt_n + 1))
            done
            [ $lt_n -ge 1 ] && [ $lt_n -le 6 ] || return 1
            echo "$LMK_MINFREE" ;;
    esac
}

# 把门槛发给 lmkd（afterboot 的 lmk_tune 和 watchdog 在 system_server 重启后调用）
lmk_send() {
    lt_t=$(lmk_targets) || { t "lmk: lmkd thresholds left as stock (LMK_MINFREE=${LMK_MINFREE})"; return 0; }
    [ -x "$VD/bin/vdlmk" ] || { t "lmk: vdlmk missing"; return 0; }
    lt_s=/proc/$P/root/dev/socket/lmkd
    lt_i=0; while [ ! -S "$lt_s" ] && [ $lt_i -lt 30 ]; do sleep 1; lt_i=$((lt_i + 1)); done
    if [ -S "$lt_s" ]; then
        # lmkd 正在重启 / 刚换连接时偶尔连不上：隔 2 / 4 秒再试（GitHub #28）。LMK_QUIET=1（看门狗的定时补发）只在失败时记日志
        lt_ok=
        for lt_w in 2 4 0; do
            if [ -n "${LMK_QUIET:-}" ]; then "$VD/bin/vdlmk" "$lt_s" $lt_t >/dev/null 2>&1; else "$VD/bin/vdlmk" "$lt_s" $lt_t >>$LOG 2>&1; fi && { lt_ok=1; break; }
            [ $lt_w = 0 ] || sleep $lt_w
        done
        if [ -n "$lt_ok" ]; then [ -n "${LMK_QUIET:-}" ] || t "lmk: lmkd thresholds set ($lt_t)"; else t "lmk: vdlmk failed (3 tries)"; fi
    else
        t "lmk: lmkd socket missing, kernel minfree only"
    fi
}

# 第二块 zram：补到 ZRAM_MB（见上面 2.）
zram_extra() {
    case "${ZRAM_EXTRA:-auto}" in 0|off) return 0 ;; auto) lowmem_ram 2>/dev/null && return 0 ;; esac
    [ "${ZRAM_MB:-0}" -gt 0 ] 2>/dev/null || return 0
    [ -w /sys/class/zram-control/hot_add ] || return 0
    grep -q '^/dev/zram0 ' /proc/swaps || return 0
    # 已经有别的 zram 交换区（上次运行加的，Kindle 重启前一直在）：不再加
    awk '$1 ~ /^\/dev\/zram[1-9][0-9]*$/ { f = 1 } END { exit !f }' /proc/swaps && return 0
    ze_have=$(awk '$1 == "/dev/zram0" { print int($3 / 1024) }' /proc/swaps)
    ze_need=$((ZRAM_MB - ${ze_have:-0}))
    [ "$ze_need" -ge 64 ] || return 0
    ze_n=$(cat /sys/class/zram-control/hot_add 2>/dev/null)
    case "$ze_n" in ''|*[!0-9]*) t "zram: hot_add failed"; return 0 ;; esac
    ze_b=/sys/block/zram$ze_n
    ze_d=$(cat $ze_b/dev 2>/dev/null)
    [ -e /dev/zram$ze_n ] || { [ -n "$ze_d" ] && mknod /dev/zram$ze_n b ${ze_d%%:*} ${ze_d##*:} 2>/dev/null; }
    type zram_algo_lz4 >/dev/null 2>&1 && zram_algo_lz4 "$ze_b"
    if echo ${ze_need}M > $ze_b/disksize && mkswap /dev/zram$ze_n >/dev/null 2>&1 && swapon -p 100 /dev/zram$ze_n 2>/dev/null; then
        t "zram: zram0 busy at ${ze_have}MB, added zram$ze_n ${ze_need}MB (total ${ZRAM_MB}MB)"
    else
        echo 1 > $ze_b/reset 2>/dev/null; echo $ze_n > /sys/class/zram-control/hot_remove 2>/dev/null
        t "zram: could not add zram$ze_n"
    fi
    return 0
}

MEMKEEP_CG=/sys/fs/cgroup/memory/vdkeep
mem_keep_on() {
    case "${MEM_KEEP:-auto}" in 0|off) return 1 ;; auto) lowmem_ram 2>/dev/null && return 1 ;; esac
    return 0
}
# 桌面 / 输入法放进 vdkeep（进程号变了才写；进程没了 cgroup 自己就空了）。watchdog 每 20 秒、回桌面时各一次
mem_keep_tick() {
    mem_keep_on || return 0
    mk_r=${MEMKEEP_CG%/*}
    [ -f $mk_r/memory.swappiness ] || return 0
    if [ ! -d $MEMKEEP_CG ]; then
        mkdir $MEMKEEP_CG 2>/dev/null || return 0
        echo 0 > $MEMKEEP_CG/memory.swappiness 2>/dev/null
        echo 1 > $MEMKEEP_CG/memory.move_charge_at_immigrate 2>/dev/null
        t "memkeep: cgroup vdkeep (swappiness 0) for home / ime${MEM_KEEP_APPS:+ / $MEM_KEEP_APPS}"
    fi
    _mk_up=
    if [ -r "${WIFI_UPTIME:-/proc/uptime}" ]; then
        read -r _mk_up _ < "${WIFI_UPTIME:-/proc/uptime}" 2>/dev/null; _mk_up=${_mk_up%%.*}
        case "$_mk_up" in ''|*[!0-9]*) _mk_up= ;; esac
    fi
    if [ -n "$_mk_up" ] && [ -r $W/memkeep.t ]; then
        read -r _mk_pt _ < $W/memkeep.t 2>/dev/null
        case "$_mk_pt" in ''|*[!0-9]*) _mk_pt= ;; esac
        [ -n "$_mk_pt" ] && [ "$_mk_up" -ge "$_mk_pt" ] && [ $((_mk_up - _mk_pt)) -lt 60 ] && return 0
    fi
    [ -n "$_mk_up" ] && echo "$_mk_up" > $W/memkeep.t
    for mk_p in com.veradroid.home com.veradroid.ime $(echo "$MEM_KEEP_APPS" | tr ',' ' ') $(mem_knob_pkgs KEEPALIVE 1); do
        for mk_id in $(pidof "$mk_p" 2>/dev/null); do
            grep -qx "$mk_id" $MEMKEEP_CG/cgroup.procs 2>/dev/null || echo "$mk_id" > $MEMKEEP_CG/cgroup.procs 2>/dev/null
        done
    done
    return 0
}
# 停止时：先解冻所有被冻结的后台应用，清理 CPU/内存 cgroup（Android 的进程都已经退出，空的才删得掉）
mem_keep_off() { bg_thaw_all; cpuctl_cleanup; [ -d $MEMKEEP_CG ] && rmdir $MEMKEEP_CG 2>/dev/null; return 0; }

# ---- CPU cgroup 后台限额（cpu.shares=128）：隔离非豁免三方后台，不饿死 Binder/TIME_TICK ----
cpuctl_setup() {
    [ -f "$W/cpuctl.bg" ] && return 0
    _cs_rt=$(awk '$3 == "cgroup" && ("," $4 ",") ~ /,cpu,/ { print $2; exit }' "${CPU_PROC_MOUNTS:-/proc/mounts}" 2>/dev/null)
    if [ -z "$_cs_rt" ]; then
        if awk '$1 == "cpu" && $4 == 1 { ok = 1 } END { exit !ok }' "${CPU_CGROUPS_PROC:-/proc/cgroups}" 2>/dev/null; then
            _cs_rt="$W/cpuctl"
            if mkdir -p "$_cs_rt" 2>/dev/null && mount -t cgroup -o cpu cpu "$_cs_rt" 2>/dev/null; then
                : > "$W/cpuctl.mounted"
            else
                rmdir "$_cs_rt" 2>/dev/null || true
                _cs_rt=
            fi
        fi
    fi
    if [ -n "$_cs_rt" ] && mkdir -p "$_cs_rt/vd_bg" 2>/dev/null &&
       [ -w "$_cs_rt/vd_bg/cpu.shares" ] &&
       echo "${CPU_BG_SHARES:-128}" > "$_cs_rt/vd_bg/cpu.shares" 2>/dev/null; then
        echo "$_cs_rt" > "$W/cpuctl.root"
        echo "$_cs_rt/vd_bg" > "$W/cpuctl.bg"
        t "cpuctl: bg group $_cs_rt/vd_bg (cpu.shares=${CPU_BG_SHARES:-128})"
    else
        [ -n "$_cs_rt" ] && rmdir "$_cs_rt/vd_bg" 2>/dev/null || true
        if [ -f "$W/cpuctl.mounted" ]; then
            umount "$W/cpuctl" 2>/dev/null || umount -l "$W/cpuctl" 2>/dev/null || true
            rmdir "$W/cpuctl" 2>/dev/null || true
            rm -f "$W/cpuctl.mounted"
        fi
        echo none > "$W/cpuctl.bg"
    fi
    return 0
}
cpuctl_cleanup() {
    if [ -r "$W/cpuctl.bg" ] && [ -r "$W/cpuctl.root" ]; then
        read -r _cc_bg < "$W/cpuctl.bg" 2>/dev/null
        read -r _cc_rt < "$W/cpuctl.root" 2>/dev/null
        if [ -n "$_cc_bg" ] && [ "$_cc_bg" != none ] && [ -d "$_cc_bg" ]; then
            if [ -r "$_cc_bg/tasks" ] && [ -w "$_cc_rt/tasks" ]; then
                for _cc_t in $(cat "$_cc_bg/tasks" 2>/dev/null); do echo "$_cc_t" > "$_cc_rt/tasks" 2>/dev/null || true; done
            fi
            rmdir "$_cc_bg" 2>/dev/null || true
        fi
    fi
    if [ -f "$W/cpuctl.mounted" ]; then
        umount "$W/cpuctl" 2>/dev/null || umount -l "$W/cpuctl" 2>/dev/null || true
        rmdir "$W/cpuctl" 2>/dev/null || true
    fi
    rm -f "$W/cpuctl.bg" "$W/cpuctl.root" "$W/cpuctl.mounted" "$W/cpuctl.t"
    return 0
}
bg_cpu_promote() {
    [ -n "$1" ] || return 0
    [ -r "$W/cpuctl.bg" ] && [ -r "$W/cpuctl.root" ] || return 0
    read -r _bp_bg < "$W/cpuctl.bg" 2>/dev/null
    read -r _bp_rt < "$W/cpuctl.root" 2>/dev/null
    [ -n "$_bp_bg" ] && [ "$_bp_bg" != none ] && [ -w "$_bp_rt/cgroup.procs" ] || return 0
    case "$1" in home|com.veradroid.*) return 0 ;; esac
    for _bp_id in $(bg_pkg_pids "$1"); do
        grep -qx "$_bp_id" "$_bp_bg/cgroup.procs" 2>/dev/null && echo "$_bp_id" > "$_bp_rt/cgroup.procs" 2>/dev/null || true
    done
    return 0
}
bg_cpu_tick() {
    [ "${CPU_BG_THROTTLE:-1}" = 1 ] || return 0
    [ -s "$W/memfg.bg" ] || return 0
    [ -f "$W/cpuctl.bg" ] || cpuctl_setup
    read -r _bc_bg < "$W/cpuctl.bg" 2>/dev/null
    [ -n "$_bc_bg" ] && [ "$_bc_bg" != none ] && [ -w "$_bc_bg/cgroup.procs" ] || return 0
    _bc_up=
    if [ -r "${WIFI_UPTIME:-/proc/uptime}" ]; then
        read -r _bc_up _ < "${WIFI_UPTIME:-/proc/uptime}" 2>/dev/null; _bc_up=${_bc_up%%.*}
        case "$_bc_up" in ''|*[!0-9]*) _bc_up= ;; esac
    fi
    if [ -n "$_bc_up" ] && [ -r "$W/cpuctl.t" ]; then
        read -r _bc_pt _ < "$W/cpuctl.t" 2>/dev/null
        case "$_bc_pt" in ''|*[!0-9]*) _bc_pt= ;; esac
        [ -n "$_bc_pt" ] && [ "$_bc_up" -ge "$_bc_pt" ] && [ $((_bc_up - _bc_pt)) -lt 60 ] && return 0
    fi
    [ -n "$_bc_up" ] && echo "$_bc_up" > "$W/cpuctl.t"
    _bc_cur=$(cat "$W/memfg.cur" 2>/dev/null)
    while read -r _bc_p _bc_ts; do
        case "$_bc_p" in ''|home|com.veradroid.*|android|com.android.*|"$_bc_cur") continue ;; esac
        appprof_valid_pkg "$_bc_p" 2>/dev/null || continue
        bg_restrict_allowed "$_bc_p" && continue
        _bc_pids=$(bg_pkg_pids "$_bc_p")
        [ -n "$_bc_pids" ] || continue
        bg_pids_protected "$_bc_pids" && continue
        for _bc_id in $_bc_pids; do
            grep -qx "$_bc_id" "$_bc_bg/cgroup.procs" 2>/dev/null || echo "$_bc_id" > "$_bc_bg/cgroup.procs" 2>/dev/null || true
        done
    done < "$W/memfg.bg"
    return 0
}

# ---- 切换应用冻结后台（BG_FREEZE，默认关；实验开关）----
# 2026-11-25 用户诊断（PW6 微信读书）实证：Android 7.1 没有内核/AMS 级应用冻结协同，切走 1 秒直接 SIGSTOP
# 会打断 onStop/SQLite 提交（Activity stop timeout），60 秒内 TIME_TICK 广播必然触发 BroadcastQueue ANR 被 system_server
# SIGKILL，导致微信读书下载卡住与缓存书籍丢失（WRBook-wal 恢复 917 帧）。因此默认关闭；手动开启时也至少等待 BG_FREEZE_DELAY（15s）。
bg_pkg_pids() {
    awk -v p="$1" 'FNR == 1 { sub(/\0.*/, ""); if ($0 == p || index($0, p ":") == 1) { f = FILENAME; sub(/^\/proc\//, "", f); sub(/\/cmdline$/, "", f); print f } }' /proc/[0-9]*/cmdline 2>/dev/null
}
# 进程保护检查：任一子进程 oom_score_adj <= 200（前台 / 可见 / 可感知如前台服务 TTS、下载）即跳过冻结/停止
bg_pids_protected() {
    for bp_id in $1; do
        [ -r "/proc/$bp_id/oom_score_adj" ] || continue
        bp_adj=$(cat "/proc/$bp_id/oom_score_adj" 2>/dev/null)
        case "$bp_adj" in ''|*[!0-9-]*) continue ;; esac
        [ "$bp_adj" -le 200 ] 2>/dev/null && return 0
    done
    return 1
}
# 音频 / 下载活跃检查（与 idle.sh / wifi_idle_tick 保持一致：VD_AUDIO=1 或音频标志，或 dl.active 35 秒内活跃）
bg_audio_active() {
    [ "${VD_AUDIO:-0}" != 0 ] || [ -f "$W/audio.active" ]
}
bg_dl_active() {
    [ -f "$W/dl.active" ] || return 1
    bd_mt=$(stat -c %Y "$W/dl.active" 2>/dev/null || stat -f %m "$W/dl.active" 2>/dev/null || echo 0)
    bd_now=$(date +%s)
    [ $((bd_now - bd_mt)) -lt 35 ] 2>/dev/null
}
bg_freeze_skip() {
    case "$1" in ""|home|com.veradroid.*|android|com.android.*) return 0 ;; esac
    appprof_valid_pkg "$1" 2>/dev/null || return 0
    [ "$(mem_knob "$1" KEEPALIVE)" = 1 ] && return 0
    case ",${IDLE_FREEZE_EXCLUDE:-}," in *",$1,"*) return 0 ;; esac
    return 1
}
memfg_lock() {
    ml_self=$$; [ -r /proc/self/stat ] && read -r ml_self _ < /proc/self/stat 2>/dev/null || true
    ml_i=0
    while ! mkdir "$W/memfg.lock" 2>/dev/null; do
        ml_lp=$(cat "$W/memfg.lock/pid" 2>/dev/null)
        ml_stale=0
        if [ -n "$ml_lp" ] && ! kill -0 "$ml_lp" 2>/dev/null; then
            ml_stale=1
        else
            ml_mt=$(stat -c %Y "$W/memfg.lock" 2>/dev/null || stat -f %m "$W/memfg.lock" 2>/dev/null || echo 0)
            ml_now=$(date +%s)
            [ "$ml_mt" -gt 0 ] 2>/dev/null && [ $((ml_now - ml_mt)) -ge 15 ] 2>/dev/null && ml_stale=1
        fi
        if [ "$ml_stale" = 1 ]; then
            rm -rf "$W/memfg.lock" 2>/dev/null
            continue
        fi
        ml_i=$((ml_i + 1))
        [ "$ml_i" -ge 40 ] && return 1
        usleep 50000 2>/dev/null || sleep 1
    done
    echo "$ml_self" > "$W/memfg.lock/pid" 2>/dev/null
    return 0
}
memfg_unlock() {
    rm -rf "$W/memfg.lock" 2>/dev/null || true
}
bg_thaw_locked() {
    bt_p=$1
    [ -n "$bt_p" ] || return 0
    [ -s "$W/memfg.frozen" ] && grep -qxF "$bt_p" "$W/memfg.frozen" 2>/dev/null || return 0
    bt_pids=$(bg_pkg_pids "$bt_p")
    [ -n "$bt_pids" ] && kill -CONT $bt_pids 2>/dev/null
    _bp=$$; [ -r /proc/self/stat ] && read -r _bp _ < /proc/self/stat 2>/dev/null || true
    awk -v p="$bt_p" '$0 != p' "$W/memfg.frozen" > "$W/memfg.frozen.tmp.$_bp" 2>/dev/null && mv -f "$W/memfg.frozen.tmp.$_bp" "$W/memfg.frozen"
    [ -n "$bt_pids" ] && t "bgfreeze: thawed $bt_p"
    return 0
}
bg_thaw() {
    [ -n "$1" ] || return 0
    [ -s "$W/memfg.frozen" ] || return 0
    if memfg_lock; then
        bg_thaw_locked "$1"
        memfg_unlock
    else
        bg_thaw_locked "$1"
    fi
    return 0
}
bg_thaw_all_locked() {
    [ -s "$W/memfg.frozen" ] || { rm -f "$W/memfg.frozen"; return 0; }
    while read -r bta_p; do
        [ -n "$bta_p" ] || continue
        bta_pids=$(bg_pkg_pids "$bta_p")
        [ -n "$bta_pids" ] && kill -CONT $bta_pids 2>/dev/null
    done < "$W/memfg.frozen"
    rm -f "$W/memfg.frozen"
    t "bgfreeze: thawed all background apps"
    return 0
}
bg_thaw_all() {
    [ -s "$W/memfg.frozen" ] || { rm -f "$W/memfg.frozen"; return 0; }
    if memfg_lock; then
        bg_thaw_all_locked
        memfg_unlock
    else
        bg_thaw_all_locked
    fi
    return 0
}
bg_freeze_sweep() {
    if [ "${BG_FREEZE:-0}" != 1 ]; then bg_thaw_all; return 0; fi
    bg_audio_active && return 0
    bg_dl_active && return 0
    [ -s "$W/memfg.bg" ] || return 0
    memfg_lock || return 0
    _bfp=$$; [ -r /proc/self/stat ] && read -r _bfp _ < /proc/self/stat 2>/dev/null || true
    bf_now=$(date +%s); bf_delay=${BG_FREEZE_DELAY:-15}
    if [ -s "$W/memfg.bg" ]; then
        while read -r bf_p bf_t; do
            bf_cur=$(cat "$W/memfg.cur" 2>/dev/null)
            [ "$bf_p" = "$bf_cur" ] && continue
            bg_freeze_skip "$bf_p" && continue
            [ -n "$bf_t" ] && [ $((bf_now - bf_t)) -lt "$bf_delay" ] 2>/dev/null && continue
            [ -s "$W/memfg.frozen" ] && grep -qxF "$bf_p" "$W/memfg.frozen" 2>/dev/null && continue
            bf_pids=$(bg_pkg_pids "$bf_p")
            [ -n "$bf_pids" ] || continue
            bg_pids_protected "$bf_pids" && continue
            [ "$bf_p" = "$(cat "$W/memfg.cur" 2>/dev/null)" ] && continue
            # 先更新记录再 SIGSTOP，防止刚 STOP 未落盘时应用切回前台导致 bg_thaw 漏解冻
            echo "$bf_p" >> "$W/memfg.frozen"
            if ! kill -STOP $bf_pids 2>/dev/null; then
                awk -v p="$bf_p" '$0 != p' "$W/memfg.frozen" > "$W/memfg.frozen.tmp.$_bfp" 2>/dev/null && mv -f "$W/memfg.frozen.tmp.$_bfp" "$W/memfg.frozen"
                continue
            fi
            # 二次复核：若在落盘与 SIGSTOP 间隙已切回前台，立刻解冻
            if [ "$bf_p" = "$(cat "$W/memfg.cur" 2>/dev/null)" ]; then
                kill -CONT $bf_pids 2>/dev/null
                bg_thaw_locked "$bf_p"
                continue
            fi
            t "bgfreeze: froze $bf_p ($(echo "$bf_pids" | wc -w | tr -d ' ') procs)"
        done < "$W/memfg.bg"
    fi
    memfg_unlock
    return 0
}

# 前台变了：立刻解冻新前台应用；记下上一个应用离开的时间（BG_STOP / BG_FREEZE 用），回桌面时顺便核对 vdkeep
mem_fg() {
    mf_new=$1; mf_locked=0; mf_changed=0; mf_sched=0
    memfg_lock && mf_locked=1
    mf_old=$(cat $W/memfg.cur 2>/dev/null)
    bg_thaw_locked "$mf_new"
    if [ "$mf_new" != "$mf_old" ]; then
        mf_changed=1
        echo "$mf_new" > $W/memfg.cur
        _bp=$$; [ -r /proc/self/stat ] && read -r _bp _ < /proc/self/stat 2>/dev/null || true
        if [ -n "$mf_old" ] && [ "$mf_old" != home ]; then
            { awk -v p="$mf_old" '$1 != p' $W/memfg.bg 2>/dev/null; echo "$mf_old $(date +%s)"; } > "$W/memfg.bg.tmp.$_bp" && mv -f "$W/memfg.bg.tmp.$_bp" $W/memfg.bg
        fi
        [ -f $W/memfg.bg ] && awk -v p="$mf_new" '$1 != p' $W/memfg.bg > "$W/memfg.bg.tmp.$_bp" 2>/dev/null && mv -f "$W/memfg.bg.tmp.$_bp" $W/memfg.bg
        [ "${BG_FREEZE:-0}" = 1 ] && [ -s "$W/pid" ] && [ -s "$W/memfg.bg" ] && mf_sched=1
    fi
    [ "$mf_locked" = 1 ] && memfg_unlock
    [ "$mf_changed" = 1 ] || return 0
    wifi_idle_wake
    bg_cpu_promote "$mf_new"
    [ "$mf_new" = home ] && { rm -f $W/memkeep.t; mem_keep_tick; }
    if [ "$mf_sched" = 1 ]; then
        ( sleep "${BG_FREEZE_DELAY:-15}"; bg_freeze_sweep ) </dev/null >/dev/null 2>&1 &
    fi
    return 0
}

# 合并表（$X/appprof："<包名> b|u|ub <spec>"）里某个键的值：mem_knob <包名> <键>（只认精确的包名行）
mem_knob() { awk -v p="$1" -v k="$2" '$1 == p { n = split($3, a, ";"); for (i = 1; i <= n; i++) if (index(a[i], k "=") == 1) { print substr(a[i], length(k) + 2); exit } }' $X/appprof 2>/dev/null; }
# 某个键等于某个值的包：mem_knob_pkgs KEEPALIVE 1
mem_knob_pkgs() { awk -v k="$1" -v v="$2" '{ n = split($3, a, ";"); for (i = 1; i <= n; i++) if (a[i] == k "=" v) print $1 }' $X/appprof 2>/dev/null | grep -v '\*$'; }

# 桌面“应用优化”页上宿主管的选项：写 $X/appknobs.d/mem，appprof_publish 拼进 $X/appknobs
# （格式见 VeraHome AppDisplayActivity.Knob："键|标题|标签=值,..."，“跟随”桌面自己加）
mem_knobs() {
    mkdir -p $X/appknobs.d 2>/dev/null || return 0
    { echo "KEEPALIVE|保持后台（不被清理、不换出内存）|关=0,开=1"
      echo "BGSTOP|离开后自动停止（省内存）|不停=0,5 分钟=5,15 分钟=15,30 分钟=30,60 分钟=60"; } > $X/appknobs.d/mem.tmp 2>/dev/null &&
        chmod 644 $X/appknobs.d/mem.tmp && mv -f $X/appknobs.d/mem.tmp $X/appknobs.d/mem
    return 0
}

# 后台定时停止（watchdog 每 20 秒；冻结 / 屏保时 watchdog 不调用）。这个应用自己的 BGSTOP（分钟，0 = 不停）优先；
# 没设的看全局 BG_STOP_MIN + BG_STOP_APPS。KEEPALIVE=1 的永远不停。
bg_stop_tick() {
    [ -s $W/memfg.bg ] || return 0
    bg_audio_active && return 0
    bg_dl_active && return 0
    bs_now=$(date +%s); bs_cur=$(cat $W/memfg.cur 2>/dev/null)
    while read -r bs_p bs_t; do
        case "$bs_p" in home|com.veradroid.home|com.veradroid.ime|"$bs_cur") continue ;; esac
        appprof_valid_pkg "$bs_p" 2>/dev/null || continue
        [ "$(mem_knob "$bs_p" KEEPALIVE)" = 1 ] && continue
        bs_m=$(mem_knob "$bs_p" BGSTOP)
        if [ -z "$bs_m" ]; then
            case ",$BG_STOP_APPS," in *",$bs_p,"*) bs_m=${BG_STOP_MIN:-0} ;; *) continue ;; esac
        fi
        [ "$bs_m" -gt 0 ] 2>/dev/null || continue
        [ $((bs_now - bs_t)) -ge $((bs_m * 60)) ] 2>/dev/null || continue
        bs_pids=$(bg_pkg_pids "$bs_p")
        [ -n "$bs_pids" ] && bg_pids_protected "$bs_pids" && continue
        bg_thaw "$bs_p"
        if type adb_sh_t >/dev/null 2>&1; then adb_sh_t 15 "am force-stop $bs_p"; else adb_sh "am force-stop $bs_p"; fi >/dev/null 2>&1 && t "bgstop: $bs_p stopped ($(( (bs_now - bs_t) / 60 )) min in background)"
        echo "$bs_p" >> $W/memfg.stopped
    done < $W/memfg.bg
    if [ -s $W/memfg.stopped ]; then
        _bp=$$; [ -r /proc/self/stat ] && read -r _bp _ < /proc/self/stat 2>/dev/null || true
        if memfg_lock; then
            awk 'NR == FNR { s[$1] = 1; next } !($1 in s)' $W/memfg.stopped $W/memfg.bg > "$W/memfg.bg.tmp.$_bp" 2>/dev/null && mv -f "$W/memfg.bg.tmp.$_bp" $W/memfg.bg
            memfg_unlock
        fi
        rm -f $W/memfg.stopped
    fi
    return 0
}

# ---- 开机自启（BOOT_BLOCK）----
# 不动的包：自己的、闹钟 / 日历 / 待办 / 提醒类（按包名猜），加上 BOOT_ALLOW（逗号分隔）
boot_block_allowed() {
    case "$1" in com.veradroid.*|android|com.android.*) return 0 ;; esac
    case "$1" in *clock*|*alarm*|*calendar*|*reminder*|*todo*|*ticktick*|*tasks*|*timer*) return 0 ;; esac
    case "$1" in com.ichi2.anki|com.microsoft.todos) return 0 ;; esac     # 复习 / 待办提醒
    case ",$BOOT_ALLOW," in *",$1,"*) return 0 ;; esac
    return 1
}
# dumpsys package r receiver 里 BOOT_COMPLETED / LOCKED_BOOT_COMPLETED 下面列的组件（包名/类名，类名可能以 . 开头）
boot_receivers() {
    adb_sh 'dumpsys package r receiver' 2>/dev/null | tr -d '\r' | awk '
        /^ *[A-Za-z0-9_.]+:$/ { a = $1; sub(/:$/, "", a); on = (a == "android.intent.action.BOOT_COMPLETED" || a == "android.intent.action.LOCKED_BOOT_COMPLETED"); next }
        on && NF >= 2 && $2 ~ /^[A-Za-z0-9_.]+\/[A-Za-z0-9_.$]+$/ { print $2 }' | sort -u
}
# 这个组件现在是不是被（应用或别人）关着：dumpsys package <包> 的 disabledComponents
boot_comp_disabled() {
    adb_sh "dumpsys package $1" 2>/dev/null | tr -d '\r' | awk -v c="$2" '
        /^ *disabledComponents:$/ { on = 1; next } on && /^ *[A-Za-z]+Components:$|^ *[A-Za-z].*:/ { on = 0 }
        on { gsub(/^ +| +$/, ""); if ($0 == c) f = 1 } END { exit !f }'
}
boot_block_apply() {
    bb_l=$SYS/bootblock.list
    if [ "${BOOT_BLOCK:-1}" != 1 ]; then
        [ -s $bb_l ] || return 0
        while read -r bb_c; do adb_sh "pm enable $bb_c" >/dev/null 2>&1; done < $bb_l
        t "bootblock: re-enabled $(wc -l < $bb_l) boot receivers (BOOT_BLOCK=${BOOT_BLOCK})"; rm -f $bb_l
        return 0
    fi
    bb_3=$(adb_sh 'pm list packages -3' 2>/dev/null | tr -d '\r' | sed -n 's/^package://p')
    [ -n "$bb_3" ] || return 0
    bb_n=0; touch $bb_l
    for bb_c in $(boot_receivers); do
        bb_p=${bb_c%%/*}
        printf '%s\n' "$bb_3" | grep -qx "$bb_p" || continue
        # 用户后来放进 BOOT_ALLOW 的：之前关掉的恢复
        if boot_block_allowed "$bb_p"; then
            grep -qxF "$bb_c" $bb_l && adb_sh "pm enable $bb_c" >/dev/null 2>&1 && { grep -vxF "$bb_c" $bb_l > $bb_l.tmp; mv -f $bb_l.tmp $bb_l; t "bootblock: $bb_c allowed again"; }
            continue
        fi
        # 已经是关着的（应用自己关的，比如 WorkManager 没活时的 RescheduleReceiver）：不碰、不记，恢复时才不会把它打开
        bb_cls=${bb_c#*/}; case "$bb_cls" in .*) bb_cls=$bb_p$bb_cls ;; esac
        grep -qxF "$bb_c" $bb_l || ! boot_comp_disabled "$bb_p" "$bb_cls" || continue
        # 每次开机都重新关一遍（WorkManager 之类会在运行时自己把接收器打开）；记录不重复
        adb_sh "pm disable $bb_c" 2>/dev/null | grep -q 'new state: disabled' || continue
        grep -qxF "$bb_c" $bb_l || { echo "$bb_c" >> $bb_l; bb_n=$((bb_n + 1)); }
    done
    t "bootblock: $(wc -l < $bb_l) third-party boot receivers off ($bb_n new)"
    return 0
}

# ---- Android 7.1 原生后台限制（BG_RESTRICT）：RUN_IN_BACKGROUND + Data Saver ----
# 与 BG_FREEZE 原始 SIGSTOP 不同：通过 Android 原生 appops/netpolicy 通知 AMS/JobScheduler/NetworkPolicyManager
# 在应用退到后台（非 TOP / 无前台服务）后温和节流后台服务、定时任务与后台网络；不会冻住 Binder，也不会引发 TIME_TICK ANR 或 WAL 损坏。
bg_restrict_allowed() {
    boot_block_allowed "$1" && return 0
    case "$1" in moe.shizuku.privileged.api) return 0 ;; esac
    case ",${IDLE_FREEZE_EXCLUDE:-}," in *",$1,"*) return 0 ;; esac
    case ",${BG_RUN_ALLOW:-}," in *",$1,"*) return 0 ;; esac
    [ "$(mem_knob "$1" KEEPALIVE)" = 1 ] && return 0
    return 1
}
_bgr_adb() {
    if type adb_sh_t >/dev/null 2>&1; then adb_sh_t "$1" "$2"
    else adb_sh "$2"; fi
}
_bgr_sh() { printf '%s\n' "$2" | _bgr_adb "$1" 'sh -s'; }
bg_restrict_apply() {
    br_l=$SYS/bgrun.list; br_np=$SYS/bgrun.netpolicy; br_wl=$SYS/bgrun.npwl
    if [ "${BG_RESTRICT:-1}" != 1 ]; then
        [ -s "$br_l" ] || [ -f "$br_np" ] || [ -s "$br_wl" ] || return 0
        br_sc='command -v cmd >/dev/null 2>&1 || exit 0'
        br_has=0
        if [ -s "$br_l" ]; then
            while read -r br_p; do
                appprof_valid_pkg "$br_p" 2>/dev/null || continue
                br_sc="$br_sc; cmd appops set $br_p RUN_IN_BACKGROUND allow >/dev/null 2>&1 && echo ALLOW $br_p"
                br_has=1
            done < "$br_l"
        fi
        if [ -s "$br_wl" ]; then
            while read -r br_u; do
                case "$br_u" in ''|*[!0-9]*) continue ;; esac
                br_sc="$br_sc; cmd netpolicy remove restrict-background-whitelist $br_u >/dev/null 2>&1"
                br_has=1
            done < "$br_wl"
        fi
        if [ -f "$br_np" ]; then
            br_sc="$br_sc; cmd netpolicy set restrict-background false >/dev/null 2>&1 && echo NP_OFF"
            br_has=1
        fi
        [ "$br_has" = 1 ] || { rm -f "$br_l" "$br_np" "$br_wl"; return 0; }
        br_out=$(_bgr_sh 30 "$br_sc" 2>/dev/null | tr -d '\r')
        br_rn=$(printf '%s\n' "$br_out" | grep -c '^ALLOW ')
        if [ -s "$br_l" ]; then
            : > "$br_l.tmp"
            while read -r br_p; do
                printf '%s\n' "$br_out" | grep -qx "ALLOW $br_p" || echo "$br_p" >> "$br_l.tmp"
            done < "$br_l"
            if [ -s "$br_l.tmp" ]; then mv -f "$br_l.tmp" "$br_l"; else rm -f "$br_l" "$br_l.tmp"; fi
        fi
        printf '%s\n' "$br_out" | grep -qx 'NP_OFF' && rm -f "$br_np"
        rm -f "$br_wl"; [ -n "$W" ] && rm -f "$W/bgrun.np_na" 2>/dev/null || true
        [ "$br_rn" -gt 0 ] || [ ! -f "$br_np" ] && t "bgrestrict: restored $br_rn third-party apps (BG_RESTRICT=${BG_RESTRICT:-0})"
        return 0
    fi
    br_3=$(_bgr_adb 15 'pm list packages -3' 2>/dev/null | tr -d '\r' | sed -n 's/^package://p')
    [ -n "$br_3" ] || return 0
    # 清理已卸载的包记录
    if [ -s "$br_l" ]; then
        : > "$br_l.tmp"
        while read -r br_p; do
            printf '%s\n' "$br_3" | grep -qx "$br_p" && echo "$br_p" >> "$br_l.tmp"
        done < "$br_l"
        mv -f "$br_l.tmp" "$br_l"
    else
        touch "$br_l"
    fi
    br_sc='command -v cmd >/dev/null 2>&1 || exit 0; cmd appops get android RUN_IN_BACKGROUND >/dev/null 2>&1 || exit 0'
    for br_p in $br_3; do
        appprof_valid_pkg "$br_p" 2>/dev/null || continue
        if bg_restrict_allowed "$br_p"; then
            if grep -qxF "$br_p" "$br_l"; then
                br_sc="$br_sc; cmd appops set $br_p RUN_IN_BACKGROUND allow >/dev/null 2>&1 && echo ALLOW $br_p"
            fi
        else
            br_sc="$br_sc; _st=\$(cmd appops get $br_p RUN_IN_BACKGROUND 2>/dev/null); case \$_st in *ignore*) ;; *'No operations'*|*allow*|*default*) cmd appops set $br_p RUN_IN_BACKGROUND ignore >/dev/null 2>&1 && echo IGN $br_p ;; esac"
        fi
    done
    # Data Saver + 白名单（若镜像 netpolicy 支持；System ready: false 等不支持情形记 $W/bgrun.np_na 缓存跳过）
    if [ -z "$W" ] || [ ! -f "$W/bgrun.np_na" ]; then
        br_want_wl=
        if [ -r "$SYS/data/system/packages.list" ]; then
            for br_wp in com.veradroid.home com.veradroid.ime; do
                br_u=$(awk -v p="$br_wp" '$1 == p { print $2; exit }' "$SYS/data/system/packages.list" 2>/dev/null)
                case "$br_u" in ''|*[!0-9]*) ;; *) br_want_wl="$br_want_wl $br_u" ;; esac
            done
            for br_wp in $br_3; do
                bg_restrict_allowed "$br_wp" || continue
                br_u=$(awk -v p="$br_wp" '$1 == p { print $2; exit }' "$SYS/data/system/packages.list" 2>/dev/null)
                case "$br_u" in ''|*[!0-9]*) ;; *) [ "$br_u" -ge 10000 ] 2>/dev/null && br_want_wl="$br_want_wl $br_u" ;; esac
            done
        fi
        br_sc="$br_sc; if _np=\$(cmd netpolicy get restrict-background 2>/dev/null); then case \$_np in *disabled*) cmd netpolicy set restrict-background true >/dev/null 2>&1; case \$(cmd netpolicy get restrict-background 2>/dev/null) in *enabled*) echo NP_ON ;; *) echo NP_UNAVAIL ;; esac ;; *enabled*) ;; *) echo NP_UNAVAIL ;; esac; fi"
        for br_u in $br_want_wl; do
            if [ ! -s "$br_wl" ] || ! grep -qxF "$br_u" "$br_wl" 2>/dev/null; then
                br_sc="$br_sc; cmd netpolicy add restrict-background-whitelist $br_u >/dev/null 2>&1 && echo WLADD $br_u"
            fi
        done
        if [ -s "$br_wl" ]; then
            while read -r br_u; do
                case "$br_u" in ''|*[!0-9]*) continue ;; esac
                case " $br_want_wl " in *" $br_u "*) continue ;; esac
                br_sc="$br_sc; cmd netpolicy remove restrict-background-whitelist $br_u >/dev/null 2>&1 && echo WLDEL $br_u"
            done < "$br_wl"
        fi
    fi
    br_out=$(_bgr_sh 30 "$br_sc" 2>/dev/null | tr -d '\r')
    br_new=0; br_alw=0
    while IFS= read -r br_line; do
        case "$br_line" in
            "IGN "*)
                br_p=${br_line#IGN }
                appprof_valid_pkg "$br_p" 2>/dev/null || continue
                grep -qxF "$br_p" "$br_l" || { echo "$br_p" >> "$br_l"; br_new=$((br_new + 1)); } ;;
            "ALLOW "*)
                br_p=${br_line#ALLOW }
                grep -vxF "$br_p" "$br_l" > "$br_l.tmp" 2>/dev/null && mv -f "$br_l.tmp" "$br_l"
                br_alw=$((br_alw + 1)) ;;
            NP_ON) [ -n "$W" ] && rm -f "$W/bgrun.np_na" 2>/dev/null; : > "$br_np" ;;
            NP_UNAVAIL) rm -f "$br_np"; [ -n "$W" ] && [ -d "$W" ] && : > "$W/bgrun.np_na" ;;
            "WLADD "*)
                br_u=${br_line#WLADD }
                touch "$br_wl"
                grep -qxF "$br_u" "$br_wl" || echo "$br_u" >> "$br_wl" ;;
            "WLDEL "*)
                br_u=${br_line#WLDEL }
                [ -s "$br_wl" ] && grep -vxF "$br_u" "$br_wl" > "$br_wl.tmp" 2>/dev/null && mv -f "$br_wl.tmp" "$br_wl" ;;
        esac
    done <<EOF
$br_out
EOF
    t "bgrestrict: $(wc -l < "$br_l" 2>/dev/null | tr -d ' ') third-party apps restricted ($br_new new, $br_alw restored)"
    return 0
}

# ---- 无可用网络持续超时自动关 Wi-Fi（WIFI_NONET_OFF_MIN；仅无网时计时，已连网从不关，不防居家调试）----
_wifi_status_sync() { type status_write >/dev/null 2>&1 && status_write >/dev/null 2>&1 || true; }
wifi_nonet_tick() {
    [ "${WIFI_NONET_OFF_MIN:-0}" -gt 0 ] 2>/dev/null || { rm -f $W/wifi.nonet $W/wifi.nonet.chk; return 0; }
    type wifi_set >/dev/null 2>&1 || return 0
    { [ -f $W/fwd.id ] || [ -f $W/adbfwd.id ]; } && { rm -f $W/wifi.nonet; return 0; }
    _wn_s=
    if [ -r $W/net.sig ]; then read -r _wn_s < $W/net.sig 2>/dev/null
    elif type net_sig >/dev/null 2>&1; then _wn_s=$(net_sig 2>/dev/null)
    else return 0; fi
    if [ -n "$_wn_s" ] && [ "$_wn_s" != none ]; then
        { [ -f $W/wifi.nonet ] || [ -f $W/wifi.nonet.chk ]; } && rm -f $W/wifi.nonet $W/wifi.nonet.chk
        return 0
    fi
    _wn_up=0
    if [ -r "${WIFI_UPTIME:-/proc/uptime}" ]; then read -r _wn_up _ < "${WIFI_UPTIME:-/proc/uptime}" 2>/dev/null; _wn_up=${_wn_up%%.*}; fi
    case "$_wn_up" in ''|*[!0-9]*) _wn_up=0 ;; esac
    if [ -r $W/sleep.wake_up ]; then
        read -r _wn_wk _ < $W/sleep.wake_up 2>/dev/null
        case "$_wn_wk" in ''|*[!0-9]*) _wn_wk= ;; esac
        if [ -n "$_wn_wk" ] && [ "$_wn_up" -ge "$_wn_wk" ] && [ $((_wn_up - _wn_wk)) -lt 90 ]; then
            return 0
        fi
    fi
    if type wifi_state >/dev/null 2>&1; then
        _wn_ct=; _wn_cs=
        [ -r $W/wifi.nonet.chk ] && read -r _wn_ct _wn_cs _ < $W/wifi.nonet.chk 2>/dev/null
        case "$_wn_ct" in ''|*[!0-9]*) _wn_ct= ;; esac
        if [ -z "$_wn_ct" ] || [ "$_wn_up" -lt "$_wn_ct" ] || [ $((_wn_up - _wn_ct)) -ge 120 ]; then
            _wn_cs=$(wifi_state 2>/dev/null)
            echo "$_wn_up ${_wn_cs:-1}" > $W/wifi.nonet.chk
        fi
        [ "$_wn_cs" = 0 ] && { rm -f $W/wifi.nonet; return 0; }
    fi
    _wn_now=$(date +%s)
    if [ ! -r $W/wifi.nonet ]; then
        echo "$_wn_now" > $W/wifi.nonet
        return 0
    fi
    read -r _wn_since _ < $W/wifi.nonet 2>/dev/null
    case "$_wn_since" in ''|*[!0-9]*) echo "$_wn_now" > $W/wifi.nonet; return 0 ;; esac
    [ "$_wn_now" -lt "$_wn_since" ] && { echo "$_wn_now" > $W/wifi.nonet; return 0; }
    if [ $((_wn_now - _wn_since)) -ge $((WIFI_NONET_OFF_MIN * 60)) ]; then
        type net_sig >/dev/null 2>&1 && [ "$(net_sig 2>/dev/null)" != none ] && { rm -f $W/wifi.nonet $W/wifi.nonet.chk; return 0; }
        if type wifi_state >/dev/null 2>&1 && [ "$(wifi_state 2>/dev/null)" = 0 ]; then
            rm -f $W/wifi.nonet; echo "$_wn_up 0" > $W/wifi.nonet.chk; return 0
        fi
        wifi_set 0 && { rm -f $W/wifi.nonet; echo "$_wn_up 0" > $W/wifi.nonet.chk; t "wifi: no usable network for ${WIFI_NONET_OFF_MIN} min, turned off"; _wifi_status_sync; }
    fi
    return 0
}
# ---- Wi-Fi 空闲关闭（WIFI_IDLE_OFF_MIN）----
wifi_ssh_busy() {
    _ws_f=
    [ -r "${WIFI_PROC_NET_TCP:-/proc/net/tcp}" ] && _ws_f="${WIFI_PROC_NET_TCP:-/proc/net/tcp}"
    [ -r "${WIFI_PROC_NET_TCP6:-/proc/net/tcp6}" ] && _ws_f="${_ws_f:+$_ws_f }${WIFI_PROC_NET_TCP6:-/proc/net/tcp6}"
    [ -n "$_ws_f" ] || return 1
    awk '
        FNR == 1 { next }
        $4 == "01" {
            n = split($2, a, ":")
            if (n == 2 && a[2] ~ /^(08[Aa][Ee]|0016)$/ && a[1] !~ /^(0100007[Ff]|0000000000000000(0000000000000001|[Ff][Ff][Ff][Ff]00000100007[Ff]))$/) {
                found = 1; exit 0
            }
        }
        END { exit !found }
    ' $_ws_f 2>/dev/null
}
_wifi_busy_guard() {
    if [ -f $W/fwd.id ] || [ -f $W/adbfwd.id ] || [ -f $W/adb.until ]; then
        return 0
    fi
    # 锁屏休眠关 Wi-Fi 时不被死掉或半开（zombie dropbear）的 SSH 套接字卡住（除非显式设 WIFI_SAVER_SSH_GUARD=1）；亮屏闲置关 Wi-Fi 仍守住活跃 SSH
    if { [ "${1:-}" != saver ] || [ "${WIFI_SAVER_SSH_GUARD:-0}" = 1 ]; } && wifi_ssh_busy; then
        return 0
    fi
    if [ -f $W/dl.active ]; then
        _wi_dl=$(stat -c %Y "$W/dl.active" 2>/dev/null || stat -f %m "$W/dl.active" 2>/dev/null || echo 0)
        [ $(( $(date +%s) - _wi_dl )) -lt 35 ] && return 0
    fi
    if type pkg_busy >/dev/null 2>&1 && pkg_busy; then
        return 0
    fi
    return 1
}
wifi_idle_tick() {
    wifi_nonet_tick
    [ "${WIFI_IDLE_OFF_MIN:-0}" -gt 0 ] 2>/dev/null || { rm -f $W/wifi.idle; return 0; }
    type wifi_dev >/dev/null 2>&1 && type wifi_set >/dev/null 2>&1 || return 0
    if [ -f $W/wifi.idleoff ]; then
        wi_lt=$(stat -c %Y "$X/lasttouch" 2>/dev/null || stat -f %m "$X/lasttouch" 2>/dev/null || echo 0)
        wi_ot=$(stat -c %Y "$W/wifi.idleoff" 2>/dev/null || stat -f %m "$W/wifi.idleoff" 2>/dev/null || echo 0)
        if [ "$wi_lt" -gt "$wi_ot" ] 2>/dev/null; then
            rm -f $W/wifi.idleoff $W/wifi.idle
            wifi_set 1 && { t "wifi: back on (screen touched after idle off)"; _wifi_status_sync; }
        fi
        return 0
    fi
    if _wifi_busy_guard; then
        rm -f $W/wifi.idle; return 0
    fi
    wi_d=$(wifi_dev)
    [ -d "${WIFI_SYS_NET:-/sys/class/net}/$wi_d" ] || { rm -f $W/wifi.idle; return 0; }
    read -r wi_now _ < "${WIFI_UPTIME:-/proc/uptime}" 2>/dev/null || wi_now=0
    wi_now=${wi_now%%.*}
    case "$wi_now" in ''|*[!0-9]*) wi_now=0 ;; esac
    wi_b=$(( $(cat "${WIFI_SYS_NET:-/sys/class/net}/$wi_d/statistics/rx_bytes" 2>/dev/null || echo 0) + $(cat "${WIFI_SYS_NET:-/sys/class/net}/$wi_d/statistics/tx_bytes" 2>/dev/null || echo 0) ))
    set -- $(cat $W/wifi.idle 2>/dev/null)        # 上次采样时间 字节数 开始空闲的时间
    if [ -z "$1" ]; then echo "$wi_now $wi_b $wi_now" > $W/wifi.idle; return 0; fi
    wi_dt=$((wi_now - $1)); wi_since=$3
    if [ "$wi_now" -lt "$1" ] 2>/dev/null || [ "$wi_b" -lt "$2" ] 2>/dev/null; then
        wi_since=$wi_now
    elif [ "$wi_dt" -gt 0 ] && [ $(( (wi_b - $2) / wi_dt )) -ge ${WIFI_IDLE_BPS:-512} ]; then
        wi_since=$wi_now
    fi
    echo "$wi_now $wi_b $wi_since" > $W/wifi.idle
    if [ -e "$X/lasttouch" ]; then
        wi_lt=$(stat -c %Y "$X/lasttouch" 2>/dev/null || stat -f %m "$X/lasttouch" 2>/dev/null || echo 0)
        [ $(( $(date +%s) - wi_lt )) -lt $((WIFI_IDLE_OFF_MIN * 60)) ] 2>/dev/null && return 0
    fi
    if [ $((wi_now - wi_since)) -ge $((WIFI_IDLE_OFF_MIN * 60)) ]; then
        if type wifi_state >/dev/null 2>&1 && [ "$(wifi_state 2>/dev/null)" = 0 ]; then
            rm -f $W/wifi.idle
            return 0
        fi
        wifi_set 0 && { touch $W/wifi.idleoff; rm -f $W/wifi.idle; t "wifi: idle ${WIFI_IDLE_OFF_MIN} min, turned off (on again at the next app switch)"; _wifi_status_sync; }
    fi
    return 0
}
wifi_idle_wake() {
    [ -f $W/wifi.idleoff ] || return 0
    rm -f $W/wifi.idleoff $W/wifi.idle
    type wifi_set >/dev/null 2>&1 && wifi_set 1 && { t "wifi: back on (app switch after idle off)"; _wifi_status_sync; }
    return 0
}
wifi_saver_off() {
    _ws_off=${WIFI_SAVER_OFF:-1}
    if [ -r "${X:-/dev/null}/settings" ]; then
        _ws_disk=$(sed -n 's/^WIFI_SAVER_OFF=\([01]\)$/\1/p' "$X/settings" 2>/dev/null | tail -1)
        [ -n "$_ws_disk" ] && _ws_off=$_ws_disk
    elif [ -r "${SYS:-/dev/null}/settings.conf" ]; then
        _ws_disk=$(sed -n 's/^WIFI_SAVER_OFF=\([01]\)$/\1/p' "$SYS/settings.conf" 2>/dev/null | tail -1)
        [ -n "$_ws_disk" ] && _ws_off=$_ws_disk
    fi
    [ "$_ws_off" = 1 ] || return 0
    [ -f $W/wifi.saveroff ] || [ -f $W/wifi.idleoff ] && return 0
    type wifi_set >/dev/null 2>&1 || return 0
    _wifi_busy_guard saver && return 0
    if type wifi_state >/dev/null 2>&1; then
        _ws_st=$(wifi_state 2>/dev/null)
        [ "$_ws_st" = 1 ] && rm -f $W/wifi.useroff
        [ "$_ws_st" = 0 ] && return 0
    fi
    [ "$(cat $W/sleep.cur 2>/dev/null)" = saver ] || return 0
    wifi_set 0 && { touch $W/wifi.saveroff; t "wifi: saver on, turned off (will restore on wake)"; _wifi_status_sync; }
    return 0
}
wifi_saver_wake() {
    [ -f $W/wifi.saveroff ] || return 0
    [ "$(cat $W/sleep.cur 2>/dev/null)" = saver ] && return 0
    rm -f $W/wifi.saveroff
    type wifi_set >/dev/null 2>&1 && wifi_set 1 && { t "wifi: restored on wake (after saver off)"; _wifi_status_sync; }
    return 0
}
# 阻止 KFB_TELBLOCK=1 屏蔽 oss.weread.qq.com 后，BusReport 离线备份文件堆积导致每次唤醒循环扫描重试
tel_queue_prune() {
    [ ! -f "${X:-/dev/null}/notelblock" ] || return 0
    [ -f "${W:-/dev/null}/saver_frozen" ] || [ -f "${W:-/dev/null}/frozen" ] || return 0
    _tq_dir="${SYS:-/dev/null}/data/data/com.tencent.weread.eink/files/BusReport/backup/BusReport"
    [ -d "$_tq_dir" ] && [ ! -L "$_tq_dir" ] || return 0
    rm -f "$_tq_dir"/wr-BusReport-*.log 2>/dev/null || true
    return 0
}
