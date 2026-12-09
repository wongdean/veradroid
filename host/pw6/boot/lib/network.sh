# SPDX-License-Identifier: GPL-3.0-or-later
# 网络：Kindle 内核没有 veth，容器有自己的 net 命名空间，用 slirp4netns（用户态 NAT，官方静态二进制）经 /dev/net/tun
# 在里面造 eth0。容器内网段刻意避开常见的 10.0.2.0/24、198.18/15（Clash）、100.64/10（Tailscale）、172.17（Docker）、10.233（K8s）。
# 系统里的 Wi-Fi 是假的：真正的 Wi-Fi 连接由 Kindle 管，系统只看到一块 eth0。
NET=10.168.77
SLIRP=$VD/bin/slirp4netns

net_setup() {
    # DNS：ANDROID_DNS 在前，Kindle 当前的在后。只在 slirp 自己的 mount 命名空间里 bind，不动 Kindle 的 /etc
    { for d in $ANDROID_DNS; do echo "nameserver $d"; done
      grep '^nameserver' "$(readlink -f /etc/resolv.conf)" 2>/dev/null; } > $W/resolv.conf
    # Wi-Fi 省电模式保持开着（电池优先）：仅在 WIFI_PS=off 或传书/下载（wifi_ps_tick）时关闭，避免离线/轻度阅读白耗电
    [ "${WIFI_PS:-auto}" = off ] && wifi_ps_off
    return 0
}

# Wi-Fi 省电。设置 WIFI_PS：
#   on   = 一直保持 Kindle 自己的省电模式（省电，下载慢）
#   off  = Android 运行期间关掉省电（下载快、耗电多）；回到 Kindle / 屏保 / 停止时恢复
#   auto = 平时保持省电；传书开着（端口转发在）或 Wi-Fi 上正在大量收数据（下载、同步书）时临时关掉，
#          闲下来 1 分钟后恢复。判断只读 /sys 里网卡的收包字节数，看门狗每一轮（20 秒）看一次。
# 只恢复我们自己关掉的（$W/wifi.ps 标记）：用户或 Kindle 本来就关着省电时不去动它。
wifi_dev() {
    _wd=$(awk '$2=="00000000" && $1!="lo" {print $1; exit}' /proc/net/route 2>/dev/null)
    [ -n "$_wd" ] && [ -d "/sys/class/net/$_wd" ] && { echo "$_wd"; return 0; }
    for d in wlan0 mlan0 eth0; do [ -d /sys/class/net/$d ] && { echo $d; return 0; }; done
    echo wlan0
}
wifi_ps_state() { # 输出 on / off / 空（读不到）
    d=$(wifi_dev)
    if command -v iw >/dev/null 2>&1; then
        s=$(iw dev $d get power_save 2>/dev/null | sed -n 's/.*[Pp]ower save: *\(o[nf]*\).*/\1/p')
        [ -n "$s" ] && { echo $s; return 0; }
    fi
    iwconfig $d 2>/dev/null | sed -n 's/.*Power Management:\(o[nf]*\).*/\1/p'
}
wifi_ps_set() { # on|off
    d=$(wifi_dev)
    if command -v iw >/dev/null 2>&1 && iw dev $d set power_save $1 2>/dev/null; then return 0; fi
    iwconfig $d power $1 2>/dev/null
}
# 运行期间关 Wi-Fi 省电（回到 Kindle 时 stop.sh / do_exit 恢复）
wifi_ps_off() {
    [ -f $W/wifi.ps ] && return 0
    [ "$(wifi_ps_state)" = on ] && wifi_ps_set off && touch $W/wifi.ps && t "wifi: power saving off (${WIFI_PS:-auto})"
    return 0
}
wifi_ps_restore() { [ -f $W/wifi.ps ] && { wifi_ps_set on || [ "$(wifi_ps_state)" = on ]; } && rm -f $W/wifi.ps && t "wifi: power saving restored"; return 0; }
# 看门狗每轮调一次（冻结 / 屏保时不调，那时已经恢复）
wifi_ps_tick() {
    case "${WIFI_PS:-auto}" in
        on)  wifi_ps_restore ;;
        off) wifi_ps_off ;;
        *)
            # 看门狗每轮都跑：uptime / 计数 / 上次的值用 read 读，不再开 cut / cat 子进程（GitHub #30）
            d=$(wifi_dev)
            _os=; [ -r /sys/class/net/$d/operstate ] && read -r _os < /sys/class/net/$d/operstate
            [ "$_os" = up ] || return 0
            read -r now _ < /proc/uptime; now=${now%%.*}
            rx=; [ -r /sys/class/net/$d/statistics/rx_bytes ] && read -r rx < /sys/class/net/$d/statistics/rx_bytes
            case "$rx" in ''|*[!0-9]*) rx=0 ;; esac
            pt=; prx=; [ -r $W/wifi.rx ] && read -r pt prx _ < $W/wifi.rx
            prx=${prx:-$rx}; pt=${pt:-$now}
            echo "$now $rx" > $W/wifi.rx
            busy=
            [ -f $W/fwd.id ] && busy=fwd                                  # 传书网页开着
            if [ -f $W/dl.active ]; then
                dl_t=$(cat $W/dl.active 2>/dev/null)
                case "$dl_t" in
                    ''|*[!0-9]*)
                        dl_m=$(stat -c %Y $W/dl.active 2>/dev/null || echo 0)
                        set -- $(cat $W/wifi.dl 2>/dev/null)
                        if [ "$1" = "$dl_m" ] && [ -n "$2" ]; then dl_t=$2
                        else dl_t=$now; echo "$dl_m $now" > $W/wifi.dl; fi ;;
                esac
                [ $((now - dl_t)) -ge 0 ] && [ $((now - dl_t)) -lt 35 ] && busy=dl   # 商店/字体/OTA 弱网下载期间关 Wi-Fi 省电（/proc/uptime 单调秒）
            fi
            dt=$((now - pt)); [ $dt -gt 0 ] && [ $(( (rx - prx) / dt )) -ge ${WIFI_BUSY_BPS:-65536} ] && busy=rx   # ≥ 64 KB/s 下载/同步时临时关省电，避免后台心跳误唤醒射频
            if [ -n "$busy" ]; then echo $now > $W/wifi.busy; wifi_ps_off
            elif [ -f $W/wifi.ps ]; then
                wb=; [ -r $W/wifi.busy ] && read -r wb < $W/wifi.busy; case "$wb" in ''|*[!0-9]*) wb=0 ;; esac
                [ $((now - wb)) -ge 180 ] && wifi_ps_restore
            fi ;;
    esac
}

