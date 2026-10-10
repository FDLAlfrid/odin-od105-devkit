#!/system/bin/sh
# SPDX-License-Identifier: MIT
# kernel_exec/main.sh —— 内核通道主入口
# 被劫持的 modprobe_path 指向本文件；每次触发，内核都以
# uid=0 / SELinux=kernel:s0(Permissive) / cwd=/ / stdio≈null 语境 exec 本脚本一次。
#
# 判据生命周期：
#   本脚本：只写，绝不删（判据读取处 在异步轮询，删了就竞态）
#   判据读取处 侧：读后可删；且每次点火【前】必删（清残留）
#
# 【本版关键改动】交付链改为**背景派生**：
#   旧版同步 `sh root_service.sh` —— 而 request_module 走 UMH_WAIT_PROC，
#   socket() 会一直阻塞到全链跑完（两次 cp 1.4MB + mount + 拉 daemon ≈ 15s）；
#   一旦 daemon 没有真正自行后台化，root_service 不返回 ⇒ socket() 永不返回
#   ⇒ start.sh 永久卡死，且没有任何超时兜底。
#   现在：写完通道物证就派发后台子进程并立刻退出，socket() 几百毫秒返回；
#   交付结果由 root_service 自己写 delivered 物证，vote 侧轮询它。

# 纪律①：内核通道 PATH=/sbin:/usr/sbin:/bin:/usr/bin（三目录皆空）
PATH=/system/bin:/system/xbin:/sbin${PATH:+:$PATH}
export PATH

SCRIPT_PATH=$0
SCRIPT_DIR=$(cd "$(dirname "$SCRIPT_PATH")" 2>/dev/null && pwd -P)
. "${SCRIPT_DIR}/../0.vars_functions/prefabricate.sh"

# MARKER 由 prefabricate.sh 统一提供（不再两处同步）

# ------------------------------------------------------------
# 语境体检：本入口只应被 call_usermodehelper 以 root 执行。
# Termux 手敲（uid=10102）一律拒绝——判据语义 = "root 真的跑过"，
# 非根语境写出的判据是伪证。
# ------------------------------------------------------------
is_root() {
  if [ "$(id -u)" = "0" ]; then
    return 0
  fi
  return 1
}

# ------------------------------------------------------------
# 写判据（通道物证）：root 真的跑过本文件
# 四段式：身份 | 时间戳 | 域 | marker
#   域单独成段：旧版只有 marker，vote 分不清"内核通道跑的"与"su 手工跑的"；
#   现在 vote 校验 ctx=u:r:kernel:s0，手工跑（su 域）会被判为伪证。
# 不可伪造性来自 owner=0（app 域 chown 不动它），不来自文件属性
# ------------------------------------------------------------
write_criterion() {
  if [ -z "${CRITERION_FILE:-}" ]; then
    log_cat error "判据路径未确定（SELF_ROOT 派生失败）"
    return 1
  fi

  if printf '%s\n' "$(id) | $(date '+%F %T') | ctx=$(self_ctx) | marker=${MARKER}" \
    >"$CRITERION_FILE" 2>/dev/null; then
    # 0644：判据读取处（app 域）需要可读；删除权在目录层，与文件 mode 无关
    chmod 0644 "$CRITERION_FILE" 2>/dev/null
    log_cat info "判据落地 ${CRITERION_FILE}"
    return 0
  fi

  log_cat error "判据写入失败 ${CRITERION_FILE}（run/ 权限？）"
  return 1
}

# ------------------------------------------------------------
# 按动作分派：run/request 写 start → 交付链；写 stop → 拆除链。
# 两条链都**后台派发**（UMH_WAIT_PROC 下不能让 socket() 干等）。
# 子 shell + & 即可孤儿化给 init（不依赖可能缺失的 setsid）；
# </dev/null 断掉 stdio，避免子进程攥着 UMH 的管道不放。
# ------------------------------------------------------------
spawn_service() {
  local act="$1" svc_script svc_log

  case "$act" in
  stop)
    svc_script="${SCRIPT_DIR}/sub/down_service.sh"
    svc_log="${LOG_DIR}/down_service.log"
    ;;
  *)
    svc_script="${SCRIPT_DIR}/sub/root_service.sh"
    svc_log="${LOG_DIR}/root_service.log"
    ;;
  esac

  if [ ! -f "$svc_script" ]; then
    log_cat error "服务脚本缺失：${svc_script}"
    return 1
  fi

  # shellcheck disable=SC2086
  ( sh "$svc_script" </dev/null >>"$svc_log" 2>&1 & )
  log_cat info "已后台派发（act=${act}）：${svc_script} → ${svc_log}"
  return 0
}

main() {
  local act

  if ! is_root; then
    echo "${SCRIPT_FILE_NAME}: 拒绝执行——uid=$(id -u)，本入口只接受内核通道（或 su 测试）" >&2
    exit 1
  fi

  # 判据写不出不阻断服务（判据读取处会超时报失败，去查 run/ 权限）
  if ! write_criterion; then
    log_cat error "判据失败：判据读取处将超时"
  fi

  act=$(request_get)
  [ -n "$act" ] || act="start"
  log_cat info "本轮动作：${act}"

  if ! spawn_service "$act"; then
    log_cat error "服务链未派发（act=${act}）"
    exit 1
  fi

  # 退出码会回灌 request_module 的返回值：0 保持 dmesg 安静
  exit 0
}

main "$@"
