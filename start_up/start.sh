#!/system/bin/sh
# SPDX-License-Identifier: MIT
# start_up/start.sh —— 用户域编排器（Termux / app 域执行）
#
# 用法： start.sh [start|status|restart|stop]
#   start   （缺省）1.hijack → 2.trigger → 3.vote：劫持 + 点火 + 交付 su
#   stop    杀 daemon + 卸载 /system/xbin 上的 tmpfs（su 从 PATH 视野消失）
#   restart stop 再 start —— 整条链重装一遍
#   status  只读总览（等价 start_up/status.sh）
#
# 拆除同样走内核通道：app 域没有 umount 权限，所以 stop 只是把「本轮动作」
# 写进 run/request，再照常劫持 + 点火，由 root 侧的 kernel_exec 分派到
# sub/down_service.sh。暂存区 run/stage 在拆除时保留 ⇒ start 能直接重挂。
#
# 退出码：0 = 成功；非 0 = 链路断点见日志（stage 序号见下）

# 纪律①：Termux 语境 PATH 自带 /system/bin，但保持同构最稳
PATH=/system/bin:/system/xbin:/sbin${PATH:+:$PATH}
export PATH

SCRIPT_PATH=$0
SCRIPT_DIR=$(cd "$(dirname "$SCRIPT_PATH")" 2>/dev/null && pwd -P)
. "${SCRIPT_DIR}/../main/scripts/0.vars_functions/prefabricate.sh"

STAGE_HIJACK="${SELF_ROOT}/main/scripts/1.hijack_kernel/main.sh"
STAGE_TRIGGER="${SELF_ROOT}/main/scripts/2.trigger_kernel/main.sh"
STAGE_VOTE="${SELF_ROOT}/main/scripts/3.vote_kernel/main.sh"
STATUS_SH="${SELF_ROOT}/start_up/status.sh"

# ------------------------------------------------------------
# 跑一个阶段：不重定向子输出（log_cat 已双写终端+文件，
# 编排器再套一层会吃掉退出码）；rc 先存再用，防被日志覆盖。
# 额外参数原样传给阶段脚本（3.vote 需要 start|stop）。
# ------------------------------------------------------------
run_stage() {
  local name="$1" script="$2" rc
  shift 2

  if [ ! -f "$script" ]; then
    log_cat error "阶段脚本缺失：${script}"
    return 1
  fi

  log_cat info "▶ ${name}"
  sh "$script" "$@"
  rc=$?

  if [ "$rc" -eq 0 ]; then
    log_cat info "✔ ${name} 通过"
    return 0
  fi

  log_cat error "✘ ${name} 失败（rc=${rc}）——链路在此中断"
  return 1
}

# ------------------------------------------------------------
# 真自检：su 通道端到端跑一次。成功与否只汇报，不影响编排器退出码。
# 用 timeout 兜底（没授权时会弹窗等待，不能把编排器挂死）。
#
# 【实测修正 2026-10-07】su 会**关掉终端回显且不还原**：
#   在 pty 里实测 `stty -a | grep -x -- -echo`：
#     su -c id 之前 echo=ON → 之后 echo=OFF
#   表现为跑完 start.sh 后敲字看不见（要 `reset` 才恢复）。
#   两道防线：
#     ① `</dev/null` —— su 拿不到 tty 就不会去改它（实测：加了就一直是 ON）；
#     ② `stty -g` 存 / `stty <串>` 还 —— 万一哪天 su 改成走 /dev/tty 也兜得住。
#   非 tty 场景（内核通道、ssh 非交互）下 `stty -g` 取不到值，跳过还原即可。
# ------------------------------------------------------------
self_check() {
  if [ "${WBRIG_SELF_CHECK:-1}" != "1" ]; then
    log_cat none "（自检已按 WBRIG_SELF_CHECK=0 跳过）"
    return 0
  fi
  if [ ! -x "$SU_DST" ]; then
    log_cat warn "自检跳过：${SU_DST} 不可执行"
    return 0
  fi
  if ! command -v timeout >/dev/null 2>&1; then
    log_cat warn "自检跳过：缺 timeout，不敢无保护地调 su（可能弹窗挂住）"
    log_cat none "  手动验证：${SU_DST} -c id"
    return 0
  fi

  local saved
  saved=$(stty -g 2>/dev/null) # 防线②：非 tty 时取不到值，下面的还原会自动跳过

  log_cat info "自检：timeout 10 ${SU_DST} -c id </dev/null"
  out=$(timeout 10 "$SU_DST" -c id </dev/null 2>&1) # 防线①：不让 su 碰到 tty
  rc=$?

  if [ -n "$saved" ]; then
    stty "$saved" 2>/dev/null ||
      log_cat warn "终端属性还原失败 —— 若敲字不回显，执行 reset 或 stty echo"
  fi

  if [ "$rc" -eq 0 ]; then
    log_cat none "  自检通过 → ${out}"
  else
    log_cat warn "自检未通过（rc=${rc}）：${out}"
    log_cat warn "  通道与交付都已确认，这一步通常是授权环节：me.phh.superuser.apk 未装 / 未授权"
  fi
  return 0
}

