#!/system/bin/sh
# SPDX-License-Identifier: MIT
# kernel_exec/sub/root_service.sh —— root 语境交付链
#   ① 暂存：su → root 私有暂存区（切断 app 事后调包通道）
#   ② 挂载：tmpfs 到 /system/xbin，su 置入全局 PATH
#           （VFS 层遮蔽，不写 /system 分区——dm-verity 无感）
#   ③ 拉起：su daemon 常驻（委托 sub/su_daemon.sh）
#   ④ 落物证：写 delivered —— vote 侧据此判定「真的交付了」，不只是「root 跑过」
# 语境：uid=0 / kernel:s0(Permissive) / init 挂载命名空间（挂载全局可见的原因）
# 调用：由 kernel_exec/main.sh **背景派发**，本脚本可以慢慢跑，不再卡住 socket()
# 幂等：触发器可重复点火，每步先查现状再动手

# 纪律①：本脚本可能被内核通道直接 exec（stdio≈null）
PATH=/system/bin:/system/xbin:/sbin${PATH:+:$PATH}
export PATH

SCRIPT_PATH=$0
SCRIPT_DIR=$(cd "$(dirname "$SCRIPT_PATH")" 2>/dev/null && pwd -P)
. "${SCRIPT_DIR}/../../0.vars_functions/prefabricate.sh" # sub 深一层：../../

# ---------- 二进制与接口（集中定义，改这里就够） ----------
SU_SRC="${BIN_DIR}/su"          # 包自带的 su（源副本，在 app 可写区）
MOUNT_BIN="${BIN_DIR}/wb_mount" # 挂载助手：只用它做「是否挂载点」判定

XBIN_SNAP="${STAGE_DIR}/xbin"   # 挂载前把 /system/xbin 原有条目抄到这里
XBIN_SNAP_MARK="${XBIN_SNAP}/.snapshot"

SU_DAEMON_SH="${SCRIPT_DIR}/su_daemon.sh"

# su 接口参数（以实际二进制约定为准，只在这里改）
SU_MODE=0755 # 客户端走 socket 用 0755；经典 setuid 模型改 06755

# xbin_is_mounted() / ns_guard() 已收进 prefabricate.sh（拆除链也要用）
do_mount_tmpfs() {
  # 显式给 mode=0755；万一该内核的 mount 不认，退回无参数形式
  mount -t tmpfs -o rw,mode=0755 tmpfs "$XBIN_DIR" 2>/dev/null && return 0
  mount -t tmpfs tmpfs "$XBIN_DIR" 2>/dev/null
}

# ------------------------------------------------------------
# ① 暂存区：root 独占。复制产生新 inode、root 属主——
#    app 从此摸不到这份 su，TOCTOU 关死
# ------------------------------------------------------------
prepare_stage() {
  mkdir -p "$STAGE_DIR" 2>/dev/null
  chown 0:0 "$STAGE_DIR" 2>/dev/null
  chmod 0700 "$STAGE_DIR" 2>/dev/null

  if [ "$(stat -c %u "$STAGE_DIR" 2>/dev/null)" = "0" ]; then
    return 0
  fi
  log_cat error "暂存区未锁住 root：${STAGE_DIR}"
  return 1
}

copy_su_to_stage() {
  if [ ! -x "$SU_SRC" ]; then
    log_cat error "su 源缺失或不可执行：${SU_SRC}"
    return 1
  fi

  # 已暂存且内容与源一致 → 跳过 1.4MB 全量重拷（旧版每次无条件 rm+cp）
  if [ -x "$STAGE_DIR/su" ] && cmp -s "$SU_SRC" "$STAGE_DIR/su" 2>/dev/null; then
    log_cat info "su 暂存已是最新（幂等跳过）：${STAGE_DIR}/su"
    return 0
  fi

  rm -f "$STAGE_DIR/su" 2>/dev/null
  if cp "$SU_SRC" "$STAGE_DIR/su" 2>/dev/null; then
    chown 0:0 "$STAGE_DIR/su" 2>/dev/null
    chmod 0755 "$STAGE_DIR/su" 2>/dev/null
    log_cat info "su 已暂存（root 属主）：${STAGE_DIR}/su"
    return 0
  fi
  log_cat error "su 复制失败 → ${STAGE_DIR}"
  return 1
}

