# SPDX-License-Identifier: GPL-3.0-or-later
# 设置：默认值 + 用户的 $SYS/settings.conf（shell 变量赋值，一行一个）
settings_defaults() {
    RETURN_MODE=freeze     # 返回 Kindle 时：freeze = 冻结留在内存（再打开几秒），off = 关掉
    ZRAM_MB=512            # 运行期间的压缩内存（MB），0 = 不开
    ZRAM_EXTRA=auto        # zram0 已在用、比 ZRAM_MB 小时再加一块 zram：auto（>= 700 MB 机型）| on | off
    LMK_MINFREE=auto       # lmkd 杀进程门槛：auto（按内存，见 memkeep.sh）| stock（原厂大屏表）| "页数:adj ..."（最多 6 对）
    MEM_KEEP=auto          # 桌面 / 输入法不换出（memory cgroup swappiness 0）：auto（>= 700 MB 机型）| on | off
    MEM_KEEP_APPS=         # 另外也不换出的应用（逗号分隔的包名）
    BG_FREEZE=0            # 切换应用冻结后台第三方应用（实验开关，默认关，见诊断 4330943330AB）
    IDLE_FREEZE_EXCLUDE=de.danoeh.antennapod,org.y20k.transistor,org.y20k.escapepod,com.github.ashutoshgngwr.noice,org.connectbot,com.termoneplus,com.gianlu.aria2app,org.secuso.privacyfriendlyintervaltimer,org.secuso.privacyfriendlyboardgameclock   # 音频/播客/白噪音/SSH/下载/棋钟应用默认不冻结
    BG_STOP_MIN=0          # 后台应用定时停止：BG_STOP_APPS 里的应用离开前台超过这么多分钟就 force-stop，0 = 关
    BG_STOP_APPS=          # 逗号分隔的包名（桌面 / 输入法 / 前台应用永远不停）
    BOOT_BLOCK=1           # 1 = 第三方应用不许开机自启（pm disable 它们的开机广播接收器，闹钟 / 日历 / 待办类除外）；0 = 恢复（memkeep.sh）
    APP_SLIM=auto          # 应用瘦身（appslim.sh / appslim.conf）：auto = 按每个应用的选择（“应用优化”的“后台瘦身”，跟随 = 清单默认）；0 = 全部恢复原样
    BOOT_ALLOW=            # 允许开机自启的第三方应用（逗号分隔的包名）
    WIFI_IDLE_OFF_MIN=0    # Android 在前台时 Wi-Fi 空闲（收发 < WIFI_IDLE_BPS 字节/秒）超过这么多分钟就关，换应用时再开；0 = 不关
    WIFI_IDLE_BPS=512
    WIFI_NONET_OFF_MIN=0   # Kindle 持续没有可用网络（未连上 Wi-Fi / 无路由 IP）超过这么多分钟就关 Wi-Fi（已连上网从不关）；0 = 不关
    WIFI_SAVER_OFF=1       # 锁屏进屏保时自动关 Wi-Fi（有 SSH / 无线 ADB / 传书 / 下载时不关），唤醒后后台无感恢复：0 = 不关
    KSM=auto               # 内核同页合并（KSM）：auto（仅 < 700 MB 低内存机型开启）| on | off
    NET_OFFLINE_SYNC=1     # Kindle 断网时同步拉下容器 eth0 并暂停 slirp（省功耗），恢复连网时自动拉起；0 = 关闭
    NET_CHECK_S=0          # 在用期间定期公网探测间隔（秒；断网重连 / 屏保唤醒 / 返回重开已有事件触发）：0 = 关闭定期探测
    BG_RESTRICT=1          # 1 = 用 Android 原生 RUN_IN_BACKGROUND + Data Saver 限制非白名单第三方应用后台运行/联网（无 ANR）；0 = 恢复
    BG_RUN_ALLOW=          # 允许后台运行的第三方应用（逗号分隔的包名；KEEPALIVE=1 / BOOT_ALLOW / 音频下载类已自动豁免）
    CPU_GOV=auto           # Android 运行期 CPU 调速器：auto（5.x+ 优先调优版 ondemand 降 PMIC I2C 抖动，不可用时退回 schedutil）| stock | ondemand | schedutil | ...
    KLIB_BIND=0            # 实验机型 Kindle 书库挂载：0 = 不挂载（默认安全）| ro = 只读挂载（可看原机书，零删书风险）| 1 = 读写挂载
    SLIM=1                 # 系统瘦身（lib/slim.sh）：1 = 停掉用不上的系统服务，0 = 原样
    KINDLE_SLIM=1          # 停用无依赖的 Kindle 宿主遥测 / 音频心跳守护进程（audiomgrd / phd 等，退出自动恢复）：0 = 原样
    HIDE_SU=1              # 1 = 应用看不到 su（lib/slim.sh su_hide：/system/xbin/su 改名 vdsu；加固应用见到 su 就自杀），0 = 原样
    LOGD_IDLE_STOP=1       # 开机完成且非 debugboot / 无线 ADB 时停掉 Android logd（省后台唤醒与内存；0 = 保持运行）
    LOWMEM=auto            # 低内存模式：auto = 内存不到约 700 MB 的机型自动开，on / off = 强制开 / 关（见下面 lowmem 的说明）
    KINDLE_UI=auto         # Android 在前台时 Kindle 自己的界面怎么处置（lib/framework.sh）：keep 只暂停 | freeze 再把后台进程冻住 |
                           # stop 把 Java 框架和书库程序停掉腾内存（返回 Kindle 约一分钟）| auto = 低内存模式用 stop，否则 freeze
    SYSTEM_APP=home        # 启动后打开什么：home 或包名
    THAW_HOME=0            # 从冻结恢复（返回 Kindle 后再进来）：0 = 留在冻结前的界面，1 = 回桌面
    ANDROID_DNS="223.5.5.5 223.6.6.6"
    KFB_CONTRAST=1.3       # 显示：对比度曲线 gamma 1.0~2.5
    KFB_DITHER=3           # 硬件抖动：0 关，1/2/3 开（硬件只有开 / 关）。只用在有图片的刷新上，文字不抖动（epd.c text_no_dither）
    KFB_FLASH=8            # 显示：每翻 N 页（大面积变化）整屏闪刷一次，0 = 不按页数（和 Kindle 的页面刷新一样，清残影）
    KFB_INVERT=0           # 显示：反色
    KFB_LIGHTF=0           # 显示：浅色过滤 0 关 1 弱 2 中 3 强：比阈值浅的颜色（浅灰 / 米色 / 浅绿底、半透明的灰色蒙层）直接变纯白，
                           # 少了抖动噪点和大面积变化，闪刷少（epd.c build_lut：弱 235 / 中 220 / 强 200，按原始亮度）。紧挨着深色笔画的浅色像素不滤，
                           # 字边缘的灰阶留着（lightf_pass，docs/text-sharpness.md）
    KFB_DARKEN=0           # 显示：深色加深 1 = 没被滤成白的部分再压深一档（浅灰字变黑）；和对比度合起来的指数最多 2.5，不把字边缘的灰阶压没
    KFB_SETTLE=40          # 显示：滑动 / 动画时合并中间帧，静止这么多毫秒后才刷（0 = 每帧都刷）
    KFB_MODE=0             # 显示：刷新方式 0 均衡 1 灰度最准 2 最快
    KFB_HOLD=70            # 显示：小于屏幕 3% 的首个变化（按钮高亮）暂缓这么多毫秒，和随后的整页变化合成一次刷新（0 = 不暂缓）
    KFB_SMOOTH=2           # 显示：统一刷新模式（0 自定义 / 1 快速 / 2 均衡 / 3 高清 / 4 极速 A2），经 smooth_apply 映射为 legacy 的 KFB_MODE / KFB_HOLD / KFB_SETTLE / KFB_SCROLLWFM
    KFB_NEWWIN=0           # 显示：1 = 换了前台应用后，新应用的第一屏整屏闪刷一次（GC16）
    KFB_FLIPINPUT=2000     # 显示：按页数全刷（KFB_FLASH）只数手指 / 翻页键之后这么多毫秒内来的整页变化（应用自己动的画面、广告不算）。0 = 都算
    KFB_ANIM_MODE=0        # 显示：翻页动画 0 关 1 跟随手势 2 左 3 右 4 上 5 下
    KFB_ANIM_DIR=2         # 动画方向：0 下 1 上 2 左 3 右（翻下一页通常用左）
    KFB_ANIM_STEPS=12      # 动画步数：越大越慢越细腻（MTK 驱动要求 <= 刷新区域宽/高）
    KFB_ANIM_MIN=45        # 变化面积超过百分之多少才动画（微信读书翻页约 60%，给别的 App 留余量）
    KFB_ROTATE=0           # 屏幕旋转 0 竖 / 90 / 180 倒过来 / 270（度，画面顺时针转；docs/rotation.md）。180 可即时切换，90/270 要重启 Android
    KFB_AUTO_ROTATE=1      # 重力自动翻转（0°↔180° / 90°↔270° 同轴即时切换，有加速度计的机型生效）
    G_TL=none; G_TR=none; G_BL=kindle; G_BR=none   # 四角长按的动作。左下角默认“回到 Kindle”（2026-11-14 主人定：Android / 应用卡住时总有一个宿主手势能出去，
                           # 手势提示的“没有响应”会说这个）；其余默认不做（握机器时大拇指压在角上 2 秒容易误触发）。只有配了动作的角才吞掉长按（G_CORNERS）
    BOOST_MS=150           # 触摸加速：手指按下时把 CPU 最低频率提到最高，最后一根手指离开后这么多毫秒再放回。0 = 关
    BOOST_KHZ=auto         # 触摸加速提到的频率（kHz）：auto = 约 75% 上限能效甜点档 | 0 = 当前允许的最高频率 | 具体 kHz
    KFB_SCROLLDELAY=500    # 触摸滚动（docs/legacy-perf.md）：手指拖动时每帧立刻用最快的波形刷、面板一刷完就刷最新的一帧（跟手）；
                           # 停下这么多毫秒后把拖动过的区域整块补刷一次（16 级灰、不闪）。0 = 关（回到以前：合并中间帧、按大小选波形）
    KFB_SCROLLSTYLE=1      # 1 拖动时跟手快刷；2 拖动时不刷，停下后刷一次（按应用设）
    KFB_SCROLLWFM=0        # 拖动时的波形：0 = DU（默认），1 = A2（极速 A2；兼容旧值 a2/du）
    FAST_DRAG=1            # 单指一动（超过拖动阈值）就马上交给 Android，不等双指判定窗口（G_WINDOW）走完
    KFB_EPD_NICE=-8        # 显示桥的优先级（nice）：单核老机型上应用画图时显示桥不再排在 Android 的界面线程后面。重启 Android 生效
    BG_NICE=10             # 后台应用（oom_score_adj >= 500）所有线程的 nice：老内核没有 cpu cgroup，Android 的后台组不生效（bgnice.sh）。0 = 关
    INPUT_RT=5             # 触摸前端的实时优先级（SCHED_FIFO 1-20；0 = 不改）。重启 Android 生效
    KFB_GESTURES=1         # 全局手势总开关（底边上滑返回总是有效）
    KFB_EDGE_BACK=1        # 底边上滑返回：阅读类 App 自己也用底部上滑（微信读书：上滑显示工具栏），冲突时设 0
    # 每个手势单独的开关（veradroid-input 下一次触摸就读到，不用重启）
    G_EDGE_BACK=1          # 从最下边往上划：返回
    G_EDGE_PANEL=1         # 从最上边往下划：面板
    G_TWO_TAP=1            # 双指轻点：整屏刷新
    G_TWO_LONG=1           # 双指长按 2 秒：反色
    G_TWO_BACK=1           # 双指左右滑：返回
    G_TWO_SLIDE=1          # 双指上下滑：亮度 / 色温
    G_EDGE_SENS=1          # 边缘滑动灵敏度：0 低（条窄、要滑得长）1 标准 2 高（条宽、滑一点就算）
    G_BACK_EXCLUDE=com.tencent.weread.eink   # 这些 App 在前台时不做底边上滑返回（逗号分隔；none = 不排除）。微信读书上滑 = 阅读工具栏
    G_EDGE_THIRDS=1        # 底边分三段：1 = 左/中/右三分之一上划分别做 G_EB_L / G_EB_M / G_EB_R，停住做 G_EB_HOLD；0 = 整条底边返回
    G_EB_L=appopt          # 左段上划
    G_EB_M=home            # 中段上划
    G_EB_R=back            # 右段上划
    G_EB_HOLD=switch       # 上划停住
    G_EB_HOLD_MS=500       # 停住多久算上划停住（毫秒）
    G_TAP=1                # 敲机壳翻页开关
    G_TAP_KEY=voldown      # 敲机壳发的键
    PASS_PX=12             # 单指移动超过这么多像素马上放给 Android
    UPDATE_BACKUP=full     # 更新前备份（安装器读，backup.sh）：full 设置、阅读进度和书 | light 只备份设置和阅读进度 | off 不备份。
                           # 只能经管理请求 updatebackup 改（不在下面 settings_apply 的键里：别的应用不能悄悄把备份关掉）
    UPDATE_CHANNEL=stable  # 更新通道：stable 正式版（默认）| beta 测试版（只能经管理请求 updatechannel 改）
    DNS_MODE=auto          # DNS：auto（Wi-Fi 自动）| aliyun | tencent | google
    G_WINDOW=40            # 双指判定窗口（毫秒）。越小单指触摸越跟手（每次触摸都要先等这么久才放给 Android）
    G_TWO_TAP_ACT=clear    # 双指轻点做什么（动作名同四角长按，见 action.sh / docs/host-settings.md）
    G_TWO_LONG_ACT=invert  # 双指长按 2 秒做什么
    SAVER_EXIT_H=0         # 锁屏（屏保）超过这么多小时，醒来时直接退出 Android 回到 Kindle（不解冻）；0 = 不退出（freeze.sh saver_exit_check）
    KFB_SAVER_TRANS=0      # 透明息屏：1 = 自定义透明 PNG 息屏时不清屏，直接叠加在当前阅读画面上；0 = 先清白底再画（默认）
    HAS_WARMTH=1           # 默认支持暖光；单冷光机型由 models/<id>.conf 置 0
    KFB_HWC=1              # 系统合成：1 = hwcomposer.kindle（不缩放的图层按行原样拷贝；去掉 libagl 两个三角形之间 1-2 像素的斜线错位）；0 = 软件 GLES。重启 Android 生效
    KFB_HZ=30              # KFB_HWC=1 时的界面帧率 12 / 15 / 20 / 30 / 60（默认 30）。重启 Android 生效
    KFB_DIM=20             # 对话框背后的遮罩压暗百分之几（0-100，hwcomposer 画；off = 交给 GLES）。重启 Android 生效
    KFB_ONEPAGE=0          # framework 项目：1 = 系统合成（KFB_HWC=1）时共享缓冲只用一页（省一页 RGBX）。512 MB 机型默认 1
    KFB_RGB565=0           # framework 项目：1 = 不透明的应用窗口用 RGB565 缓冲（每块缓冲省一半）。512 MB 机型默认 1
    KFB_Y8=1               # 非彩屏 Y8 (1B/px) 灰度直通：HWC 直接 NEON 写入 /dev/kfb/fb.y8，显示桥零转换 NEON 比对，省 75% 共享显存与带宽；0 = 回退原路径
    KFB_FASTIO=1           # fsync 策略（libvdshim.so 探测 /dev/kfb/fastio）：1 = 折中（默认）：只对缓存/临时/日志/dex 输出等可丢文件跳过 fsync，数据库（sqlite/leveldb）、系统与包状态、设置、书和进度文件仍真 fsync；2 = 全部 no-op（旧行为，最快，强制重启/断电可能丢最近约 60 秒数据或损坏数据库）；0 = 全部透传真实 fsync
    KFB_TELBLOCK=1         # 1 = 屏蔽微信读书及阅读器后台遥测/上报域名解析（Bugly/Beacon/RMonitor/BusReport/TPNS/Umeng等）并降权日志线程；0 = 关
    USB_ASK=1              # Android 在前台时插上 USB 线：1 = 问要不要切到 USB 传输（回到 Kindle），0 = 不问（usb.sh）
    WIFI_PS=auto           # Wi-Fi 省电：auto（平时省电，传书 / 大量下载时临时关）| on（一直省电）| off（Android 运行时关）
    APP_COMPILE=auto       # 应用预编译（compile.sh）：auto | speed | off
    COMPILE_RUNNING=auto   # 没有能用编译代码的应用（更新后失效 / 刚装好）在用着也编：auto | 0 = 以前那样等它退出（compile.sh compile_nocode）
    STORAGE_AUTO=1         # 系统盘快满时自动扩大（storage.sh；只对镜像机型有意义）
    TIME_12_24=auto        # 12 / 24 小时制：auto（跟 Kindle）| 12 | 24
    TZ_OVERRIDE=auto       # 时区：auto（跟 Kindle）| 手动选的时区（地区,城市：Asia,Shanghai；Kindle 没有时区信息、或没登录时用）
    GESTURE_HINT=all       # 手势提示（宿主画的小方块，action.sh / docs/gesture-hint.md）：all 每个手势都提示 | stuck 只在 Android 没有响应时提示 | off 不提示。action.sh 每次手势都重读，立即生效
    SYSTEM_FONT=           # 所有应用的默认字体：Android 里的字体文件路径（/data/media/0/Fonts/…、KindleFonts/…、/system/fonts/…），空 = 原样。
                           # 重启 Android 生效（container.sh 的 sysfont_prepare / sysfont_mount）。settings.conf 里带单引号存
}
# ---- 低内存模式（一个开关）-------------------------------------------------------------------------------
# 512 MB 的机型（PW5、Kindle 2022 / KT5、KT6 和老机型）上 Kindle 自己的界面和 Android 抢同一块内存。低内存模式把相关做法收在一起：
#   1. Android 运行期间 Kindle 的书库程序（KPPMainApp）停掉；KINDLE_UI=auto 在这个模式下取 stop：连 Java 框架（cvm）也停掉
#      （KT5 模拟器实测：只停框架一项，可用内存 +50 MB、交换区空出 70 MB，见 docs/slim-android.md）；
#   2. 返回 Kindle = 完全退出 Android（不冻结留在内存里）；框架停过的话要等它重新启动，约一分钟，屏幕上有提示；
#   3. 可选的重功能默认关：翻页动画（KFB_ANIM_MODE=0）、窗口动画、几个用不上的系统应用。
# 下面这些是 512 MB 的内核上跑起来的前提，不是“模式”，只看实际内存，LOWMEM=off 也照做：
#   overcommit_memory=1、内核 LMK / lmkd 阈值、zram 扩到 256 MB、Java 堆 128m / 192m（lib/memory.sh）。
# 状态写在 /dev/kfb/ctl/status 里（lowmem= / lowmem_setting= / kindleui=），桌面可以显示；LOWMEM 和 KINDLE_UI 也能从桌面的设置改。
lowmem_ram() { _mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo); [ -n "$_mt" ] && [ "$_mt" -lt 700000 ]; }
lowmem() {
    case "${LOWMEM:-auto}" in on|1) return 0 ;; off|0) return 1 ;; esac
    lowmem_ram
}
# ---- 具体机型（legacy 包）--------------------------------------------------------------------------------
# 先看主板号（3.0 内核的 /proc/board_id，前三位是机型：亚马逊源码 include/boardid.h），没有或认不出再按硬件特征：
#   3.0：有 fsr_keypad（PagePress）= Voyage；面板短边 758 = PW2，1072 = PW3（Oasis 1 只认主板号）
#   4.1：设备树 imx7d-zelda = Oasis 2 / 3（Oasis 2 的 5.16 内核没有 PID 命名空间）；imx6sll（rex）短边 600 = 入门款 2019，否则 PW4
# 测试 / 排障：$VD/submodel 里写机型名强制指定。结果缓存在 $W/submodel（一次运行内硬件不会变）。
fb_short_side() {
    awk -F'[:x p]' '/^U:/ { w=$2; h=$3; if (w+0 > 0) { print (w < h ? w : h); exit } }' /sys/class/graphics/fb0/modes 2>/dev/null
}
model_sub() {
    [ -s "$VD/submodel" ] && { tr -cd 'a-z0-9' < "$VD/submodel"; return 0; }
    [ -n "$W" ] && [ -s "$W/submodel" ] && { cat "$W/submodel"; return 0; }
    _ms=
    case "$(uname -r)" in
        3.*)
            case "$(cut -c1-3 /proc/board_id 2>/dev/null)" in
                027|02A|02E|02F) _ms=pw2 ;;
                01A|01B|025|026|047|048) _ms=kv ;;
                051|052|053|054|055|056) _ms=kt2 ;;
                067|068|13G) _ms=pw3 ;;
                078|079|07F) _ms=oa1 ;;
            esac
            if [ -z "$_ms" ]; then
                if grep -q 'Name="fsr_keypad"' /proc/bus/input/devices 2>/dev/null; then _ms=kv
                elif grep -qi 'zforce' /proc/bus/input/devices 2>/dev/null; then _ms=kt2
                else case "$(fb_short_side)" in 600) _ms=kt2 ;; 758) _ms=pw2 ;; 1072) _ms=pw3 ;; esac; fi
            fi ;;
        4.1.*)
            case "$(tr '\0' ' ' < /proc/device-tree/compatible 2>/dev/null)" in
                *imx7d-zelda*) if [ -e /proc/self/ns/pid ]; then _ms=ko3; else _ms=oa2; fi ;;
                *imx6sll*) case "$(fb_short_side)" in 600) _ms=kt4 ;; *) _ms=pw4 ;; esac ;;
            esac ;;
    esac
    [ -n "$_ms" ] && [ -n "$W" ] && [ -d "$W" ] && echo "$_ms" > "$W/submodel" 2>/dev/null
    echo "$_ms"
}
# Kindle 界面这次怎么处置：keep / freeze / stop（旧值 normal = keep，nofw = stop）
kindle_ui_mode() {
    case "${KINDLE_UI:-auto}" in
        keep|normal) echo keep ;;
        freeze) echo freeze ;;
        stop|nofw) echo stop ;;
        *) if lowmem; then echo stop; else echo freeze; fi ;;
    esac
}

