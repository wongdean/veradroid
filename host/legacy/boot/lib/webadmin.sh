# SPDX-License-Identifier: GPL-3.0-or-later
# 管理网页（VeraHome 的“传输”网页，Transfer.java / WebAdmin.java）要宿主做的事。由 cmd.sh 的 `wa <编号>` 进来。
#
# 为什么不直接做成普通的 FIFO 命令：$X/ctl/cmd 是 666，Android 里任何应用都能写。这里有的请求能产生 root 级效果
# （加 SSH 公钥、开 SSH、关自动更新），有的会把内容交出去（截屏、日志）。所以：
#   - VeraHome 先把请求写进它自己的私有目录 /data/data/com.veradroid.home/files/hostreq/<编号>.req（别的应用进不去），
#     FIFO 里只传 32 位十六进制的随机编号；
#   - 宿主只认：普通文件、不是符号链接、属主正好是 VeraHome 的 uid（packages.list 里查）。读完就删；
#   - 请求第一行是“动词 参数”，第二行是可选的数据（只有 SSH 公钥用）。动词走白名单，参数逐个校验，绝不 eval；
#   - 结果写到 $X/wa/<编号>.out：目录属 root（0711，别的应用建不了文件、也列不出文件名），结果文件属 VeraHome、0400。
# 管理网页本身要 PIN 登录；这一层防的是“装在 Android 里的别的应用”冒充网页。
WA_PKG=com.veradroid.home
WA_OUT=$X/wa
WA_SSHB=/mnt/us/veradroid/ssh                       # SSH 诊断包的正式位置（docs/ssh-diagnostics.md）
WA_SSHSRC=/mnt/us/documents/VeraDroid-SSH           # 用户拷进书库的诊断包
WA_SSHRUN=/var/tmp/veradroid-ssh                    # 诊断包运行时目录（它自己定的）
# 诊断包里那份 dropbear（diagnostics/ssh/dropbear）的 SHA-256。书库里的文件管理网页能改，所以只认这一份，
# 不对就不拷（诊断包会退回设备上已有的 dropbear：KOReader / USBNetwork / 系统自带）。
WA_DROPBEAR_SHA=0e4340bcc9f098f87f0a27bee3f9cb0ee34a40a53e76e7c6367a2644f7898297
# 诊断包启动脚本（diagnostics/ssh/VeraDroid-SSH.sh）的 SHA-256。书库目录可被网页/USB 修改，
# 执行前必须先拷入宿主私有目录再校验，不对立即拒绝，绝不以宿主 root 运行未校验脚本。
WA_SSHSH_SHA=6503716cc45bc95ec7e27919b1b4b94c68af17da5c789bd92eb4bc7fc17bd3fa

# wa_do 里的记录写到 stderr（进 VeraDroid 的日志），不能混进写给网页的结果里
wa_log() { t "$@" >&2; }
wa_uid() { awk -v p=$WA_PKG '$1 == p { print $2; exit }' $SYS/data/system/packages.list 2>/dev/null; }

wa_request() { # 编号
    n=$1
    case "$n" in ''|*[!0-9a-f]*) t "wa: bad id"; return 1 ;; esac
    [ ${#n} -eq 32 ] || { t "wa: bad id"; return 1; }
    u=$(wa_uid)
    case "$u" in ''|*[!0-9]*) t "wa: VeraHome uid unknown"; return 1 ;; esac
    f=
    _why=missing
    for _cand in "$SYS/data/user/0/$WA_PKG/files/hostreq/$n.req" "$SYS/data/data/$WA_PKG/files/hostreq/$n.req"; do
        if [ -L "$_cand" ]; then
            _why="symlink ($_cand)"
            continue
        fi
        if [ ! -f "$_cand" ]; then
            continue
        fi
        _fu=$(stat -c %u "$_cand" 2>/dev/null)
        if [ "$_fu" != "$u" ]; then
            _why="uid mismatch (got ${_fu:-?}, want $u)"
            continue
        fi
        f=$_cand
        break
    done
    if [ -z "$f" ]; then
        t "wa: request $n rejected ($_why)"
        mkdir -p $WA_OUT 2>/dev/null && chown 0:0 $WA_OUT 2>/dev/null && chmod 711 $WA_OUT 2>/dev/null && printf 'error=rejected:%s\n' "$_why" | wa_put "$n" "$u"
        return 1
    fi
    req=$(head -c 9000 "$f" 2>/dev/null)
    rm -f "$f"
    l1=$(printf '%s\n' "$req" | sed -n 1p | tr -cd 'A-Za-z0-9 ._-' | cut -c1-200)
    l2=$(printf '%s\n' "$req" | sed -n 2p | tr -d '\r')
    verb=${l1%% *}; arg=
    [ "$verb" = "$l1" ] || arg=${l1#* }
    mkdir -p $WA_OUT && chown 0:0 $WA_OUT && chmod 711 $WA_OUT || { t "wa: cannot prepare $WA_OUT for $n ($verb)"; return 1; }
    # 只留最近的 12 个已完成结果（只清理 *.out，不碰正在写的 .tmp；截屏一张两兆，放在内存盘里）
    ls -t "$WA_OUT"/*.out 2>/dev/null | tail -n +13 | while read -r o; do
        b=${o##*/}
        case "${b%.out}" in ''|*[!0-9a-f]*) ;; *) [ "${b%.out}.out" = "$b" ] && rm -f "$WA_OUT/$b" ;; esac
    done
    # 轻量且需同步当前 shell 内存态的动词留在当前进程执行，其余所有耗时 IO/哈希/安装/备份/诊断动词一律后台异步执行，绝不阻塞 cmd_listen
    case "$verb" in
        updatebackup|updatechannel|ctlack)
            wa_do "$n" "$u" "$verb" "$arg" "$l2" ;;
        *)
            _wlog=${LOG:-/dev/null}
            ( : >>"$_wlog" ) 2>/dev/null || _wlog=/dev/null
            ( exec 3>&- 3<&-; wa_do "$n" "$u" "$verb" "$arg" "$l2" ) </dev/null >>"$_wlog" 2>&1 & ;;
    esac
}

# The leading newline ends any half line an app left in the FIFO (audit r108 #3B): without it "junk" + "<token> install ..." became one line
# and the token was no longer first. The junk line that results is an unknown verb and ignored.
wa_trusted() { [ -n "${CMD_TOK:-}" ] && printf '\n%s %s\n' "$CMD_TOK" "$*" > $X/ctl/cmd; }
# "fifo": VeraHome's way to send the verbs the FIFO now refuses from other apps (cmd.sh gate): the whole line is the data line of the request.
wa_fifo() { # 一整行命令
    [ -n "$1" ] || return 1
    case "${1%% *}" in reclaim|appset|compile|dns|localupdate|storage|directboot) wa_trusted "$1" ;; *) t "wa fifo: '${1%% *}' is not a gated verb"; return 1 ;; esac
}

# 原子写 $X/ctl/apkinst.status（不依赖外部 progress.sh/vp_kvw，PID 临时文件防并发覆盖）
wa_apkinst_status() { # state name [key=val ...]
    _as_s=$1; _as_n=$2; shift 2
    [ -n "${X:-}" ] && [ -d "$X/ctl" ] || return 0
    _as_p=$$; [ -r /proc/self/stat ] && read -r _as_p _ < /proc/self/stat 2>/dev/null || true
    _as_t="$X/ctl/apkinst.status.tmp.$_as_p"
    {
        printf 'state=%s\nname=%s\n' "$_as_s" "$_as_n"
        for _as_kv in "$@"; do
            printf '%s\n' "$_as_kv" | tr '\r\n' '  '
            printf '\n'
        done
        printf 'time=%s\n' "$(date +%s)"
    } > "$_as_t" 2>/dev/null && chmod 644 "$_as_t" 2>/dev/null && mv -f "$_as_t" "$X/ctl/apkinst.status" 2>/dev/null || rm -f "$_as_t" 2>/dev/null
    return 0
}

