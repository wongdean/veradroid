# SPDX-License-Identifier: GPL-3.0-or-later
# 内存：Kindle 没有 swap。运行期间用内核自带的 zram 做压缩 swap，停止时恢复 swappiness，zram 本身不撤
# （swapoff 要把换出去的页读回来，会拖很久）。zram 的大小只能在它空闲时改。
# 小内存机型（PW5/KT5/KT6，512 MB）：lab126 4.9 内核的启发式 overcommit 拒绝“大于当前可用内存”的单块私有可写映射，
# ART 的 256 MB 堆（memfd + MAP_PRIVATE）和 zygote fork 都会被拒 → zygote 无限崩溃。运行期间改为 1，停止时恢复。
# 957 MB 的 PW6（5.15 内核）不受影响，不改。
# 2026-11-16：1 GB 的机型也要（Kindle Scribe，4.9.77，987 MB，用户诊断）：微信读书打开书时要起 :seg 进程
# （com.tencent.weread.reader.segment.aidl.SegmentService），zygote 的 fork() 失败（“Starting VM process through Zygote failed /
# fork() failed”，zygote 自己不记原因），ActivityManager 就以 “start failure” 强行停掉整个微信读书 —— 用户看到的“打开书闪退”，
# 连续两次。zram 换满时 4.9 的启发式只把 空闲 + 文件缓存 − shmem（ART 的 memfd 堆都算 shmem）+ swap 剩余 当可用，fork 时
# zygote 的每块私有可写映射都要过一次这个检查。所以按内核分：4.x 及更老的内核（k49 的全部机型）运行期间一律改成 1；
# 5.x 的启发式只比总内存 + swap，不受影响。
overcommit_on() {
    mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
    case "$(uname -r)" in [1-4].*) ;; *) [ -n "$mt" ] && [ "$mt" -lt 700000 ] || return 0 ;; esac
    [ -f $W/overcommit.state ] || cat /proc/sys/vm/overcommit_memory > $W/overcommit.state
    echo 1 > /proc/sys/vm/overcommit_memory && t "kernel $(uname -r), ${mt}kB: overcommit_memory=1"
}
overcommit_restore() {
    [ -f $W/overcommit.state ] || return 0
    cat $W/overcommit.state > /proc/sys/vm/overcommit_memory
    rm -f $W/overcommit.state
}
# Kernel LMK (drivers/staging/android/lowmemorykiller.c) is what actually kills
# processes on lab126 4.9. The log "cache X is below limit Y for oom_adj Z"
# comes from the kernel module, NOT lmkd. vdlmk only talks to the lmkd socket;
# ActivityManager often logs "Error writing to lowmemorykiller socket", and the
# stock large-screen table stays (adj0=72MB, adj100=92MB, adj200=108MB).
# User 092A032524017 (Kindle 2022 / KT5, 485 MB): 8× foreground WeRead kills.
# 停止 / 返回 Kindle 时要把 Kindle 原来的那一套改回去（lmk_kernel_restore，zram_restore 调用）：以前只改不回，Android 停了以后
# Kindle 自己一直带着 8 MB 的门槛跑到下次重启——内存紧时内核 LMK 不再提前杀后台进程，Kindle 的界面 / 书库程序被拖进
# 反复回收、卡死，严重时看门狗整机重启（2026-11-21 社区“用完微信读书 Kindle 无限重启”排查时发现；不是重启循环的直接原因）。
LMK_SYS=${LMK_SYS:-/sys/module/lowmemorykiller/parameters}
lmk_kernel_tune() {
    # 看门狗每轮都调：没有内核 LMK 的机器（PW4 等 4.1 内核，只有 lmkd）先返回，不读 meminfo；值已经是我们的就不再写（GitHub #30）
    [ -f "$LMK_SYS/minfree" ] || return 0
    mt=
    if [ -z "$LMK_MEMINFO" ] && [ -n "$_LMK_MEMTOTAL" ]; then
        mt=$_LMK_MEMTOTAL
    elif [ -r "${LMK_MEMINFO:-/proc/meminfo}" ]; then
        while read -r lk_k lk_v _; do
            [ "$lk_k" = "MemTotal:" ] && { mt=$lk_v; break; }
        done < "${LMK_MEMINFO:-/proc/meminfo}"
        [ -z "$LMK_MEMINFO" ] && _LMK_MEMTOTAL=$mt
    fi
    [ -n "$mt" ] && [ "$mt" -lt 700000 ] 2>/dev/null || return 0
    mf=$LMK_SYS/minfree
    ad=$LMK_SYS/adj
    [ -f "$mf" ] || return 0
    # 第一次改之前记下 Kindle 原来的值（看门狗每一轮都会再调一次：已经记过就不再记，免得把我们自己的值当成原值）
    lk_new=; [ -f $W/lmk.state ] || { { cat "$mf"; [ -f "$ad" ] && cat "$ad"; } > $W/lmk.state.tmp 2>/dev/null && mv -f $W/lmk.state.tmp $W/lmk.state && lk_new=1; }
    lk_cur=; read -r lk_cur < "$mf" 2>/dev/null
    [ "$lk_cur" = 2048,3072,4096,8192,14336,16384 ] && [ -f $W/lmk.state ] && return 0
    echo 2048,3072,4096,8192,14336,16384 > "$mf" 2>/dev/null || return 1
    [ -f "$ad" ] && echo 0,100,200,300,900,906 > "$ad" 2>/dev/null || true
    [ -n "$lk_new" ] && t "lmk: kernel minfree 8/12/16/32/56/64MB (stock $(head -n 1 $W/lmk.state) saved, restored on stop)"
    return 0
}
lmk_kernel_restore() {
    [ -f $W/lmk.state ] || return 0
    { read lk_mf; read lk_ad; } < $W/lmk.state
    # 先 adj 后 minfree（内核按下标配对；两组数量一样，顺序无所谓，只要两个都写回）
    [ -n "$lk_ad" ] && [ -f $LMK_SYS/adj ] && echo "$lk_ad" > $LMK_SYS/adj 2>/dev/null
    [ -n "$lk_mf" ] && echo "$lk_mf" > $LMK_SYS/minfree 2>/dev/null && t "lmk: kernel minfree restored to the Kindle's $lk_mf"
    rm -f $W/lmk.state
    return 0
}