# PW4：硬件抖动默认改成关（models/old-base.conf，PxP 有序抖动把深灰纯色块画成竖条纹）。桌面的设置页一保存就把当时的
# KFB_DITHER=3 也写进了 settings.conf，默认值改了老用户收不到：每台机器只做一次，删掉 settings.conf 里的 KFB_DITHER=3
# （回到机型默认 0）。之后用户在 设置 → 显示 里再选“有序点阵”，就照用户的。
dither_migrate() {
    [ -f "$SYS/settings.conf" ] && [ ! -f "$SYS/.dither-default-0" ] || return 0
    if grep -q '^KFB_DITHER=3$' "$SYS/settings.conf"; then
        grep -v '^KFB_DITHER=3$' "$SYS/settings.conf" > "$SYS/settings.conf.dm" && mv -f "$SYS/settings.conf.dm" "$SYS/settings.conf" &&
            { type t >/dev/null 2>&1 && t "settings: KFB_DITHER=3 dropped once (PW4 hardware dithering now off by default)"; }
    fi
    touch "$SYS/.dither-default-0" 2>/dev/null
    return 0
}
# 一次性迁移（fix/input-display-1126）：2026-11-23 ~ 11-25 的开箱引导（834989c3 .. 50086841）在“小白模式”里写了 IDLE_FREEZE=30，
# 之后默认改回 0，但已经写进 settings.conf 的那一行一直留着（KT6 用户：点书没反应、翻页跳页时机器上正开着空闲冻结）。
# 只改引导写的那一行。引导一次发 7 个键，那时的 settings_apply（834989c3 / 9c385cab 的键表，按版本实跑过）逐个删旧行、按键表顺序
# 追加，文件里是连着的 KFB_CONTRAST=1.3、KFB_FLASH=6、KFB_LIGHTF=0、KFB_DARKEN=0、KFB_SMOOTH=2、IDLE_FREEZE=30、SAVER_EXIT_H=8。
# 认前六行（不看后面的 SAVER_EXIT_H：fix/legacy-field-1126 的 settings_migrate_saverexit 可能已经删了它）。用户之后自己选过
# 空闲冻结，这一行会挪到文件末尾；改过那五项显示设置里的任何一项，块也断了——都不动。只删块里这一行。做过一次留标记。
# 要在 settings_migrate_saverexit 之前跑：删掉这一行以后 SAVER_EXIT_H=8 才紧跟在 KFB_SMOOTH=2 后面，它的规则才认得出来。
settings_migrate_idle() {
    [ -n "$SYS" ] && [ -f "$SYS/settings.conf" ] && [ ! -f "$SYS/.migr-idle1126" ] || return 0
    if awk '{ l[NR] = $0 } END { for (i = 6; i <= NR; i++) if (l[i] == "IDLE_FREEZE=30" && l[i-1] == "KFB_SMOOTH=2" && l[i-2] == "KFB_DARKEN=0" && l[i-3] == "KFB_LIGHTF=0" && l[i-4] == "KFB_FLASH=6" && l[i-5] == "KFB_CONTRAST=1.3") exit 0; exit 1 }' "$SYS/settings.conf" 2>/dev/null; then
        mi_n=$(awk '!(prev == "KFB_SMOOTH=2" && $0 == "IDLE_FREEZE=30") { n++ } { prev = $0 } END { print n + 0 }' "$SYS/settings.conf" 2>/dev/null)
        if awk '!(prev == "KFB_SMOOTH=2" && $0 == "IDLE_FREEZE=30") { print } { prev = $0 }' "$SYS/settings.conf" > "$SYS/settings.conf.migr" 2>/dev/null &&
            [ "$(wc -l < "$SYS/settings.conf.migr" 2>/dev/null | tr -d ' ')" = "$mi_n" ] &&
            mv -f "$SYS/settings.conf.migr" "$SYS/settings.conf"; then
            type t >/dev/null 2>&1 && t "settings: IDLE_FREEZE=30 from the 11-23..11-25 setup wizard removed (back to the default)"
        else
            rm -f "$SYS/settings.conf.migr"
            return 0
        fi
    fi
    : > "$SYS/.migr-idle1126" 2>/dev/null
    return 0
}
settings_load() {
    settings_migrate_idle
    settings_defaults
    # First-install default only.  It must be applied before settings.conf:
    # otherwise every settings_apply() reset the user's animation choice to 0.
    case "$(cat "$SYS/model" 2>/dev/null)" in
        kt5|kt6|pw6) KFB_ANIM_MODE=0 ;;
    esac
    # 512 MB 及以下机型默认启用单页共享缓冲 + RGB565 窗口缓冲（立省 16–30 MB 显存），机型文件与 settings.conf 仍可覆盖
    if lowmem_ram; then KFB_ONEPAGE=1; KFB_RGB565=1; fi
    # Optional per-model overlay (models/<id>.conf). User settings.conf still wins.
    m=$(cat "$SYS/model" 2>/dev/null)
    if [ -n "$m" ] && [ -f "$VD/models/$m.conf" ]; then
        . "$VD/models/$m.conf"
    fi
    # legacy 包：安装器只按内核代际写 legacy / imx41，具体机型（pw2 / kv / pw3 / oa1 / pw4 / kt4 / oa2 / ko3）在这里按硬件认，
    # 再叠一层 models/<机型>.conf（每台机型的调优默认值，依据见 docs/model-tuning.md）。settings.conf 仍然最后读、优先。
    # 两层：models/old-base.conf = 所有老机型共用的默认值（先验证、单独量），models/<机型>.conf = 这台机型在共用层之上的少量差异。
    MODEL_SUB=$(model_sub)
    if [ -n "$MODEL_SUB" ]; then
        [ -f "$VD/models/old-base.conf" ] && . "$VD/models/old-base.conf"
        [ -f "$VD/models/$MODEL_SUB.conf" ] && . "$VD/models/$MODEL_SUB.conf"
    fi
    [ "$MODEL_SUB" = pw4 ] && dither_migrate
    settings_migrate_saverexit
    [ -f "$SYS/settings.conf" ] && . "$SYS/settings.conf"
    case "${UPDATE_CHANNEL:-stable}" in beta) UPDATE_CHANNEL=beta ;; *) UPDATE_CHANNEL=stable ;; esac
    # 排障 / 测试用的覆盖：系统盘没挂上时也能改（settings.conf 在系统盘里）
    [ -f "$VD/slim" ] && SLIM=$(cat "$VD/slim" 2>/dev/null)
    # 同上，任意设置（KEY=value 行，比如测试时 LOWMEM=off / KINDLE_UI=keep）：程序目录在用户分区上，不用先挂系统盘
    [ -f "$VD/settings.test" ] && . "$VD/settings.test"
    # Low-memory mode: page-turn animation is an optional heavy feature, off unless the user chose one.
    if lowmem && ! grep -qs '^KFB_ANIM_MODE=' "$SYS/settings.conf"; then KFB_ANIM_MODE=0; fi
    # 先按全局 KFB_SMOOTH 展开再记下全局值：面板 / 设置页显示和修改的是全局实际生效设置，
    # 既不能把“当前应用的单独设置”当成全局值发布出去，也不能把被 smooth_apply 覆盖掉的旧 KFB_MODE 假回显为已生效。
    # 档位展开前的原值：应用自己有 KFB_SMOOTH 时按原值重新展开。以前两次展开叠在一起，全局档位里有、应用档位里没有的键
    # 漏进应用（全局 3 高清 + 番茄的均衡：KFB_SETTLE=100；全局 4：GCN 15 而不是 20），1.43 只展开一次没有这个问题
    for k in $SMOOTH_KEYS; do eval "RAW_$k=\$$k"; done
    smooth_apply
    for k in KFB_CONTRAST KFB_DITHER KFB_FLASH KFB_INVERT KFB_LIGHTF KFB_DARKEN KFB_MODE KFB_SETTLE KFB_HOLD KFB_SMOOTH KFB_NEWWIN KFB_SCROLLDELAY KFB_SCROLLSTYLE KFB_SCROLLWFM KFB_ANIM_MODE KFB_ANIM_DIR KFB_ANIM_STEPS KFB_ANIM_MIN; do eval "GLOB_$k=\$$k"; done
    _am=; _as=
    if [ -f "$SYS/settings.app" ]; then
        _am=$(sed -n 's/^KFB_MODE=//p' "$SYS/settings.app" 2>/dev/null)
        _as=$(sed -n 's/^KFB_SMOOTH=//p' "$SYS/settings.app" 2>/dev/null)
        if [ -n "$_as" ]; then
            for k in $SMOOTH_KEYS; do eval "$k=\$RAW_$k"; done
            . "$SYS/settings.app"
            smooth_apply
            . "$SYS/settings.app"
        else
            if [ -n "$_am" ]; then
                for k in $SMOOTH_KEYS; do eval "$k=\$RAW_$k"; done
            fi
            . "$SYS/settings.app"       # 当前前台应用的显示参数（cmd.sh appdisp 写，已校验）
            [ -n "$_am" ] && KFB_SMOOTH=0
        fi
    fi
    # 512 MB devices: default to full exit when returning to Kindle, unless the
    # user already set RETURN_MODE. A frozen WeRead + Home sits on ~200 MB and
    # is what LMK then shoots (adj 0) when the user re-opens it.
    if ! grep -q '^RETURN_MODE=' "$SYS/settings.conf" 2>/dev/null; then
        lowmem && RETURN_MODE=off
    fi
    # Kindle framework stopped: freezing Android and restarting the framework next to it would put both back in memory.
    [ "$(kindle_ui_mode)" = stop ] && RETURN_MODE=off
    # 3.0 内核没有 PID 命名空间，也没有 freezer（冻结只能逐个发 SIGSTOP）：返回 Kindle 一律完全退出，回到 Kindle 以后用户存储上
    # 不留 VeraDroid 的进程、loop 设备和系统盘挂载（USB 连电脑时用户分区要能导出；k49 chroot 模式同样的规则）。屏保仍用信号冻结（sleep.sh）。
    if [ ! -e /proc/self/ns/pid ] && [ "$RETURN_MODE" != off ]; then RETURN_MODE=off; RETURN_MODE_FORCED=hostns; fi
}

