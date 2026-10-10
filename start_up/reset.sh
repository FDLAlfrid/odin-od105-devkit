#!/system/bin/sh
# SPDX-License-Identifier: MIT
# start_up/reset.sh —— 复位（app 域可跑）：清掉本轮证据，回到"未点火"状态
#   reset.sh         清物证 / 点火时刻 / 动作请求 / pid 文件（日志保留，便于复盘）
#   reset.sh --logs  连日志一起清
# 用途：调试时反复点火，或想确认"这次的成功不是上次的残留"。
#
# 注意：reset **只清证据，不卸载挂载**。要拆请用 `start.sh stop`。

PATH=/system/bin:/system/xbin:/sbin${PATH:+:$PATH}
export PATH

SCRIPT_PATH=$0
SCRIPT_DIR=$(cd "$(dirname "$SCRIPT_PATH")" 2>/dev/null && pwd -P)
. "${SCRIPT_DIR}/../main/scripts/0.vars_functions/prefabricate.sh"

clear_evidence() {
  local f
  for f in "$CRITERION_FILE" "$DELIVER_FILE" "$STOPPED_FILE" "$REQUEST_FILE" \
    "$FIRED_TS_FILE" "$SU_PID_FILE"; do
    [ -n "$f" ] || continue
    if [ -e "$f" ]; then
      rm -f "$f" 2>/dev/null
      if [ -e "$f" ]; then
        log_cat error "删不掉：${f}"
      else
        log_cat info "已清 ${f}"
      fi
    fi
  done
  return 0
}

clear_logs() {
  if [ -d "$LOG_DIR" ]; then
    rm -f "$LOG_DIR"/*.log 2>/dev/null
    log_cat info "已清日志目录 ${LOG_DIR}（本条日志本身除外）"
  fi
  return 0
}

main() {
  if [ -z "${SELF_ROOT:-}" ]; then
    echo "reset.sh: 包根未确定（SELF_ROOT 空）——目录结构不对？" >&2
    exit 2
  fi

  clear_evidence
  case "${1:-}" in
  --logs) clear_logs ;;
  "") : ;;
  *)
    echo "usage: $0 [--logs]" >&2
    exit 2
    ;;
  esac

  log_cat info "复位完成 —— 直接跑 start.sh 即可重新点火"
  log_cat info "提示：挂载仍在（要卸载请用 sh ${SELF_ROOT}/start_up/start.sh stop）"
  exit 0
}

main "$@"