# heap + low_ram props. Must run before the container starts (build.prop is read by zygote).
# Do NOT raise 512 MB devices to 256m/512m (that was a PW6-oriented fix and causes LMK kills).
heap_fix() {
    f=$R/system/build.prop
    [ -f "$f" ] || return 0
    mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
    _prop() {
        k=$1; v=$2
        if grep -q "^$k=" "$f"; then
            sed -i "s|^$k=.*|$k=$v|" "$f"
        else
            echo "$k=$v" >> "$f"
        fi
    }
    if [ -n "$mt" ] && [ "$mt" -lt 700000 ]; then
        _prop dalvik.vm.heapstartsize 8m
        _prop dalvik.vm.heapgrowthlimit 128m
        _prop dalvik.vm.heapsize 192m
        _prop dalvik.vm.heapminfree 512k
        _prop dalvik.vm.heapmaxfree 2m
        _prop dalvik.vm.heaptargetutilization 0.75
        _prop ro.config.low_ram true
        _prop ro.config.max_starting_bg 2
        _prop ro.sys.fw.bg_apps_limit 2
        # 换了系统镜像后第一次开机 PackageManager 给所有应用重新 dexopt（pm.dexopt.first-boot，镜像里是 interpret-only）：装了番茄这类
        # 200 MB 以上 dex 的应用时要几百 MB，开机卡死。改成 verify-at-runtime，之后 compile.sh 空闲时再编（compile_low_big）。
        # （models/ram-512.conf 的 #@prop 不行：安装器不拷 models/，那一节从来没生效过）
        [ "${COMPILE_BIG_LOW:-on}" = off ] || _prop pm.dexopt.first-boot verify-at-runtime
        t "low ram ${mt}kB: heap 8/128/192m + ro.config.low_ram=true"
    else
        if grep -q '^dalvik.vm.heapgrowthlimit=128m$' "$f"; then
            sed -i 's/^dalvik.vm.heapgrowthlimit=128m$/dalvik.vm.heapgrowthlimit=256m/; s/^dalvik.vm.heapsize=256m$/dalvik.vm.heapsize=512m/' "$f" \
                && t "heap limit raised to 256m/512m (was 128m)"
        fi
        heap_va_fix "$f"
    fi
    model_prop_fix "$f"
}

# 将 build.prop 中通用的 VeraDroid 机型名替换为准确的 Kindle 机型名，避免微信读书等应用将设备识别为 "other"。
# 仅在当前值为空或通用 VeraDroid/generic/AOSP 时写入，不覆盖用户自定义属性。
model_prop_fix() {
    mp_f=$1
    [ -f "$mp_f" ] || return 0
    mp_m=$(cat "$SYS/model" 2>/dev/null | tr -d '\r\n')
    case "$mp_m" in
        pw6) mp_name="Kindle Paperwhite 6" ;;
        pw7) mp_name="Kindle Paperwhite 7" ;;
        cs)  mp_name="Kindle Colorsoft" ;;
        pw5) mp_name="Kindle Paperwhite 5" ;;
        kt6) mp_name="Kindle 2024" ;;
        kt7) mp_name="Kindle 2026" ;;
        ks)  mp_name="Kindle Scribe" ;;
        ks2) mp_name="Kindle Scribe 2" ;;
        ks3) mp_name="Kindle Scribe 3" ;;
        ksc) mp_name="Kindle Scribe Colorsoft" ;;
        pw4) mp_name="Kindle Paperwhite 4" ;;
        pw3) mp_name="Kindle Paperwhite 3" ;;
        pw2) mp_name="Kindle Paperwhite 2" ;;
        ko3) mp_name="Kindle Oasis 3" ;;
        oa2) mp_name="Kindle Oasis 2" ;;
        oa1) mp_name="Kindle Oasis" ;;
        kv)  mp_name="Kindle Voyage" ;;
        kt4) mp_name="Kindle" ;;
        *)   mp_name="Kindle (VeraDroid)" ;;
    esac
    mp_cur=$(sed -n 's/^ro\.product\.model=//p' "$mp_f" | head -1)
    case "$mp_cur" in
        ""|VeraDroid*|generic*|AOSP*)
            if grep -q '^ro\.product\.model=' "$mp_f"; then
                sed -i "s|^ro\.product\.model=.*|ro.product.model=$mp_name|" "$mp_f"
            else
                echo "ro.product.model=$mp_name" >> "$mp_f"
            fi ;;
    esac
    mp_br=$(sed -n 's/^ro\.product\.brand=//p' "$mp_f" | head -1)
    case "$mp_br" in
        ""|VeraDroid*|generic*|Android*)
            if grep -q '^ro\.product\.brand=' "$mp_f"; then
                sed -i "s|^ro\.product\.brand=.*|ro.product.brand=Kindle|" "$mp_f"
            else
                echo "ro.product.brand=Kindle" >> "$mp_f"
            fi ;;
    esac
    mp_mf=$(sed -n 's/^ro\.product\.manufacturer=//p' "$mp_f" | head -1)
    case "$mp_mf" in
        ""|VeraDroid*|generic*|unknown*)
            if grep -q '^ro\.product\.manufacturer=' "$mp_f"; then
                sed -i "s|^ro\.product\.manufacturer=.*|ro.product.manufacturer=Amazon|" "$mp_f"
            else
                echo "ro.product.manufacturer=Amazon" >> "$mp_f"
            fi ;;
    esac
}