# install <path> <sha256> (data line): the APK sits in a staging folder every app can write to, so verifying it there and installing it
# later is a race. Copy it into a root-only folder, check the hash of the COPY, and install that. The result goes to ctl/inst.<name>
# (what VeraHome waits for), also when the request is refused.
wa_install() { # 编号 "路径 sha256"
    ip=${2%% *}; ish=${2#* }
    [ "$ish" = "$2" ] && ish=
    case "$ip" in
        /sdcard/.upload/*) ip=/data/media/0/.upload/${ip#/sdcard/.upload/} ;;
        /storage/emulated/0/.upload/*) ip=/data/media/0/.upload/${ip#/storage/emulated/0/.upload/} ;;
    esac
    iname=${ip##*/}
    t "wa_install: start id=$1 name=${iname:-?} ip=${ip:-?}"
    _wi_pid=$$; [ -r /proc/self/stat ] && read -r _wi_pid _ < /proc/self/stat 2>/dev/null || true
    wi_fail() {
        [ "$(cat "$W/installing" 2>/dev/null)" = "$_wi_pid" ] && rm -f "$W/installing" 2>/dev/null
        case "$iname" in ''|.|..|*/*) t "wa install: refused ($iname): $1"; return 0 ;; esac
        _wip=$$; [ -r /proc/self/stat ] && read -r _wip _ < /proc/self/stat 2>/dev/null || true
        printf '%s\n' "$1" > "$X/ctl/inst.$iname.tmp.$_wip" && chmod 644 "$X/ctl/inst.$iname.tmp.$_wip" && mv -f "$X/ctl/inst.$iname.tmp.$_wip" "$X/ctl/inst.$iname"
        wa_apkinst_status error "$iname" "result=$1"
        t "wa install: $iname refused: $1"
    }
    case "$ip" in
        /data/local/tmp/*|/data/media/0/.upload/*|/data/data/com.veradroid.home/files/upload/*|/data/user/0/com.veradroid.home/files/upload/*) ;;
        *) wi_fail "安装包路径不在允许目录内，无法安装"; return 0 ;;
    esac
    case "$ip" in *[!A-Za-z0-9._/-]*|*..*) wi_fail "安装包文件名含不支持的字符，请重命名为英文或数字后重试"; return 0 ;; esac
    case "$iname" in ''|.*) wi_fail "安装包文件名无效，无法安装"; return 0 ;; esac
    # 文件名合法后立即标记 $W/installing 并原子写入 apkinst.status，防止大 APK 拷贝/哈希期间被屏保或空闲冻结，并确保前端第一时间收到宿主 ack
    [ -n "${W:-}" ] && { alive "$W/installing" 2>/dev/null || echo "$_wi_pid" > "$W/installing" 2>/dev/null; }
    wa_apkinst_status installing "$iname" "start=$(date +%s)"
    case "$ish" in *[!0-9a-f]*|'') wi_fail "安装包没有校验值，不装"; return 0 ;; esac
    [ ${#ish} -eq 64 ] || { wi_fail "安装包校验值不对，不装"; return 0; }
    case "$ip" in
        /data/user/0/com.veradroid.home/files/upload/*|/data/data/com.veradroid.home/files/upload/*)
            _rel=${ip#*/com.veradroid.home/files/upload/}
            src=
            for _cand in "$SYS/data/user/0/com.veradroid.home/files/upload/$_rel" "$SYS/data/data/com.veradroid.home/files/upload/$_rel"; do
                if [ -f "$_cand" ] && [ ! -L "$_cand" ]; then src=$_cand; break; fi
            done ;;
        *) src=$SYS$ip ;;
    esac
    [ -n "$src" ] && [ -f "$src" ] && [ ! -L "$src" ] || { wi_fail "找不到安装包"; return 0; }
    sd=$SYS/data/vd-stage
    # not rm -rf: another install may still be reading its copy. Leftovers of crashed runs: older than 3 hours.
    mkdir -p $sd && chown 0:0 $sd && chmod 700 $sd || { wi_fail "无法建暂存目录"; return 0; }
    find $sd -type f -mmin +180 -exec rm -f {} + 2>/dev/null
    sz=$(stat -c %s "$src" 2>/dev/null); free=$(df -kP $SYS/data 2>/dev/null | awk 'NR==2 { print $4 }')
    if [ -n "$free" ] && [ $(( ${sz:-0} / 1024 + 4096 )) -gt "$free" ]; then wi_fail "空间不够，装不了（需要先腾出安装包大小的空间）"; return 0; fi
    cp "$src" "$sd/$iname.$1.tmp" 2>/dev/null || { rm -f "$sd/$iname.$1.tmp"; wi_fail "拷贝安装包失败"; return 0; }
    got=$(wa_sha256 "$sd/$iname.$1.tmp")
    if [ "$got" != "$ish" ]; then rm -f "$sd/$iname.$1.tmp"; wi_fail "安装包在传递过程中被改动，不装"; return 0; fi
    chmod 600 "$sd/$iname.$1.tmp"; mv -f "$sd/$iname.$1.tmp" "$sd/$iname"
    if [ -z "${CMD_TOK:-}" ]; then
        rm -f "$sd/$iname"
        wi_fail "宿主命令令牌缺失，请重启 VeraDroid 后重试"
        return 0
    fi
    if ! wa_trusted install "/data/vd-stage/$iname"; then
        rm -f "$sd/$iname"
        wi_fail "宿主命令通道写入失败，请重启 VeraDroid 后重试"
        return 0
    fi
    t "wa_install: dispatched $iname (sz=${sz:-?})"
}

# 标准输入 -> $WA_OUT/<编号>.out（先写临时文件，改好属主和权限再改名，VeraHome 看到 .out 就是完整的）
wa_put() { # 编号 uid
    o=$WA_OUT/$1
    head -c 4194304 > "$o.tmp" && chown "$2" "$o.tmp" && chmod 400 "$o.tmp" && mv -f "$o.tmp" "$o.out" || rm -f "$o.tmp"
}

# 审计 r108 #15：耗时动词都在后台并行跑，同一类请求（SSH 公钥读-改-写、adb 开关与看门狗的到时关闭）要一个接一个做：
# 类别各一把目录锁（$W/wa.lock.<类别>，里面记持有者 pid；持有者没了就接管），最多等 60 秒。
wa_lock_mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }
wa_with() { # 类别 命令...
    _wl=$W/wa.lock.$1; shift; _wi=0
    until mkdir "$_wl" 2>/dev/null; do
        _wo=$(cat "$_wl/pid" 2>/dev/null)
        case "$_wo" in
            ''|*[!0-9]*)
                _wt=$(wa_lock_mtime "$_wl")
                case "$_wt" in ''|*[!0-9]*) ;; *)
                    [ $(( $(date +%s) - _wt )) -ge 10 ] && { rm -rf "$_wl"; continue; }
                ;; esac ;;
            *)
                if ! kill -0 "$_wo" 2>/dev/null; then rm -rf "$_wl"; continue; fi ;;
        esac
        _wi=$((_wi + 1)); [ $_wi -le 600 ] || { wa_log "wa: lock $_wl busy for 60 s, giving up"; return 1; }
        usleep 100000 2>/dev/null || sleep 1
    done
    _wp=$$; read -r _wp _ < /proc/self/stat 2>/dev/null || true
    echo "$_wp" > "$_wl/pid" 2>/dev/null
    "$@"; _wr=$?
    rm -rf "$_wl"
    return $_wr
}