# 统一 4 档刷新模式（KFB_SMOOTH）映射到 legacy 显示桥参数（0 = 自定义，保持用户手动项）
# smooth_apply 会改的键（settings_load 用它们在应用有自己的档位时退回展开前的原值）
SMOOTH_KEYS="KFB_PACE KFB_HOLD KFB_CLEAN KFB_REAGL_MIN KFB_MODE KFB_SETTLE KFB_SCROLLWFM KFB_SCROLLDU KFB_SCROLLDELAY KFB_GCN"
smooth_apply() {
    case "$KFB_SMOOTH" in
        1) KFB_MODE=2; KFB_HOLD=0;  KFB_SETTLE=30; KFB_SCROLLWFM=0 ;;
        2) KFB_MODE=0; KFB_HOLD=70; KFB_SETTLE=40; KFB_SCROLLWFM=0 ;;
        3) KFB_MODE=1; KFB_HOLD=0;  KFB_SETTLE=40; KFB_SCROLLWFM=0 ;;
        4) KFB_MODE=2; KFB_HOLD=0;  KFB_SETTLE=20; KFB_SCROLLWFM=1 ;;
        *) KFB_SMOOTH=0 ;;
    esac
}

# 把当前设置写给桌面看（/dev/kfb/settings）
settings_publish() {
    if type _vd_uniq >/dev/null 2>&1; then _vd_uniq sp_u; else sp_u="$$"; fi
    sp_t="$X/settings.tmp.$sp_u"
    { for k in KFB_CONTRAST KFB_DITHER KFB_FLASH KFB_INVERT KFB_LIGHTF KFB_DARKEN KFB_MODE KFB_SETTLE KFB_HOLD KFB_SMOOTH KFB_NEWWIN KFB_HWC KFB_HZ KFB_DIM KFB_ANIM_MODE KFB_ANIM_DIR KFB_ANIM_STEPS KFB_ANIM_MIN KFB_GESTURES KFB_ROTATE KFB_AUTO_ROTATE RETURN_MODE LOWMEM KINDLE_UI DNS_MODE G_TL G_TR G_BL G_BR G_EDGE_BACK G_EDGE_PANEL G_TWO_TAP G_TWO_LONG G_TWO_BACK G_TWO_SLIDE G_EDGE_SENS STORAGE_AUTO G_BACK_EXCLUDE G_EDGE_THIRDS G_EB_L G_EB_M G_EB_R G_EB_HOLD G_EB_HOLD_MS G_TWO_TAP_ACT G_TWO_LONG_ACT G_TAP G_TAP_KEY WIFI_PS WIFI_IDLE_OFF_MIN WIFI_IDLE_BPS WIFI_NONET_OFF_MIN KSM NET_OFFLINE_SYNC BG_RESTRICT CPU_GOV APP_COMPILE NET_CHECK_S LOGD_IDLE_STOP WIFI_SAVER_OFF KINDLE_SLIM TIME_12_24 TZ_OVERRIDE BG_FREEZE SAVER_EXIT_H KFB_SAVER_TRANS GESTURE_HINT BOOST_MS BOOST_KHZ SCROLL_PX PASS_PX KFB_SCROLLDELAY KFB_SCROLLSTYLE KFB_SCROLLWFM KFB_TELBLOCK FAST_DRAG UPDATE_BACKUP UPDATE_CHANNEL USB_ASK KLIB_BIND PAGE_KEYS_MAP PAGE_KEYS_SWAP; do eval "echo $k=\${GLOB_$k:-\$$k}"; done; echo "PAGE_KEYS_HW=$([ -n "$PAGE_KEYS" ] && echo 1 || echo 0)"; echo "ACCEL_HW=$(if [ "${ACCEL_HW:-0}" = 1 ] || [ "${HAS_ACCEL:-0}" = 1 ] || [ -n "$(type input_find_accel >/dev/null 2>&1 && input_find_accel)" ]; then echo 1; else echo 0; fi)"; } > "$sp_t" \
        && printf 'SYSTEM_FONT=%s\nSYSTEM_FONT_LIVE=%s\n' "$SYSTEM_FONT" "$(cat $W/sysfont/android 2>/dev/null)" >> "$sp_t" \
        && mv -f "$sp_t" $X/settings \
        || rm -f "$sp_t"
    type ub_mirror >/dev/null 2>&1 && ub_mirror      # 安装器读的副本（backup.sh）
    mkdir -p /mnt/base-us/veradroid/state 2>/dev/null
    if [ "${STORAGE_AUTO:-1}" = 0 ]; then echo 0; else echo 1; fi > /mnt/base-us/veradroid/state/storage.auto 2>/dev/null
    return 0
}
# 桌面写了 ctl/settings.new（KEY=value 行）：只接受已知的键和简单的值，合并进 settings.conf，立即生效的推给显示桥
settings_apply() {
    # 先把文件挪走再读：看门狗和命令监听会同时调到这里（桌面发 apply 的同时看门狗看到 settings.new），
    # 以前两个一起读同一个文件，一个读完删掉，另一个满屏 "sed: settings.new: No such file"，那次设置可能没存上（用户诊断反馈）
    if type _vd_uniq >/dev/null 2>&1; then _vd_uniq sa_u; else sa_u="$$.$(cut -d' ' -f1 /proc/uptime 2>/dev/null | tr -d .)"; fi
    sfile=$W/settings.apply.$sa_u
    mv -f $X/home/settings.new "$sfile" 2>/dev/null || mv -f $X/ctl/settings.new "$sfile" 2>/dev/null || return 0
    if [ -s "$sfile" ]; then
        sa_raw=" $(tr '\n' ' ' < "$sfile") "
        : > "$sfile.upd"
        for k in KFB_CONTRAST KFB_DITHER KFB_FLASH KFB_INVERT KFB_LIGHTF KFB_DARKEN KFB_MODE KFB_SETTLE KFB_HOLD KFB_SMOOTH KFB_NEWWIN KFB_HWC KFB_HZ KFB_DIM KFB_ANIM_MODE KFB_ANIM_DIR KFB_ANIM_STEPS KFB_ANIM_MIN KFB_GESTURES KFB_ROTATE KFB_AUTO_ROTATE RETURN_MODE LOWMEM KINDLE_UI DNS_MODE G_TL G_TR G_BL G_BR G_EDGE_BACK G_EDGE_PANEL G_TWO_TAP G_TWO_LONG G_TWO_BACK G_TWO_SLIDE G_EDGE_SENS STORAGE_AUTO G_BACK_EXCLUDE G_EDGE_THIRDS G_EB_L G_EB_M G_EB_R G_EB_HOLD G_EB_HOLD_MS G_TWO_TAP_ACT G_TWO_LONG_ACT G_TAP G_TAP_KEY WIFI_PS WIFI_IDLE_OFF_MIN WIFI_IDLE_BPS WIFI_NONET_OFF_MIN KSM NET_OFFLINE_SYNC BG_RESTRICT CPU_GOV APP_COMPILE NET_CHECK_S LOGD_IDLE_STOP WIFI_SAVER_OFF KINDLE_SLIM TIME_12_24 TZ_OVERRIDE BG_FREEZE SAVER_EXIT_H KFB_SAVER_TRANS GESTURE_HINT BOOST_MS BOOST_KHZ SCROLL_PX PASS_PX KFB_SCROLLDELAY KFB_SCROLLSTYLE KFB_SCROLLWFM KFB_TELBLOCK FAST_DRAG USB_ASK KLIB_BIND PAGE_KEYS_MAP PAGE_KEYS_SWAP; do
            case "$sa_raw" in *" $k="*) ;; *) continue ;; esac
            v=$(sed -n "s/^$k=//p" "$sfile" | tail -1)
            [ -n "$v" ] || continue
            case "$v" in *[!0-9A-Za-z._,]*) continue ;; esac
            case "$k=$v" in
                LOWMEM=auto|LOWMEM=on|LOWMEM=off|LOWMEM=default) ;; LOWMEM=*) continue ;;
                KINDLE_UI=auto|KINDLE_UI=keep|KINDLE_UI=freeze|KINDLE_UI=stop|KINDLE_UI=default) ;; KINDLE_UI=*) continue ;;
                GESTURE_HINT=all|GESTURE_HINT=stuck|GESTURE_HINT=off|GESTURE_HINT=default) ;; GESTURE_HINT=*) continue ;;
                PAGE_KEYS_MAP=volume|PAGE_KEYS_MAP=page|PAGE_KEYS_MAP=dpad|PAGE_KEYS_MAP=default) ;; PAGE_KEYS_MAP=*) continue ;;
                PAGE_KEYS_SWAP=0|PAGE_KEYS_SWAP=1|PAGE_KEYS_SWAP=default) ;; PAGE_KEYS_SWAP=*) continue ;;
                KLIB_BIND=0|KLIB_BIND=ro|KLIB_BIND=1|KLIB_BIND=default) ;; KLIB_BIND=*) continue ;;
                BG_FREEZE=0|BG_FREEZE=1|BG_FREEZE=default) ;; BG_FREEZE=*) continue ;;
                KFB_SAVER_TRANS=0|KFB_SAVER_TRANS=1|KFB_SAVER_TRANS=default) ;; KFB_SAVER_TRANS=*) continue ;;
                KFB_AUTO_ROTATE=0|KFB_AUTO_ROTATE=1|KFB_AUTO_ROTATE=default) ;; KFB_AUTO_ROTATE=*) continue ;;
                KSM=auto|KSM=on|KSM=off|KSM=default) ;; KSM=*) continue ;;
                NET_OFFLINE_SYNC=0|NET_OFFLINE_SYNC=1|NET_OFFLINE_SYNC=default) ;; NET_OFFLINE_SYNC=*) continue ;;
                LOGD_IDLE_STOP=0|LOGD_IDLE_STOP=1|LOGD_IDLE_STOP=default) ;; LOGD_IDLE_STOP=*) continue ;;
                WIFI_SAVER_OFF=0|WIFI_SAVER_OFF=1|WIFI_SAVER_OFF=default) ;; WIFI_SAVER_OFF=*) continue ;;
                KFB_TELBLOCK=0|KFB_TELBLOCK=1|KFB_TELBLOCK=default) ;; KFB_TELBLOCK=*) continue ;;
                KINDLE_SLIM=0|KINDLE_SLIM=1|KINDLE_SLIM=default) ;; KINDLE_SLIM=*) continue ;;
                BG_RESTRICT=0|BG_RESTRICT=1|BG_RESTRICT=default) ;; BG_RESTRICT=*) continue ;;
                CPU_GOV=auto|CPU_GOV=stock|CPU_GOV=schedutil|CPU_GOV=ondemand|CPU_GOV=interactive|CPU_GOV=conservative|CPU_GOV=powersave|CPU_GOV=default) ;; CPU_GOV=*) continue ;;
                BOOST_KHZ=auto|BOOST_KHZ=default) ;; BOOST_KHZ=*[!0-9]*) continue ;;
                WIFI_IDLE_OFF_MIN=default|WIFI_NONET_OFF_MIN=default|WIFI_IDLE_BPS=default|NET_CHECK_S=default) ;;
                WIFI_IDLE_OFF_MIN=*[!0-9]*|WIFI_NONET_OFF_MIN=*[!0-9]*|WIFI_IDLE_BPS=*[!0-9]*|NET_CHECK_S=*[!0-9]*) continue ;;
            esac
            printf '%s=%s\n' "$k" "$v" >> "$sfile.upd"
        done
        if [ -s "$sfile.upd" ]; then
            if { { grep -q '^KFB_MODE=' "$sfile.upd" && ! grep -q '^KFB_MODE=default$' "$sfile.upd"; } ||
                 { grep -q '^KFB_SETTLE=' "$sfile.upd" && ! grep -q '^KFB_SETTLE=default$' "$sfile.upd"; }; } &&
               ! grep -q '^KFB_SMOOTH=' "$sfile.upd"; then
                printf 'KFB_SMOOTH=0\n' >> "$sfile.upd"
            fi
            # KEY=default：删掉用户的设置，回到默认值（机型默认 / models/<id>.conf / settings_defaults）——桌面“恢复默认设置”用
            # 纯 POSIX + 同文件系统临时文件原子替换（避免老固件 BusyBox awk 兼容性差异与跨分区 mv 静默失败）
            sa_lk=0
            type vd_file_lock >/dev/null 2>&1 && vd_file_lock "$SYS/settings.conf" && sa_lk=1
            touch "$SYS/settings.conf" 2>/dev/null
            sa_tmp="$SYS/.settings.conf.tmp.$sa_u"
            # 复制没成 / 写到一半没空间了就放弃这次保存：以前复制失败当成空文件继续，最后用只有这几个键的新文件盖掉 settings.conf（丢掉所有设置）
            sa_ok=1
            sa_in=$(awk 'END { print NR + 0 }' "$SYS/settings.conf" 2>/dev/null)
            awk '{ print }' "$SYS/settings.conf" > "$sa_tmp" 2>/dev/null &&
                [ "$(wc -l < "$sa_tmp" 2>/dev/null | tr -d ' ')" = "$sa_in" ] || sa_ok=0
            while [ "$sa_ok" = 1 ] && IFS='=' read -r sa_k sa_v; do
                [ -n "$sa_k" ] || continue
                sa_exp=$(awk -v k="$sa_k" 'index($0, k "=") != 1 { n++ } END { print n + 0 }' "$sa_tmp" 2>/dev/null)
                [ "$sa_v" = default ] || sa_exp=$((sa_exp + 1))
                grep -v "^${sa_k}=" "$sa_tmp" > "$sa_tmp.n" 2>/dev/null
                [ $? -le 1 ] || { sa_ok=0; break; }
                [ "$sa_v" = default ] || printf '%s=%s\n' "$sa_k" "$sa_v" >> "$sa_tmp.n" 2>/dev/null || { sa_ok=0; break; }
                [ "$(wc -l < "$sa_tmp.n" 2>/dev/null | tr -d ' ')" = "$sa_exp" ] || { sa_ok=0; break; }
                mv -f "$sa_tmp.n" "$sa_tmp" || { sa_ok=0; break; }
            done < "$sfile.upd"
            if [ "$sa_ok" = 1 ] && mv -f "$sa_tmp" "$SYS/settings.conf"; then :
            else rm -f "$sa_tmp" "$sa_tmp.n"; t "settings: failed to update $SYS/settings.conf"; fi
            [ "$sa_lk" = 1 ] && vd_file_unlock "$SYS/settings.conf"
        fi
    fi
    # 系统字体：值是路径（有 /、-、空格、中文），不走上面那条只认 [0-9A-Za-z._,] 的规则。只收三个字体目录里的文件（sysfont_host），
    # 不收引号、$、`、\；带单引号写进 settings.conf（root 会 source 它）。default / none = 删掉（原样字体）。重启 Android 生效。
    if grep -q '^SYSTEM_FONT=' "$sfile"; then
        v=$(sed -n 's/^SYSTEM_FONT=//p' "$sfile" | tail -1)
        case "$v" in
            ''|default|none) v= ;;
            *[\'\"\$\`\\]*) v=bad ;;
            *) sysfont_host "$v" >/dev/null || v=bad ;;
        esac
        if [ "$v" != bad ]; then
            if [ -n "$v" ]; then vd_conf_set $SYS/settings.conf SYSTEM_FONT "'$v'"; else vd_conf_set $SYS/settings.conf SYSTEM_FONT; fi \
                || t "settings: could not save SYSTEM_FONT (disk full?), settings.conf left as it was"
            rm -f $SYS/sysfont.bad $SYS/sysfont.try      # 用户重新选过：之前“开不了机”的记录作废
            t "settings: SYSTEM_FONT=${v:-stock} (restart Android to apply)"
        else
            t "settings: SYSTEM_FONT rejected"
        fi
    fi
    sa_dns_ch=0; sa_flash_ch=0; sa_anim_ch=0; sa_bgr_ch=0; sa_cgov_ch=0; sa_logd_ch=0
    grep -q '^DNS_MODE=' "$sfile.upd" 2>/dev/null && sa_dns_ch=1
    grep -qE '^KFB_(FLASH|SMOOTH|CONTRAST|LIGHTF|DARKEN|MODE)=' "$sfile.upd" 2>/dev/null && sa_flash_ch=1
    grep -q '^KFB_ANIM_MODE=' "$sfile.upd" 2>/dev/null && sa_anim_ch=1
    grep -q '^BG_RESTRICT=' "$sfile.upd" 2>/dev/null && sa_bgr_ch=1
    grep -q '^CPU_GOV=' "$sfile.upd" 2>/dev/null && sa_cgov_ch=1
    grep -q '^LOGD_IDLE_STOP=' "$sfile.upd" 2>/dev/null && sa_logd_ch=1
    rm -f "$sfile" "$sfile.upd" "$sfile.conf"
    if { [ "$sa_flash_ch" = 1 ] || [ "$sa_anim_ch" = 1 ]; } && type appprof_fg >/dev/null 2>&1; then
        sa_pkg=$(cat $W/appprof.pkg 2>/dev/null)
        if [ -n "$sa_pkg" ]; then
            rm -f $W/appprof.pkg
            appprof_fg "$sa_pkg"
        fi
    fi
    pk_before=$PAGE_KEYS_MAP
    pks_before=$PAGE_KEYS_SWAP
    dns_before=$DNS_MODE; bgr_before=$BG_RESTRICT; cgov_before=$CPU_GOV; logd_before=$LOGD_IDLE_STOP
    settings_load
    settings_publish
    # 手势开关：输入程序每次触摸前看这个标记文件（先写手势，不被 ndc / 显示桥阻塞）
    if [ "$KFB_GESTURES" = 0 ]; then touch $W/nogestures; else rm -f $W/nogestures; fi
    gestures_write
    type ktch_boost_sync >/dev/null 2>&1 && ktch_boost_sync
    # 实体翻页键发成什么键/是否对调（memory.sh）：改了就重写键位表，让 Android 重新打开这个设备（立即生效）
    if [ "$PAGE_KEYS_MAP" != "$pk_before" ] || [ "$PAGE_KEYS_SWAP" != "$pks_before" ]; then
        type page_keys_apply >/dev/null 2>&1 && page_keys_apply
    fi
    # ANIM 必须先于 SET：显示桥收到 SET 会立刻重绘，若 ANIM 在后面，这次重绘仍用旧步数，
    # 下一条 P/D 又可能先碰到旧缓冲，导致“设置里选了 6 步，日志还是 12”。
    # 拼装单次原子批量写入 FIFO（减少重复 fork）
    _sa_anim="ANIM $KFB_ANIM_MODE $KFB_ANIM_DIR $KFB_ANIM_STEPS $KFB_ANIM_MIN"
    [ "$(cat $W/appprof.pkg 2>/dev/null)" = home ] && _sa_anim="ANIM 0"
    _sa_buf=$(printf '%s\nSET %s %s %s %s %s %s %s %s\nHOLD %s\n%s' \
        "$_sa_anim" \
        "$KFB_CONTRAST" "$KFB_DITHER" "$KFB_FLASH" "$KFB_INVERT" "$KFB_MODE" "$KFB_SETTLE" "${KFB_LIGHTF:-0}" "${KFB_DARKEN:-0}" \
        "${KFB_HOLD:-70}" "$(epd_scroll_lines)")
    epd_send_batch "$_sa_buf"
    if [ "${KFB_TELBLOCK:-1}" = 0 ]; then touch $X/notelblock; else rm -f $X/notelblock; fi
    # 仅 DNS_MODE 改动时才进容器跑 ndc（避免每次改显示/手势都阻塞命令循环 1–3 秒）
    if [ "$sa_dns_ch" = 1 ] || [ "$DNS_MODE" != "$dns_before" ]; then dns_apply; fi
    # 新键（docs/host-settings.md）：立即生效的部分
    type wifi_ps_tick >/dev/null 2>&1 && [ ! -f $W/frozen ] && wifi_ps_tick
    [ "${WIFI_IDLE_OFF_MIN:-0}" = 0 ] && [ ! -f $W/frozen ] && type wifi_idle_wake >/dev/null 2>&1 && wifi_idle_wake
    [ "${WIFI_SAVER_OFF:-1}" = 0 ] && rm -f $W/wifi.saveroff
    [ "${WIFI_NONET_OFF_MIN:-0}" = 0 ] && rm -f $W/wifi.nonet $W/wifi.nonet.chk
    type time_format_apply >/dev/null 2>&1 && alive $W/pid && time_format_apply
    type tz_sync_live >/dev/null 2>&1 && alive $W/pid && tz_sync_live      # 手动改了时区：马上告诉 Android
    [ "$APP_COMPILE" = off ] && rm -f $W/compile.queue
    [ "${BG_FREEZE:-0}" != 1 ] && type bg_thaw_all >/dev/null 2>&1 && bg_thaw_all
    if [ ! -f $W/frozen ] && [ ! -f $W/saver_frozen ] && [ ! -f $W/idlefz ]; then
        if [ "$sa_cgov_ch" = 1 ] || [ "$CPU_GOV" != "$cgov_before" ]; then
            type cpu_gov_run_apply >/dev/null 2>&1 && cpu_gov_run_apply
        fi
        if { [ "$sa_bgr_ch" = 1 ] || [ "$BG_RESTRICT" != "$bgr_before" ]; } && alive $W/pid; then
            type bg_restrict_apply >/dev/null 2>&1 && ( bg_restrict_apply ) </dev/null >>$LOG 2>&1 &
        fi
        if { [ "$sa_logd_ch" = 1 ] || [ "$LOGD_IDLE_STOP" != "$logd_before" ]; } && alive $W/pid; then
            type logd_idle_sync >/dev/null 2>&1 && logd_idle_sync
        fi
    fi
    t "settings applied: contrast=$KFB_CONTRAST dither=$KFB_DITHER flash=$KFB_FLASH invert=$KFB_INVERT lightf=${KFB_LIGHTF:-0} darken=${KFB_DARKEN:-0}"
    rotate_apply      # 旋转变了才有动作（cmd.sh）
}