usage() {
  log_cat none "用法：sh $0 [start|status|restart|stop]"
  log_cat none "  start   （缺省）劫持 + 点火 + 交付 su"
  log_cat none "  stop    杀 daemon + 卸载 ${XBIN_DIR} 的 tmpfs"
  log_cat none "  restart stop 后 start（整条链重装）"
  log_cat none "  status  只读总览"
  return 0
}

# ------------------------------------------------------------
# start / stop：唯一差别是写进 run/request 的动作与 vote 的判定模式
# ------------------------------------------------------------
do_start() {
  request_set start
  if ! run_stage "1.hijack（武装）" "$STAGE_HIJACK"; then return 1; fi
  if ! run_stage "2.trigger（点火）" "$STAGE_TRIGGER"; then return 1; fi
  if ! run_stage "3.vote（交付判定）" "$STAGE_VOTE" start; then return 1; fi
  return 0
}

do_stop() {
  request_set stop
  if ! run_stage "1.hijack（武装）" "$STAGE_HIJACK"; then return 1; fi
  if ! run_stage "2.trigger（点火）" "$STAGE_TRIGGER"; then return 1; fi
  if ! run_stage "3.vote（拆除判定）" "$STAGE_VOTE" stop; then return 1; fi
  return 0
}

report_success() {
  log_cat none "──────────────────────────────"
  log_cat none "通道确认：内核已以 root 跑过 kernel_exec"
  log_cat none "交付确认：su 已置入 ${SU_DST} 且 daemon 常驻"
  log_cat none "──────────────────────────────"
  self_check
  log_cat none "──────────────────────────────"
  log_cat none "状态总览：sh ${STATUS_SH}"
  log_cat none "拆除：    sh ${SELF_ROOT}/start_up/start.sh stop"
  log_cat none "──────────────────────────────"
}

report_stopped() {
  log_cat none "──────────────────────────────"
  log_cat none "拆除完成：daemon 已停，${XBIN_DIR} 的 tmpfs 已卸载"
  log_cat none "暂存区保留在 ${STAGE_DIR} —— 下次 start 直接重挂，不用重拷"
  log_cat none "──────────────────────────────"
  log_cat none "重新装回：sh ${SELF_ROOT}/start_up/start.sh start"
  log_cat none "──────────────────────────────"
}

report_failure() {
  log_cat none "──────────────────────────────"
  log_cat none "失败阶段：${1}（详见 ${LOG_FILE}）"
  log_cat none "常见死因：probe 写入失败 / run 权限 / 物证超时 / 服务链没跑完"
  log_cat none "──────────────────────────────"
}

main() {
  local mode="${1:-start}"

  if [ -z "${SELF_ROOT:-}" ]; then
    echo "start.sh: 包根未确定（SELF_ROOT 空）——目录结构不对？" >&2
    exit 1
  fi

  case "$mode" in
  start)
    if ! do_start; then report_failure "start 链路"; exit 1; fi
    report_success
    exit 0
    ;;
  stop)
    if ! do_stop; then report_failure "stop 链路"; exit 4; fi
    report_stopped
    exit 0
    ;;
  restart)
    if ! do_stop; then report_failure "restart 的 stop 段"; exit 4; fi
    log_cat info "── 拆除完成，接着重装 ──"
    if ! do_start; then report_failure "restart 的 start 段"; exit 1; fi
    report_success
    exit 0
    ;;
  status)
    shift
    sh "$STATUS_SH" "$@"
    exit $?
    ;;
  -h | --help | help)
    usage
    exit 0
    ;;
  *)
    echo "start.sh: 未知参数 '$mode'" >&2
    usage
    exit 2
    ;;
  esac
}

main "$@"
