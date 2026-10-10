#!/system/bin/sh
# SPDX-License-Identifier: MIT
# 0.vars_functions/prefabricate.sh —— 公共库（只被 source，不单独执行）
# 纪律：库内只定义函数与派生变量，最后由 _lib_init 一次装好；
#       所有可执行脚本一律 main() 调函数、末尾 main "$@"。
#
# 纪律①：本库可能被内核通道（空 PATH）source，第一条语句必须是 PATH
case ":${PATH:-}:" in
*:/system/bin:*) ;;                                      # 已含，跳过
*) PATH=/system/bin:/system/xbin:/sbin${PATH:+:$PATH} ;; # ${PATH:+} 顺带修掉尾冒号
esac
ANDROID_ROOT=/system
ANDROID_DATA=/data
export PATH ANDROID_ROOT ANDROID_DATA

SHELL="/system/bin/sh"

SCRIPT_PATH=$0
SCRIPT_DIR=$(cd "$(dirname "$SCRIPT_PATH")" 2>/dev/null && pwd -P)
SCRIPT_DIR=${SCRIPT_DIR:-.}
SCRIPT_FILE_NAME=$(basename "$SCRIPT_PATH")
SCRIPT_NAME=${SCRIPT_FILE_NAME%.*}

# 颜色：定义时物化为真实字节 → 输出端零解释（mksh / bash 双语境安全）
_E=$(printf '\033')
C_RST="${_E}[0m"
C_RED="${_E}[31m"
C_GRN="${_E}[32m"
C_YLW="${_E}[33m"
C_GRY="${_E}[90m"
C_ITA="${_E}[3m"

# ------------------------------------------------------------
# 包根：一次爬升，确定 SELF_ROOT（绝对路径）
# ------------------------------------------------------------
_setup_pkg_root() {
  if [ -n "${SELF_ROOT:-}" ] && [ -d "$SELF_ROOT/main" ]; then return 0; fi
  local dir="$SCRIPT_DIR"
  while [ "$dir" ] && [ "$dir" != "/" ]; do
    [ -d "$dir/main" ] && {
      SELF_ROOT="$dir"
      return 0
    }
    dir=$(dirname "$dir")
  done
  return 1
}

# ------------------------------------------------------------
# run/ 全家 + 共享常量
# 常量集中在库里，杜绝「改包必改 N 处」——MARKER / TRIG_FAMILY 只有这一份
# ------------------------------------------------------------
_setup_run_dirs() {
  _setup_pkg_root || return 1
  RUN_DIR="$SELF_ROOT/start_up/run"
  mkdir -p "$RUN_DIR/log" "$RUN_DIR/pid" 2>/dev/null
  chmod 0777 "$RUN_DIR/log" "$RUN_DIR/pid" 2>/dev/null # root 先建也放行 app 写
  LOG_DIR="$RUN_DIR/log"
  PID_DIR="$RUN_DIR/pid"

  BIN_DIR="$SELF_ROOT/main/bins"
  STAGE_DIR="$RUN_DIR/stage" # root 私有暂存区（su 复制品落点）

  XBIN_DIR="/system/xbin" # 全局可见挂载点（系统 PATH 自带）
  SU_DST="${XBIN_DIR}/su" # 交付目标：app PATH 视野里的 su

  CRITERION_FILE="$RUN_DIR/criterion" # 通道物证：root 跑过 kernel_exec
  DELIVER_FILE="$RUN_DIR/delivered"   # 交付物证：root 把 su 真的办完了
  STOPPED_FILE="$RUN_DIR/stopped"     # 拆除物证：root 把挂载卸了、daemon 杀了
  REQUEST_FILE="$RUN_DIR/request"     # 本轮动作（start|stop）：内核入口据此分派
  FIRED_TS_FILE="$RUN_DIR/fired_ts"   # 本轮点火时刻（判新鲜度用）
  SU_PID_FILE="$PID_DIR/su_daemon.pid"

  MARKER="WBRIG-2026-10" # 版本指纹：改包只改这一处
  TRIG_FAMILY=30         # 未注册协议族号；被占用时换号（只改这一处）

  export SELF_ROOT RUN_DIR LOG_DIR PID_DIR BIN_DIR STAGE_DIR
  export XBIN_DIR SU_DST CRITERION_FILE DELIVER_FILE STOPPED_FILE REQUEST_FILE
  export FIRED_TS_FILE SU_PID_FILE
  export MARKER TRIG_FAMILY
  return 0
}

