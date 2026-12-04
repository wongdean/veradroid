#!/bin/sh
# Name: VeraDroid
# Author: ajie / wenjin.jp
# Icon: data:image/png;base64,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
# DontUseFBInk
# (DontUseFBInk: we draw our own splash; the trap PIPE below stays for launchers that ignore the header)
# Native Kindle library launcher: tap this after returning to Kindle.
trap '' PIPE   # 书库启动器把输出管道给 fbink；fbink 缺失/崩溃时管道断开，不能让 SIGPIPE 杀掉脚本
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH; export PATH   # 系统自带的 curl/tar 优先：越狱工具或插件装的 curl 可能没有根证书（HTTPS 全部失败）
# 若被非 root 上下文（如 appmgrd / generic.extractor 直接拉起）调用，尝试越狱自带的 root 提权入口。
if [ "$(id -u 2>/dev/null)" != 0 ] && [ -z "${VD_LAUNCH_SU:-}" ]; then
    _vl=/mnt/base-us/veradroid/VeraDroid-Launch.sh
    [ -r "$_vl" ] || _vl=$0
    for _su in /var/local/kmc/bin/su /var/local/kmc/kindlehf/bin/su /var/local/mkk/su; do
        [ -x "$_su" ] || continue
        mkdir -p /mnt/base-us/veradroid/logs 2>/dev/null
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] launcher uid $(id -u 2>/dev/null), elevating via $_su" >> /mnt/base-us/veradroid/logs/start.log 2>/dev/null
        exec "$_su" -c "VD_LAUNCH_SU=1 /bin/sh '$_vl' home"
    done
fi
# 每点一次先记一行（USB 里 veradroid/logs/start.log）：看得出这一下有没有到我们这里、后面停在哪一步。
# eips 只有 ASCII 字形，中文它画不出来：屏幕上的话用英文写（以前“未安装”的中文提示点了等于什么都没有）。
SL=/mnt/base-us/veradroid/logs/start.log
mkdir -p /mnt/base-us/veradroid/logs 2>/dev/null
echo "[$(date '+%Y-%m-%d %H:%M:%S')] library entry tapped (uid $(id -u 2>/dev/null), $0)" >> $SL 2>/dev/null
if [ -f /mnt/base-us/veradroid/boot/veradroid.sh ]; then
    eips 1 2 "Starting VeraDroid..." >/dev/null 2>&1
    sh /mnt/base-us/veradroid/boot/veradroid.sh home; rc=$?
    [ "$rc" = 0 ] || echo "[$(date '+%Y-%m-%d %H:%M:%S')] veradroid.sh exited with $rc" >> $SL 2>/dev/null
else
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] NOT STARTED: /mnt/base-us/veradroid/boot/veradroid.sh is missing (program folder deleted?)" >> $SL 2>/dev/null
    eips -c >/dev/null 2>&1
    eips 1 3 "VeraDroid is not installed (veradroid/boot missing)." >/dev/null 2>&1
    eips 1 5 "Run the VeraDroid installer again." >/dev/null 2>&1
    sleep 12
fi