# 32 位应用的地址空间（ARMv7 内核 3G/1G：每个进程 3 GB）。ART 给 Java 堆按 heapsize 预留两块一样大的地址空间：主堆和
# “后台整理”（HomogeneousSpaceCompact）用的备用堆。heapsize=512m 时每个应用一开就占 1 GB 地址（测试机上番茄刚到隐私弹窗：
# memfd:ashmem-dalvik-main 1024 MB，VmSize 1.9 GB）。番茄登录 / 书城这类线程多、插件多的应用再加上 WebView、几百个线程栈，
# 地址用完：创建线程失败（“thread constructor failed: Try again”，SIGABRT）、CursorWindow 映射失败（error -12）——
# 用户诊断（KT6 1 GB）里番茄就是这样闪退的，物理内存还有富余（overcommit=1）。
# 后台 GC 改用 CMS、关掉 OOM 时的整理，ART 就不建备用堆：每个应用省 512 MB 地址，堆上限（heapsize）不变。
# 512 MB 机型不改（heapsize 192m，备用堆只占 192 MB；后台整理能让缓存进程少占实际内存，那边更要紧）。
# 设置 ART_HSPACE=1 恢复原样（两行都删掉）。build.prop 在启动前改，下次启动 Android 生效。
heap_va_fix() { # build.prop
    hv_f=$1
    if [ "${ART_HSPACE:-0}" = 1 ]; then
        grep -q -e '^dalvik.vm.backgroundgctype=CMS$' -e '^dalvik.vm.extra-opts=-XX:DisableHSpaceCompactForOOM$' "$hv_f" || return 0
        grep -v -e '^dalvik.vm.backgroundgctype=CMS$' -e '^dalvik.vm.extra-opts=-XX:DisableHSpaceCompactForOOM$' "$hv_f" > "$hv_f.vdtmp" \
            && cat "$hv_f.vdtmp" > "$hv_f" && t "art: background heap compaction back on (ART_HSPACE=1)"
        rm -f "$hv_f.vdtmp"
        return 0
    fi
    # 镜像里已经有别的 extra-opts / 后台 GC：不去覆盖
    grep -q '^dalvik.vm.extra-opts=' "$hv_f" && ! grep -q '^dalvik.vm.extra-opts=-XX:DisableHSpaceCompactForOOM$' "$hv_f" && return 0
    grep -q '^dalvik.vm.backgroundgctype=' "$hv_f" && ! grep -q '^dalvik.vm.backgroundgctype=CMS$' "$hv_f" && return 0
    hv_n=0
    grep -q '^dalvik.vm.backgroundgctype=CMS$' "$hv_f" || { echo "dalvik.vm.backgroundgctype=CMS" >> "$hv_f" && hv_n=1; }
    grep -q '^dalvik.vm.extra-opts=-XX:DisableHSpaceCompactForOOM$' "$hv_f" || { echo "dalvik.vm.extra-opts=-XX:DisableHSpaceCompactForOOM" >> "$hv_f" && hv_n=1; }
    [ $hv_n = 1 ] && t "art: no backup heap space (background GC CMS): 512 MB less address space per app"
    return 0
}