# ------------------------------------------------------------
# ② 挂载：tmpfs 盖在 /system/xbin 上。
#    不选 bind 单文件的原因：锁 BL 的 stock 上 /system/bin/su
#    本就不存在（无文件可盖）；xbin 可写、默认允许 suid。
#
#    【本版新增】挂载前先把 /system/xbin 的原有条目抄进暂存区，挂完再抄回去。
#    旧版直接盖一个空 tmpfs ⇒ 该目录原本的二进制全局消失（本设备实测 6 个条目），
#    可能打断依赖它们的系统组件。
# ------------------------------------------------------------
snapshot_xbin() {
  local n
  if [ -f "$XBIN_SNAP_MARK" ] && [ -d "$XBIN_SNAP" ]; then
    log_cat info "xbin 快照已存在（幂等跳过）：${XBIN_SNAP}"
    return 0
  fi
  n=$(ls -A "$XBIN_DIR" 2>/dev/null | wc -l | tr -d ' ')
  if [ "${n:-0}" -eq 0 ]; then
    mkdir -p "$XBIN_SNAP" 2>/dev/null
    printf 'ENTRIES=0\nTS=%s\n' "$(date '+%F %T')" >"$XBIN_SNAP_MARK" 2>/dev/null
    log_cat info "xbin 为空目录，无需快照"
    return 0
  fi
  rm -rf "$XBIN_SNAP" 2>/dev/null
  mkdir -p "$XBIN_SNAP" 2>/dev/null || {
    log_cat error "快照目录建不出来：${XBIN_SNAP}"
    return 1
  }
  if cp -a "$XBIN_DIR/." "$XBIN_SNAP/" 2>/dev/null; then
    printf 'ENTRIES=%s\nTS=%s\n' "$n" "$(date '+%F %T')" >"$XBIN_SNAP_MARK" 2>/dev/null
    log_cat info "xbin 快照就绪（${n} 个条目）：${XBIN_SNAP}"
    return 0
  fi
  log_cat warn "xbin 快照失败（继续挂载，但原有条目将被遮蔽）"
  return 0
}

restore_xbin() {
  local n
  n=$(ls -A "$XBIN_SNAP" 2>/dev/null | wc -l | tr -d ' ')
  if [ "${n:-0}" -eq 0 ]; then
    log_cat info "无 xbin 条目需要回填"
    return 0
  fi
  if cp -a "$XBIN_SNAP/." "$XBIN_DIR/" 2>/dev/null; then
    log_cat info "已回填 ${n} 个 xbin 原条目"
    return 0
  fi
  log_cat warn "xbin 原条目回填失败（su 仍会置入，但原条目丢失）"
  return 0
}

mount_xbin() {
  if xbin_is_mounted; then
    log_cat info "tmpfs 已在 ${XBIN_DIR}（幂等跳过挂载）"
    return 0
  fi

  if [ ! -d "$XBIN_DIR" ]; then
    log_cat error "挂载点不存在：${XBIN_DIR}（/system 只读，无法创建）"
    return 1
  fi

  snapshot_xbin || return 1

  if do_mount_tmpfs; then
    log_cat info "tmpfs 已挂载：${XBIN_DIR}"
    restore_xbin
    return 0
  fi
  log_cat error "tmpfs 挂载失败：${XBIN_DIR}"
  return 1
}