# 可选 DNS：Android 的 netd 里把当前活跃网络（动态解析 netId，回退 100）的解析器换掉；不碰 Kindle 的 /etc/resolv.conf。
# auto = slirp 给的 10.168.77.3；其余是公共 DNS。兼容旧版方块设置写过的 ali / dnspod 别名。
dns_apply() {
    [ -f $W/frozen ] || [ -f $W/saver_frozen ] || [ -f $W/idlefz ] && return 0
    case "$DNS_MODE" in
        aliyun|ali)     d1=223.5.5.5; d2=223.6.6.6 ;;
        tencent|dnspod) d1=119.29.29.29; d2=182.254.116.116 ;;
        google)         d1=8.8.8.8; d2=8.8.4.4 ;;
        *)              d1=10.168.77.3; d2= ;;
    esac
    # hostnet（chroot，共用 Kindle 网络）没有 slirp，10.168.77.3 不存在：auto 时用写给系统的那份 DNS（ANDROID_DNS + Kindle 的）
    case "$DNS_MODE" in
        aliyun|ali|tencent|dnspod|google) ;;
        *)
            if [ -s $X/hostnet ]; then
                d1=$(sed -n "s/^dns=//p" $X/hostnet | sed -n 1p); d2=$(sed -n "s/^dns=//p" $X/hostnet | sed -n 2p)
                [ -n "$d1" ] || return 0
            fi ;;
    esac
    pid=$(cat $W/pid 2>/dev/null)   # 以前读 $X/pid（从来没人写），DNS 选择一直没生效
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null || return 0
    P=$pid
    nid=$(vd_timeout 15 $(vd_in) /system/bin/sh -c "
        export ANDROID_DATA=/data ANDROID_ROOT=/system PATH=/system/bin
        nid=\$(dumpsys connectivity 2>/dev/null | sed -n 's/.*Active default network: *\([0-9][0-9]*\).*/\1/p' | head -n 1)
        [ -n \"\$nid\" ] || nid=\$(dumpsys connectivity 2>/dev/null | sed -n '/NetworkAgentInfo.* - \([0-9][0-9]*\)/s/.* - \([0-9][0-9]*\).*/\1/p' | tail -n 1)
        if [ -z \"\$nid\" ] && [ -r /data/misc/net/rt_tables ]; then
            while read -r tn nm _; do
                case \"\$nm\" in eth0|wlan0|mlan0)
                    case \"\$tn\" in *[!0-9]*|'') ;; *) [ \"\$tn\" -ge 1100 ] && { nid=\$((tn - 1000)); break; } ;; esac ;;
                esac
            done < /data/misc/net/rt_tables
        fi
        case \"\$nid\" in ''|*[!0-9]*) nid=100 ;; esac
        ndc resolver setnetdns \"\$nid\" '' $d1 $d2 >/dev/null 2>&1
        echo \"\$nid\"
    " 2>/dev/null | tr -d '\r\n')
    t "dns $DNS_MODE ($d1 $d2, netId=${nid:-100})"
}

# 触摸滚动的几条（显示桥 SCROLLDELAY / SCROLLSTYLE / SCROLLWFM 等，docs/legacy-perf.md）。appprof.sh 切换应用时也发
# （那份文件三个宿主相同：它看到 epd_scroll_lines 才发）。display/epd.c SCROLLWFM 只认 0/1，兼容旧设置里的 a2/du。
epd_send_batch() {
    [ -p $X/epd.fifo ] && alive $W/epd.pid || return 1
    vd_timeout 3 sh -c 'printf "%s\n" "$1" > "$2"' sh "$1" "$X/epd.fifo"
}
epd_scroll_lines() {
    case "${KFB_SCROLLWFM:-0}" in 1|a2) _sw=1 ;; *) _sw=0 ;; esac
    echo "SCROLLDELAY ${KFB_SCROLLDELAY:-500}"; echo "SCROLLSTYLE ${KFB_SCROLLSTYLE:-1}"; echo "SCROLLWFM $_sw"
    echo "MONO ${KFB_MONO:-0}"; echo "MAXDEFER ${KFB_MAXDEFER:-1200}"; echo "FLIPINPUT ${KFB_FLIPINPUT:-2000}"
}
epd_send_scroll() {
    epd_send_batch "$(epd_scroll_lines)" || return 0
}