wa_do() { # 编号 uid 动词 参数 数据
    n=$1; u=$2; verb=$3; arg=$4; data=$5
    case "$verb" in
    sysinfo)  wa_sysinfo | wa_put "$n" "$u" ;;
    du)       wa_du | wa_put "$n" "$u" ;;
    logtail)  wa_logtail "$arg" | wa_put "$n" "$u" ;;
    shot)     wa_shot "$n" "$u" ;;
    sshstate) wa_sshstate | wa_put "$n" "$u" ;;
    sshstart) { wa_with ssh wa_sshstart; wa_sshstate; } | wa_put "$n" "$u" ;;
    sshstop)  { wa_with ssh wa_sshstop; wa_sshstate; } | wa_put "$n" "$u" ;;
    sshkeyadd) { wa_with ssh wa_sshkeyadd "$data"; wa_sshstate; } | wa_put "$n" "$u" ;;
    sshkeydel) { wa_with ssh wa_sshkeydel "$arg"; wa_sshstate; } | wa_put "$n" "$u" ;;
    adbstate) wa_adbstate | wa_put "$n" "$u" ;;
    adbstart) { wa_with adb wa_adbstart "$arg"; wa_adbstate; } | wa_put "$n" "$u" ;;
    adbstop)  { wa_with adb wa_adbstop web; wa_adbstate; } | wa_put "$n" "$u" ;;
    adbkeyadd) { wa_with adb wa_adbkeyadd "$data"; wa_adbstate; } | wa_put "$n" "$u" ;;
    adbkeydel) { wa_with adb wa_adbkeydel "$arg"; wa_adbstate; } | wa_put "$n" "$u" ;;
    autoupdate) wa_autoupdate "$arg" | wa_put "$n" "$u" ;;
    updatechannel) wa_updatechannel "$arg" | wa_put "$n" "$u" ;;
    # 更新前备份 / 已备份的数据（backup.sh）：改设置、列出、删除。删除只认 backup.sh 自己拼出来的路径
    updatebackup)
        if type vb_setmode >/dev/null 2>&1; then
            vb_setmode "$arg" | wa_put "$n" "$u"
            settings_load >/dev/null 2>&1 || true
            settings_publish >/dev/null 2>&1 || true
        else
            echo "error=unknown" | wa_put "$n" "$u"
        fi ;;
    backups)  { if type vb_info >/dev/null 2>&1; then echo "ok=1"; vb_info; else echo "error=unknown"; fi; } | wa_put "$n" "$u" ;;
    backupdel) { if type vb_del >/dev/null 2>&1; then echo "ok=1"; wa_with backup vb_del "$arg"; vb_info; else echo "error=unknown"; fi; } | wa_put "$n" "$u" ;;
    storage)  { echo "ok=1"; st_info; } | wa_put "$n" "$u" ;;
    storageresize) case "$arg" in ''|*[!0-9]*) echo "error=nan" ;; *) st_request "$arg"; st_cmd info >/dev/null 2>&1 ;; esac | wa_put "$n" "$u" ;;
    storageauto) case "$arg" in 0|1) st_cmd auto "$arg" >/dev/null 2>&1; echo "ok=1"; st_info ;; *) echo "error=bad value" ;; esac | wa_put "$n" "$u" ;;
    libput)   wa_libput "$arg" "$u" "$data" | wa_put "$n" "$u" ;;
    wifipsk)  { type wifi_psk_put >/dev/null 2>&1 && wifi_psk_put "$arg" "$data" || echo "error=unknown"; } | wa_put "$n" "$u" ;;   # 新 Wi-Fi 的密码（cmd.sh wifi_connect）
    # Root-level commands only VeraHome may start (the FIFO verbs are refused unless they carry CMD_TOK, cmd.sh)
    install)  wa_install "$n" "$data" ;;
    uninstall|fullupdate|diag-upload|feedback) wa_trusted "$verb" ;;
    fifo)     wa_fifo "$data" ;;
    # 书和媒体放在 Kindle 空间（media.sh）：开关会在下次启动时搬用户的文件，只认 VeraHome 来的请求（FIFO 谁都能写），info 也走这里
    media)    wa_trusted media "$arg" ;;
    uninstallapp) case "$arg" in ''|*[!A-Za-z0-9._]*) ;; *) wa_trusted uninstallapp "$arg" ;; esac ;;
    saverdel) { type saver_delete >/dev/null 2>&1 && saver_delete "$arg" || echo "error=unknown"; } | wa_put "$n" "$u" ;;   # 屏保页删 veradroid/screensaver 里的图（saver.sh saver_delete）
    ctlack)   type ctl_ack >/dev/null 2>&1 && ctl_ack "$arg" wa ;;   # 桌面看完的 ctl 文件（cmd.sh ctl_ack）；不写结果
    *) wa_log "wa: unknown request '$verb'"; echo "error=unknown" | wa_put "$n" "$u" ;;
    esac
}