# ------------------------------------------------------------
# 日志名：**按脚本相对包根的路径**命名。
# 旧版按 basename 命名 → 4 个 main.sh 全写进 run/log/main.log，互相覆盖、
# 且前缀都是 "main.sh" 无法区分来源。现在 1.hijack →
# main.scripts.1.hijack_kernel.log，start.sh → start_up.log，一一对应。
#
# 【实测修正 2026-10-07】**必须无条件赋值，不能写 `[ -z "$LOG_FILE" ] && …`**。
#   编排器用 `sh "$script"` 拉起阶段脚本，LOG_FILE 是 export 过的 ⇒
#   子进程会**继承父级的 LOG_FILE**，那个 -z 判定永远为假，
#   结果所有阶段日志全写进 start_up.log（实测 start_up.log 17KB，阶段日志一个没生成）。
#   需要自定义日志名的脚本（如 su_daemon.sh）在 source 之后再覆盖即可。
# ------------------------------------------------------------
_setup_log_name() {
  local rel
  rel=${SCRIPT_DIR#$SELF_ROOT}
  rel=${rel#/}
  rel=$(printf '%s' "$rel" | tr '/' '.')
  [ -n "$rel" ] || rel="pkg"
  SCRIPT_TAG="$rel"
  LOG_FILE="$LOG_DIR/${SCRIPT_TAG}.log"
  PID_FILE="$PID_DIR/${SCRIPT_TAG}.pid"
  export SCRIPT_TAG LOG_FILE PID_FILE
  return 0
}

_lib_init() {
  _setup_run_dirs || return 1
  _setup_log_name || return 1
  return 0
}

# ------------------------------------------------------------
# 日志：终端上色 + 文件素色双写（内核通道 stdio≈null 时自动素色）
# 前缀带 SCRIPT_TAG，日志混看时不用猜是谁写的
# ------------------------------------------------------------
log_cat() {
  local log_file="${LOG_FILE:-/dev/null}"
  local lvl="info" text ts pre plain colored
  case "${1:-}" in
  error | err | warn | debug | info | inf | none)
    lvl="$1"
    shift
    ;;
  esac
  text="$*"
  ts=$(date '+%Y-%m-%d %H:%M:%S')
  pre="${ts} ${SCRIPT_TAG:-${SCRIPT_FILE_NAME}}"

  case "$lvl" in
  error | err)
    plain="[${pre}] 错误：${text}"
    colored="${C_RED}[${pre}] 错误：${text}${C_RST}"
    ;;
  warn)
    plain="[${pre}] 警告：${text}"
    colored="${C_YLW}[${pre}] 警告：${text}${C_RST}"
    ;;
  debug)
    plain="[${pre}] 调试：${text}"
    colored="${C_GRY}[${pre}] 调试：${text}${C_RST}"
    ;;
  none)
    plain="${text}"
    colored="${C_ITA}${text}${C_RST}"
    ;;
  *)
    plain="[${pre}] 信息：${text}"
    colored="${C_GRN}[${pre}] 信息：${text}${C_RST}"
    ;;
  esac

  if [ -t 1 ]; then
    printf '%s\n' "$colored"
  else
    printf '%s\n' "$plain"
  fi
  printf '%s\n' "$plain" >>"$log_file" 2>/dev/null
  return 0
}

# ------------------------------------------------------------
# 通用小件
# ------------------------------------------------------------
proc_is_alive() { # $1=pid —— 只看进程还在不在（shell 内建，0 fork）
  [ -n "${1:-}" ] && [ -d "/proc/${1}" ]
}

now_ts() { date '+%s'; }