# 共用宿主网络（没有 net 命名空间的内核：3.0 的 PW2/PW3，4.9 的 KT6 5.17 等，走 chroot）：把 Kindle 现在的网卡、
# 地址、网关、DNS 写给系统（系统里的以太网服务直接用它注册一个已连接的网络，不跑 DHCP、不改网卡；见 VdHostNet.java）。
hostnet_write() {
    dev=$(ip route 2>/dev/null | awk '$1 == "default" { for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit } }')
    gw=$(ip route 2>/dev/null | awk '$1 == "default" { for (i = 1; i < NF; i++) if ($i == "via") { print $(i + 1); exit } }')
    [ -n "$dev" ] || dev=$(wifi_dev)
    addr=$(ip -4 addr show dev "$dev" 2>/dev/null | awk '$1 == "inet" { print $2; exit }')
    {
        echo "iface=$dev"
        [ -n "$addr" ] && echo "addr=$addr"
        [ -n "$gw" ] && echo "gw=$gw"
        for d in $ANDROID_DNS; do echo "dns=$d"; done
        # 只要 IPv4：以前的 [0-9.]* 把 IPv6 的 "240c::6666" 截成了 "240"（用户诊断 的 dns=240）
        sed -n 's/^nameserver[[:space:]]*\([0-9]\{1,3\}\.[0-9]\{1,3\}\.[0-9]\{1,3\}\.[0-9]\{1,3\}\)[[:space:]]*$/dns=\1/p' "$(readlink -f /etc/resolv.conf)" 2>/dev/null
    } > $X/hostnet
    chmod 644 $X/hostnet
    t "net: host network for android: $(tr '\n' ' ' < $X/hostnet)"
}

# 0.79–0.81 在 chroot 模式下跑的是没打补丁的 netd：它清掉了 Kindle 的策略路由（连 32766 main 都删了），只留自己的规则，
# 其中 32000 unreachable 会让带 netId 标记的连接全部不通。发现这种残留就恢复成 Linux 默认的规则（只删 10000–32000 段）。
hostnet_fix_rules() {
    for v in -4 -6; do
        ip $v rule 2>/dev/null | grep -qE '^(1[0-9]{4}|2[0-9]{4}|3[01][0-9]{3}|32000):' || continue
        ip $v rule 2>/dev/null | grep -q '^32766:' || ip $v rule add pref 32766 lookup main 2>/dev/null
        ip $v rule 2>/dev/null | grep -q '^32767:' || ip $v rule add pref 32767 lookup default 2>/dev/null
        for p in $(ip $v rule 2>/dev/null | sed -n 's/^\([0-9]*\):.*/\1/p'); do
            [ "$p" -ge 10000 ] && [ "$p" -le 32000 ] && ip $v rule del pref "$p" 2>/dev/null
        done
        t "net: removed stale netd ip $v rules from the Kindle"
    done
    return 0
}

net_start() {
    # chroot 模式（内核没有 net 命名空间）：Android 和 Kindle 共用网络，不起 slirp，改走 hostnet
    if [ "$(cat $W/mode 2>/dev/null)" = chroot ] || hostns; then hostnet_fix_rules; hostnet_write; return 0; fi
    [ -x "$SLIRP" ] || { t "net: $SLIRP missing, no network"; return 0; }
    rm -f $W/slirp.sock $W/slirp.log   # 旧日志也删：重启 slirp 时下面的等待会先读到上一个 slirp 的 "sent tapfd"（还没被截断），当成已经起来
    # 演示系统没有 DHCP 客户端，用 --configure 直接配好；真的 Android 自己 DHCP（slirp 发 .15）
    CONF=; [ -f $R/.demo ] && CONF=--configure
    target=$(readlink -f /etc/resolv.conf 2>/dev/null)
    [ -n "$target" ] && [ -e "$target" ] || target=/etc/resolv.conf
    unshare -m sh -c "{ mount --make-rprivate / 2>/dev/null || true; } &&
        { [ -n '$target' ] && [ -e '$target' ] && mount --bind $W/resolv.conf '$target' 2>/dev/null || true; } &&
        exec $SLIRP --mtu=1500 --cidr=$NET.0/24 $CONF --api-socket $W/slirp.sock $P eth0" > $W/slirp.log 2>&1 &
    echo $! > $W/slirp.pid
    # 每 0.1 秒看一次（以前 0.5 秒：平均白等 0.25 秒），最多仍是 10 秒
    i=0; while [ $i -lt 100 ] && ! grep -q 'sent tapfd' $W/slirp.log 2>/dev/null; do usleep 100000; i=$((i + 1)); done
    if grep -q 'sent tapfd' $W/slirp.log 2>/dev/null; then
        t "net: slirp4netns up: $(tail -1 $W/slirp.log 2>/dev/null)"
    else
        t "net: slirp4netns NOT up: $(tail -n 5 $W/slirp.log 2>/dev/null | tr '\n' ' ')"
    fi
}

