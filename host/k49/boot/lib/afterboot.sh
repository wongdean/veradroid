# SPDX-License-Identifier: GPL-3.0-or-later
# Re-create installd profile / data dirs immediately before pm install.
# A clean 32-bit image (or a mid-boot race) can drop them; installd then
# fails with create_app_data -1 / "Failed to prepare .../profiles/cur/0/<pkg>"
# (WeRead on KT5 2022, user diag).
ensure_installd_dirs() {
    mkdir -p $SYS/data/misc/profiles/cur/0 $SYS/data/misc/profiles/ref              $SYS/data/data $SYS/data/app $SYS/data/app-lib $SYS/data/dalvik-cache 2>/dev/null
    chown 1000:1000 $SYS/data/misc/profiles $SYS/data/misc/profiles/cur         $SYS/data/misc/profiles/cur/0 $SYS/data/misc/profiles/ref 2>/dev/null
    chmod 0771 $SYS/data/misc/profiles $SYS/data/misc/profiles/cur         $SYS/data/misc/profiles/cur/0 $SYS/data/misc/profiles/ref         $SYS/data/data $SYS/data/app 2>/dev/null
}

# 开机后处理：等 sys.boot_completed=1，把 $VD/apps/*.apk 装进系统（装好即删），装完打开桌面。
# 用户把 APK 通过 USB 放进 Kindle 的 veradroid/apps/ 即可。
# 剪贴板：TrustManager 的“设备已锁定”默认是 1，只有锁屏报告状态变化时才重算；我们没有 SystemUI 锁屏，
# ClipboardService 于是对所有应用返回空剪贴板。替锁屏报告一次（ITrustManager 第 5 个方法 reportKeyguardShowingChanged），
# 它按“没有密码、没显示锁屏”重算成未锁定。开机后、system_server 软重启后、屏保解冻后各调一次（重复调用无副作用）。
trust_unlock() {
    if type adb_sh_t >/dev/null 2>&1; then adb_sh_t 15 'service call trust 5'; else adb_sh 'service call trust 5'; fi >/dev/null 2>&1
}
# 桌面（VeraHome）和输入法（VeraIME）是镜像里的系统应用，开机 dexopt 只给它们 verify-profile（解释执行 + JIT）：
# 方块主页第一次画 1.5–2.2 s（Voyage 模拟器）。编成 speed 以后同一台 0.9–1.05 s，之后两次重搭 1.3–1.8 s -> 0.8–0.9 s、0.6–0.7 -> 0.35 s。
# 编一次约 10 秒（Voyage 模拟器 dex2oat，odex 3 MB），换了镜像（升级）以后开机 dexopt 会把它打回 verify-profile，所以每次开机看一眼
# dalvik-cache 里 odex 的过滤器（直接读 OAT 头，不起 JVM），不是 speed 就在开机 90 秒后低优先级编一次。冻结 / 屏保时不编。
home_aot() {
    for ap in VeraHome:com.veradroid.home VeraIME:com.veradroid.ime; do
        pkg=${ap#*:}
        uapk=
        if [ -f "$SYS/data/system/packages.xml" ]; then
            uc=$(sed -n "s#.*<package name=\"$pkg\" codePath=\"/data/app/\([^\"/]*\)\".*#\1#p" "$SYS/data/system/packages.xml" 2>/dev/null | head -n 1)
            [ -n "$uc" ] && [ -f "$SYS/data/app/$uc/base.apk" ] && uapk="$SYS/data/app/$uc/base.apk"
        fi
        if [ -z "$uapk" ]; then
            for d in "$SYS"/data/app/"$pkg"-*; do
                [ -f "$d/base.apk" ] || continue
                if [ -z "$uapk" ] || [ "$d/base.apk" -nt "$uapk" ]; then
                    uapk="$d/base.apk"
                fi
            done
        fi
        f=none
        if [ -n "$uapk" ]; then
            # 用户态更新包（/data/app/<pkg>-N/base.apk）：编译产物在同目录 oat/arm/base.odex，不在 dalvik-cache
            o=${uapk%/*}/oat/arm/base.odex
            if [ -s "$o" ] && [ ! "$uapk" -nt "$o" ]; then
                f=$(dd if="$o" bs=4096 count=4 2>/dev/null | tr '\0' '\n' 2>/dev/null | sed -n '/^compiler-filter$/{n;p;q;}')
            elif [ -f "$o" ]; then
                f=stale
            fi
        else
            o=$SYS/data/dalvik-cache/arm/system@priv-app@${ap%%:*}@${ap%%:*}.apk@classes.dex
            [ -f "$o" ] || o=$SYS/data/dalvik-cache/arm/system@app@${ap%%:*}@${ap%%:*}.apk@classes.dex
            # PW6 / k49 镜像：系统应用开机时根本不做 dexopt（dalvik-cache 里没有它们的 odex，内存里解压 dex 解释执行，0.98 真机实测），
            # 这时也编一次（f=none）；编完 odex 就在上面第一个路径
            [ -f "$o" ] && f=$(dd if="$o" bs=4096 count=4 2>/dev/null | tr '\0' '\n' 2>/dev/null | sed -n '/^compiler-filter$/{n;p;q;}')
        fi
        case "$f" in speed|everything) continue ;; esac
        # 一次只跑一个 dex2oat：应用的预编译（compile.sh）正在编、或者别的 dex2oat 在跑时等它们做完（PW4 模拟器：和微信读书的编译
        # 撞在一起、换页时，编桌面用了 1205 秒，单独编 9 秒；0.98 门禁 PW6 第一次开机两边也叠在一起）。只是排着队等前台应用的
        # 工作进程不算忙（以前等 compile.pid，会被它挡满 30 分钟）。最多等 30 分钟，冻结 / 屏保时不编。编的时候写 $W/aot.pid，
        # 预编译的工作进程看到就先不开始下一个。
        hw=0
        while pidof dex2oat >/dev/null 2>&1 || [ "$(sed -n 's/^state=//p' $X/ctl/compile.status 2>/dev/null)" = running ] || [ -f $W/frozen ] || [ -f $W/saver_frozen ] || [ -f $W/idlefz ]; do
            hw=$((hw + 1)); [ $hw -gt 180 ] && { t "aot: ${ap#*:} skipped (compiler busy for 30 min)"; return 0; }
            sleep 10
        done
        read -r ah _ < /proc/self/stat; echo "$ah" > $W/aot.pid
        a0=$(cut -d' ' -f1 /proc/uptime)
        adb_sh "cmd package compile -m speed -f ${ap#*:}" > $W/aot.out 2>&1 &
        ac=$!
        # 和应用的预编译一样：dex2oat 调成 nice 19 + IO 空闲、内存危险时停掉（compile.sh）
        type compile_babysit >/dev/null 2>&1 && compile_babysit $ac   # 不带包名：桌面本来就在前台、一直在跑
        wait $ac; rm -f $W/aot.pid
        r=$(tr -d '\r' < $W/aot.out | tail -1)
        t "aot: ${ap#*:} ${f:-?} -> speed: $r ($(awk -v a=$a0 -v b=$(cut -d' ' -f1 /proc/uptime) 'BEGIN{printf "%.0f", b-a}') s)"
    done
}
adb_sh() {
    # Refresh into a live container; never run host sh if vd_in fails (empty prefix).
    pref=$(vd_in) || return 1
    [ -n "$pref" ] || return 1
    $pref /system/bin/sh -c "export PATH=/system/bin:/system/xbin ANDROID_DATA=/data ANDROID_ROOT=/system; $*"
}
# 带时限的 adb_sh：adb_sh_t <秒> 命令。命令监听（cmd.sh）和看门狗都是一个循环一件一件做，里面同步问 Android 的地方
# （settings put、service call、dumpsys、ndc、screencap）要等 system_server / netd / surfaceflinger 回答。它们卡住时
# （软重启前的死锁、装大应用时 PackageManager 拿着锁、冻结中途），以前整个循环跟着永远等下去：一台测试机上把 system_server 停住，
# 桌面发一次“应用设置”（12/24 小时制变了 → settings put）以后，面板 / 手势的“返回 Kindle”45 秒都没反应，system_server
# 恢复后才执行。到时限就放手（Android 里那个 shell 等对方恢复后自己结束），循环接着处理下一条命令。
adb_sh_t() {
    tt=$1; shift
    pref=$(vd_in) || return 1
    [ -n "$pref" ] || return 1
    vd_timeout "$tt" $pref /system/bin/sh -c "export PATH=/system/bin:/system/xbin ANDROID_DATA=/data ANDROID_ROOT=/system; $*"
}

# 包是否已安装：读 PackageManager 自己维护的 packages.list（宿主上直接读文件，不用为一次查询起一个 JVM）
pkg_installed() { grep -q "^$1 " $SYS/data/system/packages.list 2>/dev/null; }

# ---- apps 文件夹里装不上的 APK（用户诊断：一个下载不完整的 APK 每次开机都重试，用户一直不知道为什么）----
apk_size() { wc -c < "$1" 2>/dev/null | tr -d ' '; }
# 安装前的检查：返回 0 并打印原因 = 这个文件肯定装不上
apk_precheck() {
    sz=$(apk_size "$1")
    [ "${sz:-0}" -ge 1024 ] 2>/dev/null || { echo "文件是空的或太小（${sz:-0} 字节），多半是下载或拷贝没有完成。请重新下载后再放进来。"; return 0; }
    case "$(dd if="$1" bs=4 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')" in
        504b0304) apk_abi_check "$1"; return $? ;;
    esac
    echo "这不是 APK 安装包（文件开头不是 ZIP 格式，可能是网页、压缩包或别的文件改了名字）。请从应用官网重新下载 .apk 文件。"
    return 0
}
# 32 位库是否完整（apk_precheck 调；有问题时输出原因并返回 0）。Kindle 只能跑 32 位 ARM：PackageManager 按 armeabi-v7a、
# armeabi 的顺序挑第一个有库的目录。有的官方包只带 64 位库（知乎 11.15：装不上），更糟的是 32 位目录只带了一部分
# （掌阅 8.7.5.2：armeabi 27 个、arm64-v8a 46 个）——装得上，打开后缺 libmsaoaidsec.so 等、开屏页 ANR，用户只看到卡死。
# 64 位有、32 位没有的库 >= 3 个且 32 位不到 64 位的八成，就当作没有完整的 32 位版本，不装。少一两个的（有的应用只给
# 64 位带个可选插件）照装。APK_ABI_CHECK=off 关掉这项检查。
apk_abi_check() { # $1 = apk
    [ "${APK_ABI_CHECK:-on}" = off ] && return 1
    command -v unzip >/dev/null 2>&1 || return 1
    aac_l=$(unzip -l "$1" 2>/dev/null | awk '$1 ~ /^[0-9]+$/ && NF >= 4 && $NF ~ /^lib\/[^\/]+\/[^\/]+\.so$/ { print $NF }')
    [ -n "$aac_l" ] || return 1                        # 没有原生库：和 ABI 无关
    aac_64=$(printf '%s\n' "$aac_l" | sed -n 's#^lib/arm64-v8a/##p' | sort -u)
    aac_32=$(printf '%s\n' "$aac_l" | sed -n 's#^lib/armeabi-v7a/##p' | sort -u)
    [ -n "$aac_32" ] || aac_32=$(printf '%s\n' "$aac_l" | sed -n 's#^lib/armeabi/##p' | sort -u)
    [ -n "$aac_64" ] || return 1                       # 没有 64 位库：32 位是不是全的没法比（x86-only 交给 PackageManager 报）
    n64=$(printf '%s\n' "$aac_64" | grep -c .)
    n32=$(printf '%s\n' "$aac_32" | grep -c .)
    miss=$(printf '%s\n' "$aac_64" | while read -r so; do printf '%s\n' "$aac_32" | grep -qxF "$so" || echo "$so"; done)
    nm=$(printf '%s\n' "$miss" | grep -c .)
    if [ "$n32" -eq 0 ] || { [ "$nm" -ge 3 ] && [ $((n32 * 10)) -lt $((n64 * 8)) ]; }; then
        echo "这个安装包没有完整的 32 位版本，Kindle 上无法运行（32 位库 $n32 个，64 位库 $n64 个，缺 $(printf '%s\n' "$miss" | head -n 3 | tr '\n' ' ')等）。请找这个应用的 32 位（armeabi-v7a）版本。"
        return 0
    fi
    return 1
}
# PackageManager 的失败代码 -> 给用户看的原因
apk_fail_reason() { # $1 = pm 输出  $2 = apk（可选，用来进一步判断“格式不对”是哪一种）
    case "$1" in
    *INSTALL_FAILED_OLDER_SDK*) echo "这个版本要求更新的 Android，VeraDroid 是 Android 7.1。请换一个支持 Android 7 的旧版本。" ;;
    *INSTALL_FAILED_NO_MATCHING_ABIS*|*INSTALL_FAILED_CPU_ABI_INCOMPATIBLE*) echo "这个安装包只有 64 位或 x86 版本，Kindle 只能运行 32 位 ARM（armeabi-v7a）的应用。" ;;
    *INSTALL_FAILED_INSUFFICIENT_STORAGE*) echo "Android 的存储空间不够。删掉一些应用或书后，把文件名末尾的 .failed 去掉，重启 VeraDroid 会再装一次。" ;;
    *INSTALL_FAILED_UPDATE_INCOMPATIBLE*|*INSTALL_FAILED_INCONSISTENT_CERTIFICATES*|*INSTALL_FAILED_SHARED_USER_INCOMPATIBLE*)
        echo "已经装着同一个应用，但签名不一样（来源不同）。先在桌面上卸载旧的再装。" ;;
    *INSTALL_FAILED_DUPLICATE_PERMISSION*|*INSTALL_FAILED_CONFLICTING_PROVIDER*) echo "和已经装着的另一个应用冲突（同名的权限或内容提供者）。" ;;
    *INSTALL_FAILED_MISSING_SPLIT*|*INSTALL_FAILED_INVALID_APK*) echo "这是拆分安装包（APKS / XAPK）里的一部分，单独装不上。请下载完整的单个 APK。" ;;
    *INSTALL_FAILED_MISSING_SHARED_LIBRARY*) echo "这个应用需要 Google 服务或系统里没有的组件，VeraDroid 里不能运行。" ;;
    *INSTALL_PARSE_FAILED_NO_CERTIFICATES*|*INSTALL_PARSE_FAILED_CERTIFICATE_ENCODING*|*INSTALL_PARSE_FAILED_INCONSISTENT_CERTIFICATES*)
        echo "安装包没有签名或签名损坏，多半是文件不完整。请重新下载。" ;;
    *INSTALL_PARSE_FAILED_*|*INSTALL_FAILED_INVALID_URI*)
        # 没下载完的 ZIP（结尾的中央目录没了，PackageManager 报 "zipro: Invalid file"）和拆分包（ZIP 里只有几个 .apk）分开说
        if [ -n "$2" ] && [ -f "$2" ]; then
            if ! tail -c 65558 "$2" 2>/dev/null | od -An -tx1 -v | tr -d ' \n' 2>/dev/null | grep -q 504b0506; then
                echo "安装包不完整（文件结尾缺了一截，多半是下载或拷贝中断了）。请重新下载后再放进来。"; return 0
            fi
            if command -v unzip >/dev/null 2>&1; then
                l=$(unzip -l "$2" 2>/dev/null | awk '$1 ~ /^[0-9]+$/ && NF >= 4 { print $NF }')
                if ! printf '%s\n' "$l" | grep -qx 'AndroidManifest.xml' && printf '%s\n' "$l" | grep -q '\.apk$'; then
                    echo "这是拆分安装包（APKS / XAPK，里面装着几个 APK），VeraDroid 只能装单个 APK。请下载完整的 APK 版本。"; return 0
                fi
            fi
        fi
        echo "安装包已损坏或格式不对，Android 7.1 读不了它的清单文件。请重新下载，或换一个旧一点的版本。" ;;
    *) echo "安装失败：$(printf '%s' "$1" | sed -n 's/.*Failure \[\([A-Z_]*\).*/\1/p' | head -1)。" ;;
    esac
}
# 重试计数（只在“没有拿到结论”时累加）：放在系统目录里，不在用户看得见的 apps 文件夹里
apk_tries_key() { printf '%s:%s' "$(basename "$1")" "$(apk_size "$1")" | tr -c 'A-Za-z0-9._:\n-' '_'; }
apk_tries_inc() {
    k=$(apk_tries_key "$1"); n=$(awk -v k="$k" '$1 == k { print $2 }' $SYS/apk-tries 2>/dev/null | tail -1)
    n=$(( ${n:-0} + 1 ))
    { grep -v "^$k " $SYS/apk-tries 2>/dev/null; echo "$k $n"; } > $SYS/apk-tries.tmp && mv -f $SYS/apk-tries.tmp $SYS/apk-tries
    echo $n
}
apk_tries_clear() { k=$(apk_tries_key "$1"); [ -f $SYS/apk-tries ] && { grep -v "^$k " $SYS/apk-tries > $SYS/apk-tries.tmp; mv -f $SYS/apk-tries.tmp $SYS/apk-tries; }; }
# 装不上：改名成 <文件名>.failed（不再每次开机重试），旁边写一个说明，Android 里弹通知（VeraHome 的 HostService 读 ctl/notice.*）
apk_failed() { # $1 = apk  $2 = 原因（中文）  $3 = pm 原始输出（可空）
    nm=$(basename "$1")
    apk_tries_clear "$1"
    mv -f "$1" "$1.failed" 2>/dev/null
    {
        echo "$nm 没有装上。"
        echo
        echo "原因：$2"
        echo
        echo "这个文件已经改名为 $nm.failed，VeraDroid 不会再自动安装它。"
        echo "换一个能用的安装包放进这个文件夹即可；想再试一次，就把文件名末尾的 .failed 去掉。"
        [ -n "$3" ] && { echo; echo "系统返回：$(printf '%s' "$3" | tr '\r\n' '  ' | cut -c1-300)"; }
    } > "$1.failed.txt" 2>/dev/null
    t "after_boot: install FAILED, renamed to $nm.failed: $2"
    notice "应用没有装上：$nm" "$2"
}
# 在 Android 里给用户看一条通知（VeraHome 的 HostService：通知栏一条 + 屏幕上一个提示框）。第一行标题，其余是正文。
notice() {
    [ -d $X/ctl ] || return 0
    n=$(date +%s)$$
    printf '%s\n%s\n' "$1" "$2" > $X/ctl/notice.$n.tmp && chmod 666 $X/ctl/notice.$n.tmp && mv -f $X/ctl/notice.$n.tmp $X/ctl/notice.$n
}

# 开机完成后：Kindle 书库改回可写（开机期间是只读绑进去的，见 container.sh）。改不了就留着只读（传书到 Kindle 书库会失败，书是安全的）
klib_rw() {
    kr_p=$(cat $W/pid 2>/dev/null); [ -n "$kr_p" ] || return 1
    if [ "$(cat $W/mode 2>/dev/null)" = chroot ]; then kr_t=/proc/mounts kr_m=$R$KLIB; else kr_t=/proc/$kr_p/mounts kr_m=$KLIB; fi
    grep -q " $kr_m " $kr_t 2>/dev/null || { t "klib: Kindle library not bound into Android"; return 1; }
    grep " $kr_m " $kr_t 2>/dev/null | tail -1 | grep -q ' rw[,]' && return 0
    # 不能 remount：应用进程（zygote 给每个应用一个挂载命名空间）里是开机时那份只读挂载的拷贝，改标志传不过去（pw5-5171 chroot 实测
    # 传书报 Read-only file system）；新叠一层可写的 bind 是新的挂载事件，会传到应用的命名空间里。
    # chroot 模式的挂载就在宿主上：宿主直接叠绑 documents。命名空间模式：容器里用 toybox 把 $KLIB_MP（可写）叠上去
    # 加密的用户分区（fscrypt v1：KT6 / Scribe 5.17+，/etc/sysconfig/board_variables 里 DL_V1_POLICY=true）：
    # 密钥只在 root / framework 用户的 keyring 里，Android 自己的进程（uid 1023 的 sdcard FUSE 守护进程、应用）打开书得到
    # "Required key not available" / Permission denied（Kindle 刚打开过的书 inode 里缓存了密钥才碰巧能读）。
    # 这时可写层改用 Kindle 的解密视图 /mnt/us/documents（fuse.fsp）。v2（PW6 5.15）的密钥谁都能用，照旧直接绑用户分区。
    pref=$(vd_in); kr_src=raw
    if grep -qs '^DL_V1_POLICY=true' /etc/sysconfig/board_variables && [ -n "$(klib_fsp_src)" ]; then kr_src=fsp; fi
    if [ "$(cat $W/mode 2>/dev/null)" = chroot ]; then
        if [ $kr_src = fsp ]; then mount --bind /mnt/us/documents $R$KLIB 2>>$LOG; else mount --bind /mnt/base-us/documents $R$KLIB 2>>$LOG; fi
    elif [ -n "$pref" ]; then
        # rbind：连 klib_protect 在可写层下面做的只读子挂载（Downloads / dictionaries）一起叠上去；toybox 不认 rbind 时退回 bind
        if [ $kr_src = fsp ] && $pref /system/bin/sh -c "export PATH=/system/bin; grep -q ' $KLIB_FSP ' /proc/mounts"; then kr_from=$KLIB_FSP; else kr_src=raw; kr_from=$KLIB_MP; fi
        $pref /system/bin/mount -o rbind $kr_from $KLIB 2>>$LOG || $pref /system/bin/mount -o bind $kr_from $KLIB 2>>$LOG
        # toybox 的 rbind 实际只做了普通 bind：klib_protect 做的只读子挂载再逐个 bind 到可写层上
        for kr_d in Downloads dictionaries; do
            $pref /system/bin/sh -c "export PATH=/system/bin; grep -q ' $kr_from/$kr_d [^ ]* ro[, ]' /proc/mounts && ! grep -q ' $KLIB/$kr_d ' /proc/mounts" \
                && $pref /system/bin/mount -o bind $kr_from/$kr_d $KLIB/$kr_d 2>>$LOG
        done
    fi
    t "klib: writable layer from the $( [ $kr_src = fsp ] && echo 'decrypting /mnt/us view (encrypted user store)' || echo 'user store directly')"
    if grep " $kr_m " $kr_t 2>/dev/null | tail -1 | grep -q ' rw[,]'; then
        kr_ro=$(awk -v m="$kr_m/" 'index($2, m) == 1 && $4 ~ /^ro/ { sub(".*/", "", $2); printf " %s", $2 }' $kr_t 2>/dev/null)
        t "klib: Kindle library writable${kr_ro:+ (read-only in Android:$kr_ro)}"; return 0
    fi
    t "!!! klib: Kindle library is still read-only in Android"; return 1
}
# 开机完成后的数据自检（2026-11-13 事故后加）：
#  1. Kindle 书库：开机前的清单（container_start 的 docs_snapshot）和安装器留下的安装前清单（veradroid/state/docs-manifest）里的文件
#     必须都还在；少了就大声记下来（veradroid.log、内核日志、veradroid/DOCUMENTS-LOSS.log）并从安装前备份补回。
#  2. PackageManager 删过用户 0 的数据（uiderrors.txt 里新出现 "Destroying user"）：同样大声记下来。
boot_data_check() {
    docs_verify $W/docs.before "after boot, list taken before the container started"
    bm=/mnt/base-us/veradroid/state/docs-manifest
    [ -f $bm ] || [ ! -f /mnt/base-us/veradroid-docs-manifest ] || bm=/mnt/base-us/veradroid-docs-manifest   # root-legacy: 老版本安装器写在根目录
    if [ -f $bm ]; then
        docs_verify $bm "after the first boot of a new install, list taken by the installer" && t "documents: all $(wc -l < $bm | tr -d ' ') files of the pre-install list are present"
        mv -f $bm $bm.checked 2>/dev/null
    fi
    ue=$SYS/data/system/uiderrors.txt; n0=$(cat $W/uiderr.lines 2>/dev/null); n0=${n0:-0}
    if [ -f $ue ] && tail -n +$((n0 + 1)) $ue 2>/dev/null | grep -q 'Destroying user'; then
        m="!!! ANDROID USER DATA DESTROYED by PackageManager during this boot: $(tail -n +$((n0 + 1)) $ue | grep -m1 'Destroying user' | cut -c1-200)"
        t "$m"; echo "veradroid: $m" > /dev/kmsg 2>/dev/null; echo "[$(date '+%F %T')] $m" >> $VD/DOCUMENTS-LOSS.log 2>/dev/null
    fi
    return 0
}
# Shizuku（moe.shizuku.privileged.api，用户申请 #2）：它的“启动（针对已 root 设备）”走应用自己的 su，Android 里的 su 只认
# root / shell，应用调不动（“未授予 root 权限”）；“通过电脑 adb 启动”在 Kindle 上也没有电脑那一头。宿主本来就是 root：
# 装了 Shizuku 就在开机完成后（和传书 / 商店装好它之后）替用户跑一次它自带的启动器 libshizuku.so，等于 root 模式启动，
# 之后哪个应用能用 Shizuku 仍由用户在 Shizuku 里逐个授权。SHIZUKU_AUTOSTART=off 关掉。
shizuku_start() {
    [ "${SHIZUKU_AUTOSTART:-on}" = off ] && return 0
    pkg_installed moe.shizuku.privileged.api || return 0
    local cp sd abi sl
    cp=
    if [ -f "$SYS/data/system/packages.xml" ] && [ ! -L "$SYS/data/system/packages.xml" ]; then
        cp=$(grep '<package [^>]*name="moe\.shizuku\.privileged\.api"' "$SYS/data/system/packages.xml" 2>/dev/null | sed -n 's/.*codePath="\([^"]*\)".*/\1/p' | head -n 1)
    fi
    if [ -z "$cp" ]; then
        cp=$(adb_sh 'dumpsys package moe.shizuku.privileged.api' 2>/dev/null | sed -n 's/^[[:space:]]*codePath=\([^[:space:]]*\).*/\1/p' | head -n 1 | tr -d '\r')
    fi
    case "$cp" in /data/app/moe.shizuku.privileged.api-*) ;; *) t "shizuku: invalid package codePath"; return 0 ;; esac
    case "$cp" in *[!A-Za-z0-9._/-]*|*..*) t "shizuku: unsafe codePath"; return 0 ;; esac
    case "${cp#/data/app/}" in */*) t "shizuku: unsafe codePath"; return 0 ;; esac
    [ -d "$SYS/data/app" ] && [ ! -L "$SYS/data/app" ] || { t "shizuku: /data/app invalid"; return 0; }
    sd=$SYS$cp
    [ -d "$sd" ] && [ ! -L "$sd" ] || { t "shizuku: app dir invalid"; return 0; }
    [ -d "$sd/lib" ] && [ ! -L "$sd/lib" ] || { t "shizuku: lib dir invalid"; return 0; }
    sl=
    for abi in arm armeabi-v7a armeabi; do
        if [ -d "$sd/lib/$abi" ] && [ ! -L "$sd/lib/$abi" ] && [ -f "$sd/lib/$abi/libshizuku.so" ] && [ ! -L "$sd/lib/$abi/libshizuku.so" ]; then
            sl=$cp/lib/$abi/libshizuku.so
            break
        fi
    done
    case "$sl" in /data/app/moe.shizuku.privileged.api-*/lib/*/libshizuku.so) ;; *) t "shizuku: starter not found"; return 0 ;; esac
    case "$sl" in *[!A-Za-z0-9._/-]*|*..*) return 0 ;; esac
    adb_sh 'pidof shizuku_server' >/dev/null 2>&1 && return 0
    if adb_sh "$sl" >/dev/null 2>&1; then t "shizuku: server started (root)"; else t "shizuku: start failed"; fi
}

# /data/media/0 是 0777，任何应用都能在里面建软链；宿主 root 做 mkdir/chmod/chown 时严禁跟随符号链接。
ab_safe_dir777() { # parent name...
    local p=$1 n d
    shift
    [ ! -L "$p" ] && [ -d "$p" ] || return 1
    for n in "$@"; do
        d=$p/$n
        [ -L "$d" ] && continue
        [ -d "$d" ] || mkdir "$d" 2>/dev/null || continue
        [ ! -L "$d" ] && [ -d "$d" ] && chmod 777 "$d" 2>/dev/null
    done
}
ab_safe_chown_tree() { # uid dir
    local u=$1 d=$2
    [ ! -L "$d" ] && [ -d "$d" ] || return 0
    if find -P "$d" -maxdepth 0 >/dev/null 2>&1; then
        find -P "$d" ! -type l -exec chown "$u" {} + 2>/dev/null
    else
        find "$d" ! -type l -exec chown "$u" {} + 2>/dev/null
    fi
}
ab_safe_chmod_files() { # mode dir
    local m=$1 d=$2
    [ ! -L "$d" ] && [ -d "$d" ] || return 0
    if find -P "$d" -maxdepth 0 >/dev/null 2>&1; then
        find -P "$d" -type f ! -type l -exec chmod "$m" {} + 2>/dev/null
    else
        find "$d" -type f ! -type l -exec chmod "$m" {} + 2>/dev/null
    fi
}

# stop.sh 正在跑（它把自己的 pid 写在 /tmp/veradroid-stop.pid）：after_boot 不再往后台分新的子 shell
ab_stopping() { ab_sp=$(cat /tmp/veradroid-stop.pid 2>/dev/null); [ -n "$ab_sp" ] && kill -0 "$ab_sp" 2>/dev/null; }
after_boot() {
    # Re-assert binder before waiting — covers init races that hide the node.
    binder_repair 2>/dev/null || true
    local i=0 w=2 n t0 el P0
    t0=$(cut -d. -f1 /proc/uptime); P0=$(cat $W/pid 2>/dev/null)
    # First boot after an upgrade re-dexopts every app (the installer clears dalvik-cache): with a big app such as
    # WeRead that took 11 min on a 5.17 emulator. Giving up after 5 min skipped the whole after_boot for that session
    # (no $W/booted -> no background compile, no IME / .vdhome / time format fixes). Keep waiting up to 30 min:
    # every 2 s for the first 5 min, then every 10 s. The loop still ends at once when the container goes away.
    while :; do
        # Re-read live pid each iteration (container may have been restarted; shell $P goes stale).
        P=$(cat $W/pid 2>/dev/null)
        [ -n "$P" ] && kill -0 "$P" 2>/dev/null || return 0
        # Android was restarted while we waited: the new start has its own after_boot.
        [ -z "$P0" ] || [ "$P" = "$P0" ] || return 0
        # Do not run settings before boot_completed: every adb_sh is an nsenter+Android shell.
        [ -f "$X/ctl/booted" ] && break
        [ "$(adb_sh 'getprop sys.boot_completed' 2>/dev/null | tr -d '\r\n')" = 1 ] && break
        el=$(( $(cut -d. -f1 /proc/uptime) - t0 ))
        [ $el -ge 1800 ] && { t "after_boot: boot not completed after ${el}s"; return 0; }
        [ $el -ge 300 ] && w=10
        # Progress every ~30 s (every ~60 s after 5 min) so long first boots are diagnosable in veradroid.log
        i=$((i + 1)); n=15; [ $w = 10 ] && n=6
        [ $((i % n)) -eq 0 ] && t "after_boot: still waiting for boot_completed (${el}s)"
        sleep $w
    done
    t "after_boot: boot completed"
    rm -f $SYS/sysfont.try       # 带着系统字体开机完成了（container.sh 的 sysfont_prepare）
    type lock_reset_check >/dev/null 2>&1 && lock_reset_check   # USB 上的锁屏密码重置文件（lock.sh）
    boot_data_check
    klib_rw
    type media_rw >/dev/null 2>&1 && media_rw       # 书 / 媒体目录（VeraDroid-Media）的可写层（media.sh）
    type media_verify >/dev/null 2>&1 && media_verify   # 各目录的文件个数没少
    cut -d. -f1 /proc/uptime > $W/booted     # compile.sh：开机完成一分钟后才开始后台预编译（看门狗）
    # 审计 r108 #12：这个版本开过机了。reclaim.sh 只在这之后一天才清更新留下的回退副本（rootfs.bak / host.bak）；
    # 只在 boot-ok 不比 version 新时重写，所以它的时间就是“更新以后第一次成功开机”
    if [ ! -f $VD/state/boot-ok ] || [ ! $VD/state/boot-ok -nt $SYS/version ]; then mkdir -p $VD/state 2>/dev/null; : > $VD/state/boot-ok 2>/dev/null; fi
    # 有些机型/模拟器上 epd 收不到 Android 首帧，splash_end 的 FULL 也可能落在 e-ink 尚未就绪时；
    # 开机完成后再强制一次整页 GC16，避免停在原生 Kindle/黑屏。
    # 只在需要时补：splash_end 的整屏闪刷已经成功发出（显示桥日志里有一行 full=1 … -> 0）就不再闪第二次。以前每次开机都闪两次，
    # 第二次（after_boot 每 2 秒才看一次开机完成）落在桌面刚画出来的时候：PW6 真机上两次整屏闪刷相隔约 1.2 秒，桌面要再等它刷完才稳定
    # （perf/boot-flash，tools/bench 的 boot.home_settled）。
    if grep -q 'full=1 .*-> 0 (' $W/epd.log 2>/dev/null; then
        t "after_boot: the splash full refresh reached the panel, no second one"
    else
        epd_send FULL
        sleep 1
    fi
    # 下面这些都是写进 Android 数据库后就一直有效的设置（settings / pm disable）。每条命令都要起一个新的 JVM，
    # PW6 真机上一共约 10 秒 CPU，正好压在桌面刚出来的时候。每个版本只做一次；恢复出厂会清掉 data，标记跟着没了，自然重做。
    ABV=$(cat $SYS/version 2>/dev/null); ABM=$SYS/data/.vd-afterboot
    AB_ONCE=
    [ -n "$ABV" ] && [ "$(cat $ABM 2>/dev/null)" = "$ABV" ] || AB_ONCE=1
    if [ -n "$AB_ONCE" ]; then
        # 将版本首次开机的 settings/pm 一次性写入合并为单次 adb_sh，减少容器进入与 JVM 启停开销（含防弹窗、向导标志、未知来源安装、后台服务与扫描关闭）。
        _ab_once_cmd='settings put global hide_error_dialogs 1; settings put global show_first_crash_dialog 0; settings put global show_restart_in_crash_dialog 0; settings put global device_provisioned 1; settings put secure user_setup_complete 1; settings put secure install_non_market_apps 1; pm disable-user --user 0 android.ext.services; settings put secure backup_enabled 0; settings put global wifi_scan_always_enabled 0'
        _ab_low=0
        if lowmem; then
            _ab_low=1
            _ab_once_cmd="${_ab_once_cmd}; for p in com.android.printspooler com.android.managedprovisioning com.android.companiondevicesupport com.android.bookmarkprovider com.android.providers.calendar com.android.calendar com.android.sharedstoragebackup com.android.camera2 com.android.gallery3d; do pm disable-user --user 0 \$p >/dev/null 2>&1; done; setprop dalvik.vm.heapgrowthlimit 128m; setprop dalvik.vm.heapsize 192m"
        fi
        adb_sh "$_ab_once_cmd" >/dev/null 2>&1 || true
        [ "$_ab_low" = 1 ] && t "low-ram: disabled extra pkgs"
    fi
    # 低内存机型（< 700MB）首次开机归零系统动画，避免 60Hz 过渡动画白烧 CPU；仅首次执行且不覆盖用户手动覆写
    if lowmem_ram && [ ! -f "$SYS/data/.vd-anim-zero" ]; then
        adb_sh 'for k in window_animation_scale transition_animation_scale animator_duration_scale; do v=$(settings get global $k 2>/dev/null | tr -d "\r\n"); case "$v" in ""|null|1|1.0) settings put global $k 0 ;; esac; done' >/dev/null 2>&1 \
            && : > "$SYS/data/.vd-anim-zero" 2>/dev/null \
            && t "low-ram: zero animation scales applied (first boot)" || true
    fi
    slim_after_boot
    weread_xlog_tmpfs
    lmk_tune          # 运行时参数，不持久：每次开机都要做
    type boot_block_apply >/dev/null 2>&1 && ! ab_stopping && ( boot_block_apply ) </dev/null >>$LOG 2>&1 &      # 第三方应用的开机自启（memkeep.sh，BOOT_BLOCK）
    type bg_restrict_apply >/dev/null 2>&1 && ! ab_stopping && ( bg_restrict_apply ) </dev/null >>$LOG 2>&1 &    # 第三方应用原生后台限制（memkeep.sh，BG_RESTRICT）
    type appslim_all >/dev/null 2>&1 && ! ab_stopping && ( appslim_all boot ) </dev/null >>$LOG 2>&1 &          # 应用瘦身：清单里应用的后台组件（appslim.sh）
    trust_unlock      # 剪贴板可读（见 trust_unlock）
    # 默认桌面固定为 VeraHome（装了自带“桌面”入口的应用后，系统会让用户重新选）。cmd 走 binder，不起 JVM，约 0.1 秒。
    adb_sh 'cmd package set-home-activity com.veradroid.home/.HomeActivity' >/dev/null 2>&1
    ! ab_stopping && ( ota_temp_cleanup ) </dev/null >/dev/null 2>&1 3>&- &
    for _md in "$SYS/data/media" "$SYS/data/media/0"; do
        [ ! -L "$_md" ] && [ -d "$_md" ] && chmod 777 "$_md" 2>/dev/null   # init / vold 会把它们改回 770，传书和读书应用都要能进去
    done
    # 商店 / 传书 / 在线更新的下载暂存目录：宿主固定从这里 pm install。
    # 以前它可能不存在或者属主不对，商店点“安装”会报“无法创建下载目录”。
    # /data/media/0 is 0771 root:sdcard_rw on a clean image; VeraHome's uid is
    # not in that group, so it cannot even traverse into .upload. Fix the parent
    # too, or every transfer fails with "Permission denied".
    # 离线更新文件夹（lib/localupdate.sh）：装好就有这个文件夹和一份说明，用户才知道离线包往哪里放
    if [ ! -f $VD/update/README.txt ]; then
        mkdir -p $VD/update 2>/dev/null && cat > $VD/update/README.txt 2>/dev/null <<'RDME'
VeraDroid 离线更新

把离线更新包原样放进这个文件夹（不用解压），任选一种：
  - veradroid-pw6-版本号.tar.gz 或 veradroid-k49-版本号.tar.gz
  - 整个离线包 VeraDroid-Offline.zip 或 VeraDroid-Offline-Experimental.zip

Paperwhite 6 / Colorsoft 用 pw6 的包，其他机型（PW5、KT5、KT6、Scribe 等）用 k49 的包；
放错的、版本不比现在新的会自动跳过（不会降级）。

下次在书库里点“VeraDroid 启动”时自动校验并安装，装完包会删掉。
结果写在这个文件夹的 result.txt 里。
RDME
    fi
    upload_dir_fix || t "after_boot: upload staging dir $SYS/data/media/0/.upload is not usable ($(ls -ldn $SYS/data/media/0/.upload 2>&1))"
    # 桌面的主题 / 状态目录 .vdhome：系统重装后 VeraHome 的 uid 可能变了（Scribe 2 模拟器实测 u0_a4 -> u0_a2），
    # 目录还属于旧 uid 时壁纸 / 自定义图标写不进去。每次开机把它交给当前的 VeraHome。
    hu=$(awk '$1 == "com.veradroid.home" { print $2; exit }' $SYS/data/system/packages.list 2>/dev/null)
    # /sdcard/VeraDroid（壁纸图库、自定义图标）也是 VeraHome 建的 0700 目录，同样要跟着换属主：rc089 矩阵 kt6-5192 上重装后
    # VeraHome 从 10006 变成 10001，这个目录还属于 10006，网页传壁纸报“空间不够：剩余 0 MB”、VeraDroid/icons 里的图标不生效。
    if [ ! -L "$SYS/data/media/0" ] && [ -d "$SYS/data/media/0" ]; then
        case "$hu" in ''|*[!0-9]*) ;; *) for hd in .vdhome VeraDroid; do ab_safe_chown_tree "$hu" "$SYS/data/media/0/$hd"; done ;; esac
    fi
    type kfb_home_chown >/dev/null 2>&1 && kfb_home_chown
    type appdata_owner_fix >/dev/null 2>&1 && appdata_owner_fix
    # WeRead and other readers keep downloads under /sdcard/Android/data and
    # /sdcard/WeRead.  The parents are often 0770 root:root after a clean
    # install, so the app's DownloadService never finishes.
    ab_safe_dir777 "$SYS/data/media/0" Android WeRead Download
    ab_safe_dir777 "$SYS/data/media/0/Android" data obb
    # 内部存储/Screensaver：屏保图片放这里（saver.sh）
    type saver_dir_fix >/dev/null 2>&1 && saver_dir_fix
    # Books pushed by the host are root:root 0600; KOReader runs as an app uid
    # and cannot read them. Make the book directory readable on every boot.
    ab_safe_dir777 "$SYS/data/media/0" Books
    ab_safe_chmod_files 644 "$SYS/data/media/0/Books"
    # installd creates per-app profile dirs here; a clean 32-bit image may not have
    # them, and then every new APK fails with create_app_data -1.
    ensure_installd_dirs
    # 安装时只做 interpret-only（装得快，传书 / 商店装 127 MB 的微信读书不用在安装里等 dex2oat），
    # 装完由 compile.sh 在后台低优先级编成 speed（F6）。APP_COMPILE=off 时保持以前的做法：
    # PW6 (957 MB) 安装时直接 speed；512 MB 机型 interpret-only。不在开机时编译（QEMU 上开机期间的 dex2oat 不可靠）。
    mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
    # 512 MB 机型：安装时只做 verify-at-runtime。interpret-only 对大应用要几百 MB（番茄 243 MB dex：dex2oat 455 MB、交换区用完、
    # 编了 600 s 还没完），装的时候整机卡死；verify-at-runtime 74 s、256 MB（compile.sh compile_low_big）。小应用装完照样由
    # compile.sh 在空闲时编成 speed。
    if [ "${APP_COMPILE:-auto}" != off ]; then
        adb_sh 'setprop pm.dexopt.install verify-at-runtime; setprop pm.dexopt.bg-dexopt verify-at-runtime' >/dev/null 2>&1
    else
        adb_sh 'setprop pm.dexopt.install verify-at-runtime; setprop pm.dexopt.bg-dexopt interpret-only' >/dev/null 2>&1
    fi
    # 系统自带的 WebView（Chromium 52，读 /data/local/tmp/webview-command-line，调试版系统才有这个口子）。
    # 镜像里有空 GLES2（libGLESv2_vdnull，docs/webview-nogpu.md）时：不能 --disable-gpu——那样 WebView 不建同步合成器，
    # 网页正文永远空白；GPU 线程拿空 GLES2 建上下文，网页由 CPU 画。关掉要媒体服务的视频编解码探测（没有 mediaserver，
    # 探测会抛异常让 WebView 崩），关掉会画到 GPU 纹理里的加速 canvas / WebGL（空 GLES2 画不出东西，页面会自己退回软件）。
    # 旧镜像没有这个库：保持原来的 --disable-gpu（至少不崩）。
    mkdir -p $SYS/data/local/tmp
    if [ -f $SYS/rootfs/system/lib/libGLESv2_vdnull.so ]; then
        echo "webview --skip-gpu-data-loading --disable-accelerated-video-decode --disable-webrtc-hw-encoding --disable-webrtc-hw-decoding --disable-accelerated-2d-canvas --disable-webgl --disable-gpu-rasterization" > $SYS/data/local/tmp/webview-command-line
    else
        echo "webview --skip-gpu-data-loading --disable-gpu" > $SYS/data/local/tmp/webview-command-line
    fi
    chmod 644 $SYS/data/local/tmp/webview-command-line
    # 新网页内核：打开了开关但上次没下完（下载中途重启了 Android）：接着下（断点续传）
    [ "${WEBVIEW:-stock}" = alt ] && type webview_ok >/dev/null 2>&1 && ! webview_ok && ! lowmem_ram && webview_dl
    # 新网页内核（WEBVIEW=alt，container.sh webview_prepare）：系统应用开机时不编，没有编好的代码时每个应用都解释执行它的
    # Java 部分（dex 只有约 2 MB）。后台编一次 speed（进 dalvik-cache；换回 52 时 webview_prepare 删掉）。
    if [ "$(cat $W/webview.mode 2>/dev/null)" = alt ] && [ ! -s $SYS/data/dalvik-cache/arm/system@vendor@app@webview-alt@webview.apk@classes.dex ]; then
        ab_stopping || ( sleep 60 </dev/null >/dev/null 2>&1
          ab_stopping && exit 0; [ -s $W/pid ] || exit 0
          { [ ! -f "$SYSTEM_IMG" ] || grep -q " $SYS " /proc/mounts; } || exit 0
          _wv_w=0
          while [ -f $W/frozen ] || [ -f $W/saver_frozen ] || [ -f $W/idlefz ]; do
              ab_stopping && exit 0; [ -s $W/pid ] || exit 0
              _wv_w=$((_wv_w + 1)); [ $_wv_w -gt 60 ] && exit 0
              sleep 10
          done
          adb_sh_t 300 "cmd package compile -m speed $WEBVIEW_ALT_PKG" >/dev/null 2>&1
          t "webview: alt compiled: $(ls -s $SYS/data/dalvik-cache/arm/system@vendor@app@webview-alt@webview.apk@classes.dex 2>/dev/null | awk '{print $1}') KB" ) </dev/null >/dev/null 2>&1 &
    fi
    # 119 的后台服务（:webview_service 进程：变体种子、指标上传、组件更新、崩溃上报；:webview_apk：组件更新）在我们这里都没用
    # （没有 Google 服务器的种子、不上传），每次用网页都被拉起来，约 13–20 MB。换到 119 后关掉一次（pm disable，持久），
    # 换回 52 时 webview_prepare 删掉记号，再换过来重新关。模拟器实测：关掉以后这两个进程不再出现，EinkBro / 网页照常。
    # 改内核包的组件状态会让 WebViewUpdateService 结束正在用这个内核的应用（模拟器上开着的 EinkBro 被关掉了）：开机一完成就做，
    # 那时还没有应用在用网页；每次换到 119 只做这一次。
    if [ "$(cat $W/webview.mode 2>/dev/null)" = alt ] && [ "$(cat $SYS/webview.svcoff 2>/dev/null)" != "$WEBVIEW_ALT_APK_SHA" ]; then
        ( sleep 5; wso=; for c in services.VariationsSeedServer services.AwVariationsSeedFetcher services.MetricsBridgeService services.MetricsUploadService \
                services.ComponentsProviderService services.CrashReceiverService services.AwMinidumpUploadJobService nonembedded.AwComponentUpdateService; do
              wso="$wso pm disable $WEBVIEW_ALT_PKG/org.chromium.android_webview.$c >/dev/null 2>&1;"; done
          adb_sh_t 300 "$wso" && echo "$WEBVIEW_ALT_APK_SHA" > $SYS/webview.svcoff && t "webview: 119 background services disabled" ) </dev/null >/dev/null 2>&1 &
    fi
    local d=$VD/apps f
    # 装好后删不掉的安装包（KT6 / Scribe 5.17+ 的加密存储上，中文文件名的 rm 会失败：用户诊断，
    # 每次进 Android 都把微信读书重装一遍，正在看书时被强制关掉）：按 名字 大小 修改时间 记下，以后跳过
    APK_DONE=$SYS/data/.vd-apk-done
    apk_key() { printf '%s %s %s' "$(basename "$1")" "$(apk_size "$1")" "$(stat -c %Y "$1" 2>/dev/null)"; }
    apk_done_has() { [ -f "$APK_DONE" ] && grep -qxF "$(apk_key "$1")" "$APK_DONE"; }
    for f in "$d"/*.apk; do
        [ -f "$f" ] || continue
        if apk_done_has "$f"; then t "after_boot: $(basename "$f") was installed before (file could not be removed), skip"; continue; fi
        # Never replace the system VeraHome/VeraIME with a data-app copy on every boot:
        # that force-stops Home, changes its code path and can leave the UI frozen.
        case "$(basename "$f")" in
            VeraHome.apk)
                if pkg_installed com.veradroid.home; then
                    t "after_boot: VeraHome already system app, skip"; continue
                fi ;;
            VeraIME.apk)
                if pkg_installed com.veradroid.ime; then
                    t "after_boot: VeraIME already installed, skip"; continue
                fi ;;
        esac
        t "after_boot: install $(basename "$f") ($(apk_size "$f") bytes)"
        # 文件本身就不是安装包（空文件、网页、没下载完）：不用起 pm，直接告诉用户
        if bad=$(apk_precheck "$f"); then
            apk_failed "$f" "$bad" ""
            continue
        fi
        # /data/local/tmp 在容器内可写；pm 需要读得到文件
        ensure_installd_dirs
        mkdir -p $SYS/data/local/tmp 2>/dev/null
        if ! cp "$f" $SYS/data/local/tmp/vdinst.apk; then
            rm -f $SYS/data/local/tmp/vdinst.apk
            t "after_boot: failed to copy $(basename "$f") to /data/local/tmp (storage full?), skipping"
            continue
        fi
        # 安装期间不要冻结 Android（屏保 / 休眠时 sleep.sh 看这个标记）：冻在 dex2oat 中间，解冻后 PackageManager
        # 的线程还卡着，system_server 会被自己的 Watchdog 杀掉（用户诊断：屏保 4.5 小时后解冻，Android 重启）
        read -r mypid _ < /proc/self/stat; echo "$mypid" > $W/installing    # 本进程（after_boot 是后台子 shell，$$ 是早已退出的父进程）
        type compile_hold >/dev/null 2>&1 && compile_hold      # 后台编译拿着 PackageManager 的锁：先让开（compile.sh）
        type vp_kvw >/dev/null 2>&1 && vp_kvw $X/ctl/apkinst.status state=installing "name=$(basename "$f")" "start=$(date +%s)" from=apps
        r=$(adb_sh 'pm install -d -g /data/local/tmp/vdinst.apk' 2>&1)
        case "$r" in *Success*) ;; *) r=$(adb_sh 'pm install -r -d -g /data/local/tmp/vdinst.apk' 2>&1) ;; esac
        type compile_release >/dev/null 2>&1 && compile_release
        rm -f $W/installing
        printf '%s\n' "$r" | tail -n 3 >> $LOG
        ist=error; printf '%s' "$r" | grep -q Success && ist=done
        type vp_kvw >/dev/null 2>&1 && vp_kvw $X/ctl/apkinst.status "state=$ist" "name=$(basename "$f")" "result=$(printf '%s' "$r" | tail -n 1)" from=apps
        if printf '%s' "$r" | grep -q Success; then
            AB_ONCE=1      # 装了东西（可能是输入法）：下面的输入法设置要重做
            apk_tries_clear "$f"
            rm -f "$f" 2>/dev/null; [ -e "$f" ] && mv -f "$f" "$f.installed" 2>/dev/null
            if [ -e "$f" ]; then
                apk_key "$f" >> "$APK_DONE"; echo >> "$APK_DONE"
                t "after_boot: installed; could not remove the apk, recorded so it is not installed again"
            else
                t "after_boot: installed, apk removed"
            fi
        elif printf '%s' "$r" | grep -q 'Failure \['; then
            # PackageManager 明确拒绝了这个文件：每次开机重试也不会变，改名停掉重试，并告诉用户为什么
            apk_failed "$f" "$(apk_fail_reason "$r" "$f")" "$r"
        else
            # 没有拿到 PackageManager 的结论（中途停止 / 回到 Kindle / 系统重启）：留着下次开机再装，最多试 3 次
            n=$(apk_tries_inc "$f")
            if [ "$n" -ge 3 ]; then
                apk_failed "$f" "连续 $n 次开机都没能装完（安装过程中系统停止了）。可以在传书网页里重新上传安装。" "$r"
            else
                t "after_boot: install interrupted ($n/3), apk kept for the next boot"
            fi
        fi
        rm -f $SYS/data/local/tmp/vdinst.apk
    done
    # 输入法：VeraIME 装好后确保在已启用列表中；仅当默认输入法为空或所属包已卸载时才设为默认，保留用户第三方输入法
    if [ -n "$AB_ONCE" ] && pkg_installed com.veradroid.ime; then
        ime='com.veradroid.ime/.VeraImeService'
        cur_en=$(adb_sh 'settings get secure enabled_input_methods' 2>/dev/null | tr -d "\r\n'\"\\\`\$")
        case "$cur_en" in
            ''|null) adb_sh "settings put secure enabled_input_methods '$ime'" >/dev/null 2>&1 ;;
            *"$ime"*) ;;
            *) adb_sh "settings put secure enabled_input_methods '${cur_en}:${ime}'" >/dev/null 2>&1 ;;
        esac
        cur_def=$(adb_sh 'settings get secure default_input_method' 2>/dev/null | tr -d '\r\n')
        def_pkg=${cur_def%%/*}
        if [ -z "$cur_def" ] || [ "$cur_def" = null ] || [ -z "$def_pkg" ] || ! pkg_installed "$def_pkg"; then
            adb_sh "settings put secure default_input_method '$ime'" >/dev/null 2>&1
            t "after_boot: VeraIME enabled (default)"
        else
            t "after_boot: VeraIME enabled (kept default $cur_def)"
        fi
    fi
    # 软键盘随实体键盘一起弹出：虚拟键盘设备存在时 Android 默认 show_ime_with_hard_keyboard=0 不弹软键盘
    if ! grep -q 'name="show_ime_with_hard_keyboard" value="1"' "$SYS/data/system/users/0/settings_secure.xml" 2>/dev/null; then
        adb_sh 'settings put secure show_ime_with_hard_keyboard 1' >/dev/null 2>&1 &&
            t "after_boot: show_ime_with_hard_keyboard=1"
    fi
    [ -n "$AB_ONCE" ] && [ -n "$ABV" ] && echo "$ABV" > $ABM
    # sleep 自己不拿 $LOG：stop.sh 杀掉这个子 shell 以后，孤儿 sleep 还开着系统盘上的日志，系统盘卸不掉
    # （模拟器 PW5 5.16.2.1.1：开机后 90 秒内停止，“after stop: USER STORE / USB NOT CLEAN ... holder=sleep 90”）
    # 等的时候整个子 shell 都不拿 $LOG（它在系统盘上）；醒来时 Android 已经停了（或正在停）就什么都不做。
    # stop.sh 只收拾它开始之前就在的进程：开机刚完成就退出时，after_boot 可能在 stop.sh 开始以后才分出这个子 shell，
    # 以前它带着 >>$LOG 一直活着，系统盘卸不掉（PW5 5.16.2.1.1 模拟器 round49：重进后马上停止，holder=veradroid.sh home）。
    ab_stopping || ( sleep 90 </dev/null >/dev/null 2>&1; ab_stopping && exit 0; [ -s $W/pid ] || exit 0
                     { [ ! -f "$SYSTEM_IMG" ] || grep -q " $SYS " /proc/mounts; } || exit 0
                     exec >>$LOG 2>&1; home_aot ) </dev/null >/dev/null 2>&1 &
    # 可选 DNS：settings.conf 里的 DNS_MODE 在开机后重新应用到 netd（DHCP 会把它改回自动）
    dns_apply
    # 12 / 24 小时制跟 Kindle（tz.sh；值没变就不写）
    type time_format_apply >/dev/null 2>&1 && time_format_apply
    type tz_sync_live >/dev/null 2>&1 && tz_sync_live       # 开机前按偏移猜的时区，后台已经查到准确名字时换掉
    shizuku_start
}

# 小内存机型（< 700 MB：PW5 / KT5 / KT6 / 老机型）：ActivityManager 按“内存 + 屏幕尺寸”给 lmkd 选杀进程的门槛，
# Kindle 的大屏让它选了大屏手机那一档：文件缓存低于 72 MB 就连前台应用也杀。512 MB 的 Kindle 上微信读书（墨水屏版）
# 每 12 秒被杀一次、无限重启（KT5 模拟器实测）。开机后用 vdlmk 把门槛降下来（单位：页 = 4 KB）：
# 前台 8 MB、可见 12 MB、可感知 16 MB、备份 20 MB、缓存 24–32 MB。1 GB 机型的门槛见 memkeep.sh（LMK_MINFREE）。
lmk_tune() {
    lmk_kernel_tune 2>/dev/null || true      # 内核 LMK（只有 < 700 MB 的老内核有）
    if type lmk_send >/dev/null 2>&1; then lmk_send; return 0; fi      # memkeep.sh：按 LMK_MINFREE（1 GB 机型也降，见那里的说明）
    mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
    [ -n "$mt" ] && [ "$mt" -lt 700000 ] || return 0
    [ -x "$VD/bin/vdlmk" ] || { t "lmk: vdlmk missing"; return 0; }
    s=/proc/$P/root/dev/socket/lmkd
    i=0; while [ ! -S "$s" ] && [ $i -lt 30 ]; do sleep 1; i=$((i + 1)); done
    if [ -S "$s" ]; then
        "$VD/bin/vdlmk" "$s" 2048:0 3072:100 4096:200 8192:300 14336:900 16384:906 >>$LOG 2>&1 \
            && t "lmk: lmkd thresholds set" || t "lmk: vdlmk failed"
    else
        t "lmk: lmkd socket missing, kernel minfree only"
    fi
}

# WeRead 6-dir tmpfs zero-eMMC-write: mount tiny tmpfs on files/{xlog:8m,tlog:2m,bugly:2m,beacon:2m,mars:2m}
# and code_cache:2m (only on existing non-symlink dirs, matching WeRead uid/gid) so WeRead's continuous
# telemetry/log/JIT-cache writes stay in RAM and never stall slow Kindle eMMC.
weread_xlog_tmpfs() {
    _wx_host="$SYS/data/data/com.tencent.weread.eink"
    [ -d "$_wx_host" ] && [ ! -L "$_wx_host" ] || return 0
    _wx_ug=$(stat -c '%u:%g' "$_wx_host" 2>/dev/null)
    _wx_u=${_wx_ug%%:*}
    _wx_g=${_wx_ug#*:}
    case "$_wx_u:$_wx_g" in
        [0-9]*:[0-9]*)
            case "$_wx_u$_wx_g" in *[!0-9]*) return 0 ;; esac ;;
        *) return 0 ;;
    esac
    _wx_p=$(cat "$W/pid" 2>/dev/null)
    _wx_ns=0
    if [ -n "$_wx_p" ] && kill -0 "$_wx_p" 2>/dev/null && [ -e "/proc/$_wx_p/ns/mnt" ] &&
       [ "$(readlink /proc/1/ns/mnt 2>/dev/null)" != "$(readlink /proc/$_wx_p/ns/mnt 2>/dev/null)" ]; then
        _wx_ns=1
    fi
    _wx_cnt=0
    for _wx_spec in files/xlog:8m files/tlog:2m files/bugly:2m files/beacon:2m files/mars:2m code_cache:2m; do
        _wx_rel=${_wx_spec%%:*}
        _wx_sz=${_wx_spec#*:}
        case "$_wx_rel" in
            files/*) [ -L "$_wx_host/files" ] && continue ;;
        esac
        _wx_dir="$_wx_host/$_wx_rel"
        [ -d "$_wx_dir" ] && [ ! -L "$_wx_dir" ] || continue
        _wx_mp="/data/data/com.tencent.weread.eink/$_wx_rel"
        if [ "$_wx_ns" = 1 ]; then
            if [ -r "/proc/$_wx_p/mounts" ] && grep -q " $_wx_mp tmpfs " "/proc/$_wx_p/mounts" 2>/dev/null; then
                continue
            fi
            if command -v nsenter >/dev/null 2>&1 &&
               nsenter -t "$_wx_p" -m -r -w -- /system/bin/mount -t tmpfs -o "size=$_wx_sz,mode=0700,uid=$_wx_u,gid=$_wx_g" tmpfs "$_wx_mp" >/dev/null 2>&1; then
                _wx_cnt=$((_wx_cnt + 1))
                continue
            fi
            if adb_sh "mount -t tmpfs -o size=$_wx_sz,mode=0700,uid=$_wx_u,gid=$_wx_g tmpfs $_wx_mp" >/dev/null 2>&1; then
                _wx_cnt=$((_wx_cnt + 1))
                continue
            fi
        fi
        if grep -q " $_wx_dir " /proc/mounts 2>/dev/null; then
            continue
        fi
        if mount -t tmpfs -o "size=$_wx_sz,mode=0700,uid=$_wx_u,gid=$_wx_g" tmpfs "$_wx_dir" >/dev/null 2>&1; then
            _wx_cnt=$((_wx_cnt + 1))
        fi
    done
    [ "$_wx_cnt" -gt 0 ] && t "[weread-tmpfs] mounted $_wx_cnt dir(s) (uid=$_wx_u,gid=$_wx_g, ns=$_wx_ns)"
    return 0
}

ota_temp_cleanup() {
    # 以前存的诊断里有删不掉的子目录（见 watchdog.sh diag_save，反馈 #154）：开机后放开一次
    [ -n "${SYS:-}" ] && [ -d "$SYS/data/media/0/Diagnostics" ] && chmod -R a+rwX "$SYS/data/media/0/Diagnostics" 2>/dev/null
    [ -n "${SYS:-}" ] && [ -d "$SYS/data" ] && {
        # 只删 30 分钟以前的：Android 起来以后跑，正在装的应用不能删
        find "$SYS/data/app" -maxdepth 1 -name "vmdl*.tmp" -mmin +30 -exec rm -rf {} \; 2>/dev/null || true
        find "$SYS/data/local/tmp" -maxdepth 1 \( -name "*.apk" -o -name "*.tar.gz" \) -mmin +30 -exec rm -f {} \; 2>/dev/null || true
    }
    [ -n "${VD:-}" ] && {
        rm -f "$VD/state"/ota-*.tar.gz 2>/dev/null || true
        [ -d "$VD/tmp" ] && rm -rf "$VD/tmp"/* 2>/dev/null || true
    }
    return 0
}
