#!/system/bin/sh
# SPDX-License-Identifier: MIT
# kernel_exec/sub/su_daemon.sh —— 幂等拉起 phh su daemon（只在 root 语境跑）
#   用法： su_daemon.sh [start|restart|status|kill]
#         缺省 start：已在运行则跳过；status：只看不动；kill：只停不拉
#   退出码：0 = 已在运行 / 拉起成功；1 = 前置缺失或非 root；2 = 拉起失败
#
# ── 为什么单独成文件 ──────────────────────────────────────────────────────
#   旧版这段逻辑嵌在 root_service.sh 里，是三个误报源：
#     ① 直接 `su --daemon &` ⇒ daemon 落在 u:r:kernel:s0。servicemanager 的
#        find 检查是**用户态 libselinux 查询**，不认全局 Permissive：
#          avc: denied { find } service=activity scontext=u:r:kernel:s0
#        ⇒ am start 永远 "Can't connect to activity manager"，授权弹窗断死。
#        修法：wb_runcon 两跳 exec 到 u:r:shell:s0（实测 shell 域能摸到 AMS）。
#     ② 只信 $! ⇒ 若 su 二次 fork，pid 文件里是个已经消失的号。
#        修法：拉起后扫 /proc 找真身（comm=="su" + cmdline 含 --daemon + uid 0）。
#     ③ 拉起后零确认 ⇒ daemon 启动即崩也 return 0。
#        修法：等 /proc/net/unix 出现 @SUPERUSER，再校域、校 PATH。
#
# ── 性能纪律 ──────────────────────────────────────────────────────────────
#   root 视角 /proc 下约 600 个进程。旧式实现对每个进程起 tr（1 fork），
#   单次扫描 10s+，把冷启动拖到 65s+。这里先用 **shell 内建 read** 读
#   /proc/<pid>/comm（0 fork），只在 comm=="su" 的极少数候选上才起 tr/grep。

PATH=/system/bin:/system/xbin:/sbin${PATH:+:$PATH}
export PATH

SCRIPT_PATH=$0
SCRIPT_DIR=$(cd "$(dirname "$SCRIPT_PATH")" 2>/dev/null && pwd -P)
. "${SCRIPT_DIR}/../../0.vars_functions/prefabricate.sh" # sub 深一层：../../

# 同目录下 root_service.sh 与本脚本 SCRIPT_TAG 相同（都是 …kernel_exec.sub），
# 显式改掉日志名，避免两份日志互相覆盖。
LOG_FILE="$LOG_DIR/su_daemon.log"
export LOG_FILE

DOMAIN=u:r:shell:s0

# ------------------------------------------------------------
# 环境补全：daemon 出生自内核 usermodehelper，env 是 kmod.c 写死的模板
#   HOME=/ TERM=linux PATH=/sbin:/usr/sbin:/bin:/usr/bin
# 缺 BOOTCLASSPATH/ANDROID_ROOT 时，daemon 走 am 弹窗会让 app_process 直接 abort。
# ------------------------------------------------------------
load_env() {
  local envsh="${SCRIPT_DIR}/../../0.vars_functions/wb_env.sh"
  if [ -r "$envsh" ]; then
    . "$envsh"
    wb_env_load
    log_cat info "环境已补全（补 ${WB_ENV_SEEN:-0} 项）；PATH=$PATH"
  else
    log_cat warn "缺 ${envsh} —— daemon 的 PATH 会退化，am 弹窗可能失败"
  fi
  return 0
}

# ------------------------------------------------------------
# 找 daemon 真身：不锚定绝对路径（包搬过家时旧 daemon 的 cmdline 还是老路径）
# ------------------------------------------------------------
find_daemons() {
  {
    for p in /proc/[0-9]*/comm; do
      nm=
      read -r nm <"$p" 2>/dev/null || continue
      [ "$nm" = "su" ] || continue
      pid=${p#/proc/}
      pid=${pid%/comm}
      cmd=$(tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null) || continue
      case "$cmd" in
      *"su --daemon"*) ;;
      *) continue ;;
      esac
      grep -q '^Uid:[[:space:]]*0[[:space:]]' "/proc/$pid/status" 2>/dev/null || continue
      echo "$pid"
    done
  } 2>/dev/null # 抑制进程中途消失时 mksh 的 "can't open /proc/<pid>/comm" 噪声
}

