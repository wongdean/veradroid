# SPDX-License-Identifier: GPL-3.0-or-later
# 休眠 / 屏保：电源键和闲置休眠仍归 Kindle 的 powerd（lab126_gui 没停）。powerd 进入 / 退出屏保时广播
# goingToScreenSaver / outOfScreenSaver：进入时让容器停止写屏（ctl/sleep），画屏保；退出时去掉标记并要求整屏重绘。
# 每次息屏实时从磁盘读取 KFB_SAVER_TRANS（sleep_watch 是开机时 fork 的独立子进程，绝不能依赖启动时的旧环境变量）
saver_trans_on() {
    _st=
    [ -r "$X/settings" ] && _st=$(sed -n 's/^KFB_SAVER_TRANS=\([01]\)$/\1/p' "$X/settings" 2>/dev/null | tail -1)
    [ -n "$_st" ] || { [ -r "$SYS/settings.conf" ] && _st=$(sed -n 's/^KFB_SAVER_TRANS=\([01]\)$/\1/p' "$SYS/settings.conf" 2>/dev/null | tail -1); }
    [ "$_st" = 1 ]
}
# 透明息屏时把息屏前最后一帧 Android 画面重绘回 fb0，盖掉 Kindle 原生 powerd/blanket 画的不透明原生屏保
saver_restore_page() {
    [ -p "$X/epd.fifo" ] && alive "$W/epd.pid" || return 0
    rm -f "$X/ctl/sleep"
    epd_send REDRAW >/dev/null 2>&1
    usleep 250000 2>/dev/null || sleep 1
    touch "$X/ctl/sleep"
}
screensaver_show() {
    # 每次休眠轮换一张。用户自己放的图优先（有就只用它们）：
    #   Kindle 上的 veradroid/screensaver/（USB 可见），或 Android 里的 Screensaver 文件夹（传书网页可传）。
    # 没有用户图时用 Kindle 自带的屏保图；固件里找不到才用封面缓存 / 包里的 default.png。
    # 开启“透明息屏”（KFB_SAVER_TRANS=1）时：先重绘息屏前画面压掉原生屏保；无自定义图时直接保留当前页；有自定义透明 PNG 时不清屏直接叠加。
    list=$W/saver.list
    : > "$list"
    suser=0
    # 桌面“屏保”页的选择（saver.sh）：kindle = 跳过用户图；one = 只用那一张；rotate / 没选过 = 下面原来的做法
    smode=; sone=
    type saver_choice >/dev/null 2>&1 && saver_choice
    [ "$smode" = one ] && [ -n "$sone" ] && { echo "$sone" >> "$list"; suser=1; }
    # 用户图：两个文件夹里的 png / jpg / webp / bmp / gif ……（saver_is_img，大小写都行）；saver.sh 太旧时只认 png / jpg / jpeg
    if [ "$smode" != kindle ] && [ ! -s "$list" ]; then
        for f in "$VD"/screensaver/* "$SYS"/data/media/0/Screensaver/*; do
            [ -f "$f" ] || continue
            case "$f" in */default.png|*/default.PNG) continue ;; esac
            if type saver_is_img >/dev/null 2>&1; then saver_is_img "$f" || continue
            else case "$f" in *.[pP][nN][gG]|*.[jJ][pP][gG]|*.[jJ][pP][eE][gG]) ;; *) continue ;; esac; fi
            echo "$f" >> "$list"
            suser=1
        done
    fi
    if saver_trans_on; then strans=1; else strans=0; fi
    if [ "$strans" = 1 ]; then
        saver_restore_page
        if [ "$suser" != 1 ]; then
            t "screensaver: transparent (keeping current page)"
            return 0
        fi
    fi
    if [ ! -s "$list" ]; then
        # 用户没放图：用 Kindle 自带的屏保图（和原系统休眠时看到的一样）
        # 只要 bg_ss*（成人版的那组）：同一目录里还有儿童模式的 bg_kids_ss* 和一张纯黑的 bg_kcblackbackground.png
        # （PW6 5.19.5 实测），全收进来会轮到儿童图和整屏黑。固件没有 bg_ss* 时才退到这个目录里别的图（仍跳过 kids / 黑底）。
        for f in /usr/share/blanket/screensaver/bg_ss*.png; do
            [ -f "$f" ] && echo "$f" >> "$list"
        done
        if [ ! -s "$list" ]; then
            for f in /usr/share/blanket/screensaver/*.png; do
                case "${f##*/}" in *kids*|*black*) continue ;; esac
                [ -f "$f" ] && echo "$f" >> "$list"
            done
        fi
    fi
    if [ ! -s "$list" ]; then
        # 这个固件上没找到自带屏保图：退回最近的书封面缓存，再不行用包里的 default.png
        for f in $(ls -t /mnt/us/system/thumbnails/thumbnail_* /mnt/base-us/system/thumbnails/thumbnail_* 2>/dev/null | head -10); do
            [ -f "$f" ] && echo "$f" >> "$list"
        done
        [ -f "$VD/screensaver/default.png" ] && echo "$VD/screensaver/default.png" >> "$list"
    fi
    n=$(wc -l < "$list" 2>/dev/null | tr -d ' ')
    [ "${n:-0}" -gt 0 ] || return 0
    i=$(cat "$W/saver.index" 2>/dev/null || echo 0)
    case "$i" in ''|*[!0-9]*) i=0 ;; esac
    if [ "$strans" = 1 ] && [ "$suser" = 1 ]; then sv_trans=1; else sv_trans=0; fi
    # 轮到的这张用不了（格式不认识、坏图、fbink 画不出来）就试下一张，最多试 8 张；都不行用 Kindle 自带的
    k=0
    while [ $k -lt "$n" ] && [ $k -lt 8 ]; do
        k=$((k + 1))
        i=$(( (i % n) + 1 ))
        img=$(sed -n "${i}p" "$list")
        [ -n "$img" ] || continue
        sdraw=$img
        type saver_resolve >/dev/null 2>&1 && saver_resolve "$img"
        [ -n "$sdraw" ] || continue
        saver_draw "$sdraw" "$img" "$sv_trans" && { echo "$i" > "$W/saver.index"; return 0; }
    done
    echo "$i" > "$W/saver.index"
    [ "$strans" = 1 ] && { t "screensaver: transparent (keeping current page after draw skip)"; return 0; }
    for f in /usr/share/blanket/screensaver/bg_ss*.png "$VD/screensaver/default.png"; do
        [ -f "$f" ] && [ "$f" != "$img" ] || continue
        saver_draw "$f" "$f" 0 && return 0
    done
    return 0
}
# 画一张屏保：$1 = 要画的文件（可能是桌面转好的灰度 PNG），$2 = 原图（写日志用），$3 = 是否允许透明叠加（1 = 开启透明息屏且为用户图）。画上了返回 0。
saver_draw() {
    sv_note=; [ "$1" != "$2" ] && sv_note=" (converted copy)"
    sv_trans=${3:-0}
    if [ -x "$FBINK" ]; then
        # PNG 文件头第 26 个字节是颜色类型：4 / 6 带透明通道；3（调色板）含 tRNS 块也带透明
        ct=$(dd if="$1" bs=1 skip=25 count=1 2>/dev/null | od -An -tu1 2>/dev/null | tr -d ' ')
        case "$(dd if="$1" bs=1 skip=1 count=3 2>/dev/null)" in PNG) ;; *) ct= ;; esac
        sv_alpha=0
        if [ "$ct" = 4 ] || [ "$ct" = 6 ]; then
            sv_alpha=1
        elif [ "$ct" = 3 ] && dd if="$1" bs=4096 count=1 2>/dev/null | grep -q tRNS; then
            sv_alpha=1
        fi
        if [ "$sv_trans" = 1 ] && [ "$sv_alpha" = 1 ]; then
            "$FBINK" -q -i "$1" -g w=-2,h=-2,halign=CENTER,valign=CENTER >/dev/null 2>&1 && { t "screensaver: $2$sv_note (transparent, over the page)"; return 0; }
        else
            "$FBINK" -q -c -f -i "$1" -g w=-2,h=-2,halign=CENTER,valign=CENTER >/dev/null 2>&1 && { t "screensaver: $2$sv_note"; return 0; }
        fi
        t "screensaver: fbink could not draw $2$sv_note"
    fi
    # 没有带图片支持的 fbink 时退回 Kindle 自带的 eips（PW6 上只认 PNG：看文件头，不看扩展名）
    case "$(dd if="$1" bs=1 skip=1 count=3 2>/dev/null)" in
    PNG) /usr/sbin/eips -g "$1" >/dev/null 2>&1 && { t "screensaver: $2$sv_note (eips)"; return 0; } ;;
    esac
    return 1
}
# 锁屏超过 N 小时后自动退出 Android（SAVER_EXIT_H，默认 0 = 不退出）。不为此定时唤醒：只在醒来的那一刻看冻了多久
# （进屏保时记下的墙上时间），够了就不解冻，直接停掉 Android、回到 Kindle 界面。正在装应用（没冻结）时不退。
saver_exit_check() {
    [ -f "$W/saver_frozen" ] || return 0
    h=
    [ -r "$X/settings" ] && h=$(sed -n 's/^SAVER_EXIT_H=\([0-9][0-9]*\)$/\1/p' "$X/settings" 2>/dev/null | tail -1)
    [ -n "$h" ] || { [ -r "$SYS/settings.conf" ] && h=$(sed -n 's/^SAVER_EXIT_H=\([0-9][0-9]*\)$/\1/p' "$SYS/settings.conf" 2>/dev/null | tail -1); }
    [ -n "$h" ] || h=${SAVER_EXIT_H:-0}
    case "$h" in ''|*[!0-9]*) return 0 ;; esac
    [ "$h" -gt 0 ] || return 0
    s0=$(cat $W/saver.t0 2>/dev/null); now=$(date +%s 2>/dev/null)
    case "$s0" in ''|*[!0-9]*) return 0 ;; esac
    case "$now" in ''|*[!0-9]*) return 0 ;; esac
    [ "$s0" -ge 1700000000 ] && [ "$now" -gt "$s0" ] && [ $((now - s0)) -lt 2592000 ] && [ $((now - s0)) -ge $((h * 3600)) ] || return 0
    t "screensaver: android was frozen for $(((now - s0) / 60)) min (SAVER_EXIT_H=$h): exiting android instead of thawing"
    rm -f $W/saver.t0
    rmdir "$W/sleep.lock" 2>/dev/null
    type log_release >/dev/null 2>&1 && log_release
    VD_STOP_REASON=saver-exit sh $VD/boot/stop.sh >/dev/null 2>&1
    exit 0
}
# 只在模拟器上验证过的机型（老机型都是）每次进 / 出屏保要写一下测试状态、醒来时重写 TEST-RESULT.txt：tset 在用户分区（vfat）上
# 加锁改写文件，test_report 要逐个检查安装前书库清单里的文件（几千本书 = 几千次 vfat 上的 stat）、数崩溃文件，最后还有一个全局 sync。
# 以前这些直接在 sleep_watch / 看门狗里同步做：醒来之后 sleep_watch 要卡几十秒（书多的机器更久），这段时间里下一次进 / 出屏保的事件没人处理
# （按电源键“假死”：指示灯亮、屏幕停在屏保；PW4 5.16.2.1 反馈，诊断里每次唤醒都比正常慢十几到三十秒）。
# 现在放到脱离的后台进程里，低优先级、同一时间只跑一个，关键路径上一点 IO 都不碰。
sleep_test_note() { # sleep.ok | wake.ok
    type tset >/dev/null 2>&1 && type test_on >/dev/null 2>&1 && test_on || return 0
    [ -f "$TDIR/selftest.done" ] && [ -n "$(tget wake.ok)" ] && return 0
    case "$1" in
    sleep.ok) [ -f $W/saver_frozen ] || return 0 ;;
    wake.ok) [ -n "$(tget sleep.ok)" ] || return 0 ;;
    esac
    stn_k=$1; stn_v=$(date +%H:%M:%S)
    (
        # 同一时间只跑一个（被杀留下的锁 10 分钟后作废）
        if ! mkdir $W/test.note.lock 2>/dev/null; then
            stn_m=$(stat -c %Y $W/test.note.lock 2>/dev/null); stn_n=$(date +%s)
            case "$stn_m" in ''|*[!0-9]*) exit 0 ;; esac
            [ $((stn_n - stn_m)) -gt 600 ] || exit 0
            rmdir $W/test.note.lock 2>/dev/null; mkdir $W/test.note.lock 2>/dev/null || exit 0
        fi
        trap 'rmdir $W/test.note.lock 2>/dev/null' EXIT
        tset "$stn_k" "$stn_v"
        # 醒来后先让桌面和网络恢复，再写报告
        [ "$stn_k" = wake.ok ] && { sleep 20; type test_report >/dev/null 2>&1 && test_report; }
        exit 0
    ) </dev/null >/dev/null 2>&1 &
    return 0
}
# 持久化休眠 / 唤醒日志（强制重启后仍保留在用户分区，单文件上限 32 KB，轮转保留 .1）
sleep_plog() {
    spl_dir=${VD:-/mnt/base-us/veradroid}/logs
    spl_f=$spl_dir/sleep.log
    mkdir -p "$spl_dir" 2>/dev/null || return 0
    if [ -f "$spl_f" ]; then
        spl_sz=$(wc -c < "$spl_f" 2>/dev/null | tr -d ' ')
        case "$spl_sz" in ''|*[!0-9]*) spl_sz=0 ;; esac
        [ "$spl_sz" -ge 32768 ] && mv -f "$spl_f" "$spl_f.1" 2>/dev/null
    fi
    read -r spl_up _ < /proc/uptime 2>/dev/null
    printf '[%s up=%s] %s\n' "$(date '+%F %T' 2>/dev/null)" "${spl_up:-?}" "$*" >> "$spl_f" 2>/dev/null
}
sleep_apply() { # saver | active
    if ! mkdir "$W/sleep.lock" 2>/dev/null; then
        _sl_m=$(stat -c %Y "$W/sleep.lock" 2>/dev/null)
        _sl_n=$(date +%s 2>/dev/null)
        case "$_sl_m:$_sl_n" in
            ''|*[!0-9:]*) return 0 ;;
        esac
        if [ -n "$_sl_m" ] && [ -n "$_sl_n" ] && [ $((_sl_n - _sl_m)) -gt 15 ]; then
            rmdir "$W/sleep.lock" 2>/dev/null
            mkdir "$W/sleep.lock" 2>/dev/null || return 0
        else
            return 0
        fi
    fi
    sleep_apply_body "$1"
    _sa_rc=$?
    rmdir "$W/sleep.lock" 2>/dev/null
    return $_sa_rc
}
sleep_apply_body() { # saver | active
    sa_cur=$(cat $W/sleep.cur 2>/dev/null)
    case "$1" in
    saver)
        echo saver > $W/sleep.cur
        [ "$sa_cur" = saver ] && return 0
        sw0=$(cut -d' ' -f1 /proc/uptime)
        touch $X/ctl/sleep
        # 设了锁屏密码：冻结前先让桌面把锁屏盖上（显示桥已被 ctl/sleep 挡住，看不到），醒来时第一帧就是锁屏
        type lock_request >/dev/null 2>&1 && lock_request
        usleep 300000
        # 先画屏保，再冻结（用户报告 PW4 0.8.8：按电源键“要等 1 分钟左右才有反应”）。以前是先冻结：android_freeze 里的 sync
        # 在真机上要把 vfat 上镜像文件的脏页写完（刚装完应用 / 在编译 / 在换页时可以是几十秒），逐个进程发 SIGSTOP 也要
        # 扫一遍 /proc，这段时间屏幕一直停在原来的画面上。显示桥已经被 ctl/sleep 挡住（上面等的 0.3 秒让在途的那一帧
        # 落完），Android 的帧盖不到屏保上。
        # 透明息屏（saver_trans_on）延后到冻结后只画一次，避免 pre/post 两次调用 screensaver_show 导致双闪和轮换跳过一张
        sv=0
        if ! saver_trans_on; then
            screensaver_show; sv=1
            t "screensaver: drawn $(awk -v a=$sw0 -v b=$(cut -d' ' -f1 /proc/uptime) 'BEGIN{printf "%.1f", b-a}') s after powerd went to screenSaver"
        fi
        rm -f $W/idlefz
        dl_busy=0
        if [ -f $W/dl.active ]; then
            dl_age=$(( $(date +%s) - $(stat -c %Y $W/dl.active 2>/dev/null || echo 0) ))
            [ "$dl_age" -lt 35 ] && dl_busy=1
        fi
        # 开机画面还在（Android 还没开完机）：不冻。Mini 诊断 #782（oa1）：启动后 5 秒进屏保被冻在半路，boot watch 当成卡 45%
        if [ -f $W/splash.on ]; then
            [ "$(freezer_state)" != THAWED ] && android_thaw 2>/dev/null
            rm -f $W/saver_frozen; touch $W/saver_nofreeze
            t "screensaver: android still booting (splash on), android left running"
        elif pkg_busy || [ -f $W/fwd.id ] || [ "$dl_busy" = 1 ]; then
            [ "$(freezer_state)" != THAWED ] && android_thaw 2>/dev/null
            rm -f $W/saver_frozen; touch $W/saver_nofreeze
            t "screensaver: install/compile/transfer/download active, android left running"
        else
            # KINDLE_UI=freeze：每分钟整点的 TIME_TICK 刚发出时别冻（应用在换页时处理得慢，冻在半路醒来就超时）：
            # 显示桥已经挡住，先画屏保，等到这一分钟的第 12 秒再冻；等待期间若用户立刻掀盖唤醒则中止等待，不冻结
            sa_aborted=0
            if [ "$(kindle_ui_mode 2>/dev/null)" = freeze ]; then
                sec=$(date +%S); sec=${sec#0}
                while [ "${sec:-0}" -lt 12 ]; do
                    [ "$(sleep_state)" = active ] && { sa_aborted=1; break; }
                    sleep 1
                    sec=$(date +%S); sec=${sec#0}
                done
            fi
            if [ "$sa_aborted" = 1 ]; then
                echo active > $W/sleep.cur
                rm -f $W/saver_frozen $W/saver_nofreeze $X/ctl/sleep
                [ "$(freezer_state)" != THAWED ] && android_thaw 2>/dev/null
                epd_send FULL
                t "screensaver: woke before freeze delay ended, aborted saver"
                sleep_plog "saver aborted (woke before freeze)"
                return 0
            else
                # 冻不住（android_freeze 已经解冻回来）：当作没冻，醒来时不用解冻
                if android_freeze; then rm -f $W/saver_nofreeze; touch $W/saver_frozen; else rm -f $W/saver_frozen; touch $W/saver_nofreeze; fi
            fi
        fi
        type wifi_ps_restore >/dev/null 2>&1 && wifi_ps_restore
        if type wifi_state >/dev/null 2>&1 && [ "$(wifi_state 2>/dev/null)" = 1 ]; then touch $W/wifi.wason; else rm -f $W/wifi.wason; fi
        type wifi_saver_off >/dev/null 2>&1 && wifi_saver_off
        type tel_queue_prune >/dev/null 2>&1 && tel_queue_prune
        if [ "${sv:-0}" != 1 ] && [ "$(cat $W/sleep.cur 2>/dev/null)" = saver ] && [ "$(sleep_state)" != active ]; then
            screensaver_show; sv=1
        fi
        # android_freeze 已启动后台 sync；容器留在运行时仍在这里落盘。
        if [ ! -f "$W/saver_frozen" ]; then ( sync ) </dev/null >/dev/null 2>&1 3>&- & fi
        date +%s > $W/saver.t0      # 墙上时间（深度休眠 /proc/uptime 停走；saver_exit_check 做范围保护防无 RTC/NTP 跳变误杀）
        t "screensaver on, android $([ -f $W/saver_frozen ] && echo frozen || echo 'left running') ($(awk -v a=$sw0 -v b=$(cut -d' ' -f1 /proc/uptime) 'BEGIN{printf "%.1f", b-a}') s after powerd went to screenSaver)"
        sleep_plog "saver on ($([ -f $W/saver_frozen ] && echo frozen || echo running))"
        sleep_test_note sleep.ok ;;
    active)
        type cpu_gov_restore >/dev/null 2>&1 && cpu_gov_restore 2>/dev/null || true
        type cpu_boost_unwedge >/dev/null 2>&1 && cpu_boost_unwedge 2>/dev/null || true
        type ktch_boost_sync >/dev/null 2>&1 && ktch_boost_sync 2>/dev/null || true
        echo active > $W/sleep.cur
        if [ "$sa_cur" != saver ] && [ ! -f $W/saver_frozen ] && [ ! -f $W/saver_nofreeze ] && [ ! -f $X/ctl/sleep ] && [ "$(freezer_state)" = THAWED ]; then
            return 0
        fi
        type saver_exit_check >/dev/null 2>&1 && saver_exit_check
        if [ -f $W/saver_frozen ] || [ "$(freezer_state)" != THAWED ]; then
            if [ "$(kindle_ui_mode 2>/dev/null)" = freeze ]; then android_thaw_staged ${THAW_SS_DELAY:-3} 2>/dev/null
            else android_thaw 2>/dev/null; fi
        fi
        rm -f $W/saver_frozen $W/saver_nofreeze $W/idlefz
        type lock_reset_check >/dev/null 2>&1 && { lock_reset_check; lock_request; }
        ( usleep 500000; trust_unlock ) </dev/null >/dev/null 2>&1 3>&- &
        if [ -f $W/splash.on ]; then
            t "screensaver off during boot splash: keeping ctl/sleep until splash_end"
            return 0
        fi
        rm -f $X/ctl/sleep
        if [ -x "$VD/bin/veradroid-epd" ] && ! alive $W/epd.pid; then
            t "screensaver off: display bridge was gone, restarting it"
            display_start 3>&-
        fi
        if [ -r /proc/uptime ]; then read -r _sw_wu _ < /proc/uptime 2>/dev/null; echo "${_sw_wu%%.*}" > $W/sleep.wake_up; fi
        if ! epd_send FULL; then
            sleep_plog "wake active: epd_send FULL failed, retrying after 500ms"
            usleep 500000 2>/dev/null || sleep 1
            epd_send FULL || sleep_plog "wake active: epd_send FULL retry failed"
        fi
        t "screensaver off, android thawed"
        sleep_plog "wake active (thawed, display restored)"
        # 休眠期间充电/耗电后 Android（healthd）刚解冻，不等 watchdog（最长 120s 轮询）：立即触发电池 uevent 并更新 ctl/status
        ( sleep 1; [ ! -f $W/saver_frozen ] && [ ! -f $W/frozen ] && { type status_write >/dev/null 2>&1 && status_write || { type status_bat_poke >/dev/null 2>&1 && status_bat_poke; }; } ) </dev/null >/dev/null 2>&1 3>&- &
        # 唤醒后确保 VeraHome HostService 存活，避免长休眠后顶部下拉面板无响应
        ( sleep 2; [ ! -f $W/saver_frozen ] && [ ! -f $W/frozen ] && vd_timeout 8 adb_sh 'am startservice com.veradroid.home/.HostService' >/dev/null 2>&1 || true ) </dev/null >/dev/null 2>&1 3>&- &
        # 休眠期间 Wi-Fi 断过、重连（可能换了地址 / DNS）：等 Kindle 连上后从 Android 里查一次，不通就修（network.sh）
        if [ -f $W/wifi.saveroff ]; then
            ( type wifi_saver_wake >/dev/null 2>&1 && wifi_saver_wake; type net_heal_kick >/dev/null 2>&1 && net_heal_kick resume 3>&- ) </dev/null >/dev/null 2>&1 3>&- &
        else
            type net_heal_kick >/dev/null 2>&1 && net_heal_kick resume 3>&-
        fi
        sleep_test_note wake.ok ;;
    esac
}
sleep_raw_state() { # powerd 原始状态；超时 / 调用失败时输出 __TIMEOUT__
    srs_out=$(vd_timeout 8 lipc-get-prop -s com.lab126.powerd state 2>/dev/null)
    srs_rc=$?
    if [ -n "$srs_out" ]; then
        printf '%s\n' "$srs_out"
    elif [ "$srs_rc" -ne 0 ]; then
        echo __TIMEOUT__
    fi
}
sleep_state() { # powerd 现在的状态 -> saver / active（过渡态或读不到时不输出）
    # lipc 调用限时 8 秒：powerd 忙（刚唤醒、在等别的服务）时 lipc-get-prop 可以挂很久，而 sleep_watch / 看门狗都靠它，
    # 一挂住就没人处理醒来（诊断里那次一直停在屏保，直到长按重启）。限时到了什么都不输出 = 这一轮不动，下一轮再问
    case "$(sleep_raw_state)" in
    screenSaver|screenSaverOn|suspended|suspending|sleeping|readyToSuspend) echo saver ;;
    active|charging) echo active ;;
    esac
}
# powerd 的状态和 VeraDroid 记下的（$W/sleep.cur）对不上：漏了一个进 / 出屏保事件。隔 2 秒再看一次（KPW4 刚出屏保时 state
# 还会短暂停在 screenSaver），两次一样才按 powerd 的状态补做。漏掉 outOfScreenSaver 的后果最重：Android 冻着、显示桥挡着，
# 按电源键屏幕一直停在屏保上，用户只能长按重启（PW4 用户 0.8.57，2026-11-26）。
sleep_reconcile() {
    sr_raw=$(sleep_raw_state)
    case "$sr_raw" in
    active|charging) rm -f $W/sleep.powerd_stuck; sr_s=active ;;
    screenSaver|screenSaverOn|suspended|suspending|sleeping|readyToSuspend)
        # 刚从 powerd 卡死态强制唤醒过：忽略滞留的 screenSaver / readyToSuspend，直到真正的 active|charging 清除标记
        [ -f $W/sleep.powerd_stuck ] && return 0
        sr_s=saver ;;
    *) return 0 ;;
    esac
    sr_c=; read -r sr_c < $W/sleep.cur 2>/dev/null   # read：不为读一个词再 fork 一个 cat
    [ -n "$sr_s" ] || return 0
    # 开机画面期间 ctl/sleep 由 splash_begin 持有，绝不能当成屏保卡死删掉并 FULL 刷全黑共享帧缓冲
    if [ "$sr_s" = active ] && [ -f $W/splash.on ]; then
        echo active > $W/sleep.cur
        return 0
    fi
    # 正在返回 Kindle（do_exit 拿着 exiting 锁、还没冻好）：ctl/sleep 是它挡上的、冻结器正处在 FREEZING，不是屏保卡住
    if [ -d $W/exiting ] && [ ! -f $W/frozen ]; then
        sr_ep=$(cat $W/exiting/pid 2>/dev/null)
        [ -n "$sr_ep" ] && kill -0 "$sr_ep" 2>/dev/null && return 0
    fi
    sr_stuck=0
    if [ "$sr_s" = active ] && [ ! -f $W/frozen ]; then
        if [ -f $W/saver_frozen ] || [ -f $W/saver_nofreeze ] || [ -f $X/ctl/sleep ] || [ "$(freezer_state)" != THAWED ]; then
            sr_stuck=1
        fi
    fi
    [ "$sr_s" != "$sr_c" ] || [ "$sr_stuck" = 1 ] || return 0
    if [ "$sr_s" = active ]; then usleep 300000 2>/dev/null || sleep 1; else sleep 2; fi
    [ "$(sleep_state)" = "$sr_s" ] || return 0
    sr_stk=; [ "$sr_stuck" = 1 ] && sr_stk=1
    t "sleep: powerd is ${sr_s} (${sr_raw}) but VeraDroid had ${sr_c:-nothing}${sr_stk:+ (stuck saver/frozen state)}: applying ${sr_s}"
    sleep_plog "reconcile pstate=${sr_raw} cur=${sr_c:-none}${sr_stk:+ stuck} -> ${sr_s}"
    sleep_apply "$sr_s"
}
# 屏保中（Android 冻着、显示桥被 ctl/sleep 挡着）：不再订阅事件，隔一小段时间问一次 powerd 的 state，醒来了就立刻处理。
# 为什么不用事件：lipc-wait-event 单次等待收到一个事件就退出，重新订阅要一两秒（PW4 上 fork + 连 lipc），powerd 唤醒时 wakeupFromSuspend
# 和 outOfScreenSaver 几乎连着发，后一个正好落在两次订阅之间被漏掉（PW4 5.16.2.1 的诊断：一半以上的唤醒是靠核对补上的，晚几秒到几十秒）。
# 轮询不依赖事件：前 SLEEP_POLL_FAST_N（20）次每秒一次，之后 SLEEP_POLL_SLOW_S（默认 2）秒一次；深度休眠时内核停着，计时也停，不耗电，
# 醒来后第一次轮询或跨深度休眠超时后的 300ms 快速复核就会发现。返回 0 = 已离开屏保（回主循环），1 = 监视该退出了。
# 同时兜底 powerd 彻底无响应（lipc-get-prop 连续 3 次 8s 超时，共 >=24s，且 CPU 保持清醒）：
# 正常休眠态（readyToSuspend / suspending / suspended / sleeping）一律视为正常屏保，绝不误唤醒。
# 开机以来的秒数 -> $sw_n（读 /proc/uptime，不 fork）
sw_now() { sw_n=; read -r sw_n _ < /proc/uptime 2>/dev/null; sw_n=${sw_n%%.*}; case "$sw_n" in ''|*[!0-9]*) sw_n=$(date +%s) ;; esac; }
# Issue #55: read monotonic uptime + wall clock + CPU active jiffies to detect S3 suspend boundaries across lipc timeouts.
sleep_cpu_tick() {
    _sc_t=; _sc_u=; _sc_c=
    if [ -r "${SLEEP_NOW_FILE:-}" ]; then read -r _sc_t < "$SLEEP_NOW_FILE" 2>/dev/null
    else _sc_t=$(date +%s 2>/dev/null); fi
    case "$_sc_t" in ''|*[!0-9]*) _sc_t=0 ;; esac
    if [ -r "${SLEEP_UPTIME:-/proc/uptime}" ]; then
        read -r _sc_u _ < "${SLEEP_UPTIME:-/proc/uptime}" 2>/dev/null
        _sc_u=${_sc_u%%.*}
    fi
    case "$_sc_u" in ''|*[!0-9]*) _sc_u=$_sc_t ;; esac
    if [ -r "${SLEEP_STAT:-/proc/stat}" ]; then
        while read -r _sc_l _sc_cu _sc_cn _sc_cs _sc_rest; do
            case "$_sc_l" in
                cpu)
                    case "$_sc_cu$_sc_cn$_sc_cs" in ''|*[!0-9]*) ;; *) _sc_c=$((_sc_cu + _sc_cn + _sc_cs)) ;; esac
                    break ;;
            esac
        done < "${SLEEP_STAT:-/proc/stat}"
    fi
}
sleep_poll_saver() {
    sp_i=0; sp_elapsed=0; sp_stuck_t0=; sp_to_n=0; sp_unk_n=0; sp_fast=0
    sp_to_t=; sp_to_u=; sp_to_c=
    while kill -0 "$me" 2>/dev/null && [ -f $W/sleep.pid ]; do
        sp_c=; read -r sp_c < $W/sleep.cur 2>/dev/null
        [ "$sp_c" = saver ] || [ -f $W/saver_frozen ] || return 0
        if [ "$sp_fast" = 1 ]; then
            sp_fast=0
            usleep 300000 2>/dev/null || sleep 1
        else
            if [ $sp_i -lt ${SLEEP_POLL_FAST_N:-15} ]; then
                sp_step=1; sp_i=$((sp_i + 1))
            elif [ "${SLEEP_POLL_BACKOFF:-1}" = 0 ]; then
                sp_step=${SLEEP_POLL_SAVER_S:-5}
            elif [ -n "${SLEEP_POLL_MED_N:-}" ] && [ $sp_i -lt "$SLEEP_POLL_MED_N" ]; then
                sp_step=${SLEEP_POLL_SAVER_S:-3}; sp_i=$((sp_i + 1))
            elif [ -n "${SLEEP_POLL_SLOW_S:-}" ]; then
                sp_step=$SLEEP_POLL_SLOW_S
            elif [ $sp_elapsed -lt 60 ]; then
                sp_step=3
            elif [ $sp_elapsed -lt 300 ]; then
                sp_step=10
            else
                sp_step=${SLEEP_POLL_MAX_S:-30}
            fi
            if [ "${1:-}" = events ]; then
                ( sleep "$sp_step"; echo __POLL__ >&3 ) &
                sp_timer=$!
                sp_ev=; read -r sp_ev _ <&3
                if [ "$sp_ev" != __POLL__ ]; then
                    for sp_child in $(pgrep -P "$sp_timer" 2>/dev/null); do kill "$sp_child" 2>/dev/null; done
                    kill "$sp_timer" 2>/dev/null
                fi
                wait "$sp_timer" 2>/dev/null
                case "$sp_ev" in
                    __POLL__) ;;
                    outOfScreenSaver|exitingScreenSaver)
                        rm -f "$W/sleep.powerd_stuck"
                        sleep_apply active
                        return 0 ;;
                    wakeupFromSuspend)
                        # 深睡唤醒不一定是亮屏。先核对状态，再订阅出屏保事件。
                        [ "$(sleep_state)" != active ] || sleep_apply active
                        return 0 ;;
                    __EOF__) set -- ;;  # 订阅不可用，继续用状态查询兜底
                    *) return 0 ;;
                esac
            else
                sleep "$sp_step"
            fi
            sp_elapsed=$((sp_elapsed + sp_step))
        fi
        [ -f $W/sleep.pid ] || return 1
        sp_raw=$(sleep_raw_state)
        case "$sp_raw" in
        active|charging)
            sp_stuck_t0=; sp_to_n=0; sp_unk_n=0; sp_to_t=; rm -f $W/sleep.powerd_stuck
            sleep_apply active
            return 0 ;;
        screenSaver|screenSaverOn|readyToSuspend|suspending|suspended|sleeping)
            sp_stuck_t0=; sp_to_n=0; sp_unk_n=0; sp_to_t=; rm -f $W/sleep.powerd_stuck ;;
        __TIMEOUT__)
            # 屏保中 lipc-get-prop 超时不直接视为唤醒；若期间进过深度休眠或 CPU 几乎未动（RTC 瞬时唤醒，GitHub #55）不连续计数
            sp_to_n=$((sp_to_n + 1)); sp_unk_n=0
            sleep_cpu_tick
            if [ -z "$sp_to_t" ]; then
                sp_to_t=$_sc_t; sp_to_u=$_sc_u; sp_to_c=$_sc_c
            else
                sp_wdt=$((_sc_t - sp_to_t)); sp_udt=$((_sc_u - sp_to_u))
                sp_to_t=$_sc_t; sp_to_u=$_sc_u
                if [ "$((sp_wdt - sp_udt))" -ge 3 ] 2>/dev/null; then
                    sp_to_n=1; sp_to_c=$_sc_c; sp_fast=1
                    continue
                fi
                if [ "$sp_to_n" -ge 2 ] && [ "$sp_to_n" -lt 4 ] && [ "$sp_wdt" -ge 3 ] && [ -n "$_sc_c" ] && [ -n "$sp_to_c" ] && [ "$((_sc_c - sp_to_c))" -lt 10 ]; then
                    sp_to_c=$_sc_c
                    continue
                fi
                sp_to_c=$_sc_c
            fi
            if [ "$sp_to_n" -ge 2 ]; then
                sp_ss=$(vd_timeout 5 lipc-get-prop com.lab126.powerd isScreenSaver 2>/dev/null | tr -d ' \r\n')
                if [ "$sp_ss" = 0 ]; then
                    t "sleep: lipc-get-prop timed out (${sp_to_n}x) but isScreenSaver=0; waking"
                    sleep_plog "lipc timeout (${sp_to_n}x) + isScreenSaver=0 -> wake"
                    sp_stuck_t0=; sp_to_n=0; sp_to_t=; rm -f $W/sleep.powerd_stuck
                    sleep_apply active
                    return 0
                fi
                if [ "$sp_to_n" -eq 2 ] || [ $((sp_to_n % 10)) -eq 0 ]; then
                    t "sleep: lipc-get-prop timed out (${sp_to_n}x) while in saver (isScreenSaver=${sp_ss:-err}); staying in saver"
                    sleep_plog "lipc timeout (${sp_to_n}x) in saver (isScreenSaver=${sp_ss:-err})"
                    [ "$sp_to_n" -eq 2 ] && sp_fast=1
                fi
            fi ;;
        *)
            sp_unk_n=$((sp_unk_n + 1)); sp_to_n=0; sp_to_t=
            sp_ss=$(vd_timeout 5 lipc-get-prop com.lab126.powerd isScreenSaver 2>/dev/null | tr -d ' \r\n')
            if [ "$sp_ss" = 0 ]; then
                t "sleep: unrecognized powerd state '${sp_raw:-empty}' but isScreenSaver=0; waking"
                sleep_plog "unrecognized state '${sp_raw:-empty}' + isScreenSaver=0 -> wake"
                sp_stuck_t0=; sp_unk_n=0; rm -f $W/sleep.powerd_stuck
                sleep_apply active
                return 0
            fi
            if [ "$sp_unk_n" -eq 1 ] || [ $((sp_unk_n % 10)) -eq 0 ]; then
                t "sleep: unrecognized powerd state '${sp_raw:-empty}' (${sp_unk_n}x, isScreenSaver=${sp_ss:-err}); staying in saver"
                sleep_plog "unrecognized state '${sp_raw:-empty}' (${sp_unk_n}x, isScreenSaver=${sp_ss:-err})"
            fi ;;
        esac
    done
    return 1
}
sleep_watch() {
    # 订阅 powerd 进 / 出屏保事件，按事件名立刻处理（KPW4 掀盖发出 outOfScreenSaver 的瞬间 state 还在 screenSaver，只看 state 会晚 60-120 秒）。
    # 单次等待模式（不加 -m）：收到首个事件后 lipc-wait-event 立即退出并 flush stdout，彻底避免管道/FIFO 全缓冲把事件卡在缓冲区里导致按电源键等 1 分钟。
    # 同时订阅 wakeupFromSuspend / exitingScreenSaver 兼容 4.1 内核；屏保中每 SLEEP_RESUB_SAVER（默认 5 秒，深度休眠时内核停走不耗电）核对一次兜底。
    rm -f $W/sleep.cur
    me=$(exec sh -c 'echo $PPID')
    s=$(sleep_state); [ -n "$s" ] && sleep_apply "$s"
    sw_fifo=$W/sleep.ev.$me     # 每个 sleep_watch 自己一条（解冻时新起的那个不会和没退干净的旧的抢同一条）
    if [ "${SLEEP_POLL:-0}" != 1 ] && command -v lipc-wait-event >/dev/null 2>&1 && { rm -f $sw_fifo; mkfifo $sw_fifo 2>/dev/null; }; then
        while kill -0 "$me" 2>/dev/null; do
            sw_cur=; read -r sw_cur < $W/sleep.cur 2>/dev/null
            sw_to=${SLEEP_RESUB:-300}
            rm -f $sw_fifo; mkfifo $sw_fifo 2>/dev/null || break
            exec 3<>$sw_fifo
            sw_now; sw_t0=$sw_n
            ( lipc-wait-event com.lab126.powerd goingToScreenSaver,outOfScreenSaver,wakeupFromSuspend,exitingScreenSaver </dev/null >&3 2>/dev/null; echo __EOF__ >&3 ) </dev/null >/dev/null 2>&1 &
            sw_lw=$!
            if [ "$sw_cur" = saver ] || [ -f "$W/saver_frozen" ]; then
                sleep_poll_saver events; sw_poll_rc=$?
                for _sw_c in $(pgrep -P "$sw_lw" 2>/dev/null); do kill -9 "$_sw_c" 2>/dev/null; done
                kill -9 "$sw_lw" 2>/dev/null
                wait "$sw_lw" 2>/dev/null
                exec 3>&-
                [ "$sw_poll_rc" = 0 ] || break
                continue
            fi
            ( sleep $sw_to; echo __TICK__ >&3 ) </dev/null >/dev/null 2>&1 &
            sw_kp=$!
            sw_got_ev=0; sw_eof=0; sw_wake=0
            while read -r ev _ <&3; do
                kill -0 "$me" 2>/dev/null || break
                case "$ev" in
                goingToScreenSaver)
                    sw_got_ev=1
                    rm -f $W/sleep.powerd_stuck
                    sleep_apply saver
                    break ;;
                outOfScreenSaver|exitingScreenSaver)
                    sw_got_ev=1
                    rm -f $W/sleep.powerd_stuck
                    sleep_apply active
                    break ;;
                wakeupFromSuspend)
                    sw_got_ev=1; sw_wake=1
                    for _wi in 1 2 3; do
                        [ "$(sleep_state)" = active ] && { sleep_apply active; sw_wake=0; break; }
                        usleep 300000 2>/dev/null || sleep 1
                    done
                    break ;;
                __TICK__)
                    break ;;
                __EOF__)
                    sw_eof=1
                    break ;;
                esac
            done
            for _sw_c in $(pgrep -P $sw_kp 2>/dev/null) $(pgrep -P $sw_lw 2>/dev/null); do kill -9 $_sw_c 2>/dev/null; done
            kill -9 $sw_kp $sw_lw 2>/dev/null
            wait $sw_kp $sw_lw 2>/dev/null
            exec 3>&-
            [ -f $W/sleep.pid ] || break
            # 仅当本轮未收到有效事件且订阅立即异常退出（__EOF__ 且 <2s）时指数退避 2..60s；深度休眠 uptime 停走超时不退避
            sw_now; sw_t1=$sw_n
            if [ "$sw_got_ev" = 1 ] || [ "$sw_eof" != 1 ] || [ $(( sw_t1 - sw_t0 )) -ge 2 ]; then
                sw_back=2
            else
                sleep ${sw_back:-2}; sw_back=$(( ${sw_back:-2} * 2 )); [ $sw_back -le 60 ] || sw_back=60
            fi
            [ -f $W/sleep.pid ] || break
            # 刚处理完明确事件（goingToScreenSaver / outOfScreenSaver）时跳过即时核对，避免 KPW4 刚唤醒时 state 短暂停在 screenSaver 被误拉回屏保
            if [ "$sw_got_ev" != 1 ] || [ "$sw_wake" = 1 ]; then
                sleep_reconcile
            fi
        done
        rm -f $sw_fifo
        return 0
    fi
    while :; do
        s=$(sleep_state); [ -n "$s" ] && sleep_apply "$s"
        sleep 1
        [ -f $W/sleep.pid ] || break
    done
}
# 停掉休眠监视连同它的 lipc-wait-event（只杀父进程的话，订阅和管道另一头会留下来）
sleep_watch_stop() {
    sp=$(cat $W/sleep.pid 2>/dev/null); [ -n "$sp" ] || return 0
    for c in $(pgrep -P "$sp" 2>/dev/null); do
        for gc in $(pgrep -P "$c" 2>/dev/null); do kill $gc 2>/dev/null; done
        kill $c 2>/dev/null
    done
    kill "$sp" 2>/dev/null
    rm -f $W/sleep.pid $W/sleep.ev.*
    return 0
}