zram_algo_lz4() {
    _za_f=${1:-/sys/block/zram0}/comp_algorithm
    [ -w "$_za_f" ] || return 0
    if lowmem_ram 2>/dev/null; then
        _za_list="zstd lz4 lzo-rle lzo"
    else
        _za_list="lz4 zstd lzo-rle lzo"
    fi
    for _za_a in $_za_list; do
        if grep -qw "$_za_a" "$_za_f" 2>/dev/null; then
            echo "$_za_a" > "$_za_f" 2>/dev/null && break
        fi
    done
}
swapon_prio() { # <prio> <dev_or_file>
    swapon -p "$1" "$2" 2>/dev/null || swapon "$2" 2>/dev/null
}
KSM_SYS=${KSM_SYS:-/sys/kernel/mm/ksm}
ksm_want() {
    case "${KSM:-auto}" in
        0|off) return 1 ;;
        1|on) return 0 ;;
        *)
            type lowmem_ram >/dev/null 2>&1 && lowmem_ram && return 0
            _km_mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null)
            [ -n "$_km_mt" ] && [ "$_km_mt" -lt 700000 ] 2>/dev/null ;;
    esac
}
ksm_on() {
    [ -w "$KSM_SYS/run" ] || return 0
    if ! ksm_want; then
        [ "$(cat "$KSM_SYS/run" 2>/dev/null)" = 1 ] && {
            [ -f "$W/ksm.state" ] || echo 1 > "$W/ksm.state" 2>/dev/null || true
            echo 0 > "$KSM_SYS/run" 2>/dev/null || true
        }
        t "ksm: off (KSM=${KSM:-auto}, >=700MB RAM)"
        return 0
    fi
    [ -f "$W/ksm.state" ] || cat "$KSM_SYS/run" > "$W/ksm.state" 2>/dev/null || true
    [ -w "$KSM_SYS/pages_to_scan" ] && echo 64 > "$KSM_SYS/pages_to_scan" 2>/dev/null || true
    [ -w "$KSM_SYS/sleep_millisecs" ] && echo 500 > "$KSM_SYS/sleep_millisecs" 2>/dev/null || true
    echo 1 > "$KSM_SYS/run" 2>/dev/null && t "ksm: on (pages_to_scan=64, sleep_millisecs=500)"
    return 0
}
ksm_restore() {
    [ -f "$W/ksm.state" ] || return 0
    [ -w "$KSM_SYS/run" ] && cat "$W/ksm.state" > "$KSM_SYS/run" 2>/dev/null || true
    rm -f "$W/ksm.state"
    return 0
}
swapfile_mb() {
    case "${SWAPFILE_MB:-auto}" in
        auto)
            _sm_mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null)
            if [ -n "$_sm_mt" ] && [ "$_sm_mt" -lt 350000 ] 2>/dev/null; then
                echo 192
            elif [ -n "$_sm_mt" ] && [ "$_sm_mt" -lt 600000 ] 2>/dev/null; then
                echo 128
            else
                echo 0
            fi ;;
        *[!0-9]*|'') echo 0 ;;
        *)
            if [ "$SWAPFILE_MB" -gt 256 ] 2>/dev/null; then echo 256; else echo "$SWAPFILE_MB"; fi ;;
    esac
}
swapfile_on() {
    _sf_n=$(swapfile_mb)
    [ "$_sf_n" -gt 0 ] 2>/dev/null || return 0
    [ -n "$SYS" ] && [ -d "$SYS" ] || return 0
    _sf="$SYS/vdswap.img"
    grep -q "^$_sf " /proc/swaps 2>/dev/null && { touch "$W/swapfile.on" 2>/dev/null || true; return 0; }
    command -v swapon >/dev/null 2>&1 && command -v mkswap >/dev/null 2>&1 || { t "swapfile: no swapon/mkswap"; return 0; }
    _sf_have=$(( $(stat -c %s "$_sf" 2>/dev/null || echo 0) / 1048576 ))
    if [ "$_sf_have" != "$_sf_n" ]; then
        rm -f "$_sf"
        _sf_free=$(df -Pm "$SYS" 2>/dev/null | awk 'NR==2{print $4}')
        [ -n "$_sf_free" ] || _sf_free=$(df -m "$SYS" 2>/dev/null | awk 'NR==2{print $4}')
        if [ -z "$_sf_free" ] || [ "$_sf_free" -le 512 ] 2>/dev/null || [ "$_sf_free" -lt "$_sf_n" ] 2>/dev/null; then
            t "swapfile: not enough space on $SYS (${_sf_free:-?} MB free, need >512 MB)"
            return 0
        fi
        t "swapfile: creating ${_sf_n} MB $_sf"
        nice -n 10 dd if=/dev/zero of="$_sf" bs=1048576 count="$_sf_n" 2>/dev/null \
            && chmod 600 "$_sf" \
            && mkswap "$_sf" >/dev/null 2>&1 \
            || { rm -f "$_sf"; t "swapfile: create failed"; return 0; }
    else
        chmod 600 "$_sf" 2>/dev/null || true
    fi
    swapon_prio 10 "$_sf" || { mkswap "$_sf" >/dev/null 2>&1 && swapon_prio 10 "$_sf"; } || { t "swapfile: swapon failed"; return 0; }
    touch "$W/swapfile.on" 2>/dev/null || true
    t "swapfile: ${_sf_n} MB on ($_sf, prio 10)"
}
swapfile_off() {
    _sf="$SYS/vdswap.img"
    if [ -n "$SYS" ] && grep -q "^$_sf " /proc/swaps 2>/dev/null; then
        if swapoff "$_sf" 2>/dev/null; then
            rm -f "$W/swapfile.on"
            t "swapfile: off ($_sf kept)"
        else
            t "swapfile: swapoff failed"
        fi
    else
        rm -f "$W/swapfile.on" 2>/dev/null || true
    fi
    return 0
}
vm_tune_on() {
    for _vt_kv in "page-cluster:0" "vfs_cache_pressure:${VM_VFS_CACHE_PRESSURE:-60}" "dirty_background_ratio:${VM_DIRTY_BG_RATIO:-5}" "dirty_ratio:${VM_DIRTY_RATIO:-15}" "dirty_writeback_centisecs:${VM_DIRTY_WB_CS:-1500}" "dirty_expire_centisecs:${VM_DIRTY_EXP_CS:-6000}"; do
        _vt_k=${_vt_kv%%:*}; _vt_v=${_vt_kv#*:}; _vt_f=/proc/sys/vm/$_vt_k
        [ -w "$_vt_f" ] || continue
        [ -f "$W/vm.$_vt_k.orig" ] || cat "$_vt_f" > "$W/vm.$_vt_k.orig" 2>/dev/null || true
        echo "$_vt_v" > "$_vt_f" 2>/dev/null || true
    done
}
vm_tune_restore() {
    for _vt_k in page-cluster vfs_cache_pressure dirty_background_ratio dirty_ratio dirty_writeback_centisecs dirty_expire_centisecs; do
        [ -f "$W/vm.$_vt_k.orig" ] || continue
        [ -w "/proc/sys/vm/$_vt_k" ] && cat "$W/vm.$_vt_k.orig" > "/proc/sys/vm/$_vt_k" 2>/dev/null || true
        rm -f "$W/vm.$_vt_k.orig"
    done
}

zram_grow() {
    mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
    [ -n "$mt" ] && [ "$mt" -lt 700000 ] || return 0
    Z=/sys/block/zram0
    grep -q '^/dev/zram0 ' /proc/swaps || return 0
    want=$((256 * 1024 * 1024))
    [ "$(cat $Z/disksize 2>/dev/null)" -lt $want ] 2>/dev/null || return 0
    used=$(awk '$1 == "/dev/zram0" {print $4}' /proc/swaps)               # KB
    avail=$(awk '/^MemAvailable:/{print $2}' /proc/meminfo)
    [ -n "$used" ] && [ -n "$avail" ] && [ "$avail" -gt $((used + 80000)) ] || { t "zram: not enough free memory to resize (used ${used}kB, avail ${avail}kB)"; return 0; }
    prio=$(awk '$1 == "/dev/zram0" {print $5}' /proc/swaps)
    case "$prio" in ""|-*) prio=100 ;; esac      # 内核自动分配的负优先级 swapon -p 不接受
    swapoff /dev/zram0 2>/dev/null || { t "zram: swapoff failed"; return 0; }
    echo 1 > $Z/reset
    zram_algo_lz4 "$Z"
    if echo $want > $Z/disksize && mkswap /dev/zram0 >/dev/null 2>&1 && swapon_prio "${prio:-100}" /dev/zram0; then
        t "zram0 resized to 256MB"
    else
        # 扩不成就恢复成原来的 128 MB，不能让 Kindle 没有交换区
        echo 1 > $Z/reset; zram_algo_lz4 "$Z"; echo $((128 * 1024 * 1024)) > $Z/disksize && mkswap /dev/zram0 >/dev/null 2>&1 && swapon_prio "${prio:-100}" /dev/zram0
        t "zram: resize failed, restored 128MB"
    fi
}
zram_on() {
    overcommit_on
    heap_fix
    lmk_kernel_tune
    vm_tune_on
    ksm_on
    cpu_boost_unwedge
    ktch_boost_sync
    cpu_gov_run_apply
    Z=/sys/block/zram0
    if [ "${ZRAM_MB:-0}" -gt 0 ] && [ -e $Z/disksize ]; then
        # 512 MB 机型上 Kindle 自己已经开了 128 MB 的 zram0，其中大半被 Kindle 的 Java 界面占着；系统一跑起来交换区就满，
        # 一直在回收内存（KT5 模拟器实测 SwapFree 0、kswapd 长期占 CPU），非常卡。Android 启动前内存还宽裕时把它扩到
        # 256 MB（压缩后满载约占 85 MB 实际内存）。swapoff 要把已经换出的页读回来：可用内存不够就不动。扩大后不改回去。
        zram_grow
        if ! grep -q '^/dev/zram0 ' /proc/swaps; then
            [ "$(cat $Z/disksize)" != 0 ] && echo 1 > $Z/reset
            if [ "$(cat $Z/disksize)" = 0 ]; then
                zram_algo_lz4 "$Z"
                echo ${ZRAM_MB}M > $Z/disksize && mkswap /dev/zram0 >/dev/null && swapon_prio 100 /dev/zram0 || {
                    echo 1 > $Z/reset 2>/dev/null; t "zram failed"; }
            else
                t "zram0 busy, skipped"
            fi
        fi
        [ -f $W/zram.state ] || echo "$(cat /proc/sys/vm/swappiness) $(cat $W/vm.page-cluster.orig 2>/dev/null || cat /proc/sys/vm/page-cluster)" > $W/zram.state
        # swappiness：957 MB 的 PW6 用 40（100 会把正在用的应用页也换出去，再用时要从 zram 解压回来）。
        # 512 MB 机型用 100：内存紧的时候 40 让内核去扔文件页（应用的 odex / apk 代码），下一次用到就是一次读盘的主缺页；
        # 换成往 zram 里压匿名页更便宜。KT5 模拟器（stop，3 轮脚本操作）：微信读书主缺页 −25 %，直接回收次数减半；
        # PW5 模拟器冷启动到主界面 81 / 97 / 70 s -> 62 / 65 / 45 s（docs/slim-android.md 第 7 节）。设置里写 VM_SWAPPINESS 可覆盖。
        sw=40; lowmem_ram && sw=100
        echo ${VM_SWAPPINESS:-$sw} > /proc/sys/vm/swappiness
        echo 0 > /proc/sys/vm/page-cluster
        # 实验用：kswapd 提前多少开始回收（watermark_scale_factor，万分之几，内核默认 10）。空 = 不动
        if [ -n "$VM_WATERMARK" ] && [ -w /proc/sys/vm/watermark_scale_factor ]; then
            [ -f $W/wsf.state ] || cat /proc/sys/vm/watermark_scale_factor > $W/wsf.state
            echo "$VM_WATERMARK" > /proc/sys/vm/watermark_scale_factor 2>/dev/null
        fi
        type zram_extra >/dev/null 2>&1 && zram_extra     # zram0 被占着、比 ZRAM_MB 小：再加一块（memkeep.sh）
        t "zram ${ZRAM_MB}MB on"
    fi
    swapfile_on
}
zram_restore() {
    type mem_keep_off >/dev/null 2>&1 && mem_keep_off
    overcommit_restore
    lmk_kernel_restore
    _had_pc=0; [ -f $W/vm.page-cluster.orig ] && _had_pc=1
    vm_tune_restore
    ksm_restore
    ktch_boost_restore
    cpu_gov_run_restore
    swapfile_off
    [ -f $W/zram.state ] || return 0
    read sw pc < $W/zram.state
    echo $sw > /proc/sys/vm/swappiness
    [ "$_had_pc" = 0 ] && [ -n "$pc" ] && echo $pc > /proc/sys/vm/page-cluster
    rm -f $W/zram.state
    [ -f $W/wsf.state ] && cat $W/wsf.state > /proc/sys/vm/watermark_scale_factor 2>/dev/null; rm -f $W/wsf.state
}