# SELinux 标签：tmpfs 上默认落成 u:object_r:tmpfs:s0（实测）。
# Permissive 下 app 照样能 exec，但日后转 Enforcing 时 untrusted_app 执行
# tmpfs 标签文件会被拒 ⇒ 打 system_file。
# **放在幂等路径之外**：否则第二次跑（su 内容没变走"跳过"分支）时永远补不上。
ensure_su_label() {
  case "$(ls -Z "$SU_DST" 2>/dev/null)" in
  *system_file*) return 0 ;;
  esac
  if chcon u:object_r:system_file:s0 "$SU_DST" 2>/dev/null; then
    log_cat info "已打标签 u:object_r:system_file:s0"
    return 0
  fi
  log_cat warn "chcon 失败（Permissive 下不影响功能）"
  return 0
}

place_su_visible() {
  if [ -x "$SU_DST" ] && cmp -s "$STAGE_DIR/su" "$SU_DST" 2>/dev/null; then
    ensure_su_label
    log_cat info "su 已在位（幂等跳过）：${SU_DST}"
    return 0
  fi

  if cp "$STAGE_DIR/su" "$SU_DST" 2>/dev/null; then
    chown 0:0 "$SU_DST" 2>/dev/null
    chmod "$SU_MODE" "$SU_DST" 2>/dev/null
    ensure_su_label
    log_cat info "su 已上 PATH：${SU_DST}（mode=${SU_MODE}）"
    return 0
  fi
  log_cat error "su 置入失败：${SU_DST}"
  return 1
}

# ------------------------------------------------------------
# ③ 拉起 daemon：委托 sub/su_daemon.sh（两跳域过渡 + /proc 扫描 + 就绪确认）
#    旧版在 root_service 里裸跑 `su --daemon &` 并把 $! 写进 pid 文件，
#    三个坑：域不对、$! 可能失效、拉起后零确认 —— 全部挪进 su_daemon.sh 处理
# ------------------------------------------------------------
start_su_daemon() {
  if [ ! -f "$SU_DAEMON_SH" ]; then
    log_cat error "daemon 脚本缺失：${SU_DAEMON_SH}"
    return 1
  fi
  if sh "$SU_DAEMON_SH" start >>"${LOG_DIR}/su_daemon.log" 2>&1; then
    log_cat info "su daemon 就绪"
    return 0
  fi
  log_cat error "su daemon 拉起失败（详见 ${LOG_DIR}/su_daemon.log）"
  return 1
}

# ------------------------------------------------------------
# ④ 交付物证：vote 侧**唯一**的「交付完成」凭据
#    app 域看不到 root 进程（Termux 的 /proc 是 hidepid=2），所以就绪判定
#    只能在 root 语境做完，再以文件形式发布给 app 侧轮询。
#    owner=0 由 root 写文件天然获得，app 伪造不出来。
# ------------------------------------------------------------
write_delivered() {
  if [ -z "${DELIVER_FILE:-}" ]; then
    log_cat error "交付物证路径未确定（SELF_ROOT 派生失败）"
    return 1
  fi
  if printf '%s\n' "$(id) | $(date '+%F %T') | ctx=$(self_ctx) | su=${SU_DST} | daemon=$(cat "$SU_PID_FILE" 2>/dev/null) | marker=${MARKER}" \
    >"$DELIVER_FILE" 2>/dev/null; then
    chmod 0644 "$DELIVER_FILE" 2>/dev/null
    log_cat info "交付物证落地 ${DELIVER_FILE}"
    return 0
  fi
  log_cat error "交付物证写入失败 ${DELIVER_FILE}"
  return 1
}

main() {
  if [ "$(id -u)" != "0" ]; then
    log_cat error "拒绝执行——uid=$(id -u)，本脚本只接受内核语境（或 su 测试）"
    exit 1
  fi

  if ! ns_guard; then exit 1; fi
  if ! prepare_stage; then exit 1; fi
  if ! copy_su_to_stage; then exit 1; fi
  if ! mount_xbin; then exit 1; fi
  if ! place_su_visible; then exit 1; fi
  if ! start_su_daemon; then exit 1; fi
  if ! write_delivered; then exit 1; fi

  log_cat info "root_service 完成：su 全局可用 + daemon 常驻 + 物证已落"
  exit 0
}

main "$@"
