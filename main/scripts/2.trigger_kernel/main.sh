#!/system/bin/sh
# SPDX-License-Identifier: MIT
# 2.trigger_kernel/main.sh —— 第 2 阶段：点火
# 职责：清残留（判据 / 交付物证 / 拆除物证 / pid 文件）→ 记点火时刻 →
#       调 wb_trig_sock 打一次 socket()，让内核 request_module 拉起被劫持的
#       modprobe_path。本轮动作（start/stop）由 start.sh 写进 run/request。
# 边界：不判定成败（归 3.vote_kernel）；本脚本 exit 0 = "火花已出，允许进入 vote"，
#       exit 1 = 前置失败（vote 不该开跑）。
# 时序：request_module 同步等待（UMH_WAIT_PROC）⇒ socket() 返回时内核侧的
#       kernel_exec/main.sh **已经跑完**。但它只负责写判据 + 派发后台交付链，
#       真正的交付是异步的 ⇒ vote 必须轮询 delivered，不能指望"零等待命中"。

# 纪律①：可能与 Termux 环境混跑，PATH 先行
PATH=/system/bin:/system/xbin:/sbin${PATH:+:$PATH}
export PATH

SCRIPT_PATH=$0
SCRIPT_DIR=$(cd "$(dirname "$SCRIPT_PATH")" 2>/dev/null && pwd -P)
. "${SCRIPT_DIR}/../0.vars_functions/prefabricate.sh"

# ---------- 二进制与参数（集中定义，改这里就够） ----------
TRIG_BIN="${BIN_DIR}/wb_trig_sock" # 触发器
# TRIG_FAMILY / MARKER 由 prefabricate.sh 统一提供

# ------------------------------------------------------------
# 清残留：点火【前】必删。
#   判据 / 交付物证：上次触发留下的旧物证若不清，vote 会把"上次的成功"
#     误认成"本次的成功"——方向是误报安全，必须掐死。
#   daemon pid 文件：**重启后 pid 会重新分配**，旧号可能撞上一个活着的无关
#     进程；留着它会让 daemon 侧误判"还活着，跳过"——实测踩过，必清。
#   app 域对 run/ / pid/（0777）有 unlink 权，删除是正向能力。
# ------------------------------------------------------------
clean_stale() {
  local f rc=0
  # 三份物证一律清（start 看 delivered、stop 看 stopped，另一份留着就是误导）
  for f in "$CRITERION_FILE" "$DELIVER_FILE" "$STOPPED_FILE" "$SU_PID_FILE"; do
    [ -n "$f" ] || continue
    if [ -e "$f" ]; then
      rm -f "$f" 2>/dev/null
      if [ -e "$f" ]; then
        log_cat error "残留删不掉：${f}"
        rc=1
      else
        log_cat info "已清残留 ${f}"
      fi
    fi
  done
  return $rc
}

# ------------------------------------------------------------
# 记点火时刻：vote 用它判物证新鲜度（mtime ≥ 点火时刻才算本轮产物）
# ------------------------------------------------------------
stamp_fired() {
  if [ -z "${FIRED_TS_FILE:-}" ]; then
    log_cat warn "点火时刻文件路径未确定，跳过打戳（vote 新鲜度判定会退化）"
    return 0
  fi
  printf '%s\n' "$(now_ts)" >"$FIRED_TS_FILE" 2>/dev/null || {
    log_cat warn "点火时刻写入失败（vote 新鲜度判定会退化）"
    return 0
  }
  log_cat info "点火时刻已记：$(cat "$FIRED_TS_FILE" 2>/dev/null)"
  return 0
}

# ------------------------------------------------------------
# 点火。
#   【实测修正 2026-10-07】旧注释把 rc 当信号用（"rc=0 ⇒ 协议族已注册 ⇒ 内核
#   不触发"）——**错**。设备上对照实测：`wb_trig_sock 2`（AF_INET，已注册）与
#   `wb_trig_sock 30`（未注册）**都返回 rc=0**，而 30 确实把内核通道打起来了。
#   即本二进制的 rc 不携带"是否触发"的信息，一律交给 vote 看物证。
# ------------------------------------------------------------
fire_trigger() {
  local rc
  local trig_log="${LOG_DIR}/trigger.log"

  if [ ! -x "$TRIG_BIN" ]; then
    log_cat error "触发器缺失或不可执行：${TRIG_BIN}"
    return 1
  fi

  log_cat info "点火：${TRIG_BIN} ${TRIG_FAMILY}"
  "$TRIG_BIN" "$TRIG_FAMILY" >>"$trig_log" 2>&1
  rc=$?
  log_cat debug "wb_trig_sock rc=${rc}（rc 无判定价值，见源码注释）——成败交 vote"
  return 0
}

main() {
  if [ -z "${SELF_ROOT:-}" ]; then
    log_cat error "包根未确定（SELF_ROOT 空），无法定位触发器"
    exit 1
  fi

  if [ -z "${TRIG_FAMILY:-}" ] || [ -z "${MARKER:-}" ]; then
    log_cat error "共享常量缺失（prefabricate.sh 没装好？）"
    exit 1
  fi

  if ! clean_stale; then
    log_cat error "无法清残留，中止点火（防 vote 误认旧物证）"
    exit 1
  fi

  stamp_fired

  if ! fire_trigger; then
    exit 1
  fi

  exit 0
}

main "$@"