# CPU governor (from rel-next-perf): powersave while frozen, restore on thaw. Fail-soft.
cpu_gov_set() {
    want=$1
    [ -n "$want" ] || return 0
    _cgs_root=${CPUFREQ_ROOT:-/sys/devices/system/cpu}
    for g in "$_cgs_root"/cpu*/cpufreq/scaling_governor; do
        [ -f "$g" ] || continue
        if [ ! -f $W/cpu_gov.state ]; then
            cat "$g" > $W/cpu_gov.state
        fi
        echo "$want" > "$g" 2>/dev/null || true
    done
    [ -f $W/cpu_gov.state ] && t "cpu_gov -> $want (was $(cat $W/cpu_gov.state))"
}
cpu_gov_restore() {
    [ -f $W/cpu_gov.state ] || return 0
    _cgs_root=${CPUFREQ_ROOT:-/sys/devices/system/cpu}
    prev=$(cat $W/cpu_gov.state)
    for g in "$_cgs_root"/cpu*/cpufreq/scaling_governor; do
        [ -f "$g" ] || continue
        echo "$prev" > "$g" 2>/dev/null || true
    done
    rm -f $W/cpu_gov.state
    _cgs_w=$(cpu_gov_want 2>/dev/null || true)
    if [ "$prev" = "$_cgs_w" ]; then
        cpu_gov_tune "$prev" "$_cgs_root"
    else
        for _cgs_tf in "$W"/cpu_gov_tune."$prev"_*.orig; do
            [ -f "$_cgs_tf" ] && { cpu_gov_tune "$prev" "$_cgs_root"; break; }
        done
    fi
    t "cpu_gov restored -> $prev"
}
cpu_gov_want() {
    case "${CPU_GOV:-auto}" in
        ''|stock|off) return 1 ;;
        auto)
            case "${CPU_UNAME_R:-$(uname -r 2>/dev/null)}" in
                [5-9].*|[1-9][0-9].*)
                    if [ -r "${1:-}" ]; then
                        if grep -qw ondemand "$1" 2>/dev/null; then echo ondemand
                        elif grep -qw schedutil "$1" 2>/dev/null; then echo schedutil
                        else return 1; fi
                    else
                        echo ondemand
                    fi ;;
                *) return 1 ;;
            esac ;;
        *) echo "$CPU_GOV" ;;
    esac
}
_cpu_gov_set_param() { # dir gov key val
    [ -w "$1/$3" ] || return 0
    _cgp_o="$W/cpu_gov_tune.${2}_${3}.orig"
    [ -f "$_cgp_o" ] || cat "$1/$3" > "$_cgp_o" 2>/dev/null || true
    _cgp_c=; read -r _cgp_c < "$1/$3" 2>/dev/null || true
    [ "$_cgp_c" = "$4" ] || printf '%s\n' "$4" > "$1/$3" 2>/dev/null || true
}
_cpu_gov_tune_dirs() { # root gov
    for _cgd_d in "$1"/cpufreq/policy*/"$2" "$1"/cpu*/cpufreq/"$2" "$1"/cpufreq/"$2"; do
        [ -d "$_cgd_d" ] && printf '%s\n' "$_cgd_d"
    done
}
cpu_gov_tune() { # gov [root]
    _cgt_g=$1; _cgt_r=${2:-${CPUFREQ_ROOT:-/sys/devices/system/cpu}}
    for _cgt_d in $(_cpu_gov_tune_dirs "$_cgt_r" "$_cgt_g"); do
        case "$_cgt_g" in
            ondemand)
                _cpu_gov_set_param "$_cgt_d" ondemand sampling_rate "${CPU_ONDEMAND_SAMPLING_US:-80000}"
                _cpu_gov_set_param "$_cgt_d" ondemand up_threshold "${CPU_ONDEMAND_UP_THRESHOLD:-80}"
                _cpu_gov_set_param "$_cgt_d" ondemand sampling_down_factor "${CPU_ONDEMAND_DOWN_FACTOR:-3}"
                _cpu_gov_set_param "$_cgt_d" ondemand ignore_nice_load "${CPU_ONDEMAND_IGNORE_NICE:-1}"
                ;;
            schedutil)
                _cpu_gov_set_param "$_cgt_d" schedutil rate_limit_us "${CPU_SCHEDUTIL_RATE_US:-20000}"
                ;;
        esac
    done
}
cpu_gov_tune_restore() { # [root]
    _cgt_rr=${1:-${CPUFREQ_ROOT:-/sys/devices/system/cpu}}
    for _cgt_rf in "$W"/cpu_gov_tune.*.orig; do
        [ -f "$_cgt_rf" ] || continue
        _cgt_rb=${_cgt_rf##*/cpu_gov_tune.}; _cgt_rb=${_cgt_rb%.orig}
        _cgt_rg=${_cgt_rb%%_*}; _cgt_rk=${_cgt_rb#*_}
        for _cgt_rd in $(_cpu_gov_tune_dirs "$_cgt_rr" "$_cgt_rg"); do
            [ -w "$_cgt_rd/$_cgt_rk" ] && cat "$_cgt_rf" > "$_cgt_rd/$_cgt_rk" 2>/dev/null || true
        done
        rm -f "$_cgt_rf"
    done
}
cpu_gov_run_apply() {
    _cgr_root=${CPUFREQ_ROOT:-/sys/devices/system/cpu}
    _cgr_set=0; _cgr_last=
    for g in "$_cgr_root"/cpu*/cpufreq/scaling_governor; do
        [ -w "$g" ] || continue
        want=$(cpu_gov_want "${g%/*}/scaling_available_governors") || { cpu_gov_run_restore; return 0; }
        grep -qw "$want" "${g%/*}/scaling_available_governors" 2>/dev/null || {
            [ "${CPU_GOV:-auto}" = auto ] || t "cpu: governor $want not available"
            return 0
        }
        [ -f "$W/cpu_gov_run.state" ] || cat "$g" > "$W/cpu_gov_run.state" 2>/dev/null
        _cgr_cur=; read -r _cgr_cur < "$g" 2>/dev/null
        [ "$_cgr_cur" = "$want" ] || { echo "$want" > "$g" 2>/dev/null && _cgr_set=1; }
        _cgr_last=$want
    done
    [ -n "$_cgr_last" ] && cpu_gov_tune "$_cgr_last" "$_cgr_root"
    [ "$_cgr_set" = 1 ] && t "cpu: governor -> $_cgr_last (was $(cat "$W/cpu_gov_run.state" 2>/dev/null))"
    return 0
}
cpu_gov_run_restore() {
    _cgr_root=${CPUFREQ_ROOT:-/sys/devices/system/cpu}
    if [ -f "$W/cpu_gov_run.state" ]; then
        prev=$(cat "$W/cpu_gov_run.state" 2>/dev/null)
        if [ -n "$prev" ]; then
            for g in "$_cgr_root"/cpu*/cpufreq/scaling_governor; do
                [ -w "$g" ] && echo "$prev" > "$g" 2>/dev/null || true
            done
        fi
        rm -f "$W/cpu_gov_run.state" "$W/cpu_gov.state"
        cpu_gov_tune_restore "$_cgr_root"
        [ -n "$prev" ] && t "cpu: governor restored -> $prev"
    else
        rm -f "$W/cpu_gov.state"
        cpu_gov_tune_restore "$_cgr_root"
    fi
    return 0
}

SYS_BOOST_NODE=${SYS_BOOST_NODE:-/sys/power/lab126_system_boost}
KTCH_DIR=${KTCH_DIR:-/proc/ktch}
# Release stuck lab126_system_boost refcnt after boot/wake (e.g. KT7 upstart leaves refcnt=1 pinning 2 GHz / VCORE 0.8V).
cpu_boost_unwedge() {
    [ -w "$SYS_BOOST_NODE" ] || return 0
    _cb_i=0; _cb_cleared=0; _cb_first=; _cb_prev=
    while [ "$_cb_i" -lt 4 ]; do
        _cb_v=
        read -r _cb_v < "$SYS_BOOST_NODE" 2>/dev/null || break
        # Stop for zero, negative (<= 0 when Kindle releases boost after boot), or non-numeric state (like "disable").
        _cb_cnt=${_cb_v##*[ =]}
        case "$_cb_cnt" in ''|0|-*|*[!0-9]*) break ;; esac
        [ "$_cb_v" != "$_cb_prev" ] || break
        [ -n "$_cb_first" ] || _cb_first=$_cb_v
        _cb_prev=$_cb_v
        printf 'disable\n' > "$SYS_BOOST_NODE" 2>/dev/null || break
        _cb_cleared=1
        _cb_i=$((_cb_i + 1))
    done
    if [ "$_cb_cleared" = 1 ]; then
        _cb_end=; read -r _cb_end < "$SYS_BOOST_NODE" 2>/dev/null || true
        t "cpu: cleared stuck lab126_system_boost (${_cb_first} -> ${_cb_end:-0})"
    fi
    return 0
}
# Sync MT8113 kernel touch-boost (/proc/ktch/tb_enable) when BOOST_MS=0 or veradroid-input --cpufreq owns boost.
ktch_boost_sync() {
    [ -w "$KTCH_DIR/tb_enable" ] || return 0
    _kb_want_off=0
    if [ "${BOOST_MS:-150}" = 0 ]; then
        _kb_want_off=1
    elif type input_cpufreq_arg >/dev/null 2>&1 && [ -n "$(input_cpufreq_arg 2>/dev/null)" ]; then
        _kb_want_off=1
    elif [ -n "${KTCH_CPUPOLICY:-}" ] && [ -w "$KTCH_CPUPOLICY/scaling_min_freq" ]; then
        _kb_want_off=1
    fi
    if [ "$_kb_want_off" = 1 ]; then
        _kb_cur=; read -r _kb_cur < "$KTCH_DIR/tb_enable" 2>/dev/null || return 0
        [ -f "$W/ktch_tb.orig" ] || printf '%s\n' "$_kb_cur" > "$W/ktch_tb.orig" 2>/dev/null || true
        if [ "$_kb_cur" != 0 ] && printf '0\n' > "$KTCH_DIR/tb_enable" 2>/dev/null; then
            t "cpu: ktch tb_enable -> 0 (was $_kb_cur, BOOST_MS=${BOOST_MS:-150})"
        fi
    else
        ktch_boost_restore
    fi
    return 0
}
ktch_boost_restore() {
    [ -f "$W/ktch_tb.orig" ] || return 0
    [ -w "$KTCH_DIR/tb_enable" ] && cat "$W/ktch_tb.orig" > "$KTCH_DIR/tb_enable" 2>/dev/null || true
    rm -f "$W/ktch_tb.orig"
    return 0
}

# 存储预读：Kindle 把 eMMC 和 loop 设备的 read_ahead_kb 设成 4（每次缺页只读一页）。Android 的应用是几十到一百多 MB 的
# 预编译文件，靠缺页读进来，4 KB 预读时冷启动很慢。PW6 实测（清掉缓存后）：微信读书冷启动 3.6–4.1 s -> 2.5–2.8 s，
# 到界面可见 8.5–9.2 s -> 5.9–6.3 s；Android 开机 15.8 s -> 12.9 s。128 和 256/512/1024 没有差别，取最小的。
# 只调大、不调小；原值记在内存盘里，stop 时恢复。
readahead_on() {
    [ "${READAHEAD_KB:-256}" -gt 0 ] 2>/dev/null || return 0
    : > $W/readahead.saved
    : > $W/iosched.saved
    for b in /sys/block/mmcblk[0-9] /sys/block/loop[0-9]*; do
        [ -d "$b" ] || continue
        case "$b" in */loop*) [ -s "$b/loop/backing_file" ] || continue ;; esac
        f=$b/queue/read_ahead_kb
        if [ -w "$f" ]; then
            ra=${READAHEAD_KB:-256}
            case "$b" in */loop*) ra=${LOOP_READAHEAD_KB:-256} ;; esac
            old=$(cat "$f" 2>/dev/null)
            if [ -n "$old" ]; then
                case "$b" in
                    */loop*)
                        if [ "$old" != "$ra" ]; then
                            echo "$b $old" >> $W/readahead.saved
                            echo "$ra" > "$f" 2>/dev/null || true
                        fi ;;
                    *)
                        if [ "$old" -lt "$ra" ] 2>/dev/null; then
                            echo "$b $old" >> $W/readahead.saved
                            echo "$ra" > "$f" 2>/dev/null || true
                        fi ;;
                esac
            fi
        fi
        sf=$b/queue/scheduler
        if [ -w "$sf" ]; then
            sraw=$(cat "$sf" 2>/dev/null)
            scur=$(printf '%s' "$sraw" | sed -n 's/.*\[\([^]]*\)\].*/\1/p')
            for swant in noop none; do
                case " $sraw " in
                    *" $swant "*|*" [$swant] "*)
                        if [ -n "$scur" ] && [ "$scur" != "$swant" ]; then
                            if echo "$swant" > "$sf" 2>/dev/null; then
                                echo "$b $scur" >> $W/iosched.saved
                            fi
                        fi
                        break ;;
                esac
            done
        fi
    done
    return 0
}
readahead_restore() {
    if [ -f $W/readahead.saved ]; then
        while read b old; do [ -w "$b/queue/read_ahead_kb" ] && echo "$old" > "$b/queue/read_ahead_kb" 2>/dev/null; done < $W/readahead.saved
        rm -f $W/readahead.saved
    fi
    if [ -f $W/iosched.saved ]; then
        while read b old; do [ -w "$b/queue/scheduler" ] && echo "$old" > "$b/queue/scheduler" 2>/dev/null; done < $W/iosched.saved
        rm -f $W/iosched.saved
    fi
    return 0
}