# ---- 网络自愈（fix/1105-net-resume，2026-11-21 社区：KT6“待机一夜回来网络没了、一直转圈，退出再进才好”，
#      KT5“读着读着断网、下一章加载不出来，只能退出”；用户诊断：解冻后几分钟用户自己点了重启 / 退出再进）----
# 待机（1.03 起 Kindle 真的会休眠）、关 / 开 Wi-Fi、换网络时，Kindle 的 wlan0 会被拆掉重建、DHCP 重新拿地址 / DNS。
#  - chroot（hostnet，没有 net 命名空间的内核）：根因在 netd（pw5-516211 模拟器复现）：wlan0 一拆，netd 卡死在 clearTetheringRules
#    的死循环里、占满一个核，之后所有命令超时，Android 的网络再也注册不回来。修法是换上修好的 netd（netd_hostnet_fix），下面的检查兜底。
#  - 命名空间（slirp4netns）：slirp 自己的 DNS 只读启动时那份 resolv.conf（ANDROID_DNS + 当时的 Kindle DNS）；外面的地址变了以后
#    还开着的连接全是死的。
# 做法：解冻 / 屏保醒来 / Kindle 的网络变了（地址、网关、DNS、wlan0 重建）时，等 Kindle 自己连上，再从 Android 里面试一次
# “解析域名 + 连 80 端口”（Android 自己的解析器和路由，toybox nc）。不通而 Kindle 通：先刷新 slirp 的 DNS 再试，还不通就重启
# slirp（Android 的 eth0 重建、重新 DHCP，旧连接全部断开重连）；chroot 模式下 netd 卡死就结束它（init 会拉起来）。每一步记日志。
# 用着的时候（没冻结、没屏保）每 NET_CHECK_S 秒（默认 600，0 = 不查）也查一次；平时看门狗只比较几个 /sys、/proc 里的值，不发包。
NET_PROBE_HOSTS=${NET_PROBE_HOSTS:-"connect.rom.miui.com www.baidu.com www.qq.com cp.cloudflare.com"}   # 最后一个不在国内：国外 / 屏蔽了国内站的网络上，前三个全不通不等于没网（每个最多 12 秒）
# 纯 shell 零 fork 采集网络指纹：默认路由、接口索引/状态、本地 IPv4 与 DNS，命中缓存时跳过 ip/awk 子进程
_net_sig_fp() {
    [ -r "${NET_ROUTE_PROC:-/proc/net/route}" ] || return 1
    [ -r "${NET_RESOLV:-/etc/resolv.conf}" ] || return 1
    [ -r "${NET_FIB_PROC:-/proc/net/fib_trie}" ] || return 1
    _rf_rt=; _rf_dev=
    while read -r _nr_if _nr_dst _nr_gw _nr_fl _ || [ -n "$_nr_if" ]; do
        [ "$_nr_if" = Iface ] && continue
        [ "$_nr_dst" = 00000000 ] || continue
        _rf_rt="${_rf_rt}${_nr_if}:${_nr_gw}:${_nr_fl};"
        [ -n "$_rf_dev" ] || _rf_dev=$_nr_if
    done < "${NET_ROUTE_PROC:-/proc/net/route}" 2>/dev/null
    _rf_idx=; _rf_op=
    if [ -n "$_rf_dev" ]; then
        read -r _rf_idx < "${NET_SYS:-/sys/class/net}/$_rf_dev/ifindex" 2>/dev/null || true
        read -r _rf_op < "${NET_SYS:-/sys/class/net}/$_rf_dev/operstate" 2>/dev/null || true
    fi
    _rf_ip=; _ft_in=0; _ft_prev=
    while read -r _ft_a _ft_b _ft_c _ || [ -n "$_ft_a" ]; do
        case "$_ft_a" in
            Local:) _ft_in=1; _ft_prev= ;;
            Main:) _ft_in=0; _ft_prev= ;;
            \|--) [ "$_ft_in" = 1 ] && _ft_prev=$_ft_b ;;
            /*) [ "$_ft_in" = 1 ] && case "$_ft_a:$_ft_b:$_ft_c" in /32:host:LOCAL*|*:link:UNICAST*) _rf_ip="${_rf_ip}${_ft_prev}${_ft_a}," ;; esac ;;
        esac
    done < "${NET_FIB_PROC:-/proc/net/fib_trie}" 2>/dev/null
    _rf_dns=
    while read -r _rs_k _rs_v _ || [ -n "$_rs_k" ]; do
        [ "$_rs_k" = nameserver ] && _rf_dns="${_rf_dns}${_rs_v},"
    done < "${NET_RESOLV:-/etc/resolv.conf}" 2>/dev/null
    _NS_FP="${_rf_rt:-NONE}|${_rf_idx}|${_rf_op}|${_rf_ip}|${_rf_dns}"
    return 0
}
net_sig() { # Kindle 现在的网络：默认路由的网卡 + 它的 ifindex + IPv4 地址 + 网关 + DNS（变了就要查一次）
    _NS_FP=
    if [ -n "$W" ] && _net_sig_fp; then
        if [ -r "$W/net.sig.cache" ]; then
            _ns_cfp=; _ns_csig=
            { read -r _ns_cfp; read -r _ns_csig; } < "$W/net.sig.cache" 2>/dev/null
            if [ -n "$_NS_FP" ] && [ "$_NS_FP" = "$_ns_cfp" ] && [ -n "$_ns_csig" ]; then
                printf '%s\n' "$_ns_csig"
                return 0
            fi
        fi
    fi
    set -- $(ip route 2>/dev/null | awk '$1 == "default" { d=""; g=""; for (i = 1; i < NF; i++) { if ($i == "dev") d = $(i + 1); else if ($i == "via") g = $(i + 1) } if (d != "") { print d, g; exit } }')
    ns_dev=$1; ns_gw=$2
    if [ -n "$ns_dev" ]; then
        ns_idx=; read -r ns_idx < "${NET_SYS:-/sys/class/net}/$ns_dev/ifindex" 2>/dev/null || true
        ns_ip=$(ip -4 addr show dev "$ns_dev" 2>/dev/null | awk '$1 == "inet" { print $2; exit }')
        ns_dns=$(awk '/^nameserver/ { printf "%s,", $2 }' "${NET_RESOLV:-/etc/resolv.conf}" 2>/dev/null)
        _ns_res="$ns_dev $ns_idx $ns_ip $ns_gw $ns_dns"
    else
        _ns_res=none
    fi
    if [ -n "$_NS_FP" ] && [ -n "$W" ] && [ -d "$W" ] && { [ "$_ns_res" != none ] || [ -z "$_rf_rt" ]; }; then
        _ns_u=; if type _vd_uniq >/dev/null 2>&1; then _vd_uniq _ns_u; elif [ -r /proc/self/stat ]; then read -r _ns_u _ < /proc/self/stat 2>/dev/null || _ns_u=$$; else _ns_u=$$; fi
        printf '%s\n%s\n' "$_NS_FP" "$_ns_res" > "$W/net.sig.cache.tmp.$_ns_u" 2>/dev/null &&
            mv -f "$W/net.sig.cache.tmp.$_ns_u" "$W/net.sig.cache" 2>/dev/null || rm -f "$W/net.sig.cache.tmp.$_ns_u"
    fi
    printf '%s\n' "$_ns_res"
}
net_host_up() { # Kindle 自己有默认路由和地址（不发包）。chroot：还得是 Android 跟踪的那块网卡（Wi-Fi 断着时可能只剩 USB 网络）
    nh_d=$(net_sig | cut -d' ' -f1); [ "$nh_d" != none ] || return 1
    if [ "$(cat $W/mode 2>/dev/null)" = chroot ]; then
        nh_i=$(sed -n 's/^iface=//p' $X/hostnet 2>/dev/null); [ -z "$nh_i" ] || [ "$nh_i" = "$nh_d" ] || return 1
    fi
    ip -4 addr show dev "$nh_d" 2>/dev/null | grep -q 'inet '
}
net_probe() { # 从 Android 里面：解析 + TCP 连 80。通了返回 0（$NP_OK = 通的那个域名）
    np_p=$(cat $W/pid 2>/dev/null); [ -n "$np_p" ] && kill -0 "$np_p" 2>/dev/null || return 2
    for np_h in $NET_PROBE_HOSTS; do
        if [ "$(cat $W/mode 2>/dev/null)" = chroot ]; then
            vd_timeout 12 chroot /proc/$np_p/root /system/bin/toybox timeout 9 /system/bin/toybox nc -w 6 "$np_h" 80 </dev/null >/dev/null 2>&1
        else
            vd_timeout 12 nsenter -t $np_p -m -u -i -n -p -r -w /system/bin/toybox timeout 9 /system/bin/toybox nc -w 6 "$np_h" 80 </dev/null >/dev/null 2>&1
        fi && { NP_OK=$np_h; return 0; }
    done
    return 1
}
net_slirp_dns() { # slirp 的上游 DNS 换成 Kindle 现在的（同一个文件原地改写：bind 挂载认 inode，libslirp 看到修改时间变了就重读）
    [ -f $W/resolv.conf ] || return 0
    { for d in $ANDROID_DNS; do echo "nameserver $d"; done
      grep '^nameserver' "$(readlink -f /etc/resolv.conf)" 2>/dev/null; } > $W/resolv.new
    cmp -s $W/resolv.new $W/resolv.conf || { cat $W/resolv.new > $W/resolv.conf; t "net: slirp dns now $(awk '{printf "%s ", $2}' $W/resolv.conf)"; }
    rm -f $W/resolv.new
}
net_slirp_restart() {
    type settings_load >/dev/null 2>&1 && settings_load
    sp=$(cat $W/slirp.pid 2>/dev/null)
    for p in $(pgrep -f "^[^ ]*slirp4netns .*--api-socket $W/slirp.sock" 2>/dev/null) $sp; do kill -CONT $p 2>/dev/null; kill $p 2>/dev/null; done
    i=0; while [ $i -lt 20 ] && [ -n "$(pgrep -f "^[^ ]*slirp4netns .*--api-socket $W/slirp.sock" 2>/dev/null)" ]; do usleep 100000; i=$((i + 1)); done
    for p in $(pgrep -f "^[^ ]*slirp4netns .*--api-socket $W/slirp.sock" 2>/dev/null) $sp; do kill -9 $p 2>/dev/null; done
    net_setup
    P=$(cat $W/pid 2>/dev/null) net_start
    # 传书和无线调试的端口转发在旧的 slirp 里：重新加（fwd_on / wa_adb_fwd_on 会自己清理旧记录）
    nf_port=$(cat $W/fwd.port 2>/dev/null)
    [ -n "$nf_port" ] || nf_port=$(cut -d: -f1 $W/fwd.ipt 2>/dev/null)
    [ -f $W/fwd.id ] && [ -n "$nf_port" ] && type fwd_on >/dev/null 2>&1 && { fwd_on "$nf_port"; t "net: transfer port $nf_port forwarded again"; }
    if [ -f $W/adbfwd.id ] || [ -f $X/ctl/adb.on ]; then
        type wa_adb_fwd_on >/dev/null 2>&1 || { [ -f "$VD/boot/lib/webadmin.sh" ] && . "$VD/boot/lib/webadmin.sh"; }
        type wa_adb_fwd_on >/dev/null 2>&1 && { wa_adb_fwd_on >/dev/null 2>&1 && t "net: adb port forwarded again"; }
    fi
    if [ "${DNS_MODE:-auto}" != auto ] && type dns_apply >/dev/null 2>&1; then
        (
            _dp=$(cat $W/pid 2>/dev/null)
            _di=0
            while [ $_di -lt 25 ] && [ -n "$_dp" ] && kill -0 "$_dp" 2>/dev/null; do
                P=$_dp; $(vd_in) /system/bin/ip -4 addr show dev eth0 2>/dev/null | grep -q 'inet ' && break
                sleep 1; _di=$((_di + 1))
            done
            [ -n "$_dp" ] && kill -0 "$_dp" 2>/dev/null || exit 0
            sleep 2
            [ -n "$_dp" ] && kill -0 "$_dp" 2>/dev/null || exit 0
            dns_apply
        ) </dev/null >/dev/null 2>&1 &
    fi
}
netd_wedged() { # chroot 模式：netd 有线程一直在跑（老 netd 的 clearTetheringRules 死循环）
    np=$(chroot /proc/$(cat $W/pid)/root /system/bin/toybox pidof netd 2>/dev/null | cut -d' ' -f1)
    [ -n "$np" ] || np=$(for d in /proc/[0-9]*; do [ "$(cat $d/comm 2>/dev/null)" = netd ] && { echo ${d#/proc/}; break; }; done)
    [ -n "$np" ] || return 1
    a=$(awk '{ if (sub(/^.*\) +/, "")) s += $12 + $13 } END { print s + 0 }' /proc/$np/task/*/stat 2>/dev/null); sleep 2
    b=$(awk '{ if (sub(/^.*\) +/, "")) s += $12 + $13 } END { print s + 0 }' /proc/$np/task/*/stat 2>/dev/null)
    [ $((b - a)) -ge 150 ] 2>/dev/null   # 2 秒里用户态+内核态 ≥ 1.5 秒 = 在空转
}
net_frozen() { # Android 处于屏保或冻结态：不要做探测或重启 slirp（43313616300AD 诊断：锁屏 24s 后 net_heal 误判并重启 slirp）
    [ "$(cat $W/sleep.cur 2>/dev/null)" = saver ] && return 0
    if [ "$(cat $W/fzmode 2>/dev/null)" = signal ]; then
        [ "$(cat $FZ/state 2>/dev/null)" = FROZEN ]
    else
        case "$(cat $FZ/freezer.state 2>/dev/null)" in FROZEN|FREEZING) return 0 ;; esac
        return 1
    fi
}
# $1 = 为什么查（resume / thaw / change / periodic / manual）。在后台跑；同时只有一个。
# 醒来 6 秒还没网（2026-12-08 反馈：mosquito、贰木木三、Wujie、你的避雷针，设备内反馈 433136e2 / GN433W / 001111e：
# “唤醒后 Wi-Fi 默认是关的、不会自动重连”）。Kindle 认为 Wi-Fi 开着：推一把 wifid / cmd。Kindle 认为关着（wirelessEnable=0 或
# disableInterfaces wifi=1），但进屏保前是开着的（$W/wifi.wason，sleep.sh 进屏保时记）、用户也没在 VeraDroid 里关过：是 Kindle 自己
# 醒来没把 Wi-Fi 开回去（Kindle 界面停着时没人管它），我们开回去。用户在 Kindle 里开的飞行模式 / 关的 Wi-Fi，进屏保前就是关的，不碰。
net_slirp_mode() {
    [ "${NET_OFFLINE_SYNC:-1}" = 1 ] || return 1
    [ "$(cat $W/mode 2>/dev/null)" = chroot ] && return 1
    type hostns >/dev/null 2>&1 && hostns && return 1
    _ns_p=$(cat $W/slirp.pid 2>/dev/null)
    [ -n "$_ns_p" ] || return 1
    return 0
}
net_offline_sync() { # none | <sig>：Kindle 没网时拉下 eth0 并暂停 slirp（省去 500ms 定时器和应用断网空转）；恢复连网时先放开 slirp 再拉起 eth0
    net_slirp_mode || return 0
    if [ "$1" = none ]; then
        [ -f $W/net.offline ] && return 0
        net_frozen && return 0
        type vd_in >/dev/null 2>&1 || return 0
        _nos_in=$(vd_in) || return 0
        vd_timeout 3 $_nos_in /system/bin/ip link set dev eth0 down >/dev/null 2>&1 || true
        kill -STOP "$(cat $W/slirp.pid 2>/dev/null)" 2>/dev/null || true
        : > $W/net.offline
        t "net: kindle offline, eth0 down & slirp paused"
    else
        [ -f $W/net.offline ] || return 0
        rm -f $W/net.offline
        kill -CONT "$(cat $W/slirp.pid 2>/dev/null)" 2>/dev/null || true
        if ! net_frozen && type vd_in >/dev/null 2>&1; then
            _nos_in=$(vd_in) && vd_timeout 3 $_nos_in /system/bin/ip link set dev eth0 up >/dev/null 2>&1 || true
        fi
        t "net: kindle online, slirp resumed & eth0 up"
    fi
}
# Record verified probe result and sync $W/net.sig so net_watch_tick does not re-fire change on the same interface.
_net_ok() {
    _no_tag=$1; _no_ext=$2
    if [ "$_no_tag" = ok ]; then
        [ "$nh_why" = periodic ] || t "net check ($nh_why): ok ($NP_OK)"
    else
        t "net: repaired ($nh_why$_no_ext): ok ($NP_OK)"
    fi
    [ -s $W/netheal.sig ] && [ "$(net_sig 2>/dev/null)" = "$(cat $W/netheal.sig 2>/dev/null)" ] && cp -f $W/netheal.sig $W/net.sig 2>/dev/null
    read -r _no_up _ < "${NET_UPTIME:-/proc/uptime}" 2>/dev/null
    [ -n "$_no_up" ] || _no_up=$(cut -d. -f1 /proc/uptime 2>/dev/null)
    echo "${_no_up%%.*} $_no_tag" > $W/net.last; rm -f $W/net.fail; return 0
}
wifi_wake_heal() {
    if [ "$(wifi_state 2>/dev/null)" = 1 ]; then
        t "net check (resume): wifi still down after 6s, nudging wifid/cmd"
        vd_timeout 5 lipc-set-prop com.lab126.cmd ensureConnection "wifi" >/dev/null 2>&1 || true
        vd_timeout 5 lipc-set-prop -i com.lab126.wifid enable 1 >/dev/null 2>&1 || true
    elif [ -f $W/wifi.wason ] && [ ! -f $W/wifi.useroff ] && [ ! -f $W/wifi.idleoff ]; then
        t "net check (resume): kindle left wifi off after wake although it was on before sleep, turning it back on"
        type wifi_set >/dev/null 2>&1 && wifi_set 1 >/dev/null 2>&1 || true
        vd_timeout 5 lipc-set-prop -i com.lab126.wifid enable 1 >/dev/null 2>&1 || true
        vd_timeout 5 lipc-set-prop com.lab126.cmd ensureConnection "wifi" >/dev/null 2>&1 || true
        type status_write >/dev/null 2>&1 && status_write >/dev/null 2>&1 || true
    fi
    rm -f $W/wifi.wason
    return 0
}
# 共用 Kindle 网络（chroot / hostnet）：唤醒时 Kindle 拆掉重建 wlan0（ifindex 变了，诊断里大多 IP 都没变），Android 的以太网服务
# 收到“网卡移除”以后重新跟踪这块网卡时把它当成 down，等一个“连接已就绪”的通知；hostnet 模式下 netd 不碰网卡，这个通知永远不来，
# Android 从此没有默认网络，Kindle 自己却好好的（#826 等；模拟器复现：补发 remove uevent 后 Link state: down、NetworkAgent: null，
# 补发 add / 改网卡属性都救不回来）。改一次以太网配置（UNASSIGNED 再改回 DHCP），服务停掉重来，按网卡当前状态（up）重新注册网络，
# 15 秒内恢复。不碰 Kindle 的网卡。只在确实卡住、配置本来就是 DHCP / 无代理时做。
hostnet_eth_kick() {
    type adb_sh_t >/dev/null 2>&1 || return 1
    hk_s=$(adb_sh_t 15 'dumpsys ethernet' 2>/dev/null | tr -d '\r')
    printf '%s\n' "$hk_s" | grep -q 'Link state: down' || printf '%s\n' "$hk_s" | grep -q 'NetworkAgent: null' || return 1
    printf '%s\n' "$hk_s" | grep -q 'IP assignment: DHCP' && printf '%s\n' "$hk_s" | grep -q 'Proxy settings: NONE' || return 1
    adb_sh_t 15 'service call ethernet 2 i32 1 s16 UNASSIGNED s16 NONE' >/dev/null 2>&1
    sleep 2
    adb_sh_t 15 'service call ethernet 2 i32 1 s16 DHCP s16 NONE' >/dev/null 2>&1
    t "net: android's ethernet tracking was stuck ($(printf '%s\n' "$hk_s" | grep -m1 'Link state' | sed 's/^ *//')): restarted it"
    return 0
}
net_heal() {
    [ -f $W/booted ] || return 0
    nh_why=$1
    net_frozen && { t "net check ($nh_why): android frozen/saver, skipping"; return 0; }
    [ "$nh_why" = resume ] && rm -f $W/net.fail
    if ! net_host_up && type wifi_state >/dev/null 2>&1 && [ "$(wifi_state 2>/dev/null)" = 0 ]; then
        if [ "$nh_why" = resume ] && [ -f "$W/wifi.wason" ] && [ ! -f "$W/wifi.useroff" ] && [ ! -f "$W/wifi.idleoff" ]; then
            :
        else
            rm -f "$W/wifi.wason"
            t "net check ($nh_why): wifi is off, skipping wait"
            net_offline_sync none
            return 0
        fi
    fi
    # 醒来以后 Kindle 要几秒到几十秒才重新连上 Wi-Fi：resume 最多等 24 秒（12 轮，第 6 秒 nudge/补开一次），其它最多 90 秒；
    # 期间 Wi-Fi 被关掉（且未待补开）则立即结束。Kindle 自己没网（Wi-Fi 关着、飞行模式）时停掉 slirp / eth0 省电。
    _nh_nudged=0; _nh_max=45; [ "$nh_why" = resume ] && _nh_max=12
    i=0; while ! net_host_up && ! net_frozen && [ $i -lt $_nh_max ]; do
        if [ "$nh_why" = resume ] && [ $_nh_nudged = 0 ] && [ $i -eq 3 ]; then
            _nh_nudged=1
            wifi_wake_heal
        fi
        if [ $i -gt 0 ] && [ $((i % 3)) -eq 0 ] && { [ "$nh_why" != resume ] || [ $_nh_nudged = 1 ]; } && type wifi_state >/dev/null 2>&1 && [ "$(wifi_state 2>/dev/null)" = 0 ]; then
            break
        fi
        sleep 2; i=$((i + 1))
    done
    rm -f "$W/wifi.wason"
    net_frozen && { t "net check ($nh_why): android frozen/saver while waiting, skipping"; return 0; }
    net_host_up || { t "net check ($nh_why): kindle has no network itself, nothing to do"; net_offline_sync none; return 0; }
    net_offline_sync online
    net_sig > $W/netheal.sig 2>/dev/null     # 这次检查开始时的网络：探测失败后和现在比，变了就是 Wi-Fi 在探测的时候被重建，不是真断网
    # chroot：给 Android 的那份（DNS 等）按 Kindle 现在的重写，但只在默认路由还在同一块网卡上时（Wi-Fi 断着、走 USB 网络的那一刻
    # 写进去的 iface=usb0 会让以太网服务一直等一块它不跟踪的网卡：模拟器实测）
    if [ "$(cat $W/mode 2>/dev/null)" = chroot ]; then
        [ "$(net_sig | cut -d' ' -f1)" = "$(sed -n 's/^iface=//p' $X/hostnet 2>/dev/null)" ] && hostnet_write >/dev/null
    else net_slirp_dns; fi
    sleep ${NET_SETTLE_S:-3}
    net_frozen && { t "net check ($nh_why): android frozen/saver before probe, skipping"; return 0; }
    net_probe; nh_pr=$?
    [ $nh_pr = 0 ] && { _net_ok ok ""; return 0; }
    # 2 = Android 没在跑（崩溃 / 正在停止）：不是网络的问题，别去“修”（以前走到下面重启 slirp，$P 是空的）
    [ $nh_pr = 2 ] && { t "net check ($nh_why): android is not running, skipping"; return 0; }
    net_frozen && { t "net check ($nh_why): android frozen/saver during probe, skipping repair"; return 0; }
    net_host_up || { t "net check ($nh_why): kindle lost network during probe, skipping repair"; return 0; }
    # 探测的这十几秒里 Kindle 的网络又变了（醒来后 wlan0 被重建：用户诊断里“resume 检查失败、紧接着 change 检查通过”）：
    # 失败多半是探测打在了旧网卡上，重启 slirp / 杀 netd 只会把刚连上的网络再打断一次。不修，按新网络再查一次。
    if [ "$(net_sig)" != "$(cat $W/netheal.sig 2>/dev/null)" ]; then
        t "net check ($nh_why): the kindle network changed during the probe, checking again instead of repairing"
        echo change > $W/netheal.again; return 0
    fi
    # 同一个网络上已经修过一次还是不通（网页认证、只放行部分站点的网络）：定时检查不再每 10 分钟重启一次 slirp 把下载打断
    if [ "$nh_why" = periodic ] && [ "$(cat $W/net.fail 2>/dev/null)" = "$(net_sig)" ]; then
        echo "$(cut -d. -f1 /proc/uptime) fail" > $W/net.last
        return 1
    fi
    t "net check ($nh_why): android cannot reach the internet but the kindle is online ($(net_sig)): repairing"
    if [ "$(cat $W/mode 2>/dev/null)" = chroot ]; then
        hostnet_fix_rules
        [ "$(net_sig | cut -d' ' -f1)" = "$(sed -n 's/^iface=//p' $X/hostnet 2>/dev/null)" ] && hostnet_write >/dev/null
        type dns_apply >/dev/null 2>&1 && dns_apply
        if hostnet_eth_kick; then
            sleep 12
        elif netd_wedged; then
            t "net: netd ($np) is spinning (old netd, wlan0 was removed): ending it, init restarts it"
            kill -9 "$np" 2>/dev/null; sleep 8
        else
            sleep 3
        fi
    else
        t "net: restarting slirp4netns (android's eth0 comes back and takes a new lease)"
        net_slirp_restart; sleep 12
    fi
    net_frozen && { t "net check ($nh_why): android frozen/saver during repair, skipping"; return 0; }
    if net_probe; then _net_ok repaired ""; return 0; fi
    sleep 15
    net_frozen && { t "net check ($nh_why): android frozen/saver during repair retry, skipping"; return 0; }
    if net_probe; then _net_ok repaired ", slow"; return 0; fi
    net_frozen && { t "net check ($nh_why): android frozen/saver after repair, skipping"; return 0; }
    net_host_up || { t "net check ($nh_why): kindle lost network during repair, skipping"; return 0; }
    net_sig > $W/net.fail 2>/dev/null
    if [ "$(net_sig)" != "$(cat $W/netheal.sig 2>/dev/null)" ]; then   # 修的时候网络又变了：不算这个网络修不好，换新网络再查
        t "net check ($nh_why): the kindle network changed during the repair, checking again"
        rm -f $W/net.fail; echo change > $W/netheal.again; return 0
    fi
    t "net: still no network in android after repair ($nh_why); kindle: $(net_sig)"
    echo "$(cut -d. -f1 /proc/uptime) fail" > $W/net.last
    vd_slog "network: android had no network after $nh_why and the automatic repair did not help (kindle: $(net_sig))"
    return 1
}
# 后台查一次（已经在查就不再起）。三个入口（看门狗、醒来、解冻）在不同进程里：以前先看 netheal.pid 再起、最后才写 pid，
# 两个同时进来会各起一份，先结束的删掉 netheal.pid，另一份 stop.sh 就杀不到了（GitHub #6）。现在 mkdir 锁，拿到锁才起。
# 锁在、进程不在：刚 mkdir 还没写 pid（10 秒内）当它在跑；更老的是被杀掉（freeze.sh / stop.sh）留下的，收回来。
net_heal_kick() {
    [ "${NET_CHECK:-1}" = 1 ] || return 0
    if ! mkdir $W/netheal.lock 2>/dev/null; then
        nk_p=$(cat $W/netheal.lock/pid 2>/dev/null)
        if [ -n "$nk_p" ] && kill -0 "$nk_p" 2>/dev/null; then
            # 正在查：Kindle 的网络和它开始时不一样了（换 Wi-Fi / wlan0 重建）就让它跑完后再查一次，别把这次变化丢掉
            # （以前直接返回：用户诊断里 resume 检查正在修的时候 change 被丢掉，要等 10 分钟后的定时检查才再看）
            [ "$(net_sig 2>/dev/null)" != "$(cat $W/netheal.sig 2>/dev/null)" ] && echo "$1" > $W/netheal.again
            return 0
        fi
        if [ -z "$nk_p" ]; then     # pid 还没写 / 正在写（空文件）
            nk_t=$(stat -c %Y $W/netheal.lock 2>/dev/null)
            case "$nk_t" in ''|*[!0-9]*) return 0 ;; esac
            [ $(( $(date +%s) - nk_t )) -lt 10 ] && return 0
        fi
        rm -f $W/netheal.lock/pid; rmdir $W/netheal.lock 2>/dev/null
        mkdir $W/netheal.lock 2>/dev/null || return 0
    fi
    ( net_heal "$1"; nk_r=0
      while [ -f $W/netheal.again ] && [ $nk_r -lt 2 ]; do nk_w=$(cat $W/netheal.again 2>/dev/null); rm -f $W/netheal.again; nk_r=$((nk_r + 1)); net_heal "${nk_w:-change}"; done
      rm -f $W/netheal.again $W/netheal.pid $W/netheal.lock/pid; rmdir $W/netheal.lock 2>/dev/null ) </dev/null >>$LOG 2>&1 &
    echo $! > $W/netheal.pid
    { echo $! > $W/netheal.lock/pid; } 2>/dev/null   # 已经查完、锁也删了：不要紧
}
# 看门狗每轮（没冻结时）调：Kindle 的网络变了 → 查；用着的时候每 NET_CHECK_S 秒查一次（屏保 / 冻结时不查）
net_watch_tick() {
    [ -f $W/booted ] || return 0
    nw_s=$(net_sig); read -r nw_now _ < "${NET_UPTIME:-/proc/uptime}" 2>/dev/null; nw_now=${nw_now%%.*}
    # Skip transient offline sync while net_heal runs or within 25s of wake (prevents eth0 down/up flap during Wi-Fi re-assoc).
    _nw_grace=0
    if [ "$nw_s" = none ]; then
        if [ -d $W/netheal.lock ]; then
            _nw_grace=1
        elif [ -r $W/sleep.wake_up ]; then
            read -r _nw_wu < $W/sleep.wake_up 2>/dev/null
            [ -n "$_nw_wu" ] && [ $((nw_now - ${_nw_wu%%.*})) -lt 25 ] 2>/dev/null && _nw_grace=1
        fi
    fi
    _nw_cur=; [ -r $W/net.sig ] && read -r _nw_cur < $W/net.sig 2>/dev/null
    if [ "$nw_s" != "$_nw_cur" ]; then
        [ "$_nw_grace" = 1 ] && return 0
        if [ ! -f $W/net.sig ]; then
            echo "$nw_s" > $W/net.sig; echo "$nw_now start" > $W/net.last
            net_offline_sync "$nw_s"
            return 0   # 这次运行的第一轮：只记下来（若已断网则先同步停掉 slirp/eth0）
        fi
        echo "$nw_s" > $W/net.sig
        net_offline_sync "$nw_s"
        [ "$nw_s" = none ] || { t "net: kindle network changed: $nw_s"; net_heal_kick change; }
        return 0
    fi
    [ "$_nw_grace" = 1 ] || net_offline_sync "$nw_s"
    [ "${NET_CHECK_S:-600}" -gt 0 ] 2>/dev/null || return 0
    _nw_sc=; [ -r $W/sleep.cur ] && read -r _nw_sc < $W/sleep.cur 2>/dev/null
    [ "$_nw_sc" = saver ] && return 0
    read -r nw_l _ < $W/net.last 2>/dev/null
    [ $((nw_now - ${nw_l:-0})) -ge ${NET_CHECK_S:-600} ] || return 0
    echo "$nw_now pending" > $W/net.last
    [ "$nw_s" = none ] || net_heal_kick periodic
}
# chroot（hostnet）模式：系统镜像里的 netd 换成包里修好的那份（bin/netd-hostnet；clearTetheringRules 死循环，见上）。
# 内容一样就什么都不做；换不成只记日志（老 netd 还能用，只是断网后要靠上面的检查兜底）。
netd_hostnet_fix() {
    hostns || return 0
    [ -f $VD/bin/netd-hostnet ] && [ -f $R/system/bin/netd ] || return 0
    cmp -s $VD/bin/netd-hostnet $R/system/bin/netd && return 0
    if cp $VD/bin/netd-hostnet $R/system/bin/netd.new && chmod 755 $R/system/bin/netd.new && mv -f $R/system/bin/netd.new $R/system/bin/netd; then
        t "hostns: netd replaced with the fixed hostnet netd (no more hang when wlan0 goes away)"
    else
        rm -f $R/system/bin/netd.new; t "hostns: could not replace netd (read-only system?): keeping the old one"
    fi
    return 0
}