# 每个手势的开关写给 veradroid-input（--gconf）：它在每次触摸开始时看文件有没有变，变了就重读，立即生效
_gw_boost_khz() {
    case "${BOOST_KHZ:-auto}" in
        auto) ;;
        ''|*[!0-9]*) echo 0; return 0 ;;
        *) echo "$BOOST_KHZ"; return 0 ;;
    esac
    _gb_sys=${CPU_SYS_DIR:-${CPUFREQ_ROOT:-/sys/devices/system/cpu}}
    _gb_ncpu=0
    for _gb_c in "$_gb_sys"/cpu[0-9]*; do
        [ -d "$_gb_c" ] || continue
        case "${_gb_c##*/cpu}" in ''|*[!0-9]*) continue ;; esac
        _gb_ncpu=$((_gb_ncpu + 1))
    done
    if [ "$_gb_ncpu" -eq 0 ] && [ -r /proc/cpuinfo ]; then
        while read -r _gb_k _; do
            [ "$_gb_k" = processor ] && _gb_ncpu=$((_gb_ncpu + 1))
        done < /proc/cpuinfo 2>/dev/null
    fi
    [ "$_gb_ncpu" -ge 2 ] 2>/dev/null || { echo 0; return 0; }
    _gb_dir=${CPUFREQ_SYS:-$_gb_sys/cpu0/cpufreq}
    [ -r "$_gb_dir/scaling_available_frequencies" ] || _gb_dir=/sys/devices/system/cpu/cpufreq/policy0
    _gb_max=
    if [ -r "$_gb_dir/cpuinfo_max_freq" ]; then read -r _gb_max < "$_gb_dir/cpuinfo_max_freq" 2>/dev/null
    elif [ -r "$_gb_dir/scaling_max_freq" ]; then read -r _gb_max < "$_gb_dir/scaling_max_freq" 2>/dev/null; fi
    case "$_gb_max" in ''|*[!0-9]*) echo 0; return 0 ;; esac
    [ "$_gb_max" -le 1500000 ] 2>/dev/null && { echo 0; return 0; }
    _gb_cap=$((_gb_max * 75 / 100))
    _gb_best=0
    if [ -r "$_gb_dir/scaling_available_frequencies" ]; then
        for _gb_f in $(cat "$_gb_dir/scaling_available_frequencies" 2>/dev/null); do
            case "$_gb_f" in ''|*[!0-9]*) continue ;; esac
            [ "$_gb_f" -le "$_gb_cap" ] && [ "$_gb_f" -gt "$_gb_best" ] && _gb_best=$_gb_f
        done
    fi
    [ "$_gb_best" -gt 0 ] && echo "$_gb_best" || echo "$_gb_cap"
}
gestures_write() {
    eb=${G_EDGE_BACK:-1}; [ "${KFB_EDGE_BACK:-1}" = 0 ] && eb=0   # 旧设置 KFB_EDGE_BACK=0 仍然有效
    if type _vd_uniq >/dev/null 2>&1; then _vd_uniq gw_u; else gw_u="$$"; fi
    gw_t="$W/gestures.tmp.$gw_u"
    { echo "G_EDGE_BACK=$eb"; echo "G_EDGE_PANEL=${G_EDGE_PANEL:-1}"; echo "G_TWO_TAP=${G_TWO_TAP:-1}"; echo "G_TWO_LONG=${G_TWO_LONG:-1}"
      echo "G_TWO_BACK=${G_TWO_BACK:-1}"; echo "G_TWO_SLIDE=${G_TWO_SLIDE:-1}"; echo "G_EDGE_SENS=${G_EDGE_SENS:-1}"; echo "G_BACK_EXCLUDE=${G_BACK_EXCLUDE:-none}"
      echo "G_TAP=${G_TAP:-1}"; echo "G_TAP_KEY=${G_TAP_KEY:-voldown}"
      echo "G_EDGE_THIRDS=${G_EDGE_THIRDS:-1}"; echo "G_EB_L=${G_EB_L:-appopt}"; echo "G_EB_M=${G_EB_M:-home}"; echo "G_EB_R=${G_EB_R:-back}"
      echo "G_EB_HOLD=${G_EB_HOLD:-switch}"; echo "G_EB_HOLD_MS=${G_EB_HOLD_MS:-500}"
      cs=; for c in TL:tl TR:tr BL:bl BR:br; do eval "a=\${G_${c%%:*}:-none}"; [ "$a" = none ] || cs="$cs${cs:+,}${c#*:}"; done
      # 触摸加速和拖动信号（SCROLL 1 / 0 给显示桥的触摸滚动方式；KFB_SCROLLDELAY=0 时显示桥自己不理）
      _pp=${PASS_PX:-12}; [ "${FAST_DRAG:-1}" = 0 ] && _pp=0
      echo "BOOST_MS=${BOOST_MS:-150}"; echo "BOOST_KHZ=$(_gw_boost_khz)"; echo "SCROLL_PX=${SCROLL_PX:-20}"; echo "PASS_PX=$_pp"; echo "FAST_DRAG=${FAST_DRAG:-1}"
      echo "G_HINT=$([ "${GESTURE_HINT:-all}" = all ] && echo 1 || echo 0)"
      echo "G_CORNERS=${cs:-none}"   # 只有配了动作的角才算手势，别的角的长按照样给 Android
      echo "ROTATE=$(rot_deg)"; echo "AUTO_ROTATE=${KFB_AUTO_ROTATE:-1}"; echo "PT_MAP=${PAGE_KEYS_MAP:-volume}"; echo "PT_SWAP=${PAGE_KEYS_SWAP:-0}"; } > "$gw_t" \
        && mv -f "$gw_t" $W/gestures \
        || rm -f "$gw_t"
}