ppid_of() {
  s=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
  s=${s#*) }
  echo "$s" | cut -d ' ' -f2
}

daemon_is_ancestor() { # 换血时自我保护：别把自己的父进程杀掉
  p=$$
  i=0
  while [ -n "$p" ] && [ "$p" != "0" ] && [ "$p" != "1" ] && [ "$i" -lt 24 ]; do
    c=$(tr '\0' ' ' <"/proc/$p/cmdline" 2>/dev/null)
    case "$c" in
    *"su --daemon"*) return 0 ;;
    esac
    p=$(ppid_of "$p")
    i=$((i + 1))
  done
  return 1
}

kill_daemons() {
  local pids p alive rest i
  pids=$(find_daemons)
  if [ -z "$pids" ]; then
    log_cat info "换血：无旧 daemon"
    return 0
  fi
  log_cat info "换血：kill 旧 daemon [$(echo $pids)]"
  for p in $pids; do kill -9 "$p" 2>/dev/null; done
  i=0
  while [ "$i" -lt 30 ]; do
    alive=
    for p in $pids; do proc_is_alive "$p" && alive="$alive $p"; done
    [ -z "$alive" ] && break
    sleep 0.2
    i=$((i + 1))
  done
  rest=
  for p in $pids; do proc_is_alive "$p" && rest="$rest $p"; done
  if [ -n "$rest" ]; then
    log_cat error "仍有 daemon 未退出：[$(echo $rest)]"
    return 1
  fi
  log_cat info "旧 daemon 已全部退出"
  return 0
}

# ------------------------------------------------------------
# 启动：两跳 exec
#   实测（2026-10-06）：wb_runcon 把 exec 域设为 shell 后**直接** exec su
#   会 "execvp failed: Permission denied"（EACCES，且 dmesg 无对应 avc）；
#   而 exec /system/bin/sh 正常，由已处 shell 域的 sh 再 exec su 也正常。
#   ⇒ 第 1 跳 /system/bin/sh（落 shell 域），第 2 跳由 sh exec 掉自己变 su。
# ------------------------------------------------------------
launch_daemon() {
  local runcon="${BIN_DIR}/wb_runcon"
  local launcher="${STAGE_DIR}/.su_daemon.launch"
  local su_bin

  if [ -x "$SU_DST" ]; then
    su_bin="$SU_DST"
  else
    su_bin="${BIN_DIR}/su"
  fi
  [ -x "$su_bin" ] || {
    log_cat error "su 不可执行：$su_bin"
    return 1
  }
  chmod 0755 "$su_bin" 2>/dev/null

  if [ ! -x "$runcon" ]; then
    # 兜底：不做域过渡（能起 daemon，但授权弹窗链路会断）
    log_cat warn "缺 $runcon —— 将以当前域 $(self_ctx) 启动，am 弹窗会失败"
    ( "$su_bin" --daemon </dev/null >>"$LOG_FILE" 2>&1 & )
    return 0
  fi

  mkdir -p "$STAGE_DIR" 2>/dev/null
  printf '#!/system/bin/sh\nexec %s --daemon\n' "$su_bin" >"$launcher" 2>/dev/null
  chmod 0755 "$launcher" 2>/dev/null
  log_cat info "域过渡：wb_runcon 两跳（→ /system/bin/sh → $su_bin --daemon），目标域 $DOMAIN"

  # shellcheck disable=SC2086
  ( "$runcon" exec "$DOMAIN" /system/bin/sh "$launcher" </dev/null >>"$LOG_FILE" 2>&1 & )
  return 0
}

