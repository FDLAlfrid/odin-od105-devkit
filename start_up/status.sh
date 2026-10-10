#!/system/bin/sh
# SPDX-License-Identifier: MIT
# start_up/status.sh —— 只读状态总览（app 域可跑，不做任何改动）
# 把散在五处的证据集中打出来，省得每次调试都手敲 ps/mount/stat。
# 退出码：0 = 通道与交付均确认；1 = 尚未完成（或证据不成立）；2 = 包结构异常
#
# 注意：app 域看不到 root 进程（Termux 的 /proc 是 hidepid=2），所以这里**不**
#   判 daemon 死活。要看进程级状态请走 root 语境：
#   su -c 'sh <包根>/main/scripts/kernel_exec/sub/su_daemon.sh status'

PATH=/system/bin:/system/xbin:/sbin${PATH:+:$PATH}
export PATH

SCRIPT_PATH=$0
SCRIPT_DIR=$(cd "$(dirname "$SCRIPT_PATH")" 2>/dev/null && pwd -P)
. "${SCRIPT_DIR}/../main/scripts/0.vars_functions/prefabricate.sh"

show_line() {
  printf '%s\n' "$1"
  return 0
}

show_pkg() {
  show_line "── 包 ──"
  show_line "  SELF_ROOT = ${SELF_ROOT}"
  show_line "  RUN_DIR   = ${RUN_DIR}"
  show_line "  LOG_DIR   = ${LOG_DIR}"
  show_line "  MARKER    = ${MARKER}  TRIG_FAMILY = ${TRIG_FAMILY}"
  return 0
}

show_evidence() {
  local f
  show_line "── 物证 ──"
  for f in "$CRITERION_FILE" "$DELIVER_FILE" "$STOPPED_FILE"; do
    if [ -f "$f" ]; then
      show_line "  [有] $f （owner=$(file_owner "$f") mtime=$(file_mtime "$f")）"
      show_line "       $(cat "$f" 2>/dev/null)"
    else
      show_line "  [无] $f"
    fi
  done
  if [ -f "$REQUEST_FILE" ]; then
    show_line "  本轮动作 = $(cat "$REQUEST_FILE" 2>/dev/null)"
  else
    show_line "  本轮动作 = （无，默认 start）"
  fi
  if [ -f "$FIRED_TS_FILE" ]; then
    show_line "  本轮点火时刻 = $(cat "$FIRED_TS_FILE" 2>/dev/null)"
  else
    show_line "  本轮点火时刻 = （无）"
  fi
  return 0
}

show_su() {
  show_line "── su 落点 ──"
  if [ -x "$SU_DST" ]; then
    show_line "  [在位] $SU_DST"
  else
    show_line "  [已拆除/缺失] $SU_DST"
  fi
  ls -l "$SU_DST" 2>/dev/null | sed 's/^/       /'
  return 0
}

show_mount() {
  show_line "── 挂载 ──"
  grep " ${XBIN_DIR} " /proc/mounts 2>/dev/null | sed 's/^/  /'
  grep -q " ${XBIN_DIR} " /proc/mounts 2>/dev/null || show_line "  （/proc/mounts 里没有 ${XBIN_DIR}）"
  return 0
}

show_pid() {
  show_line "── daemon pid 文件 ──"
  if [ -f "$SU_PID_FILE" ]; then
    show_line "  $(cat "$SU_PID_FILE" 2>/dev/null)  ← 仅供参考，真身由 /proc 扫描判定"
  else
    show_line "  （无）"
  fi
  return 0
}

show_logs() {
  show_line "── 日志（最新在前） ──"
  ls -lt "$LOG_DIR" 2>/dev/null | head -8 | sed 's/^/  /'
  return 0
}

main() {
  if [ -z "${SELF_ROOT:-}" ]; then
    echo "status.sh: 包根未确定（SELF_ROOT 空）——目录结构不对？" >&2
    exit 2
  fi

  show_pkg
  show_evidence
  show_su
  show_mount
  show_pid
  show_logs

  show_line "── 结论 ──"
  if [ -f "$DELIVER_FILE" ] && [ -x "$SU_DST" ]; then
    show_line "  状态：已交付（su 在位、daemon 常驻）"
    exit 0
  fi
  if [ -f "$STOPPED_FILE" ] && [ ! -e "$SU_DST" ]; then
    show_line "  状态：已拆除（挂载已卸、daemon 已停）"
    show_line "  重新装回：sh ${SELF_ROOT}/start_up/start.sh start"
    exit 0
  fi
  show_line "  状态：未完成 —— 跑 sh ${SELF_ROOT}/start_up/start.sh start"
  exit 1
}

main "$@"