# 保护桌面（com.veradroid.home, -700）和前台运行中的微信读书（com.tencent.weread.eink, -500）：降低 512MB 机型 LMK 误杀风险
_wfp_alive_adj() {
    [ -r "$1" ] || return 1
    _wa_ok=0
    read -r _wa_pids < "$1" 2>/dev/null || return 1
    [ -n "$_wa_pids" ] || return 1
    for _wa_p in $_wa_pids; do
        [ -r "/proc/$_wa_p/oom_score_adj" ] || return 1
        read -r _wa_cur < "/proc/$_wa_p/oom_score_adj" 2>/dev/null || return 1
        [ "$_wa_cur" = "$2" ] || return 1
        _wa_ok=1
    done
    [ "$_wa_ok" = 1 ]
}
weread_fg_protect() {
    if ! _wfp_alive_adj "$W/wfp.home" -700; then
        _vh_pids=$(pidof com.veradroid.home 2>/dev/null)
        if [ -n "$_vh_pids" ]; then
            echo "$_vh_pids" > "$W/wfp.home"
            for _vh_id in $_vh_pids; do
                case "$_vh_id" in ''|*[!0-9]*) continue ;; esac
                [ -w "/proc/$_vh_id/oom_score_adj" ] || continue
                _vh_cur=; read -r _vh_cur < "/proc/$_vh_id/oom_score_adj" 2>/dev/null || continue
                case "$_vh_cur" in ''|-700|*[!0-9-]*) continue ;; esac
                if [ "$_vh_cur" -gt -700 ] 2>/dev/null; then
                    echo -700 > "/proc/$_vh_id/oom_score_adj" 2>/dev/null || true
                fi
            done
        else
            rm -f "$W/wfp.home"
        fi
    fi
    if ! _wfp_alive_adj "$W/wfp.weread" -500; then
        _wfp_pids=$(pidof com.tencent.weread.eink 2>/dev/null)
        [ -n "$_wfp_pids" ] || { rm -f "$W/wfp.weread"; return 0; }
        echo "$_wfp_pids" > "$W/wfp.weread"
        for _wfp_id in $_wfp_pids; do
            case "$_wfp_id" in ''|*[!0-9]*) continue ;; esac
            [ -w "/proc/$_wfp_id/oom_score_adj" ] || continue
            _wfp_cur=; read -r _wfp_cur < "/proc/$_wfp_id/oom_score_adj" 2>/dev/null || continue
            case "$_wfp_cur" in ''|-500|*[!0-9-]*) continue ;; esac
            if [ "$_wfp_cur" -le 100 ] 2>/dev/null; then
                echo -500 > "/proc/$_wfp_id/oom_score_adj" 2>/dev/null || true
            fi
        done
    fi
    return 0
}