read_ts_file() { # $1=文件 —— 空/缺失视为 0
  [ -r "${1:-}" ] || return 0
  tr -d '[:space:]' <"$1" 2>/dev/null
}

file_mtime() { # $1=文件 —— 空/缺失视为 0
  [ -e "${1:-}" ] || return 0
  stat -c %Y "$1" 2>/dev/null
}

file_owner() { # $1=文件 —— 空/缺失视为空
  [ -e "${1:-}" ] || return 0
  stat -c %u "$1" 2>/dev/null
}

proc_ctx() { # $1=pid → SELinux 域
  cat "/proc/${1}/attr/current" 2>/dev/null
}

self_ctx() { cat /proc/self/attr/current 2>/dev/null; }

# ------------------------------------------------------------
# 挂载点判定：wb_mount 在就用 wb_mount（不依赖 /proc/mounts 的文本格式），
#             不在才退回 grep（靠 " /system/xbin " 两边空格匹配）
# ------------------------------------------------------------
xbin_is_mounted() {
  local mnt="${BIN_DIR}/wb_mount"
  if [ -x "$mnt" ]; then
    "$mnt" ismnt "$XBIN_DIR" >/dev/null 2>&1 && return 0
    return 1
  fi
  grep -q " ${XBIN_DIR} " /proc/mounts 2>/dev/null
}

# ------------------------------------------------------------
# 挂载命名空间守卫：必须挂在全局 ns（与 PID1 同 ns）上，否则 app 看不见。
# 内核通道天然在 init 的 ns 里；这一条是防「有人 su -c 手工跑」的误判。
# 读不到 ns（hidepid / 老内核）时只告警不阻断。
# ------------------------------------------------------------
ns_guard() {
  local self pid1
  self=$(readlink /proc/self/ns/mnt 2>/dev/null)
  pid1=$(readlink /proc/1/ns/mnt 2>/dev/null)
  if [ -z "$self" ] || [ -z "$pid1" ]; then
    log_cat warn "读不到 mount ns（self=${self:-空} pid1=${pid1:-空}）—— 跳过守卫，按全局 ns 继续"
    return 0
  fi
  if [ "$self" != "$pid1" ]; then
    log_cat error "mount ns 不一致：self=$self pid1=$pid1 —— 拒绝操作（改这里 app 看不见）"
    return 1
  fi
  log_cat info "ns 守卫通过：self = pid1 = $self"
  return 0
}

# ------------------------------------------------------------
# 动作请求：start.sh（app 域）写，kernel_exec/main.sh（root 语境）读。
# 复用同一个 modprobe_path 载荷完成「装」与「拆」，省掉第二套劫持入口。
# 注：该文件落在 app 可写的 run/ 下 —— 对本项目而言 app 本来就掌握整条链，
#     它想让 root 干什么都能自己改脚本，这层不是安全边界。
# ------------------------------------------------------------
request_set() {
  printf '%s\n' "${1:-start}" >"$REQUEST_FILE" 2>/dev/null
}

request_get() {
  [ -r "$REQUEST_FILE" ] || return 0
  tr -d '[:space:]' <"$REQUEST_FILE" 2>/dev/null
}

# ------------------------------------------------------------
# 自检（供入口脚本显式调用；库被 source 时不会自动跑）
# ------------------------------------------------------------
lib_check() {
  if [ -z "${LOG_FILE:-}" ]; then
    echo "${SCRIPT_FILE_NAME}: LOG_FILE 未设置（日志将丢弃）"
  elif [ ! -d "$(dirname "${LOG_FILE}")" ]; then
    echo "${SCRIPT_FILE_NAME}: LOG_FILE 目录不存在：$(dirname "${LOG_FILE}")"
  fi
}

logcat_selftest() {
  log_cat inf "$SCRIPT_PATH"
  log_cat warn "$SCRIPT_DIR"
  log_cat err "$SCRIPT_FILE_NAME"
}

_lib_init
# 需要自检时在调用方写：lib_check
# 需要试打时在调用方写：logcat_selftest
# （旧版把 `return` 放在这两行之前 ⇒ 永远跑不到 —— 已移除）