# 一次性迁移（fix/legacy-field-1126）：2026-11-23 起开箱引导的“小白模式”（UiMode.setExpert，834989c3）往 settings.conf 写了
# SAVER_EXIT_H=8（锁屏 8 小时后醒来直接退回 Kindle）。宿主默认一直是 0；引导写的这一行让隔夜醒来变成“退出 Android、重启 Kindle
# 界面一两分钟”，PW4 用户以为死机。引导现在不再写它；已经写进去的只认引导的痕迹才删：
# 引导一次发 KFB_SMOOTH / KFB_CONTRAST / KFB_LIGHTF / KFB_DARKEN / KFB_FLASH / （IDLE_FREEZE）/ SAVER_EXIT_H，settings_apply 按键表顺序
# 逐个删旧行、追加到文件末尾（真跑 834989c3 的 settings_apply 核对过），所以文件里是连着的 KFB_CONTRAST=1.3、KFB_FLASH=6、
# KFB_LIGHTF=0、KFB_DARKEN=0、KFB_SMOOTH=2、（引导还写了 IDLE_FREEZE=30 / 后来是 0，可能在这里）、SAVER_EXIT_H=8。不依赖 IDLE_FREEZE 迁移先跑。用户之后在 设置 → 省电 里自己选过这一项（任何值），这一行会被挪到末尾、不再紧跟在这一块后面——
# 不动；之后单独改过这五项显示设置中的任何一项也不动（宁可漏删）。只删 SAVER_EXIT_H=8 这一行，别的不碰。做过一次留标记。
settings_migrate_saverexit() {
    [ -n "$SYS" ] && [ -f "$SYS/settings.conf" ] && [ ! -f "$SYS/.migr-saverexit1126" ] || return 0
    sx_k=$(awk '{ l[NR] = $0 } END {
            for (i = 6; i <= NR; i++) {
                if (l[i] != "SAVER_EXIT_H=8") continue
                j = i - 1; if (l[j] == "IDLE_FREEZE=30" || l[j] == "IDLE_FREEZE=0") j--   # 引导写的 IDLE_FREEZE（30 或后来的 0）可能夹在中间
                if (j >= 5 && l[j] == "KFB_SMOOTH=2" && l[j-1] == "KFB_DARKEN=0" && l[j-2] == "KFB_LIGHTF=0" && l[j-3] == "KFB_FLASH=6" && l[j-4] == "KFB_CONTRAST=1.3") { print i; exit }
            } }' "$SYS/settings.conf" 2>/dev/null)
    if [ -n "$sx_k" ]; then
        sx_n=$(awk -v k="$sx_k" 'NR != k { n++ } END { print n + 0 }' "$SYS/settings.conf" 2>/dev/null)
        if awk -v k="$sx_k" 'NR != k' "$SYS/settings.conf" > "$SYS/settings.conf.msx" 2>/dev/null &&
            [ "$(wc -l < "$SYS/settings.conf.msx" 2>/dev/null | tr -d ' ')" = "$sx_n" ] &&
            mv -f "$SYS/settings.conf.msx" "$SYS/settings.conf"; then
            type t >/dev/null 2>&1 && t "settings: SAVER_EXIT_H=8 written by the setup wizard removed once (back to the default 0)"
        else
            rm -f "$SYS/settings.conf.msx"
            return 0
        fi
    fi
    : > "$SYS/.migr-saverexit1126" 2>/dev/null
    return 0
}