# 书写进 Kindle 书库。KT6 / Scribe 的 5.17+ 固件用 fscrypt v1：密钥是 logon 类型，
# Amazon 的 fenc 分别塞进 root 和 framework 用户的 user-session keyring（DL_V1_POLICY=true），Android 里的应用 uid
# 拿不到，新建文件会得到 ENOKEY（Required key not available）。宿主是 root、没有自己的 session keyring，用的正是 root
# 那份 —— 所以由宿主代写，密钥永远不进容器。PW6 是 v2（文件系统级密钥），这条路同样能用。
#   请求：libput <编号>，第二行是文件名；数据在 VeraHome 私有目录 files/libput/<编号>.part（在系统盘里，同样是加密存放）。
#   检查：普通文件、不是链接、只有一个硬链接、属主是 VeraHome；名字不含 / 和控制字符、不以 . 开头、不超过 200 字节；
#   空间够。先拷成 documents/.vd-<编号>.part（同一目录 = 同一加密策略；跨策略 rename 在 4.9 上是 EPERM），sync，
#   再 ln 成正式名字（已存在就加 " (2)"…，绝不覆盖），最后删掉临时名和源文件。
WA_LIBDIR=/mnt/base-us/documents
wa_libput() { # 编号 uid 文件名
    id=$1; lu=$2; name=$(printf '%s' "$3" | tr -d '\000-\037\177' | head -c 200)
    case "$id" in ''|*[!0-9a-f]*) echo "error=badid"; return 0 ;; esac
    src=
    for _cand in "$SYS/data/user/0/$WA_PKG/files/libput/$id.part" "$SYS/data/data/$WA_PKG/files/libput/$id.part"; do
        if [ -f "$_cand" ] && [ ! -L "$_cand" ] && [ "$(stat -c %u "$_cand" 2>/dev/null)" = "$lu" ] && [ "$(stat -c %h "$_cand" 2>/dev/null)" = 1 ]; then
            src=$_cand
            break
        fi
    done
    if [ -z "$src" ]; then
        wa_log "wa: libput $id: source rejected"; echo "error=source"; return 0
    fi
    case "$name" in ''|.*|*/*) wa_log "wa: libput $id: bad name"; rm -f "$src"; echo "error=name"; return 0 ;; esac
    # 书库里的 .sh 会被 Kindle 当成脚本、以 root 运行：脚本和 SSH 相关的名字一律不收（结尾的点和空格 vfat 会去掉，先去掉再判断）
    lc=$(printf '%s' "$name" | tr 'A-Z' 'a-z' | sed 's/[. ]*$//')
    case "$lc" in *.sh|my-public-keys*|authorized_keys|dropbear*|*host_key*|id_rsa|id_ed25519|id_ecdsa|'') wa_log "wa: libput $id: blocked name"; rm -f "$src"; echo "error=name"; return 0 ;; esac
    [ -d "$WA_LIBDIR" ] || { echo "error=nolibrary"; rm -f "$src"; return 0; }
    sz=$(stat -c %s "$src" 2>/dev/null); free=$(df -kP "$WA_LIBDIR" 2>/dev/null | awk 'NR==2 { print $4 }')
    if [ -n "$free" ] && [ $(( (${sz:-0} / 1024) + 1024 )) -gt "$free" ]; then echo "error=space"; rm -f "$src"; return 0; fi
    tmp=$WA_LIBDIR/.vd-$id.part
    errf=$W/.libput-$id.err
    if ! cat "$src" > "$tmp" 2>"$errf"; then
        e=$(head -1 "$errf" 2>/dev/null)
        rm -f "$errf" "$tmp" "$src"
        wa_log "wa: libput $id: write failed: $e ($(grep -c fscrypt /proc/keys 2>/dev/null) fscrypt keys visible)"
        echo "error=write"; return 0
    fi
    rm -f "$errf"
    sync
    final=$name; base=${name%.*}; ext=; [ "$base" != "$name" ] && ext=.${name##*.}; k=2
    while ! ln "$tmp" "$WA_LIBDIR/$final" 2>/dev/null; do
        if [ ! -e "$WA_LIBDIR/$final" ]; then
            # vfat/FAT32 does not support hardlinks (EPERM): fall back to mv only after verifying destination does not exist
            mv "$tmp" "$WA_LIBDIR/$final" 2>/dev/null && break
            rm -f "$tmp" "$src"; wa_log "wa: libput $id: link/mv failed"; echo "error=link"; return 0
        fi
        [ $k -gt 99 ] && { rm -f "$tmp" "$src"; echo "error=exists"; return 0; }
        final="$base ($k)$ext"; k=$((k + 1))
    done
    rm -f "$tmp" "$src"
    wa_log "wa: libput $id -> $final (${sz:-0} bytes)"
    echo "ok=1"; echo "name=$(printf '%s' "$final" | tr -d '\n')"; echo "size=${sz:-0}"
}

wa_clean() { tr -cd 'A-Za-z0-9 ._:/()+,=@#%-' | cut -c1-"${1:-120}"; }
wa_df() { # 名字 路径 -> df.名字=总KB 已用KB 可用KB
    [ -e "$2" ] || return 0
    l=$(df -kP "$2" 2>/dev/null | tail -1)
    [ -n "$l" ] || l=$(df -k "$2" 2>/dev/null | tail -1)
    set -- "$1" $l
    [ $# -ge 5 ] && echo "df.$1=$3 $4 $5"
}

wa_sysinfo() {
    echo "ok=1"
    echo "model=$(cat $SYS/model 2>/dev/null | wa_clean 32)"
    echo "firmware=$(head -1 /etc/prettyversion.txt 2>/dev/null | wa_clean 80)"
    echo "vdversion=$(cat $VD/version 2>/dev/null | wa_clean 32)"
    echo "kernel=$(uname -r | wa_clean 60)"
    up=$(cut -d' ' -f1 /proc/uptime); up=${up%%.*}
    echo "uptime=$up"
    p=$(cat $W/pid 2>/dev/null)
    if [ -n "$p" ] && [ -r /proc/$p/stat ]; then
        st=$(awk '{ print int($22 / 100) }' /proc/$p/stat 2>/dev/null)
        [ -n "$st" ] && echo "androidup=$((up - st))"
    fi
    echo "mode=$(cat $W/mode 2>/dev/null | wa_clean 12)"
    [ -f $W/frozen ] && echo "frozen=1" || echo "frozen=0"
    [ -f $W/fw/paused ] && echo "fwpaused=1" || echo "fwpaused=0"
    case "$(cat $VD/autoupdate 2>/dev/null)" in 0) echo "autoupdate=0" ;; notify) echo "autoupdate=notify" ;; *) echo "autoupdate=1" ;; esac
    ap=$(cat $W/autoupdate.pid 2>/dev/null)
    [ -n "$ap" ] && kill -0 "$ap" 2>/dev/null && echo "autoupdaterun=1" || echo "autoupdaterun=0"
    wa_df kindle /mnt/base-us
    wa_df android "$SYS"
    wa_df root /
    [ -f "$SYSTEM_IMG" ] && echo "sysimg=$(stat -c %s "$SYSTEM_IMG" 2>/dev/null)"
    type st_info >/dev/null 2>&1 && st_info
    [ -f $W/wa.du ] && cat $W/wa.du
    # 宿主上的进程：VeraDroid 自己的 + Kindle 界面相关的（只读）。State: R 运行 S 睡眠 T 被暂停（Kindle 界面暂停时 awesome 就是 T）
    # 一个 awk 读完所有 /proc/*/status（以前每个进程起几个 cat/sed，模拟器上 sysinfo 要十几秒）
    cat /proc/[0-9]*/status 2>/dev/null | awk '
        function out() { if (n ~ /^(veradroid-.*|slirp4netns|vdshutwatch|pivot_init|dropbear|lab126_gui|KPPMainApp|awesome|pillow.*|volumd|cvm|powerd|wifid|appmgrd|Xorg|X|kfxreader|webreader|mtp.*|stored)$/ && p != "") {
                             gsub(/[^A-Za-z0-9._-]/, "", n); printf "hp=%s|%s|%s|%d\n", p, substr(n, 1, 24), st, r } }
        /^Name:/ { out(); n = $2; st = "?"; r = 0; p = "" }
        /^State:/ { st = $2 } /^Pid:/ { p = $2 } /^VmRSS:/ { r = $2 }
        END { out() }'

    # 宿主脚本（都是 sh，按 pid 文件认）
    for k in cmd watchdog sleep boot autoupdate shutw; do
        p=$(cat $W/$k.pid 2>/dev/null)
        [ -n "$p" ] && [ -r /proc/$p/status ] || continue
        s=$(sed -n 's/^State:[[:space:]]*\([A-Z]\).*/\1/p' /proc/$p/status 2>/dev/null)
        r=$(sed -n 's/^VmRSS:[[:space:]]*\([0-9]*\).*/\1/p' /proc/$p/status 2>/dev/null)
        echo "hs=$p|$k|${s:-?}|${r:-0}"
    done
    wa_sshstate
}

