#!/system/bin/sh
# SPDX-License-Identifier: MIT
# kernel_exec/sub/down_service.sh —— root 语境拆除链（`start.sh stop` / restart 的第一步）
#   ① 杀 daemon（委托 sub/su_daemon.sh kill）
#   ② 卸载 /system/xbin 上的 tmpfs —— su 从 app 的 PATH 视野里消失
#   ③ 写 stopped 物证，并清掉 delivered / pid 文件
# 语境：uid=0 / 全局 mount ns
# 幂等：本来就没挂载、没 daemon，也算拆除成功（照写物证）
# 之后 `start.sh start` 能重新挂载：root_service 的 mount_xbin 会重新挂 tmpfs、
# 从暂存区回填原条目、再置入 su —— 暂存区（run/stage）在拆除时**刻意保留**。

# 纪律①：本脚本可能被内核通道直接 exec（stdio≈null）
PATH=/system/bin:/system/xbin:/sbin${PATH:+:$PATH}
export PATH

SCRIPT_PATH=$0
SCRIPT_DIR=$(cd "$(dirname "$SCRIPT_PATH")" 2>/dev/null && pwd -P)
. "${SCRIPT_DIR}/../../0.vars_functions/prefabricate.sh" # sub 深一层：../../

MOUNT_BIN="${BIN_DIR}/wb_mount"
SU_DAEMON_SH="${SCRIPT_DIR}/su_daemon.sh"

# ------------------------------------------------------------
# ① 杀 daemon：失败不致命 —— daemon 占着 su 的 fd 会让卸载 EBUSY，
#    但下面卸载有重试；真卸不掉会如实报失败、不写物证。
# ------------------------------------------------------------
stop_daemon() {
  if [ ! -f "$SU_DAEMON_SH" ]; then
    log_cat warn "daemon 脚本缺失，跳过杀进程：${SU_DAEMON_SH}"
    return 0
  fi
  if sh "$SU_DAEMON_SH" kill >>"${LOG_DIR}/su_daemon.log" 2>&1; then
    log_cat info "su daemon 已停"
    return 0
  fi
  log_cat warn "su daemon 停止异常（详见 ${LOG_DIR}/su_daemon.log）—— 继续卸载"
  return 0
}

# ------------------------------------------------------------
# ② 卸载 tmpfs：wb_mount umount 优先，退回系统 umount；失败重试一次。
#    卸载后 /system/xbin 露出底层原目录（那 6 个原条目本来就在那儿）。
# ------------------------------------------------------------
umount_xbin() {
  if ! xbin_is_mounted; then
    log_cat info "${XBIN_DIR} 未挂载（幂等跳过卸载）"
    return 0
  fi

  if [ -x "$MOUNT_BIN" ]; then
    "$MOUNT_BIN" umount "$XBIN_DIR" && {
      log_cat info "已卸载 ${XBIN_DIR}（wb_mount）"
      return 0
    }
    log_cat warn "wb_mount umount 失败，退回系统 umount"
  fi

  if umount "$XBIN_DIR" 2>/dev/null; then
    log_cat info "已卸载 ${XBIN_DIR}"
    return 0
  fi

  sleep 1 # 可能有进程正攥着该目录的 fd，给一拍时间
  if umount "$XBIN_DIR" 2>/dev/null; then
    log_cat info "已卸载 ${XBIN_DIR}（重试后成功）"
    return 0
  fi

  log_cat error "卸载失败：${XBIN_DIR}（可能仍被占用）"
  return 1
}

# ------------------------------------------------------------
# ③ 拆除物证：owner=0 由 root 写文件天然获得，app 伪造不出来。
#    同时清掉"已交付"的物证与 pid 文件，避免 status/vote 把旧状态当现状。
# ------------------------------------------------------------
write_stopped() {
  if [ -z "${STOPPED_FILE:-}" ]; then
    log_cat error "拆除物证路径未确定（SELF_ROOT 派生失败）"
    return 1
  fi
  rm -f "$DELIVER_FILE" "$SU_PID_FILE" 2>/dev/null
  if printf '%s\n' "$(id) | $(date '+%F %T') | ctx=$(self_ctx) | xbin_unmounted=1 | marker=${MARKER}" \
    >"$STOPPED_FILE" 2>/dev/null; then
    chmod 0644 "$STOPPED_FILE" 2>/dev/null
    log_cat info "拆除物证落地 ${STOPPED_FILE}"
    return 0
  fi
  log_cat error "拆除物证写入失败 ${STOPPED_FILE}"
  return 1
}

main() {
  if [ "$(id -u)" != "0" ]; then
    log_cat error "拒绝执行——uid=$(id -u)，本脚本只接受内核语境（或 su 测试）"
    exit 1
  fi

  if ! ns_guard; then exit 1; fi
  stop_daemon
  if ! umount_xbin; then exit 1; fi
  if ! write_stopped; then exit 1; fi

  log_cat info "down_service 完成：daemon 已停 + ${XBIN_DIR} 已卸载（暂存区保留，start 可直接重挂）"
  exit 0
}

main "$@"
