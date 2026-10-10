#!/system/bin/sh
# SPDX-License-Identifier: MIT
# 3.vote_kernel/main.sh —— 第 3 阶段：判定
# 职责：轮询两份物证，全过才算成功——
#   ① 通道物证 criterion：root 真的跑过 kernel_exec（内核语境）
#   ② 交付物证 delivered ：root 真的把 su 办完了（暂存 / 挂载 / daemon）
# 边界：不点火、不写物证、不删物证（下次点火前由 2.trigger 清）。
#
# 【本版关键改动】旧版只查 criterion，而 kernel_exec 是「先写判据、后跑交付」，
#   于是 root_service 三步任一失败，判据照样落地 ⇒ start.sh 照样报"通道确认"，
#   而 su 其实根本没起来。现在交付结果由 root_service 自己发布 delivered，
#   vote 必须两份物证 + su 可见性同时成立才判成功。
#
# 注意：app 域看不到 root 进程（Termux 的 /proc 是 hidepid=2），所以「daemon 活着
#   吗」只能在 root 语境判定并发布成文件，app 侧**不要**试图自己扫 /proc。

PATH=/system/bin:/system/xbin:/sbin${PATH:+:$PATH}
export PATH

SCRIPT_PATH=$0
SCRIPT_DIR=$(cd "$(dirname "$SCRIPT_PATH")" 2>/dev/null && pwd -P)
. "${SCRIPT_DIR}/../0.vars_functions/prefabricate.sh"

# ---------- 判定参数 ----------
# 用法：3.vote_kernel/main.sh [start|stop]（缺省 start）
VOTE_TIMEOUT=30 # 轮询超时（秒）：服务链是后台异步跑的，需要等
VOTE_INTERVAL=1 # 轮询间隔（秒）
VOTE_MODE="${1:-start}"
EXPECT_CTX="u:r:kernel:s0" # 通道物证应有的域：su 手工跑是别的域 ⇒ 伪证
# 允许"手工跑出的判据"（调试用）：WBRIG_ALLOW_MANUAL_CTX=1 sh 3.vote_kernel/main.sh

# ------------------------------------------------------------
# 物证三查（两份物证共用）：存在 / owner=0 / marker 匹配
# ------------------------------------------------------------
evidence_base_ok() {
  local f="$1"
  [ -n "$f" ] || return 1
  [ -f "$f" ] || return 1
  [ "$(file_owner "$f")" = "0" ] || return 1
  grep -q "marker=${MARKER}" "$f" 2>/dev/null || return 1
  return 0
}

# ------------------------------------------------------------
# 新鲜度：mtime ≥ 本轮点火时刻。
# 2.trigger 点火前会删旧物证，这一层是双保险——防止有人绕过 trigger 直接跑 vote，
# 拿上一轮的物证冒充本轮成功。
# ------------------------------------------------------------
evidence_fresh() {
  local f="$1" fired mt
  fired=$(read_ts_file "$FIRED_TS_FILE")
  [ -n "$fired" ] || return 0 # 没有点火时刻可比对 → 退化，交给其它检查
  mt=$(file_mtime "$f")
  [ -n "$mt" ] || return 1
  [ "$mt" -ge "$fired" ]
}

# ------------------------------------------------------------
# ① 通道物证：存在 + owner=0 + marker + 域是内核语境
# ------------------------------------------------------------
evidence_ctx() {
  sed -n 's/.*ctx=\([^ |]*\).*/\1/p' "$1" 2>/dev/null | head -1
}

verify_criterion() {
  evidence_base_ok "$CRITERION_FILE" || return 1
  evidence_fresh "$CRITERION_FILE" || return 1
  if [ "${WBRIG_ALLOW_MANUAL_CTX:-0}" != "1" ]; then
    c=$(evidence_ctx "$CRITERION_FILE")
    if [ -n "$c" ] && [ "$c" != "$EXPECT_CTX" ]; then
      return 1
    fi
  fi
  return 0
}

# ------------------------------------------------------------
# ② 交付物证：存在 + owner=0 + marker + su 真的在 app 的 PATH 视野里可执行
# ------------------------------------------------------------
verify_delivery() {
  evidence_base_ok "$DELIVER_FILE" || return 1
  evidence_fresh "$DELIVER_FILE" || return 1
  [ -x "$SU_DST" ] || return 1
  return 0
}

# ------------------------------------------------------------
# ②' 拆除物证（stop 模式）：存在 + owner=0 + marker +
#     su 真的从 app 的 PATH 视野里消失了（挂载已卸）
# ------------------------------------------------------------
verify_stopped() {
  evidence_base_ok "$STOPPED_FILE" || return 1
  evidence_fresh "$STOPPED_FILE" || return 1
  [ ! -e "$SU_DST" ] || return 1
  return 0
}