# 占用：慢（几秒到几十秒），按需算，结果留在 $W/wa.du 里给 sysinfo 用
wa_dusum() { du -sk "$@" 2>/dev/null | awk '{ s += $1 } END { print s + 0 }'; }
wa_du() {
    _dp=$$; read -r _dp _ < /proc/self/stat 2>/dev/null || true
    {
        echo "du.system=$(wa_dusum $R/system)"
        echo "du.apps=$(wa_dusum $SYS/data/app $SYS/data/app-lib $SYS/data/dalvik-cache)"
        echo "du.appdata=$(wa_dusum $SYS/data/data)"
        # Android 的共享存储，不算绑进去的 Kindle 书库 / 字体（它们本来就在 Kindle 那边）
        m=0
        for d in $SYS/data/media/0/* $SYS/data/media/0/.[!.]*; do
            [ -e "$d" ] || continue
            case "${d##*/}" in KindleLibrary|KindleFonts|Fonts) continue ;; esac
            m=$((m + $(wa_dusum "$d")))
        done
        echo "du.media=$m"
        echo "du.program=$(wa_dusum $VD)"
        echo "du.kindledocs=$(wa_dusum /mnt/base-us/documents)"
        echo "du.time=$(date +%s)"
    } > "$W/wa.du.tmp.$_dp" && mv -f "$W/wa.du.tmp.$_dp" $W/wa.du
    echo "ok=1"; cat $W/wa.du
}

wa_logtail() { # 行数 [main|update|ssh|fsck]
    nl=${1%% *}; w=main
    [ "$nl" = "$1" ] || w=${1#* }
    case "$nl" in ''|*[!0-9]*) nl=200 ;; esac
    [ "$nl" -ge 1 ] && [ "$nl" -le 2000 ] || nl=200
    case "$w" in
        main) lf=$LOG ;;
        update) lf=/mnt/base-us/veradroid/logs/autoupdate.log; [ -f "$lf" ] || lf=/mnt/base-us/veradroid-autoupdate.log ;;   # root-legacy: 老的自动更新进程（更新前起的）还写在根目录
        ssh) lf=$WA_SSHB/ssh.log ;;
        fsck) lf=/mnt/base-us/veradroid/logs/fsck.log; [ -f "$lf" ] || lf=/mnt/base-us/veradroid-fsck.log ;;   # root-legacy
        *) echo "error=unknown log"; return ;;
    esac
    [ -f "$lf" ] && [ ! -L "$lf" ] || { echo "(还没有这个日志)"; return; }
    tail -n "$nl" "$lf" 2>/dev/null | tr -d '\000' | tail -c 524288
}

# 截屏：直接读墨水屏的帧缓冲（显示桥画上去的就是屏幕上的），8 位灰度时输出“头一行 + 原始像素”，VeraHome 转成 PNG。
# 别的格式退回 Android 的 screencap。
wa_shot() { # 编号 uid
    o=$WA_OUT/$1
    fbd=/sys/class/graphics/fb0
    bpp=$(cat $fbd/bits_per_pixel 2>/dev/null)
    stride=$(cat $fbd/stride 2>/dev/null)
    pany=$(cut -d, -f2 $fbd/pan 2>/dev/null)
    xres=$(sed -n 's/^[^:]*:\([0-9]*\)x\([0-9]*\).*/\1/p' $fbd/modes 2>/dev/null | head -1)
    yres=$(sed -n 's/^[^:]*:\([0-9]*\)x\([0-9]*\).*/\2/p' $fbd/modes 2>/dev/null | head -1)
    if [ "$bpp" = 8 ] && [ -n "$stride" ] && [ -n "$xres" ] && [ -n "$yres" ] && [ "$xres" -le "$stride" ] 2>/dev/null; then
        { echo "fb $xres $yres $stride"; dd if=/dev/fb0 bs=$stride skip=${pany:-0} count=$yres 2>/dev/null; } > "$o.tmp"
    elif [ "$bpp" = 32 ] && [ -n "$stride" ] && [ -n "$xres" ] && [ -n "$yres" ] && [ $((xres * 4)) -le "$stride" ] 2>/dev/null; then
        # 彩色屏（Colorsoft）：32 位 BGRA
        { echo "fb32 $xres $yres $stride"; dd if=/dev/fb0 bs=$stride skip=${pany:-0} count=$yres 2>/dev/null; } > "$o.tmp"
    else
        $(vd_in) /system/bin/screencap -p /dev/kfb/wa/$1.tmp >/dev/null 2>&1
    fi
    if [ -s "$o.tmp" ]; then chown "$2" "$o.tmp" && chmod 400 "$o.tmp" && mv -f "$o.tmp" "$o.out"
    else rm -f "$o.tmp"; echo "error=screenshot failed" | wa_put "$1" "$2"; fi
}

wa_autoupdate() { # 0|1|notify|?   （0 关闭，1 自动安装，notify 只提醒：发现新版本只写 $VD/update.available，不装）
    case "$1" in
    0) echo 0 > $VD/autoupdate; wa_log "web: auto update off" ;;
    1|notify)
       echo "$1" > $VD/autoupdate; wa_log "web: auto update $1"
       # 关着开机时更新程序根本没起来：现在起一个（和 veradroid.sh 一样从 tmpfs 副本运行）
       ap=$(cat $W/autoupdate.pid 2>/dev/null)
       if ! { [ -n "$ap" ] && kill -0 "$ap" 2>/dev/null; } && [ -f "$VD/boot/lib/auto-update.sh" ]; then
           cp "$VD/boot/lib/auto-update.sh" $W/auto-update.sh 2>/dev/null && ( cd / && exec setsid sh $W/auto-update.sh ) </dev/null >/dev/null 2>&1 &
       fi ;;
    '?') ;;
    *) echo "error=bad value"; return ;;
    esac
    echo "ok=1"
    case "$(cat $VD/autoupdate 2>/dev/null)" in 0) echo "autoupdate=0" ;; notify) echo "autoupdate=notify" ;; *) echo "autoupdate=1" ;; esac
}

wa_updatechannel() { # stable|beta
    case "$1" in
    stable|beta)
        vd_conf_set "$SYS/settings.conf" UPDATE_CHANNEL "$1" || { echo "error=save"; return 1; }
        printf '%s\n' "$1" > "$VD/channel.tmp" 2>/dev/null && mv -f "$VD/channel.tmp" "$VD/channel" 2>/dev/null || rm -f "$VD/channel.tmp"
        rm -f "$VD/update.available"
        settings_load >/dev/null 2>&1
        settings_publish >/dev/null 2>&1
        wa_log "web: update channel $1"
        echo "ok=1"
        echo "channel=$1" ;;
    *) echo "error=bad value" ;;
    esac
}

