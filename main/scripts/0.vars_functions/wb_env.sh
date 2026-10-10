#!/system/bin/sh
# SPDX-License-Identifier: MIT
# 0.vars_functions/wb_env.sh —— 把「init 的标准环境」补进当前 shell
# 只被 source；装好后调用 wb_env_load 生效（不自动跑，遵守 main/显式调用纪律）
#
# 背景（实测证据）：
#   su daemon 出生自内核 usermodehelper（modprobe_path 劫持），其环境是 kernel/kmod.c
#   call_modprobe() 写死的 envp 模板：
#       HOME=/  TERM=linux  PATH=/sbin:/usr/sbin:/bin:/usr/bin
#   后果：① mkshrc 里 getprop not found；② daemon 走 am 弹窗路径时 app_process 缺
#   BOOTCLASSPATH/ANDROID_ROOT，ART 起不来（ClassNotFoundException → abort）；
#   ③ EMULATED_STORAGE_* 等存储变量缺失。
#
# 做法：优先从 /init.environ.rc 解析（init 自己写入的标准 env，root 可读）；
#       不足再取 /proc/1/environ；仍缺则用内置兜底。只补「缺失」的变量。

wb_env_load() {
  _wb_seen=0

  # —— 来源 1：/init.environ.rc（形如 "export NAME VALUE"）——
  for _f in /init.environ.rc /init.rc; do
    [ -r "$_f" ] || continue
    while read -r _kw _n _v _rest; do
      [ "$_kw" = "export" ] || continue
      case "$_n" in
      PATH | ANDROID_ROOT | ANDROID_DATA | ANDROID_ASSETS | ANDROID_STORAGE | EXTERNAL_STORAGE | \
        BOOTCLASSPATH | ASEC_MOUNTPOINT | LOOP_MOUNTPOINT | ANDROID_BOOTLOGO | DOWNLOAD_CACHE | \
        DEX2OATBOOTCLASSPATH | ANDROID_PROPERTY_WORKSPACE)
        eval "_cur=\$$_n"
        if [ -z "$_cur" ] && [ -n "$_v" ]; then
          eval "export $_n=\"\$_v\""
          _wb_seen=$((_wb_seen + 1))
        fi
        ;;
      esac
    done <"$_f"
  done

  # —— 来源 2：/proc/1/environ（NUL 分隔）——
  if [ "$_wb_seen" -lt 3 ] && [ -r /proc/1/environ ]; then
    _oldifs="$IFS"
    IFS='
'
    for _kv in $(tr '\0' '\n' </proc/1/environ); do
      _n="${_kv%%=*}"
      _v="${_kv#*=}"
      case "$_n" in
      PATH | ANDROID_ROOT | ANDROID_DATA | ANDROID_ASSETS | ANDROID_STORAGE | EXTERNAL_STORAGE | BOOTCLASSPATH)
        eval "_cur=\$$_n"
        [ -z "$_cur" ] && [ -n "$_v" ] && {
          eval "export $_n=\"\$_v\""
          _wb_seen=$((_wb_seen + 1))
        }
        ;;
      esac
    done
    IFS="$_oldifs"
  fi

  # —— 来源 3：内置兜底（不含 BOOTCLASSPATH 猜值）——
  [ -z "$ANDROID_ROOT" ] && export ANDROID_ROOT=/system
  [ -z "$ANDROID_DATA" ] && export ANDROID_DATA=/data
  [ -z "$ANDROID_ASSETS" ] && export ANDROID_ASSETS=/system/app
  [ -z "$ANDROID_STORAGE" ] && export ANDROID_STORAGE=/storage
  [ -z "$EXTERNAL_STORAGE" ] && export EXTERNAL_STORAGE=/sdcard
  [ -z "$ASEC_MOUNTPOINT" ] && export ASEC_MOUNTPOINT=/mnt/asec
  [ -z "$LOOP_MOUNTPOINT" ] && export LOOP_MOUNTPOINT=/mnt/obb
  case ":$PATH:" in
  */system/bin:*) : ;;
  *) export PATH="/system/bin:/system/xbin:/sbin${PATH:+:$PATH}" ;;
  esac

  WB_ENV_SEEN=$_wb_seen
  export WB_ENV_SEEN
  unset _wb_seen _f _kw _n _v _rest _cur _kv _oldifs 2>/dev/null
  return 0
}