target_ok() {
  case "$VOTE_MODE" in
  stop) verify_stopped ;;
  *) verify_delivery ;;
  esac
}

# ------------------------------------------------------------
# 等两份物证：先查一次，再进轮询；超时要能说清卡在哪一步
# ------------------------------------------------------------
wait_for_evidence() {
  local i=0
  if verify_criterion && target_ok; then
    log_cat info "两份物证即时命中（mode=${VOTE_MODE}）"
    return 0
  fi
  while [ "$i" -lt "$VOTE_TIMEOUT" ]; do
    sleep "$VOTE_INTERVAL"
    i=$((i + 1))
    if verify_criterion && target_ok; then
      log_cat info "两份物证第 ${i} 次轮询命中（mode=${VOTE_MODE}）"
      return 0
    fi
  done
  return 1
}

diagnose() {
  if ! evidence_base_ok "$CRITERION_FILE"; then
    log_cat error "通道物证不成立（缺 / 非 root 属主 / marker 不符）：${CRITERION_FILE}"
    log_cat error "  → 重跑 1.hijack 看 probe 退出码；再查 run/ 目录权限"
    return 0
  fi
  if ! evidence_fresh "$CRITERION_FILE"; then
    log_cat error "通道物证是旧的（mtime 早于本轮点火）——绕过 2.trigger 直跑 vote 了？"
    return 0
  fi
  if [ "${WBRIG_ALLOW_MANUAL_CTX:-0}" != "1" ]; then
    c=$(evidence_ctx "$CRITERION_FILE")
    if [ -n "$c" ] && [ "$c" != "$EXPECT_CTX" ]; then
      log_cat error "通道物证语境为 ${c}，期望 ${EXPECT_CTX} —— 像 su 手工跑出来的伪证"
      return 0
    fi
  fi
  case "$VOTE_MODE" in
  stop)
    if ! evidence_base_ok "$STOPPED_FILE"; then
      log_cat error "拆除物证不成立：${STOPPED_FILE}"
      log_cat error "  → 通道是通的，但 down_service 没跑完；查 ${LOG_DIR}/down_service.log"
      return 0
    fi
    if [ -e "$SU_DST" ]; then
      log_cat error "拆除物证写了，但 ${SU_DST} 仍在 —— 卸载没生效？"
      return 0
    fi
    ;;
  *)
    if ! evidence_base_ok "$DELIVER_FILE"; then
      log_cat error "交付物证不成立：${DELIVER_FILE}"
      log_cat error "  → 通道是通的，但 root_service 没跑完；查 ${LOG_DIR}/root_service.log"
      return 0
    fi
    if [ ! -x "$SU_DST" ]; then
      log_cat error "交付物证写了，但 ${SU_DST} 不可执行 —— 挂载没生效？"
      return 0
    fi
    ;;
  esac
  log_cat error "两份物证均成立却仍未通过（逻辑异常，请查脚本）"
  return 0
}

show_evidence() {
  log_cat none "── 通道物证 ${CRITERION_FILE} ──"
  cat "$CRITERION_FILE" 2>/dev/null
  case "$VOTE_MODE" in
  stop)
    log_cat none "── 拆除物证 ${STOPPED_FILE} ──"
    cat "$STOPPED_FILE" 2>/dev/null
    log_cat none "── ${XBIN_DIR} 现状 ──"
    ls -l "$XBIN_DIR" 2>&1 | head -5
    ;;
  *)
    log_cat none "── 交付物证 ${DELIVER_FILE} ──"
    cat "$DELIVER_FILE" 2>/dev/null
    log_cat none "── su 落点 ──"
    ls -l "$SU_DST" 2>&1
    ;;
  esac
  return 0
}

main() {
  VOTE_MODE="${1:-start}"
  case "$VOTE_MODE" in
  start | stop) : ;;
  *)
    echo "usage: $0 [start|stop]" >&2
    exit 2
    ;;
  esac

  if [ -z "${CRITERION_FILE:-}" ] || [ -z "${DELIVER_FILE:-}" ] || [ -z "${STOPPED_FILE:-}" ]; then
    log_cat error "物证路径未确定（SELF_ROOT 派生失败）"
    exit 1
  fi

  if ! wait_for_evidence; then
    log_cat error "超时（${VOTE_TIMEOUT}s）未同时拿到两份物证（mode=${VOTE_MODE}）"
    diagnose
    exit 1
  fi

  show_evidence
  case "$VOTE_MODE" in
  stop) log_cat info "判定通过：内核通道 + 拆除完成" ;;
  *) log_cat info "判定通过：内核通道 + su 交付 双双确认" ;;
  esac
  exit 0
}

main "$@"