# ---------------------------------------------------------------- SSH 诊断（docs/ssh-diagnostics.md）
wa_sha256() { { sha256sum "$1" 2>/dev/null || openssl dgst -sha256 "$1" 2>/dev/null | sed 's/.*= *//'; } | cut -c1-64; }
wa_ssh_pids() {   # 一次 ls 看完所有进程的可执行文件（逐个 readlink 太慢）
    ls -l /proc/[0-9]*/exe 2>/dev/null | sed -n "s#.* /proc/\([0-9]*\)/exe -> $WA_SSHRUN/dropbear\( (deleted)\)\{0,1\}\$#\1#p"
}
# 和诊断包同一个过滤：只认格式正确的公钥行（不接受选项前缀），输出“行号<TAB>原行”
wa_ssh_validkeys() {
    [ -f "$WA_SSHB/my-public-keys.txt" ] || return 0
    tr -d '\r' < "$WA_SSHB/my-public-keys.txt" | sed '1s/^\xef\xbb\xbf//' | awk '
        $1 ~ /^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)$/ \
            && $2 ~ /^AAAA[A-Za-z0-9+\/]+=*$/ && length($2) >= 60 { print NR "\t" $0 }'
}
wa_sshstate() {
    ps=$(wa_ssh_pids)
    [ -n "$ps" ] && echo "ssh.running=1" || echo "ssh.running=0"
    echo "ssh.port=2222"
    [ -f "$WA_SSHSRC/VeraDroid-SSH.sh" ] && echo "ssh.script=1" || echo "ssh.script=0"
    ip=$(ifconfig wlan0 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p' | head -1)
    [ -n "$ip" ] || ip=$(ifconfig eth0 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p' | head -1)
    echo "ssh.ip=$ip"
    if [ -s "$WA_SSHB/device_host_key.pub" ]; then
        echo "ssh.hostkeytype=$(awk '{ print $1; exit }' "$WA_SSHB/device_host_key.pub" | wa_clean 40)"
        if command -v openssl >/dev/null 2>&1; then
            fp=$(awk '{ print $2; exit }' "$WA_SSHB/device_host_key.pub" | openssl base64 -d -A 2>/dev/null | openssl dgst -sha256 -binary 2>/dev/null | openssl base64 -A 2>/dev/null | tr -d '=')
            [ -n "$fp" ] && echo "ssh.fingerprint=SHA256:$(printf '%s' "$fp" | wa_clean 60)"
        fi
    fi
    wa_ssh_validkeys | awk -F'\t' '{ na = split($2, a, " "); c = ""; for (i = 3; i <= na; i++) c = c (c == "" ? "" : " ") a[i]
        gsub(/[^A-Za-z0-9@._+:= -]/, "", c); printf "ssh.key=%d|%s|%s|%s\n", ++k, a[1], substr(a[2], length(a[2]) - 11), substr(c, 1, 60) }'
    [ -f "$WA_SSHB/my-public-keys.txt" ] && echo "ssh.keyfile=1" || echo "ssh.keyfile=0"
    tail -1 "$WA_SSHB/ssh.log" 2>/dev/null | wa_clean 160 | sed 's/^/ssh.last=/'
}
wa_sshstart() {
    [ -n "$(wa_ssh_pids)" ] && { echo "ssh.msg=already running"; return 0; }
    src=$WA_SSHSRC/VeraDroid-SSH.sh
    if [ -L "$WA_SSHSRC" ] || [ ! -f "$src" ] || [ -L "$src" ]; then echo "ssh.error=noscript"; return 1; fi
    # 拷到内存盘里运行：书库目录网页能写，脚本与 dropbear 均须在私有拷贝后校验 SHA-256，防篡改与 TOCTOU。
    d=$W/sshrun
    rm -rf $d; mkdir -p $d && chmod 700 $d || { echo "ssh.error=tmp"; return 1; }
    cp "$src" $d/VeraDroid-SSH.sh || { rm -rf $d; echo "ssh.error=copy"; return 1; }
    if [ "$(wa_sha256 "$d/VeraDroid-SSH.sh")" != "$WA_SSHSH_SHA" ]; then
        rm -rf $d
        wa_log "web ssh: VeraDroid-SSH.sh checksum mismatch, refused"
        echo "ssh.error=badchecksum"
        return 1
    fi
    if [ -f "$WA_SSHSRC/dropbear" ] && [ ! -L "$WA_SSHSRC/dropbear" ]; then
        cp "$WA_SSHSRC/dropbear" $d/dropbear 2>/dev/null
        if [ "$(wa_sha256 $d/dropbear)" != "$WA_DROPBEAR_SHA" ]; then rm -f $d/dropbear; wa_log "web ssh: documents/VeraDroid-SSH/dropbear checksum mismatch, not used"; fi
    fi
    ( cd / && VD_SSH_HOLD=0 sh $d/VeraDroid-SSH.sh ) </dev/null > $d/out 2>&1
    rc=$?
    epd_send FULL >/dev/null 2>&1      # 诊断包会用 eips 在屏幕上写几行英文：重画 Android 的画面
    echo "ssh.rc=$rc"
    tail -6 $d/out 2>/dev/null | wa_clean 100 | sed 's/^/ssh.out=/'
    wa_log "web: ssh start rc=$rc"
}
wa_sshstop() {
    d=$W/sshrun
    if [ -n "$(wa_ssh_pids)" ]; then
        src=$WA_SSHSRC/VeraDroid-SSH.sh
        if [ ! -L "$WA_SSHSRC" ] && [ -f "$src" ] && [ ! -L "$src" ]; then
            rm -rf $d; mkdir -p $d && chmod 700 $d && cp "$src" $d/VeraDroid-SSH.sh 2>/dev/null
            if [ -f "$d/VeraDroid-SSH.sh" ] && [ "$(wa_sha256 "$d/VeraDroid-SSH.sh")" = "$WA_SSHSH_SHA" ]; then
                ( cd / && VD_SSH_HOLD=0 sh $d/VeraDroid-SSH.sh stop ) </dev/null > $d/out 2>&1
                epd_send FULL >/dev/null 2>&1
            else
                rm -rf $d
                wa_log "web ssh: VeraDroid-SSH.sh checksum mismatch on stop, refused"
            fi
        fi
        # 诊断包不在了也要能关：只杀可执行文件是那份拷贝的进程，撤掉它加的防火墙规则和防休眠
        ps=$(wa_ssh_pids)
        if [ -n "$ps" ]; then
            kill $ps 2>/dev/null; sleep 1; ps=$(wa_ssh_pids); [ -z "$ps" ] || kill -9 $ps 2>/dev/null
            [ -f $WA_SSHRUN/iptables-rule ] && iptables -D INPUT -i wlan0 -p tcp --dport 2222 -j ACCEPT 2>/dev/null
            [ -f $WA_SSHRUN/keep-awake ] && { lipc-set-prop -i com.lab126.powerd preventScreenSaver 0 2>/dev/null; iwconfig wlan0 power on 2>/dev/null; }
            rm -rf $WA_SSHRUN
        fi
    fi
    rm -rf $d
    echo "ssh.msg=stopped"; wa_log "web: ssh stopped"
}
# 加一把公钥：数据行必须正好是一把公钥（类型 + base64 + 可选的简单注释），不接受选项前缀
wa_sshkeyadd() { # 公钥行
    k=$1
    [ ${#k} -le 8192 ] || { echo "ssh.error=badkey"; return 1; }
    printf '%s\n' "$k" | grep -qE '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521) AAAA[A-Za-z0-9+/]+=*( [A-Za-z0-9@._+:=-]+)?$' \
        || { echo "ssh.error=badkey"; wa_log "web ssh: rejected a key line"; return 1; }
    blob=$(printf '%s\n' "$k" | awk '{ print $2 }')
    [ ${#blob} -ge 60 ] || { echo "ssh.error=badkey"; return 1; }
    mkdir -p "$WA_SSHB" || { echo "ssh.error=dir"; return 1; }
    kf=$WA_SSHB/my-public-keys.txt
    [ -L "$kf" ] && { echo "ssh.error=symlink"; return 1; }
    if wa_ssh_validkeys | awk -v b="$blob" '$3 == b { f = 1; exit } END { exit !f }'; then echo "ssh.msg=exists"; return 0; fi
    [ "$(wa_ssh_validkeys | wc -l)" -lt 20 ] || { echo "ssh.error=toomany"; return 1; }
    { echo; echo "# 管理网页添加 $(date '+%F %T')"; printf '%s\n' "$k"; } >> "$kf" || { echo "ssh.error=write"; return 1; }
    sync
    echo "ssh.msg=added"; wa_log "web ssh: key added ($(printf '%s' "$k" | awk '{ print $1 }'))"
}
wa_sshkeydel() { # 第几把（ssh.key= 的编号）
    case "$1" in ''|*[!0-9]*) echo "ssh.error=bad index"; return 1 ;; esac
    kf=$WA_SSHB/my-public-keys.txt
    [ -f "$kf" ] && [ ! -L "$kf" ] || { echo "ssh.error=nofile"; return 1; }
    ln=$(wa_ssh_validkeys | sed -n "${1}p" | cut -f1)
    case "$ln" in ''|*[!0-9]*) echo "ssh.error=bad index"; return 1 ;; esac
    tr -d '\r' < "$kf" | sed '1s/^\xef\xbb\xbf//' | awk -v drop="$ln" 'NR != drop' > "$kf.tmp" && mv -f "$kf.tmp" "$kf" || { rm -f "$kf.tmp"; echo "ssh.error=write"; return 1; }
    sync
    echo "ssh.msg=deleted"; wa_log "web ssh: key $1 deleted"
}

# ---------------------------------------------------------------- 无线调试（adb over Wi-Fi，docs/adb-wifi.md）
# 默认关。只认用户自己电脑的 adb 公钥（~/.android/adbkey.pub），没有“在 Kindle 上点允许”这一步（没有那个界面），
# 公钥不对的电脑永远是 unauthorized。打开时把公钥装进 Android 的 /data/misc/adb/adb_keys，关掉时删掉；
# 到时间（默认 30 分钟，最多 4 小时）由看门狗自动关（wa_adb_tick）。端口 5555 只在开着时放行。
# 没有 IPv6 的内核（老机型 3.0 / 4.1）上 Android 7.1 的 adbd 只会建 AF_INET6 监听 socket，开不了：直接说不支持。
WA_ADBB=/mnt/us/veradroid/adb                       # 用户的公钥（也可以插 USB 把 adbkey.pub 拷成 adb/adb_keys）
WA_ADBPORT=5555
wa_adb_validkeys() {   # “行号<TAB>原行”：一行一把，base64 正好 700 个字符（524 字节的 RSA 公钥），后面可带含空格的注释
    [ -f "$WA_ADBB/adb_keys" ] && [ ! -L "$WA_ADBB/adb_keys" ] || return 0
    tr -d '\r' < "$WA_ADBB/adb_keys" | sed '1s/^\xef\xbb\xbf//' | awk '
        $1 ~ /^QAAAA[A-Za-z0-9+\/]+=*$/ && length($1) == 700 { print NR "\t" $0 }'
}
wa_adb_ipv6() { [ -e /proc/net/if_inet6 ] || [ -e /proc/net/tcp6 ]; }
wa_adb_on() { [ "$(adb_sh_t 8 'getprop init.svc.adbd; getprop service.adb.tcp.port' 2>/dev/null | tr -d '\r' | tr '\n' ' ')" = "running $WA_ADBPORT " ]; }
wa_adb_fwd_off() {
    if [ -f $W/adbfwd.ipt ]; then iptables -D INPUT -i "$(cut -d: -f2 $W/adbfwd.ipt)" -p tcp --dport "$(cut -d: -f1 $W/adbfwd.ipt)" -j ACCEPT 2>/dev/null; rm -f $W/adbfwd.ipt; fi
    if [ -f $W/adbfwd.id ]; then
        [ -S $W/slirp.sock ] && $VD/bin/slirpctl $W/slirp.sock "{\"execute\":\"remove_hostfwd\",\"arguments\":{\"id\":$(cat $W/adbfwd.id)}}" >/dev/null 2>&1
        rm -f $W/adbfwd.id
    fi
}
wa_adb_fwd_on() {   # 和传书的 fwd_on 一样，但用自己的记录文件（两个可以同时开）
    wa_adb_fwd_off
    if [ "$(cat $W/mode 2>/dev/null)" != chroot ] && ! hostns; then
        [ -x $VD/bin/slirpctl ] && [ -S $W/slirp.sock ] || { echo "adb.error=noslirp"; return 1; }
        r=$($VD/bin/slirpctl $W/slirp.sock "{\"execute\":\"add_hostfwd\",\"arguments\":{\"proto\":\"tcp\",\"host_addr\":\"0.0.0.0\",\"host_port\":$WA_ADBPORT,\"guest_addr\":\"$NET.15\",\"guest_port\":$WA_ADBPORT}}" 2>&1)
        id=$(echo "$r" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
        [ -n "$id" ] || { echo "adb.error=fwd"; wa_log "adb: forward failed: $r"; return 1; }
        echo $id > $W/adbfwd.id
    fi
    fdev=$(type wifi_dev >/dev/null 2>&1 && wifi_dev); [ -n "$fdev" ] || fdev=wlan0
    iptables -C INPUT -i $fdev -p tcp --dport $WA_ADBPORT -j ACCEPT 2>/dev/null || iptables -I INPUT -i $fdev -p tcp --dport $WA_ADBPORT -j ACCEPT 2>/dev/null
    iptables -C INPUT -i $fdev -p tcp --dport $WA_ADBPORT -j ACCEPT 2>/dev/null && echo "$WA_ADBPORT:$fdev" > $W/adbfwd.ipt
    return 0
}
wa_adbstate() {
    wa_adb_on && echo "adb.running=1" || echo "adb.running=0"
    echo "adb.port=$WA_ADBPORT"
    wa_adb_ipv6 && echo "adb.supported=1" || echo "adb.supported=0"
    ip=$(ifconfig wlan0 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p' | head -1)
    [ -n "$ip" ] || ip=$(ifconfig eth0 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p' | head -1)
    echo "adb.ip=$ip"
    u=$(cat $W/adb.until 2>/dev/null); now=$(cut -d. -f1 /proc/uptime)
    case "$u" in ''|*[!0-9]*) ;; *) [ "$u" -gt "$now" ] && echo "adb.left=$(( (u - now + 59) / 60 ))" ;; esac
    wa_adb_validkeys | awk '{ c = ""; for (i = 3; i <= NF; i++) c = c (c == "" ? "" : " ") $i
        gsub(/[^A-Za-z0-9@._+:= -]/, "", c); printf "adb.key=%d|%s|%s\n", ++k, substr($2, 689, 12), substr(c, 1, 60) }'
}
wa_adbstart() { # 分钟（5..240，默认 30）
    m=$1; case "$m" in ''|*[!0-9]*) m=30 ;; esac; [ "$m" -ge 5 ] || m=5; [ "$m" -le 240 ] || m=240
    wa_adb_ipv6 || { echo "adb.error=noipv6"; return 1; }
    [ -n "$(wa_adb_validkeys)" ] || { echo "adb.error=nokey"; return 1; }
    [ -f $W/booted ] || { echo "adb.error=notbooted"; return 1; }
    d=$SYS/data/misc/adb
    mkdir -p $d && chown 1000:2000 $d && chmod 2750 $d || { echo "adb.error=dir"; return 1; }
    [ -L $d/adb_keys ] && rm -f $d/adb_keys
    wa_adb_validkeys | cut -f2 > $d/adb_keys.tmp && chown 1000:2000 $d/adb_keys.tmp && chmod 640 $d/adb_keys.tmp && mv -f $d/adb_keys.tmp $d/adb_keys \
        || { rm -f $d/adb_keys.tmp; echo "adb.error=write"; return 1; }
    echo $(( $(cut -d. -f1 /proc/uptime) + m * 60 )) > $W/adb.until
    # 只有 adb_keys 里的电脑能连，靠的是 ro.adb.secure=1。legacy 镜像里有；PW6 / k49 的镜像里没设（测试机实测：空的时候
    # 任何电脑 adb connect 都直接是 device，不认公钥）。ro.* 没设过时 root 可以设一次（之后谁也改不回去），adbd 启动时读它。
    # 设不上、或者读回来不是 1，就绝不打开。
    sec=$(adb_sh_t 8 'getprop ro.adb.secure' 2>/dev/null | tr -d '\r\n')
    [ "$sec" = 1 ] || { adb_sh_t 8 'setprop ro.adb.secure 1' >/dev/null 2>&1; sec=$(adb_sh_t 8 'getprop ro.adb.secure' 2>/dev/null | tr -d '\r\n'); }
    [ "$sec" = 1 ] || { echo "adb.error=insecure"; wa_log "adb: ro.adb.secure is '$sec', not starting"; wa_adbstop fail >/dev/null; return 1; }
    wa_adb_fwd_on || { wa_adbstop fail >/dev/null; return 1; }
    _wa_lgd=; [ -f $W/logd.stopped ] && _wa_lgd='setprop ctl.start logd; '
    # 重启 adbd 让它读新的端口、公钥和 ro.adb.secure（若之前因省电停掉 logd，一并拉起）
    adb_sh_t 10 "${_wa_lgd}setprop ctl.stop adbd; setprop service.adb.tcp.port $WA_ADBPORT; setprop ctl.start adbd" >/dev/null 2>&1 && rm -f $W/logd.stopped
    i=0; while [ $i -lt 10 ] && ! wa_adb_on; do sleep 1; i=$((i+1)); done
    wa_adb_on || { echo "adb.error=start"; wa_adbstop fail >/dev/null; return 1; }
    echo "$(cat $W/adb.until) $m" > $X/ctl/adb.on 2>/dev/null   # 桌面的设置开关读它（只是显示，不当凭据）
    echo "adb.msg=started"; wa_log "adb: on for $m min (port $WA_ADBPORT, $(wa_adb_validkeys | wc -l) key(s))"
}
wa_adbstop() { # 原因（web / timeout / stop）
    why=${1:-web}
    if [ "$why" = timeout ]; then
        # 自动超时路径：容器冻结或停 adbd 失败时保留 adb.until 与转发规则，待解冻后下个 tick 重试
        if [ -f $W/saver_frozen ] || [ -f $W/frozen ] || [ -f $W/idlefz ]; then
            return 1
        fi
        if ! adb_sh_t 10 "setprop ctl.stop adbd && setprop service.adb.tcp.port ''" >/dev/null 2>&1; then
            wa_log "adb: auto-off deferred (stop adbd failed)"
            return 1
        fi
    else
        adb_sh_t 10 "setprop ctl.stop adbd; setprop service.adb.tcp.port ''" >/dev/null 2>&1
    fi
    rm -f $SYS/data/misc/adb/adb_keys $W/adb.until $X/ctl/adb.on
    wa_adb_fwd_off
    echo "adb.msg=stopped"; wa_log "adb: off ($why)"
}
wa_adb_tick() {   # 看门狗每轮：到时间就关（冻结态跳过，解冻后自动重试）
    [ -f $W/adb.until ] || return 0
    [ -f $W/saver_frozen ] || [ -f $W/frozen ] || [ -f $W/idlefz ] || {
        u=$(cat $W/adb.until 2>/dev/null)
        if [ -d $W/wa.lock.adb ]; then
            _wp=$(cat $W/wa.lock.adb/pid 2>/dev/null)
            if [ -n "$_wp" ] && kill -0 "$_wp" 2>/dev/null; then return 0; fi
            _wt=$(wa_lock_mtime $W/wa.lock.adb)
            case "$_wt" in ''|*[!0-9]*) ;; *)
                [ -z "$_wp" ] && [ $(( $(date +%s) - _wt )) -lt 10 ] && return 0
            ;; esac
            rm -rf $W/wa.lock.adb
        fi
        case "$u" in ''|*[!0-9]*) wa_with adb wa_adbstop bad >/dev/null 2>&1; return 0 ;; esac
        [ "$(cut -d. -f1 "${WA_UPTIME:-/proc/uptime}")" -ge "$u" ] && wa_with adb wa_adbstop timeout >/dev/null 2>&1
    }
    return 0
}
wa_adbkeyadd() { # adbkey.pub 那一行
    k=$(printf '%s' "$1" | tr -d '\r' | sed 's/^\xef\xbb\xbf//; s/[ \t]*$//')
    printf '%s\n' "$k" | grep -qE '^QAAAA[A-Za-z0-9+/]+=*( [A-Za-z0-9@._+:=-]+)?$' || { echo "adb.error=badkey"; wa_log "adb: rejected a key line"; return 1; }
    blob=${k%% *}
    [ ${#blob} -eq 700 ] || { echo "adb.error=badkey"; return 1; }
    mkdir -p "$WA_ADBB" || { echo "adb.error=dir"; return 1; }
    kf=$WA_ADBB/adb_keys
    [ -L "$kf" ] && { echo "adb.error=symlink"; return 1; }
    if wa_adb_validkeys | awk -v b="$blob" '$2 == b { f = 1; exit } END { exit !f }'; then echo "adb.msg=exists"; return 0; fi
    [ "$(wa_adb_validkeys | wc -l)" -lt 10 ] || { echo "adb.error=toomany"; return 1; }
    printf '%s\n' "$k" >> "$kf" || { echo "adb.error=write"; return 1; }
    sync
    echo "adb.msg=added"; wa_log "adb: key added"
}
wa_adbkeydel() { # 第几把（adb.key= 的编号）
    case "$1" in ''|*[!0-9]*) echo "adb.error=bad index"; return 1 ;; esac
    kf=$WA_ADBB/adb_keys
    [ -f "$kf" ] && [ ! -L "$kf" ] || { echo "adb.error=nofile"; return 1; }
    ln=$(wa_adb_validkeys | sed -n "${1}p" | cut -f1)
    [ -n "$ln" ] || { echo "adb.error=nokey"; return 1; }
    tr -d '\r' < "$kf" | sed '1s/^\xef\xbb\xbf//' | awk -v n="$ln" 'NR != n' > "$kf.tmp" && mv -f "$kf.tmp" "$kf" || { rm -f "$kf.tmp"; echo "adb.error=write"; return 1; }
    sync
    # 开着时马上生效：删光最后一把公钥直接停掉 ADB；还有剩余公钥则原子写回并重启 adbd 吊销内存态公钥
    if [ -z "$(wa_adb_validkeys)" ]; then
        wa_adbstop keydel >/dev/null
    elif [ -f $SYS/data/misc/adb/adb_keys ] || wa_adb_on; then
        d=$SYS/data/misc/adb
        [ -L $d/adb_keys ] && rm -f $d/adb_keys
        if wa_adb_validkeys | cut -f2 > $d/adb_keys.tmp && chown 1000:2000 $d/adb_keys.tmp && chmod 640 $d/adb_keys.tmp && mv -f $d/adb_keys.tmp $d/adb_keys; then
            adb_sh_t 10 "setprop ctl.stop adbd; setprop service.adb.tcp.port $WA_ADBPORT; setprop ctl.start adbd" >/dev/null 2>&1
        else
            rm -f $d/adb_keys.tmp; wa_adbstop fail >/dev/null
        fi
    fi
    echo "adb.msg=deleted"; wa_log "adb: key $1 deleted"
}