# ------------------------------------------------------------
# 等就绪：先用廉价信号（/proc/net/unix 里出现 @SUPERUSER，1 次小 grep，
# 0 次全 /proc 扫描），确认后再做一次完整扫描取 pid。
# ------------------------------------------------------------
wait_ready() {
  local i pid
  i=0
  while [ "$i" -lt 60 ]; do
    if [ "$(grep -a -c SUPERUSER /proc/net/unix 2>/dev/null)" -ge 1 ]; then break; fi
    sleep 0.2
    i=$((i + 1))
  done
  pid=$(find_daemons | head -1)
  [ -n "$pid" ] || pid=$(find_daemons | head -1)
  [ -n "$pid" ] || return 1
  printf '%s\n' "$pid" >"$SU_PID_FILE" 2>/dev/null
  echo "$pid"
}

report_daemon() {
  local pid="$1" ctx envpath
  ctx=$(proc_ctx "$pid")
  envpath=$(tr '\0' '\n' <"/proc/$pid/environ" 2>/dev/null | sed -n 's/^PATH=//p')
  log_cat info "su daemon 已就绪 pid=$pid"
  log_cat info "  ctx  = ${ctx}  （期望 ${DOMAIN}）"
  log_cat info "  PATH = ${envpath}"
  case "$ctx" in
  *"$DOMAIN"*) : ;;
  *) log_cat warn "域不是 $DOMAIN —— am 弹窗（app 授权）会失败，检查 wb_runcon" ;;
  esac
  case "$envpath" in
  *"/system/bin"*) : ;;
  *) log_cat warn "PATH 不含 /system/bin —— mkshrc / am 会异常" ;;
  esac
  log_cat info "若 me.phh.superuser.apk 未安装，su 客户端将因无授权应答而失败"
  return 0
}

show_status() {
  local pids p
  pids=$(find_daemons)
  if [ -z "$pids" ]; then
    log_cat warn "无 daemon 在运行"
    return 1
  fi
  for p in $pids; do
    log_cat none "daemon pid=$p ctx=$(proc_ctx "$p")"
  done
  return 0
}

# ------------------------------------------------------------
# main：按参数分派
# ------------------------------------------------------------
main() {
  local mode="${1:-start}" pid

  if [ "$(id -u)" != "0" ]; then
    log_cat error "需要 root（当前 uid=$(id -u)）"
    exit 1
  fi

  case "$mode" in
  status)
    show_status
    exit $?
    ;;
  kill) # 只停不拉（供 down_service.sh / start.sh stop 使用）
    kill_daemons
    exit $?
    ;;
  start | "") : ;;
  restart)
    # 调用方若是 daemon 的后代（su -c 必然如此），就地 kill 会杀掉自己的父进程、
    # 打断 stdio 管道 ⇒ 派生脱离式子进程序，本进程立刻退出。
    if daemon_is_ancestor; then
      log_cat info "调用方是 daemon 的后代 → 改用脱离式换血"
      ( "$SCRIPT_PATH" __restart_detached </dev/null >>"$LOG_FILE" 2>&1 & )
      exit 0
    fi
    kill_daemons || exit 1
    ;;
  __restart_detached)
    kill_daemons || exit 1
    ;;
  *)
    echo "usage: $0 [start|restart|status]" >&2
    exit 1
    ;;
  esac

  # 幂等：真身已在跑就跳过（不看 pid 文件，pid 文件只作展示用）
  pid=$(find_daemons | head -1)
  if [ -n "$pid" ]; then
    log_cat info "su daemon 已在运行 pid=$pid（跳过；换血请用 restart）"
    printf '%s\n' "$pid" >"$SU_PID_FILE" 2>/dev/null
    exit 0
  fi

  load_env
  launch_daemon || exit 2

  pid=$(wait_ready) || {
    log_cat error "拉起失败：等待 @SUPERUSER 超时，未见 daemon 真身（详见 $LOG_FILE）"
    exit 2
  }
  report_daemon "$pid"
  exit 0
}

main "$@"