# 回环设备直读写（LOOP_DIO，默认 1；docs/pw5-perf.md）。512 MB 的 PW5 / KT5 / KT6 上，Android 的系统盘是 ext4 镜像（loop1），镜像文件
# 在 vfat 的 /mnt/base-us 上，而 /mnt/base-us 本身又是 eMMC 分区上的 loop0。缓冲方式的 loop 把 Android 读过的每一页在页缓存里
# 存三份（ext4 的文件页、vfat 上镜像文件的页、loop0 下面块设备的页），两个 loop 内核线程还各拷一遍。PW5 模拟器（5.18.2，0.93/1.01
# 候选）实测微信读书从桌面冷启动：显示出来要 76–90 s，90 秒内读盘 0.75–1 GB、workingset_refault 19–26 万页、直接内存规整 1.4–1.8 万次；
# 两个 loop 都开直读写以后 17 s 左右，读盘、重新缺页、规整都降到原来的 1/4 到 1/10。内核 4.4 起才有（4.1 / 3.0 的老机型没有，自动跳过）。
# 镜像的 loop 停止时会摘掉，不用恢复；/mnt/base-us 的 loop 是 Kindle 自己的：记下来，stop 时改回缓冲方式。
loopdio_set() { # loopN 0|1
    f=/sys/block/$1/loop/dio
    [ -r "$f" ] || return 1
    [ "$(cat "$f")" = "$2" ] && return 0
    "$VD/bin/vdloopdio" "$(loop_dev $1)" $2 2>>$LOG
}
loopdio_on() {
    [ "${LOOP_DIO:-1}" = 1 ] && [ -x "$VD/bin/vdloopdio" ] || return 0
    d=$(awk '$2 == "/mnt/base-us" {print $1}' /proc/mounts | tail -1)
    n=$(echo "${d##*/}" | sed 's/^loop//')
    case "$d" in /dev/loop*)
        if [ -n "$n" ] && [ "$(cat /sys/block/loop$n/loop/dio 2>/dev/null)" = 0 ] && loopdio_set loop$n 1; then
            echo loop$n > $W/loopdio.base; t "loop dio: /mnt/base-us (loop$n) direct"
        fi ;;
    esac
    for l in $(img_loops); do loopdio_set $l 1 && t "loop dio: system image ($l) direct"; done
    return 0
}
loopdio_restore() {
    [ -f $W/loopdio.base ] || return 0
    l=$(cat $W/loopdio.base); rm -f $W/loopdio.base
    [ -x "$VD/bin/vdloopdio" ] && loopdio_set $l 0 && t "loop dio: /mnt/base-us ($l) back to buffered"
    return 0
}
